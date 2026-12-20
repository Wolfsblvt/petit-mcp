"""Verify scaled shopping lists with alternative ingredients or partially named materials."""

from datetime import datetime
import unittest
from unittest.mock import patch

from petit_mcp import recipes, server, visits


class RecipePlans(unittest.IsolatedAsyncioTestCase):
    async def test_chef_progress_uses_the_next_levels_requirement_and_does_not_skip_missing_levels(self):
        rows = [
            {"level": 4, "requirement": "Current requirement", "unlocks": "Current unlock"},
            {"level": 5, "requirement": "Next requirement", "unlocks": "Next unlock"},
            {"level": 7, "unlocks": "Later unlock"},
        ]
        def table(path, **params):
            self.assertEqual((path, params), ("/datasets/cooking", {"langs": "eng"}))
            return {"status": "ok", "source": "fixture",
                    "data": {"sections": [{"id": "chef-levels", "rows": rows}]}}

        with patch("petit_mcp.catalogue.fetch", side_effect=table):
            _, answer = await server.mcp.call_tool("plan_chef_progress", {"chef_level": 4})
            _, missing = await server.mcp.call_tool("plan_chef_progress", {"chef_level": 5})
        self.assertEqual(answer["next"], {"level": 5, "title": None, "requirement": "Next requirement",
                                          "unlocks": "Next unlock"})
        self.assertEqual(answer["current"]["requirement"], "Current requirement")
        self.assertIsNone(missing["next"])
        self.assertEqual(missing["highest_listed_level"], 7)

    async def test_pantry_compares_each_dish_against_the_same_counts(self):
        foods = ["stew", "tea", "cakes", "pie", "toast"]
        rows = [{"chef": 1, "cookware": "Pot", "dish": [{"ref": f"recipe.{i}", "name": name}]}
                for i, name in enumerate(foods, 1)]
        items = {f"recipe.{i}": {"slug": name, "name": name} for i, name in enumerate(foods, 1)}
        counts = [{"item_id": "crop.1", "quantity": 2, "observed_at": "2026-03-01T10:00:00Z"}]
        async def recipe(slug, crafts, language):
            if slug == "toast":
                return {"status": "rate_limited", "retry_after": "20"}
            item = "crop.2" if slug == "cakes" else "crop.1"
            return {"status": "ok", "requirements": [{"label": "Fruit", "quantity": 2,
                    "grade": "rare" if slug == "pie" else None, "alternatives": [{"id": item}]}]}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": {"sections": [{"id": "dishes", "rows": rows}]}}), \
                patch("petit_mcp.catalogue.describe_items", return_value=items), patch("petit_mcp.recipes.plan", side_effect=recipe):
            answer = await recipes.pantry_dishes({"recipe.1": "discovered"}, counts, "42", "test", 1, "Pot", "eng", 6, 0)
        self.assertEqual([(d["slug"], d["stock_status"]) for d in answer["dishes"]], [
            ("stew", "covered_by_recorded_counts"), ("tea", "covered_by_recorded_counts"),
            ("pie", "check_ingredient_grades"), ("cakes", "check_unrecorded_counts"), ("toast", "recipe_unavailable")])
        self.assertEqual(answer["dishes"][0]["journal_state"], "discovered")
        self.assertEqual(answer["dishes"][1]["slots"][0]["use"], {"crop.1": 2})
        self.assertEqual(answer["dishes"][1]["counts_used"], counts)
        self.assertEqual(answer["dishes"][2]["check_grades_for"], [{"ingredient": "Fruit", "grade": "rare"}])
        self.assertEqual(answer["dishes"][-1]["retry_after"], "20")

    async def test_pantry_without_counted_stock_can_answer_locally(self):
        with patch("petit_mcp.catalogue.fetch") as lookup:
            answer = await recipes.pantry_dishes({}, [{"item_id": "crop.1", "quantity": 0}], "42", "test", None, None, "eng", 4, 0)
            self.assertEqual(answer["status"], "needs_bag_counts")
            lookup.assert_not_awaited()

    async def test_reward_checks_undiscovered_dishes_until_one_fits_and_preserves_known_zero(self):
        foods = ["Apple Pie", "Berry Pie", "Fruit Tea", "Squash Soup"]
        rows = [{"chef": 1, "cookware": "Pot", "dish": [{"ref": f"recipe.{i}", "name": name}]}
                for i, name in enumerate(foods, 1)]
        items = {f"recipe.{i}": {"slug": f"dish-{i}", "name": name} for i, name in enumerate(foods, 1)}
        counts = [{"item_id": "crop.1", "quantity": 0, "observed_at": "2026-03-01T10:00:00Z"},
                  {"item_id": "crop.2", "quantity": 2, "observed_at": "2026-03-02T10:00:00Z"}]
        def recipe(slug, crafts, language):
            item = "crop.2" if slug == "dish-3" else "crop.1"
            return {"status": "ok", "requirements": [{"label": "Fruit", "quantity": 2,
                    "alternatives": [{"id": item, "name": "Apple" if item == "crop.2" else None}]}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {
                "status": "ok", "source": "fixture", "data": {"sections": [{"id": "dishes", "rows": rows}]}}), \
                patch("petit_mcp.catalogue.describe_items", return_value=items), patch("petit_mcp.recipes.plan", side_effect=recipe) as lookup:
            states = {"recipe.1": "discovered", "recipe.2": "wanted"}
            choice = await recipes.reward_dish(states, "eng", counts, "42", "test")
            self.assertEqual(choice["name"], "Fruit Tea")
            self.assertEqual(choice["stock_status"], "covered_by_recorded_counts")
            self.assertEqual(choice["counts_used"], [{**counts[1], "name": "Apple"}])
            self.assertEqual((choice["dishes_compared"], choice["eligible_dishes"]), (2, 3))
            self.assertEqual([call.args[0] for call in lookup.await_args_list], ["dish-2", "dish-3"])
            reports = visits.GiftReports({"Apple": datetime.fromisoformat("2026-03-02T11:00:00Z")})
            later = await recipes.reward_dish(states, "eng", counts, "42", "test", reports=reports)
            self.assertEqual(later["dishes_compared"], 3)
            self.assertEqual(later["stock_status"], "check_recent_gifts")
            self.assertIn("Recount Apple [crop.2]", later["check"])
            first_visit = await recipes.reward_dish(states, "eng", [], "42", "test")
            self.assertEqual((first_visit["name"], first_visit["stock_status"]), ("Berry Pie", "check_unrecorded_counts"))
            self.assertEqual(first_visit["counts_used"], [])
            self.assertEqual([(s["ingredient"], s["needed"], s["use"]) for s in first_visit["slots"]],
                             [("Fruit", 2, {})])
            states["recipe.3"] = "discovered"
            short = await recipes.reward_dish(states, "eng", counts[:1], "42", "test")
            self.assertEqual((short["name"], short["stock_status"], short["slots"][0]["unfilled"]),
                             ("Berry Pie", "need_more_ingredients", 2))

    async def shopping_list(self, **fields):
        data = {"kind": "recipe", "id": "recipe.1", "outputQty": 2, **fields}
        with patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": data}):
            return await recipes.plan("fixture", 3, "eng")

    async def test_alternatives_share_one_scaled_slot(self):
        fits = [{"id": "crop.1"}, {"id": "crop.2"}]
        result = await self.shopping_list(dish={"slots": [{"grade": "rare", "qty": 2,
            "options": [{"fits": fits, "partial": True}, {"fits": fits[:1]}]}]})
        slot, = result["requirements"]
        self.assertEqual((result["expected_output"], slot["quantity"]), (6, 6))
        self.assertEqual([item["id"] for item in slot["alternatives"]], ["crop.1", "crop.2"])
        self.assertTrue(slot["options_partial"])

    async def test_material_identity_survives_failed_name_lookup(self):
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            result = await self.shopping_list(materials=[{"item": {"id": "fixture.1"}, "qty": 5}])
        slot, = result["requirements"]
        self.assertEqual((slot["quantity"], slot["alternatives"][0]["id"]), (15, "fixture.1"))
        self.assertIsNone(slot["label"])

    async def test_missing_recipe_coverage_does_not_imply_free_output(self):
        result = await self.shopping_list(outputQty=None)
        self.assertFalse(result["has_listed_requirements"])
        self.assertIsNone(result["expected_output"])
