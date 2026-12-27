"""Exercise the saved chat and request evidence through the private MCP and backup entry points."""

from datetime import UTC, datetime, timedelta
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from uuid import uuid4

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from petit_mcp import before_reset, neighbor_reports
from petit_mcp.journal import Journal
from petit_mcp.transfer import export_player, import_neighbor_reports, neighbor_report_packet, restore_player


class NeighborReports(unittest.IsolatedAsyncioTestCase):
    async def test_private_tools_keep_game_day_visits_and_request_reports_separate(self):
        role = {"uid": "42", "server": "garden"}
        chat_id, request_id = str(uuid4()), str(uuid4())
        game_now = datetime.now(UTC)
        stamp = (game_now - timedelta(minutes=5)).isoformat()
        next_reset = (game_now + timedelta(hours=2)).isoformat()
        chat = {"type": "chat", "name": "Rowan", "chatted_at": stamp, "source": "screenshot"}
        request = {"type": "request", "neighbor": "Rowan", "objective": "Bring one brass bell", "kind": "request",
                   "status": "open", "source": "player_report"}
        chat_args = {**role, "report_id": chat_id, "report": chat}
        request_args = {**role, "report_id": request_id, "report": request}

        with TemporaryDirectory() as temp:
            state = Path(temp) / "player"
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": str(state)})
            async with stdio_client(params) as pipes, ClientSession(*pipes) as session:
                initialized = await session.initialize()
                self.assertIn("plan_neighbor_chats", initialized.instructions or "")

                async def answer(tool, args):
                    result = await session.call_tool(tool, args)
                    self.assertFalse(result.isError, result.content)
                    return json.loads(result.content[0].text)

                check = {**role, "candidates": ["Rowan"], "clock": {"next_reset_at": next_reset}}
                await answer("record_neighbor_visit", {**role, "name": "Rowan", "visited_at": stamp, "gift": "Pear"})
                self.assertEqual((await answer("plan_neighbor_chats", check))["stops"][0]["status"], "unreported")
                self.assertEqual((await answer("record_neighbor_report", chat_args))["status"], "recorded")
                self.assertEqual((await answer("record_neighbor_report", request_args))["status"], "recorded")
                self.assertEqual((await answer("record_neighbor_report", request_args))["status"], "recorded")
                self.assertEqual((await answer("plan_neighbor_chats", check))["stops"][0]["status"], "reported_since_reset")
                itinerary = await answer("plan_neighbor_round", {**role, "candidates": ["Rowan"], "since": stamp})
                self.assertEqual(itinerary["reported_open_requests"][0]["report"], request)
                self.assertFalse(itinerary["suggestions"])
                done = {**request, "status": "completed"}
                corrected = await answer("record_neighbor_report", {**request_args, "report": done, "replacing": request})
                self.assertEqual(corrected["status"], "recorded")
                self.assertEqual((await answer("record_neighbor_report", {**request_args, "replacing": request}))["status"], "report_changed")
                self.assertEqual((await answer("list_neighbor_reports", {**role, "uid": "43"}))["reports"], [])
            packet = Path(temp) / "player.json"
            self.assertEqual(export_player(state, packet)["neighbor_reports"], 2)
            restored = Path(temp) / "restored"
            self.assertEqual(restore_player(packet, restored)["neighbor_reports"], 2)
            reports = Journal(restored / "companion.sqlite3").list_neighbor_reports(**role)
            self.assertEqual([row["report"] for row in reports], [chat, done])

    def test_calendar_day_that_spans_reset_remains_uncertain(self):
        now = datetime.fromisoformat("2026-03-08T05:30:00+00:00")
        entry = neighbor_reports.Entry(uid="42", server="garden", report_id=uuid4(),
            report=neighbor_reports.Chat(type="chat", name="Rowan", source="screenshot",
                                         chatted_on="2026-03-08", time_zone="UTC"))
        round = neighbor_reports.chats_for_round([entry.model_dump(mode="json", exclude_none=True)], {}, ["Rowan"],
            before_reset.ClockReport(game_server="europe"), now=now)
        self.assertEqual(round["stops"][0]["status"], "check_time")

    def test_existing_desktop_import_preserves_a_corrected_report(self):
        role = {"uid": "42", "server": "garden"}
        request = neighbor_reports.Request(type="request", neighbor="Rowan", objective="Bring one brass bell",
                                           kind="request", status="open", source="player_report")
        row = neighbor_reports.Entry(**role, report_id=uuid4(), report=request)
        foreign = row.model_copy(update={"uid": "43"})
        with TemporaryDirectory() as temp:
            state = Path(temp) / "player"
            source = Path(temp) / "player.json"
            source.write_text(json.dumps(neighbor_report_packet([item.model_dump(mode="json", exclude_none=True)
                                                               for item in (row, foreign)])), encoding="utf-8")
            self.assertEqual(import_neighbor_reports(source, state, ("42", "garden"))["added"], 1)
            repeated = import_neighbor_reports(source, state, ("42", "garden"))
            self.assertEqual((repeated["already_present"], repeated["other_planet_reports"]), (1, 1))
            book = Journal(state / "companion.sqlite3")
            done = request.model_copy(update={"status": "completed"})
            book.record_neighbor_report(row.model_copy(update={"report": done}), replacing=request)
            conflict = import_neighbor_reports(source, state, ("42", "garden"))
            self.assertEqual(conflict["conflicts"], [{"type": "request", "report_id": str(row.report_id)}])
            self.assertEqual(book.list_neighbor_reports(**role)[0]["report"]["status"], "completed")
