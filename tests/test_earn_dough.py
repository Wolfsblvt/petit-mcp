"""The same evening question through local MCP and an authenticated hosted workspace."""

import unittest
from datetime import datetime
from tempfile import TemporaryDirectory
from unittest.mock import patch

from petit_mcp import cooking_value, server
from petit_mcp.community import CommunityJournal, READ
from petit_mcp.submitted import SubmittedBoard
from petit_mcp.visits import GiftReports
from test_catch_and_give import CREATURES, extra
import test_community
from test_personal_answers import call
from test_spare_and_catch_up import ROLE, STAMP, TABLES


TOOL = "plan_earn_dough"
QUESTION = {"minutes": 45, "season": "winter", "planet_hour": "tonight", "weather": "snow",
            "region": "hexia", "language": "de", "keep_in_bag": {"crop.1": 1}}
SALE_STEPS = {"id": "proficiency", "rows": [
    {"level": level, "from": start, "price": bonus}
    for level, (start, bonus) in enumerate([(0, 0), (10, 10), (50, 15), (100, 20)], 1)
]}
PUBLIC = {
    **TABLES,
    "/furniture": [], "/clothing": [], "/item": [],
    "/datasets/calendar": {"seasons": [], "market": []},
    "/critter": [{**row, "sellPrice": {"value": price}}
                 for row, price in zip(CREATURES, [100, 90, 30, 200, 80, 300, 500], strict=True)],
    "/forage": [
        {"id": "forage.5", "kind": "forage", "name": {"eng": "Ore", "deu": "Erz"},
         "sellPrice": {"value": 40}, "extra": extra(Dropped_by="Black rock")},
        {"id": "forage.6", "kind": "forage", "name": "Summer bloom", "seasons": ["summer"],
         "sellPrice": {"value": 140}, "extra": extra(Picked_from="Tree")},
        {"id": "forage.7", "kind": "forage", "name": "Crown crop", "sellPrice": {"value": 240},
         "extra": extra(Crop="Potato", Grown_from="Seed")},
        {"id": "forage.8", "kind": "forage", "name": "Bred bellflower", "sellPrice": {"value": 240},
         "extra": extra(Picked_from="Bellflower Plant", Growth="Bud to Plant")},
    ],
    "/datasets/cooking": {"sections": [{"id": "dishes", "rows": [
        {"dish": [{"ref": "recipe.1"}], "priceLow": 18, "priceHigh": 30},
        {"dish": [{"ref": "recipe.2"}], "priceLow": 500},
    ]}, SALE_STEPS]},
    "/datasets/redeem-codes": {"sections": [{"id": "codes", "rows": [
        {"code": "FLOWER", "reward": {"eng": "Flower ×2"}}, {"code": "COINS", "reward": {"eng": "Stone ×10, Dough ×100"}},
        {"code": "MORE", "reward": {"eng": "Dough ×1,000"}}, {"code": "OLD", "reward": {"eng": "Dough ×50"}, "state": "expired"}]}]},
    "/datasets/crop-grades": {"sections": [{"rows": [{"item": [{"ref": "crop.1", "name": "Berry"}]}]}]},
}


class DoughTonight(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.requests = []

        async def public(path, **params):
            self.requests.append((path, params))
            return {"status": "ok", "source": "fixture", "data": PUBLIC[path]}

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=public))

    async def test_no_planet_and_no_conditions_still_gives_prices_and_questions(self):
        tool = next(t for t in await server.mcp.list_tools() if t.name == TOOL)
        self.assertTrue(tool.annotations.readOnlyHint)
        self.assertIn("What sells best right now?", tool.description)
        answer = await call(TOOL, {})
        self.assertEqual(len(answer["check"]), 4)
        self.assertEqual(answer["catch"][0]["one_star_dough"], 500)
        self.assertEqual(answer["catch"][0]["fit"], "check_conditions")
        self.assertEqual(answer["sell"], [])
        self.assertEqual(answer["source"], "Miracle Parade")
        self.assertIn("No catch or gathering rates", answer["coverage"])

    async def test_now_uses_the_named_server_clock(self):
        current = {"game_server": "europe", "planet_hour": 22, "server_time": "2026-12-28T22:15+01:00", "holds_until": "2026-12-29T06:00+01:00"}
        with patch("petit_mcp.catching.server_clock", return_value=current):
            answer = await call(TOOL, {"game_server": "europe", "planet_hour": "now", "season": "winter"})
        self.assertEqual(answer["conditions"]["planet_hour"], 22)
        self.assertEqual(answer["server_clock"], current)

    async def test_an_empty_bag_starts_with_codes_that_pay_dough(self):
        answer = await call(TOOL, {"said_counts": []})
        self.assertIn("the codes come first", answer["bag"])
        self.assertEqual({row["code"]: row["dough"] for row in answer["codes"]["codes"]}, {"COINS": 100, "MORE": 1000})
        self.assertEqual(answer["codes"]["up_to_dough"], 1100)
        with patch.dict(PUBLIC, {"/datasets/redeem-codes": {}}):
            answer = await call(TOOL, {})
        self.assertNotEqual(answer["codes"]["status"], "ok")
        self.assertTrue(answer["catch"])

    async def test_home_changes_the_shortlist_but_preserves_the_bag(self):
        server.journal().tell_planet(**ROLE, name=None, galaxy="Hexia")
        tree = {"id": "forage.10", "kind": "forage", "name": {"eng": "Ember Tree"},
                "locations": [{"id": "planetoid.tafa"}]}
        wood = {"id": "forage.11", "kind": "forage", "name": "Emberwood", "sellPrice": {"value": 500},
                "extra": extra(Dropped_when_chopping="Ember Tree 27%")}
        with patch.dict(PUBLIC, {"/forage": [*PUBLIC["/forage"], tree, wood]}):
            local = await call(TOOL, {"season": "winter"})
            self.assertEqual(local["conditions"]["region"], "hexia")
            self.assertNotIn("Frost Trout", str(local["catch"]))
            self.assertNotIn("Emberwood", str(local["gather"]))
            self.assertIn("Emberwood", local["other_galaxy_gathering"])
            away = await call(TOOL, {"season": "winter", "galaxy": "Taffeh"})
            self.assertEqual(away["gather"][0]["name"], "Emberwood")
            self.assertIn("Frost Trout", str(away["catch"]))

    async def test_calendar_limits_catches_and_forage_unless_the_player_asks_for_the_year(self):
        calendar = {"seasons": [{"season": "winter", "start": "2000-01-01", "end": "2100-01-01"}], "market": []}
        with patch.dict(PUBLIC, {"/datasets/calendar": calendar}):
            now = await call(TOOL, {})
            self.assertIn("assumed", now["season_basis"])
            self.assertEqual(now["conditions"]["season"], "winter")
            self.assertEqual([row["name"] for row in now["gather"]], ["Ore"])
            self.assertNotIn("Summer Carp", str(now["catch"]))
            self.requests.clear()
            year = await call(TOOL, {"season": "year"})
            self.assertEqual(year["season_basis"], "whole year")
            self.assertIn("Summer bloom", str(year["gather"]))
            self.assertNotIn(("/datasets/calendar", {}), self.requests)

    async def test_one_bag_held_once_and_one_cook_instead_of_selling(self):
        book = server.journal()
        book.record_bag_counts(**ROLE, counts={"crop.1": 9, "critter.2": 1, "critter.5": 1},
                               observed_at=datetime.fromisoformat(STAMP))
        await call("save_goal", {"id": "pie", "title": "Private picnic", "crafts": {"berry-pie": 2}})
        await call("record_recipe_book", {"entries": [
            {**ROLE, "recipe_id": "recipe.1", "mark": "learned", "name": "Pie", "observed_at": STAMP}]})
        await call("record_collection_entry", {**ROLE, "entry_id": "critter.2", "name": "Winter Eel",
                                               "state": "wanted", "category": "creatures"})
        await call("record_museum_donations", {"entries": [
            {**ROLE, "creature_id": "critter.5", "name": "Snow Beetle", "mark": "not_donated", "source": "player_report"}]})
        answer = await call(TOOL, QUESTION)
        self.assertEqual(answer["conditions"]["planet_hour"], 22)
        self.assertEqual([row["one_star_dough"] for row in answer["catch"]], [90, 80, 30])
        self.assertEqual([row.get("keep_first_for") for row in answer["catch"]], [["Omnidex"], ["Omni-Gallery"], None])
        self.assertEqual([row["name"] for row in answer["gather"]], ["Erz"])
        self.assertEqual([(row["name"], row["quantity"], datetime.fromisoformat(row["observed_at"])) for row in answer["sell"]],
                         [("Beere", 4, datetime.fromisoformat(STAMP))])
        self.assertEqual(answer["cook_instead"], [])
        dish, = answer["cooking_comparisons"]
        self.assertEqual((dish["name"], dish["raw_dough"], dish["listed_min_sell_price"]), ("Kuchen", 12, 18))
        self.assertEqual(dish["cooking_sale"], {"normal_ingredients_dough": 12, "bonus_percent_range": [0, 20],
                                              "dish_dough": [12, 14.4], "difference_dough": [0, 2.4]})
        self.assertFalse(dish["check_card"])
        self.assertEqual(dish["ingredients"][0]["quantity"], 2)
        self.assertTrue(all(set(params) <= {"langs", "lang"} for _, params in self.requests))
        self.assertNotIn("Private picnic", str(self.requests))

        await call("record_cooking_report", {"report": {**ROLE, "report_id": "pie-cookbook", "observed_at": STAMP,
                                                        "dishes": {"recipe.1": {"proficiency_percent": 50}}}})
        better_grade = {**PUBLIC["/crop"][0], "sellPrice": {"game": 12, "value": 12}}
        with patch.dict(PUBLIC, {"/crop": [better_grade]}):
            answer = await call(TOOL, QUESTION)
        cook, = answer["cook_instead"]
        self.assertEqual(cook["raw_dough"], 24)
        self.assertEqual(cook["cooking_sale"], {"normal_ingredients_dough": 24, "bonus_percent": 15,
                                              "dish_dough": [27.6, 27.6], "difference_dough": [3.6, 3.6]})

        await call("record_cooking_report", {"report": {**ROLE, "report_id": "same-time-conflict", "observed_at": STAMP,
                                                        "dishes": {"recipe.1": {"proficiency_tier": 2}}}})
        conflict = await call(TOOL, QUESTION)
        self.assertEqual(conflict["cooking_comparisons"][0]["cooking_sale"]["bonus_percent_range"], [0, 20])

    async def test_temporary_counts_replace_saved_and_live_bids_can_reverse_a_cook(self):
        book = server.journal()
        book.record_bag_counts(**ROLE, counts={"crop.1": 1}, observed_at=datetime.fromisoformat(STAMP))
        shop = {"observed_at": STAMP, "crop_period_expired": False, "visit": "one",
                "facts": {"crops": [{"id": 1, "unit_price": 10, "name": "Berry"}], "crop_refresh_end_unix": 4102444800}}
        args = {**QUESTION, "said_counts": [{"name": "Beere", "quantity": 4}]}
        with patch.object(server, "get_market_observation", side_effect=[shop, {}]):
            answer = await call(TOOL, args)
        self.assertEqual(answer["market"]["status"], "home_only")
        self.assertEqual(answer["sell"][0]["unit_dough"], 10)
        self.assertEqual(answer["sell"][0]["quantity"], 3)
        self.assertEqual(answer["cook_instead"], [])
        dish, = answer["cooking_comparisons"]
        self.assertEqual(dish["cooking_sale"]["dish_dough"], [12, 14.4])
        self.assertEqual(dish["cooking_sale"]["difference_dough"], [-8, -5.6])
        self.assertFalse(answer["said_counts"]["saved"])
        # "My berries" names no amount, so the saved stack counts and an unsaved item is asked about.
        with patch.dict(PUBLIC, {"/search-index": [*PUBLIC["/search-index"], {"id": "forage.3", "name": "Weizen", "kind": "forage"}]}):
            named = await call(TOOL, {**QUESTION, "keep_in_bag": None, "said_counts": [{"name": "Beere"}, {"name": "Weizen"}]})
        self.assertEqual([(row["name"], row["quantity"]) for row in named["sell"]], [("Beere", 1)])
        self.assertEqual([row["reason"] for row in named["said_counts"]["unresolved"]], ["no_amount_known"])
        self.assertEqual(book.ingredient_counts(**ROLE)[0]["quantity"], 1)

    async def test_hosted_read_scope_and_unavailable_tables(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)

        async def counts(journal, player, uid, server):
            return [{"item_id": "crop.1", "quantity": 5, "observed_at": STAMP}] if player == "one" else []

        async def board(journal, player, label):
            if player == "one" and label == "garden":
                bid = {"id": 1, "name": "Berry", "unit_price": 5}
                return SubmittedBoard(label=label, home_observed_at=STAMP, board_observed_at=STAMP,
                                      crop_refresh_end_unix=4102444800, home_bids=[bid],
                                      listings=[{**bid, "unit_price": 10, "stale_period": False, "visit_code": "North"}])

        with (patch.object(CommunityJournal, "ingredient_counts", counts),
              patch.object(CommunityJournal, "board", board),
              patch.object(CommunityJournal, "shop_readings", return_value=[]),
              patch.object(CommunityJournal, "list", return_value=[]),
              patch.object(CommunityJournal, "recipe_planning_evidence", return_value={}),
              patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})),
              patch.object(CommunityJournal, "collection_entries", return_value={"entries": []}),
              patch.object(CommunityJournal, "list_museum_donations", return_value={"entries": []}),
              patch.object(CommunityJournal, "cooking_reports", return_value=[]),
              patch.dict(PUBLIC, {"/forage": None})):
            async with hosted.running():
                for player, quantity in (("one", 4), ("two", 0)):
                    result = await hosted.call(hosted.token(player, READ), TOOL, {**QUESTION, "planet": ROLE, "label": "garden"})
                    self.assertFalse(result["isError"], result)
                    answer = result["structuredContent"]
                    self.assertEqual(sum(row["quantity"] for row in answer["sell"]), quantity)
                    self.assertEqual(answer["catch"][0]["one_star_dough"], 90)
                    self.assertIn("forage", answer["unavailable"])
                    self.assertIn("Missing is not zero", answer["incomplete"])
                    if player == "one":
                        self.assertEqual(answer["market"]["visit_code"], "North")
                        self.assertEqual(answer["sell"][0]["unit_dough"], 10)
                        self.assertFalse(answer["cook_instead"])
                        comparison, = answer["cooking_comparisons"]
                        self.assertEqual(comparison["cooking_sale"]["difference_dough"], [-8, -5.6])
                    else:
                        self.assertNotIn("North", str(answer))

    def test_a_fixed_feast_has_no_bonus_and_an_unpriced_dish_has_no_estimate(self):
        reference = cooking_value.SaleReference({"sections": [SALE_STEPS, {"id": "miracle-feasts", "rows": [
            {"feast": [{"ref": "recipe.9"}], "price": 200}
        ]}]})
        fixed = reference.terms("recipe.9", {}, {})
        self.assertEqual(cooking_value.comparison(fixed, None, None),
                         {"fixed_dough": 200, "normal_ingredients_dough": None, "dish_dough": [200, 200]})
        unknown = reference.terms("recipe.1", {"priceLow": 30, "priceHigh": 50}, {})
        self.assertEqual(cooking_value.comparison(unknown, None, None),
                         {"bonus_percent_range": [0, 20], "normal_ingredients_dough": None})
