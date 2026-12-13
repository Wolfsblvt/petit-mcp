"""Gathering suggestions combine catalogue locations with just the selected planet's dated counts."""

import unittest
from tempfile import TemporaryDirectory
from unittest.mock import patch

from petit_mcp import gathering, server


class GatheringTrip(unittest.IsolatedAsyncioTestCase):
    async def test_repeated_fruit_slots_keep_their_recipe_position_after_packing(self):
        pear = {"id": "forage.1", "name": "Pear"}
        fruit = {"label": "Fruit", "qty": 1, "options": [{"fits": [pear]}]}
        tea = {"kind": "recipe", "id": "recipe.1", "name": "Tea", "dish": {"slots": [fruit, fruit]}}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": tea}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [pear]}):
            server.record_bag_counts("42", "one", {"forage.1": 1})
            plan = await server.plan_recipe_from_journal("42", "one", "tea", find_stops=True)
        self.assertEqual([row["slot_index"] for row in plan["requirements"]], [0, 1])
        missing, = plan["gathering"]["without_location"]
        self.assertEqual(missing["label"], "Fruit")
        self.assertEqual(plan["stock_comparison"]["slots"][missing["slot_index"]]["unfilled"], 1)

    async def test_localized_clues_use_the_players_language_for_seeds_and_shops(self):
        wheat = {"id": "crop.1", "name": {"deu": "Weizen", "eng": "Wheat"}, "extra": [
            {"label": {"deu": "Gezogen aus", "eng": "Grown from"},
             "value": {"deu": "Weizensamen", "eng": "Wheat seeds"}}]}
        milk = {"id": "item.2", "name": {"deu": "Milch", "eng": "Milk"}, "extra": [
            {"label": {"deu": "So erhältst du es", "eng": "How to get"},
             "value": {"deu": "Hofladen · 10 Moneten", "eng": "Farm shop · 10 Dough"}}]}
        gaps = [("cake", {"label": "Getreide", "alternatives": [wheat]}, 3),
                ("cake", {"label": "Milch", "alternatives": [milk]}, 1)]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [wheat, milk]}) as fetch:
            route = await gathering.recipe_stops(gaps, "deu")
        self.assertEqual([slot["option_summary"] for slot in route["without_location"]],
                         ["Weizen (Gezogen aus Weizensamen)", "Milch (Hofladen · 10 Moneten)"])
        fetch.assert_awaited_once_with("/entities", ids="crop.1,item.2", langs="deu,eng")

    async def test_shop_and_shared_growing_clues_do_not_need_a_map_location(self):
        wheat = {"label": "Grown from", "value": "Wheat Seeds"}
        items = [{"id": "crop.1", "name": "Wheat", "extra": [wheat]},
                 {"id": "crop.2", "name": "Gold Wheat", "extra": [wheat]},
                 {"id": "item.3", "name": "Egg", "extra": [{"label": "How to get", "value": "Corner shop · 10 Dough"}]}]
        gaps = [("buns", {"label": "Grain", "alternatives": items[:2]}, 3),
                ("buns", {"label": "Egg", "alternatives": items[2:]}, 1)]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": items}):
            route = await gathering.recipe_stops(gaps, "eng")
        self.assertEqual(route["places"], [])
        grain, egg = route["without_location"]
        self.assertEqual(grain["option_summary"], "Wheat or Gold Wheat (Grown from Wheat Seeds)")
        self.assertEqual(egg["option_summary"], "Egg (Corner shop · 10 Dough)")

    async def test_gather_for_shared_slots_without_double_counting_the_bag_or_substitutes(self):
        requests = []
        pear, berry, salt = "crop.1", "forage.2", "item.3"
        def recipes(slug, crafts, language):
            options = [pear, berry] if slug == "tart" else [pear]
            return {"status": "ok", "name": slug, "requirements": [
                {"label": "Fruit", "quantity": 2, "alternatives": [{"id": key} for key in options]},
                {"label": "Salt", "quantity": 1, "alternatives": [{"id": salt}]}]}

        def public(path, ids, langs):
            requests.append(ids)
            orchard, pond = {"id": "planetoid.orchard"}, {"id": "planetoid.pond"}
            if ids == "crop.1,forage.2":
                return {"status": "ok", "data": [{"id": pear, "locations": [orchard, orchard]},
                    {"id": berry, "locations": [pond, orchard]}, {"id": "item.9", "locations": [pond]}]}
            return {"status": "ok", "data": [{**orchard, "name": "Orchard"}, {**pond, "name": "Pond"}]}

        with TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}), \
                patch("petit_mcp.recipes.plan", side_effect=recipes), patch("petit_mcp.catalogue.fetch", side_effect=public):
            server.record_bag_counts("42", "one", {pear: 1, berry: 0, salt: 3, "local.notes": 2})
            basket = {"tart": 1, "pear-soup": 1}
            usual = await server.plan_crafting_session("42", "one", basket)
            self.assertNotIn("gathering", usual)
            self.assertEqual(requests, [])
            trip = await server.plan_crafting_session("42", "one", basket, find_stops=True)
            self.assertEqual(requests, ["crop.1,forage.2", "planetoid.orchard,planetoid.pond"])
            first, second = trip["gathering"]["places"]
            self.assertEqual((first["name"], second["name"]), ("Orchard", "Pond"))
            self.assertEqual([row["options"] for row in first["slots"]], [[pear, berry], [pear]])
            self.assertEqual(sum(row["unfilled"] for row in first["slots"]), 3)
            self.assertEqual(len(second["slots"]), 1)
            self.assertEqual(trip["stock_comparison"], usual["stock_comparison"])
            one = await server.plan_recipe_from_journal("42", "one", "tart", find_stops=True)
            self.assertEqual(one["gathering"]["places"][0]["slots"][0]["unfilled"], 1)
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
                offline = await server.plan_crafting_session("42", "one", basket, find_stops=True)
            self.assertEqual(offline["gathering"]["status"], "locations_unavailable")
            self.assertEqual(offline["stock_comparison"], usual["stock_comparison"])

    async def test_one_place_can_cover_a_shortage_and_a_stack_to_check(self):
        requests = []
        async def public(path, **params):
            requests.append((path, params))
            if params["ids"] == "planetoid.test":
                return {"status": "ok", "data": [{"id": "planetoid.test", "name": {"eng": "Test Isle"}}]}
            loc = {"id": "planetoid.test", "kind": "planetoid"}
            return {"status": "ok", "data": [{"id": "forage.1", "locations": [loc, loc]},
                {"id": "forage.2", "locations": [loc]}, {"id": "forage.4", "extra": [
                    {"label": {"eng": "Grows on"}, "value": {"eng": "Apple Tree"}}]}]}
        counts = [{"item_id": "forage.1", "quantity": 0, "observed_at": "yesterday"},
                  {"item_id": "forage.3", "quantity": 8, "observed_at": "today"},
                  {"item_id": "private.note", "quantity": 4, "observed_at": "today"}]
        with patch("petit_mcp.catalogue.fetch", side_effect=public):
            plan = await gathering.plan({"forage.1": 2, "forage.2": 1, "forage.3": 3, "forage.4": 1}, counts, "eng")
        one, two, three, four = plan["items"]
        self.assertEqual((one["needed"], one["observed_at"], two["needed"], three["needed"]), (2, "yesterday", None, 0))
        stop, = plan["places"]
        self.assertEqual((stop["name"], stop["needed_items"], stop["check_bag_first"]), ("Test Isle", ["forage.1"], ["forage.2"]))
        self.assertEqual((four["location_ids"], four["catalogue_details"][0]["value"]), ([], "Apple Tree"))
        self.assertEqual(requests, [("/entities", {"ids": "forage.1,forage.2,forage.4", "langs": "eng"}),
                                    ("/entities", {"ids": "planetoid.test", "langs": "eng"})])

    async def test_covered_bag_and_private_ids_do_not_contact_the_catalogue(self):
        with patch("petit_mcp.catalogue.fetch") as public:
            with self.assertRaises(ValueError):
                await gathering.plan({"local.me": 1}, [], "eng")
            covered = await gathering.plan({"crop.8": 2}, [{"item_id": "crop.8", "quantity": 3, "observed_at": "today"}], "eng")
            self.assertEqual(covered["status"], "covered_by_recorded_counts")
            public.assert_not_called()
            public.return_value = {"status": "rate_limited", "retry_after": "15"}
            incomplete = await gathering.plan({"crop.8": 2}, [], "eng")
            self.assertIsNone(incomplete["items"][0]["needed"])
            self.assertEqual((incomplete["places"], incomplete["catalogue"]["retry_after"]), ([], "15"))
