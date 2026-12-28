"""Exercise the saved chat and request evidence through the private MCP and backup entry points."""

from datetime import UTC, date, datetime, timedelta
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
    async def test_private_wardrobe_guide_is_discoverable_without_a_planet(self):
        tool = "get_neighbor_wardrobe_guide"
        with TemporaryDirectory() as temp:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": temp})
            async with stdio_client(params) as pipes, ClientSession(*pipes) as session:
                initialized = await session.initialize()
                self.assertIn(tool, initialized.instructions or "")
                result = await session.call_tool(tool, {"topic": "clothing_gifts"})
                self.assertFalse(result.isError, result.content)
                answer = result.structuredContent
                self.assertEqual(answer["topic"], "clothing_gifts")
                self.assertTrue(answer["uses_daily_gift"])
                checked_on = date.fromisoformat(answer["checked_on"])
                self.assertTrue(answer["sources"])
                for source in answer["sources"]:
                    self.assertLessEqual(date.fromisoformat(source["updated_on"]), checked_on)
                self.assertTrue((await session.call_tool(tool, {"topic": "unknown"})).isError)

    async def test_saved_snowfall_v26_round_trip_and_invitation_over_stdio(self):
        role = {"uid": "42", "server": "garden"}
        entry = {**role, "report_id": str(uuid4()), "report": {"type": "snowfall", "neighbor": "Heyu",
                 "source": "screenshot", "completed_stage": 0, "has_travel_pass": False,
                 "starsea_encounters": 2, "bond_level": 2}}
        with TemporaryDirectory() as temp:
            path = Path(temp) / "player.json"
            path.write_text(json.dumps(neighbor_report_packet([entry])), encoding="utf-8")
            packet = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(packet["format"], "petit-player-v26")
            packet["format"] = "petit-player-v25"
            old_path = Path(temp) / "old.json"
            old_path.write_text(json.dumps(packet), encoding="utf-8")
            state = Path(temp) / "player"
            with self.assertRaisesRegex(ValueError, "version 26"):
                restore_player(old_path, state)
            self.assertFalse(state.exists())
            self.assertEqual(import_neighbor_reports(path, state, ("42", "garden"))["added"], 1)
            self.assertEqual(import_neighbor_reports(path, state, ("42", "garden"))["already_present"], 1)
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": str(state)})
            async with stdio_client(params) as pipes, ClientSession(*pipes) as session:
                await session.initialize()
                selection = {"planet": role, "saved_report_id": entry["report_id"]}
                result = await session.call_tool("plan_snowfall_invitation", selection)
                self.assertFalse(result.isError, result.content)
                answer = json.loads(result.content[0].text)
                self.assertEqual(answer["saved_report"], entry)
                self.assertEqual(answer["snowfall_invitation"]["status"], "check_progress")
                self.assertIsNone(answer["snowfall_invitation"]["report_as_of"])
                for args in ({**selection, "planet": {**role, "uid": "43"}}, {**selection, "bond_level": 0},
                             {**selection, "neighbor": "Rebella"}, {"saved_report_id": entry["report_id"]}):
                    self.assertTrue((await session.call_tool("plan_snowfall_invitation", args)).isError)
                dated = {**entry["report"], "observed_at": "2026-12-11T09:00:00.123456789+08:00"}
                wrong = await session.call_tool("record_neighbor_report", {**entry,
                    "report": {**dated, "neighbor": "Rebella"}, "replacing": entry["report"]})
                self.assertTrue(wrong.isError)
                corrected = await session.call_tool("record_neighbor_report", {**entry, "report": dated, "replacing": entry["report"]})
                self.assertFalse(corrected.isError, corrected.content)
                listed = await session.call_tool("list_neighbor_reports", {**role, "report_type": "snowfall"})
                self.assertFalse(listed.isError, listed.content)
                self.assertEqual(json.loads(listed.content[0].text)["reports"], [{**entry, "report": dated}])
            exported = Path(temp) / "export.json"
            export_player(state, exported)
            self.assertEqual(json.loads(exported.read_text(encoding="utf-8"))["neighbor_reports"], [{**entry, "report": dated}])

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
