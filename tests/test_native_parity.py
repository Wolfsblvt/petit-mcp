"""Server answers for the evidence the native tests use in NativeToolParityTests.swift."""

from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import dyeing, server

ROLE = {"uid": "42", "server": "one"}
STAMP = "2026-03-01T10:00:00Z"
CATALOGUE = {
    ("/search-index", "furniture"): [
        {"id": "furniture.1", "kind": "furniture", "name": "Sample Bench"},
        {"id": "furniture.2", "kind": "furniture", "name": "Sample Seat"},
        {"id": "furniture.3", "kind": "furniture", "name": "Sample Seat"},
        {"id": "recipe.50", "kind": "recipe", "name": "Sample Bench"},
    ],
    ("/entities", "furniture.1"): [{
        "id": "furniture.1", "kind": "furniture", "name": {"eng": "Sample Bench"}, "buyPrice": {"value": 21},
        "extra": [{"label": {"eng": "Obtained from"}, "value": {"eng": "Town shop"}}]}],
    ("/entities", "furniture.7"): [{
        "id": "furniture.7", "kind": "furniture", "name": {"eng": "Sample Arch"}, "buyPrice": {"value": 900},
        "extra": [{"label": {"eng": "Obtained from"}, "value": {"eng": "Redeemed at Giftarium"}}]}],
    ("/entities", "furniture.8"): [{
        "id": "furniture.8", "kind": "furniture", "name": {"eng": "Sample Lamp"},
        "extra": [{"label": {"eng": "How to get"}, "value": {"eng": "Glenn's Goods"}}]}],
    ("/entities", "material.10"): [{"id": "material.10", "name": {"eng": "Fixture wood"}}],
    ("/recipe", None): [
        {"id": "recipe.50", "slug": "bench", "name": {"eng": "Bench"}, "output": {"id": "furniture.1"}, "outputQty": 2},
        {"id": "recipe.51", "slug": "lookalike", "name": {"eng": "Lookalike"}, "output": {"id": "furniture.4"}, "outputQty": 1},
        {"id": "recipe.52", "slug": "stool", "name": {"eng": "Stool"}, "output": {"id": "furniture.5"}, "outputQty": 1},
    ],
    ("/recipe/bench", None): {"id": "recipe.50", "kind": "recipe", "slug": "bench", "name": {"eng": "Bench"},
                              "outputQty": 2, "materials": [{"qty": 3, "item": {"id": "material.10"}}]},
    ("/recipe/stool", None): {"id": "recipe.52", "kind": "recipe", "slug": "stool", "name": {"eng": "Stool"},
                              "outputQty": 1, "materials": [{"qty": 2, "item": {"id": "material.10"}}]},
    ("/datasets/neighbor-services", None): {"sections": [{"id": "giftarium", "columns": [], "rows": [
        {"item": [{"ref": "furniture.2"}], "price": [{"qty": 6, "name": {"eng": "Omni-Voucher"}}]},
        {"item": [{"ref": "furniture.7"}], "price": [{"qty": 15, "name": {"eng": "Omni-Voucher"}}]}]}]},
    ("/datasets/furniture-dyeing", None): {"sections": [
        {"id": "how-it-works", "rows": [{"rule": {"eng": "Pick Dye at the DIY Bench."}}, {"rule": {"eng": "It costs Color Cans."}}]},
        {"id": "dyeable", "rows": [{"set": {"eng": "Sample Lane"}, "count": 1,
                                    "pieces": [{"ref": "furniture.1", "name": {"eng": "Sample Bench"}}]}]}]},
    ("/datasets/shops", None): {"sections": [{"id": "glenn-offers", "columns": [
        {"key": "item", "type": "items"}, {"key": "price"}, {"key": "currency"}, {"key": "limit"}, {"key": "level"}],
        "rows": [{"item": [{"ref": "furniture.8"}], "price": 25, "currency": {"eng": "Dough"}, "level": 2, "limit": 10}]}]},
}


async def fetch(path, **params):
    key = (path, "furniture" if path == "/search-index" else params.get("ids"))
    return {"status": "ok", "source": "fixture", "data": CATALOGUE[key]}


class NativeParity(unittest.IsolatedAsyncioTestCase):
    async def call(self, tool, args):
        _, answer = await server.mcp.call_tool(tool, args)
        return answer

    async def test_furniture_matches_the_native_plan(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=fetch) as source:
            bench = await self.call("plan_furniture", {"item": "sample bench", "quantity": 3})
            seat = await self.call("plan_furniture", {"item": "Sample Seat"})
            arch = await self.call("plan_furniture", {"item": "furniture.7", "quantity": 3})
            lamp = await self.call("plan_furniture", {"item": "furniture.8", "quantity": 12})
            asked = await dyeing.asked_about("Can I recolour my sofa?", "eng")
        self.assertEqual((bench["furniture"]["id"], bench["acquisition_clues"], bench["value_without_currency"]),
                         ("furniture.1", ["Town shop"], 21))
        option, = bench["crafting_options"]
        self.assertEqual((option["slug"], option["output_per_craft"], option["crafts_for_quantity"]), ("bench", 2, 2))
        materials = bench["materials"]
        self.assertEqual((materials["crafts"], materials["expected_output"]), (2, 4))
        material, = materials["requirements"]
        self.assertEqual((material["label"], material["quantity"], material["alternatives"][0]["id"]),
                         ("Fixture wood", 6, "material.10"))
        self.assertEqual(seat["status"], "choose_furniture")
        self.assertEqual((bench["dyeing"]["answer"], bench["dyeing"]["how"]),
                         ("Can be dyed: Sample Bench.", ["Pick Dye at the DIY Bench.", "It costs Color Cans."]))
        self.assertTrue(seat["dyeing"]["answer"].startswith("No. None of the furniture"))
        self.assertEqual(seat["dyeing"]["dyeable_sets"], ["Sample Lane (1)"])
        self.assertEqual(asked["furniture_dyeing"]["dyeable_pieces"], {"Sample Lane": ["Sample Bench"]})
        for other in ("Which flowers dye my hair blue?", "What is the dynamic weather?"):
            self.assertEqual(await dyeing.asked_about(other, "eng"), {})
        self.assertEqual({row["id"] for row in seat["unresolved"][0]["candidates"]}, {"furniture.2", "furniture.3"})
        self.assertEqual((arch["value_without_currency"], arch["crafting_options"]), (900, []))
        self.assertEqual(arch["giftarium_offer"]["total_omni_vouchers"], 45)
        offer = lamp["glenn_temporary_offer"]
        self.assertEqual((offer["total_dough_if_available"], offer["purchases_if_available"], offer["minimum_shop_level"]),
                         (300, 2, 2))
        self.assertTrue(all("bench" not in str(call).casefold().replace("/recipe/bench", "")
                            for call in source.await_args_list))

    async def test_crafting_session_matches_the_native_shared_bag(self):
        goal = str(uuid4())
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            await self.call("record_bag_counts", {**ROLE, "counts": {"material.10": 7}, "observed_at": STAMP})
            await self.call("save_goal", {"id": goal, "title": "Craft Stool", "crafts": {"stool": 1}})
            fits = await self.call("plan_crafting_session", {**ROLE, "crafts_by_recipe": {"bench": 1, "stool": 2}})
            short = await self.call("plan_crafting_session", {**ROLE, "crafts_by_recipe": {"bench": 2, "stool": 2}})
            mixed = await self.call("plan_crafting_session", {**ROLE, "goal_ids": [goal], "crafts_by_recipe": {"bench": 2}})
            single = await self.call("plan_crafting_session", {**ROLE, "crafts_by_recipe": {"bench": 3}})
        self.assertEqual(fits["stock_comparison"]["status"], "covered_by_recorded_counts")
        self.assertEqual([(row["slug"], row["crafts"]) for row in short["stock_comparison"]["smaller_batches"]],
                         [("bench", 1)])
        self.assertEqual([(row["slug"], row["extra_crafts"]) for row in mixed["stock_comparison"]["smaller_batches"]],
                         [("bench", 1)])
        self.assertEqual([(row["slug"], row["crafts"]) for row in single["stock_comparison"]["smaller_batches"]],
                         [("bench", 2)])

    async def test_saved_batch_and_counts_for_this_check_match_the_native_check(self):
        goal = str(uuid4())
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            await self.call("record_bag_counts", {**ROLE, "counts": {"material.10": 7}, "observed_at": STAMP})
            await self.call("save_goal", {"id": goal, "title": "Craft Stool", "crafts": {"stool": 3}})
            batch = await self.call("plan_crafting_session", {**ROLE, "goal_ids": [goal]})
            await self.call("save_goal", {"id": goal, "title": "Craft Stool", "crafts": {"stool": 4}})
            larger = await self.call("plan_crafting_session", {**ROLE, "goal_ids": [goal]})
            told = await self.call("plan_recipe_from_journal", {**ROLE, "slug": "stool", "crafts": 4,
                                                                "counts_for_this_check": {"material.10": 9}})
            zero = await self.call("plan_recipe_from_journal", {**ROLE, "slug": "stool", "crafts": 4,
                                                                "counts_for_this_check": {"material.10": 0}})
            saved = await self.call("plan_recipe_from_journal", {**ROLE, "slug": "stool", "crafts": 4})
        self.assertEqual((batch["stock_comparison"]["status"], batch["stock_comparison"]["allocated_counts"]),
                         ("covered_by_recorded_counts", {"material.10": 6}))
        self.assertEqual(larger["stock_comparison"]["status"], "need_more_ingredients")
        check = told["stock_comparison"]
        self.assertEqual((check["status"], check["slots"][0]["use"], check["batch_capacity"]["crafts_from_counted_stacks"]),
                         ("covered_by_recorded_counts", {"material.10": 8}, 4))
        self.assertEqual([(row["quantity"], row["source"]) for row in check["records_used"]], [(9, "this_check")])
        self.assertEqual((zero["stock_comparison"]["status"], zero["stock_comparison"]["slots"][0]["unfilled"]),
                         ("need_more_ingredients", 8))
        # The one-off counts were never saved.
        self.assertEqual([row["quantity"] for row in saved["stock_comparison"]["records_used"]], [7])


if __name__ == "__main__":
    unittest.main()
