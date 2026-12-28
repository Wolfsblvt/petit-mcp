"""Capture current Dear Little Planet screens using disposable Apple simulators."""

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "products" / "ios"
CAPTURE_TEST = "JournalUITests/JournalNavigationTests/testCaptureCurrentAppPictures"
STORE_PICTURES = ("01-first-move", "02-journal-page", "03-saved-places")
GUIDE_PICTURES = ("iphone-first-visit", "iphone-sample-planet")


def command(*args: str) -> str:
    return subprocess.check_output(args, cwd=IOS, text=True).strip()


def simulator_for(model: str) -> tuple[str, str]:
    types = json.loads(command("xcrun", "simctl", "list", "devicetypes", "--json"))["devicetypes"]
    device_type = next((entry["identifier"] for entry in types if entry["name"] == model), None)
    if device_type is None:
        raise ValueError(f"{model} is missing from the selected Xcode's simulator device types.")
    runtimes = json.loads(command("xcrun", "simctl", "list", "runtimes", "--json"))["runtimes"]
    compatible = [
        runtime for runtime in runtimes
        if runtime["isAvailable"]
        and runtime["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
        and int(runtime["version"].split(".")[0]) >= 27
        and any(entry["identifier"] == device_type for entry in runtime.get("supportedDeviceTypes", []))
    ]
    if not compatible:
        raise ValueError(f"Install an available iOS 27 or newer simulator runtime that supports {model}.")
    newest = max(compatible, key=lambda runtime: tuple(map(int, runtime["version"].split("."))))
    return device_type, newest["identifier"]


def png_dimensions(path: Path) -> tuple[int, int]:
    with path.open("rb") as image:
        header = image.read(24)
    if len(header) != 24 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        raise ValueError(f"Expected a PNG screenshot in {path}")
    return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")


def without_exif(jpeg: bytes) -> bytes:
    """Drop the orientation tag XCTest leaves behind, or viewers turn the upright pixels again."""
    if jpeg[:2] != b"\xff\xd8":
        raise ValueError("Expected a JPEG picture.")
    kept, at = [jpeg[:2]], 2
    while jpeg[at:at + 1] == b"\xff" and jpeg[at + 1] != 0xDA:
        end = at + 2 + int.from_bytes(jpeg[at + 2:at + 4], "big")
        if jpeg[at + 1] != 0xE1:
            kept.append(jpeg[at:end])
        at = end
    return b"".join(kept) + jpeg[at:]


def export_pictures(run: Path, folder: str, dimensions: tuple[int, int], names: tuple[str, ...]) -> None:
    result = run / f"{folder}.xcresult"
    attachments = run / f"{folder}-attachments"
    command("xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
            "--output-path", str(attachments))
    manifest = json.loads((attachments / "manifest.json").read_text(encoding="utf-8"))
    candidates = [
        entry for test in manifest for entry in test["attachments"]
        if not entry.get("isAssociatedWithFailure", False)
    ]
    sources, turned = {}, {}
    for name in names:
        # XCTest appends an occurrence number and UUID to the suggested attachment name.
        matches = [
            entry for entry in candidates if re.fullmatch(
                re.escape(name) + r"(?:_\d+_[0-9a-fA-F-]+)?(?:\.png)?",
                entry["suggestedHumanReadableName"],
            )
        ]
        if len(matches) != 1:
            raise ValueError(f"Expected one attachment named {name} in {attachments}; found {len(matches)}.")
        source = attachments / matches[0]["exportedFileName"]
        actual = png_dimensions(source)
        # A landscape iPad hands over its portrait pixels, with the top of the screen on the right.
        turned[name] = actual == dimensions[::-1] and dimensions[0] > dimensions[1]
        if actual != dimensions and not turned[name]:
            raise ValueError(f"{name} is {actual[0]} × {actual[1]}; expected {dimensions[0]} × {dimensions[1]}.")
        sources[name] = source

    output = run / folder
    output.mkdir()
    for name, source in sources.items():
        if name in GUIDE_PICTURES:
            guides = run / "guide"
            guides.mkdir(exist_ok=True)
            shutil.copyfile(source, guides / f"{name}.png")
        else:
            # App Store Connect accepts JPEG. Encoding as JPEG removes alpha without resizing the capture.
            command("sips", *(("--rotate", "270") if turned[name] else ()), "-s", "format", "jpeg", "-s", "formatOptions", "100",
                    str(source), "--out", str(picture := output / f"{name}.jpg"))
            picture.write_bytes(without_exif(picture.read_bytes()))


def capture(run: Path, folder: str, simulator: tuple[str, str], dimensions: tuple[int, int],
            names: tuple[str, ...]) -> None:
    device_type, runtime = simulator
    simulator_id = command("xcrun", "simctl", "create", f"Dear Planet {run.name} {folder}", device_type, runtime)
    try:
        command("xcrun", "simctl", "bootstatus", simulator_id, "-b")
        command("xcrun", "simctl", "status_bar", simulator_id, "override",
                "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
                "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "discharging", "--batteryLevel", "100")
        result = run / f"{folder}.xcresult"
        with (run / f"{folder}.log").open("w", encoding="utf-8") as log:
            subprocess.run(
                ["xcodebuild", "test-without-building", "-project", "PlanetJournal.xcodeproj",
                 "-scheme", "PlanetJournal", "-configuration", "Release", "-destination", f"id={simulator_id}",
                 "-derivedDataPath", str(run / "build"), "-resultBundlePath", str(result),
                 "-parallel-testing-enabled", "NO", f"-only-testing:{CAPTURE_TEST}",
                 "-test-language", "en", "-test-region", "US",
                 "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "420"],
                cwd=IOS, stdout=log, stderr=subprocess.STDOUT, check=True,
            )
        export_pictures(run, folder, dimensions, names)
    finally:
        # Shutdown may report that a failed boot never reached the running state.
        subprocess.run(["xcrun", "simctl", "shutdown", simulator_id], capture_output=True, check=False)
        command("xcrun", "simctl", "delete", simulator_id)


def main() -> None:
    if sys.platform != "darwin":
        raise SystemExit("Run this on a Mac with full Xcode and compatible iOS simulator runtimes.")
    try:
        phone = simulator_for("iPhone 17 Pro")
        tablet = simulator_for("iPad Pro 13-inch (M5)")
    except (ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Simulator preflight failed. Check the selected Xcode and its installed runtimes. {error}")

    output = ROOT / "artifacts" / "app-pictures"
    output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="capture-", dir=output))
    print(f"Capture output and logs: {run}", flush=True)
    try:
        with (run / "build.log").open("w", encoding="utf-8") as log:
            subprocess.run(
                ["xcodebuild", "build-for-testing", "-project", "PlanetJournal.xcodeproj", "-scheme", "PlanetJournal",
                 "-configuration", "Release", "-destination", "generic/platform=iOS Simulator",
                 "-derivedDataPath", str(run / "build"), "-disablePackageRepositoryCache",
                 "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) APP_PICTURE_CAPTURE"],
                cwd=IOS, stdout=log, stderr=subprocess.STDOUT, check=True,
            )
        capture(run, "iphone", phone, (1206, 2622), STORE_PICTURES + GUIDE_PICTURES)
        capture(run, "ipad", tablet, (2752, 2064), STORE_PICTURES + ("04-journal-and-navigation",))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Capture stopped. Inspect the logs and any partial results in {run}. {error}")
    print(f"Pictures ready for visual review: {run}")


if __name__ == "__main__":
    main()
