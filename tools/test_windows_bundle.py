"""Use the extracted runtime to exercise its normal player entry and an isolated Edge fixture."""

import asyncio
import os
from pathlib import Path
import runpy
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
