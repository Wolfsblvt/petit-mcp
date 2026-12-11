"""Use prices from one visit to price several stacks without inventing a buyer."""

import unittest

from petit_mcp.harvest import HarvestStack, harvest_sale


class HarvestSales(unittest.TestCase):
    def setUp(self):
        self.shop = {"visit": "same-read", "observed_at": "2026-03-01T12:00:00Z", "crop_period_expired": False,
                     "facts": {"crop_refresh_end_unix": 1772409600, "crops": [
                         {"id": 1, "name": "Wheat", "unit_price": 5}, {"id": 2, "name": "Corn", "unit_price": 10}]}}
        self.board = {"visit": "same-read", "observed_at": "2026-03-01T12:01:00Z", "facts": {"entries": []}}
        self.offer("Garden", 1, 8)
        self.offer("Garden", 2, 9)
        self.offer("Hill", 2, 15)
        self.offer("Hill", 1, 7)
        self.offer("Old", 1, 1000, stale=True)
        self.offer(None, 1, 2000)

    def offer(self, code, item_id, price, *, stale=False, name=None):
        self.board["facts"]["entries"].append({"id": item_id, "name": name, "unit_price": price,
                                              "visit_code": code, "stale_period": stale})

    def plan(self, *stacks):
        return harvest_sale(self.shop, self.board, [HarvestStack(crop=k, quantity=v) for k, v in stacks], 5)

    def test_compare_one_real_destination_at_a_time_and_sell_remainder_at_home(self):
        plan = self.plan(("Wheat", 2), ("Corn", 3))
        self.assertEqual(plan["home"]["total_proceeds"], 40)
        hill, garden = plan["complete_trips"]
        self.assertEqual((hill["visit_code"], hill["total_proceeds"], hill["gain_over_home"]), ("Hill", 59, 19))
        self.assertEqual((garden["total_proceeds"], garden["lines"][1]["sell_at"]), (46, "home"))
        self.assertEqual(plan["partial_trips"], [])

    def test_board_only_or_unobserved_stacks_make_unknowns_visible(self):
        self.offer("Garden", 3, 11, name="Turnip")
        known = self.plan(("Turnip", 3), ("Wheat", 2))
        self.assertIsNone(known["home"]["total_proceeds"])
        self.assertIsNone(known["complete_trips"][0]["gain_over_home"])
        self.assertEqual(known["complete_trips"][0]["total_proceeds"], 49)
        self.assertEqual(known["partial_trips"][0]["known_proceeds"], 14)
        incomplete = self.plan(("Turnip", 3), ("Unknown", 2))
        self.assertEqual(incomplete["complete_trips"], [])
        self.assertIsNone(incomplete["partial_trips"][0]["total_proceeds"])
        self.assertEqual(incomplete["partial_trips"][0]["unpriced_stacks"], 1)

    def test_require_one_identity_and_one_consistent_price_per_destination(self):
        self.assertEqual(self.plan(("Wheat", 1), ("1", 1))["status"], "duplicate_crop")
        self.offer("Confused", 4, 90, name="Wheat")
        self.assertEqual(self.plan(("Wheat", 1))["status"], "choose_crop_id")
        self.offer("Hill", 1, 300)
        plan = self.plan(("1", 2), ("Corn", 3))
        hill = plan["complete_trips"][0]
        self.assertEqual((hill["visit_code"], hill["total_proceeds"]), ("Hill", 55))
        self.assertTrue(hill["lines"][0]["conflicting_visit_bids"])
        self.shop["crop_period_expired"] = True
        self.assertEqual(self.plan(("Corn", 1))["status"], "needs_fresh_prices")
        self.board["visit"] = "different"
        self.assertEqual(self.plan(("Corn", 1))["status"], "needs_joint_refresh")
