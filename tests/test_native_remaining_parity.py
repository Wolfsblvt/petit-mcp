"""Server answers for the evidence the native tests use in RemainingQuestionsTests.swift."""

import json
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server

ROLE = {"uid": "42", "server": "one"}
CROPS = {"sections": [{"id": "crops", "rows": [
    {"crop": {"eng": "Sunbean"}, "seed": [{"name": {"eng": "Sun seeds"}}], "stages": 2, "seed_price": 7, "limit": 4},
    {"crop": {"eng": "Wheat"}, "seed": [{"name": {"eng": "Wheat Seeds"}}], "seed_price": 2, "limit": 9}]}]}
INDEX = [
    {"id": "item.10", "kind": "item", "name": "Glow Moss", "slug": "glow-moss"},
    {"id": "item.11", "kind": "item", "name": "Fixture Bark", "alt": "Bark"},
    {"id": "item.12", "kind": "item", "name": "Twin Reed"},
    {"id": "furniture.12", "kind": "furniture", "name": "Twin Reed"},
    {"id": "recipe.9", "kind": "recipe", "name": "Moss Tart", "slug": "moss-tart"},
    {"id": "critter.3", "kind": "critter", "name": "Sample Moth", "slug": "sample-moth", "catalogNo": 42},
]
COOKING = {"sections": [{"id": "chef-levels", "rows": [
    {"level": 4, "requirement": "Current requirement", "unlocks": "Current unlock"},
    {"level": 5, "requirement": "Next requirement", "unlocks": "Next unlock"},
    {"level": 7, "unlocks": "Later unlock"}]}]}
MOTH = {"id": "critter.3", "kind": "critter", "slug": "sample-moth", "name": {"eng": "Sample Moth"}, "sellPrice": {"value": 12}}


async def fetch(path, **params):
    if path == "/datasets/crop-grades":
        return {"status": "ok", "source": "fixture", "data": CROPS}
    if path == "/datasets/shops":
        return {"status": "unavailable", "source": "fixture"}
    if path == "/search-index":
        return {"status": "ok", "source": "fixture", "data": INDEX}
    if path == "/datasets/cooking":
        return {"status": "ok", "source": "fixture", "data": COOKING}
    if path == "/critter/sample-moth":
        return {"status": "ok", "source": "fixture", "data": MOTH}
    raise AssertionError(f"unexpected request {path} {params}")


class NativeRemainingParity(unittest.IsolatedAsyncioTestCase):
    async def call(self, tool, args):
        result = await server.mcp.call_tool(tool, args)
        if isinstance(result, tuple):
            return result[1]
        # A tool declared as a bare dict has no output schema, so its answer arrives as one JSON text block.
        return json.loads(result[0].text)

    async def test_seed_planting_prices_only_counted_shortages(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            plan = await self.call("plan_seed_planting", {
                "targets": {"Sunbean": 3, "Wheat": 5, "Mystery": 2},
                "seed_counts": {"sunbean": 1, "Wheat": 5}, "available_dough": 20})
        self.assertEqual(plan["purchase_quantities"], {"Sunbean": 2})
        self.assertEqual({row["crop"] if "crop" in row else row["target"]: row["seeds_to_buy"] for row in plan["targets"]},
                         {"Sunbean": 2, "Wheat": 0, "Mystery": None})
        self.assertEqual(plan["shopping"]["estimated_total_dough"], 14)

    async def test_two_supplied_bids_are_only_multiplied(self):
        visiting = await self.call("compare_crop_bids", {
            "crop": "Sunbean", "quantity": 8, "currency": "Dough", "home_unit_bid": 32, "visiting_unit_bid": 45})
        home = await self.call("compare_crop_bids", {
            "crop": "Sunbean", "quantity": 2, "currency": "Dough", "home_unit_bid": 9, "visiting_unit_bid": 4})
        self.assertEqual((visiting["home_proceeds"], visiting["visiting_proceeds"], visiting["difference_if_visiting"]),
                         (256, 360, 104))
        self.assertEqual(home["difference_if_visiting"], -10)

    async def test_chef_progress_never_borrows_a_later_level(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            four = await self.call("get_chef_level_requirements", {"chef_level": 4})
            five = await self.call("get_chef_level_requirements", {"chef_level": 5})
        self.assertEqual(four["next"]["requirement"], "Next requirement")
        self.assertEqual(four["highest_listed_level"], 7)
        self.assertIsNone(five["next"])

    async def test_one_catalogue_entry(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            entry = await self.call("get_catalogue_entry", {"kind": "critter", "slug": "sample-moth"})
        self.assertEqual(entry["data"]["id"], "critter.3")
        self.assertEqual(entry["coverage"], "Community reference entry. Sell prices are static vendor references.")

    async def test_names_resolve_only_when_exactly_one_entry_fits(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            matched = await self.call("match_catalogue_names", {"names": ["glow moss", "Bark", "Twin Reed", "Unknown thing"]})
            narrowed = await self.call("match_catalogue_names", {"names": ["Twin Reed"], "kind": "furniture"})
        self.assertEqual({label: row["id"] for label, row in matched["matched"].items()},
                         {"glow moss": "item.10", "Bark": "item.11"})
        self.assertEqual({row["name"]: row["reason"] for row in matched["unresolved"]},
                         {"Twin Reed": "ambiguous", "Unknown thing": "no_exact_match"})
        self.assertEqual(narrowed["matched"]["Twin Reed"]["id"], "furniture.12")

    async def test_named_counts_keep_only_unambiguous_stacks(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.bag_names.catalogue.fetch", side_effect=fetch):
            result = await self.call("record_named_bag_counts", {**ROLE, "readings": [
                {"name": "glow moss", "quantity": 4}, {"name": "Bark", "quantity": 0},
                {"name": "Twin Reed", "quantity": 2}, {"name": "Unknown thing", "quantity": 1}]})
            conflict = await self.call("record_named_bag_counts", {**ROLE, "readings": [
                {"name": "Glow Moss", "quantity": 4}, {"name": "glow moss", "quantity": 5}]})
            saved = {row["item_id"]: row["quantity"] for row in (await server.list_ingredient_counts("42", "one"))["counts"]}
        self.assertEqual(saved, {"item.10": 4, "item.11": 0})
        self.assertEqual({row["reason"] for row in result["unresolved"]}, {"ambiguous", "no_exact_match"})
        self.assertEqual({row["reason"] for row in conflict["unresolved"]}, {"conflicting_quantities"})


if __name__ == "__main__":
    unittest.main()
