"""Verify scaled shopping lists with alternative ingredients or partially named materials."""

from datetime import UTC, datetime
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import httpx

from petit_mcp import catalogue, recipes, server, visits


class RecipePlans(unittest.IsolatedAsyncioTestCase):
    async def test_opposite_saved_marks_leave_public_entity_selection_unchanged(self):
        entries = [{"id": f"recipe.{i}", "kind": "recipe", "slug": f"dish-{i}", "name": f"Dish {i}"}
                   for i in (1, 2)]
        table = {"sections": [{"id": "dishes", "rows": [
            {"chef": 1, "dish": [{"ref": row["id"], "name": row["name"]}]} for row in entries]}]}
        requests = []

        def respond(request):
            requests.append((request.url.path, dict(request.url.params)))
            if request.url.path == "/v1/datasets/cooking":
                return httpx.Response(200, json=table)
            if request.url.path in ("/v1/entities", "/v1/recipe"):
                return httpx.Response(200, json=entries)
            if request.url.path == "/v1/search-index":
                return httpx.Response(200, json=[{"id": "forage.1", "kind": "forage", "name": "Fruit", "slug": "fruit"}])
            if request.url.path == "/v1/forage":
                return httpx.Response(200, json=[{"id": "forage.1", "kind": "forage", "name": "Fruit", "slug": "fruit"}])
            self.assertIn(request.url.path, ["/v1/recipe/dish-1", "/v1/recipe/dish-2"])
            slug = request.url.path.rsplit("/", 1)[-1]
            card = next(row for row in entries if row["slug"] == slug)
            return httpx.Response(200, json={**card, "dish": {"slots": [
                {"label": "Fruit", "qty": 1, "options": [{"fits": [{"id": "forage.1"}]}]}]}})

        client = httpx.AsyncClient
        role = {"uid": "42", "server": "sample"}
        scopes = []
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "_responses", catalogue.OrderedDict()), patch.object(catalogue, "_retry_at", {}), \
                patch.object(catalogue, "_in_flight", {}), \
                patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kwargs: client(
                    transport=httpx.MockTransport(respond), **kwargs)):
            server.record_ingredient_count(**role, item_id="forage.1", quantity=2)
            for learned_id in ("recipe.1", "recipe.2"):
                stamp = datetime.now(UTC).isoformat()
                await server.mcp.call_tool("record_recipe_book", {"entries": [
                    {**role, "recipe_id": row["id"], "name": row["name"], "observed_at": stamp,
                     "mark": "learned" if row["id"] == learned_id else "locked"} for row in entries]})
                requests.clear()
                _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", {**role, "learned_only": True})
                dish, = menu["dishes"]
                self.assertEqual(dish["recipe_id"], learned_id)
                self.assertEqual(dish["stock_status"], "covered_by_recorded_counts")
                _, discoveries = await server.mcp.call_tool("plan_dish_discoveries", role)
                self.assertEqual(len(discoveries["dishes"]), 1)
                self.assertNotEqual(discoveries["dishes"][0]["recipe_id"], learned_id)
                scopes.append([request for request in requests if request[0] == "/v1/entities"
                               and request[1]["ids"].startswith("recipe.")])
        expected = ("/v1/entities", {"ids": "recipe.1,recipe.2", "langs": "eng"})
        self.assertEqual(scopes, [[expected, expected], [expected, expected]])

    async def test_meal_effect_filters_keep_gift_chance_and_localized_details(self):
        tea = {"ref": "recipe.1", "name": {"eng": "Sample Tea", "deu": "Beispieltee"}}
        stew = {"ref": "recipe.2", "name": {"eng": "Sample Stew"}}
        joy = {"eng": "Spreading Joy I", "deu": "Freude teilen I"}
        sections = [
            {"id": "dishes", "rows": [{"dish": [tea]}, {"dish": [stew]}]},
            {"id": "dish-effects", "rows": [
                {"dish": [tea], "effect": {"eng": "Power Spread"}, "chance": 0, "gift": joy, "gift_chance": 50},
                {"dish": [stew], "effect": {"eng": "Quick Tilling"}, "chance": 100},
            ]},
            {"id": "meal-effects", "rows": [
                {"effect": joy, "what": {"deu": "Gibt Stärke zurück."}, "length": {"deu": "+30 Stärke"}},
            ]},
        ]
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), patch(
                "petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": {"sections": sections}}), patch(
                "petit_mcp.catalogue.describe_items", return_value={"recipe.1": {"slug": "sample-tea"}}):
            _, result = await server.mcp.call_tool("plan_dish_discoveries", {
                "uid": "1", "server": "sample", "language": "deu", "meal_effect": "Spreading Joy"})

        match, = result["dishes"]
        effect, = match["meal_effects"]
        self.assertEqual(match["name"], "Beispieltee")
        self.assertEqual(effect, {
            "name": "Freude teilen I", "when": "gifted", "chance_percent": 50,
            "description": "Gibt Stärke zurück.", "duration_or_gain": "+30 Stärke",
        })
        self.assertEqual(result["menu"]["meal_effect"], "Spreading Joy")

    async def test_an_activity_instead_of_an_effect_name_lists_what_each_effect_is_for(self):
        angler = {"eng": "Sample Angler II", "deu": "Probeangler II"}
        sections = [
            {"id": "dishes", "rows": []},
            {"id": "dish-effects", "rows": [
                {"dish": [{"ref": "recipe.1"}], "effect": angler},
                {"dish": [{"ref": "recipe.2"}], "effect": {"eng": "Sample Angler I", "deu": "Probeangler I"},
                 "gift": {"eng": "Sample Joy I"}},
            ]},
            {"id": "meal-effects", "rows": [{"effect": angler, "what": {"eng": "Fish bite more easily.", "deu": "Fische beißen leichter."}}]},
        ]
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": {"sections": sections}}):
            _, result = await server.mcp.call_tool("plan_dish_discoveries", {
                "uid": "1", "server": "sample", "language": "deu", "meal_effect": "angeln"})
        self.assertEqual(result["status"], "choose_meal_effect")
        self.assertEqual(result["meal_effects"], [
            {"name": "Probeangler", "when": "eaten", "description": "Fische beißen leichter."},
            {"name": "Sample Joy", "when": "gifted", "description": None}])

    async def test_locked_recipe_book_lists_the_neighbor_teacher_for_an_exact_translated_title(self):
        tea = {"id": "recipe.1", "kind": "recipe", "slug": "sample-tea", "name": "Beispieltee"}
        table = {"sections": [{"id": "dishes", "rows": [{
            "dish": [{"ref": "recipe.1", "name": {"deu": "Beispieltee"}}],
            "category": {"eng": "Secret", "deu": "Geheim"},
        }]}]}
        teacher = {"id": "neighbor.1", "kind": "neighbor", "slug": "sample-vale", "name": {"deu": "Vale"},
                   "extra": [{"label": {"eng": "Secret Recipe", "deu": "Geheimrezept"},
                              "value": {"deu": "Geheimrezept: Beispieltee", "eng": "Sample Tea"}}]}
        sources = {"/search-index": [tea], "/datasets/cooking": table, "/neighbor": [teacher]}

        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **params: {
                "status": "ok", "source": "fixture", "data": sources[path]}) as fetch:
            _, answer = await server.mcp.call_tool("compare_recipe_book", {
                "marks": {"Beispieltee": "locked"}, "language": "deu", "include_unlocks": True})

        locked, = answer["recipes"]
        self.assertEqual(locked["reported_state"], "locked")
        self.assertIsNone(locked["listed_cooking"]["chef_level"])
        self.assertEqual([row["name"] for row in locked["listed_recipe_teachers"]], ["Vale"])
        self.assertEqual(answer["recipe_teacher_reference"]["source"], "fixture")
        self.assertEqual(fetch.await_args_list[-1].args, ("/neighbor",))
        self.assertEqual(fetch.await_args_list[-1].kwargs, {"langs": "deu,eng"})

    async def test_recipe_plan_finds_a_localized_appliance_without_guessing_an_unlock_level(self):
        dish = {"kind": "recipe", "name": {"deu": "Beispielgericht"},
                "dish": {"cookware": {"deu": "Entsafter", "eng": "Blender"}}}
        memos = {"sections": [{"id": "planet-memos", "rows": [
            {"memo": {"eng": "More New Kitchen Appliances", "deu": "Beispielmemo"}}]}]}
        sources = {"/recipe/sample-dish": dish, "/datasets/quests": memos}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {"status": "ok", "data": sources[path]}) as fetch:
            answer = await server.plan_recipe("sample-dish", language="deu")
        self.assertEqual({call.args[0]: call.kwargs for call in fetch.await_args_list}, dict.fromkeys(sources, {"langs": "deu,eng"}))
        self.assertEqual(answer["station"], "Entsafter")
        self.assertIn("Cooking Counter", answer["how_to_cook"])
        self.assertIn("Küchentheke", answer["how_to_cook"])
        unlock = answer["cookware_unlock"]
        self.assertEqual((unlock["memo_query"], unlock["memo_name"]), ("More New Kitchen Appliances", "Beispielmemo"))
        self.assertEqual(unlock["talk_to"], "Mobai")
        self.assertNotIn("chef_level", unlock)

    async def test_recipe_book_keeps_locked_unknown_and_conflicting_marks_out_of_learned_entries(self):
        index = [
            {"id": "recipe.1", "kind": "recipe", "name": "Pear Tart", "slug": "pear-tart"},
            {"id": "recipe.2", "kind": "recipe", "name": "Toast", "slug": "toast"},
            {"id": "recipe.3", "kind": "recipe", "name": "Stew", "alt": "Soup", "slug": "stew"},
            {"id": "recipe.4", "kind": "recipe", "name": "Cake", "slug": "cake"},
            {"id": "recipe.5", "kind": "recipe", "name": "Cake", "slug": "other-cake"},
            {"id": "recipe.6", "kind": "recipe", "name": "Pie"},
        ]
        marks = {"Pear Tart": "learned", "Toast": "locked", "Stew": "learned", "Soup": "locked",
                 "Cake": "learned", "Pie": "unknown", "Unreadable title": "unknown"}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": index}) as fetch:
            _, answer = await server.mcp.call_tool("compare_recipe_book", {"marks": marks})
        fetch.assert_awaited_once_with("/search-index", lang="eng")
        self.assertEqual(answer["learned_entries_to_review"], {"recipe.1": "Pear Tart"})
        self.assertEqual({row["name"]: row["reported_state"] for row in answer["recipes"]},
                         {"Pear Tart": "learned", "Toast": "locked", "Stew": "conflicting", "Pie": "unknown"})
        self.assertEqual([(row["name"], row["reason"]) for row in answer["unresolved"]],
                         [("Cake", "ambiguous"), ("Unreadable title", "no_exact_match")])
        self.assertIsNone(answer["report_observed_at"])
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": index}):
            _, answer = await server.mcp.call_tool("compare_recipe_book", {"marks": marks, "uid": "42", "server": "test",
                "observed_at": "2026-03-01T10:00:00+02:00"})
        self.assertEqual([(row["recipe_id"], row["mark"]) for row in answer["recipe_book_entries"]],
                         [("recipe.1", "learned"), ("recipe.2", "locked")])
        self.assertTrue(all(row["uid"] == "42" and row["server"] == "test" for row in answer["recipe_book_entries"]))

        table = {"sections": [{"id": "dishes", "rows": [
            {"dish": [{"ref": "recipe.2", "name": "Toast"}], "chef": 3, "cookware": "Oven", "category": "Simple"},
            {"dish": [{"ref": "recipe.3", "name": "Stew"}], "chef": 5, "cookware": "Pot"},
        ]}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": index},
                                                           {"status": "ok", "data": table}]) as fetch:
            _, answer = await server.mcp.call_tool("compare_recipe_book", {"marks": marks, "include_unlocks": True})
        self.assertEqual([call.args for call in fetch.await_args_list], [("/search-index",), ("/datasets/cooking",)])
        cooking = {row["name"]: row["listed_cooking"] for row in answer["recipes"] if "listed_cooking" in row}
        self.assertEqual(cooking, {"Toast": {"chef_level": 3, "cookware": "Oven", "category": "Simple"}})
        cookware_memos = {row["name"]: row["cookware_unlock"]["memo_query"]
                          for row in answer["recipes"] if "cookware_unlock" in row}
        self.assertEqual(cookware_memos, {"Toast": "Try Out New Kitchen Appliances"})
        self.assertEqual(answer["learned_entries_to_review"], {"recipe.1": "Pear Tart"})

    async def test_furniture_acquisition_resolves_exact_pieces_and_keeps_buy_value_separate_from_crafting(self):
        bench = {"id": "furniture.1", "kind": "furniture", "name": "Sample Bench"}
        index = [bench, {"id": "furniture.2", "kind": "furniture", "name": "Sample Seat"},
                 {"id": "furniture.3", "kind": "furniture", "name": "Sample Seat"}]
        entity = {**bench, "buyPrice": {"value": 21}, "extra": [
            {"label": {"eng": "Obtained from", "deu": "Bezugsquelle"},
             "value": {"eng": "Town shop", "deu": "Laden"}}]}
        output = [{"slug": "bench", "output": {"id": "furniture.1"}, "outputQty": 2},
                  {"slug": "lookalike", "output": {"id": "furniture.4"}, "outputQty": 1}]

        def fetch(path, **params):
            if params.get("ids") == "forage.10":
                return {"status": "ok", "data": [{"id": "forage.10", "name": "Fixture wood"}]}
            data = {"/search-index": index, "/entities": [entity], "/recipe": output, "/datasets/shops": shops,
                    "/datasets/furniture-dyeing": {}}
            return {"status": "ok", "source": "fixture", "data": data[path]}

        def sold(price, currency, piece="furniture.1"):
            return {"item": [{"ref": piece}], "price": price, "currency": {"eng": currency}}

        shops = {"sections": [{"id": "trendy", "title": {"eng": "Trendy Picks", "deu": "Trends"},
                               "rows": [sold(8, "Footprint"), sold(5, "Dough", "furniture.4")]}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=fetch) as lookup, \
                patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": {
                    "kind": "recipe", "outputQty": 2, "materials": [{"qty": 3, "item": {"id": "forage.10"}}]}}) as detail:
            _, answer = await server.mcp.call_tool("plan_furniture", {"item": "Sample Bench", "quantity": 3, "language": "deu"})
            _, ambiguous = await server.mcp.call_tool("plan_furniture", {"item": "Sample Seat"})
        self.assertEqual(answer["furniture"]["id"], "furniture.1")
        self.assertEqual(answer["acquisition_clues"], ["Laden"])
        # The entry says 21 without a currency. The shop asks for 8 Footprints.
        self.assertEqual(answer["shop_prices"], [{"shop": "Trends", "price": 8, "currency": "Footprint"}])
        self.assertEqual(answer["shop_total"], {"amount": 24, "currency": "Footprint"})
        self.assertNotIn("value_without_currency", answer)
        recipe, = answer["crafting_options"]
        self.assertEqual((recipe["slug"], recipe["crafts_for_quantity"]), ("bench", 2))
        self.assertEqual(answer["materials"]["requirements"][0]["quantity"], 6)
        detail.assert_awaited_once_with("recipe", "bench", "deu,eng")
        self.assertEqual(ambiguous["status"], "choose_furniture")
        self.assertEqual([call.args[0] for call in lookup.await_args_list],
                         ["/search-index", "/entities", "/recipe", "/datasets/shops", "/entities", "/datasets/furniture-dyeing",
                          "/search-index", "/datasets/furniture-dyeing"])
        self.assertTrue(all("Sample Bench" not in str(call) for call in lookup.await_args_list))

    async def test_furniture_offer_uses_the_giftarium_currency_even_with_an_unlabelled_buy_value(self):
        arch = {"id": "furniture.1", "kind": "furniture", "name": "Sample Arch", "buyPrice": {"value": 900},
                "extra": [{"label": {"eng": "Obtained from"}, "value": {"eng": "Redeemed at Giftarium"}}]}
        offers = {"sections": [{"id": "giftarium", "rows": [
            {"item": [{"ref": "furniture.2"}], "price": [{"qty": 6, "name": {"eng": "Omni-Voucher"}}]},
            {"item": [{"ref": "furniture.1"}], "price": [{"qty": 15, "name": {"eng": "Omni-Voucher"}}]},
        ]}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **params: {
                "status": "ok", "data": {"/entities": [arch], "/recipe": [], "/datasets/shops": {"sections": []},
                                        "/datasets/neighbor-services": offers, "/datasets/furniture-dyeing": {}}[path]}):
            _, answer = await server.mcp.call_tool("plan_furniture", {"item": "furniture.1", "quantity": 3})
        self.assertEqual(answer["value_without_currency"], 900)
        self.assertNotIn("shop_total", answer)
        offer = answer["giftarium_offer"]
        self.assertEqual((offer["unit_omni_vouchers"], offer["total_omni_vouchers"]), (15, 45))
        self.assertEqual(offer["reference_url"], "https://miracleparade.com/data/neighbor-services")

    async def test_chef_progress_uses_the_next_levels_requirement_and_does_not_skip_missing_levels(self):
        rows = [
            {"level": 4, "requirement": "Current requirement", "unlocks": "Current unlock"},
            {"level": 5, "requirement": "Next requirement", "unlocks": "Next unlock"},
            {"level": 7, "unlocks": "Later unlock"},
        ]
        def table(path, **params):
            self.assertEqual((path, params), ("/datasets/cooking", {"langs": "eng"}))
            return {"status": "ok", "source": "fixture",
                    "data": {"sections": [{"id": "chef-levels", "rows": rows}]}}

        with patch("petit_mcp.catalogue.fetch", side_effect=table):
            _, answer = await server.mcp.call_tool("get_chef_level_requirements", {"chef_level": 4})
            _, missing = await server.mcp.call_tool("get_chef_level_requirements", {"chef_level": 5})
        self.assertEqual(answer["next"], {"level": 5, "title": None, "requirement": "Next requirement",
                                          "unlocks": "Next unlock"})
        self.assertEqual(answer["current"]["requirement"], "Current requirement")
        self.assertIsNone(missing["next"])
        self.assertEqual(missing["highest_listed_level"], 7)

    async def test_pantry_compares_each_dish_against_the_same_counts(self):
        foods = ["stew", "tea", "cakes", "pie", "toast", "jam"]
        rows = [{"chef": 1, "cookware": "Pot", "dish": [{"ref": f"recipe.{i}", "name": name}]}
                for i, name in enumerate(foods, 1)]
        items = {f"recipe.{i}": {"slug": name, "name": name} for i, name in enumerate(foods, 1)}
        counts = [{"item_id": "crop.1", "quantity": 2, "observed_at": "2026-03-01T10:00:00Z"}]
        async def recipe(slug, crafts, language, *, dish_only, listed=None):
            self.assertTrue(dish_only)
            if slug == "toast":
                return {"status": "rate_limited", "retry_after": "20"}
            item = "crop.2" if slug == "cakes" else "crop.1"
            card_id = f"recipe.{foods.index(slug) + 1}" if slug != "jam" else "recipe.7"
            return {"status": "ok", "recipe_id": card_id, "requirements": [{"label": "Fruit", "quantity": 2,
                    "grade": "rare" if slug == "pie" else None,
                    "alternatives": [{"id": item, **({"name": "Sample Plum"} if item == "crop.2" else {})}]}]}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": {"sections": [{"id": "dishes", "rows": rows}]}}), \
                patch("petit_mcp.catalogue.describe_items", return_value=items), patch("petit_mcp.recipes.plan", side_effect=recipe):
            answer = await recipes.pantry_dishes({"recipe.1": "discovered"}, counts, "42", "test", 1, "Pot", "eng", 6, 0)
        self.assertEqual([(d["slug"], d["stock_status"]) for d in answer["dishes"]], [
            ("stew", "covered_by_recorded_counts"), ("tea", "covered_by_recorded_counts"),
            ("pie", "check_ingredient_grades"), ("cakes", "check_unrecorded_counts"),
            ("jam", "recipe_unavailable"), ("toast", "recipe_unavailable")])
        self.assertEqual(answer["dishes"][0]["journal_state"], "discovered")
        self.assertEqual(answer["dishes"][1]["slots"][0]["use"], {"crop.1": 2})
        self.assertEqual(answer["dishes"][1]["counts_used"], counts)
        self.assertEqual(answer["dishes"][2]["check_grades_for"], [{"ingredient": "Fruit", "grade": "rare"}])
        # An empty slot names what fits it. A covered one already shows the stack it uses.
        self.assertEqual(answer["dishes"][3]["slots"][0]["look_for"], ["Sample Plum"])
        self.assertNotIn("look_for", answer["dishes"][1]["slots"][0])
        self.assertEqual(answer["dishes"][-1]["retry_after"], "20")
        self.assertEqual(answer["dishes"][-2]["lookup_status"], "recipe_card_mismatch")
        self.assertNotIn("slots", answer["dishes"][-2])

    async def test_best_paid_dishes_come_first_with_the_price_of_their_raw_ingredients(self):
        dishes = {"stew": (14, 1), "cake": (38, 6), "tea": (26, 1), "feast": (90, 1), "roast": (64, 9)}
        rows = [{"chef": level, "cookware": "Pot", "priceLow": price, "dish": [{"ref": f"recipe.{i}", "name": name}]}
                for i, (name, (price, level)) in enumerate(dishes.items(), 1)]
        table = [{"id": f"recipe.{i}", "slug": name, "name": {"eng": name}, "extra": [
                     {"label": {"eng": "Ingredients"}, "value": {"eng": "Berry + Truffle" if name == "feast" else "Berry"}}]}
                 for i, name in enumerate(dishes, 1)]
        berry = {"id": "crop.1", "kind": "crop", "slug": "berry", "name": {"eng": "Berry"}, "sellPrice": {"value": 24},
                 "countsAs": [{"key": "berry", "name": {"eng": "Berry"}}]}
        # A decoration can share a food's name. Only the food is an ingredient.
        index = [{"id": "crop.1", "kind": "crop", "name": "Berry"}, {"id": "furniture.1", "kind": "furniture", "name": "Berry"}]
        proficiency = [{"level": tier, "from": start, "price": bonus}
                       for tier, (start, bonus) in enumerate([(0, 0), (10, 10), (50, 15), (100, 20)], 1)]
        answers = {"/datasets/cooking": {"sections": [{"id": "dishes", "rows": rows},
                                                      {"id": "proficiency", "rows": proficiency}]},
                   "/recipe": table, "/crop": [berry], "/forage": [], "/critter": [],
                   "/search-index": index, "/entities": [berry]}

        def recipe(slug, crafts, language, *, dish_only, listed=None):
            self.assertTrue(listed is None or listed(berry))
            slots = [{"label": "Berry", "quantity": 1, "alternatives": [{"id": "crop.1", "sell_price": 24}]}]
            if slug == "feast":
                slots.append({"label": "Truffle", "quantity": 1, "alternatives": [{"id": "forage.2", "sell_price": 50}]})
            return {"status": "ok", "recipe_id": f"recipe.{list(dishes).index(slug) + 1}", "requirements": slots}

        names = {f"recipe.{i}": {"slug": name, "name": name} for i, name in enumerate(dishes, 1)}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {"status": "ok", "source": "fixture", "data": answers[path]}), \
                patch("petit_mcp.catalogue.describe_items", return_value=names), \
                patch("petit_mcp.recipes.plan", side_effect=recipe):
            server.record_ingredient_count("42", "one", "crop.1", 2)
            await server.mcp.call_tool("record_cooking_report", {"report": {
                "uid": "42", "server": "one", "report_id": "level", "chef_level": 6,
                "dishes": {"recipe.1": {"proficiency_tier": 4}, "recipe.2": {"proficiency_tier": 1},
                           "recipe.3": {"proficiency_percent": 20}}}})
            args = {"uid": "42", "server": "one", "best_paid_first": True}
            _, best = await server.mcp.call_tool("find_dishes_from_my_bag", args)
            _, berries = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "ingredient_id": "berries"})
            _, first = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "ingredient_id": "berries", "limit": 2})
            _, unknown = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "ingredient_id": "moon dust"})
        self.assertEqual([(dish["name"], dish.get("ingredients_sell_for")) for dish in best["dishes"]],
                         [("stew", 24), ("tea", 24), ("cake", 24), ("roast", 24), ("feast", None)])
        self.assertEqual(best["dishes"][0]["cooking_sale"]["dish_dough"], [28.8, 28.8])
        self.assertNotIn("dish_dough", best["dishes"][-1]["cooking_sale"])
        self.assertTrue(best["menu"]["best_paid_first"])
        self.assertEqual(berries["menu"]["ingredient_id"], "crop.1")
        self.assertEqual({dish["ingredient_match"] for dish in berries["dishes"]}, {"listed_alternative"})
        # The dearest dish needs a truffle nobody counted, so it waits behind the ones this bag can make.
        self.assertEqual([dish["name"] for dish in first["dishes"]], ["stew", "tea"])
        self.assertEqual((unknown["status"], unknown["candidates"]), ("choose_ingredient", []))

    async def test_localized_food_group_keeps_dishes_and_gathering_leads_with_no_bag(self):
        trout = {"id": "critter.1", "name": {"eng": "Sample Trout", "deu": "Beispielforelle"},
                 "creatureClass": {"eng": "Freshwater Fish"},
                 "extra": [{"label": {"eng": "Habitat", "deu": "Lebensraum"},
                            "value": {"eng": "Sample River", "deu": "Beispielfluss"}}]}
        dishes = [
            {"id": "recipe.1", "slug": "trout-soup", "name": {"eng": "Trout Soup", "deu": "Forellensuppe"},
             "extra": [{"label": {"eng": "Ingredients"},
                        "value": {"eng": "Fish (Rare)", "deu": "Fisch (Selten)"}}]},
            {"id": "recipe.2", "slug": "oat-soup", "name": {"eng": "Oat Soup", "deu": "Hafersuppe"},
             "extra": [{"label": {"eng": "Ingredients"}, "value": {"eng": "Grains", "deu": "Getreide"}}]},
        ]
        tables = {"/search-index": [], "/crop": [], "/forage": [], "/critter": [trout], "/recipe": dishes,
                  "/datasets/cooking": {"sections": [{"id": "dishes", "rows": [
                      {"chef": 2, "dish": [{"ref": row["id"], "name": row["name"]}]} for row in dishes]}]},
                  "/entities": dishes}

        def fetch(path, **params):
            self.assertNotIn("Fisch", repr(params))
            self.assertNotIn("42", repr(params))
            return {"status": "ok", "source": "fixture", "data": tables[path]}

        slot = {"label": "Fisch", "quantity": 1, "grade": "rare", "alternatives": [{"id": trout["id"]}]}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=fetch), \
                patch.object(recipes, "plan", return_value={"status": "ok", "recipe_id": "recipe.1", "requirements": [slot]}):
            args = {"uid": "42", "server": "sample", "ingredient_id": "Fisch", "language": "deu"}
            _, bag = await server.mcp.call_tool("find_dishes_from_my_bag", args)
            _, discovery = await server.mcp.call_tool("plan_dish_discoveries", args)
        for answer in (bag, discovery):
            self.assertEqual([dish["name"] for dish in answer["dishes"]], ["Forellensuppe"])
            self.assertEqual(answer["menu"]["ingredient_id"], "Fisch")
            self.assertEqual(answer["ingredient"]["examples"][0]["where_to_get"],
                             [{"label": "Lebensraum", "detail": "Beispielfluss"}])
        self.assertEqual(bag["dishes"][0]["check_grades_for"], [{"ingredient": "Fisch", "grade": "rare"}])
        self.assertNotEqual(bag["dishes"][0]["stock_status"], "covered_by_recorded_counts")

    async def test_pantry_without_counted_stock_can_answer_locally(self):
        with patch("petit_mcp.catalogue.fetch") as lookup:
            answer = await recipes.pantry_dishes({}, [{"item_id": "crop.1", "quantity": 0}], "42", "test", None, None, "eng", 4, 0)
            self.assertEqual(answer["status"], "needs_bag_counts")
            lookup.assert_not_awaited()

    async def test_bag_menu_filters_to_this_planets_learned_recipes_before_paging(self):
        foods = ["Apple Pie", "Berry Pie", "Fruit Tea", "Squash Soup"]
        rows = [{"chef": 1, "cookware": "Pot", "type": {"eng": kind},
                 "dish": [{"ref": f"recipe.{i}", "name": name}]}
                for i, (name, kind) in enumerate(zip(foods, ["Dessert", "Dessert", "Drink", "Soup"]), 1)]
        catalogue = {"status": "ok", "source": "fixture",
                     "data": {"sections": [{"id": "dishes", "rows": rows}]}}
        items = {f"recipe.{i}": {"slug": f"dish-{i}", "name": name}
                 for i, name in enumerate(foods, 1)}
        args = {"uid": "42", "server": "one", "limit": 1, "learned_only": True}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *args, **kwargs: dict(catalogue)) as fetch, \
                patch("petit_mcp.catalogue.describe_items", return_value=items), \
                patch("petit_mcp.recipes.plan", side_effect=lambda slug, *_, **__: {
                    "status": "ok", "recipe_id": slug.replace("dish-", "recipe."), "requirements": []}):
            server.record_collection_entry("42", "one", "recipe.1", "Apple Pie", "wanted")
            server.record_collection_entry("42", "two", "recipe.2", "Berry Pie", "discovered")
            _, empty = await server.mcp.call_tool("find_dishes_from_my_bag", args)
            self.assertEqual(empty["status"], "needs_learned_recipes")
            fetch.assert_not_awaited()

            server.record_collection_entry("42", "one", "recipe.3", "Fruit Tea", "discovered")
            server.record_collection_entry("42", "one", "recipe.4", "Squash Soup", "discovered")
            server.record_ingredient_count("42", "one", "forage.1", 2)
            _, first = await server.mcp.call_tool("find_dishes_from_my_bag", args)
            _, second = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "offset": first["next_offset"]})
            _, all_recipes = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "learned_only": False})
            for word, names in (("something sweet", ["Apple Pie", "Berry Pie"]), ("Desserts", ["Apple Pie", "Berry Pie"]),
                                ("juice", ["Fruit Tea"]), ("soups", ["Squash Soup"])):
                _, kind = await server.mcp.call_tool("find_dishes_from_my_bag", {
                    **args, "limit": 4, "learned_only": False, "dish_type": word})
                self.assertCountEqual([dish["name"] for dish in kind["dishes"]], names, word)
            captured = datetime.now(UTC)
            entries = [{"uid": "42", "server": "one", "recipe_id": "recipe.1", "name": "Apple Pie",
                        "mark": "learned", "observed_at": captured.isoformat()},
                       {"uid": "42", "server": "one", "recipe_id": "recipe.3", "name": "Fruit Tea",
                        "mark": "locked", "observed_at": captured.isoformat()}]
            await server.mcp.call_tool("record_recipe_book", {"entries": entries})
            _, learned = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "limit": 4})
            _, discover = await server.mcp.call_tool("plan_dish_discoveries", {"uid": "42", "server": "one"})
            self.assertEqual({row["recipe_id"] for row in learned["dishes"]}, {"recipe.1", "recipe.4"})
            locked = next(row for row in discover["dishes"] if row["recipe_id"] == "recipe.3")
            self.assertEqual(locked["journal_state"], "locked")
            self.assertEqual(locked["recipe_evidence"]["collection"]["state"], "discovered")
            self.assertEqual(locked["recipe_evidence"]["recipe_book"]["mark"], "locked")

        self.assertTrue(first["menu"]["learned_only"])
        self.assertEqual(first["matching_or_unconfirmed"], 2)
        self.assertEqual([dish["slug"] for dish in first["dishes"] + second["dishes"]], ["dish-3", "dish-4"])
        self.assertIsNone(second["next_offset"])
        self.assertEqual(all_recipes["matching_or_unconfirmed"], 4)

    async def test_reward_checks_undiscovered_dishes_until_one_fits_and_preserves_known_zero(self):
        foods = ["Apple Pie", "Berry Pie", "Fruit Tea", "Squash Soup"]
        rows = [{"chef": 1, "cookware": "Pot", "dish": [{"ref": f"recipe.{i}", "name": name}]}
                for i, name in enumerate(foods, 1)]
        items = {f"recipe.{i}": {"slug": f"dish-{i}", "name": name} for i, name in enumerate(foods, 1)}
        counts = [{"item_id": "crop.1", "quantity": 0, "observed_at": "2026-03-01T10:00:00Z"},
                  {"item_id": "crop.2", "quantity": 2, "observed_at": "2026-03-02T10:00:00Z"}]
        def recipe(slug, crafts, language, *, dish_only, listed=None):
            self.assertTrue(dish_only)
            item = "crop.2" if slug == "dish-3" else "crop.1"
            return {"status": "ok", "recipe_id": slug.replace("dish-", "recipe."), "requirements": [{"label": "Fruit", "quantity": 2,
                    "alternatives": [{"id": item, "name": "Apple" if item == "crop.2" else None}]}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {
                "status": "ok", "source": "fixture", "data": {"sections": [{"id": "dishes", "rows": rows}]}}), \
                patch("petit_mcp.catalogue.describe_items", return_value=items), patch("petit_mcp.recipes.plan", side_effect=recipe) as lookup:
            states = {"recipe.1": "discovered", "recipe.2": "wanted"}
            choice = await recipes.reward_dish(states, "eng", counts, "42", "test")
            self.assertEqual(choice["name"], "Fruit Tea")
            self.assertEqual(choice["stock_status"], "covered_by_recorded_counts")
            self.assertEqual(choice["counts_used"], [{**counts[1], "name": "Apple"}])
            self.assertEqual((choice["dishes_compared"], choice["eligible_dishes"]), (2, 3))
            self.assertEqual([call.args[0] for call in lookup.await_args_list], ["dish-2", "dish-3"])
            reports = visits.GiftReports({"Apple": datetime.fromisoformat("2026-03-02T11:00:00Z")})
            later = await recipes.reward_dish(states, "eng", counts, "42", "test", reports=reports)
            self.assertEqual(later["dishes_compared"], 3)
            self.assertEqual(later["stock_status"], "check_recent_gifts")
            self.assertIn("Recount Apple [crop.2]", later["check"])
            first_visit = await recipes.reward_dish(states, "eng", [], "42", "test")
            self.assertEqual((first_visit["name"], first_visit["stock_status"]), ("Berry Pie", "check_unrecorded_counts"))
            self.assertEqual(first_visit["counts_used"], [])
            self.assertEqual([(s["ingredient"], s["needed"], s["use"]) for s in first_visit["slots"]],
                             [("Fruit", 2, {})])
            states["recipe.3"] = "discovered"
            short = await recipes.reward_dish(states, "eng", counts[:1], "42", "test")
            self.assertEqual((short["name"], short["stock_status"], short["slots"][0]["unfilled"]),
                             ("Berry Pie", "need_more_ingredients", 2))

    async def shopping_list(self, **fields):
        data = {"kind": "recipe", "id": "recipe.1", "outputQty": 2, **fields}
        with patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": data}):
            return await recipes.plan("fixture", 3, "eng")

    async def test_alternatives_share_one_scaled_slot(self):
        fits = [{"id": "crop.1"}, {"id": "crop.2"}]
        result = await self.shopping_list(dish={"slots": [{"grade": "rare", "qty": 2,
            "options": [{"fits": fits, "partial": True}, {"fits": fits[:1]}]}]})
        slot, = result["requirements"]
        self.assertEqual((result["expected_output"], slot["quantity"]), (6, 6))
        self.assertEqual([item["id"] for item in slot["alternatives"]], ["crop.1", "crop.2"])
        self.assertTrue(slot["options_partial"])

    async def test_material_identity_survives_failed_name_lookup(self):
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            result = await self.shopping_list(materials=[{"item": {"id": "fixture.1"}, "qty": 5}])
        slot, = result["requirements"]
        self.assertEqual((slot["quantity"], slot["alternatives"][0]["id"]), (15, "fixture.1"))
        self.assertIsNone(slot["label"])

    async def test_missing_recipe_coverage_does_not_imply_free_output(self):
        result = await self.shopping_list(outputQty=None)
        self.assertFalse(result["has_listed_requirements"])
        self.assertIsNone(result["expected_output"])
