"""Verify farming advice uses the player's reported conditions and only fixed public lookup paths."""

import unittest
from unittest.mock import patch

from petit_mcp import farming


class FarmingPlan(unittest.IsolatedAsyncioTestCase):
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
