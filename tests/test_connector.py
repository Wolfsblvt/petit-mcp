"""Exercise browser capture, private storage and disappearance of source fields."""

import asyncio
from datetime import datetime
import json
import os
from pathlib import Path
import socket
import tempfile
import unittest
import sys
from unittest.mock import AsyncMock, patch

from petit_mcp.connect import (CollectorBrowserError, collect, collector_launch_args, main, open_profile, refresh_once, refresh_sources,
                               reserve_browser_profile, sign_in_browser)
from petit_mcp.server import get_connection_status, get_saved_planet, get_shop_stock_changes, refresh_player_data
from petit_mcp.connection_status import REFRESH_SOCKET, connection_status, refresh_warnings, request_collection
from petit_mcp.card import CARD_PAGE, resident_entries
from petit_mcp.journal import Journal
from petit_mcp.market import API_HOST, API_PREFIX, MARKET_PAGE, observation, response_kind
from petit_mcp import price_history
from petit_mcp import checkin


class MarketTests(unittest.TestCase):
    def test_display_filters_and_independent_shelf_deadlines(self):
        from petit_mcp.market import stock_matches
        url = f"https://{API_HOST}{API_PREFIX}/market/list?type=seed&filter_item_id=0&ignored=private"
        row = {"item": {"name": "Mint", "item_id": 7}, "stale_period": False, "visit_code": "Old"}
        board = observation("seed_list", {"retcode": 0, "data": {"entries": [row, row],
            "cur_refresh_end_time": "1", "page_size": 1}}, request_url=url)
        self.assertNotIn("private", json.dumps(board))
        found = stock_matches(board, "entries", "mint", 5)
        self.assertEqual((found["rows_seen"], found["reported_page_size"], found["filter_item_id"]), (2, 1, "0"))
        self.assertEqual(found["status"], "period_expired")
        self.assertEqual(found["matches"], [])
        self.assertNotIn("Old", json.dumps(found))
        self.assertEqual(found["previous_matches"][0]["id"], 7)
        shop = observation("shop", {"retcode": 0, "data": {"seeds": [], "goods": [],
            "seed_countdown": {"refresh_end_time": "4102444800"}, "goods_countdown": {"refresh_end_time": 1}}})
        self.assertFalse(stock_matches(shop, "seeds", "mint", 5)["period_expired"])
        self.assertTrue(stock_matches(shop, "goods", "mint", 5)["period_expired"])

    def test_missing_and_explicitly_empty_are_distinct(self):
        record = observation("shop", {"retcode": 0, "data": {"goods": []}})
        self.assertEqual(record["facts"]["goods"], [])
        self.assertIsNone(record["facts"]["crops"])
        self.assertIsNone(observation("shop", {"retcode": -100}))
        self.assertIsNone(observation("shop", {"retcode": 0, "data": {}}))

    def test_exact_origins(self):
        self.assertIsNone(response_kind(f"https://other.example/{API_HOST}{API_PREFIX}/shop/home"))
        self.assertIsNone(response_kind(f"https://{API_HOST}{API_PREFIX}/market/publish"))


class BrowserSignInTests(unittest.TestCase):
    def test_linux_restore_retires_only_previous_tab_navigation(self):
        with tempfile.TemporaryDirectory() as work:
            profile = Path(work) / "browser"
            tabs = profile / "Default" / "Sessions"
            tabs.mkdir(parents=True)
            (tabs / "Session_fixture").write_text("previous tab", encoding="utf-8")
            cookies = profile / "Default" / "Cookies"
            cookies.write_text("synthetic cookie database", encoding="utf-8")
            with patch.object(sys, "platform", "linux"):
                with collector_launch_args(profile, "chrome") as args:
                    self.assertIn("--restore-last-session", args)
                    self.assertFalse(tabs.exists())
                    tabs.mkdir()
                    (tabs / "Session_new").write_text("new tab", encoding="utf-8")
            self.assertEqual(cookies.read_text(encoding="utf-8"), "synthetic cookie database")
            self.assertTrue((tabs / "Session_new").is_file())
            self.assertFalse((tabs / "Session_fixture").exists())
            self.assertFalse(list(profile.glob("retired-tabs-*")))

    def test_linux_restore_preserves_previous_tabs_when_launch_fails_before_recreating_them(self):
        with tempfile.TemporaryDirectory() as work:
            profile = Path(work) / "browser"
            tabs = profile / "Default" / "Sessions"
            tabs.mkdir(parents=True)
            previous = tabs / "Session_fixture"
            previous.write_text("previous tab", encoding="utf-8")
            with patch.object(sys, "platform", "linux"):
                with self.assertRaisesRegex(RuntimeError, "synthetic launch failure"):
                    with collector_launch_args(profile, "chrome"):
                        raise RuntimeError("synthetic launch failure")
            self.assertEqual(previous.read_text(encoding="utf-8"), "previous tab")

    def test_all_sign_in_opens_only_the_official_pages_in_the_collector_profile(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work).resolve()
            executable = root / "chrome"
            executable.touch(mode=0o700)
            state = root / "collector"
            argv = ["petit-connect", "--state-dir", str(state), "--all",
                    "--sign-in-browser", str(executable)]
            with patch.object(sys, "argv", argv), patch.object(sys, "platform", "linux"), \
                    patch("petit_mcp.connect.os.access", return_value=True), \
                    patch("petit_mcp.connect.subprocess.run") as browser, \
                    patch("petit_mcp.connect.collect") as collect_page, \
                    patch("petit_mcp.connect.refresh_sources") as refresh:
                browser.return_value.returncode = 0
                main()
            self.assertEqual(browser.call_args.args[0], [
                str(executable), f"--user-data-dir={state / 'browser'}",
                "--disable-sync", "--profile-directory=Default", "--restore-last-session", "--no-first-run",
                "--new-window", MARKET_PAGE, CARD_PAGE, checkin.PAGE,
            ])
            collect_page.assert_not_called()
            refresh.assert_not_called()
            self.assertTrue((state / "browser").is_dir())
            self.assertFalse((state / "companion.sqlite3").exists())

    def test_running_collector_profile_keeps_the_sign_in_window_closed(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work).resolve()
            executable = root / "chrome"
            executable.touch(mode=0o700)
            with patch.object(sys, "platform", "linux"), patch("petit_mcp.connect.os.access", return_value=True), \
                    patch("petit_mcp.connect.socket.gethostname", return_value="collector"), \
                    patch("petit_mcp.connect.Path.readlink", return_value=Path("collector-42")), \
                    patch("petit_mcp.connect.os.kill", return_value=None), \
                    patch("petit_mcp.connect.subprocess.run") as browser:
                with self.assertRaises(CollectorBrowserError) as problem:
                    sign_in_browser(root, executable, [MARKET_PAGE], channel="chrome")
            self.assertEqual(problem.exception.status, "profile_in_use")
            browser.assert_not_called()


    @unittest.skipUnless(sys.platform.startswith("linux") or sys.platform == "win32", "requires a native profile lock")
    def test_regular_sign_in_and_collection_use_the_same_reservation(self):
        from subprocess import CompletedProcess

        with tempfile.TemporaryDirectory() as work:
            root = Path(work).resolve()
            executable = root / "chrome"
            executable.touch(mode=0o700)
            tabs = root / "browser" / "Default" / "Sessions"
            tabs.mkdir(parents=True)
            previous = tabs / "Session_fixture"
            previous.touch()

            def running_browser(args, **_):
                self.assertIn("--restore-last-session", args)
                self.assertFalse(tabs.exists())
                self.assertEqual(args[-1], MARKET_PAGE)
                with self.assertRaises(CollectorBrowserError) as problem:
                    with reserve_browser_profile(root):
                        self.fail("An automated visit entered during sign-in.")
                self.assertEqual(problem.exception.status, "profile_in_use")
                return CompletedProcess(args, 0)

            with patch("petit_mcp.connect.subprocess.run", side_effect=running_browser) as browser:
                with reserve_browser_profile(root):
                    with self.assertRaises(CollectorBrowserError) as problem:
                        sign_in_browser(root, executable, [MARKET_PAGE], channel="chrome")
                    self.assertEqual(problem.exception.status, "profile_in_use")
                    browser.assert_not_called()
                    self.assertTrue(previous.is_file())
                sign_in_browser(root, executable, [MARKET_PAGE], channel="chrome")
                browser.assert_called_once()

    def test_windows_default_reconnect_uses_edge_and_targets_only_the_selected_source(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work).resolve()
            executable = root / "msedge.exe"
            executable.touch()
            argv = ["petit-connect", "--state-dir", str(root), "--planet-card", "--sign-in-browser", str(executable)]
            with patch.object(sys, "argv", argv), patch.object(sys, "platform", "win32"), \
                    patch("petit_mcp.connect.os.access", return_value=True), \
                    patch("petit_mcp.connect.subprocess.run") as browser:
                browser.return_value.returncode = 0
                main()
            self.assertEqual(browser.call_args.args[0], [
                str(executable), f"--user-data-dir={root / 'browser'}", "--disable-sync", "--profile-directory=Default",
                "--restore-last-session", "--no-first-run", "--new-window", CARD_PAGE,
            ])


class RefreshTests(unittest.IsolatedAsyncioTestCase):
    async def test_local_callers_share_the_same_refresh_when_first_chat_disconnects(self):
        with tempfile.TemporaryDirectory() as root, patch.dict(os.environ, {"PETIT_STATE_DIR": root}):
            entered = asyncio.Event()
            release = asyncio.Event()

            async def visit(directory, channel, source):
                entered.set()
                await release.wait()
                return {"status": "sign_in_required", "source": source, "action": "Use the connector."}

            with patch("petit_mcp.connect.refresh_once", side_effect=visit) as refresh:
                first = asyncio.create_task(refresh_player_data("market"))
                await asyncio.wait_for(entered.wait(), timeout=3)
                try:
                    first.cancel()
                    with self.assertRaises(asyncio.CancelledError):
                        await first
                    other_source = await asyncio.wait_for(refresh_player_data("planet_card"), timeout=3)
                    self.assertEqual(other_source["status"], "refresh_in_progress")
                    second = asyncio.create_task(refresh_player_data("market"))
                finally:
                    release.set()
                result = await asyncio.wait_for(second, timeout=3)
                self.assertEqual(result["status"], "sign_in_required")
                self.assertEqual(refresh.await_count, 1)

    def test_connection_status_separates_sdk_chronicle_from_complete_planet_card(self):
        with tempfile.TemporaryDirectory() as root, patch.dict(os.environ, {
                "PETIT_STATE_DIR": root, "PETIT_HOYOLAB_SESSION": "configured-fixture"}):
            options = get_connection_status()["refresh_options"]
            self.assertEqual(options["battle_chronicle"], [{"tool": "get_planet_snapshot"}])
            self.assertIn("action", options["planet_card"][0])
            (Path(root) / "browser").mkdir()
            options = get_connection_status()["refresh_options"]
            self.assertEqual(options["planet_card"], [
                {"tool": "refresh_player_data", "arguments": {"source": "planet_card"}}])
            self.assertIn({"tool": "get_web_check_in"}, options["web_check_in"])

    async def test_local_card_refresh_names_the_updated_role_and_requires_a_new_read(self):
        with tempfile.TemporaryDirectory() as root, patch("petit_mcp.server.private_dir", return_value=Path(root)):
            book = Journal(Path(root) / "companion.sqlite3")
            garden = {"server": "test", "uid": "42"}
            hill = {"server": "test", "uid": "43"}
            facts = {"profile": {"level": 1}, "omnidex": {"score": 10}}
            for role in (garden, hill):
                book.remember({"role": role, "source": "HoYoLAB Planet Card", "facts": {
                    **facts, "neighbors": {"entries": [{"name": "Vale"}]}},
                               "observed_at": "2026-03-01T10:00:00Z"})
            newest = "2026-03-04T10:00:00Z"
            book.remember({"role": garden, "source": "HoYoLAB Battle Chronicle", "facts": facts,
                           "observed_at": newest})

            async def visit(directory, channel, source):
                book.remember({"role": garden, "source": recorded_source, "facts": facts,
                               "observed_at": "2026-03-02T10:00:00Z" if recorded_source == "HoYoLAB Planet Card"
                               else "2026-03-05T10:00:00Z"})
                return {"source": source, "status": "refreshed"}

            with patch("petit_mcp.connect.refresh_once", side_effect=visit):
                recorded_source = "HoYoLAB Battle Chronicle"
                unrelated = await refresh_player_data("planet_card")
                self.assertEqual(unrelated["status"], "refresh_unconfirmed")
                recorded_source = "HoYoLAB Planet Card"
                ready = await refresh_player_data("planet_card")
                self.assertEqual(ready["status"], "refreshed")
                self.assertEqual(ready["updated"], ["test/42"])
                args = {**garden, "complete_planet_card": True}
                self.assertEqual(ready["readings_to_open"], [{"tool": "get_saved_planet", "arguments": args}])
                self.assertEqual(get_saved_planet(**args)["observed_at"], ready["observed_at"]["test/42"])
                self.assertEqual(get_saved_planet(**garden)["source"], "HoYoLAB Battle Chronicle")
                cards = {card["uid"]: card for card in get_connection_status()["planet_cards"]}
                self.assertEqual(cards["42"]["source"], "HoYoLAB Battle Chronicle")
                self.assertEqual(cards["42"]["snapshot_observed_at"], get_saved_planet(**garden)["observed_at"])
                self.assertEqual(cards["42"]["complete_planet_card_at"], ready["observed_at"]["test/42"])
                self.assertNotEqual(cards["42"]["snapshot_observed_at"], cards["42"]["complete_planet_card_at"])
                self.assertEqual(cards["43"]["snapshot_observed_at"], cards["43"]["complete_planet_card_at"])
                sections = cards["42"]["section_readings"]
                self.assertEqual(sections["profile"]["observed_at"], "2026-03-05T10:00:00Z")
                self.assertEqual(sections["neighbors"], {"observed_at": "2026-03-01T10:00:00Z",
                    "source": "HoYoLAB Planet Card", "empty": False})
                self.assertIsNone(sections["categories"])
                unchanged = await refresh_player_data("planet_card")
                self.assertEqual(unchanged["status"], "refresh_unconfirmed")
                self.assertEqual(unchanged["updated"], [])
                self.assertNotIn("readings_to_open", unchanged)

    async def test_local_market_checks_saved_views_before_promising_a_complete_refresh(self):
        with tempfile.TemporaryDirectory() as root, patch("petit_mcp.server.private_dir", return_value=Path(root)):
            path = Path(root)

            def save_view(kind, day):
                (path / (kind + ".json")).write_text(json.dumps({
                    "kind": kind, "source": "Starmigo", "facts": {}, "visit": str(day),
                    "observed_at": f"2026-03-0{day}T10:00:00Z"}))

            save_view("seed_list", 1)

            async def visit(directory, channel, source):
                save_view("shop", day)
                save_view("crop_list", day)
                if day == 3:
                    save_view("seed_list", day)
                return {"source": source, "status": "refreshed"}

            with patch("petit_mcp.connect.refresh_once", side_effect=visit):
                day = 2
                partial = await refresh_player_data("market")
                self.assertEqual(partial["status"], "partial")
                self.assertEqual(partial["updated"], ["shop", "crop_list"])
                self.assertEqual(partial["missing_boards"], ["seed_list"])
                self.assertEqual([call["arguments"]["kind"] for call in partial["readings_to_open"]],
                                 ["shop", "crop_list"])
                self.assertFalse(partial["market_views"]["seed_list"]["same_visit_as_shop"])
                day = 3
                complete = await refresh_player_data("market")
                self.assertEqual(complete["status"], "refreshed")
                self.assertEqual(complete["missing_boards"], [])
                self.assertEqual(complete["read_with"], "get_market_observation")
                self.assertEqual([call["arguments"]["kind"] for call in complete["readings_to_open"]],
                                 ["shop", "crop_list", "seed_list"])
                unchanged = await refresh_player_data("market")
                self.assertEqual(unchanged["status"], "refresh_unconfirmed")
                self.assertEqual(unchanged["updated"], [])

            with patch("petit_mcp.connect.refresh_once", new_callable=AsyncMock) as visit:
                visit.return_value = {"source": "market", "status": "no_complete_observation"}
                incomplete = await refresh_player_data("market")
                self.assertEqual(incomplete["status"], "no_complete_observation")
                self.assertIn("home shop loads", incomplete["action"])
                self.assertIn("local connector", incomplete["action"])

    async def test_upstream_web_refresh_returns_only_the_new_saved_account_reading(self):
        from petit_mcp.transfer import ingest_packet, player_packet
        with tempfile.TemporaryDirectory() as root:
            collector = Path(root) / "collector"
            collector.mkdir()
            path = Path(root) / "receiver"
            path.mkdir()
            reading = {"observed_at": "2026-03-02T10:00:00.000000+00:00",
                       "checked_in": False, "days_claimed": 1}
            with Journal(collector / "companion.sqlite3").open() as db:
                checkin.remember(db, reading)
            packet, _ = player_packet(collector, readings_only=True)
            with patch("petit_mcp.connection_status.signal_collection", side_effect=lambda *_: ingest_packet(packet, path, from_pipe=True)):
                ready = await request_collection(path, "web_check_in", wait_seconds=0)
                unchanged = await request_collection(path, "web_check_in", wait_seconds=0)
            self.assertEqual(ready["status"], "refreshed")
            self.assertEqual(ready["reading"], reading)
            self.assertEqual(ready["observed_at"], {"web_check_in": reading["observed_at"]})
            self.assertEqual(unchanged["status"], "refresh_unconfirmed")
            self.assertNotIn("reading", unchanged)
            self.assertNotIn("web_check_in_reading", connection_status(path))

    async def test_local_web_refresh_requires_the_reading_to_reach_the_journal(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            reading = {"observed_at": "2026-03-02T10:00:00.000000+00:00",
                       "checked_in": True, "days_claimed": 2}
            receipt = {"status": "refreshed", "reading": reading}

            async def visit(directory, channel, source):
                with Journal(directory / "companion.sqlite3").open() as db:
                    checkin.remember(db, reading)
                return receipt.copy()

            with patch.dict(os.environ, {"PETIT_STATE_DIR": root}), patch("petit_mcp.connect.refresh_once", side_effect=visit):
                ready = await refresh_player_data("web_check_in")
                duplicate = await refresh_player_data("web_check_in")
        self.assertEqual(ready["reading"], reading)
        self.assertEqual(duplicate["status"], "refresh_unconfirmed")
        self.assertNotIn("reading", duplicate)

    async def test_a_read_that_finishes_during_the_status_check_is_confirmed(self):
        """The collector saves a reading, then its receipt. A check between the two must not call it unconfirmed."""
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            book = Journal(path / "companion.sqlite3")
            reading = {"observed_at": "2026-03-02T10:00:00.000000+00:00", "checked_in": True, "days_claimed": 2}
            receipts = Journal.refresh_status
            requested = False

            def signal(*_):
                nonlocal requested
                requested = True

            def finish_before_receipts(journal, **kwargs):
                nonlocal requested
                if requested:
                    requested = False
                    with book.open() as db:
                        checkin.remember(db, reading)
                    book.finish_refresh("web_check_in", "refreshed")
                return receipts(journal, **kwargs)

            with patch("petit_mcp.connection_status.signal_collection", side_effect=signal), \
                    patch.object(Journal, "refresh_status", finish_before_receipts):
                answer = await request_collection(path, "web_check_in", wait_seconds=0)
        self.assertEqual(answer["status"], "refreshed")
        self.assertEqual(answer["reading"], reading)

    async def test_current_upstream_attempt_explains_an_unconfirmed_refresh(self):
        from petit_mcp.transfer import ingest_packet
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            attempt = {"finished_at": "2026-03-02T10:00:00Z", "status": "sign_in_required"}
            packet = {"format": "petit-readings-v1", "observations": [], "markets": {},
                      "collector_refresh": {"planet_card": attempt}}
            with patch("petit_mcp.connection_status.signal_collection", side_effect=lambda *_: ingest_packet(packet, path, from_pipe=True)):
                failed = await request_collection(path, "planet_card", wait_seconds=0)
                unchanged = await request_collection(path, "planet_card", wait_seconds=0)
                packet["collector_refresh"] = {"planet_card": {
                    "status": "refreshed", "finished_at": "2026-03-02T10:01:00Z"}}
                finished = await request_collection(path, "planet_card", wait_seconds=0)
                packet["collector_refresh"] = {"market": attempt}
                market = await request_collection(path, "market", wait_seconds=0)
                packet["collector_refresh"] = {"web_check_in": attempt}
                web = await request_collection(path, "web_check_in", wait_seconds=0)
                packet["collector_refresh"] = {}
                packet["observations"] = [{
                    "role": {"uid": "42", "server": "test"}, "source": "HoYoLAB Planet Card", "observed_at": "2026-03-03T10:00:00Z",
                    "facts": {"profile": {"level": 1}, "omnidex": {"score": 10}}}]
                ready = await request_collection(path, "planet_card", wait_seconds=0)
            self.assertEqual(web["source"], "web_check_in")
            self.assertIn("HoYoLAB web check-in", web["action"])
            self.assertNotIn("--sign-in-browser", web["action"])
            self.assertEqual(failed["status"], "sign_in_required")
            self.assertIn("HoYoLAB", failed["action"])
            self.assertEqual(failed["updated"], [])
            self.assertEqual(unchanged["status"], "refresh_unconfirmed")
            self.assertEqual(unchanged["previous_attempt_at"], failed["finished_at"])
            self.assertEqual(finished["status"], "refresh_unconfirmed")
            self.assertEqual(datetime.fromisoformat(finished["finished_at"]),
                             datetime.fromisoformat("2026-03-02T10:01:00Z"))
            self.assertEqual(finished["updated"], [])
            self.assertIn("get_connection_status", finished["action"])
            self.assertNotIn("previous_attempt_at", finished)
            self.assertEqual(market["status"], "sign_in_required")
            self.assertIn("Starmigo", market["action"])
            self.assertEqual(ready["readings_to_open"], [
                {"tool": "get_saved_planet", "arguments": {"server": "test", "uid": "42", "complete_planet_card": True}}])

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux collector socket")
    async def test_coalesced_request_only_succeeds_after_import(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as root, patch.dict(os.environ, {"PETIT_STATE_DIR": root}), \
                socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as receiver:
            path = Path(root)
            receiver.bind(str(path / REFRESH_SOCKET))
            receiver.setblocking(False)
            self.assertIn("refresh_player_data", [row.get("tool") for row in get_connection_status()["refresh_options"]["planet_card"]])
            first = asyncio.create_task(refresh_player_data("planet_card"))
            second = asyncio.create_task(refresh_player_data("planet_card"))
            request = await asyncio.wait_for(asyncio.get_running_loop().sock_recv(receiver, 80), timeout=3)
            self.assertEqual(request, b"planet_card\n")
            self.assertFalse(first.done())
            Journal(path / "companion.sqlite3").remember({"role": {"uid": "42", "server": "test"},
                "observed_at": "2026-03-01T10:00:00Z", "source": "HoYoLAB Planet Card", "facts": {"profile": {"level": 1}, "omnidex": {"score": 10}}})
            a, b = await asyncio.wait_for(asyncio.gather(first, second), timeout=4)
            self.assertEqual(a, b)
            self.assertEqual(a["status"], "refreshed")
            self.assertEqual(a["updated"], ["test/42"])
            self.assertEqual(a["readings_to_open"], [
                {"tool": "get_saved_planet", "arguments": {"server": "test", "uid": "42", "complete_planet_card": True}}])
            with self.assertRaises(BlockingIOError):
                receiver.recv(80)
            unchanged = await request_collection(path, "planet_card", wait_seconds=0)
            self.assertEqual(unchanged["status"], "refresh_unconfirmed")
            receiver.close()
            self.assertEqual((await refresh_player_data("planet_card"))["status"], "collector_unavailable")

    async def test_on_demand_reports_sign_in_from_a_local_regular_chrome_listener(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            book = Journal(path / "companion.sqlite3")
            with patch("petit_mcp.connection_status.signal_collection", side_effect=lambda *_: book.finish_refresh("market", "regular_chrome_sign_in_required")):
                attempt = await request_collection(path, "market", wait_seconds=0)

            self.assertEqual(attempt["status"], "regular_chrome_sign_in_required")
            self.assertIn("Starmigo", attempt["action"])
            self.assertIn("regular Chrome", attempt["action"])

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux collector socket")
    async def test_market_requires_both_boards_from_this_shop_visit(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as root, socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as receiver:
            path = Path(root)
            receiver.bind(str(path / REFRESH_SOCKET))
            receiver.setblocking(False)
            for attempt, expected in [(1, "partial"), (2, "refreshed")]:
                result = asyncio.create_task(request_collection(path, "market"))
                self.assertEqual(await asyncio.wait_for(asyncio.get_running_loop().sock_recv(receiver, 80), 3), b"market\n")
                for kind in ("shop", "crop_list", "seed_list"):
                    visit = "old" if attempt == 1 and kind == "seed_list" else str(attempt)
                    (path / (kind + ".json")).write_text(json.dumps({"kind": kind, "visit": visit, "facts": {},
                        "source": "Starmigo", "observed_at": f"2026-03-0{attempt}T10:00:00Z"}))
                self.assertEqual((await asyncio.wait_for(result, 4))["status"], expected)

    def test_match_favor_by_unique_portrait_without_persisting_images(self):
        a, b = "https://example.test/a", "https://example.test/b"
        rows = [{"name": "Vale", "icon": a}, {"name": "Brook", "icon": b}]
        npcs = [{"icon": b, "favor_level": 0}, {"icon": a + "?size=40", "favor_level": 4}]
        self.assertEqual(resident_entries(rows, npcs),
                         [{"name": "Vale", "favor_level": 4}, {"name": "Brook", "favor_level": 0}])
        self.assertEqual(resident_entries(rows, npcs + [npcs[1]])[0], {"name": "Vale"})
        self.assertEqual(resident_entries(rows * 2, npcs)[0], {"name": "Vale"})
        for invalid in [True, -1, "5", None]:
            self.assertEqual(resident_entries(rows, [{"icon": a, "favor_level": invalid}])[0], {"name": "Vale"})

    def test_new_shop_does_not_make_an_older_board_current(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            for kind, visit in (("shop", "new"), ("crop_list", "old"), ("seed_list", "new")):
                facts = {"crop_refresh_end_unix": 4102444800} if kind == "shop" else {}
                record = {"kind": kind, "visit": visit, "facts": facts, "source": "Starmigo",
                          "observed_at": "2026-03-01T10:00:00Z"}
                (path / (kind + ".json")).write_text(json.dumps(record))
            with patch("petit_mcp.server.private_dir", return_value=path):
                market = get_connection_status()["market_views"]
            self.assertEqual(market["shop"]["crops"], {"period_ends_unix": 4102444800, "period_expired": False})
            self.assertNotIn("period_ends_unix", market["crop_list"])
            self.assertFalse(market["crop_list"]["same_visit_as_shop"])
            self.assertTrue(market["seed_list"]["same_visit_as_shop"])

    def test_reconnect_clears_only_sign_in_prompts_with_a_new_reading(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            book = Journal(path / "companion.sqlite3")
            for source in ("planet_card", "market", "web_check_in"):
                book.finish_refresh(source, "sign_in_required")
            with patch.object(sys, "argv", ["petit-connect", "--all", "--state-dir", root]), \
                    patch("petit_mcp.connect.collect", side_effect=[True, False]) as visit, \
                    patch("petit_mcp.server.private_dir", return_value=path):
                with patch("sys.stderr") as error, self.assertRaises(SystemExit) as stopped:
                    main()
                self.assertEqual(stopped.exception.code, 1)
                self.assertIn("Planet Card", error.write.call_args.args[0])
                self.assertNotIn("Starmigo", error.write.call_args.args[0])
                self.assertEqual([call.kwargs["page_url"] for call in visit.await_args_list], [MARKET_PAGE, CARD_PAGE])
                attempts = get_connection_status()["local_refresh"]
                self.assertEqual(attempts["market"]["status"], "refreshed")
                self.assertNotIn("action", attempts["market"])
                self.assertEqual(attempts["planet_card"]["status"], "sign_in_required")
                self.assertEqual(attempts["web_check_in"]["status"], "sign_in_required")

    def test_status_command_reads_saved_sections_without_identifying_the_player(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "collector"
            with patch.object(sys, "argv", ["petit-connect", "--status", "--state-dir", str(path)]), patch("builtins.print") as output:
                main()
                self.assertEqual(json.loads(output.call_args.args[0])["status"], "no_saved_observations")
                self.assertFalse(path.exists())
                book = Journal(path / "companion.sqlite3")
                role = {"uid": "fixture-private-uid", "server": "fixture-private-region"}
                book.remember({"role": role, "source": "HoYoLAB Planet Card",
                    "observed_at": "2026-03-01T09:00:00Z", "facts": {"profile": {"level": 6}, "omnidex": {"score": 5}}})
                book.remember({"role": role, "source": "HoYoLAB Battle Chronicle",
                    "observed_at": "2026-03-01T10:00:00Z", "facts": {"profile": {"level": 7}}})
                main()
                receipt = output.call_args.args[0]
                self.assertEqual(json.loads(receipt)["planet_cards"], [
                    {"observed_at": "2026-03-01T10:00:00Z", "complete_planet_card_at": "2026-03-01T09:00:00Z",
                     "sections": ["profile"]}])
                self.assertNotIn("fixture-private", receipt)

    def test_status_command_reports_the_remote_source_that_needs_reconnect(self):
        from petit_mcp.transfer import ingest_packet

        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            book = Journal(path / "companion.sqlite3")
            book.finish_refresh("planet_card", "refreshed")
            packet = {"format": "petit-readings-v1", "observations": [], "markets": {},
                      "collector_refresh": {"market": {"status": "sign_in_required",
                                                      "finished_at": "2026-03-02T10:00:00Z"}}}
            ingest_packet(packet, path, from_pipe=True)
            with patch.object(sys, "argv", ["petit-connect", "--status", "--state-dir", root]), \
                    patch("builtins.print") as output:
                main()
            receipt = json.loads(output.call_args.args[0])
            market = receipt["collector_refresh"]["market"]
            self.assertEqual(market["status"], "sign_in_required")
            self.assertIn("Starmigo market", market["action"])
            self.assertNotIn("--sign-in-browser", market["action"])
            self.assertEqual(receipt["local_refresh"]["planet_card"]["status"], "refreshed")
            self.assertNotIn("reconnect_actions", receipt)
            warnings = refresh_warnings(book, market="2026-03-01T10:00:00Z")
            self.assertEqual(warnings["refresh_warnings"]["market"]["action"], market["action"])

            book.finish_refresh("planet_card", "sign_in_required")
            packet["collector_refresh"]["web_check_in"] = {
                "status": "sign_in_required", "finished_at": "2026-03-02T10:01:00Z"}
            ingest_packet(packet, path, from_pipe=True)
            with patch.object(sys, "argv", ["petit-connect", "--status", "--state-dir", root]), \
                    patch("builtins.print") as output:
                main()
            receipt = json.loads(output.call_args.args[0])
            self.assertEqual(len(receipt["reconnect_actions"]), 1)
            grouped = receipt["reconnect_actions"][0]
            self.assertEqual(grouped["attempts"], "collector_refresh")
            self.assertEqual(grouped["sources"], ["market", "web_check_in"])
            self.assertNotIn("petit-connect", grouped["action"])
            self.assertIn("--sign-in-browser", receipt["local_refresh"]["planet_card"]["action"])

            packet["collector_refresh"]["planet_card"] = {
                "status": "no_complete_observation", "finished_at": "2026-03-02T10:02:00Z"}
            ingest_packet(packet, path, from_pipe=True)
            with patch("petit_mcp.server.private_dir", return_value=path):
                result = get_connection_status()
            card = result["collector_refresh"]["planet_card"]
            self.assertEqual(card["status"], "no_complete_observation")
            self.assertIn("configured collector", card["action"])
            self.assertIn("selected planet and region", card["action"])
            self.assertEqual(result["reconnect_actions"][0]["sources"], ["market", "web_check_in"])

            packet["collector_refresh"]["web_check_in"] = {
                "status": "no_personal_reading", "finished_at": "2026-03-02T10:03:00Z"}
            ingest_packet(packet, path, from_pipe=True)
            with patch("petit_mcp.server.private_dir", return_value=path):
                result = get_connection_status()
            check_in = result["collector_refresh"]["web_check_in"]
            self.assertIn("personal reward status", check_in["action"])
            self.assertNotIn("reconnect_actions", result)

            # A separately imported reading can be newer than the last collector receipt.
            with book.open() as db:
                checkin.remember(db, {"observed_at": "2026-03-02T10:04:00Z", "checked_in": True, "days_claimed": 3})
            with patch("petit_mcp.server.private_dir", return_value=path):
                recovered = get_connection_status()
            attempt = recovered["collector_refresh"]["web_check_in"]
            self.assertEqual(attempt["status"], "no_personal_reading")
            self.assertTrue(attempt["reading_after_attempt"])
            self.assertNotIn("action", attempt)
            self.assertEqual(recovered["collector_refresh"]["market"]["status"], "sign_in_required")
            self.assertIn("action", recovered["collector_refresh"]["market"])
            packet["collector_refresh"]["web_check_in"] = {
                "status": "sign_in_required", "finished_at": "2026-03-02T10:03:30Z"}
            ingest_packet(packet, path, from_pipe=True)
            with patch("petit_mcp.server.private_dir", return_value=path):
                recovered = get_connection_status()
            self.assertTrue(recovered["collector_refresh"]["web_check_in"]["reading_after_attempt"])
            self.assertNotIn("reconnect_actions", recovered)

            packet["collector_refresh"]["market"] = {
                "status": "no_complete_observation", "finished_at": "2026-03-02T10:05:00Z"}
            ingest_packet(packet, path, from_pipe=True)
            with patch("petit_mcp.server.private_dir", return_value=path):
                incomplete = get_connection_status()
            market = incomplete["collector_refresh"]["market"]
            self.assertEqual(market["status"], "no_complete_observation")
            self.assertIn("home shop loads", market["action"])
            warnings = refresh_warnings(book, market="2026-03-01T10:00:00Z")
            self.assertEqual(warnings["refresh_warnings"]["market"]["action"], market["action"])
            self.assertNotIn("reconnect_actions", incomplete)

    def test_grouped_chrome_reconnect_keeps_the_extension_instructions(self):
        from petit_mcp.connection_status import connection_status

        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            book = Journal(path / "companion.sqlite3")
            for source in ("planet_card", "market"):
                book.finish_refresh(source, "regular_chrome_sign_in_required")
            receipt = connection_status(path)
            group, = receipt["reconnect_actions"]
            self.assertEqual(group["sources"], ["planet_card", "market"])
            self.assertIn("HoYoLAB Planet Card", group["action"])
            self.assertIn("Starmigo market", group["action"])
            self.assertIn("extension icon", group["action"])

            book.finish_refresh("market", "sign_in_required")
            mixed = connection_status(path)
            self.assertNotIn("reconnect_actions", mixed)
            self.assertIn("extension icon", mixed["local_refresh"]["planet_card"]["action"])
            self.assertNotIn("extension icon", mixed["local_refresh"]["market"]["action"])

    def test_new_market_board_does_not_confirm_personal_shop_reconnect(self):
        from petit_mcp.transfer import ingest_packet

        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            packet = {"format": "petit-readings-v1", "observations": [], "markets": {},
                      "collector_refresh": {"market": {"status": "sign_in_required",
                                                      "finished_at": "2026-03-02T10:00:00Z"}}}
            ingest_packet(packet, path, from_pipe=True)

            def save(kind, day):
                (path / f"{kind}.json").write_text(json.dumps({
                    "kind": kind, "source": "Starmigo", "visit": str(day), "facts": {},
                    "observed_at": f"2026-03-0{day}T10:00:00Z"}), encoding="utf-8")

            save("shop", 1)
            save("crop_list", 3)
            with patch("petit_mcp.server.private_dir", return_value=path):
                board_only = get_connection_status()
                save("shop", 4)
                recovered = get_connection_status()

            self.assertEqual(board_only["market_views"]["crop_list"]["observed_at"], "2026-03-03T10:00:00Z")
            self.assertIn("action", board_only["collector_refresh"]["market"])
            self.assertNotIn("reading_after_attempt", board_only["collector_refresh"]["market"])
            self.assertTrue(recovered["collector_refresh"]["market"]["reading_after_attempt"])
            self.assertNotIn("action", recovered["collector_refresh"]["market"])
            self.assertFalse(recovered["market_views"]["crop_list"]["same_visit_as_shop"])

    async def test_source_failure_preserves_previous_success_across_sessions(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            book = Journal(path / "companion.sqlite3")
            success = book.finish_refresh("market", "refreshed")
            failed = await refresh_once(path, "chromium", "market")
            self.assertEqual(failed["status"], "not_connected")
            self.assertEqual(failed["last_success_at"], success["finished_at"])
            with patch("petit_mcp.server.private_dir", return_value=path):
                result = get_connection_status()
            self.assertEqual(result["local_refresh"], {"market": failed})
            self.assertEqual(result["status"], "no_saved_observations")

    async def test_busy_browser_explains_how_to_resume_collector_readings(self):
        from petit_mcp.transfer import ingest_packet
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            book = Journal(path / "companion.sqlite3")
            book.finish_refresh("market", "profile_in_use")
            packet = {"format": "petit-readings-v1", "observations": [], "markets": {},
                      "collector_refresh": {"planet_card": {"status": "profile_in_use",
                                                            "finished_at": "2026-03-02T10:00:00Z"}}}
            with patch("petit_mcp.connection_status.signal_collection", side_effect=lambda *_: ingest_packet(packet, path, from_pipe=True)):
                attempt = await request_collection(path, "planet_card", wait_seconds=0)
            self.assertEqual(attempt["status"], "profile_in_use")
            self.assertIn("active read or reconnect", attempt["action"])
            self.assertNotIn("close", attempt["action"])
            with patch("petit_mcp.server.private_dir", return_value=path):
                status = get_connection_status()
            local = status["local_refresh"]["market"]["action"]
            self.assertIn("close that window", local)
            warnings = refresh_warnings(book, market="2026-03-01T10:00:00Z")
            self.assertEqual(warnings["refresh_warnings"]["market"]["action"], local)

    async def test_repeat_visits_each_source_after_a_failed_pass(self):
        sources = ["market", "planet_card"]
        statuses = ["browser_unavailable", "refreshed", "refreshed", "no_complete_observation"]
        with patch("petit_mcp.connect.refresh_once", new_callable=AsyncMock) as visit, \
                patch("petit_mcp.connect.asyncio.sleep", new_callable=AsyncMock) as delay, \
                patch("builtins.print"):
            visit.side_effect = [{"status": status} for status in statuses]
            delay.side_effect = [None, asyncio.CancelledError]
            with self.assertRaises(asyncio.CancelledError):
                await refresh_sources(Path("fixture"), "chromium", sources, 30)
            self.assertEqual([call.args[2] for call in visit.await_args_list], sources * 2)
            self.assertEqual([call.args for call in delay.await_args_list], [(1800,), (1800,)])

    async def test_import_only_alert_loop_rechecks_without_opening_a_browser(self):
        destination = object()
        with patch("petit_mcp.connect.refresh_once", new_callable=AsyncMock) as visit, \
                patch("petit_mcp.alerts.dispatch", return_value={"attempts": []}) as notify, \
                patch("petit_mcp.connect.asyncio.sleep", new_callable=AsyncMock) as delay, patch("builtins.print"):
            delay.side_effect = [None, asyncio.CancelledError]
            with self.assertRaises(asyncio.CancelledError):
                await refresh_sources(Path("fixture"), "chromium", [], 10, destination)
            visit.assert_not_awaited()
            self.assertEqual([call.args for call in notify.call_args_list], [(Path("fixture"), destination)] * 2)

    async def test_windows_regular_alert_loop_does_not_fall_back_after_unavailable_pass(self):
        destination = object()
        with patch("petit_mcp.connect.sys.platform", "win32"), \
                patch("petit_mcp.connection_status.regular_collector_configured", return_value=True) as selected, \
                patch("petit_mcp.connection_status.request_collection", new_callable=AsyncMock) as request, \
                patch("petit_mcp.connect.refresh_once", new_callable=AsyncMock) as dedicated, \
                patch("petit_mcp.alerts.dispatch", return_value={"attempts": []}) as notify, \
                patch("petit_mcp.connect.asyncio.sleep", new_callable=AsyncMock) as delay, patch("builtins.print"):
            request.side_effect = [{"status": "collector_unavailable"}, {"status": "partial"}]
            delay.side_effect = [None, asyncio.CancelledError]
            with self.assertRaises(asyncio.CancelledError):
                await refresh_sources(Path("fixture"), "msedge", ["market"], 30, destination)
            selected.assert_called_once_with(Path("fixture"))
            dedicated.assert_not_awaited()
            self.assertEqual([call.args for call in request.await_args_list], [(Path("fixture"), "market")] * 2)
            notify.assert_called_once_with(Path("fixture"), destination)


async def session_cookie_specimen(channel: str):
    """Reopen a real dedicated profile without replaying its previous pages."""
    from playwright.async_api import async_playwright

    requests = []

    async def serve(reader, writer):
        data = await reader.read(4096)
        if not data:
            writer.close()
            await writer.wait_closed()
            return
        method, target, _ = data.splitlines()[0].split()
        # Browser housekeeping is distinct from restoring a page and rerunning its scripts.
        if target != b"/favicon.ico":
            requests.append((method, target))
        body = (b"<body><script>fetch('/write', {method:'POST'}).then(()=>document.body.dataset.done='true')</script>"
                if target == b"/" else b"ok")
        writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: " + str(len(body)).encode() +
                     b"\r\nConnection: close\r\n\r\n" + body)
        await writer.drain()
        writer.close()
        await writer.wait_closed()

    server = await asyncio.start_server(serve, "127.0.0.1", 0)
    port = server.sockets[0].getsockname()[1]
    url = f"http://127.0.0.1:{port}/"
    reconnect_url = f"http://localhost:{port}/reconnect"
    with tempfile.TemporaryDirectory() as root:
        async with server, async_playwright() as driver:
            path = Path(root)
            async with open_profile(driver, path, channel, headless=True) as initial:
                await initial.pages[0].goto(url)
                await initial.pages[0].wait_for_function("document.body.dataset.done === 'true'")
                second = await initial.new_page()
                await second.goto(url)
                await second.wait_for_function("document.body.dataset.done === 'true'")
                await initial.add_cookies([{"name": "fixture_session", "value": "sample", "url": url},
                    {"name": "fixture_persistent", "value": "sample", "url": url, "expires": 4102444800},
                    {"name": "fixture_reconnect_session", "value": "sample", "url": reconnect_url}])
                try:
                    with collector_launch_args(path / "browser", channel):
                        raise AssertionError("A live browser profile must prevent tab retirement.")
                except CollectorBrowserError as error:
                    assert error.status == "profile_in_use"
            if sys.platform.startswith("linux") and channel == "chrome":
                # The CLI unit tests cover the ordinary browser invocation. Give Chromium a
                # controlled close here so it can commit the fixture profile before reopening.
                from playwright.sync_api import sync_playwright
                from subprocess import CompletedProcess

                def run_reconnect(command, **_):
                    with sync_playwright() as reconnect_driver:
                        context = reconnect_driver.chromium.launch_persistent_context(
                            str(path / "browser"), channel=channel, headless=True, chromium_sandbox=True,
                            args=command[2:-1], ignore_default_args=["--password-store=basic", "--use-mock-keychain"],
                        )
                        try:
                            assert all(page.url == "about:blank" for page in context.pages)
                            context.pages[0].goto(command[-1])
                        finally:
                            context.close()
                    return CompletedProcess(command, 0)

                before_reconnect = len(requests)
                with patch("petit_mcp.connect.subprocess.run", side_effect=run_reconnect):
                    await asyncio.to_thread(sign_in_browser, path, Path(sys.executable), [reconnect_url], channel=channel)
                assert requests[before_reconnect:] == [(b"GET", b"/reconnect")], "Reconnect revisited a previous page."
            before = list(requests)
            async with open_profile(driver, path, channel, headless=True, block_workers=True) as reopened:
                await asyncio.sleep(0.3)
                assert all(page.url == "about:blank" for page in reopened.pages), [page.url for page in reopened.pages]
                assert requests == before, (before, requests)
                names = {cookie["name"] for cookie in await reopened.cookies(url)}
                assert names == {"fixture_session", "fixture_persistent"}, "The browser dropped a synthetic cookie."
                reconnect_names = {cookie["name"] for cookie in await reopened.cookies(reconnect_url)}
                assert reconnect_names == {"fixture_reconnect_session"}, "The browser dropped the other synthetic session."
                await reopened.pages[0].goto(url)
                await reopened.pages[0].wait_for_function("document.body.dataset.done === 'true'")
                assert requests[len(before):] == [(b"GET", b"/"), (b"POST", b"/write")], "The deliberate visit could not reach the synthetic source."


async def browser_specimen():
    """The owner entry point's browser/storage path with a synthetic first-party response."""
    from playwright.async_api import async_playwright

    api = f"https://{API_HOST}{API_PREFIX}/shop/home"
    channel = "msedge" if sys.platform == "win32" else "chrome"
    if sys.platform.startswith("linux") or sys.platform == "win32":
        await session_cookie_specimen(channel)

    async def fixture(page):
        board_api = f"https://{API_HOST}{API_PREFIX}/market/list"
        html = f"""<script>
            fetch('{api}').then(() => setTimeout(() => {{
                const button = document.createElement('button');
                button.textContent = 'Greenmarket Board';
                button.onclick = openBoard;
                document.body.append(button);
            }}, 500));
            async function openBoard() {{
                await fetch('{board_api}?type=crop&filter_item_id=41');
                await new Promise(resolve => setTimeout(resolve, 600));
                await fetch('{board_api}?type=seed&filter_item_id=0');
            }}
        </script>"""
        await page.route(MARKET_PAGE, lambda route: route.fulfill(body=html, content_type="text/html"))
        data = {"retcode": 0, "data": {"crops": [{"item_id": 41, "name": "Test crop", "price": 13}],
                "seeds": [{"item_id": 72, "name": "Blue seed"}], "goods": [None], "visit_code": {"code": "private-fixture"}}}
        await page.route(api, lambda route: route.fulfill(json=data, headers={"access-control-allow-origin": "*"}))
        for kind, item_id in (("crop", 41), ("seed", 0)):
            await page.route(f"{board_api}?type={kind}&filter_item_id={item_id}", lambda route: route.fulfill(
                json={"retcode": 0, "data": {"entries": [], "page_size": 10, "cur_refresh_end_time": "4102444800"}},
                headers={"access-control-allow-origin": "*"}))

    with tempfile.TemporaryDirectory() as root:
        path = Path(root)
        async with async_playwright() as driver:
            async with open_profile(driver, path, channel, headless=True) as owner:
                status = await refresh_once(path, channel, "market")
                assert status["status"] == "profile_in_use", status["status"]
                assert not owner.pages[0].is_closed()
        (path / "shop.json").write_text(json.dumps({"observed_at": "2026-01-01T00:00:00Z", "source": "Starmigo",
            "kind": "shop", "facts": {"crops": [{"id": 41, "name": "Test crop", "unit_price": 7}],
                                      "seeds": [{"id": 71, "name": "Red seed"}], "goods": [{"id": 81, "name": "Pot"}]}}))
        (path / "browser").mkdir(exist_ok=True)
        async def fixture_collect(*args, **kwargs):
            return await collect(*args, **kwargs, fixture=fixture)
        with patch("petit_mcp.connect.collect", side_effect=fixture_collect):
            completed = []
            receipt = await refresh_once(path, channel, "market", completed_readings=completed)
        assert receipt["status"] == "refreshed" and receipt["last_success_at"] == receipt["finished_at"]
        fresh = {reading["kind"]: reading for reading in completed}
        assert set(fresh) == {"shop", "crop_list", "seed_list"}
        assert fresh["crop_list"]["facts"]["filter_item_id"] == "41"
        assert fresh["seed_list"]["facts"]["filter_item_id"] == "0"
        assert fresh["crop_list"]["facts"]["board_refresh_end_unix"] == 4102444800
        assert fresh["shop"]["facts"]["crops"][0]["unit_price"] == 13
        content = (path / "shop.json").read_text(encoding="utf-8")
        assert "private-fixture" not in content
        assert json.loads(content)["facts"]["crops"][0]["unit_price"] == 13
        for filename in ("crop_list.json", "seed_list.json"):
            assert (path / filename).is_file(), f"The current visit missed {filename}"
            assert json.loads((path / filename).read_text())["visit"] == json.loads(content)["visit"]
            assert fresh[Path(filename).stem] == json.loads((path / filename).read_text())
        with Journal(path / "companion.sqlite3").open() as db:
            points = price_history.crop_timeline(price_history.combine(price_history.saved(db)), "41")["timeline"]
            assert [point["unit_bid"] for point in points] == [7, 13]
        with patch("petit_mcp.server.private_dir", return_value=path):
            change = get_shop_stock_changes("seeds")
            assert [r["name"] for r in change["newly_listed"]] == ["Blue seed"]
            assert [r["name"] for r in change["no_longer_listed"]] == ["Red seed"]
            assert get_shop_stock_changes("goods")["unconfirmed_removals"][0]["id"] == "81"

        from petit_mcp.share import fresh_reading, seed_board
        selected = seed_board("garden", fresh["seed_list"])
        with patch("petit_mcp.connect.collect", side_effect=fixture_collect):
            renewed = await fresh_reading(path, selected)
        assert renewed.label == selected.label and renewed.board_observed_at > selected.board_observed_at
        assert renewed.listings == []

    async def login_fixture(page):
        await page.route(CARD_PAGE, lambda route: route.fulfill(content_type="text/html", body="<span>Log In</span>"))
        await page.route(MARKET_PAGE, lambda route: route.fulfill(
            content_type="text/html", body='<div class="pc-guest__btn">Log In</div>'))

    with tempfile.TemporaryDirectory() as root:
        path = Path(root)
        (path / "browser").mkdir()
        async def logged_out(*args, **kwargs):
            return await collect(*args, **kwargs, fixture=login_fixture)
        with patch("petit_mcp.connect.collect", side_effect=logged_out):
            result = await refresh_once(path, channel, "planet_card")
            market = await refresh_once(path, channel, "market")
        assert result["status"] == "sign_in_required" and "HoYoLAB" in result["action"]
        assert market["status"] == "sign_in_required" and "Starmigo" in market["action"]

    async def card_fixture(page, *, displayed_uid=None, roster_only=False):
        prefix = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/"
        bodies = {"role/basicInfo": {"main_land_name": "Test garden", "level": 7},
                  "index": {"codex": {"total_progress": {"cur": 10, "total": 40}}},
                  "npc/basic": {"nap_list": [{"name": "Fixture neighbor"}]}}
        if displayed_uid is not None:
            del bodies["npc/basic"]
            bodies["index"]["npc_list"] = [{"icon": "https://example.test/vale.png", "favor_level": 3}]
            await page.route("https://example.test/**", lambda route: route.abort())
        urls = {prefix + endpoint + "?uid=42&region=fixture": body for endpoint, body in bodies.items()}
        if roster_only:
            urls = {prefix + "npc/basic?uid=43&region=fixture": {"nap_list": [{"name": "Other planet"}]},
                    prefix + "npc/basic?uid=42&region=fixture": {"nap_list": []}}
        async def reply(route):
            await route.fulfill(json={"retcode": 0, "data": urls[route.request.url]},
                                headers={"access-control-allow-origin": "*"})
        await page.route(prefix + "**", reply)
        html = '<meta charset="utf-8"><script>' + ";".join("fetch(" + json.dumps(url) + ")" for url in urls) + "</script>"
        if displayed_uid is not None:
            html += (f'<div class="record-page"><span class="uid-value">UID：{displayed_uid}</span><section><div class="neighbors">'
                     '<div class="neighbor"><img class="neighbor-avatar" src="https://example.test/vale.png?size=80">'
                     '<span class="neighbor-name">Vale</span></div>'
                     '<div hidden class="neighbor"><span class="neighbor-name">Hidden</span></div></div></section></div>')
        await page.route(CARD_PAGE, lambda route: route.fulfill(body=html, content_type="text/html"))

    with tempfile.TemporaryDirectory() as root:
        path = Path(root)
        completed = []
        assert await collect(path, channel, True, page_url=CARD_PAGE, fixture=card_fixture, completed_readings=completed)
        saved = Journal(path / "companion.sqlite3").latest("42", "fixture")
        assert completed == [saved]
        assert saved["facts"]["profile"]["level"] == 7
        assert saved["facts"]["omnidex"]["collected"] == 10
        assert saved["facts"]["neighbors"]["returned_count"] == 1
        from petit_mcp.share import local_card
        selected_roster = local_card(path, "42", "fixture", roster=True)
        assert selected_roster.names == ["Fixture neighbor"]
        async def roster_collect(*args, **kwargs):
            return await collect(*args, **kwargs, fixture=lambda page: card_fixture(page, roster_only=True))
        with patch("petit_mcp.connect.collect", side_effect=roster_collect):
            empty_roster = await fresh_reading(path, selected_roster)
        assert empty_roster.role == selected_roster.role and empty_roster.names == []
        assert empty_roster.observed_at > selected_roster.observed_at

    for selected_uid in ("42", "999"):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            async def display_fixture(page):
                await card_fixture(page, displayed_uid=selected_uid)
            assert await collect(path, channel, True, page_url=CARD_PAGE, fixture=display_fixture)
            snapshot = Journal(path / "companion.sqlite3").latest("42", "fixture")
            if selected_uid == "42":
                assert snapshot["facts"]["neighbors"]["entries"] == [{"name": "Vale", "favor_level": 3}]
                assert "neighbors" not in local_card(path, "42", "fixture").projected_facts()
                selected = local_card(path, "42", "fixture", roster=True)
                async def refresh_display(*args, **kwargs):
                    return await collect(*args, **kwargs, fixture=display_fixture)
                with patch("petit_mcp.connect.collect", side_effect=refresh_display):
                    renewed = await fresh_reading(path, selected)
                assert renewed.names == ["Vale"] and renewed.observed_at > selected.observed_at
            else:
                assert "neighbors" not in snapshot["facts"]

    forwarded = []
    async def check_in_fixture(page):
        test_post = "https://act.hoyolab.com/fixture-submit"
        info = checkin.INFO + "?act_id=e202611201450041"
        async def submit(route):
            forwarded.append(route.request.method)
            await route.fulfill(body="unexpected")
        html = ("<script>(async () => {try {await fetch(" + json.dumps(test_post) +
                ", {method:'POST'})} catch {} await fetch(" + json.dumps(info) + ")})()</script>")
        await page.context.route(test_post, submit)
        await page.context.route(info, lambda route: route.fulfill(json={"retcode": 0, "data": {"is_sign": True,
            "total_sign_day": 3}}, headers={"access-control-allow-origin": "*"}))
        await page.context.route(checkin.PAGE.split("#")[0], lambda route: route.fulfill(body=html, content_type="text/html"))

    with tempfile.TemporaryDirectory() as root:
        (Path(root) / "browser").mkdir()
        read_status = checkin.browser_status
        async def read_fixture(directory, channel):
            return await read_status(directory, channel, fixture=check_in_fixture)
        # A cold browser on a busy test machine may need longer than an agent refresh allows.
        with patch("petit_mcp.checkin.browser_status", side_effect=read_fixture), \
                patch("petit_mcp.checkin.EVENT_TIMEOUT_MS", 60_000):
            observed = await refresh_once(Path(root), channel, "web_check_in")
        assert observed["status"] == "refreshed", observed["status"]
        with Journal(Path(root) / "companion.sqlite3").open() as db:
            reading = checkin.saved(db)
        assert reading["checked_in"] is True and reading["days_claimed"] == 3
        assert not forwarded
        with patch("petit_mcp.checkin.browser_status", return_value={"status": "sign_in_required", "today": None}):
            signed_out = await refresh_once(Path(root), channel, "web_check_in")
        assert signed_out["status"] == "sign_in_required"
        with Journal(Path(root) / "companion.sqlite3").open() as db:
            assert checkin.saved(db) == reading


if __name__ == "__main__":
    asyncio.run(browser_specimen())
