"""Verify the Chrome collector boundary and its saved readings without an account."""

from io import BytesIO
import json
import os
from pathlib import Path
import selectors
import shutil
import socket
import subprocess
import struct
import sys
import tempfile
import unittest

from petit_mcp import checkin, chrome_collector
from petit_mcp.connection_status import REFRESH_SOCKET, connection_status
from petit_mcp.journal import Journal
from petit_mcp.market import crop_quotes, saved_market


class ChromeCollector(unittest.TestCase):
    def setUp(self):
        self.state = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.journal = Journal(self.state / "companion.sqlite3")
        self.role = {"uid": "42", "server": "fixture"}

    def report(self, reading):
        return chrome_collector.record(
            {"operation": "record", "result": {"status": "ok", "reading": reading}}, self.role, self.journal
        )

    def test_incomplete_card_stages_are_distinct_from_sign_in(self):
        for status in ("page_load_timed_out", "reader_timed_out", "card_not_displayed", "card_region_unavailable"):
            with self.subTest(status=status):
                result = chrome_collector.record({"operation": "record", "result": {"status": status}},
                                                 self.role, self.journal)
                self.assertEqual(result["status"], status)
                attempt = connection_status(self.state)["local_refresh"]["planet_card"]
                self.assertEqual(attempt["status"], status)
                self.assertIn("collector", attempt["action"])
                self.assertNotIn("sign in", attempt["action"].lower())

    def test_only_selected_planet_and_visible_fields_reach_the_journal(self):
        reading = {"role": self.role, "source": "HoYoLAB Planet Card", "facts": {
            "profile": {"planet": "Fern", "nickname": "omit", "activity": {"online_at_observation": False}},
            "omnidex": {"collected": 0, "categories": []},
            "neighbors": {"entries": [{"name": "Vale", "favor_level": 0, "icon": "omit"}]},
        }}
        self.assertEqual(self.report({**reading, "role": {**self.role, "uid": "43"}})["status"], "different_planet")
        self.assertEqual(self.journal.saved_roles(), [])
        self.assertEqual(self.report(reading)["status"], "refreshed")
        saved = self.journal.latest("42", "fixture", complete_planet_card=True)
        self.assertEqual(saved["facts"]["neighbors"]["entries"], [{"name": "Vale", "favor_level": 0}])
        self.assertEqual(saved["facts"]["profile"]["activity"], {"online_at_observation": False})
        self.assertNotIn("omit", json.dumps(saved))
        chrome_collector.record({"operation": "record", "result": {"status": "sign_in_required"}}, self.role, self.journal)
        status = connection_status(self.state)
        self.assertIn("regular Chrome", status["local_refresh"]["planet_card"]["action"])
        self.assertEqual(self.journal.latest("42", "fixture"), saved)

    def test_native_framing_rejects_truncation_and_oversized_data(self):
        expected = {"operation": "role"}
        stream = BytesIO()
        chrome_collector.write_message(stream, expected)
        self.assertEqual(chrome_collector.read_message(BytesIO(stream.getvalue())), expected)
        with self.assertRaises(ValueError):
            chrome_collector.read_message(BytesIO(stream.getvalue()[:-1]))
        with self.assertRaises(ValueError):
            chrome_collector.read_message(BytesIO(struct.pack("=I", chrome_collector.MAX_MESSAGE + 1)))

    def test_check_in_retains_a_confirmed_zero_after_sign_in_expires(self):
        operation = {"operation": "record_check_in"}
        result = {"status": "ok", "checked_in": False, "days_claimed": 0}
        saved = chrome_collector.record({**operation, "result": result}, self.role, self.journal)
        self.assertEqual(saved["status"], "refreshed")
        with self.assertRaises(ValueError):
            chrome_collector.record({**operation, "result": {**result, "days_claimed": False}}, self.role, self.journal)
        expired = chrome_collector.record({**operation, "result": {"status": "sign_in_required"}}, self.role, self.journal)
        self.assertEqual(expired["status"], "regular_chrome_sign_in_required")
        blocked = chrome_collector.record({**operation, "result": {"status": "planet_card_unverified"}}, self.role, self.journal)
        self.assertEqual(blocked["status"], "planet_card_unverified")
        self.assertEqual(blocked["last_success_at"], saved["last_success_at"])
        self.assertIn("Read the selected Planet Card", connection_status(self.state)["local_refresh"]["web_check_in"]["action"])
        with self.journal.open() as db:
            reading = checkin.saved(db)
        self.assertIs(reading["checked_in"], False)
        self.assertEqual(reading["days_claimed"], 0)

    def test_market_uses_only_boards_from_the_same_visit_as_the_home_quote(self):
        wheat = {"item_id": "1", "name": "Wheat", "price": 10}
        board = {"entries": [{"item": {**wheat, "price": 30}, "stale_period": False, "visit_code": "FIXTURE"}]}
        operation = {"operation": "record_market"}
        first = {"status": "ok", "shop": {"crops": [wheat]}, "crop_list": board, "seed_list": {"entries": []}}
        chrome_collector.record({**operation, "result": first}, self.role, self.journal)
        shop = saved_market(self.state, "shop", None)
        earlier_board = saved_market(self.state, "crop_list", None)
        self.assertEqual(shop["visit"], earlier_board["visit"])
        self.assertEqual(crop_quotes(shop, earlier_board, "Wheat")["board_bids"][0]["unit_price"], 30)

        second = {"status": "ok", "shop": {"crops": [{**wheat, "price": 12}]}}
        chrome_collector.record({**operation, "result": second}, self.role, self.journal)
        shop = saved_market(self.state, "shop", None)
        self.assertEqual(saved_market(self.state, "crop_list", None)["visit"], earlier_board["visit"])
        self.assertNotEqual(shop["visit"], earlier_board["visit"])
        self.assertEqual(crop_quotes(shop, earlier_board, "Wheat")["home_unit_bid"], 12)
        self.assertEqual(crop_quotes(shop, earlier_board, "Wheat")["board_bids"], [])

    def test_staged_extension_reuses_the_existing_reader_without_its_webkit_call(self):
        output = self.state / "browser-extension"
        chrome_collector.stage_extension(Path(__file__).resolve().parents[1], output)
        reader = (output / "read-planet-card.js").read_text(encoding="utf-8")
        self.assertIn("function readDisplayedCard(", reader)
        self.assertNotIn("return JSON.stringify(await readDisplayedCard", reader)
        manifest = json.loads((output / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["host_permissions"], ["https://act.hoyolab.com/*", "https://act.hoyoverse.com/*"])
        self.assertTrue((output / "read-market.js").is_file())
        self.assertNotIn("externally_connectable", manifest)

    @unittest.skipUnless(shutil.which("node"), "Node is needed for the staged Chrome browser fixture")
    def test_staged_extension_executes_the_joined_card_reader(self):
        root = Path(__file__).resolve().parents[1]
        output = self.state / "staged-chrome"
        chrome_collector.stage_extension(root, output)
        result = subprocess.run(
            [shutil.which("node"), "--test", "--test-name-pattern=staged Chrome worker",
             str(root / "products/chrome/collector.test.mjs")],
            env={**os.environ, "PETIT_STAGED_CHROME": str(output)},
            capture_output=True, text=True, timeout=30,
            creationflags=subprocess.CREATE_NO_WINDOW if sys.platform == "win32" else 0,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_registration_allows_only_the_selected_extension_and_refuses_replacement(self):
        config = self.state / "chrome"
        config.mkdir()
        origin = "chrome-extension://" + "a" * 32 + "/"
        chrome_collector.register_host(config, self.state, origin, self.role)

        manifest_path = config / "NativeMessagingHosts" / (chrome_collector.HOST + ".json")
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(manifest["allowed_origins"], [origin])
        launcher = Path(manifest["path"])
        self.assertEqual(launcher.parent, self.state)
        self.assertIn(' "$@"\n', launcher.read_text(encoding="utf-8"))
        with self.assertRaises(ValueError):
            chrome_collector.register_host(config, self.state, origin, self.role)

    def test_separate_destination_imports_the_reading_and_its_receipt(self):
        destination = self.state / "server"
        destination.mkdir()
        reading = {"role": self.role, "source": "HoYoLAB Planet Card", "facts": {
            "profile": {"level": 1}, "omnidex": {"collected": 0},
        }}
        self.assertEqual(self.report(reading)["status"], "refreshed")
        chrome_collector.publish_readings(self.journal, destination)

        status = connection_status(destination)
        self.assertEqual(status["planet_cards"][0]["uid"], "42")
        self.assertEqual(status["collector_refresh"]["planet_card"]["status"], "refreshed")

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux Chrome native messaging")
    def test_registered_host_forwards_allowed_socket_requests_until_chrome_disconnects(self):
        directory = Path(self.enterContext(tempfile.TemporaryDirectory(dir="/tmp")))
        config = directory / "chrome"
        config.mkdir()
        origin = "chrome-extension://" + "a" * 32 + "/"
        chrome_collector.register_host(config, self.state, origin, self.role, directory)
        path = directory / REFRESH_SOCKET
        command = [str(self.state / "petit-chrome-host"), origin]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as interrupted:
            interrupted.bind(str(path))
        self.assertTrue(path.is_socket(), "A terminated host leaves its socket path behind")
        process = self.enterContext(subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE))
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            try:
                chrome_collector.write_message(process.stdin, {"operation": "listen"})
                self.assertTrue(selector.select(timeout=4), "Native host did not listen")
                self.assertEqual(chrome_collector.read_message(process.stdout), {"status": "listening"})
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                listening = path.stat()
                request = BytesIO()
                chrome_collector.write_message(request, {"operation": "listen"})
                duplicate = subprocess.run(command, input=request.getvalue(), stdout=subprocess.PIPE, check=True, timeout=4)
                self.assertEqual(chrome_collector.read_message(BytesIO(duplicate.stdout)), {"status": "browser_unavailable"})
                self.assertEqual(path.stat().st_ino, listening.st_ino)
                with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as sender:
                    sender.sendto(b"not-a-source\n", str(path))
                    sender.sendto(b"market\n", str(path))
                self.assertTrue(selector.select(timeout=4), "Native host did not forward market")
                self.assertEqual(chrome_collector.read_message(process.stdout), {"source": "market"})
                with subprocess.Popen([sys.executable, "-m", "petit_mcp.chrome_collector", "request",
                                       str(directory), "web_check_in"], stdout=subprocess.PIPE) as request:
                    self.assertTrue(selector.select(timeout=8), "Native host did not forward the operator request")
                    self.assertEqual(chrome_collector.read_message(process.stdout), {"source": "web_check_in"})
                    Journal(directory / "companion.sqlite3").finish_refresh("web_check_in", "sign_in_required")
                    output, _ = request.communicate(timeout=8)
                    self.assertEqual(request.returncode, 1)
                    self.assertEqual(json.loads(output), {"source": "web_check_in", "status": "sign_in_required"})
                process.stdin.close()
                self.assertEqual(process.wait(timeout=4), 0)
                self.assertFalse(path.exists())
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=4)
