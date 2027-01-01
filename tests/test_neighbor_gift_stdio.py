"""Exercise the saved-bag gift answer over a real local MCP stdio connection."""

import json
import os
import sys
from tempfile import TemporaryDirectory
import unittest

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


class NeighborGiftStdioTests(unittest.IsolatedAsyncioTestCase):
    async def easy_gift_answers(self, requests):
        child = r'''
from petit_mcp import catalogue
from petit_mcp.stdio import main

async def fail_if_called(*args, **kwargs):
    raise AssertionError("the quick gift lookup must stay offline")

catalogue.fetch = fail_if_called
main([])
'''
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-c", child], env={"PETIT_STATE_DIR": state})
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                answers = []
                for request in requests:
                    neighbor, language = request[:2]
                    arguments = {"neighbor": neighbor, "language": language}
                    if len(request) > 2:
                        arguments.update(request[2])
                    result = await client.call_tool("find_easy_neighbor_gifts", arguments)
                    self.assertFalse(result.isError, result.content)
                    self.assertEqual(result.structuredContent, json.loads(result.content[0].text))
                    answers.append(result.structuredContent)
                return answers

    async def test_quick_guide_keeps_neighbor_note_scoped_to_the_selected_planet(self):
        child = r'''
from petit_mcp.stdio import main
main([])
'''
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-c", child], env={"PETIT_STATE_DIR": state})
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                recorded = await client.call_tool("record_neighbor_visit", {
                    "uid": "42", "server": "garden", "name": "Manna",
                    "visited_at": "2026-03-01T00:05:00+01:00", "note": "Brought the tea recipe note.",
                })
                self.assertFalse(recorded.isError, recorded.content)

                later = await client.call_tool("record_neighbor_visit", {
                    "uid": "42", "server": "garden", "name": "Manna", "visited_at": "2026-03-02T10:00:00Z",
                })
                self.assertFalse(later.isError, later.content)

                def guide(neighbor, **options):
                    return client.call_tool("find_easy_neighbor_gifts", {
                        "neighbor": neighbor, "language": "deu", "planet": {"uid": "42", "server": "garden"},
                        "local_timezone": "Europe/Berlin", **options,
                    })

                manna = await guide("Manna")
                yunguo = await guide("Yunguo")
                manna_again = await guide("Manna")
                prep = await guide("Manna", selected_gifts=[{"id": "recipe.2010311", "quantity": 3}])

        for result in (manna, yunguo, manna_again, prep):
            self.assertFalse(result.isError, result.content)
        self.assertNotIn("last_visit_note", prep.structuredContent)
        self.assertNotIn("Brought the tea", str(prep.content))
        note = manna.structuredContent["last_visit_note"]
        self.assertEqual(note["note"], "Brought the tea recipe note.")
        self.assertTrue(note["visited_at"].startswith("2026-02-28T23:05:00"))
        self.assertEqual(note["local_date"], "2026-03-01")
        self.assertEqual(note["source"], "player-reported visit")
        self.assertNotIn("last_visit_note", yunguo.structuredContent)
        self.assertEqual(manna_again.structuredContent["last_visit_note"], manna.structuredContent["last_visit_note"])
        self.assertNotIn("gift", manna_again.structuredContent)
        self.assertNotIn("quest", manna_again.structuredContent)

    async def test_recorded_gift_day_reopens_with_its_original_zone(self):
        role = {"uid": "42", "server": "garden"}
        day = {**role, "name": "Manna", "gift": "White Flower", "gifted_on": "2026-03-08",
               "time_zone": "America/New_York", "note": "Manna mentioned a lamp."}
        visit = {**role, "name": "Manna", "visited_at": "2026-03-08T06:00:00Z",
                 "note": "Manna asked about the orchard."}

        async def answer(client, name, args):
            reply = await client.call_tool(name, args)
            self.assertFalse(reply.isError, reply.content)
            content = json.loads(reply.content[0].text)
            if name == "find_easy_neighbor_gifts":
                self.assertEqual(reply.structuredContent, content)
            return content

        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.stdio"],
                                           env={"PETIT_STATE_DIR": state})
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                await answer(client, "record_neighbor_visit", {**visit, "visited_at": "2026-03-08T04:59:59Z"})
                saved = await answer(client, "record_neighbor_visit", day)
                self.assertEqual((saved["gifted_on"], saved["time_zone"]), (day["gifted_on"], day["time_zone"]))

            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                args = {"neighbor": "Manna", "planet": role, "local_timezone": "Pacific/Honolulu"}
                tool = "find_easy_neighbor_gifts"
                first = await answer(client, tool, args)
                self.assertEqual(first["last_visit_note"], {"note": day["note"], "gifted_on": day["gifted_on"],
                                 "time_zone": day["time_zone"], "precision": "day", "source": "player_report"})

                await answer(client, "record_neighbor_visit", visit)
                both = await answer(client, tool, args)
                timed, dated = both["possible_last_visit_notes"]
                self.assertEqual((timed["note"], timed["local_date"]), (visit["note"], "2026-03-07"))
                self.assertEqual(dated, first["last_visit_note"])
                self.assertNotIn("last_visit_note", both)

                for flags in ({"neighbor": "Yunguo"}, {"planet": {**role, "uid": "43"}},
                              {"selected_gifts": [{"id": "recipe.2010311", "quantity": 1}]}, {"planet": None}):
                    other = await answer(client, tool, {**args, **flags})
                    self.assertNotIn("last_visit_note", other)
                    self.assertNotIn("possible_last_visit_notes", other)
                    self.assertNotIn(day["note"], str(other))
                self.assertEqual(await answer(client, tool, args), both)

                # March 8 lasts only 23 hours in New York. Its exclusive end is March 9 at 04:00 UTC.
                await answer(client, "record_neighbor_visit", {**visit, "visited_at": "2026-03-09T04:00:00Z"})
                after = await answer(client, tool, args)
                self.assertEqual(after["last_visit_note"]["note"], visit["note"])
                self.assertNotIn("possible_last_visit_notes", after)

    async def test_combined_preparation_totals_only_identical_selected_gifts(self):
        (answer,) = await self.easy_gift_answers([("Manna", "eng", {"selected_gifts": [
            {"id": "recipe.2010311", "quantity": 3}, {"id": "recipe.2010026", "quantity": 1},
        ]})])
        self.assertEqual(answer["combined_preparation"], [
            {"id": "recipe.2010311", "item": "Sizzling Mixed Fruit Skewers", "quantity": 3,
             "station": "oven", "inputs": [{"item": "Fruit", "quantity": 6}],
             "unlock": "Oven: Chef Level 4."},
            {"id": "recipe.2010026", "item": "Aromatic Fruit Tea", "quantity": 1,
             "station": "pot", "inputs": [{"item": "Fruit", "quantity": 2}],
             "unlock": "Cooking Pot; Chef Level 1."},
        ])

    async def answer(self, price_status="ok", keep_in_bag=None):
        child = r'''
import os
from petit_mcp import catalogue, server
from petit_mcp.stdio import main

neighbor = {
    "id": "neighbor.medowlyn", "kind": "neighbor", "slug": "medowlyn",
    "name": {"eng": "Medowlyn"},
    "lovedGifts": [{"id": "forage.1"}, {"id": "forage.2"}],
    "likedGifts": [{"id": "forage.3"}], "dislikedGifts": [],
}
items = [
    {"id": "forage.1", "kind": "forage", "name": {"eng": "Wildgrass"}, "sellPrice": 1},
    {"id": "forage.2", "kind": "forage", "name": {"eng": "Sleepymoon Nightgown"}, "sellPrice": 100},
    {"id": "forage.3", "kind": "forage", "name": {"eng": "Fluffy Clouds Plush"}, "sellPrice": 84},
]

async def detail(kind, slug, language):
    return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": neighbor}

async def describe_items(refs, language, **kwargs):
    return {row["id"]: {"id": row["id"], "name": items[int(row["id"].split(".")[1]) - 1]["name"]["eng"]}
            for row in refs}

async def fetch(path, **params):
    if path == "/forage":
        if os.environ.get("PETIT_TEST_PRICE_STATUS") == "ok":
            return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": items}
        return {"status": os.environ.get("PETIT_TEST_PRICE_STATUS", "source_unavailable"), "source": "fixture"}
    if path in ("/furniture", "/clothing", "/recipe", "/item", "/crop", "/critter"):
        return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": []}
    raise AssertionError(path)

catalogue.detail = detail
catalogue.describe_items = describe_items
catalogue.fetch = fetch
main([])
'''
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-c", child], env={
                "PETIT_STATE_DIR": state,
                "PETIT_TEST_PRICE_STATUS": price_status,
            })
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                at = "2026-03-01T10:00:00Z"
                recorded = await client.call_tool("record_bag_counts", {
                    "uid": "42", "server": "garden",
                    "counts": {"forage.1": 2, "forage.2": 5, "forage.3": 3},
                    "observed_at": at,
                })
                self.assertFalse(recorded.isError, recorded.content)
                gift = await client.call_tool("record_neighbor_visit", {
                    "uid": "42", "server": "garden", "name": "Medowlyn",
                    "gift": "forage.2", "visited_at": "2026-02-28T10:00:00Z",
                })
                self.assertFalse(gift.isError, gift.content)
                arguments = {"uid": "42", "server": "garden", "slug": "medowlyn", "language": "eng"}
                if keep_in_bag:
                    arguments["keep_in_bag"] = keep_in_bag
                result = await client.call_tool("plan_neighbor_gift_from_journal", arguments)
                self.assertFalse(result.isError, result.content)
                self.assertEqual(result.structuredContent, json.loads(result.content[0].text))
                return result.structuredContent

    async def test_original_medowlyn_bag_answers_the_affordable_gift_question_over_stdio(self):
        answer = await self.answer()

        self.assertEqual(answer["suggestion"]["id"], "forage.2")
        affordable = answer["gift_options"]["affordable_first"]
        self.assertEqual((affordable["id"], affordable["reaction"], affordable["normal_sale_value_forgone"],
                          affordable["remaining_after_substitution"]), ("forage.1", "loved", 1, 1))

        reserved = await self.answer(keep_in_bag={"forage.1": 2})
        self.assertEqual(reserved["suggestion"]["id"], "forage.2")
        affordable = reserved["gift_options"]["affordable_first"]
        self.assertEqual((affordable["id"], affordable["reaction"], affordable["normal_sale_value_forgone"],
                          affordable["remaining_after_substitution"]), ("forage.3", "liked", 84, 2))
        self.assertNotIn("forage.1", [row["id"] for row in reserved["recorded_choices"]])

    async def test_unavailable_price_listing_keeps_the_normal_gift_answer(self):
        answer = await self.answer(price_status="source_unavailable")

        self.assertEqual(answer["suggestion"]["id"], "forage.2")
        self.assertNotIn("affordable_first", answer.get("gift_options", {}))

    async def test_quick_lookup_switches_neighbors_in_a_fresh_offline_mcp_player(self):
        manna, yunguo = await self.easy_gift_answers([("Mann", "deu"), ("Yunuo", "eng")])

        self.assertEqual((manna["status"], manna["neighbor"], manna["first_pick"]["item"],
                          manna["first_pick"]["reaction"]), ("ok", "Manna", "Weiße Blume", "liked"))
        heyu = next(row for row in manna["other_neighbors"] if row["neighbor"] == "Heyu")
        self.assertEqual(heyu["first_pick"], "Weiße Blume")
        self.assertEqual((yunguo["neighbor"], yunguo["first_pick"]["item"],
                          yunguo["first_pick"]["reaction"], yunguo["first_pick"]["sale_value"]),
                         ("Yunguo", "Apple", "loved", 2))

    async def test_quick_lookup_does_not_guess_an_unmatched_neighbor(self):
        (answer,) = await self.easy_gift_answers([("Yun", "eng")])

        self.assertEqual(answer["status"], "not_found")
        self.assertEqual(answer["matches"], [])
        self.assertIn("Manna", answer["known_neighbors"])

    async def test_all_ten_neighbors_have_practical_first_picks_in_both_languages(self):
        picks = [
            ("Yunguo", "forage.30161", "Apple", "Apfel"),
            ("Isaki", "flower.yellow", "Yellow Flower", "Gelbe Blume"),
            ("Dorjelang", "flower.red", "Red Flower", "Rote Blume"),
            ("Manna", "flower.white", "White Flower", "Weiße Blume"),
            ("Msafiri", "recipe.2010311", "Sizzling Mixed Fruit Skewers", "Saftige Fruchtspieße"),
            ("Harpeno", "furniture.1836", "Rustic Wooden Fence", "Zaun „Wilder Wald“"),
            ("Tika", "forage.30265", "Avocado", "Avocado"),
            ("Rebella", "flower.teal", "Teal Flower", "Türkisfarbene Blume"),
            ("Medowlyn", "forage.50000", "Wildgrass", "Unkraut"),
            ("Heyu", "flower.white", "White Flower", "Weiße Blume"),
        ]
        requests = [(name, lang) for name, *_ in picks for lang in ("eng", "deu")]
        answers = await self.easy_gift_answers(requests)
        for (name, gift_id, eng, deu), english, german in zip(picks, answers[::2], answers[1::2], strict=True):
            for answer, item in ((english, eng), (german, deu)):
                self.assertEqual(answer["neighbor"], name)
                self.assertEqual((answer["first_pick"]["id"], answer["first_pick"]["item"]), (gift_id, item))
                self.assertTrue(answer["alternatives"])

        english = {answer["neighbor"]: answer for answer in answers[::2]}
        german = {answer["neighbor"]: answer for answer in answers[1::2]}
        for answer, name in ((english, "Apple"), (german, "Apfel")):
            apple = answer["Tika"]["alternatives"][0]
            self.assertEqual((apple["id"], apple["item"], apple["reaction"], apple["sale_value"]),
                             ("forage.30161", name, "liked", 2))
            self.assertNotIn("station", apple)
        soup, ore = german["Rebella"]["alternatives"]
        self.assertEqual((soup["id"], soup["basis"], soup["reaction"], soup["station"]),
                         ("recipe.2010027", "guide", "guide_only", "pot"))
        self.assertEqual(soup["inputs"], [{"item": "Fisch", "quantity": 2}])
        self.assertNotIn("sale_value", soup)
        self.assertEqual((ore["id"], ore["reaction"], ore["sale_value"]), ("forage.30131", "loved", 150))
        kabuto = next(pick for pick in english["Isaki"]["alternatives"] if pick["id"] == "critter.44052")
        self.assertEqual(kabuto["sale_value"], 36)
        self.assertIn("Gallery", kabuto["why"])
        table = next(pick for pick in german["Harpeno"]["alternatives"] if pick["id"] == "furniture.1516")
        self.assertEqual((table["station"], table["inputs"], table["sale_value"]),
                         ("bench", [{"item": "Holz", "quantity": 5}], 12))
        for name in ("Dorjelang", "Manna", "Msafiri", "Tika"):
            choices = [english[name]["first_pick"], *english[name]["alternatives"]]
            skewers = next(pick for pick in choices if pick["id"] == "recipe.2010311")
            self.assertEqual((skewers["basis"], skewers["station"]), ("category", "oven"))
            # A recipe's base value isn't the selling price of an individual cook.
            self.assertNotIn("sale_value", skewers)
            self.assertIn("4 Dough", skewers["why"])
