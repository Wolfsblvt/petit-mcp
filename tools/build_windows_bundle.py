"""Build a relocatable Windows x64 companion from the official embedded Python and uv.lock."""

import argparse
from hashlib import sha256
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import tomllib
from urllib.request import urlopen
import zipfile


ROOT = Path(__file__).resolve().parents[1]
VERSION = "3.14.11"
PYTHON_URL = f"https://www.python.org/ftp/python/{VERSION}/python-{VERSION}-embed-amd64.zip"
PYTHON_SHA256 = "52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964"


def shared_files() -> dict[str, str]:
    """The reference files the wheel takes from the phone app, so this bundle can't miss one."""
    project = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    return project["tool"]["hatch"]["build"]["targets"]["wheel"]["force-include"]


def build(output: Path) -> None:
    if sys.platform != "win32" or platform.machine().lower() not in {"amd64", "x86_64"} or sys.version_info[:2] != (3, 14):
        raise SystemExit("Build on Windows x64 with Python 3.14 and uv on the command path.")
    if output.exists():
        raise SystemExit("Choose a new ZIP filename.")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        stage = Path(temp)
        bundle = stage / "bundle"
        bundle.mkdir()
        for name in ("Connect Petit Planet.cmd", "My Play Plan.cmd", "Try a Sample Planet.cmd",
                     "Share with workspace.cmd", "Connect dedicated Edge.cmd", "Disconnect regular Chrome.cmd",
                     "companion.py", "read-me.txt"):
            shutil.copyfile(ROOT / "distribution" / "windows" / name, bundle / name)
        runtime = bundle / "Runtime"
        archive = stage / "embedded.zip"
        with urlopen(PYTHON_URL, timeout=60) as response, archive.open("wb") as stream:
            shutil.copyfileobj(response, stream)
        if sha256(archive.read_bytes()).hexdigest() != PYTHON_SHA256:
            raise SystemExit("The embedded Python archive differs from the pinned Python.org release.")
        with zipfile.ZipFile(archive) as source:
            source.extractall(runtime)
        # The player entry point initializes only this site's .pth files (including PyWin32).
        site = runtime / "Lib" / "site-packages"
        (runtime / "python314._pth").write_text("python314.zip\n.\n", encoding="utf-8")
        # Build tools and their temporary cache stay outside the distribution.
        env = {**os.environ, "UV_CACHE_DIR": str(stage / "uv-cache"), "UV_PYTHON_DOWNLOADS": "never"}
        flags = {"cwd": ROOT, "env": env, "check": True, "creationflags": subprocess.CREATE_NO_WINDOW}
        requirements = stage / "requirements.txt"
        subprocess.run(["uv", "export", "--locked", "--extra", "browser", "--extra", "sharing", "--no-emit-project",
                        "--no-dev", "--no-header", "--output-file", str(requirements)], stdout=subprocess.DEVNULL, **flags)
        subprocess.run(["uv", "pip", "install", "--python", sys.executable, "--target", str(site),
                        "--require-hashes", "-r", str(requirements)], **flags)
        package = site / "petit_mcp"
        package.mkdir()
        package_files = subprocess.check_output(
            ["git", "ls-files", "products/mcp/petit_mcp/*.py", "products/mcp/petit_mcp/*.html"],
            cwd=ROOT, text=True, creationflags=subprocess.CREATE_NO_WINDOW,
        ).splitlines()
        for source_file in package_files:
            relative = Path(source_file).relative_to("products/mcp/petit_mcp")
            destination = package / relative
            destination.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(ROOT / source_file, destination)
        shared = shared_files()
        for source_file, name in shared.items():
            shutil.copyfile(ROOT / source_file, site / name)
        # Stage the same Card reader and extension as the Linux collector.
        subprocess.run([str(runtime / "python.exe"), str(bundle / "companion.py"), "chrome-stage", str(ROOT)], **flags)
        compiler = Path(os.environ["WINDIR"]) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"
        subprocess.run([str(compiler), "/nologo", "/target:winexe", "/platform:x64",
                        f"/out:{bundle / 'ChromeHost.exe'}", str(ROOT / "distribution/windows/ChromeHost.cs")], **flags)
        shutil.copyfile(ROOT / "LICENSE", bundle / "LICENSE")
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True,
                                           creationflags=subprocess.CREATE_NO_WINDOW).strip()
        changes = subprocess.check_output(["git", "status", "--porcelain", "--", "products/mcp", "products/chrome",
                                           "products/ios/App/read-planet-card.js", "distribution/windows",
                                           "tools/build_windows_bundle.py", *shared, "pyproject.toml", "uv.lock", "LICENSE"],
                                          cwd=ROOT, text=True, creationflags=subprocess.CREATE_NO_WINDOW)
        label = "Development build with local changes based on" if changes else "Project source"
        (bundle / "source.txt").write_text(f"{label}\nhttps://github.com/Wolfsblvt/petit-mcp/tree/{revision}\n"
                                            f"Embedded Python\n{PYTHON_URL}\n", encoding="utf-8")
        # Package imports, including their license metadata. Generated console scripts reference the builder.
        result = stage / "companion.zip"
        with zipfile.ZipFile(result, "w", compression=zipfile.ZIP_DEFLATED) as zipped:
            for path in sorted(bundle.rglob("*")):
                relative = path.relative_to(bundle)
                if path.is_relative_to(site / "Scripts") or path.is_relative_to(site / "bin"):
                    continue
                if path.is_file() and "__pycache__" not in relative.parts:
                    zipped.write(path, relative)
        result.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    build(parser.parse_args().output.resolve())
