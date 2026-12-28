"""Compare grade-specific public reference values without sending personal shop data."""

import unittest
from unittest.mock import patch

from petit_mcp import crop_prices


class HomeBidContext(unittest.IsolatedAsyncioTestCase):
    async def test_exact_grade_outliers_unpriced_grades_and_expired_reading(self):
        def grade(identity, name, **prices):
            return {"item": [{"ref": identity, "name": {"eng": "Fixture crop"}}], "grade": {"eng": name}, **prices}
        table = {"sections": [{"id": "fixture", "rows": [
            grade("forage.10", "Regular", sell=12, market_low=6, market_high=24),
            grade("forage.11", "Plump", sell=25),
            grade("crop.12", "Regular", sell=2, market_low=1, market_high=4),
            grade("crop.13", "Regular"), grade("forage.13", "Regular")]}]}
        shop = {"source": "fixture shop", "observed_at": "2026-03-01T10:00:00Z", "facts": {
            "crop_refresh_end_unix": "1772362800", "crops": [
                {"id": item, "unit_price": bid, "name": "private label"} for item, bid in
                [(10, 7), (11, 55), (12, 9), (13, 1), (14, 1), (14, 2), (15, 3)]]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}) as fetch:
            answer = await crop_prices.home_bids(shop, "eng")
        fetch.assert_awaited_once_with("/datasets/crop-grades", langs="eng")
        self.assertEqual(answer["price_period"], "expired")
        regular, plump, outside, ambiguous, first, second, missing = answer["bids"]
        self.assertEqual((regular["above_minimum"], regular["below_maximum"], regular["difference_from_base"]), (1, 17, -5))
        self.assertEqual((plump["status"], plump["difference_from_base"]), ("range_unavailable", 30))
        self.assertEqual((outside["status"], ambiguous["status"]), ("outside_published_range", "ambiguous_reference"))
        self.assertEqual((first["status"], second["status"]), ("conflicting_observed_bids", "conflicting_observed_bids"))
        self.assertEqual(missing["status"], "unmatched_item_id")
        self.assertNotIn("above_minimum", outside)

    async def test_a_bid_the_player_heard_about_has_a_published_price_without_any_reading(self):
        def grade(identity, name, title, **prices):
            return {"item": [{"ref": identity, "name": title}], "grade": {"eng": name}, **prices}
        table = {"sections": [{"id": "potato", "rows": [
            grade("forage.40", "Regular", {"eng": "Potato", "deu": "Kartoffel"}, sell=24, market_low=12, market_high=48),
            grade("forage.42", "Plump", {"eng": "Plump Potato"}, sell=50)]}]}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}) as fetch:
            for said in ("potatoes", "Kartoffel", "40"):
                price = (await crop_prices.published(said))["published_price"]
                self.assertEqual((price["crop"], price["grade"], price["normal_price"], price["greenmarket_range"]),
                                 ("Potato", "Regular", 24, [12, 48]))
            self.assertNotIn("greenmarket_range", (await crop_prices.published("plump-potato"))["published_price"])
            self.assertEqual((await crop_prices.published("Turnip"))["published_price"]["status"], "not_a_listed_crop")
            unread = {"status": "no_observation", "action": "Open the shop."}
            asked = await crop_prices.judge(unread, "deu", "Potato")
            self.assertEqual((asked["status"], asked["published_price"]["crop"], asked["published_price"]["greenmarket_range"]),
                             ("no_observation", "Kartoffel", [12, 48]))
            self.assertEqual((await crop_prices.judge(None, "eng", "Turnip"))["published_price"]["status"], "not_a_listed_crop")
            fetch.return_value = {"status": "source_unavailable"}
            self.assertEqual((await crop_prices.judge(None, "eng", "Turnip"))["published_price"]["status"], "price_not_found")
            self.assertEqual(await crop_prices.judge(unread, "eng", None), unread)
        self.assertEqual({(call.args, tuple(call.kwargs)) for call in fetch.await_args_list}, {(("/datasets/crop-grades",), ())})

    async def test_missing_and_empty_readings_and_catalogue_backoff(self):
        shop = {"source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "facts": {}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "12"}) as fetch:
            self.assertEqual((await crop_prices.home_bids(shop, "eng"))["status"], "crop_section_unavailable")
            shop["facts"]["crops"] = []
            self.assertEqual((await crop_prices.home_bids(shop, "eng"))["status"], "no_listed_crops")
            fetch.assert_not_awaited()
            shop["facts"]["crops"] = [{"id": 10, "unit_price": 17}]
            answer = await crop_prices.home_bids(shop, "eng")
        self.assertEqual((answer["status"], answer["price_period"]), ("rate_limited", "unknown"))
        self.assertEqual(answer["bids"][0]["observed_unit_bid"], 17)
        self.assertEqual(answer["catalogue"]["retry_after"], "12")
