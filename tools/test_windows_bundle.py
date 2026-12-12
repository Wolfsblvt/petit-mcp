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


if __name__ == "__main__":
    runtime = Path(sys.executable).resolve().parent
    entry = runtime.parent / "companion.py"
    if not entry.is_file():
        raise SystemExit("Run this check using Runtime/python.exe from the extracted portable folder.")
    launcher = runpy.run_path(str(entry))
    launcher["load_packages"]()
    if any(not Path(p).resolve().is_relative_to(runtime) for p in sys.path):
        raise SystemExit("The portable runtime is loading a path outside the bundle.")
    from petit_mcp.card import CARD_PAGE
    from petit_mcp.market import MARKET_PAGE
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
        book.save_goal("garden", "Water the garden", 4, 10, False)
        env = {**os.environ, "PETIT_STATE_DIR": state}
        run = subprocess.run([sys.executable, entry, "plan", "--minutes", "15"], env=env, text=True,
                             capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        assert "1. Water the garden" in run.stdout and "Recorded goals use 10 minutes" in run.stdout
        shortcut = entry.parent / "My Play Plan.cmd"
        # Exercise the double-click batch command with its pause satisfied on stdin.
        run = subprocess.run([os.environ["COMSPEC"], "/d", "/c", shortcut.name], cwd=shortcut.parent, env=env,
                             input="\n", text=True, capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        assert "1. Water the garden" in run.stdout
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
                       "facts": {"profile": {"level": 9}}})
        picked = subprocess.run([os.environ["COMSPEC"], "/d", "/c", shortcut.name], cwd=shortcut.parent, env=env,
                                input="2\n\n", text=True, capture_output=True, check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        assert "Planning for UID 42 | server second" in picked.stdout and "1. Water the garden" in picked.stdout
    with tempfile.TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state,
            "PETIT_NTFY_SERVER": "http://127.0.0.1:1", "PETIT_NTFY_TOPIC": "fixture"}), \
            patch.object(sys, "argv", [str(entry), "collector", "--notify-watches"]):
        launcher["main"]()
        assert (Path(state) / "companion.sqlite3").is_file()
    os.environ["PETIT_TEST_WINDOWS_ENTRY"] = str(entry)
    suite = unittest.defaultTestLoader.discover(str(tests), pattern="test_player_journey.py")
    if not unittest.TextTestRunner().run(suite).wasSuccessful():
        raise SystemExit(1)
    asyncio.run(runpy.run_path(str(tests / "test_connector.py"))["browser_specimen"]())
    asyncio.run(runpy.run_path(str(tests / "test_play_plan_view.py"))["browser_specimen"]())
