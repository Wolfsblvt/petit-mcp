"""What should I plant? Synthetic crops and calendar only."""

import json
import unittest
from unittest.mock import patch

from petit_mcp import catalogue, planting, server

NAMES = {"Wheat": "Weizen", "Tomato": "Tomate", "Moonberry": "Mondbeere"}


def crop(name, sell, *, stages=2, seed=2, days=None, harvests=None):
    said = {"eng": name, "deu": NAMES[name]}
    grades = [{"grade": {"eng": grade}, "sell": sell * times, "market_low": sell * times // 2, "market_high": sell * times * 2}
              for grade, times in (("Stunted", 1), ("Regular", 2), ("Dreamcrown", 20))]
    row = {"crop": said, "stages": stages, **({"seed_price": seed, "limit": 20} if seed else {})}
    if days is not None:
        row["days_to_harvest"] = days
    if harvests is not None:
        row["harvests"] = harvests
    return row, {"id": name.casefold(), "title": said, "rows": grades}


def tables(week=True):
    rows, sections = zip(*(crop("Wheat", 5, stages=1, days=1, harvests=1),
                           crop("Tomato", 10, days=2, harvests=3), crop("Moonberry", 10, seed=None)), strict=True)
    answers = {"/datasets/crop-grades": {"sections": [{"id": "crops", "rows": list(rows)}, *sections]}}
    if week:
        answers["/datasets/calendar"] = {"market": [{
            "start": "2999-03-08T06:00:00", "end": "2999-03-15T05:59:59", "groups": [{"crops": [{"eng": "Moonberry"}]}]}]}

    async def fetch(path, **params):
        found = answers.get(path)
        return {"status": "ok", "source": catalogue.SOURCE, "data": found} if found else {"status": "rate_limited"}
    return patch.object(catalogue, "fetch", side_effect=fetch)


class WhatToPlant(unittest.IsolatedAsyncioTestCase):
    async def test_every_crop_shows_its_costs_prices_and_next_week(self):
        with tables():
            found = await planting.compare("deu", "os_euro")
        self.assertEqual([row["crop"] for row in found["crops"]], ["Mondbeere", "Tomate", "Weizen"])
        berry, tomato, wheat = found["crops"]
        self.assertEqual(berry["next_featured"]["start"], "2999-03-08T06:00:00")
        self.assertNotIn("seed_price_dough", berry)
        self.assertNotIn("next_featured", tomato)
        self.assertEqual(wheat, {"crop": "Weizen", "canonical_name": "Wheat", "seed_price_dough": 2, "listed_seed_purchase_limit": 20,
                                 "seedling_stages": 1, "days_to_first_harvest": 1, "listed_harvests": 1,
                                 "regular_sell_dough": 10, "greenmarket_low_dough": 5,
                                 "greenmarket_high_dough": 20, "dreamcrown_sell_dough": 100})
        self.assertEqual((tomato["seedling_stages"], tomato["days_to_first_harvest"], tomato["listed_harvests"]), (2, 2, 3))
        self.assertIsNone(berry["days_to_first_harvest"])
        self.assertIsNone(berry["listed_harvests"])
        self.assertIn("not a promised better price", found["greenmarket"]["meaning"])
        self.assertIn("Genaue Stunden sind nicht angegeben", found["coverage"])
        self.assertIn("Katalogangaben", found["coverage"])
        with tables():
            english = await planting.compare("eng")
        self.assertIn("separate facts", english["coverage"])

    async def test_prices_stay_useful_without_the_calendar(self):
        with tables(week=False):
            found = await planting.compare("eng")
        self.assertEqual(len(found["crops"]), 3)
        self.assertEqual(found["greenmarket_status"], "calendar_unavailable")

    async def test_a_missing_or_changed_table_is_said_plainly(self):
        for answer, status in (({"status": "rate_limited"}, "rate_limited"), ({"status": "ok", "data": {"sections": []}}, "source_schema_changed")):
            with self.subTest(status), patch.object(catalogue, "fetch", return_value=answer):
                self.assertEqual((await planting.compare("eng"))["status"], status)

    async def test_the_game_server_sets_the_week_and_amounts_carry_the_players_word(self):
        with tables(), patch.object(planting.market_weeks, "featured", return_value={}) as featured:
            content = await server.mcp.call_tool("compare_crops_to_plant", {"language": "deu", "game_server": "asia"})
        self.assertEqual(featured.call_args.args[1], "os_asia")
        answer = json.loads((content[0] if isinstance(content, tuple) else content)[0].text)
        self.assertIn("bis zur Ernte im Beet", answer["coverage"])
        self.assertEqual(answer["money_names"], {"Dough": "Moneten"})
        self.assertIn("Tagen bis zur ersten Ernte", answer["coverage"])

    async def test_german_coverage_keeps_calendar_facts_distinct_from_stages(self):
        with tables():
            found = await planting.compare("deu")
        self.assertIn("Tagen bis zur ersten Ernte", found["coverage"])
        self.assertIn("Setzlingsphase", found["coverage"])


if __name__ == "__main__":
    unittest.main()
