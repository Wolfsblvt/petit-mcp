"""Verify scaled shopping lists with alternative ingredients or partially named materials."""

import unittest
from unittest.mock import patch

from petit_mcp import recipes


class RecipePlans(unittest.IsolatedAsyncioTestCase):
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
