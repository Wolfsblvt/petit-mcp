"""Verify ingredient substitutions, incomplete bag knowledge, and the player's local journal."""

from datetime import UTC, date, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import AsyncMock, patch

from petit_mcp import bag_names, recipes, server
from petit_mcp.ingredients import compare_stock
from petit_mcp.journal import Journal
from offline import without_public_tables


def slot(label, count, *items, partial=False):
    return {"label": label, "quantity": count, "alternatives": [{"id": item} for item in items], "options_partial": partial}


class IngredientPlans(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        # These plans patch recipe cards directly. Keep stack naming offline as well.
        tables = patch("petit_mcp.bag_names.labelled", AsyncMock(side_effect=lambda records, language: (records, None)))
        tables.start()
        self.addCleanup(tables.stop)
        without_public_tables(self)

    async def test_recipe_uses_temporary_counts_without_replacing_dated_stacks(self):
        role = {"uid": "42", "server": "garden"}
        recipe = {"status": "ok", "recipe_id": "recipe.9",
                  "requirements": [slot("Wheat", 4, "crop.1"), slot("Eggs", 2, "pantry.2")]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch.object(recipes, "plan", return_value=recipe):
            server.record_bag_counts(**role, counts={"crop.1": 4})
            server.record_neighbor_visit(**role, name="Rose", visited_at=datetime.now(UTC), gift="crop.1")
            server.record_neighbor_visit(**role, name="Rose", visited_at=datetime.fromisoformat("2099-01-01T10:00:00Z"), gift="pantry.2")
            before = server.dated_ingredient_counts(**role)
            args = {**role, "slug": "loaf"}
            observed = datetime.fromisoformat("2026-03-01T10:00:00Z")
            server.record_collection_entry(**{**role, "server": "hill"}, entry_id="recipe.9", name="Loaf",
                                           state="discovered", observed_at=observed)
            checked = await server.plan_recipe_from_journal(**args, counts_for_this_check={"pantry.2": 2, "crop.9": 1})
            self.assertEqual(checked["recipe_journal"], {"source": "player collection journal", "state": "unrecorded"})
            stock = checked["stock_comparison"]
            self.assertEqual(stock["status"], "covered_by_recorded_counts")
            self.assertEqual([row["item_id"] for row in stock["recount_before_cooking"]], ["crop.1"])
            self.assertEqual({row["item_id"]: row["source"] for row in stock["records_used"]},
                             {"crop.1": "player_report", "pantry.2": "this_check"})
            zero = await server.plan_recipe_from_journal(**args, counts_for_this_check={"pantry.2": 0})
            self.assertEqual(zero["stock_comparison"]["status"], "need_more_ingredients")
            server.record_collection_entry(**role, entry_id="recipe.9", name="Loaf", state="discovered",
                                           observed_at=observed, note="Private recipe note")
            saved = await server.plan_recipe_from_journal(**args)
            self.assertEqual(saved["recipe_journal"], {"source": "player collection journal", "state": "discovered",
                             "observed_at": "2026-03-01T10:00:00.000000+00:00"})
            self.assertEqual(saved["stock_comparison"]["status"], "check_unrecorded_counts")
            self.assertEqual(server.dated_ingredient_counts(**role), before)

    async def test_matching_goals_share_each_stack_and_include_even_nonmatching_recipes(self):
        role = {"uid": "42", "server": "garden"}
        def fixture(slug, crafts, language, **_):
            item = "crop.1" if slug == "buns" else "crop.2"
            return {"status": "ok", "name": slug, "requirements": [slot(slug, 2 * crafts, item)]}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.recipes.plan", side_effect=fixture) as lookup:
            server.save_goal("one", "Breakfast", crafts={"buns": 2, "jam": 1})
            server.save_goal("two", "Tea", crafts={"buns": 1})
            server.save_goal("done", "Finished", crafts={"pies": 1}, done=True)
            server.save_goal("idea", "Undecided")
            server.record_bag_counts(**role, counts={"crop.1": 4, "crop.2": 2})
            before = server.list_goals()
            for ids in ([], ["done"], ["one", "idea"], ["missing"]):
                with self.assertRaisesRegex(ValueError, "open goals"):
                    await server.plan_crafting_session(**role, goal_ids=ids)
            with self.assertRaisesRegex(ValueError, "goal_ids"):
                await server.plan_crafting_session(**role)
            with patch.object(recipes, "MAX_RECIPES", 1), self.assertRaisesRegex(ValueError, "different recipes"):
                await server.plan_crafting_session(**role, goal_ids=["one", "two"])
            with patch.object(recipes, "MAX_RECIPES", 1), self.assertRaisesRegex(ValueError, "different recipes"):
                await server.plan_crafting_session(**role, goal_ids=["two"], crafts_by_recipe={"jam": 1})
            lookup.assert_not_awaited()
            plan = await server.plan_crafting_session(**role, goal_ids=["one", "two", "one"])
            self.assertEqual(lookup.await_count, 2)
            self.assertEqual(plan["crafts_by_goal"], {"one": {"buns": 2, "jam": 1}, "two": {"buns": 1}})
            self.assertEqual({d["slug"]: d["crafts"] for d in plan["recipes"]}, {"buns": 3, "jam": 1})
            stock = plan["stock_comparison"]
            self.assertEqual(stock["status"], "need_more_ingredients")
            self.assertEqual(stock["allocated_counts"], {"crop.1": 4, "crop.2": 2})
            self.assertEqual(server.list_goals(), before)

    async def test_preview_extra_batches_leaves_saved_goals_intact(self):
        role = {"uid": "42", "server": "garden"}

        def fixture(slug, crafts, language, **_):
            return {"status": "ok", "name": slug, "requirements": [slot(slug, 2 * crafts, "crop.1")]}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.recipes.plan", side_effect=fixture) as lookup:
            server.save_goal("one", "Breakfast", crafts={"buns": 2})
            server.record_bag_counts(**role, counts={"crop.1": 8})
            bag = server.dated_ingredient_counts(**role)
            before = server.list_goals()
            request = {**role, "goal_ids": ["one", "one"], "crafts_by_recipe": {"buns": 2, "pie": 1}}
            trial = await server.plan_crafting_session(**request)
            self.assertEqual(lookup.await_count, 2)
            self.assertEqual(trial["crafts_by_goal"], {"one": {"buns": 2}})
            self.assertEqual(trial["extra_crafts"], {"buns": 2, "pie": 1})
            self.assertEqual({d["slug"]: d["crafts"] for d in trial["recipes"]}, {"buns": 4, "pie": 1})
            option, = trial["stock_comparison"]["smaller_batches"]
            self.assertEqual((option["slug"], option["crafts"], option["extra_crafts"]), ("buns", 3, 1))
            request["crafts_by_recipe"][option["slug"]] = option["extra_crafts"]
            fits = await server.plan_crafting_session(**request)
            self.assertEqual(fits["stock_comparison"]["status"], "covered_by_recorded_counts")
            self.assertEqual(fits["stock_comparison"]["allocated_counts"], {"crop.1": 8})
            self.assertEqual(server.dated_ingredient_counts(**role), bag)
            server.record_bag_counts(**role, counts={"crop.1": 4})
            request["crafts_by_recipe"] = {"buns": 2}
            short = await server.plan_crafting_session(**request)
            self.assertNotIn("smaller_batches", short["stock_comparison"])
            self.assertEqual(server.list_goals(), before)

    async def test_saved_uses_distinguish_alternatives_and_share_only_public_recipe_keys(self):
        fruit = {"label": "Fruit", "quantity": 2, "grade": "Regular", "alternatives": [
            {"id": "crop.1", "name": "Pear"}, {"id": "crop.10", "name": "Prize Pear"}]}
        pie = {"status": "ok", "name": "Pie", "requirements": [fruit, slot("Crust", 1, "item.7")]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.recipes.plan", return_value=pie) as lookup:
            server.save_goal("one", "Picnic", crafts={"pie": 3}, note="Private note")
            server.save_goal("two", "Tea", crafts={"pie": 1}, bookmark="Private bookmark")
            server.save_goal("done", "Breakfast", crafts={"toast": 1}, done=True)
            page = await server.find_goals_by_ingredient("  pEaR ")
            lookup.assert_awaited_once()
            self.assertEqual(lookup.await_args.args, ("pie", 1, "eng"))
            self.assertNotIn("Private", str(page))
            self.assertEqual(page["incomplete_recipes"], ["pie"])  # Unnamed crust material
            self.assertEqual({m["title"]: m["quantity"] for m in page["matches"]}, {"Picnic": 6, "Tea": 2})
            self.assertEqual(len(page["matches"]), 2)
            for hit in page["matches"]:
                self.assertEqual(hit["items"], fruit["alternatives"])
                self.assertFalse(hit["only_listed_choice"])
                self.assertIn("Fruit (Regular) · 2 matching options", hit["summary"])
                self.assertNotIn("Prize Pear", hit["summary"])
                self.assertEqual(page["crafts_by_goal"][hit["goal_id"]], {"pie": hit["crafts"]})
            by_id = await server.find_goals_by_ingredient("crop.1")
            self.assertEqual(by_id["incomplete_recipes"], [])
            self.assertEqual(by_id["matches"][0]["items"], fruit["alternatives"][:1])
            self.assertFalse(by_id["matches"][0]["only_listed_choice"])
            self.assertIn("Pear (Regular) as an option", by_id["matches"][0]["summary"])
            self.assertEqual((await server.find_goals_by_ingredient("crop.11"))["matches"], [])

    async def test_saved_uses_page_past_an_unavailable_recipe_and_keep_uncertain_quantities(self):
        goals = [{"id": "a", "title": "Bake", "done": False, "crafts": {"unknown": 1, "buns": 2}}]
        responses = [{"status": "source_unavailable"},
                     {"status": "ok", "requirements": [slot("Grain", None, "crop.2", partial=True)]}]
        with patch.object(recipes, "MAX_RECIPES", 1), patch.object(recipes, "plan", side_effect=responses):
            page = await recipes.goal_uses(goals, "crop.2", "eng", 0)
            self.assertEqual(page["incomplete_recipes"], ["unknown"])
            self.assertEqual(page["crafts_by_goal"], {})
            self.assertEqual(page["matches"], [])
            self.assertEqual(page["next_offset"], 1)
            more = await recipes.goal_uses(goals, "crop.2", "eng", page["next_offset"])
            self.assertIsNone(more["next_offset"])
            self.assertEqual(more["crafts_by_goal"], {"a": {"unknown": 1, "buns": 2}})
            self.assertEqual(more["incomplete_recipes"], ["buns"])
            hit, = more["matches"]
            self.assertFalse(hit["only_listed_choice"])
            self.assertIsNone(hit["quantity"])

    async def test_gift_after_count_follows_the_recipe_and_only_its_planet(self):
        role = {"uid": "42", "server": "garden"}
        counted = datetime.fromisoformat("2026-03-01T10:00:00Z")
        gifted = datetime.fromisoformat("2026-03-01T11:15:00+01:00")
        checked = datetime.fromisoformat("2026-03-01T10:20:00Z")
        recipe = {"status": "ok", "name": "Buns", "requirements": [
            {"label": "Grain", "quantity": 2, "alternatives": [{"id": "crop.1", "name": "Wheat"}]}]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.recipes.plan", return_value=recipe):
            server.record_bag_counts(**role, counts={"crop.1": 4}, observed_at=counted)
            server.record_neighbor_visit("42", "hill", "Rose", gifted, gift="Wheat")
            server.record_neighbor_visit(**role, name="Vale", visited_at=counted, gift="crop.1")
            first = await server.plan_recipe_from_journal(**role, slug="buns")
            self.assertNotIn("recount_before_cooking", first["stock_comparison"])
            server.record_neighbor_visit(**role, name="Rose", visited_at=gifted, gift="wHEat", note="private note")
            one = await server.plan_recipe_from_journal(**role, slug="buns")
            many = await server.plan_crafting_session(**role, crafts_by_recipe={"buns": 1})
            sale = await server.plan_recorded_harvest_sale(**role, crafts_by_recipe={"buns": 1})
            for result in (one["stock_comparison"], many["stock_comparison"], sale["recipe_reserve"]):
                check, = result["recount_before_cooking"]
                self.assertIn("Recount Wheat [crop.1]", check["action"])
                self.assertEqual(datetime.fromisoformat(check["gifted_at"]), gifted)
                self.assertNotIn("private note", str(result))
                self.assertNotIn("Rose", str(result))
            self.assertEqual(one["stock_comparison"]["batch_capacity"]["crafts_from_counted_stacks"], 2)
            self.assertEqual(many["stock_comparison"]["allocated_counts"], {"crop.1": 2})
            server.record_bag_counts(**role, counts={"crop.1": 1}, observed_at=checked)
            revised = await server.plan_crafting_session(**role, crafts_by_recipe={"buns": 1})
            self.assertNotIn("recount_before_cooking", revised["stock_comparison"])
            self.assertEqual(revised["stock_comparison"]["status"], "need_more_ingredients")

    async def test_craft_capacity_shares_stacks_across_slots_and_keeps_unchecked_options_unknown(self):
        red, blue, green = "fruit.red", "fruit.blue", "fruit.green"
        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "requirements": [slot("Fruit", crafts, red, blue, green),
                    {**slot("Red fruit", crafts, red), "grade": "rare"}]}

        with patch("petit_mcp.recipes.plan", side_effect=recipe):
            counts = {red: 5, blue: 2}
            result = await server.plan_recipe("fruit-pie", crafts=2, counts=counts)
            batch = result["stock_comparison"]["batch_capacity"]
            self.assertEqual(batch["crafts_from_counted_stacks"], 3)
            self.assertEqual(batch["next_batch_status"], "check_unrecorded_counts")
            self.assertEqual(sum(slot["unfilled"] for slot in batch["next_batch_shortages"]), 1)
            self.assertEqual(batch["check_grades_for"], [{"ingredient": "Red fruit", "grade": "rare"}])
            counted_zero = await server.plan_recipe("fruit-pie", counts={**counts, green: 0})
            self.assertEqual(counted_zero["stock_comparison"]["batch_capacity"]["next_batch_status"], "need_more_ingredients")

        with patch("petit_mcp.recipes.plan", return_value={"status": "ok", "requirements": []}):
            unknown = await server.plan_recipe("unknown", counts={})
            self.assertIsNone(unknown["stock_comparison"]["batch_capacity"])

    async def test_explain_the_chosen_ingredients_and_gift_even_when_prices_are_stale(self):
        wheat, rice = "crop.1", "crop.2"
        stamp = "2026-12-12T10:00:00+00:00"
        gift = {"id": wheat, "reaction": "liked", "counted_at": stamp}
        birthday = {"status": "planned", "roster_observed_at": stamp, "packing_list": [{**gift, "pack_quantity": 1}],
                    "suggestions": [{"name": "Vale", "birthday_on": "2026-12-12", "gift": gift}]}
        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": "Garden loaf",
                    "requirements": [slot("Grain", 2, rice, wheat), slot("Flour", 1, wheat)]}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.neighbors.birthdays", return_value=birthday), \
                patch("petit_mcp.recipes.plan", side_effect=recipe):
            server.record_bag_counts("42", "one", {wheat: 10, rice: 0}, observed_at=datetime.fromisoformat(stamp))
            visit = await server.what_should_i_do_next(birthdays_on=date(2026, 12, 12), crafts_before_sale={"loaf": 1},
                                                       keep_in_bag={wheat: 6})
            bag = visit["recorded_harvest"]
            self.assertEqual(bag["status"], "needs_fresh_prices")
            self.assertNotIn("sale", bag)
            self.assertNotIn(rice, bag["keep_breakdown"])
            detail = bag["keep_breakdown"][wheat]
            self.assertEqual(detail["recipes"], [{"slug": "loaf", "name": "Garden loaf", "quantity": 3}])
            self.assertEqual(detail["gift_recipients"], ["Vale"])
            self.assertEqual((detail["minimum"], detail["extra_for_minimum"], detail["unallocated"]), (6, 2, 4))
            self.assertEqual(detail["summary"], "3 for Garden loaf · 1 for Vale · 2 extra to reach your minimum of 6")
            empty = await server.plan_recorded_harvest_sale("42", "one", keep={rice: 2, "crop.3": 2})
            self.assertEqual(empty["keep_breakdown"][rice]["summary"], "2 short of your minimum of 2")
            self.assertEqual(empty["keep_breakdown"][rice]["keep_quantity"], 0)
            self.assertNotIn("crop.3", empty["keep_breakdown"])

    async def test_one_stack_can_cover_a_birthday_and_dinner_only_when_enough_remains(self):
        wheat = "crop.1"
        day = date(2026, 12, 12)
        gifts = [{"id": wheat, "name": "Wheat", "pack_quantity": 1}]
        birthday = {"status": "planned", "packing_list": gifts, "suggestions": []}
        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "requirements": [slot("Wheat", crafts, wheat)]}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.neighbors.birthdays", return_value=birthday), patch("petit_mcp.recipes.plan", side_effect=recipe):
            server.record_bag_counts("42", "one", {wheat: 3})
            packed = await server.what_should_i_do_next(birthdays_on=day, crafts_before_sale={"buns": 2}, keep_in_bag={wheat: 2})
            bag = packed["recorded_harvest"]
            self.assertEqual(bag["birthday_reserve"], gifts)
            self.assertEqual(bag["recipe_reserve"]["quantities"], {wheat: 2})
            self.assertEqual(bag["recipe_reserve"]["records_used"][0]["quantity"], 3)
            self.assertEqual(bag["status"], "all_reserved")
            self.assertEqual(bag["stacks"][0]["keep_quantity"], 3)
            self.assertEqual(bag["keep_breakdown"][wheat]["extra_for_minimum"], 0)
            self.assertIn("Already covers your minimum of 2", bag["keep_breakdown"][wheat]["summary"])

            short = await server.what_should_i_do_next(birthdays_on=day, crafts_before_sale={"buns": 3})
            self.assertEqual(short["recorded_harvest"]["status"], "check_recipe_before_sale")
            self.assertNotIn("keep_breakdown", short["recorded_harvest"])
            dish = short["recorded_harvest"]["crafting_plan"]["recipes"][0]
            self.assertEqual(dish["requirements"][0]["stock"]["unfilled"], 1)
            move = next(r for r in short["recommendations"] if r.get("bag_sale_status") == "check_recipe_before_sale")
            self.assertIn("1 × Wheat for buns", move["action"])
            self.assertEqual(server.dated_ingredient_counts("42", "one")["counts"][0]["quantity"], 3)

    async def test_offer_single_reservation_changes_for_one_dish_shared_across_goals(self):
        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": "Buns", "requirements": [slot("Wheat", crafts, "crop.1")]}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.recipes.plan", side_effect=recipe):
            server.record_bag_counts("42", "one", {"crop.1": 6})
            for key in ("breakfast", "picnic", "party"):
                server.save_goal(key, key.title(), minutes=10)
            choices = {"minutes": 10, "first_goal_id": "breakfast", "crafts_before_sale": {"buns": 2},
                       "crafts_by_goal": {"breakfast": {"buns": 3}, "picnic": {"buns": 2}, "party": {"buns": 4}},
                       "skip_goal_ids": ["picnic"], "reserve_goal_ids": ["picnic"]}
            bag = (await server.what_should_i_do_next(**choices))["recorded_harvest"]
            self.assertEqual(bag["crafting_plan"]["recipes"][0]["crafts"], 7)
            self.assertEqual({row["goal_id"]: row["crafts"] for row in bag["batch_changes"]},
                             {None: 1, "breakfast": 2, "picnic": 1})
            # Cutting three would require dropping a reservation or deciding how to split it.
            server.record_bag_counts("42", "one", {"crop.1": 4})
            short = (await server.what_should_i_do_next(**choices))["recorded_harvest"]
            self.assertNotIn("batch_changes", short)
            smaller, = short["crafting_plan"]["stock_comparison"]["smaller_batches"]
            self.assertEqual(smaller["crafts"], 4)

    async def test_bake_only_when_the_goal_fits_and_keep_an_extra_batch_regardless(self):
        wheat = "crop.1"

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "requirements": [slot("Wheat", crafts, wheat)]}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.recipes.plan", side_effect=recipe):
            server.record_bag_counts("42", "one", {wheat: 3})
            server.save_goal("bake", "Make breakfast", minutes=20)
            choices = {"minutes": 15, "crafts_before_sale": {"buns": 1}, "crafts_by_goal": {"bake": {"buns": 2}},
                       "keep_in_bag": {wheat: 3}}
            usual = await server.what_should_i_do_next(**choices)
            bag = usual["recorded_harvest"]
            self.assertEqual(bag["recipe_reserve"]["quantities"], {wheat: 1})
            self.assertFalse(bag["goal_crafts"][0]["included"])
            quick = await server.what_should_i_do_next(**choices, visit_estimates={"bake": 10})
            self.assertEqual(quick["recorded_harvest"]["recipe_reserve"]["quantities"], {wheat: 3})
            self.assertTrue(quick["recorded_harvest"]["goal_crafts"][0]["included"])
            later = await server.what_should_i_do_next(**choices, visit_estimates={"bake": 10}, skip_goal_ids=["bake"])
            self.assertEqual(later["recorded_harvest"], bag)
            held = await server.what_should_i_do_next(**choices, skip_goal_ids=["bake"], reserve_goal_ids=["bake"])
            self.assertEqual(held["session_plan"]["ordered_goal_ids"], [])
            self.assertEqual(held["recorded_harvest"]["recipe_reserve"]["quantities"], {wheat: 3})
            self.assertFalse(held["recorded_harvest"]["goal_crafts"][0]["in_visit"])
            once = await server.what_should_i_do_next(**choices, visit_estimates={"bake": 10},
                                                      reserve_goal_ids=["bake", "bake"])
            self.assertEqual(once["recorded_harvest"]["recipe_reserve"]["quantities"], {wheat: 3})
            with self.assertRaisesRegex(ValueError, "crafts_by_goal"):
                await server.what_should_i_do_next(reserve_goal_ids=["bake"])
            self.assertEqual(server.list_goals()["goals"][0]["minutes"], 20)
            server.save_goal("garden", "Check orchard", priority=5, minutes=8)
            timed = {**choices, "visit_estimates": {"bake": 10}}
            ordinary = await server.what_should_i_do_next(**timed)
            self.assertEqual(ordinary["recorded_harvest"]["recipe_reserve"]["quantities"], {wheat: 1})
            breakfast = await server.what_should_i_do_next(**timed, first_goal_id="bake")
            self.assertEqual(breakfast["session_plan"]["ordered_goal_ids"], ["bake"])
            self.assertEqual(breakfast["recorded_harvest"]["recipe_reserve"]["quantities"], {wheat: 3})
            server.finish_goal("bake")
            with self.assertRaisesRegex(ValueError, "open goal"):
                await server.what_should_i_do_next(**choices, reserve_goal_ids=["bake"])
            with self.assertRaisesRegex(ValueError, "open goal"):
                await server.what_should_i_do_next(**choices)

    async def test_harvest_surplus_reserves_one_allocation_for_every_requested_recipe(self):
        wheat = "crop.1"
        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "requirements": [slot(slug, crafts * 2, wheat)]}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.recipes.plan", side_effect=recipe):
            server.record_bag_counts("42", "one", {wheat: 6})
            result = await server.plan_recorded_harvest_sale("42", "one", keep={wheat: 3},
                                                            crafts_by_recipe={"buns": 2, "stew": 1})
            self.assertEqual(result["status"], "all_reserved")
            self.assertEqual(result["recipe_reserve"]["quantities"], {wheat: 6})
            self.assertEqual(result["keep_breakdown"][wheat]["summary"],
                             "4 for buns · 2 for stew · Already covers your minimum of 3")
            self.assertEqual(result["stacks"][0]["available_to_sell"], 0)
            extra = await server.plan_recorded_harvest_sale("42", "one", keep={wheat: 6},
                                                           crafts_by_recipe={"buns": 1})
            self.assertEqual(extra["recipe_reserve"]["quantities"], {wheat: 2})
            self.assertEqual(extra["stacks"][0]["keep_quantity"], 6)
            with patch("petit_mcp.harvest.recorded_sale") as sale:
                short = await server.plan_recorded_harvest_sale("42", "one", crafts_by_recipe={"buns": 4})
                self.assertEqual(short["status"], "check_recipe_before_sale")
                self.assertEqual(short["crafting_plan"]["stock_comparison"]["status"], "need_more_ingredients")
                sale.assert_not_called()
            self.assertEqual(server.dated_ingredient_counts("42", "one")["counts"][0]["quantity"], 6)

    async def test_displayed_names_save_unique_stacks_and_keep_uncertain_counts_out_of_the_journal(self):
        names = [("Unkraut", 0), ("Wildgrass", 0), ("Bambus", 2), ("my nickname", 7),
                 ("Holz", 1), ("Wood", 2)]
        readings = [bag_names.StackReading(name=name, quantity=quantity) for name, quantity in names]
        rows = [{"id": "forage.1", "name": "Unkraut", "alt": "Wildgrass"},
                {"id": "item.2", "name": "Bambus"}, {"id": "furniture.3", "name": "Bambus"},
                {"id": "forage.4", "name": "Holz", "alt": "Wood"}]
        stamp = datetime.fromisoformat("2026-03-02T10:00:00+00:00")
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch.object(bag_names.catalogue, "fetch", return_value={"status": "ok", "data": rows}) as fetch:
            result = await server.record_named_bag_counts("42", "one", readings, stamp, "screenshot", "deu")
            fetch.assert_awaited_once_with("/search-index", lang="deu")
            self.assertEqual(result["journal"]["recorded"], ["forage.1"])
            self.assertEqual({row["reason"] for row in result["unresolved"]},
                             {"ambiguous", "no_exact_match", "conflicting_quantities"})
            saved, = server.dated_ingredient_counts("42", "one")["counts"]
            self.assertEqual((saved["quantity"], saved["source"]), (0, "screenshot"))
            self.assertEqual(server.dated_ingredient_counts("42", "two")["counts"], [])

    async def test_reference_failure_preserves_bag_and_capture_time_is_checked_before_lookup(self):
        readings = [bag_names.StackReading(name="Wildgrass", quantity=1)]
        with patch.object(server, "journal") as journal, patch.object(bag_names.catalogue, "fetch",
                return_value={"status": "rate_limited", "retry_after": "15"}) as fetch:
            with self.assertRaisesRegex(ValueError, "capture time"):
                await server.record_named_bag_counts("42", "one", readings, source="screenshot")
            fetch.assert_not_awaited()
            result = await server.record_named_bag_counts("42", "one", readings)
            self.assertEqual(result["status"], "rate_limited")
            journal.assert_not_called()

    def test_screenshot_needs_capture_time_and_cannot_revert_an_explicit_correction(self):
        first = datetime.fromisoformat("2026-03-02T10:00:00+00:00")
        role = ("42", "one")
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}):
            with self.assertRaisesRegex(ValueError, "capture time"):
                server.record_bag_counts(*role, {"fruit.1": 8}, source="screenshot")
            for attempt in range(2):
                result = server.record_bag_counts(*role, {"fruit.1": 8, "fruit.2": 0}, first, "screenshot")
                self.assertEqual(result["recorded"], ["fruit.1", "fruit.2"])
            server.record_ingredient_count(*role, "fruit.1", 3, first)
            replay = server.record_bag_counts(*role, {"fruit.1": 8, "fruit.2": 9}, first, "screenshot")
            self.assertEqual(replay["same_time_counts_preserved"], ["fruit.1", "fruit.2"])
            older = server.record_bag_counts(*role, {"fruit.1": 1}, first.replace(day=1), "screenshot")
            self.assertEqual(older["newer_counts_preserved"], ["fruit.1"])
            saved = server.dated_ingredient_counts(*role)["counts"]
            self.assertEqual([(r["quantity"], r["source"]) for r in saved], [(3, "player_report"), (0, "screenshot")])
            # The shipped Windows reader writes directly to the original five-column table.
            with Journal(Path(temp) / "companion.sqlite3").open() as db:
                db.execute("UPDATE ingredient_counts SET quantity=7 WHERE item_id='fruit.2'")
            self.assertEqual(server.dated_ingredient_counts(*role)["counts"][1]["source"], "player_report")

    def test_exact_bag_check_reports_missing_items_zero_and_later_gifts(self):
        role = {"uid": "42", "server": "garden"}
        count_at = datetime.fromisoformat("2026-03-02T10:00:00+00:00")
        gift_at = count_at.replace(hour=11)
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}):
            server.record_bag_counts(**role, counts={"fruit.1": 3, "fruit.2": 0, "fruit.3": 9},
                                     observed_at=count_at, source="screenshot")
            server.record_neighbor_visit(**role, name="Orchard friend", visited_at=gift_at, gift="fruit.1")
            server.record_neighbor_visit(uid="42", server="hill", name="Orchard friend", visited_at=gift_at, gift="fruit.3")
            checked = server.dated_ingredient_counts(**role, item_ids=["fruit.1", "fruit.2", "fruit.4"])
            self.assertEqual(checked["role"], role)
            self.assertEqual(checked["unrecorded_item_ids"], ["fruit.4"])
            self.assertEqual(checked["other_counted_items"], 1)
            fruit, zero = checked["counts"]
            self.assertEqual((fruit["item_id"], fruit["quantity"], fruit["source"]), ("fruit.1", 3, "screenshot"))
            self.assertEqual(datetime.fromisoformat(fruit["recount"]["gifted_at"]), gift_at)
            self.assertEqual((zero["item_id"], zero["quantity"]), ("fruit.2", 0))
            self.assertNotIn("recount", zero)
            full = server.dated_ingredient_counts(**role)
            self.assertNotIn("unrecorded_item_ids", full)
            self.assertNotIn("recount", full["counts"][-1])

    async def test_dish_choices_use_journal_state_level_station_and_report_missing_level(self):
        def row(n, level, station="Cooking Pot"):
            return {"dish": [{"ref": f"recipe.{n}", "name": {"eng": f"Dish {n}"}}],
                    "chef": level, "cookware": {"eng": station, "deu": "Topf" if station == "Cooking Pot" else "Ofen"}}
        rows = [row(1, 1), row(2, 1), row(3, 2), row(4, 3), row(5, 1, "Oven"), row(6, None)]
        rows[1]["category"] = {"eng": "Signature"}
        rows[2].update(category={"eng": "Simple", "deu": "Einfach"}, type={"eng": "Soup"}, strength=30)
        rows[5]["category"] = {"eng": "Simple"}
        calls = []
        async def catalogue_read(path, **params):
            calls.append((path, params))
            if path == "/datasets/cooking":
                return {"status": "ok", "source": "fixture", "data": {"sections": [{"id": "dishes", "rows": rows}]}}
            return {"status": "ok", "data": [{"id": "recipe.3", "slug": "dish-three"}]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=catalogue_read):
            server.record_collection_entry("42", "one", "recipe.1", "My known dish", "discovered")
            server.record_collection_entry("42", "one", "recipe.3", "My wanted dish", "wanted", note="private note")
            server.record_collection_entry("42", "two", "recipe.2", "Other planet", "discovered")
            result = await server.plan_dish_discoveries("42", "one", 2, "cooking pot", "deu", limit=2)
            self.assertEqual([r["recipe_id"] for r in result["dishes"]], ["recipe.3", "recipe.2"])
            self.assertEqual(result["dishes"][0]["journal_state"], "wanted")
            self.assertEqual(result["dishes"][0]["slug"], "dish-three")
            self.assertEqual(result["dishes"][0]["category"], "Einfach")
            self.assertEqual(result["dishes"][0]["dish_type"], "Soup")
            self.assertEqual(result["dishes"][0]["strength"], 30)
            self.assertEqual(result["dishes"][1]["journal_state"], "unrecorded")
            self.assertEqual(result["dishes"][1]["category"], "Signature")
            self.assertIsNone(result["dishes"][1]["strength"])
            self.assertEqual(result["matching_or_unconfirmed"], 3)
            self.assertEqual(calls, [("/datasets/cooking", {"langs": "deu,eng"}),
                                     ("/entities", {"ids": "recipe.1,recipe.2,recipe.3,recipe.4,recipe.5,recipe.6", "langs": "deu"})])
            page = await server.plan_dish_discoveries("42", "one", 2, "Topf", "deu", offset=result["next_offset"])
            self.assertEqual(page["dishes"][0]["unconfirmed_conditions"], ["chef_level"])
            self.assertIsNone(page["next_offset"])
            first = await server.plan_dish_discoveries("42", "one", 2, "Topf", "deu", limit=1, category="Simple")
            self.assertEqual((first["menu"]["category"], first["matching_or_unconfirmed"]), ("Simple", 2))
            self.assertEqual(first["dishes"][0]["category"], "Einfach")
            second = await server.plan_dish_discoveries("42", "one", 2, "Topf", "deu", limit=1,
                                                       offset=first["next_offset"], category="Simple")
            self.assertEqual([dish["recipe_id"] for dish in second["dishes"]], ["recipe.6"])
            self.assertIsNone(second["next_offset"])
            soups = await server.plan_dish_discoveries("42", "one", 2, "Topf", "deu", dish_type="Soup")
            self.assertEqual(([dish["recipe_id"] for dish in soups["dishes"]], soups["menu"]["dish_type"]), (["recipe.3"], "Soup"))
            bag = await server.find_dishes_from_my_bag("42", "one", category="Signature")
            self.assertEqual((bag["status"], bag["menu"]["category"]), ("needs_bag_counts", "Signature"))
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "20"}):
            answer = await server.recipes.discoveries({}, 2, None, "eng", 8, 0)
            self.assertEqual(answer["retry_after"], "20")

    async def test_crafting_session_shares_one_bag_across_dishes(self):
        recipes = {
            "fruit-pie": {"status": "ok", "requirements": [slot("Fruit", 2, "fruit.red", "fruit.blue")]},
            "red-jam": {"status": "ok", "requirements": [slot("Red fruit", 2, "fruit.red")]},
        }
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}):
            server.record_ingredient_count("42", "one", "fruit.red", 2)
            server.record_ingredient_count("42", "one", "fruit.blue", 1)
            server.record_ingredient_count("42", "two", "fruit.blue", 10)
            with patch("petit_mcp.recipes.plan", side_effect=lambda slug, crafts, lang, **_: recipes[slug]):
                answer = await server.plan_crafting_session("42", "one", {"fruit-pie": 1, "red-jam": 1})
            self.assertEqual(answer["stock_comparison"]["status"], "need_more_ingredients")
            rows = [recipe["requirements"][0]["stock"] for recipe in answer["recipes"]]
            self.assertEqual(sum(row["unfilled"] for row in rows), 1)
            self.assertEqual(sum(row["use"].get("fruit.red", 0) for row in rows), 2)
            self.assertEqual([r["quantity"] for r in server.dated_ingredient_counts("42", "one")["counts"]], [1, 2])

    async def test_try_one_smaller_batch_and_keep_the_rest_of_the_picnic(self):
        from petit_mcp.play import crafting_lines
        from petit_mcp.recipes import plan_session
        from petit_mcp.visits import GiftReports

        def recipe(slug, crafts, language, *, listed=None):
            fruit = slot("Fruit", 2 * crafts, "fruit.red", "fruit.blue")
            jam = slot("Red fruit", crafts, "fruit.red")
            return {"status": "ok", "name": slug.title(), "crafts": crafts,
                    "requirements": [fruit if slug == "pies" else jam]}

        counts = [{"item_id": "fruit." + color, "quantity": 4, "observed_at": "2026-03-01T10:00:00Z"}
                  for color in ("red", "blue")]
        orders = {"pies": 3, "jam": 3}
        with patch("petit_mcp.recipes.plan", side_effect=recipe):
            result = await plan_session(orders, "eng", "42", "one", counts)
            stock = result["stock_comparison"]
            self.assertEqual(stock["status"], "need_more_ingredients")
            self.assertEqual([(o["slug"], o["crafts"]) for o in stock["smaller_batches"]],
                             [("pies", 2), ("jam", 2)])
            self.assertIn("Try 2 × Pies instead of 3. Keep the other quantities.", "\n".join(crafting_lines(result)))
            self.assertEqual([dish["crafts"] for dish in result["recipes"]], [3, 3])
            # With a gift reserved, only pies can shrink. Jam still needs three red fruit.
            reserved = await plan_session(orders, "eng", "42", "one", counts, set_aside={"fruit.blue": 2})
            option, = reserved["stock_comparison"]["smaller_batches"]
            self.assertEqual((option["slug"], option["crafts"]), ("pies", 1))
            fit = await plan_session({"pies": 1, "jam": 3}, "eng", "42", "one", counts, set_aside={"fruit.blue": 2})
            self.assertEqual(fit["stock_comparison"]["status"], "covered_by_recorded_counts")
            self.assertNotIn("smaller_batches", fit["stock_comparison"])
            reports = GiftReports({"fruit.blue": datetime.fromisoformat("2026-03-01T11:00:00Z")})
            stale = await plan_session(orders, "eng", "42", "one", counts, reports=reports)
            self.assertNotIn("smaller_batches", stale["stock_comparison"])
            self.assertIn("recount_before_cooking", stale["stock_comparison"])

    async def test_crafting_session_retains_incomplete_and_failed_recipe_coverage(self):
        from petit_mcp.harvest import recipe_check
        from petit_mcp.recipes import plan_session

        one = {"status": "ok", "requirements": [slot("Wood", 1, "wood.1")]}
        with patch("petit_mcp.recipes.plan", side_effect=[one, {"status": "ok", "requirements": []}]):
            answer = await plan_session({"table": 1, "unknown": 1}, "eng", "42", "one", [])
            self.assertEqual(answer["stock_comparison"]["status"], "incomplete_recipe")
            self.assertIn("Wood for table", recipe_check(answer)[0])
            self.assertIn("unknown recipe in game", recipe_check({**answer, "recipes": answer["recipes"][1:]})[0])
        with patch("petit_mcp.recipes.plan", side_effect=[one, {"status": "rate_limited", "retry_after": "60"}]):
            answer = await plan_session({"table": 1, "chair": 1}, "eng", "42", "one", [])
            self.assertEqual((answer["failed_recipe"], answer["retry_after"]), ("chair", "60"))
            self.assertNotIn("stock_comparison", answer)
            self.assertIn("chair before selling", recipe_check(answer)[0])

    def test_substitute_in_an_earlier_slot_to_leave_a_specific_item_for_the_next(self):
        slots = [slot("Fruit", 2, "fruit.red", "fruit.blue"), slot("Red fruit", 2, "fruit.red")]
        plan = compare_stock(slots, {"fruit.red": 2, "fruit.blue": 2})
        self.assertEqual(plan["status"], "covered_by_recorded_counts")
        self.assertEqual([s["use"] for s in plan["slots"]], [{"fruit.blue": 2}, {"fruit.red": 2}])
        short = compare_stock(slots, {"fruit.red": 2, "fruit.blue": 0})
        self.assertEqual(short["status"], "need_more_ingredients")
        self.assertEqual(sum(s["unfilled"] for s in short["slots"]), 2)

    async def test_unrecorded_substitute_can_release_a_stack_for_a_second_dish(self):
        from petit_mcp.harvest import recipe_check
        from petit_mcp.recipes import plan_session

        fruit = slot("Fruit", 1, "fruit.1", "fruit.2")
        pear = slot("Pear", 1, "fruit.1")
        for row in (fruit, pear):
            for item, name in zip(row["alternatives"], ("Pear", "Apple")):
                item["name"] = name
        recipes = [{"status": "ok", "requirements": [row]} for row in (fruit, pear)]
        counts = [{"item_id": "fruit.1", "quantity": 1, "observed_at": "2026-03-01T10:00:00Z"}]
        with patch("petit_mcp.recipes.plan", side_effect=recipes):
            answer = await plan_session({"salad": 1, "tart": 1}, "eng", "42", "one", counts)
        self.assertEqual(answer["stock_comparison"]["allocated_counts"], {"fruit.1": 1})
        hint = answer["recipes"][1]["requirements"][0]["stock"]["swap_to_check"]
        self.assertEqual(hint["item_id"], "fruit.2")
        self.assertEqual(hint["instruction"], "Look for 1 × Apple. If available, use Apple for Fruit to free Pear.")
        self.assertEqual(recipe_check(answer), (hint["instruction"], "That could free 1 × Pear for tart. Check grades before selling."))
        confirmed = compare_stock([fruit, pear], {"fruit.1": 1, "fruit.2": 1})
        self.assertEqual(confirmed["status"], "covered_by_recorded_counts")

    def test_only_reachable_alternatives_can_change_a_shared_shortage(self):
        rows = [slot("Fruit", 2, "apple", "berry"), slot("Juice", 2, "pear", "apple"), slot("Pear", 2, "pear"),
                slot("Garnish", 1, "mint", "basil")]
        counted = {"pear": 2, "apple": 2, "mint": 1}
        result = compare_stock(rows, counted)
        hint = result["slots"][2]["swap_to_check"]
        self.assertEqual(hint["quantity"], 2)
        self.assertIn("use berry for Fruit to free apple, then use apple for Juice to free pear", hint["instruction"])
        zero = compare_stock(rows, {**counted, "berry": 0})
        self.assertEqual(zero["status"], "need_more_ingredients")
        self.assertFalse(any("swap_to_check" in row for row in zero["slots"]))

    def test_absence_partial_catalogue_and_reported_zero(self):
        slots = [slot("Carrot", 3, "crop.carrot", "crop.plump")]
        partial = compare_stock(slots, {"crop.carrot": 1})
        self.assertEqual(partial["status"], "check_unrecorded_counts")
        self.assertEqual(partial["slots"][0]["unrecorded_options"], ["crop.plump"])
        self.assertIsNone(partial["slots"][0]["minimum_short_from_recorded_counts"])
        zero = compare_stock(slots, {"crop.carrot": 1, "crop.plump": 0})
        self.assertEqual(zero["slots"][0]["minimum_short_from_recorded_counts"], 2)
        slots[0]["options_partial"] = True
        self.assertEqual(compare_stock(slots, {"crop.carrot": 1, "crop.plump": 0})["status"], "check_unrecorded_counts")
        self.assertEqual(compare_stock(slots + [slot("Wood", 5, "wood.1")], {"wood.1": 2})["status"], "need_more_ingredients")
        self.assertEqual(compare_stock([], {})["status"], "incomplete_recipe")
        self.assertEqual(compare_stock([slot("Wood", None, "wood.1")], {"wood.1": 7})["status"], "incomplete_recipe")

    async def test_only_the_selected_planets_dated_counts_are_used(self):
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}):
            stamp = datetime.fromisoformat("2026-03-04T10:00:00+00:00")
            server.record_ingredient_count("42", "one", "wood.1", 2, stamp)
            server.record_ingredient_count("42", "two", "wood.1", 5, stamp)
            server.record_ingredient_count("42", "one", "shell.1", 17, stamp)
            stale = server.record_ingredient_count("42", "one", "wood.1", 7, stamp.replace(day=3))
            self.assertEqual(stale["status"], "newer_count_preserved")
            batch = {"wood.1": 7, "crop.1": 0}
            receipt = server.record_bag_counts("42", "one", batch, stamp.replace(day=3))
            self.assertEqual(receipt["recorded"], ["crop.1"])
            self.assertEqual(receipt["newer_counts_preserved"], ["wood.1"])
            self.assertEqual(server.record_bag_counts("42", "one", batch, stamp.replace(day=3)), receipt)
            self.assertEqual({row["item_id"]: row["quantity"] for row in server.dated_ingredient_counts("42", "one")["counts"]},
                             {"wood.1": 2, "shell.1": 17, "crop.1": 0})
            recipe = {"status": "ok", "requirements": [slot("Wood", 5, "wood.1")]}
            with patch("petit_mcp.recipes.plan", return_value=recipe):
                result = await server.plan_recipe_from_journal("test-table", uid="42", server="one")
            comparison = result["stock_comparison"]
            self.assertEqual(comparison["slots"][0]["unfilled"], 3)
            self.assertEqual(comparison["batch_capacity"]["crafts_from_counted_stacks"], 0)
            self.assertEqual([r["item_id"] for r in comparison["records_used"]], ["wood.1"])
            self.assertIn("observed_at", comparison["records_used"][0])
            self.assertTrue(server.forget_ingredient_count("42", "one", "wood.1")["removed"])
            self.assertEqual(Journal(Path(temp) / "companion.sqlite3").ingredient_counts("42", "two")[0]["quantity"], 5)
