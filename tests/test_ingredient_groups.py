"""A slot counts every ingredient that fits it, and its answer does not grow with the group."""

import json
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import AsyncMock, patch

from petit_mcp import catalogue, ingredient_groups, recipes, server
from petit_mcp.ingredients import compare_stock, plan_from_records

STAMP = "2026-03-01T10:00:00Z"
ROLE = {"uid": "42", "server": "test"}


def row(kind, number, name, groups, grade=None, price=10, **extra):
    """A public table row. Plants carry countsAs and a cooking grade, creatures a classKey and a rarity."""
    base = {"id": f"{kind}.{number}", "slug": name.lower().replace(" ", "-"), "kind": kind,
            "name": {"eng": name}, "sellPrice": {"value": price}}
    if kind == "critter":
        return {**base, "classKey": groups[0], "rarity": {"value": grade}, **extra}
    return {**base, "countsAs": [{"key": key} for key in groups], "cookingGrade": grade, **extra}


def fits(*rows):
    return [{"kind": r["kind"], "id": r["id"], "slug": r["slug"], "name": r["name"], "sellPrice": r["sellPrice"]["value"]}
            for r in rows]


FRUIT = [row("forage", 1, "Apple", ["fruit"], price=2), row("forage", 2, "Plum", ["fruit"], price=2),
         row("forage", 3, "Mango", ["fruit"], price=3), row("forage", 4, "Pear", ["fruit"], price=4),
         row("crop", 5, "Strawberry", ["strawberry", "fruit"], price=24),
         row("crop", 6, "Rare Strawberry", ["strawberry", "fruit"], grade=2, price=48),
         row("crop", 7, "Stellar Strawberry", ["strawberry", "fruit"], grade=3, price=96),
         row("forage", 8, "Fig", ["fruit"], price=5)]
FLOWER = [row("forage", 20 + i, f"Flower {i}", ["flower"], price=1) for i in range(8)]


def slot(options, grade=None, qty=1):
    return {"label": {"eng": "Fruit"}, "qty": qty, "grade": grade, "options": options}


def fruit_option(count=8, examples=FRUIT[:2], **extra):
    return {"name": {"eng": "Fruit"}, "classKey": "fruit", "expandable": True, "partial": False, "count": count,
            "fits": fits(*examples), **extra}


class Tables:
    """Public crop, forage and critter tables served in place of the live catalogue."""

    def __init__(self, crops=(), forage=(), critters=(), down=()):
        self.tables = {"/crop": list(crops), "/forage": list(forage), "/critter": list(critters)}
        self.down = set(down)
        self.requests = []

    async def fetch(self, path, **params):
        self.requests.append(path)
        if path in self.down:
            return {"status": "source_unavailable", "source": catalogue.SOURCE}
        return {"status": "ok", "source": catalogue.SOURCE, "data": self.tables[path]}


def plants(rows):
    return Tables([r for r in rows if r["kind"] == "crop"], [r for r in rows if r["kind"] == "forage"])


async def read(card_slot, tables, listed=None):
    with patch("petit_mcp.catalogue.fetch", side_effect=tables.fetch), patch(
            "petit_mcp.catalogue.detail", return_value={"status": "ok", "data": {
                "kind": "recipe", "id": "recipe.1", "dish": {"slots": [card_slot]}}}):
        return await recipes.plan("fixture", 1, "eng", listed=listed)


class CompleteGroups(unittest.IsolatedAsyncioTestCase):
    async def test_a_held_stack_counts_even_when_the_card_does_not_name_it(self):
        result = await read(slot([fruit_option()]), plants(FRUIT), ingredient_groups.holding({"crop.5"}))
        requirement, = result["requirements"]
        self.assertFalse(requirement["options_partial"])
        self.assertEqual((requirement["fits_total"], requirement["other_fits"]), (8, 4))
        # The held stack comes first, then the three cheapest others.
        self.assertEqual([item["id"] for item in requirement["alternatives"]], ["crop.5", "forage.1", "forage.2", "forage.3"])
        bag = [{"item_id": "crop.5", "quantity": 5, "observed_at": STAMP}]
        stock = plan_from_records(result, "42", "test", bag)["stock_comparison"]
        self.assertEqual((stock["status"], stock["slots"][0]["use"]), ("covered_by_recorded_counts", {"crop.5": 1}))

    async def test_unlisted_fits_keep_a_shortage_unconfirmed(self):
        result = await read(slot([fruit_option()], qty=2), plants(FRUIT), ingredient_groups.holding({"crop.5"}))
        stock = compare_stock(result["requirements"], {"crop.5": 1})
        self.assertEqual(stock["status"], "check_unrecorded_counts")
        self.assertIsNone(stock["slots"][0]["minimum_short_from_recorded_counts"])
        self.assertEqual(stock["slots"][0]["other_fits"], 4)

    async def test_a_grade_keeps_its_meaning(self):
        # The card samples nothing here, so the tables alone say which stack cooks at each grade.
        rare = await read(slot([fruit_option(1, ())], grade="rare"), plants(FRUIT), ingredient_groups.holding({"crop.7"}))
        requirement, = rare["requirements"]
        self.assertEqual([item["id"] for item in requirement["alternatives"]], ["crop.6"])
        self.assertFalse(requirement["options_partial"])
        stellar = await read(slot([fruit_option(1, ())], grade="stellar"), plants(FRUIT))
        self.assertEqual([item["id"] for item in stellar["requirements"][0]["alternatives"]], ["crop.7"])

    async def test_a_mixed_slot_unites_its_groups(self):
        flower = {"name": {"eng": "Flower"}, "classKey": "flower", "expandable": True, "partial": False,
                  "count": 8, "fits": fits(*FLOWER[:2])}
        tables = Tables([r for r in FRUIT if r["kind"] == "crop"], [*(r for r in FRUIT if r["kind"] == "forage"), *FLOWER])
        result = await read(slot([fruit_option(), flower]), tables, ingredient_groups.holding({"forage.27"}))
        requirement, = result["requirements"]
        self.assertEqual(requirement["fits_total"], 16)
        self.assertFalse(requirement["options_partial"])
        self.assertIn("forage.27", [item["id"] for item in requirement["alternatives"]])

    async def test_a_table_outage_leaves_the_examples_and_says_more_may_fit(self):
        result = await read(slot([fruit_option()]), plants(FRUIT), ingredient_groups.holding({"crop.5"}))
        down = await read(slot([fruit_option()]), Tables(down={"/crop"}))
        requirement, = down["requirements"]
        self.assertEqual(result["status"], "ok")
        self.assertEqual(down["ingredient_tables"], "unavailable")
        self.assertEqual([item["id"] for item in requirement["alternatives"]], ["forage.1", "forage.2"])
        self.assertTrue(requirement["options_partial"])
        stock = compare_stock(down["requirements"], {"crop.5": 3})
        self.assertEqual(stock["status"], "check_unrecorded_counts")

    async def test_a_total_that_disagrees_with_the_tables_stays_partial(self):
        result = await read(slot([fruit_option(9)]), plants(FRUIT))
        self.assertTrue(result["requirements"][0]["options_partial"])
        self.assertNotIn("ingredient_tables", result)

    async def test_a_card_whose_examples_are_its_whole_group_reads_no_table(self):
        tables = plants(FRUIT)
        result = await read(slot([fruit_option(2)]), tables)
        self.assertEqual(tables.requests, [])
        self.assertFalse(result["requirements"][0]["options_partial"])
        self.assertNotIn("other_fits", result["requirements"][0])

    async def test_creature_groups_follow_the_groups_of_their_examples(self):
        fish = [row("critter", 1, "Koi", ["freshwater-fish"], price=5), row("critter", 2, "Carp", ["freshwater-fish"], price=6),
                row("critter", 3, "Tuna", ["saltwater-fish"], price=40), row("critter", 4, "Cod", ["saltwater-fish"], price=30),
                row("critter", 5, "Pike", ["freshwater-fish"], price=7), row("critter", 6, "Eel", ["saltwater-fish"], price=9),
                row("critter", 7, "Bass", ["freshwater-fish"], price=8), row("critter", 8, "Crab", ["crab"], price=8)]
        option = {"name": {"eng": "Fish"}, "classKey": "freshwater-fish", "partial": False, "count": 7,
                  "fits": fits(fish[0], fish[2])}
        tables = Tables(critters=fish)
        tables.tables["/crop"], tables.tables["/forage"] = [], []
        result = await read({"label": {"eng": "Fish"}, "qty": 1, "grade": None, "options": [option]}, tables,
                            ingredient_groups.holding({"critter.6"}))
        requirement, = result["requirements"]
        self.assertFalse(requirement["options_partial"])
        self.assertEqual(requirement["fits_total"], 7)
        self.assertIn("critter.6", [item["id"] for item in requirement["alternatives"]])
        self.assertNotIn("critter.8", [item["id"] for item in requirement["alternatives"]])

    async def test_the_answer_does_not_grow_with_the_group(self):
        def sized(members):
            tables = Tables(forage=[row("forage", 100 + i, f"Fruit {i:03}", ["fruit"], price=i) for i in range(members)])
            return read(slot([fruit_option(members)]), tables, ingredient_groups.holding({"forage.100"}))

        small, large = await sized(20), await sized(400)
        self.assertLess(len(json.dumps(large["requirements"])) - len(json.dumps(small["requirements"])), 40)


class PlayerQuestions(unittest.IsolatedAsyncioTestCase):
    """The same bag answers the same way through the private server's tools."""

    async def test_five_strawberries_make_a_dish_that_asks_for_fruit(self):
        recipe = {"kind": "recipe", "id": "recipe.1", "name": {"eng": "Fruit Tea"},
                  "dish": {"slots": [slot([fruit_option()])]}}
        tables = plants(FRUIT)
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), patch(
                "petit_mcp.catalogue.fetch", side_effect=tables.fetch), patch(
                "petit_mcp.catalogue.detail", AsyncMock(return_value={"status": "ok", "data": recipe})):
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"crop.5": 5}, "observed_at": STAMP})
            _, answer = await server.mcp.call_tool("plan_recipe_from_journal", {**ROLE, "slug": "fruit-tea"})
        stock = answer["stock_comparison"]
        self.assertEqual((stock["status"], stock["slots"][0]["use"]), ("covered_by_recorded_counts", {"crop.5": 1}))
        self.assertEqual(answer["requirements"][0]["alternatives"][0]["name"], "Strawberry")
