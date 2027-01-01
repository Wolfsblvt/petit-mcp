"""Verify farming advice uses the player's reported conditions and only fixed public lookup paths."""

import unittest
from unittest.mock import patch

from petit_mcp import farming, server


class FarmingPlan(unittest.IsolatedAsyncioTestCase):
    async def test_radiant_name_resolves_base_crop_and_preserves_relative_weight_and_composter_clues(self):
        wheat = {"eng": "Wheat", "deu": "Weizen"}
        aqua = {"ref": "forage.10", "name": {"eng": "Aqua Crown Wheat", "deu": "Seegrüner Weizen"}}
        red = {"ref": "forage.11", "name": {"eng": "Red Crown Wheat"}}
        fertilizer = {"name": {"eng": "Sample fertilizer", "deu": "Beispieldünger"}}
        guide = {"sections": [
            {"id": "grades", "rows": [{"grade": "Radiant Crown", "level": 9}]},
            {"id": "radiant-colors", "rows": [
                {"crop": wheat, "variant": [aqua], "color": {"eng": "Green", "deu": "Grün"}, "base": 0, "boosted": 40},
                {"crop": wheat, "variant": [red], "color": "Red", "base": 30, "boosted": 40}]},
            {"id": "fertilizers", "rows": [{"level": 3, "fertilizer": [fertilizer]}]},
            {"id": "yield", "rows": [
                {"crops": {"eng": "Wheat, Rice"}, "points": 50,
                 "effect": {"eng": "More produce", "deu": "Mehr Ertrag"}},
                {"crops": {"eng": "Tomato"}, "points": 100, "effect": "Other crop"}]},
            {"id": "pests", "rows": [
                {"crops": {"eng": "Wheat, Rice"}, "points": 15, "chance": 0},
                {"crops": {"eng": "Tomato"}, "points": 15, "chance": 10.0}]},
            {"id": "composter-materials", "rows": [
                {"material": {"eng": "Grass", "deu": "Gras"}, "adds": {"eng": "Yield", "deu": "Ertrag"},
                 "favors": [fertilizer]},
                {"material": "Fish", "adds": "Growth", "favors": [{"name": "Different fertilizer"}]}]},
        ]}
        crops = {"sections": [
            {"id": "crops", "rows": [{"crop": wheat, "seed": [{"name": "Wheat Seed"}], "limit": 20,
                                         "stages": 2, "days_to_harvest": 2, "harvests": 3}]},
            {"id": "wheat", "title": wheat, "rows": [
                {"grade": "Radiant Crown", "item": [aqua], "sell": 225,
                 "plant": [{"name": "Sample Aqua Plant"}]},
                {"grade": "Radiant Crown", "item": [red], "sell": 270, "market_low": 135, "market_high": 540}]},
        ]}

        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {
                "status": "ok", "data": guide if path == "/datasets/farming" else crops}) as lookup:
            args = {"crop": "Seegrüner Weizen", "target_grade": "radiant_crown", "farming_skill": 3, "language": "deu"}
            _, answer = await server.mcp.call_tool("plan_crop_care", args)
            _, base = await server.mcp.call_tool("plan_crop_care", {**args, "crop": "Wheat"})
        self.assertEqual(answer["crop"]["name"], "Weizen")
        self.assertEqual(answer["crop"]["seeds"], [{"name": "Wheat Seed"}])
        self.assertEqual(answer["crop"]["listed_seed_purchase_limit"], 20)
        self.assertEqual((answer["crop"]["growth_stages"], answer["crop"]["days_to_first_harvest"],
                          answer["crop"]["listed_harvests"]), (2, 2, 3))
        self.assertIn("Tagen bis zur ersten Ernte", answer["coverage"])
        self.assertEqual(answer["crop"]["yield_steps"], [{"yield_points": 50, "effect": "Mehr Ertrag"}])
        self.assertEqual(answer["crop"]["pest_risk_steps"], [{"pest_points": 15, "chance_percent": 0}])
        harvest, = answer["crop"]["harvest_reference"]
        self.assertEqual(harvest["item"]["ref"], "forage.10")
        self.assertEqual(harvest["base_sell_dough"], 225)
        self.assertIsNone(harvest["greenmarket_high_dough"])
        self.assertEqual(harvest["mature_plants"], [{"name": "Sample Aqua Plant"}])
        self.assertEqual([row["base_sell_dough"] for row in base["crop"]["harvest_reference"]], [225, 270])
        variant, = answer["radiant_variants"]
        self.assertEqual((variant["variants"][0]["ref"], variant["nearby_plant_color"],
                          variant["base_weight"], variant["weight_with_color"]), ("forage.10", "Grün", 0, 40))
        self.assertEqual(len(base["radiant_variants"]), 2)
        self.assertEqual(answer["target"]["skill_status"], "higher_level_needed")
        self.assertEqual(answer["fertilizers_at_reported_skill"][0]["composter_materials"],
                         [{"material": "Gras", "contribution": "Ertrag"}])
        self.assertTrue(all(call.kwargs == {"langs": "deu,eng"} for call in lookup.await_args_list))

    async def test_reported_plot_and_skill_determine_care_and_unlocks(self):
        guide = {"sections": [
            {"id": "grades", "rows": [{"grade": {"eng": "Plump"}, "level": 2, "how": {"eng": "Group planting"}}]},
            {"id": "care", "rows": [{"check": {"eng": "The plot is watered"}, "effect": {"eng": "Water helps."}},
                                     {"check": {"eng": "Pests are on the plant"}, "effect": {"eng": "Lower quality."}}]},
            {"id": "levels", "rows": [{"level": 6}, {"level": 3, "goal": {"eng": "Harvest 20 crops."},
                "reward": [{"name": {"eng": "Sample Seeds"}, "qty": 10, "itemId": 123}],
                "unlockedItems": [{"name": {"eng": "Sample Seeds"}, "itemId": 123}]}]},
            {"id": "fertilizers", "rows": [{"level": 3, "fertilizer": [{"name": {"eng": "Yield fertilizer"}}]},
                                            {"level": 4, "fertilizer": [{"name": {"eng": "Quality fertilizer"}}]}]}]}
        crops = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Wheat"}, "stages": 1, "seed_price": 2}]},
                              {"id": "wheat", "title": {"eng": "Wheat"}, "rows": [{"grade": {"eng": "Plump"},
                               "item": [{"ref": "forage.5", "name": {"eng": "Plump Wheat"}}]}]}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **kw: {"status": "ok",
                   "data": guide if path == "/datasets/farming" else crops}) as lookup:
            answer = await farming.plan("WHEAT", "plump", 2, False, None, "eng")
            self.assertEqual([c.args for c in lookup.await_args_list], [("/datasets/farming",), ("/datasets/crop-grades",)])
            self.assertEqual(answer["target"]["skill_status"], "level_met")
            self.assertEqual([c["basis"] for c in answer["care_now"]], ["player_report", "condition_unknown"])
            milestone = answer["next_listed_skill_level"]
            self.assertEqual(milestone["level"], 3)
            self.assertEqual(milestone["rewards"], [{"name": "Sample Seeds", "qty": 10, "itemId": 123}])
            self.assertEqual(milestone["unlocked_items"], [{"name": "Sample Seeds", "itemId": 123}])
            self.assertEqual(answer["fertilizers_at_reported_skill"], [])
            self.assertEqual(answer["crop"]["listed_target_variants"][0]["ref"], "forage.5")
            earlier = await farming.plan(None, "plump", 1, True, False, "eng")
            self.assertEqual((earlier["target"]["skill_status"], earlier["care_now"]), ("higher_level_needed", []))
            fresh = await farming.plan("private plot name", "stunted", 3, False, True, "eng")
            self.assertEqual(fresh["crop"]["status"], "choose_crop")
            self.assertNotIn("yield_steps", fresh["crop"])
            self.assertEqual(fresh["next_listed_skill_level"]["unlocked_items"], [])
            self.assertEqual(fresh["care_now"], [])
            self.assertEqual([row["required_skill"] for row in fresh["fertilizers_at_reported_skill"]], [3])

    async def test_only_a_confirmed_problem_moves_a_plot_before_a_scheduled_goal(self):
        guide = {"sections": [
            {"id": "grades", "rows": [{"grade": {"eng": "Regular"}, "level": 1}]},
            {"id": "care", "rows": [{"check": {"eng": "The plot is watered"}, "effect": {"eng": "Water helps."}},
                                     {"check": {"eng": "Pests are on the plant"}, "effect": {"eng": "Lower quality."}}]}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": guide}):
            moves = [{"action": "Visit the orchard"}]
            report = await farming.include(moves, farming.Plot(pests_present=True), "eng")
            self.assertEqual([m["action"] for m in moves], ["Remove the pests.", "Visit the orchard"])
            self.assertEqual(moves[0]["plot_condition"], "pests_present")
            self.assertEqual(report["plot"], {"target_grade": "regular", "pests_present": True})
            moves = moves[1:]
            await farming.include(moves, farming.Plot(pests_present=False), "eng")
            self.assertEqual([m["action"] for m in moves], ["Visit the orchard", "Check whether the plot is watered for this stage."])
            moves = moves[:1]
            await farming.include(moves, farming.Plot(watered_this_stage=True, pests_present=False), "eng")
            self.assertEqual(moves, [{"action": "Visit the orchard"}])

    async def test_reference_failure_keeps_unknown_skill_and_retry_information(self):
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "23"}) as lookup:
            answer = await farming.plan(None, "regular", None, None, None, "eng")
            lookup.assert_awaited_once_with("/datasets/farming", langs="eng")
        self.assertEqual((answer["status"], answer["guide"]["retry_after"]), ("rate_limited", "23"))
        self.assertEqual(answer["target"]["skill_status"], "unknown")
        self.assertIsNone(answer["next_listed_skill_level"])
