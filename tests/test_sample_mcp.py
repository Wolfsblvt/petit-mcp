"""Exercise the practice journal over an actual MCP stdio connection."""

from contextlib import asynccontextmanager
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from petit_mcp.journal import Journal


@asynccontextmanager
async def connect(directory, *options):
    entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
    args = [entry, "serve"] if entry else ["-m", "petit_mcp.stdio"]
    params = StdioServerParameters(command=sys.executable, args=[*args, *options],
                                   env={"PETIT_STATE_DIR": directory})
    async with stdio_client(params) as streams, ClientSession(*streams) as client:
        yield client, await client.initialize()


class PracticeServerTests(unittest.IsolatedAsyncioTestCase):
    async def test_practice_restarts_and_keeps_the_players_journal_separate(self):
        with TemporaryDirectory() as state:
            path = Path(state) / "companion.sqlite3"
            Journal(path).save_goal("private", "Plant beans", 3, 5, False)
            before = path.read_bytes()
            async with connect(state, "--sample") as (client, hello):
                self.assertEqual(hello.serverInfo.name, "Petit Planet (sample)")
                self.assertIn("fictional", hello.instructions)
                self.assertNotIn("refresh_player_data", {tool.name for tool in (await client.list_tools()).tools})
                status = json.loads((await client.call_tool("get_connection_status")).content[0].text)
                self.assertEqual(status["status"], "sample")
                self.assertEqual([role["server"] for role in status["roles"]], ["sample"])
                snapshot = json.loads((await client.call_tool("get_planet_snapshot")).content[0].text)
                self.assertEqual(snapshot["facts"]["profile"]["level"], 9)
                role = {"uid": "42", "server": "sample"}
                gifts = await client.call_tool("plan_neighbor_gift_round", role)
                self.assertEqual(gifts.structuredContent["packing_list"][0]["pack_quantity"], 3)
                week = await client.call_tool("plan_resident_birthdays", {**role, "starting": "2026-12-31"})
                self.assertEqual(week.structuredContent["packing_list"][0]["pack_quantity"], 2)
                self.assertEqual(week.structuredContent["gift_reference"]["source"], "Fictional sample calendar")
                self.assertEqual([s["name"] for s in week.structuredContent["suggestions"]], ["Cove", "Dawn"])
                gift_request = {"slug": "sample-cove", "candidates": ["crop.1", "item.2"]}
                comparison = await client.call_tool("show_neighbor_gift_comparison", gift_request)
                self.assertEqual(comparison.structuredContent["gifts"]["loved"][0]["name"], "Wheat")
                self.assertEqual(comparison.structuredContent["gifts"]["unlisted"], [{"id": "item.2"}])
                refreshed = await client.call_tool("plan_neighbor_visit", gift_request)
                self.assertEqual(refreshed.structuredContent["gifts"], comparison.structuredContent["gifts"])
                self.assertIn("fictional", (await client.read_resource("petit://guide")).contents[0].text)
                cards = [r for r in (await client.list_resources()).resources if r.uri.scheme == "ui"]
                self.assertTrue(cards)
                for card in cards:
                    self.assertIn("Sample planet.", (await client.read_resource(card.uri)).contents[0].text)

                async def plan(**choices):
                    result = await client.call_tool("what_should_i_do_next", choices)
                    self.assertFalse(result.isError, result.content)
                    return result.structuredContent["session_plan"]["ordered_goal_ids"]

                self.assertEqual(await plan(), ["orchard"])
                self.assertEqual(await plan(skip_goal_ids=["orchard"]), ["cake"])
                self.assertEqual(await plan(minutes=18), ["orchard", "cake"])
                bids = await client.call_tool("list_crop_watches", {"crop": "Wheat", "minimum_unit_bid": 20})
                preview = bids.structuredContent["preview"]
                self.assertEqual((preview["unit_bid"], preview["backup_buyer"]["unit_bid"]), (22, 20))
                await client.call_tool("edit_goal", {"id": "orchard", "changes": {"done": True}})
                self.assertEqual(await plan(), ["cake"])

            async with connect(state, "--sample") as (client, _):
                goals = (await client.call_tool("list_goals")).structuredContent["goals"]
                self.assertEqual({g["id"] for g in goals if not g["done"]}, {"orchard", "cake"})
            self.assertEqual(path.read_bytes(), before)

            async with connect(state) as (client, hello):
                self.assertEqual(hello.serverInfo.name, "Petit Planet")
                self.assertIn("refresh_player_data", {tool.name for tool in (await client.list_tools()).tools})
                goals = (await client.call_tool("list_goals")).structuredContent["goals"]
                self.assertEqual([g["id"] for g in goals], ["private"])
