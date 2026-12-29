"""Use the extracted runtime to exercise its normal player entry and an isolated Edge fixture."""

import asyncio
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, patch


def check_workspace_preview(launcher, entry):
    from petit_mcp.journal import Journal

    with tempfile.TemporaryDirectory() as state:
        root = Path(state)
        book = Journal(root / "companion.sqlite3")
        observed = "2026-03-01T10:00:00Z"
        role = {"uid": "42", "server": "test"}
        book.remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": observed,
                       "facts": {"profile": {"level": 7}, "neighbors": {"entries": [{"name": "Fixture neighbor"}]}}})
        (root / "shop.json").write_text(json.dumps({"source": "Starmigo", "kind": "shop", "observed_at": observed,
                                                  "visit": "fixture", "facts": {"goods": [], "crops": []}}), encoding="utf-8")
        (root / "crop_list.json").write_text(json.dumps({"source": "Starmigo", "kind": "crop_list",
            "observed_at": observed, "visit": "fixture", "facts": {"entries": [{"visit_code": "fixture-buyer"}]}}),
            encoding="utf-8")
        server = "https://workspace.example.test/mcp"
        (root / "seed_list.json").write_text(json.dumps({"source": "Starmigo", "kind": "seed_list",
            "observed_at": observed, "facts": {"entries": [{"name": "Seed", "visit_code": "fixture-seeds"}]}}), encoding="utf-8")
        for replies, expected in [(["1", server], ["--uid", "42", "--region", "test"]),
                                  (["2", server], ["--uid", "42", "--region", "test", "--neighbor-roster"]),
                                  (["3", "garden", server], ["--home-shop", "garden"]),
                                  (["4", "garden", server], ["--crop-board", "garden"]),
                                  (["5", "garden", server], ["--seed-board", "garden"])]:
            with patch("builtins.input", side_effect=replies):
                args = launcher["choose_share"](root)
            assert args == ["--server", server, *expected]
            preview = subprocess.run([sys.executable, str(entry), "share", *args, "--preview"],
                                     env={**os.environ, "PETIT_STATE_DIR": state}, check=True, capture_output=True,
                                     text=True, creationflags=subprocess.CREATE_NO_WINDOW)
            assert preview.stdout.strip().endswith("preview")
            assert ("fixture-buyer" in preview.stdout) == ("--crop-board" in expected)
            assert ("fixture-seeds" in preview.stdout) == ("--seed-board" in expected)
            assert ("Fixture neighbor" in preview.stdout) == ("--neighbor-roster" in expected)
        assert not (root / "community-login.sqlite3").exists()


if __name__ == "__main__":
    runtime = Path(sys.executable).resolve().parent
    entry = runtime.parent / "companion.py"
    if not entry.is_file():
        raise SystemExit("Run this check using Runtime/python.exe from the extracted portable folder.")
    launcher = runpy.run_path(str(entry))
    launcher["load_packages"]()
    if any(not Path(p).resolve().is_relative_to(runtime) for p in sys.path):
        raise SystemExit("The portable runtime is loading a path outside the bundle.")
    check_workspace_preview(launcher, entry)
    from petit_mcp.card import CARD_PAGE
    from petit_mcp.market import MARKET_PAGE
    from petit_mcp.launch_rewards import guide as launch_rewards
    from petit_mcp.neighbors import category_hints
    assert category_hints("heyu")["likes"]
    assert launch_rewards()["events"]
    with tempfile.TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
            patch.object(sys, "argv", [str(entry), "connect"]), \
            patch("petit_mcp.connect.collect", new_callable=AsyncMock, return_value=True) as visit:
        launcher["main"]()
        calls = visit.await_args_list
        assert [call.kwargs["page_url"] for call in calls] == [MARKET_PAGE, CARD_PAGE]
        assert all(call.args == (Path(state).resolve(), "msedge", False) for call in calls)
    tests = Path(__file__).resolve().parents[1] / "tests"
    with tempfile.TemporaryDirectory() as state:
        from petit_mcp.journal import Journal
        book = Journal(Path(state) / "companion.sqlite3")
        env = {**os.environ, "PETIT_STATE_DIR": state}
        shortcut = entry.parent / "My Play Plan.cmd"
        started = subprocess.run([os.environ["COMSPEC"], "/d", "/c", shortcut.name], cwd=shortcut.parent, env=env,
                                 input="add\nWater the garden\n10\n4\nBehind the shed\n\n", text=True,
                                 capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        assert "1. Water the garden" in started.stdout and "Behind the shed" in started.stdout
        assert len(book.list_goals()) == 1
        practice = subprocess.run([os.environ["COMSPEC"], "/d", "/c", "Try a Sample Planet.cmd"],
                                  cwd=shortcut.parent, env=env, input="skip\nchanges\nround\nvisited 1\n\n",
                                  text=True, capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        assert "1. Make a cake" in practice.stdout and "Newly listed: Dawn" in practice.stdout
        assert "Recorded a visit to Cove" in practice.stdout and "Behind the shed" not in practice.stdout
        assert not book.planning_roles() and len(book.list_goals()) == 1
        run = subprocess.run([sys.executable, entry, "plan", "--minutes", "15"], env=env, text=True,
                             capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        assert "1. Water the garden" in run.stdout and "Recorded goals use 10 minutes" in run.stdout
        # Exercise the double-click session through its ordinary input prompts.
        run = subprocess.run([os.environ["COMSPEC"], "/d", "/c", shortcut.name], cwd=shortcut.parent, env=env,
                             input="15\nskip\nback 1\nestimate\n1\n4\nestimate off\n\n", text=True, capture_output=True, check=True,
                             creationflags=subprocess.CREATE_NO_WINDOW)
        assert run.stdout.count("Skipped this visit: Water the garden | back 1") == 1
        assert run.stdout.count("Your session: 15 minutes. Recorded goals use 10 minutes.") == 3
        assert "Your session: 15 minutes. Recorded goals use 4 minutes." in run.stdout
        assert "1. Water the garden" in run.stdout.rsplit("Your Petit Planet play plan", 1)[-1]
        role = {"uid": "42", "server": "fixture"}
        book.remember({"role": role, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                       "facts": {"profile": {"level": 5}}})
        exported = subprocess.run([sys.executable, entry, "export-readings", "--uid", "42", "--server", "fixture", "--stdout"],
                                  env=env, text=True, capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        packet = json.loads(exported.stdout)
        assert [row["role"] for row in packet["observations"]] == [role]
        assert "goals" not in packet
        book.remember({"role": role, "source": "card", "observed_at": "2026-03-03T10:00:00Z",
                       "facts": {"profile": {"level": 7}}})
        returned = subprocess.run([sys.executable, entry, "plan", "changes", "--since", "2026-03-02T10:00:00Z"],
                                  env=env, text=True, capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        assert "Profile / Level: 5 to 7" in returned.stdout and "No saved crop bid reading" in returned.stdout
        book.remember({"role": {**role, "server": "second"}, "source": "card", "observed_at": "2026-03-03T10:00:00Z",
                       "facts": {"profile": {"level": 9}, "omnidex": {"categories": []}}})
        picked = subprocess.run([os.environ["COMSPEC"], "/d", "/c", shortcut.name], cwd=shortcut.parent, env=env,
                                input=("2\n15\nkitchen\nid crop.1 0\nbag\ndishes\n\nfinish\nundo\nchanges\ndates\nchanges 2026-03-02 09:00\n"
                                       "collect list\n1\nMoth\nMOTH\nKoi\n\n1\ncollect list\n1\nKoi\n\n2\n\n"),
                                text=True, capture_output=True, check=True,
                                creationflags=subprocess.CREATE_NO_WINDOW)
        assert "Planning for UID 42 | server second" in picked.stdout and "1. Water the garden" in picked.stdout
        assert "Kitchen | UID 42 | server second" in picked.stdout and "crop.1 | 0 | player_report" in picked.stdout
        assert "Record a positive count" in picked.stdout
        assert book.ingredient_counts("42", "second")[0]["quantity"] == 0
        assert "Finished Water the garden." in picked.stdout and "Your session: 5 minutes" in picked.stdout
        assert "Reopened Water the garden." in picked.stdout and "Changes in your saved readings" in picked.stdout
        assert "Latest saved readings for UID 42 | server second" in picked.stdout
        assert "Omnidex categories (empty)" in picked.stdout
        assert "Requested since 2026-03-02 09:00" in picked.stdout
        assert "Profile / Level: 5 to 7" not in picked.stdout
        assert "Kept existing report | Koi" in picked.stdout
        saved = book.collection_entries("42", "second", None, "creatures", 25, 0)
        assert [(row["name"], row["state"]) for row in saved["entries"]] == [("Moth", "wanted"), ("Koi", "wanted")]
        assert not book.collection_entries("42", "fixture", None, None, 25, 0)["entries"]
    with tempfile.TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state,
            "PETIT_NTFY_SERVER": "http://127.0.0.1:1", "PETIT_NTFY_TOPIC": "fixture"}), \
            patch.object(sys, "argv", [str(entry), "collector", "--notify-watches"]):
        launcher["main"]()
        assert (Path(state) / "companion.sqlite3").is_file()
    os.environ["PETIT_TEST_WINDOWS_ENTRY"] = str(entry)
    suite = unittest.defaultTestLoader.discover(str(tests), pattern="test_player_journey.py")
    suite.addTests(unittest.defaultTestLoader.discover(str(tests), pattern="test_sample_mcp.py"))
    if not unittest.TextTestRunner().run(suite).wasSuccessful():
        raise SystemExit(1)
    asyncio.run(runpy.run_path(str(tests / "test_connector.py"))["browser_specimen"]())
    cards = runpy.run_path(str(tests / "test_play_plan_view.py"))
    asyncio.run(cards["browser_specimen"]())
    asyncio.run(cards["gift_browser_specimen"]())
    asyncio.run(cards["calendar_browser_specimen"]())
    asyncio.run(cards["kept_page_browser_specimen"]())
