"""Verify that shopping budgets, dated seed sightings and visit options stay distinct."""

import unittest
from unittest.mock import patch

from petit_mcp import seed_shopping


class SeedShopping(unittest.IsolatedAsyncioTestCase):
    async def test_each_stop_adds_the_most_names_still_missing_after_home(self):
        shelf = {"facts": {"seeds": [{"name": "Wheat"}, {"name": "Rice"},
                                     {"name": "Corn", "stale_period": True}]}}
        board = {"facts": {"entries": [
            {"name": name, "visit_code": code, "stale_period": False}
            for code, seeds in [("Hill", ["Wheat", "Rice", "Corn"]), ("Lake", ["Corn", "Peas"]),
                                ("Garden", ["Peas", "Beans"]), ("Field", ["Beans"])] for name in seeds]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            result = await seed_shopping.plan(dict.fromkeys(["Wheat", "Rice", "Corn", "Peas", "Beans", "Mint"], 2),
                                              shelf, board, "eng")
        self.assertEqual(result["listed_stops"][0]["visit_code"], "Hill")
        self.assertEqual(result["suggested_route"], {
            "check_home": ["Wheat", "Rice"],
            "visits": [{"visit_code": "Garden", "requests": ["Peas", "Beans"]},
                       {"visit_code": "Hill", "requests": ["Corn"]}],
            "unlocated": ["Mint"]})

    async def test_budget_and_stops_use_distinct_evidence(self):
        wheat = {"id": 41, "name": "Wheat Seeds"}
        rice = {"id": 42, "name": "Rice Seeds"}
        table = [{"crop": {"eng": "Wheat", "deu": "Weizen"}, "seed": [{"name": {"eng": "Wheat Seeds", "deu": "Weizen-Samen"}}],
                  "seed_price": 2, "limit": 20},
                 {"crop": {"eng": "Rice"}, "seed": [{"name": {"eng": "Rice Seeds"}}], "seed_price": 3}]
        home = {"observed_at": "2026-03-01T10:00:00Z", "facts": {"seeds": [wheat], "crop_refresh_end_unix": 1}}
        board = {"observed_at": "2026-03-02T10:00:00Z", "facts": {"entries": [
            {**wheat, "stale_period": False, "visit_code": "Garden"}, {**rice, "stale_period": False, "visit_code": "Garden"},
            {**rice, "stale_period": False, "visit_code": "Hill"}, {**rice, "stale_period": False, "visit_code": None},
            {**wheat, "stale_period": True, "visit_code": "Old"}, {**rice, "stale_period": None, "visit_code": "Unknown"}]}}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok",
                   "data": {"sections": [{"id": "crops", "rows": table}]}}) as fetch:
            answer = await seed_shopping.plan({"Weizen": 21, "Rice Seeds": 2}, home, board, "deu")
            fetch.assert_awaited_once_with("/datasets/crop-grades", langs="deu,eng")
            self.assertEqual(answer["estimated_total_dough"], 48)
            self.assertEqual(answer["listed_stops"], [{"visit_code": "Garden", "requests": ["Weizen", "Rice Seeds"]},
                                                      {"visit_code": "Hill", "requests": ["Rice Seeds"]}])
            first, second = answer["seeds"]
            self.assertTrue(first["exceeds_listed_limit"])
            self.assertEqual(first["home"]["status"], "on_home_shelf")
            self.assertEqual(first["board"]["stale_rows_excluded"], 1)
            self.assertEqual(second["board"]["listings_without_code"], 1)
            self.assertEqual(second["board"]["unknown_period_rows"], 1)
            self.assertNotEqual(first["home"]["observed_at"], first["board"]["observed_at"])
            missing = await seed_shopping.plan({"Wheat": 2, "Unknown seed": 3}, home, board, "eng")
            self.assertIsNone(missing["estimated_total_dough"])
            self.assertEqual((missing["priced_lines"], missing["known_subtotal_dough"]), (1, 4))
            duplicate = await seed_shopping.plan({"Wheat": 1, "Wheat Seeds": 2}, home, board, "eng")
            self.assertEqual(duplicate["status"], "duplicate_crop")

    async def test_public_failure_keeps_local_observations_and_ambiguous_names_off_the_itinerary(self):
        name = "Marsh Seeds"
        home = {"observed_at": "2026-03-01T10:00:00Z", "facts": {"seeds": [{"name": name, "id": 21}]}}
        board = {"observed_at": "2026-03-01T10:01:00Z", "facts": {"entries": [
            {"id": 22, "name": name, "visit_code": "Hill", "stale_period": False}]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "30"}):
            result = await seed_shopping.plan({name: 2}, home, board, "eng")
        self.assertIsNone(result["estimated_total_dough"])
        self.assertEqual(result["reference"]["status"], "rate_limited")
        line, = result["seeds"]
        self.assertEqual(line["home"]["status"], "on_home_shelf")
        self.assertEqual(line["item_identity"], "check_matching_display_names")
        self.assertEqual(result["listed_stops"], [])
        self.assertEqual(result["suggested_route"], {"check_home": [], "visits": [], "unlocated": [name]})
