"""Crafting questions through both MCP servers, with synthetic public tables and private bags."""

from datetime import UTC, datetime, timedelta
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import server
from petit_mcp.community import CommunityJournal, READ
from petit_mcp.visits import GiftReports
import test_community
from test_decorating import furniture
from test_personal_answers import call

TOOL = "find_crafts_from_my_bag"
PLANET = {"uid": "42", "server": "test"}
WOOD = {"name": "Broken Wood", "quantity": 30}
STONE = {"name": "Stone"}
SALE_TABLES = (Path(__file__).resolve().parents[1] /
               "products/ios/Tests/PlanetCoreTests/Fixtures/craft-sale-tables.json")


def extra(label, english, german):
    return {"label": {"eng": label}, "value": {"eng": english, "deu": german}}


def card(number, *materials):
    return {"id": f"recipe.{number}", "slug": f"card-{number}", "outputQty": 1,
            "output": {"kind": "furniture", "id": f"furniture.{number}"},
            "materials": [{"item": {"id": key}, "qty": count} for key, count in materials],
            "extra": [extra("Obtained from", "Memo reward", "Memo-Belohnung"),
                      extra("Found in box", "Spring box", "Frühlingskiste")]}


TABLES = {
    "/recipe": [
        {"id": "recipe.9", "name": {"eng": "Wood soup"}, "materials": []},
        card(1, ("forage.1", 2), ("forage.1", 3), ("forage.2", 4)),
        card(2, ("forage.1", 6)), card(3, ("forage.1", 1)), card(4),
        card(5, ("forage.1", 2), ("critter.1", 1)),
        card(6, ("forage.1", 3), ("forage.2", 3)),
        card(7, ("forage.3", 5)),
    ],
    "/furniture": [
        furniture(1, "Garden Bench", german="Gartenbank", kind="Street Decor"),
        furniture(2, "Garden Chair", german="Gartenstuhl", kind="Street Decor"),
        furniture(3, "Bed", kind="Beds"),
        furniture(4, "Broken Bench"),
        furniture(5, "Pond Bench"),
        furniture(6, "Stone Bench"),
        furniture(7, "Fir Table"),
    ],
    "/forage": [
        {"id": "forage.1", "name": {"eng": "Broken Wood", "deu": "Holz"}},
        {"id": "forage.2", "name": {"eng": "Stone", "deu": "Stein"},
         "extra": [extra("Obtained from", "Mining", "Abbauen")]},
        {"id": "forage.3", "name": {"eng": "Fir Wood", "deu": "Tannenholz"}},
    ],
    "/critter": [{"id": "critter.1", "name": {"eng": "Pond Beetle"},
                  "extra": [extra("Habitat", "Ponds", "Teiche")]}],
}


class Crafting(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": temp.name}))
        self.calls = []
        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=self.fetch))

    async def fetch(self, path, **params):
        self.calls.append((path, params))
        return {"status": "ok", "source": "fixture", "data": TABLES[path]}

    async def test_garden_and_leftovers_without_a_planet(self):
        result = await call(TOOL, {"place": "garden", "said_counts": [WOOD, STONE]})
        self.assertEqual(result["designs_listed"], 7)
        chair, = result["covered"]
        self.assertEqual((chair["name"], chair["max_crafts"]), ("Garden Chair", 5))
        self.assertEqual(chair["materials"][0]["per_craft"], 6)
        self.assertEqual(chair["design_sources"], {"Obtained from": "Memo reward", "Found in box": "Spring box"})
        bench = next(row for row in result["to_check"] if row["name"] == "Garden Bench")
        wood, stone = bench["materials"]
        self.assertEqual(wood["per_craft"], 5)
        self.assertEqual(stone["required"], 4)
        self.assertIsNone(stone["quantity"])
        self.assertIsNone(stone["missing"])
        self.assertIsNone(bench["max_crafts"])
        self.assertEqual(stone["where_to_find"]["Obtained from"], "Mining")
        self.assertEqual(self.calls, [(path, {"langs": "eng"}) for path in TABLES])

    async def test_designs_that_use_everything_mentioned_come_before_larger_batches(self):
        answer = await call(TOOL, {"said_counts": [WOOD, {**STONE, "quantity": 20}]})
        self.assertEqual([(row["name"], row["max_crafts"]) for row in answer["covered"]],
                         [("Stone Bench", 6), ("Garden Bench", 5), ("Bed", 30), ("Garden Chair", 5)])
        some_stone = await call(TOOL, {"said_counts": [{"name": "Wood", "quantity": 4}, STONE]})
        self.assertEqual([row["name"] for row in some_stone["to_check"][:2]], ["Stone Bench", "Bed"])
        some_wood = await call(TOOL, {"said_counts": [{"name": "Wood"}, {**STONE, "quantity": 20}]})
        self.assertEqual([row["name"] for row in some_wood["to_check"][:2]], ["Garden Bench", "Stone Bench"])
        none_left = await call(TOOL, {"said_counts": [WOOD, {**STONE, "quantity": 0}]})
        self.assertEqual([row["name"] for row in none_left["covered"]], ["Bed", "Garden Chair"])

    async def test_a_named_batch_uses_one_stack_once_and_zero_is_a_count(self):
        answer = await call(TOOL, {"item": "Garden Bench", "crafts": 2,
                                   "said_counts": [WOOD, {**STONE, "quantity": 0}]})
        bench, = answer["to_check"]
        self.assertEqual(bench["max_crafts"], 0)
        self.assertEqual([row["required"] for row in bench["materials"]], [10, 8])
        self.assertEqual([row["missing"] for row in bench["materials"]], [0, 8])
        self.assertEqual(bench["status"], "short")

    async def test_a_kind_ranks_nearby_designs_before_paging_and_leaves_empty_cards_open(self):
        args = {"item": "benches", "said_counts": [WOOD, {**STONE, "quantity": 2}], "limit": 1}
        rows = []
        for offset in range(4):
            page = await call(TOOL, {**args, "offset": offset})
            rows.extend(page["to_check"])
        self.assertIsNone(page["next_offset"])
        self.assertEqual([r["name"] for r in rows], ["Stone Bench", "Garden Bench", "Pond Bench", "Broken Bench"])
        self.assertEqual(rows[2]["materials"][1]["where_to_find"]["Habitat"], "Ponds")
        self.assertEqual(rows[-1]["status"], "incomplete_recipe")
        self.assertIsNone(rows[-1]["max_crafts"])

    async def test_a_localized_name_and_an_open_amount_override_only_this_check(self):
        await call("record_bag_counts", {**PLANET, "counts": {"forage.1": 10, "forage.2": 8}})
        args = {**PLANET, "item": "Gartenbank", "language": "de-DE"}
        saved = await call(TOOL, args)
        self.assertEqual(saved["covered"][0]["max_crafts"], 2)
        self.assertTrue(saved["covered"][0]["materials"][0]["observed_at"])
        fresh = await call(TOOL, {**args, "said_counts": [{"name": "Stein"}]})
        bench, = fresh["to_check"]
        self.assertEqual(bench["design_sources"]["Obtained from"], "Memo-Belohnung")
        self.assertIsNone(bench["materials"][1]["quantity"])
        self.assertEqual(bench["materials"][1]["where_to_find"]["Obtained from"], "Abbauen")
        self.assertEqual(await call(TOOL, args), saved)
        self.assertTrue(all(params == {"langs": "deu,eng"} for _, params in self.calls))

    async def test_ambiguous_or_conflicting_words_never_turn_into_stock(self):
        result = await call(TOOL, {"said_counts": [{"name": "wood", "quantity": 30}, STONE]})
        self.assertEqual(result["covered"], [])
        self.assertEqual(result["unresolved"][0]["quantity"], 30)
        self.assertEqual(result["unresolved"][0]["reason"], "ambiguous")
        chair = next(row for row in result["to_check"] if row["name"] == "Garden Chair")
        self.assertIsNone(chair["max_crafts"])
        self.assertEqual(chair["materials"][0]["if_confirmed"]["crafts_from_this_stack"], 5)
        result = await call(TOOL, {"said_counts": [WOOD, {"name": "forage.1", "quantity": 3}]})
        self.assertEqual(result["covered"], [])
        self.assertEqual(result["unresolved"][0]["reason"], "conflicting_quantities")

    async def test_crafts_for_dough_compare_listed_prices_with_and_without_a_bag(self):
        prices = {"/furniture": [80, 12, 9, 50, None, 30, 200], "/forage": [2, 3, 40], "/critter": [10]}
        priced = {path: [{**row, **({"sellPrice": {"value": price}} if (price := dict(enumerate(prices.get(path, []))).get(i))
                                     is not None else {})} for i, row in enumerate(rows)] for path, rows in TABLES.items()}
        with patch.dict(TABLES, priced):
            table = await call(TOOL, {"for_dough": True})
            bag = await call(TOOL, {"for_dough": True, "said_counts": [WOOD, {"name": "Stone", "quantity": 4}]})
            plain = await call(TOOL, {"said_counts": [WOOD, STONE]})
        # The chair and the table pay what their wood does. Two benches have no price or no materials listed.
        self.assertEqual([row["name"] for row in table["to_check"]], ["Bed", "Garden Bench", "Stone Bench"])
        self.assertEqual(table["to_check"][1]["sale"], {"furniture_dough": 80, "materials_dough": 22, "gain": 58})
        # Thirty wood makes thirty beds, so the bag puts them before one dearer bench.
        self.assertEqual([(row["name"], row["max_crafts"]) for row in bag["covered"]],
                         [("Bed", 30), ("Garden Bench", 1), ("Stone Bench", 1)])
        self.assertIn("sell one piece", bag["sale_note"])
        self.assertNotIn("sale_note", plain)
        self.assertFalse(any("sale" in row for row in plain["covered"] + plain["to_check"]))

    async def test_craft_sale_uses_the_same_public_fixture_as_the_phone(self):
        tables = json.loads(SALE_TABLES.read_text(encoding="utf-8"))
        await call("record_bag_counts", {**PLANET, "counts": {"forage.1": 30, "forage.2": 4}})
        args = {**PLANET, "for_dough": True}
        with patch.dict(TABLES, tables):
            full = await call(TOOL, args)
            self.assertEqual([(row["name"], row["max_crafts"]) for row in full["covered"]],
                             [("Bed", 30), ("Garden Bench", 1)])
            self.assertEqual(full["covered"][1]["sale"], {"furniture_dough": 80, "materials_dough": 22, "gain": 58})
            chair, = full["sell_materials"]
            self.assertEqual(chair["sale"], {"furniture_dough": 8, "materials_dough": 12, "gain": -4})
            self.assertIn("sell one piece", full["sale_note"])

            held = await call(TOOL, {**args, "keep_in_bag": {"forage.1": 25}, "said_counts": [STONE]})
            bed, = held["covered"]
            self.assertEqual(bed["max_crafts"], 5)
            self.assertEqual(bed["materials"][0]["set_aside"], 25)
            bench, = held["to_check"]
            self.assertIsNone(bench["max_crafts"])
            self.assertIsNone(bench["materials"][1]["quantity"])
            self.assertEqual(held["sell_materials"][0]["status"], "short")

            await call("save_goal", {"id": "chair", "title": "Keep wood for my chair", "crafts": {"fixture-chair": 1}})
            planned = await call(TOOL, args)
            self.assertEqual(planned["covered"][0]["max_crafts"], 24)
            self.assertEqual(planned["covered"][0]["materials"][0]["set_aside"], 6)
        self.assertEqual(self.calls, [(path, {"langs": "eng"}) for path in TABLES] * 3)

    async def test_tool_discovery(self):
        self.assertIn(TOOL, server.instructions[:2000])
        tool = next(t for t in await server.mcp.list_tools() if t.name == TOOL)
        self.assertTrue(tool.annotations.readOnlyHint)
        for cue in ("craft", "garden", "leftovers", "benches", "some"):
            self.assertIn(cue, tool.description)

    async def test_hosted_read_only_access_scopes_counts_and_rechecks_after_a_gift(self):
        hosted = test_community.HostedPlayerJourney()
        self.addCleanup(hosted.doCleanups)
        hosted.setUp()
        player = str(uuid4())
        now = datetime.now(UTC)

        async def counts(journal, subject, uid, server):
            if (subject, uid, server) != (player, "42", "test"):
                return []
            return [{"item_id": "forage.1", "quantity": 12, "observed_at": (now - timedelta(days=1)).isoformat()},
                    {"item_id": "forage.2", "quantity": 5, "observed_at": (now + timedelta(days=1)).isoformat()}]

        async def gifts(journal, subject, uid, server):
            return GiftReports({"Broken Wood": now})

        with patch.object(CommunityJournal, "ingredient_counts", counts), patch.object(CommunityJournal, "gift_reports", gifts):
            async with hosted.running():
                reader = hosted.token(player, READ)
                args = {**PLANET, "item": "Garden Bench"}
                answer = await hosted.call(reader, TOOL, args)
                wood, stone = answer["structuredContent"]["to_check"][0]["materials"]
                self.assertIn("recount", wood)
                self.assertIn("future_count", stone)
                self.assertIsNone(wood["quantity"])
                self.assertIsNone(stone["quantity"])
                other = await hosted.call(hosted.token(str(uuid4()), READ), TOOL, args)
                self.assertNotIn("recount", other["structuredContent"]["to_check"][0]["materials"][0])
                said = await hosted.call(reader, TOOL, {"said_counts": [WOOD], "item": "Garden Chair"})
                self.assertEqual(said["structuredContent"]["covered"][0]["max_crafts"], 5)
                tables = json.loads(SALE_TABLES.read_text(encoding="utf-8"))
                with patch.dict(TABLES, tables), patch.object(CommunityJournal, "list", return_value=[
                    {"id": "chair", "title": "Keep wood for my chair", "crafts": {"fixture-chair": 1}, "done": False}
                ]):
                    sale = await hosted.call(reader, TOOL, {**PLANET, "for_dough": True,
                                                           "said_counts": [{"name": "Wood", "quantity": 30}]})
                    result = sale["structuredContent"]
                    self.assertEqual(result["covered"][0]["max_crafts"], 24)
                    self.assertEqual(result["sell_materials"][0]["sale"]["gain"], -4)
