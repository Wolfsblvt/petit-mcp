"""Run a real stdio client through a short player session and a server restart."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from uuid import uuid4

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


class PlayerJourney(unittest.IsolatedAsyncioTestCase):
    async def test_daily_plan_survives_restart(self):
        with tempfile.TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""})
            portable = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
            if portable:
                params.args = [portable, "serve"]
            image = os.environ.get("PETIT_TEST_IMAGE")
            if image:
                # The generated volume belongs only to these two disposable containers.
                volume = f"petit-journey-{uuid4().hex}"
                flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
                subprocess.run(["docker", "volume", "create", volume], check=True, capture_output=True, creationflags=flags)
                self.addCleanup(subprocess.run, ["docker", "volume", "rm", volume], check=True, capture_output=True,
                                creationflags=flags)
                params = StdioServerParameters(command="docker", args=["run", "--rm", "-i", "--network", "none",
                    "--mount", f"type=volume,source={volume},target=/var/lib/petit-planet", image])
            for visit in range(2):
                async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                    await client.initialize()
                    tools = {t.name: t for t in (await client.list_tools()).tools}
                    self.assertIn("get_planet_snapshot", tools)
                    self.assertTrue(tools["search_daily_tasks"].annotations.readOnlyHint)
                    if visit == 0:
                        for name in ("what_should_i_do_next", "get_returning_player_brief", "plan_snowfall_keepsake",
                                     "plan_seed_shopping", "get_web_check_in", "plan_dish_discoveries", "find_dishes_from_my_bag"):
                            view_uri = tools[name].meta["ui"]["resourceUri"]
                            view = (await client.read_resource(view_uri)).contents[0]
                            self.assertEqual(view.mimeType, "text/html;profile=mcp-app")
                            self.assertIn("ui/notifications/tool-result", view.text)
                            self.assertIn(name, view.text)
                        prefs = await client.call_tool("update_play_preferences", {"preferences": {"default_minutes": 15}})
                        self.assertFalse(prefs.isError)
                        wanted = await client.call_tool("record_collection_entry", {"uid": "1", "server": "test",
                            "entry_id": "local.pond-fish", "name": "Pond fish", "state": "wanted", "note": "Try the pond"})
                        self.assertFalse(wanted.isError)
                        self.assertEqual(wanted.structuredContent, json.loads(wanted.content[0].text))
                        self.assertEqual(wanted.structuredContent, {"entry_id": "local.pond-fish", "status": "recorded"})
                        added = await client.call_tool("record_bag_counts", {"uid": "1", "server": "test",
                            "counts": {"crop.1": 0, "forage.2": 3}, "observed_at": "2026-03-01T10:00:00Z"})
                        self.assertFalse(added.isError)
                        invalid = await client.call_tool("record_bag_counts", {"uid": "1", "server": "test",
                            "counts": {"crop.1": 99, "forage.2": -1}})
                        self.assertTrue(invalid.isError)
                        for fields in ({"note": "Start behind the windmill"}, {}):
                            result = await client.call_tool("save_goal", {"id": "garden", "title": "Plan my garden",
                                                                        "minutes": 10, "priority": 5, **fields})
                            self.assertFalse(result.isError)
                        deferred = await client.call_tool("save_goal", {"id": "orchard", "title": "Plant the orchard", "minutes": 8})
                        self.assertFalse(deferred.isError)
                        edited = await client.call_tool("edit_goal", {"id": "garden", "changes": {
                            "minutes": 9, "story_entry": {"kind": "attempt", "text": "  Waited until dusk.  "}}})
                        self.assertFalse(edited.isError)
                        invalid_edit = await client.call_tool("edit_goal", {"id": "garden", "changes": {"priority": 0, "title": "Wrong"}})
                        self.assertTrue(invalid_edit.isError)
                    result = await client.call_tool("what_should_i_do_next", {})
                    counts = await client.call_tool("list_ingredient_counts", {"uid": "1", "server": "test"})
                    self.assertEqual(counts.structuredContent, json.loads(counts.content[0].text))
                    stacks = counts.structuredContent["counts"]
                    self.assertEqual([s["quantity"] for s in stacks], [0, 3])
                    self.assertEqual(stacks[0]["observed_at"], stacks[1]["observed_at"])
                    self.assertFalse(result.isError)
                    answer = json.loads(result.content[0].text)
                    self.assertEqual(answer["session_settings"]["minutes_source"], "saved")
                    self.assertEqual(answer["open_goals"], 2)
                    self.assertEqual(answer["recommendations"][0]["goal_id"], "garden")
                    self.assertEqual(result.structuredContent["recommendations"][0]["note"], "Start behind the windmill")
                    self.assertEqual(answer["recommendations"][1]["note"], "Try the pond")
                    self.assertEqual(answer["session_plan"]["ordered_goal_ids"], ["garden"])
                    self.assertEqual(answer["recommendations"][0]["action"], "Plan my garden")
                    self.assertEqual(answer["recommendations"][0]["estimated_minutes"], 9)
                    self.assertEqual(answer["session_plan"]["remaining_minutes"], 6)
                    self.assertEqual(result.structuredContent["session_plan"]["goals_that_did_not_fit"],
                                     [{"goal_id": "orchard", "title": "Plant the orchard", "estimated_minutes": 8}])
                    shorter = await client.call_tool("what_should_i_do_next", {"visit_estimates": {"orchard": 6, "missing": 1}})
                    self.assertFalse(shorter.isError)
                    self.assertEqual(shorter.structuredContent["visit_estimates"], {"orchard": 6})
                    self.assertEqual(shorter.structuredContent["session_plan"]["ordered_goal_ids"], ["garden", "orchard"])
                    self.assertEqual(shorter.structuredContent["session_plan"]["remaining_minutes"], 0)
                    self.assertIn("for this visit", shorter.structuredContent["recommendations"][1]["reason"])
                    invalid = await client.call_tool("what_should_i_do_next", {"visit_estimates": {"garden": 0}})
                    self.assertTrue(invalid.isError)
                    alternative = await client.call_tool("what_should_i_do_next", {"skip_goal_ids": ["garden", "missing", "garden"]})
                    self.assertFalse(alternative.isError)
                    self.assertEqual(alternative.structuredContent["open_goals"], 2)
                    self.assertEqual(alternative.structuredContent["skipped_goals"], [{"goal_id": "garden", "title": "Plan my garden"}])
                    self.assertEqual(alternative.structuredContent["session_plan"]["ordered_goal_ids"], ["orchard"])
                    self.assertEqual(alternative.structuredContent["session_plan"]["remaining_minutes"], 7)
                    reserved = await client.call_tool("what_should_i_do_next", {"keep_in_bag": {"forage.2": 3}})
                    self.assertFalse(reserved.isError)
                    self.assertEqual(reserved.structuredContent["session_plan"]["ordered_goal_ids"], ["garden"])
                    self.assertEqual(reserved.structuredContent["recorded_harvest"]["status"], "all_reserved")
                    if visit == 1:
                        saved_story = await client.call_tool("list_goals", {"query": "dusk"})
                        self.assertFalse(saved_story.isError)
                        goal, = saved_story.structuredContent["goals"]
                        entry, = goal["story_entries"]
                        self.assertEqual((goal["id"], entry["kind"], entry["text"]), ("garden", "attempt", "Waited until dusk."))
                        role = {"uid": "1", "server": "test"}
                        found = await client.call_tool("set_collection_state", {
                            **role, "entry_id": answer["recommendations"][1]["entry_id"], "state": "discovered"})
                        self.assertFalse(found.isError)
                        self.assertEqual(found.structuredContent, json.loads(found.content[0].text))
                        self.assertEqual(found.structuredContent["status"], "recorded")
                        saved = await client.call_tool("list_collection_entries", {**role, "state": "discovered"})
                        self.assertEqual(json.loads(saved.content[0].text)["entries"][0]["note"], "Try the pond")
                        revised = await client.call_tool("what_should_i_do_next", {})
                        self.assertFalse(any("entry_id" in row for row in revised.structuredContent["recommendations"]))
                        page = await client.call_tool("record_collection_page", {
                            **role, "category": "plants", "state": "wanted", "entries": {"local.fern": "Fern"}})
                        self.assertEqual(page.structuredContent, json.loads(page.content[0].text))
                        self.assertEqual(page.structuredContent["recorded"], ["local.fern"])
                        forgotten = await client.call_tool("forget_collection_entry", {**role, "entry_id": "local.fern"})
                        self.assertEqual(forgotten.structuredContent, json.loads(forgotten.content[0].text))
                        self.assertTrue(forgotten.structuredContent["removed"])
                        self.assertEqual(forgotten.structuredContent["entry_id"], "local.fern")
                        undo = {**role, "entry_id": "local.fern", "undo_id": forgotten.structuredContent["undo_id"]}
                        restored = await client.call_tool("undo_collection_forget", undo)
                        self.assertEqual(restored.structuredContent["status"], "restored")
                        self.assertEqual((await client.call_tool("undo_collection_forget", undo))
                                         .structuredContent["status"], "not_undoable")
                    status = await client.call_tool("get_planet_snapshot", {})
                    self.assertEqual(json.loads(status.content[0].text)["status"], "not_connected")
                    self.assertFalse((await client.call_tool("compare_crop_bids", {"crop": "Test crop", "quantity": 8, "currency": "test", "home_unit_bid": 32, "visiting_unit_bid": 45})).isError)
                    self.assertTrue((await client.call_tool("save_goal", {"id": "bad", "title": "Invalid priority", "priority": 9})).isError)
