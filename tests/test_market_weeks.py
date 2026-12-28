"""Sell now or wait? Synthetic calendar only."""

from datetime import datetime
import json
import os
import tempfile
import unittest
from unittest.mock import patch

from petit_mcp import catalogue, market_weeks, server


def week(start, end, *crops):
    return {"start": f"2026-{start}T06:00:00", "end": f"2026-{end}T05:59:59", "groups": [{"crops": list(crops), "value": 100}]}


TOMATO, WHEAT, PEAR = {"eng": "Tomato", "deu": "Tomate"}, {"eng": "Wheat", "deu": "Weizen"}, {"eng": "Pear", "deu": "Birne"}
CALENDAR = {"seasons": [], "market": [week("03-15", "03-22", TOMATO), week("03-08", "03-15", WHEAT), week("03-01", "03-08", TOMATO),
                                      week("03-22", "03-29", WHEAT)]}


class FeaturedWeeks(unittest.IsolatedAsyncioTestCase):
    async def weeks(self, crops, day="2026-03-10T12:00:00+00:00", region="os_euro", data=CALENDAR):
        self.requests = []

        async def fetch(path, **params):
            self.requests.append((path, params))
            return {"status": "ok", "data": data} if data else {"status": "rate_limited"}

        with patch.object(catalogue, "fetch", side_effect=fetch):
            return await market_weeks.featured(crops, region, datetime.fromisoformat(day))

    async def test_a_crop_shows_its_running_week_and_the_next_one_soonest_first(self):
        found = (await self.weeks({"Tomato": ["Tomato"], "Wheat": ["Wheat"], "Pear": ["Pear"]}))["greenmarket_weeks"]
        wheat, tomato = found["crops"]
        self.assertEqual(wheat, {"crop": "Wheat", "featured_now_until": "2026-03-15T05:59:59",
                                 "next_featured": {"start": "2026-03-22T06:00:00", "end": "2026-03-29T05:59:59", "days_away": 12}})
        self.assertEqual((tomato["crop"], tomato["next_featured"]["days_away"]), ("Tomato", 5))
        self.assertIn("not a promised better price", found["meaning"])
        self.assertEqual(self.requests, [("/datasets/calendar", {})])

    async def test_the_players_words_languages_and_grades_find_the_crop(self):
        for said in ("tomatoes", "Tomate", "Dreamcrown Tomato", "plump-tomato", "Jade Crown Tomato"):
            with self.subTest(said):
                self.assertEqual((await self.weeks({said: [said]}))["greenmarket_weeks"]["crops"][0]["next_featured"]["days_away"], 5)
        self.assertEqual(await self.weeks({"Tomato Soup": ["Tomato Soup"]}), {})

    async def test_the_week_changes_on_the_planets_own_server_clock(self):
        # 23:00 UTC is already 07:00 on the Asia server, one hour into the new week, and midnight in Europe.
        for region, running in (("os_asia", "Tomato"), ("os_euro", "Wheat")):
            found = (await self.weeks({"Tomato": ["Tomato"], "Wheat": ["Wheat"]}, "2026-03-14T23:00:00+00:00", region))["greenmarket_weeks"]
            self.assertEqual([row["crop"] for row in found["crops"] if "featured_now_until" in row], [running])

    def test_the_next_price_change_follows_each_servers_clock(self):
        # 11:30 UTC is 06:30 in America, 12:30 in Europe and 19:30 on both Asian servers.
        found = market_weeks.price_updates(datetime.fromisoformat("2026-03-10T11:30:00+00:00"))["price_updates"]
        self.assertEqual(found["server_time"], ["12:00", "20:00"])
        self.assertEqual(found["next_utc"], {"america": "2026-03-10T17:00:00+00:00", "europe": "2026-03-10T19:00:00+00:00",
                                             "asia, tw_hk_mo": "2026-03-10T12:00:00+00:00"})

    async def test_a_player_without_readings_still_hears_when_prices_change(self):
        async def ask(tool, arguments):
            answer = await server.mcp.call_tool(tool, arguments)
            return json.loads((answer[0] if isinstance(answer, tuple) else answer)[0].text)

        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {"PETIT_STATE_DIR": folder}):
            for tool, arguments in (("get_market_observation", {}), ("get_market_observation", {"kind": "crop_list"}),
                                    ("get_crop_price_history", {"crop": "wheat"})):
                with self.subTest(tool, **arguments):
                    answer = await ask(tool, arguments)
                    self.assertEqual(answer["price_updates"]["server_time"], ["12:00", "20:00"])
                    self.assertIn("assess_home_crop_bids", answer["judge_a_price"])
            self.assertNotIn("price_updates", await ask("get_market_observation", {"kind": "seed_list"}))

    async def test_an_unreadable_calendar_leaves_the_rest_of_the_answer_alone(self):
        for data in (None, {"market": "soon"}, {"market": [{"start": "x"}]}):
            self.assertEqual(await self.weeks({"Tomato": ["Tomato"]}, data=data), {})


if __name__ == "__main__":
    unittest.main()
