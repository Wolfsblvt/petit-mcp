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

from petit_mcp.cooking_progress import CookingReport
from petit_mcp.journal import Journal
from petit_mcp.transfer import export_player, restore_player


@asynccontextmanager
async def connect(directory, *options):
    entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
    args = [entry, "serve"] if entry else ["-m", "petit_mcp.stdio"]
    params = StdioServerParameters(command=sys.executable, args=[*args, *options],
                                   env={"PETIT_STATE_DIR": directory, "PETIT_HOYOLAB_SESSION": ""})
    async with stdio_client(params) as streams, ClientSession(*streams) as client:
        yield client, await client.initialize()


@asynccontextmanager
async def connect_gift_fixture(directory):
    """Use the normal persistent stdio server with a deterministic public catalogue substitute."""
    script = '''
import runpy
import sys
from unittest.mock import patch

entry = sys.argv[1] if len(sys.argv) > 1 else None
launcher = runpy.run_path(entry) if entry else None
if launcher:
    launcher["load_packages"]()

from petit_mcp import sample, stdio

async def fetch(path, **params):
    if path == "/neighbor":
        return sample.resident_guide()
    if path == "/search-index":
        return {"status": "ok", "data": []}
    raise AssertionError(path)

async def detail(kind, slug, language):
    assert kind == "neighbor"
    return sample.resident_guide(slug)

async def describe(refs, language, **kwargs):
    return {ref["id"]: {"id": ref["id"], "name": ref["name"]["eng"]} for ref in refs}

with patch("petit_mcp.catalogue.fetch", fetch), patch("petit_mcp.catalogue.detail", detail), \\
        patch("petit_mcp.catalogue.describe_items", describe):
    if launcher:
        sys.argv = [entry, "serve"]
        launcher["main"]()
    else:
        stdio.main([])
'''
    entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
    args = ["-c", script, entry] if entry else ["-c", script]
    params = StdioServerParameters(command=sys.executable, args=args,
                                   env={"PETIT_STATE_DIR": directory, "PETIT_HOYOLAB_SESSION": ""})
    async with stdio_client(params) as streams, ClientSession(*streams) as client:
        yield client, await client.initialize()


class PracticeServerTests(unittest.IsolatedAsyncioTestCase):
    async def test_fresh_mcp_client_gets_both_human_friend_gift_answers_offline(self):
        with TemporaryDirectory() as state:
            async with connect(state) as (client, _):
                for query, language, expected in (
                        ("Could a Friendship Surprise Box hold one specific piece of furniture?", "eng", "random"),
                        ("Why is my friend's Gift Table missing?", "eng", "For a Brand-New Planet Station"),
                        ("Kann eine Freundschafts-Überraschungsbox ein bestimmtes Möbelstück enthalten?", "deu", "zufällig"),
                        ("Warum fehlt der Geschenketisch meines Freundes?", "deu", "brandneue Planetenstation")):
                    with self.subTest(query=query):
                        result = await client.call_tool("search_game_guides", {"query": query, "language": language})
                        self.assertFalse(result.isError, result.content)
                        guide = result.structuredContent
                        self.assertEqual(guide["source"], "Bundled community guide")
                        self.assertEqual(guide["passages"][0]["language"], language)
                        self.assertIn(expected.casefold(), guide["passages"][0]["excerpt"].casefold())

    async def test_fresh_mcp_player_gets_specific_gift_and_missing_gift_table_guidance(self):
        with TemporaryDirectory() as state:
            async with connect(state, "--sample") as (client, _):
                result = await client.call_tool("plan_friend_visit", {
                    "uid": "42", "server": "sample", "part": "visiting", "language": "en",
                    "said_counts": [],
                })
                self.assertFalse(result.isError, result.content)
                steps = str(result.structuredContent["steps"])
                for fact in ("specific gift", "flower", "random", "furniture or clothes", "Neighbor gift wrap",
                             "Gift Table is missing", "For a Brand-New Planet Station", "station is rebuilt",
                             "Welcome Gift Stand"):
                    self.assertIn(fact.casefold(), steps.casefold())
                self.assertIn("https://gamenavi.net/petit-planet/guides/friendship-surprise-box/",
                              result.structuredContent["sources"])

    async def test_offline_sample_packs_gifts_and_prices_only_the_exact_wheat_surplus(self):
        with TemporaryDirectory() as state:
            async with connect(state, "--sample") as (client, _):
                result = await client.call_tool("what_should_i_do_next", {
                    "uid": "42", "server": "sample", "visits_since": "2026-12-31T10:00:00+00:00",
                    "pack_round_gifts": True,
                })
                self.assertFalse(result.isError, result.content)
                harvest = result.structuredContent["recorded_harvest"]
                wheat, = harvest["stacks"]
                self.assertEqual((wheat["item_id"], wheat["quantity"], wheat["keep_quantity"],
                                  wheat["available_to_sell"], wheat["status"]),
                                 ("crop.1", 4, 3, 1, "priced"))
                self.assertEqual(harvest["unmatched_crop_ids"], [])
                self.assertEqual(harvest["catalogue"]["source"], "Fictional sample grade table")
                self.assertEqual(harvest["sale"]["home"]["total_proceeds"], 17)
                self.assertEqual(harvest["sale"]["complete_trips"][0]["total_proceeds"], 22)

    async def test_common_questions_reach_their_planner_in_a_shortened_introduction(self):
        # A client was observed passing on only the first 4,000 characters.
        with TemporaryDirectory() as state:
            async with connect(state) as (client, hello):
                offered = {tool.name for tool in (await client.list_tools()).tools}
        opening = hello.instructions[:2000]
        for tool in ("list_planets", "plan_earn_dough", "plan_achievements", "plan_neighbor_bonds", "what_should_i_do_next", "plan_neighbor_gift_round", "plan_cooking_progress",
                     "find_dishes_from_my_bag", "resolve_quest_dish", "plan_crop_breeding", "plan_flower_breeding", "plan_hair_dye", "plan_before_reset",
                     "record_cooking_report", "record_named_bag_counts", "record_neighbor_visit", "remember_journal_page",
                     "suggest_journal_outing", "plan_crafting_session", "browse_shops", "plan_starsea_voyage",
                     "plan_friend_visit", "find_what_is_special", "plan_bigger_project",
                     "identify_what_i_found", "find_creature_homes", "correct_journal_page"):
            with self.subTest(tool=tool):
                self.assertIn(tool, opening)
                self.assertIn(tool, offered)

    async def test_reported_gift_memory_and_varied_round_over_mcp(self):
        with TemporaryDirectory() as state:
            role = {"uid": "42", "server": "sample"}
            yesterday = "2026-03-01T10:00:00Z"
            today = "2026-03-02T10:00:00Z"
            async with connect(state, "--sample") as (client, hello):
                self.assertIn("record_neighbor_visit", hello.instructions)
                async def call(name, args):
                    result = await client.call_tool(name, args)
                    self.assertFalse(result.isError, result.content)
                    return result.structuredContent or json.loads(result.content[0].text)

                await call("record_neighbor_visit", {**role, "name": "Cove", "visited_at": yesterday, "gift": "Wheat"})
                await call("record_neighbor_visit", {**role, "name": "Cove", "visited_at": today})
                await call("record_neighbor_visit", {"uid": "42", "server": "other", "name": "Cove",
                                                      "visited_at": yesterday, "gift": "Sample beans"})
                await call("record_ingredient_count", {**role, "item_id": "crop.2", "quantity": 8, "observed_at": today})
                result = await call("plan_neighbor_gift_round", {**role, "gifted_since": today, "keep_in_bag": {"crop.2": 2}})
                cove = next(stop for stop in result["suggestions"] if stop["name"] == "Cove")
                self.assertEqual(cove["last_reported_gift"]["gift"], "Wheat")
                self.assertEqual(cove["gift"]["id"], "crop.2")
                self.assertEqual(cove["gift"]["remaining_after_round"], 7)
                self.assertEqual(result["already_gifted_count"], 0)
                self.assertGreaterEqual(len(cove["recorded_choices"]), 2)
                other = await call("list_neighbor_visits", {"uid": "42", "server": "other"})
                self.assertEqual(other["visits"][0]["gift"], "Sample beans")
                await call("forget_neighbor_visit", {**role, "name": "Cove", "visited_at": yesterday})
                solo = await call("plan_neighbor_gift_from_journal", {**role, "slug": "sample-cove"})
                self.assertIsNone(solo["last_reported_gift"])

    async def test_report_survives_new_private_mcp_session(self):
        with TemporaryDirectory() as state:
            role = {"uid": "42", "server": "one"}
            today = "2026-03-02T10:00:00Z"
            book = Journal(Path(state) / "companion.sqlite3")
            book.remember({"role": role, "source": "Fictional Card", "observed_at": today,
                           "facts": {"neighbors": {"entries": [{"name": name} for name in ("Cove", "Dawn", "Vale")]}}})
            async with connect_gift_fixture(state) as (client, hello):
                self.assertIn("record_neighbor_visit", hello.instructions)
                result = await client.call_tool("record_neighbor_visit", {**role, "name": "Cove", "gift": "Wheat",
                                                "gifted_on": "2026-03-01", "time_zone": "America/New_York"})
                self.assertFalse(result.isError, result.content)
                for which, item, amount in ((role, "crop.1", 12), (role, "crop.2", 4),
                                           ({"uid": "43", "server": "two"}, "crop.2", 1)):
                    result = await client.call_tool("record_ingredient_count", {**which, "item_id": item,
                                              "quantity": amount, "observed_at": today})
                    self.assertFalse(result.isError, result.content)
            async with connect_gift_fixture(state) as (client, _):
                reserves = {"crop.1": 2, "crop.2": 1}
                result = await client.call_tool("plan_neighbor_gift_round", {**role, "gifted_since": today,
                                                                            "keep_in_bag": reserves})
                self.assertFalse(result.isError, result.content)
                stops = {stop["name"]: stop for stop in result.structuredContent["suggestions"]}
                self.assertEqual(stops["Cove"]["last_reported_gift"]["gift"], "Wheat")
                self.assertEqual(stops["Cove"]["last_reported_gift"]["gifted_on"], "2026-03-01")
                self.assertNotIn("visited_at", stops["Cove"]["last_reported_gift"])
                self.assertEqual(stops["Cove"]["gift"]["id"], "crop.1")
                self.assertEqual(stops["Dawn"]["gift"]["id"], "crop.1")
                self.assertEqual(stops["Vale"]["gift"]["id"], "crop.1")
                choices = stops["Cove"]["gift_options"]
                self.assertEqual(choices["surplus_first"]["id"], "crop.1")
                self.assertTrue(choices["surplus_first"]["repeats_last_reported_gift"])
                self.assertEqual(choices["variety_first"]["id"], "crop.2")
                self.assertEqual(choices["variety_first"]["remaining_if_substituted"], 3)
                self.assertEqual(choices["variety_first"]["reserved_quantity"], 1)
                self.assertEqual(result.structuredContent["remaining_counts"]["crop.2"]["quantity"], 4)
                self.assertNotIn("gift_options", stops["Dawn"])
                solo = await client.call_tool("plan_neighbor_gift_from_journal", {**role, "slug": "sample-cove",
                                                                                 "keep_in_bag": reserves})
                self.assertFalse(solo.isError, solo.content)
                self.assertEqual(solo.structuredContent["gift_options"]["variety_first"]["id"], "crop.2")
                self.assertEqual(solo.structuredContent["gift_options"]["surplus_first"]["id"], "crop.1")
                later_gift = await client.call_tool("record_neighbor_visit", {**role, "name": "Dawn",
                    "visited_at": "2026-03-02T11:00:00Z", "gift": "Sample beans"})
                self.assertFalse(later_gift.isError, later_gift.content)
                stale = await client.call_tool("plan_neighbor_gift_from_journal", {**role, "slug": "sample-cove"})
                self.assertFalse(stale.isError, stale.content)
                self.assertNotIn("gift_options", stale.structuredContent)
                beans = next(gift for gift in stale.structuredContent["recorded_choices"] if gift["id"] == "crop.2")
                self.assertIn("recount", beans)
                other = await client.call_tool("plan_neighbor_gift_round", {"uid": "43", "server": "two", "candidates": ["Cove"]})
                self.assertFalse(other.isError, other.content)
                self.assertIsNone(other.structuredContent["suggestions"][0]["last_reported_gift"])
                self.assertEqual(other.structuredContent["remaining_counts"]["crop.2"]["quantity"], 0)

    async def test_gift_day_preserves_cutoff_order_and_backup(self):
        role = {"uid": "42", "server": "one"}
        day = {**role, "name": "Cove", "gifted_on": "2026-03-08", "time_zone": "America/New_York"}
        exact_at = "2026-03-08T18:00:00Z"
        with TemporaryDirectory() as root:
            state = Path(root) / "player"
            book = Journal(state / "companion.sqlite3")
            book.record_cooking_report(CookingReport(**role, report_id="cooking", observed_at=exact_at, chef_level=6))

            async def tool(client, name, args):
                result = await client.call_tool(name, args)
                self.assertFalse(result.isError, result.content)
                return result.structuredContent or json.loads(result.content[0].text)

            async with connect_gift_fixture(str(state)) as (client, _):
                self.assertEqual((await tool(client, "record_neighbor_visit", {**day, "gift": "Wheat",
                    "gift_source": "screenshot"}))["precision"], "day")
                await tool(client, "record_ingredient_count", {**role, "item_id": "crop.1", "quantity": 3,
                                                               "observed_at": "2026-03-08T16:00:00Z"})
                await tool(client, "record_neighbor_visit", {**role, "name": "Cove", "visited_at": exact_at})

                route = {**role, "candidates": ["Cove"]}
                # This local day includes the spring-forward transition and lasts 23 hours.
                before = await tool(client, "plan_neighbor_gift_round", {**route, "gifted_since": "2026-03-08T05:00:00Z"})
                reported, = before["already_gifted_since"]
                self.assertEqual(reported["gifted_on"], day["gifted_on"])
                self.assertNotIn("last_reported_gift_at", reported)
                during = await tool(client, "plan_neighbor_gift_round", {**route, "gifted_since": exact_at})
                self.assertEqual(during["already_gifted_count"], 0)
                self.assertTrue(during["suggestions"][0]["gift_timing_uncertain"]["cutoff_uncertain"])
                after = await tool(client, "plan_neighbor_gift_round", {**route, "gifted_since": "2026-03-09T04:00:00Z"})
                self.assertNotIn("gift_timing_uncertain", after["suggestions"][0])
                self.assertTrue(after["suggestions"][0]["gift"]["order_uncertain"])
                self.assertNotIn("gifted_at", after["suggestions"][0]["gift"])

                visits = await tool(client, "list_neighbor_visits", role)
                self.assertEqual(len(visits["visits"]), 1)
                self.assertIsNone(visits["visits"][0]["gift"])
                self.assertEqual(visits["gift_days"][0]["source"], "screenshot")
                await tool(client, "record_neighbor_visit", {**role, "name": "Cove", "visited_at": exact_at,
                                                              "gift": "Sample beans"})

            packet = Path(root) / "backup.json"
            export_player(state, packet)
            exported = json.loads(packet.read_text(encoding="utf-8"))
            self.assertEqual(exported["format"], "petit-player-v24")
            self.assertEqual(exported["cooking_reports"][0]["report_id"], "cooking")
            self.assertNotIn("visited_at", exported["neighbor_gift_days"][0])
            readings = Path(root) / "readings.json"
            export_player(state, readings, readings_only=True)
            self.assertNotIn("neighbor_gift_days", json.loads(readings.read_text(encoding="utf-8")))
            restored = Path(root) / "restored"
            restore_player(packet, restored)

            async with connect_gift_fixture(str(restored)) as (client, _):
                plan = await tool(client, "plan_neighbor_gift_from_journal", {**role, "slug": "sample-cove"})
                last = plan["last_reported_gift"]
                self.assertTrue(last["order_uncertain"])
                self.assertEqual({row["gift"] for row in last["possible_gifts"]}, {"Wheat", "Sample beans"})
                self.assertTrue(plan["suggestion"]["may_repeat_last_reported_gift"])
                await tool(client, "record_neighbor_visit", {**day, "gift": "Sample beans"})
                log = await tool(client, "list_neighbor_visits", role)
                self.assertEqual([row["gift"] for row in log["gift_days"]], ["Sample beans"])
                self.assertTrue((await tool(client, "forget_neighbor_visit", day))["removed"])
                corrected = await tool(client, "plan_neighbor_gift_from_journal", {**role, "slug": "sample-cove"})
                self.assertEqual(corrected["last_reported_gift"]["visited_at"], "2026-03-08T18:00:00.000000+00:00")
                self.assertEqual((await tool(client, "list_cooking_reports", role))["reports"][0]["report_id"], "cooking")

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
