"""Lend an iPhone simulator with a freshly installed app to a tester elsewhere. Runs on a Mac.

The desk answers on this Mac only. The caller proves itself with a key whose SHA-256 the desk was started with,
and can do what a hand on the phone can do, plus put a new installation of the app on it.
"""

import argparse
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from capture_app_pictures import IOS, command, simulator_for  # noqa: E402

BUNDLE = "com.wolfsblvt.petitplanet.journal"
KINDS = {"tap", "hold", "swipe", "type", "home", "wait", "look"}
MAX_REQUEST = 20_000


class Phone:
    def __init__(self, folder: Path, language: str):
        self.folder = folder
        self.desk = folder / "desk"
        self.desk.mkdir(parents=True)
        self.language = language
        self.number = 0
        device_type, runtime = simulator_for("iPhone 17 Pro")
        self.id = command("xcrun", "simctl", "create", "Player desk", device_type, runtime)

    def simctl(self, *args: str, check: bool = True, timeout: int = 180) -> None:
        subprocess.run(["xcrun", "simctl", *args], check=check, capture_output=True, text=True, timeout=timeout)

    def prepare(self) -> None:
        region = {"de": "DE", "en": "US"}[self.language]
        build = self.folder / "build"
        subprocess.run(
            ["xcodebuild", "build-for-testing", "-quiet", "-project", "PlanetJournal.xcodeproj", "-scheme", "PlanetJournal",
             "-configuration", "Release", "-disablePackageRepositoryCache", "-destination", f"id={self.id}",
             "-derivedDataPath", str(build), "ONLY_ACTIVE_ARCH=YES"], cwd=IOS, check=True)
        self.app = next((build / "Build/Products").glob("Release-iphonesimulator/PlanetJournal.app"))
        self.simctl("boot", self.id)
        self.simctl("bootstatus", self.id)
        # A phone that has been in use: its own language, and no first-time keyboard lesson.
        write = ("spawn", self.id, "defaults", "write")
        self.simctl(*write, "-g", "AppleLanguages", "-array", f"{self.language}-{region}")
        self.simctl(*write, "-g", "AppleLocale", "-string", f"{self.language}_{region}")
        self.simctl(*write, "com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction", "-bool", "true")
        self.simctl("shutdown", self.id)
        self.simctl("boot", self.id)
        self.simctl("bootstatus", self.id)
        log = (self.folder / "desk.log").open("w", encoding="utf-8")
        self.test = subprocess.Popen(
            ["xcodebuild", "test-without-building", "-project", "PlanetJournal.xcodeproj", "-scheme", "PlanetJournal",
             "-configuration", "Release", "-destination", f"id={self.id}", "-derivedDataPath", str(build),
             "-parallel-testing-enabled", "NO", "-test-timeouts-enabled", "NO",
             "-only-testing:JournalUITests/PlayerDesk/testLendThePhone"],
            cwd=IOS, stdout=log, stderr=subprocess.STDOUT,
            env={**os.environ, "TEST_RUNNER_PLAYER_DESK": str(self.desk)})
        limit = time.monotonic() + 600
        while not (self.desk / "open").exists():
            if self.test.poll() is not None or time.monotonic() > limit:
                raise SystemExit(f"The desk did not open. See {self.folder / 'desk.log'}.")
            time.sleep(0.5)

    def fresh(self) -> tuple[bytes, str]:
        """Give the next person a phone that has never seen the app or its saved keys."""
        # The tunnel gives up on an answer after 100 seconds, so a stuck step has to end well before that.
        self.simctl("terminate", self.id, BUNDLE, check=False, timeout=20)
        self.simctl("uninstall", self.id, BUNDLE, timeout=20)
        self.simctl("keychain", self.id, "reset", timeout=20)
        self.simctl("privacy", self.id, "reset", "all", BUNDLE, check=False, timeout=20)
        self.simctl("install", self.id, str(self.app), timeout=40)
        self.simctl("launch", self.id, BUNDLE, timeout=30)
        return self.act({"kind": "wait", "seconds": 3})

    def act(self, action: dict) -> tuple[bytes, str]:
        self.number += 1
        waiting = self.desk / "action.json"
        draft = self.desk / "action.new"
        draft.write_text(json.dumps({**action, "number": self.number}), encoding="utf-8")
        draft.replace(waiting)
        note, picture = self.desk / f"{self.number}.txt", self.desk / f"{self.number}.jpg"
        limit = time.monotonic() + 60
        while not note.exists():
            if self.test.poll() is not None:
                raise RuntimeError("The phone went dark.")
            if time.monotonic() > limit:
                raise TimeoutError("The phone did not answer.")
            time.sleep(0.03)
        answer = picture.read_bytes(), note.read_text(encoding="utf-8")
        picture.unlink()
        note.unlink()
        return answer

    def close(self) -> None:
        (self.desk / "closed").touch()
        try:
            self.test.wait(60)
        except subprocess.TimeoutExpired:
            self.test.terminate()
        self.simctl("shutdown", self.id, check=False)
        self.simctl("delete", self.id, check=False)


def handler(phone: Phone, key_hash: str, state: dict):
    class Desk(BaseHTTPRequestHandler):
        def do_POST(self) -> None:
            given = hashlib.sha256(self.headers.get("X-Desk-Key", "").encode()).hexdigest()
            length = int(self.headers.get("Content-Length") or 0)
            if not hmac.compare_digest(given, key_hash) or not 0 <= length <= MAX_REQUEST:
                return self.reply(403, b"", "")
            body = json.loads(self.rfile.read(length) or b"{}")
            try:
                if self.path == "/fresh":
                    picture, note = phone.fresh()
                elif self.path == "/act" and body.get("kind") in KINDS:
                    picture, note = phone.act(body)
                elif self.path == "/close":
                    state["open"] = False
                    return self.reply(200, b"", "closed")
                else:
                    return self.reply(400, b"", "unknown")
                self.reply(200, picture, note)
            except (RuntimeError, TimeoutError, subprocess.SubprocessError) as error:
                print("Desk trouble:", type(error).__name__, getattr(error, "stderr", None) or error, flush=True)
                state["open"] = state["open"] and phone.test.poll() is None
                self.reply(500, b"", "trouble")

        def reply(self, status: int, picture: bytes, note: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(picture)))
            self.send_header("X-Desk-Note", note)
            self.end_headers()
            self.wfile.write(picture)

        def log_message(self, *args) -> None:
            pass  # Someone's visit is recorded by the caller, not in the public log.

    return Desk


def main() -> None:
    options = argparse.ArgumentParser(description=__doc__)
    options.add_argument("--folder", type=Path, required=True)
    options.add_argument("--language", choices=("en", "de"), default="en")
    options.add_argument("--key-hash", required=True)
    options.add_argument("--port", type=int, default=8765)
    options.add_argument("--minutes", type=int, default=180)
    chosen = options.parse_args()
    phone = Phone(chosen.folder, chosen.language)
    try:
        phone.prepare()
        state = {"open": True}
        server = HTTPServer(("127.0.0.1", chosen.port), handler(phone, chosen.key_hash.lower(), state))
        server.timeout = 5
        (chosen.folder / "ready").touch()
        print("The desk is open.", flush=True)
        limit = time.monotonic() + chosen.minutes * 60
        while state["open"] and time.monotonic() < limit:
            server.handle_request()
    finally:
        phone.close()


if __name__ == "__main__":
    main()
