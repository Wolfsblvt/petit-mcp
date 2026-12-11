"""Verify ingredient substitutions, incomplete bag knowledge, and the player's local journal."""

from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.ingredients import compare_stock
from petit_mcp.journal import Journal


def slot(label, count, *items, partial=False):
    return {"label": label, "quantity": count, "alternatives": [{"id": item} for item in items], "options_partial": partial}


class IngredientPlans(unittest.IsolatedAsyncioTestCase):
    def test_substitute_in_an_earlier_slot_to_leave_a_specific_item_for_the_next(self):
        slots = [slot("Fruit", 2, "fruit.red", "fruit.blue"), slot("Red fruit", 2, "fruit.red")]
        plan = compare_stock(slots, {"fruit.red": 2, "fruit.blue": 2})
        self.assertEqual(plan["status"], "covered_by_recorded_counts")
        self.assertEqual([s["use"] for s in plan["slots"]], [{"fruit.blue": 2}, {"fruit.red": 2}])
        short = compare_stock(slots, {"fruit.red": 2, "fruit.blue": 0})
        self.assertEqual(short["status"], "need_more_ingredients")
        self.assertEqual(sum(s["unfilled"] for s in short["slots"]), 2)

    def test_absence_partial_catalogue_and_reported_zero(self):
        slots = [slot("Carrot", 3, "crop.carrot", "crop.plump")]
        partial = compare_stock(slots, {"crop.carrot": 1})
        self.assertEqual(partial["status"], "check_unrecorded_counts")
        self.assertEqual(partial["slots"][0]["unrecorded_options"], ["crop.plump"])
        self.assertIsNone(partial["slots"][0]["minimum_short_from_recorded_counts"])
        zero = compare_stock(slots, {"crop.carrot": 1, "crop.plump": 0})
        self.assertEqual(zero["slots"][0]["minimum_short_from_recorded_counts"], 2)
        slots[0]["options_partial"] = True
        self.assertEqual(compare_stock(slots, {"crop.carrot": 1, "crop.plump": 0})["status"], "check_unrecorded_counts")
        self.assertEqual(compare_stock(slots + [slot("Wood", 5, "wood.1")], {"wood.1": 2})["status"], "need_more_ingredients")
        self.assertEqual(compare_stock([], {})["status"], "incomplete_recipe")
        self.assertEqual(compare_stock([slot("Wood", None, "wood.1")], {"wood.1": 7})["status"], "incomplete_recipe")

    async def test_only_the_selected_planets_dated_counts_are_used(self):
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}):
            stamp = datetime.fromisoformat("2026-03-04T10:00:00+00:00")
            server.record_ingredient_count("42", "one", "wood.1", 2, stamp)
            server.record_ingredient_count("42", "two", "wood.1", 5, stamp)
            server.record_ingredient_count("42", "one", "shell.1", 17, stamp)
            stale = server.record_ingredient_count("42", "one", "wood.1", 7, stamp.replace(day=3))
            self.assertEqual(stale["status"], "newer_count_preserved")
            recipe = {"status": "ok", "requirements": [slot("Wood", 5, "wood.1")]}
            with patch("petit_mcp.recipes.plan", return_value=recipe):
                result = await server.plan_recipe_from_journal("42", "one", "test-table")
            comparison = result["stock_comparison"]
            self.assertEqual(comparison["slots"][0]["unfilled"], 3)
            self.assertEqual([r["item_id"] for r in comparison["records_used"]], ["wood.1"])
            self.assertIn("observed_at", comparison["records_used"][0])
            self.assertTrue(server.forget_ingredient_count("42", "one", "wood.1")["removed"])
            self.assertEqual(Journal(Path(temp) / "companion.sqlite3").ingredient_counts("42", "two")[0]["quantity"], 5)
