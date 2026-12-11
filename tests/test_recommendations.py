"""Check recommendations against the facts available for this play session."""

from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from petit_mcp.connect import save
from petit_mcp.journal import Journal
from petit_mcp.server import find_crop_buyers, forget_crop_watch, get_connection_status, list_crop_watches, watch_crop_price, what_should_i_do_next


class Recommendations(unittest.TestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.root = Path(state.name)
        env = patch("petit_mcp.server.private_dir", return_value=self.root)
        env.start()
        self.addCleanup(env.stop)

    def market(self, visit="single-read", end="4102444800"):
        common = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "visit": "single-read"}
        save(self.root / "shop.json", {**common, "kind": "shop", "facts": {
            "crop_refresh_end_unix": end, "crops": [{"id": 14, "name": "Test crop", "unit_price": 10}]}})
        rows = [{"id": 14, "unit_price": 20, "stale_period": False},
                {"id": 14, "unit_price": 50, "stale_period": True},
                {"id": 30, "unit_price": 90, "stale_period": False}]
        save(self.root / "crop_list.json", {**common, "visit": visit, "kind": "crop_list", "facts": {"entries": rows}})

    def test_best_matching_current_bid_and_recorded_collection_gap(self):
        self.market()
        Journal(self.root / "companion.sqlite3").remember({
            "role": {"uid": "42", "server": "fixture"}, "observed_at": "2026-01-02T00:00:00+00:00",
            "source": "HoYoLAB Planet Card", "facts": {"omnidex": {"categories": [
                {"type_id": 1, "collected": "4", "total": "7"}, {"type_id": 2, "collected": 5, "total": 6}]}}})
        buyers = find_crop_buyers("TEST CROP", 3)
        self.assertEqual(buyers["alternatives"][0]["gain_over_home"], 30)
        self.assertEqual(buyers["matching_listings"], 1)
        ideas = what_should_i_do_next(crop="TEST CROP", quantity=3)["recommendations"]
        self.assertIn("30 more", ideas[0]["reason"])
        self.assertIn("plants", ideas[1]["action"])
        self.assertIn("1 remaining", ideas[1]["reason"])

    def test_comparison_requires_same_visit_and_known_active_period(self):
        self.market(visit="earlier")
        self.assertEqual(find_crop_buyers("Test crop")["status"], "needs_joint_refresh")
        for end in (None, "2"):
            self.market(end=end)
            self.assertEqual(find_crop_buyers("Test crop")["status"], "needs_fresh_prices")

    def test_connection_status_separates_profile_presence_and_saved_data(self):
        (self.root / "browser").mkdir()
        empty = get_connection_status()
        self.assertEqual(empty["status"], "no_saved_observations")
        self.assertTrue(empty["local_browser_profile_present"])
        self.assertFalse((self.root / "companion.sqlite3").exists())
        self.market(end="2")
        result = get_connection_status()
        self.assertEqual(result["status"], "has_observations")
        self.assertTrue(result["market_views"]["shop"]["crop_period_expired"])
        self.assertEqual(result["planet_cards"], [])

    def test_watch_matches_current_board_or_home_and_expires(self):
        self.market()
        watch_crop_price("Test Crop", 20)
        watch_crop_price("test crop", 18)
        hit, = list_crop_watches()["watches"]
        self.assertEqual((hit["location"], hit["unit_bid"], hit["status"]), ("board", 20, "target_met"))
        self.assertEqual(what_should_i_do_next()["recommendations"][0]["watch"], hit)
        self.market(visit="separate")
        self.assertEqual(list_crop_watches()["watches"][0]["status"], "needs_board_read")
        watch_crop_price("test crop", 10)
        self.assertEqual(list_crop_watches()["watches"][0]["location"], "home")
        self.market(end="2")
        self.assertEqual(list_crop_watches()["watches"][0]["status"], "needs_fresh_prices")
        self.assertNotIn("watch", what_should_i_do_next()["recommendations"][0])
        self.assertTrue(forget_crop_watch("Test Crop")["deleted"])
        self.assertEqual(list_crop_watches()["watches"], [])
