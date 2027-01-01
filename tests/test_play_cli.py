"""Use the player's account-free terminal commands against an isolated journal."""

from contextlib import redirect_stderr, redirect_stdout
from datetime import UTC, datetime, timedelta
from io import StringIO
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, patch
from uuid import uuid4

from petit_mcp import cooking_progress, neighbor_reports, play, recipe_book, snowfall
from petit_mcp.bag_names import SaidCounts
from petit_mcp.journal import Journal
from petit_mcp.server import record_collection_entry, record_neighbor_visit, watch_crop_price
from test_neighbors import CookedGiftBudgetCatalogue


class TerminalPlan(unittest.TestCase):
    def setUp(self):
        state = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, {"PETIT_STATE_DIR": state}))
        # Kitchen plans name stacks from the public tables. Keep that offline unless a test serves them.
        self.enterContext(patch("petit_mcp.bag_names.labelled", AsyncMock(side_effect=lambda records, language: (records, None))))

    def run_plan(self, *args):
        with redirect_stdout(StringIO()) as output:
            play.main(args)
        return output.getvalue()

    def test_failed_market_read_explains_reconnection_until_the_next_success(self):
        book = Journal(Path(os.environ["PETIT_STATE_DIR"]) / "companion.sqlite3")
        book.finish_refresh("market", "sign_in_required")
        result = self.run_plan()
        self.assertIn("Market refresh failed", result)
        self.assertIn("Starmigo", result)
        book.finish_refresh("market", "refreshed")
        self.assertNotIn("Market refresh failed", self.run_plan())

    def test_sample_plan_plays_a_whole_visit_and_leaves_the_player_journal_alone(self):
        self.run_plan("goal", "set", "orchard", "Keep this real goal")
        original = Path(os.environ["PETIT_STATE_DIR"])
        commands = ["skip", "back 1", "18", "finish", "undo", "changes", "round", "visited 1",
                    "prices", "try Wheat 20", "", ""]
        with patch("builtins.input", side_effect=commands):
            output = self.run_plan("--state-dir", str(original), "--sample", "--interactive")
        for expected in ["Sample planet", "1. Water the orchard", "1. Make a cake", "Unallocated: 7 minutes",
                         "Your session: 8 minutes.", "Reopened Water the orchard.", "Try the pond near home.",
                         "Newly listed: Dawn", "Recorded a visit to Cove", "Recorded this round: Cove",
                         "Visit code: Sample Garden", "Backup: Sample Hill"]:
            self.assertIn(expected, output)
        self.assertNotIn("Keep this real goal", output)
        self.assertEqual(self.run_plan("--sample", "--minutes", "8").count("1. Make a cake"), 1)
        self.assertIn("Look for Cove", self.run_plan("--sample"))
        self.assertEqual(Path(os.environ["PETIT_STATE_DIR"]), original)
        self.assertEqual(play.journal().planning_roles(), [])
        self.assertEqual([goal["title"] for goal in play.journal().list_goals()], ["Keep this real goal"])

    def test_interrupted_practice_closes_the_temporary_journal(self):
        original = os.environ["PETIT_STATE_DIR"]
        reached = []

        def interrupt(_):
            reached.append(play.journal().path)
            self.assertTrue(reached[0].is_file())
            raise KeyboardInterrupt

        with patch("builtins.input", side_effect=interrupt), self.assertRaises(KeyboardInterrupt):
            self.run_plan("--sample", "--interactive")
        self.assertEqual(os.environ["PETIT_STATE_DIR"], original)
        self.assertFalse(reached[0].parent.exists())
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("--sample", "goal", "set", "bad", "Wrong journal")
        self.assertEqual(play.journal().list_goals(), [])

    def test_empty_visit_offers_board_matching_without_assuming_open_tasks(self):
        with patch("builtins.input", return_value=""), patch("petit_mcp.catalogue.fetch") as fetch:
            output = self.run_plan("--interactive")
        fetch.assert_not_called()
        self.assertIn("one activity on two task boards", output)
        self.assertIn("Type 'tasks shared'", output)

    def test_saved_web_status_does_not_decide_the_next_monthly_reward(self):
        Journal(Path(os.environ["PETIT_STATE_DIR"]) / "companion.sqlite3").finish_refresh("web_check_in", "sign_in_required")
        calendar = [{"name": "Pear", "cnt": 3}, {"name": "Tea", "cnt": 1}]
        public = SimpleNamespace(request_daily_reward=AsyncMock(return_value={"month": 4, "awards": calendar}))
        old = {"observed_at": "2026-03-01T10:00:00Z", "days_claimed": 2, "checked_in": True}
        with patch("builtins.input", side_effect=["checkin", "checkin -1", "checkin 1", ""]), \
                patch("petit_mcp.server.saved_check_in", return_value=old), \
                patch("petit_mcp.server.account.connected_client", return_value=None), \
                patch("petit_mcp.checkin.genshin.Client", return_value=public):
            output = self.run_plan("--interactive")
        self.assertIn("Last saved at", output)
        self.assertIn("2 claimed then", output)
        self.assertIn("Web check-in refresh failed. Sign back in to HoYoLAB", output)
        self.assertIn("Claim 1 | 3 x Pear", output)
        self.assertIn("Next in sequence from your count | Claim 2 | 1 x Tea", output)
        self.assertNotIn("covers the full reward sequence", output)
        self.assertNotIn("Checked in today", output)
        self.assertEqual(public.request_daily_reward.await_count, 2)

    def test_seed_trip_uses_one_wallet_and_shows_only_confirmed_board_stops(self):
        role = ["--uid", "42", "--server", "one"]
        self.run_plan(*role, "bag", "record", "--id", "currency.200002", "4")
        wheat = {"id": 41, "name": "Wheat Seeds"}
        table = [{"crop": {"eng": "Wheat"}, "seed": [{"name": {"eng": "Wheat Seeds"}}],
                  "seed_price": 2, "limit": 2}]
        shop = {"status": "ok", "observed_at": "2026-03-01T10:00:00Z", "facts": {"seeds": [wheat]}}
        board = {"observed_at": "2026-03-02T10:00:00Z", "facts": {"entries": [
            {**wheat, "stale_period": False, "visit_code": "Garden"},
            {**wheat, "stale_period": True, "visit_code": "Old Hill"}]}}
        commands = ["seeds wheat", "seeds wheat 3, other 1", "seeds 10 / wheat seeds 3",
                    "seeds wheat 3, wheat seeds 2", "seeds wheat 2", ""]
        with patch("builtins.input", side_effect=commands), \
                patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": board if kind == "seed_list" else shop), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {
                    "status": "ok", "data": {
                        "/datasets/crop-grades": {"sections": [{"id": "crops", "rows": table}]},
                        "/datasets/shops": {"sections": [{"id": "seed-shelf", "rows": [
                            {"item": [{"ref": "seed.wheat", "name": {"eng": "Wheat Seeds"}}],
                             "price": 2, "currency": {"eng": "Dough"}}]}]},
                    }[path]}):
            output = self.run_plan(*role, "--interactive")
            with patch("builtins.input", side_effect=["seeds wheat 2", ""]), patch(
                    "petit_mcp.server.datetime", wraps=datetime) as planner_time:
                planner_time.now.return_value = datetime.fromisoformat("2026-03-01T10:00:00Z")
                early = self.run_plan(*role, "--interactive")
            self.assertIn("Dough count is dated after this plan", early)
            self.assertNotIn("Budget: 4 Dough", early)
        self.assertIn("Try 'seeds wheat 3", output)
        self.assertIn("Known subtotal: 6 Dough", output)
        self.assertIn("Short by at least 2 Dough", output)
        self.assertIn("2 x wheat seeds | 4 Dough total | 6 left", output)
        self.assertIn("exceeds listed limit 2 | seen at home", output)
        self.assertIn("Garden | wheat", output)
        self.assertIn("Check home first | wheat", output)
        self.assertIn("Not in the public crop list: other. Check the name.", output)
        self.assertNotIn("Still to locate | other", output)
        self.assertNotIn("Visit 1 | Garden", output)
        self.assertNotIn("Old Hill", output)
        self.assertIn("Combine seed and crop names", output)
        self.assertIn("Estimated remainder: 4 Dough", output)
        self.assertIn("Estimated remainder: 0 Dough", output)
        self.assertEqual(output.count("Budget: 4 Dough"), 2)

    def test_seed_trip_uses_the_current_sale_until_its_price_window_closes(self):
        shop = {"status": "ok", "visit": "fixture", "observed_at": "2026-03-01T10:00:00Z", "crop_period_expired": False,
                "facts": {"crop_refresh_end_unix": 4102444800, "crops": [{"id": 1, "name": "Wheat", "unit_price": 5}]}}
        board = {"visit": "fixture", "observed_at": shop["observed_at"], "facts": {"entries": [
            {"id": 1, "name": "Wheat", "unit_price": 9, "stale_period": False, "visit_code": "Garden"}]}}
        markets = {"shop": shop, "crop_list": board, "seed_list": {}}
        table = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Rice"}, "seed_price": 4}]}]}
        commands = ["seeds 2 / rice 3", "seeds 2 / rice 4", "seeds 0 / rice 5", "seeds 0 / rice 1", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.play.time") as clock, \
                patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": markets[kind]), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"data": table, "status": "ok"}):
            clock.time.side_effect = [4102444799, 4102444799, 4102444799, 4102444800]
            output = self.run_plan("--sell", "Wheat", "2", "--interactive")
        self.assertIn("2 x Wheat at home could cover the gap (10 Dough, 0 left after seeds)", output)
        self.assertIn("2 x Wheat at Garden could cover the gap (18 Dough, 4 left after seeds)", output)
        self.assertIn("Even with 18 Dough from priced stacks, still short by 2 Dough.", output)
        self.assertIn("Refresh the market and replan", output)
        self.assertEqual(output.count("could cover the gap"), 2)

    def test_seed_trip_prices_the_gap_before_selecting_a_buyer(self):
        shop = {"status": "ok", "visit": "one", "observed_at": "2026-03-01T10:00:00Z", "crop_period_expired": False,
                "facts": {"crop_refresh_end_unix": 4102444800, "crops": [
                    {"id": 1, "name": "Wheat", "unit_price": 5}, {"id": 2, "name": "Corn", "unit_price": 3}]}}
        board = {"visit": "one", "observed_at": shop["observed_at"], "facts": {"entries": [
            {"id": 1, "name": "Wheat", "unit_price": 9, "stale_period": False, "visit_code": "Garden"},
            {"id": 2, "name": "Corn", "unit_price": 7, "stale_period": False, "visit_code": "Hill"}]}}
        markets = {"shop": shop, "crop_list": board, "seed_list": {}}
        table = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Rice"}, "seed_price": 4, "limit": 11}]}]}

        def commands():
            yield "harvest Wheat 2, Corn 6, Unknown 1"
            yield "seeds 0 / rice 12"
            yield "seeds 0 / rice 4"
            yield "seeds 0 / rice 11"
            board["observed_at"] = "2026-03-01T10:30:00Z"
            yield "seeds 0 / rice 4"
            yield ""

        with patch("builtins.input", side_effect=commands()), \
                patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": markets[kind]), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"data": table, "status": "ok"}):
            output = self.run_plan("--interactive")
        self.assertIn("2 x Wheat at Garden could cover the gap (18 Dough, 2 left after seeds)", output)
        self.assertIn("6 x Corn at Hill + 1 x Wheat at home could cover the gap (47 Dough, 3 left after seeds)", output)
        self.assertIn("Market readings changed", output)
        self.assertIn("adjust quantities before planning a sale", output)
        self.assertEqual(output.count("could cover the gap"), 2)

    def test_kitchen_uses_one_dated_bag_and_keeps_cooking_filters_between_pages(self):
        self.run_plan("--uid", "42", "--server", "other", "bag", "record", "--id", "crop.1", "25")
        role = ["--uid", "42", "--server", "one"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "0")
        rows = [{"chef": 1, "cookware": "Cooking Pot", "dish": [{"ref": f"recipe.{i}", "name": f"Soup {i}"}]}
                for i in range(1, 8)]
        rows.append({"chef": 2, "cookware": "Cooking Pot", "dish": [{"ref": "recipe.9", "name": "Too advanced"}]})
        rows.append({"chef": 1, "cookware": "Oven", "dish": [{"ref": "recipe.8", "name": "Wrong cookware"}]})
        items = {f"recipe.{i}": {"slug": f"soup-{i}", "name": f"Soup {i}"} for i in range(1, 10)}

        def public(path, **params):
            if path == "/datasets/cooking":
                return {"status": "ok", "data": {"sections": [{"id": "dishes", "rows": rows}]}}
            return {"status": "ok", "data": [{"id": "crop.1", "kind": "crop", "name": "Sweet Pear"}]}

        def recipe(slug, crafts, language, *, dish_only=False, listed=None):
            recipe_id = slug.replace("soup-", "recipe.")
            if slug == "soup-3":
                return {"status": "ok", "recipe_id": recipe_id, "name": slug, "requirements": [
                    {"label": "Fruit", "quantity": 1, "alternatives": [{"id": "crop.2"}]} for _ in range(2)]}
            return {"status": "ok", "recipe_id": recipe_id, "name": slug, "requirements": [
                {"label": "Pear", "quantity": 6 if slug == "soup-1" else 2,
                 "alternatives": [{"id": "crop.1", "name": "Sweet Pear"}]}]}

        commands = ["kitchen", "dishes", "count Sweet Pear 5", "bag", "dishes 1 Cooking Pot", "1",
                    "next", "1", "next", "id crop.1 0", "1", "dishes", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch", side_effect=public), \
                patch("petit_mcp.catalogue.describe_items", return_value=items), patch("petit_mcp.recipes.plan", side_effect=recipe):
            output = self.run_plan(*role, "--interactive", "--minutes", "12")
        self.assertIn("crop.1 | 5 | player_report", output)
        self.assertIn("1. Soup 2 | Chef 1 | Cooking Pot | Counted stacks cover one craft", output)
        self.assertIn("Pear: 1 still unfilled", output)
        self.assertIn("Fruit: 2 still unfilled across 2 slots", output)
        self.assertIn("1. Soup 7", output)
        self.assertNotIn("Too advanced", output)
        self.assertNotIn("Wrong cookware", output)
        self.assertEqual(output.count("2 complete crafts"), 2)
        self.assertEqual(output.count("Record a positive count"), 2)
        self.assertIn("No next page", output)
        self.assertIn("Choose a number from the current", output)
        self.assertIn("crop.1 | 0", self.run_plan(*role, "bag", "list"))
        self.assertIn("crop.1 | 25", self.run_plan("--server", "other", "bag", "list"))

    def test_kitchen_separates_a_label_from_a_recipe_that_lists_the_selected_grade(self):
        record_collection_entry("42", "one", "recipe.7", "Unrelated", "discovered", "dishes")

        def public(path, **params):
            if path == "/search-index":
                self.assertEqual(params, {"lang": "eng"})
                return {"status": "ok", "data": [{"kind": "forage", "id": "forage.5", "name": "Pear"}]}
            if path == "/forage":
                return {"status": "ok", "data": [{"id": "forage.5", "name": "Pear"}]}
            if path == "/datasets/cooking":
                return {"status": "ok", "data": {"sections": [{"id": "dishes", "rows": [
                    {"dish": [{"ref": "recipe.9", "name": "Tea"}, {"ref": "recipe.8", "name": "Tart"},
                              {"ref": "recipe.7", "name": "Unrelated"}]}]}]}}
            if path == "/recipe":
                return {"status": "ok", "data": [{"id": key, "slug": slug, "extra": [
                    {"label": "Ingredients", "value": "Pear"}]} for key, slug in [("recipe.9", "tea"), ("recipe.8", "tart")]]}
            self.assertIn(path, ["/recipe/tea", "/recipe/tart"])
            option = "forage.5" if path.endswith("tea") else "forage.6"
            recipe_id = "recipe.9" if path.endswith("tea") else "recipe.8"
            return {"status": "ok", "data": {"kind": "recipe", "id": recipe_id, "dish": {"slots": [
                {"label": "Pear", "qty": 1, "options": [{"fits": [{"id": option}]}]}]}}}

        commands = ["kitchen", "discover with Pear", "want 2", "id forage.5 1", "dishes with forage.5", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch", side_effect=public):
            output = self.run_plan("--uid", "42", "--server", "one", "--interactive")
        self.assertIn("Ingredient label only", output)
        self.assertIn("Marked Tea wanted.", output)
        self.assertIn("Listed ingredient option | Counted stacks cover one craft | wanted", output)
        self.assertIn("Ingredient unconfirmed", output)
        self.assertNotIn("Unrelated", output)
        self.assertEqual(play.journal().ingredient_counts("42", "one")[0]["quantity"], 1)

    def test_kitchen_discovery_uses_the_selected_recipe_without_bag_counts(self):
        record_collection_entry("42", "one", "recipe.9", "Tart 9", "wanted", "dishes", "Serve warm")
        record_collection_entry("42", "two", "recipe.9", "Tart 9", "wanted", "dishes", "Other planet")
        rows = [{"chef": 1, "cookware": "Oven", "dish": [{"ref": f"recipe.{i}", "name": f"Tart {i}"}]}
                for i in range(1, 10)]
        rows.append({"chef": 2, "cookware": "Oven", "dish": [{"ref": "recipe.10", "name": "Too advanced"}]})

        def public(path, **params):
            if path == "/datasets/cooking":
                return {"status": "ok", "data": {"sections": [{"id": "dishes", "rows": rows}]}}
            self.assertEqual(path, "/entities")
            return {"status": "ok", "data": []}

        commands = ["kitchen", "discover 1 Oven", "next", "want 1", "found 1", "discover 1 Oven",
                    "found 2", "discover 1 Oven", "", "collection", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch", side_effect=public):
            output = self.run_plan("--uid", "42", "--server", "one", "--interactive")
        self.assertIn("Marked Tart 8 wanted.", output)
        self.assertIn("Choose a number from the current", output)
        self.assertIn("Marked Tart 9 discovered.", output)
        self.assertNotIn("Too advanced", output)
        self.assertNotIn("Tart 9 | Chef", output.split("Marked Tart 9 discovered.")[1])
        self.assertIn("Serve warm", output)
        self.assertEqual(play.journal().recipe_collection_states("42", "one"),
                         {"recipe.8": "wanted", "recipe.9": "discovered"})
        self.assertEqual(play.journal().recipe_collection_states("42", "two"), {"recipe.9": "wanted"})
        self.assertEqual(play.journal().ingredient_counts("42", "one"), [])

    def test_kitchen_reserves_one_shared_bag_and_replans_after_corrections(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        page = {"status": "ok", "next_offset": None, "dishes": [
            {"name": "Pear Tart", "slug": "pear-tart", "chef_level": 1, "cookware": "Oven",
             "stock_status": "covered_by_recorded_counts"}]}

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": slug, "crafts": crafts, "requirements": [
                {"label": "Pear", "quantity": crafts * 2, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}

        names = {"status": "ok", "matched": {"Pear Pie": {"slug": "pear-pie"}}, "unresolved": []}

        async def dishes(**kwargs):
            return page

        commands = ["kitchen", "dishes", "pack 1 2", "pack Pear Pie 1", "pack 2 3", "",
                    "kitchen", "pack pear-tart 1", "keep crop.1 3", "keep crop.1 -1", "", "7",
                    "kitchen", "pack pear-pie 0", "keep crop.1 4", "", "kitchen", "sell off", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", side_effect=recipe), \
                patch("petit_mcp.catalogue.match_names", return_value=names), \
                patch("petit_mcp.play.find_dishes_from_my_bag", new=dishes):
            output = self.run_plan(*role, "--interactive")
        opening, short, covered, timed, retained, cleared = output.split("Your Petit Planet play plan")[1:]
        self.assertIn("Choose a number from the current", opening)
        self.assertIn("Pear: 2 still unfilled", short)
        self.assertNotIn("available |", short)
        for plan in (covered, timed):
            self.assertIn("4 x Pear [crop.1]", plan)
            self.assertIn("4 recorded, keep 4, 0 available", plan)
        self.assertIn("Your session: 7 minutes", timed)
        self.assertIn("2 x Pear [crop.1]", retained)
        self.assertIn("4 recorded, keep 4, 0 available", retained)
        self.assertNotIn("Recorded bag:", cleared)
        self.assertIn("crop.1 | 4", self.run_plan(*role, "bag", "list"))

    def test_saved_dishes_are_explicit_visit_choices_and_survive_unlinking(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        self.run_plan("goal", "set", "bake", "Make breakfast", "--estimate", "10",
                      "--craft", "pear-pie", "1", "--craft", "milk", "1", "--bookmark", "By the pond")
        self.assertIn("1 x milk", self.run_plan("goal", "list", "pear pond"))
        self.run_plan("goal", "edit", "bake", "--craft", "pear-pie", "2")
        self.assertNotIn("milk", self.run_plan("goal", "list", "pear"))
        recipe = {"status": "ok", "name": "Pear pie", "crafts": 2, "requirements": [
            {"label": "Pear", "quantity": 4, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}
        commands = ["kitchen", "link saved", "1", "", "kitchen", "link off", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", return_value=recipe):
            output = self.run_plan(*role, "--minutes", "15", "--interactive")
        initial, linked, unlinked = output.split("Your Petit Planet play plan")[1:]
        self.assertNotIn("Recorded bag:", initial)
        self.assertIn("In this visit | Make breakfast | 2 x pear-pie", linked)
        self.assertNotIn("Recorded bag:", unlinked)
        self.assertIn("2 x pear-pie", self.run_plan("goal", "list", "pear-pie"))
        with patch("builtins.input", side_effect=["kitchen", "link pear-pie 3", "1", "remember recipes", "1",
                                                  "link off", "", ""]):
            output = self.run_plan(*role, "--interactive")
        self.assertIn("Saved recipes for Make breakfast.", output)
        self.assertIn("3 x pear-pie", self.run_plan("goal", "list", "pear"))
        with patch("builtins.input", side_effect=["kitchen", "clear recipes", "1", "", ""]):
            self.run_plan(*role, "--interactive")
        self.assertNotIn("pear-pie", self.run_plan("goal", "list"))
        self.run_plan("goal", "edit", "bake", "--craft", "pear-pie", "1")
        self.run_plan("goal", "edit", "bake", "--clear-crafts")
        self.assertNotIn("pear-pie", self.run_plan("goal", "list"))
        self.assertIn("By the pond", self.run_plan("goal", "list"))

    def test_ingredient_options_belong_to_one_goal_and_changes_require_a_new_search(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "3")
        self.run_plan("goal", "set", "picnic", "Picnic", "--craft", "pie", "2")
        recipe = {"status": "ok", "name": "Pie", "requirements": [
            {"label": "Fruit", "quantity": 2, "alternatives": [
                {"id": "crop.1", "name": "Pear"}, {"id": "crop.2", "name": "Prize Pear"}]}]}
        commands = ["kitchen", "uses pear", "options 1", "clear recipes", "1", "check 1", "uses pear", "stops 1", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", return_value=recipe) as lookup:
            output = self.run_plan(*role, "--interactive")
        lookup.assert_awaited_once()
        self.assertEqual(lookup.await_args.args, ("pie", 1, "eng"))
        self.assertIn("1. Picnic · 2 × Pie · 4 × Fruit · 2 matching options", output)
        self.assertIn("Prize Pear [crop.2]", output)
        self.assertIn("That goal changed.", output)
        self.assertIn("Choose a goal number from your last 'uses' search.", output)
        self.assertNotIn("Full recorded bag", output)

    def test_check_saved_uses_one_bag_without_a_sale_or_visit_links(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "3")
        self.run_plan("goal", "set", "picnic", "Picnic by the pond", "--craft", "pie", "1", "--craft", "jam", "2")
        pear = {"id": "crop.1", "name": "Pear"}

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": slug.title(), "crafts": crafts, "requirements": [
                {"label": "Pear", "quantity": crafts * 2, "alternatives": [pear]}]}

        fruit = {**pear, "extra": [{"label": "Picked from", "value": "Pear tree"}]}
        commands = ["kitchen", "uses pear", "uses crop.1", "check 1", "stops saved", "1", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", side_effect=recipe), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [fruit]}) as places:
            output = self.run_plan(*role, "--interactive")
        places.assert_awaited_once()
        self.assertEqual(output.count("Your Petit Planet play plan"), 1)
        self.assertNotIn("Recorded bag:", output)
        self.assertEqual(output.count("Picnic by the pond | Full recorded bag"), 2)
        self.assertEqual(output.count("Picnic by the pond · 2 × Jam · 4 × Pear"), 2)
        self.assertEqual(output.count("Picnic by the pond · 1 × Pie · 2 × Pear"), 2)
        self.assertNotIn("2. Picnic by the pond", output)
        self.assertIn("2 x Jam", output)
        self.assertIn("1 x Pie", output)
        self.assertIn("4 x Pear", output)
        self.assertIn("| counted ", output)
        gaps = [int(line.split("Pear: ")[1].split()[0]) for line in output.splitlines()
                if "Pear: " in line and "still unfilled" in line]
        self.assertEqual(sum(gaps), 6)  # Three pears short on each of the two independent checks.
        self.assertEqual(output.count("Picked from Pear tree"), 1)
        self.assertIn("crop.1 | 3", self.run_plan(*role, "bag", "list"))

    def test_check_matches_combines_recipe_counts_across_goals(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        self.run_plan("goal", "set", "trip", "Field trip", "--craft", "pie", "2")
        self.run_plan("goal", "set", "park", "Picnic", "--craft", "pie", "1")

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": "Pie", "requirements": [
                {"label": "Pear", "quantity": crafts * 2, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}

        commands = ["kitchen", "uses pear", "check matches", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", side_effect=recipe):
            output = self.run_plan(*role, "--interactive")
        self.assertIn("Full recorded bag for these 2 goals together", output)
        self.assertIn("3 x Pie", output)
        self.assertIn("2 still unfilled", output)
        self.assertEqual(output.count("Your Petit Planet play plan"), 1)

    def test_smaller_batch_reprices_one_held_goal_without_rewriting_the_goal(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        self.run_plan("goal", "set", "bake", "Make breakfast", "--estimate", "10", "--craft", "pie", "3")

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": "Pie", "requirements": [
                {"label": "Pear", "quantity": crafts * 2, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}

        commands = ["skip keep", "batch 0", "batch 1", "back 1", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", side_effect=recipe), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "unavailable"}):
            output = self.run_plan(*role, "--minutes", "15", "--interactive")
        _, short, smaller, back = output.split("Your Petit Planet play plan")[1:]
        self.assertIn("batch 1 | Make breakfast · Pie from 3 to 2", short)
        self.assertIn("Use the number shown after 'batch'", short)
        self.assertIn("Outside this visit | Keep even if skipped | Make breakfast | 2 x pie", smaller)
        self.assertIn("4 x Pear [crop.1]", smaller)
        self.assertIn("In this visit | Keep even if skipped | Make breakfast | 2 x pie", back)
        self.assertIn("3 x pie", self.run_plan("goal", "list"))
        self.assertIn("crop.1 | 4", self.run_plan(*role, "bag", "list"))

    def test_pause_releases_a_linked_recipe_and_unpause_recovers_the_goal_without_spending_time(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        self.run_plan("goal", "set", "bake", "Make breakfast", "--estimate", "10", "--craft", "pie", "2")
        commands = ["skip keep", "pause breakfast", "", "pause breakfast", "1", "find pie", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", return_value={
                "status": "ok", "name": "pie", "crafts": 2, "requirements": [
                    {"label": "Pear", "quantity": 4, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}):
            output = self.run_plan(*role, "--minutes", "15", "--interactive")
        self.assertIn("Keep even if skipped | Make breakfast", output)
        after = output.split("Put away Make breakfast.")[-1]
        self.assertNotIn("Surplus pricing paused", after)
        self.assertNotIn("Keep even if skipped", after)
        self.assertIn("bake | put away", after)
        self.assertIn("crop.1 | 4", self.run_plan(*role, "bag", "list"))
        with patch("builtins.input", side_effect=["unpause pie", "1", ""]):
            output = self.run_plan("--interactive", "--minutes", "10")
        self.assertIn("Brought back Make breakfast.", output)
        self.assertIn("2 x pie", self.run_plan("goal", "list"))
        self.run_plan("goal", "edit", "bake", "--pause")
        self.assertNotIn("Make breakfast", self.run_plan())
        self.run_plan("goal", "edit", "bake", "--reopen")
        self.assertIn("Make breakfast", self.run_plan())

    def test_skip_keep_reserves_the_visit_batches_or_falls_back_to_saved_recipes(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        self.run_plan("goal", "set", "bake", "Make breakfast", "--estimate", "10", "--craft", "pie", "2")

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": slug, "crafts": crafts, "requirements": [
                {"label": "Pear", "quantity": crafts * 2, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}

        commands = ["skip keep", "back 1", "kitchen", "release", "1", "link pie 1", "1", "",
                    "skip keep", "kitchen", "release", "1", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", side_effect=recipe), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "unavailable"}):
            output = self.run_plan(*role, "--minutes", "15", "--interactive")
        initial, held, restored, linked, revised, released = output.split("Your Petit Planet play plan")[1:]
        self.assertIn("Type 'skip keep'", initial)
        self.assertNotIn("Recorded bag:", initial)
        self.assertIn("Outside this visit | Keep even if skipped | Make breakfast | 2 x pie", held)
        self.assertIn("4 for pie", held)
        self.assertIn("4 x Pear [crop.1]", held)
        self.assertIn("4 x Pear [crop.1]", restored)
        self.assertIn("Skipping still keeps", restored)
        self.assertIn("1 x pie", linked)
        self.assertIn("Outside this visit | Keep even if skipped | Make breakfast | 1 x pie", revised)
        self.assertIn("2 for pie", revised)
        self.assertIn("2 left after packing", revised)
        self.assertIn("2 x Pear [crop.1]", revised)
        self.assertNotIn("Set aside for cooking:", released)
        self.assertIn("2 x pie", self.run_plan("goal", "list"))
        self.assertIn("crop.1 | 4", self.run_plan(*role, "bag", "list"))

    def test_cooking_link_follows_the_visit_and_pauses_pricing_after_finishing(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        self.run_plan("goal", "set", "bake", "Make breakfast", "--estimate", "10")

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": slug, "crafts": crafts, "requirements": [
                {"label": "Pear", "quantity": crafts * 2, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}

        commands = ["kitchen", "keep crop.1 4", "pack pear-pie 1", "link pear-pie 1", "1", "",
                    "skip", "kitchen", "reserve", "1", "", "kitchen", "release", "1", "",
                    "back 1", "finish", "undo", "kitchen", "reserve", "1", "link off", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", side_effect=recipe):
            output = self.run_plan(*role, "--minutes", "15", "--interactive")
        _, planned, skipped, held, released, restored, finished, undone, unlinked = output.split("Your Petit Planet play plan")[1:]
        self.assertIn("Outside this visit | Keep even if skipped | Make breakfast", held)
        self.assertIn("4 x Pear [crop.1]", held)
        self.assertIn("2 x Pear [crop.1]", released)
        for text in (planned, restored, undone):
            self.assertIn("In this visit | Make breakfast | 1 x pear-pie", text)
            self.assertIn("4 x Pear [crop.1]", text)
        self.assertIn("Outside this visit | Make breakfast", skipped)
        self.assertIn("2 x Pear [crop.1]", skipped)
        self.assertIn("Surplus pricing paused", restored)
        self.assertNotIn("Recorded bag:", finished)
        self.assertIn("2 x Pear [crop.1]", unlinked)
        self.assertNotIn("In this visit | Make breakfast", unlinked)
        self.assertIn("crop.1 | 4", self.run_plan(*role, "bag", "list"))

    def test_recount_after_baking_keeps_tomorrows_reservation(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "5")
        self.run_plan("goal", "set", "bake", "Breakfast", "--estimate", "10", "--priority", "5", "--craft", "pie", "1")
        self.run_plan("goal", "set", "later", "Tomorrow", "--estimate", "20", "--priority", "1", "--craft", "jam", "1")

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": slug, "crafts": crafts, "requirements": [
                {"label": "Pear", "quantity": 2, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}

        commands = ["kitchen", "link saved", "2", "reserve", "2", "link saved", "1", "reserve", "1", "",
                    "finish", "kitchen", "unlink", "", "unlink", "2", "id crop.1 3", "",
                    "kitchen", "unlink", "1", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.recipes.plan", side_effect=recipe), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "unavailable"}):
            output = self.run_plan(*role, "--minutes", "15", "--interactive")
        _, planned, paused, revised, released = output.split("Your Petit Planet play plan")[1:]
        self.assertIn("4 x Pear [crop.1]", planned)
        self.assertIn("Surplus pricing paused", planned)
        self.assertIn("2. Breakfast (finished) [bake]", paused)
        self.assertIn("crop.1 | 5", paused)
        self.assertEqual(paused.count("Unlinked bake"), 1)
        self.assertIn("Outside this visit | Keep even if skipped | Tomorrow | 1 x jam", revised)
        self.assertIn("2 x Pear [crop.1]", revised)
        self.assertNotIn("Surplus pricing paused", revised)
        self.assertIn("Recorded bag:", released)
        self.assertNotIn("Set aside for cooking:", released)
        self.assertIn("crop.1 | 3", self.run_plan(*role, "bag", "list"))
        self.assertIn("1 x pie", self.run_plan("goal", "list"))

    def test_kitchen_refuses_ambiguous_planets_and_counts_without_ending_the_visit(self):
        for server in ("one", "two"):
            self.run_plan("--uid", "42", "--server", server, "bag", "record", "--id", "crop.1", "3")
        with patch("builtins.input", side_effect=["", "kitchen", "", ""]):
            self.assertIn("Choose one saved planet", self.run_plan("--interactive", "--choose-planet"))
        rows = [{"id": key, "kind": "crop", "name": "Pear"} for key in ["crop.1", "crop.2"]]
        commands = ["kitchen", "count Pear 10", "id crop.1 -3", "bag", "forget crop.1", "bag", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": rows}):
            output = self.run_plan("--server", "one", "--interactive")
        self.assertIn("No unique catalogue match", output)
        self.assertIn("crop.1 | 3", output)
        self.assertIn("No bag counts recorded", output)
        self.assertIn("crop.1 | 3", self.run_plan("--server", "two", "bag", "list"))

    def test_kitchen_without_a_planet_answers_from_what_the_player_types(self):
        def answer(said_counts, only_said_counts, offset):
            asked.append(([(row.name, row.quantity) for row in said_counts], only_said_counts, offset))
            dish = {"name": f"Tart {offset}", "recipe_id": "recipe.1", "chef_level": 1, "cookware": "Oven", "slots": []}
            return {"status": "ok", "next_offset": None if offset else 6, **({"role": {"uid": "42"}} if offset else {}),
                    "said_counts": {"unresolved": [{"name": "turnip", "candidates": []}]},
                    "dishes": [{**dish, "stock_status": "covered_by_recorded_counts"},
                               {**dish, "name": "Stew", "stock_status": "need_more_ingredients",
                                "slots": [{"ingredient": "Fish", "unfilled": 2}]},
                               {**dish, "name": "Royal tart", "stock_status": "check_ingredient_grades",
                                "check_grades_for": [{"ingredient": "Wheat", "grade": "rare"}]},
                               {**dish, "name": "Mushroom stew", "stock_status": "check_spoken_ingredients",
                                "slots": [{"ingredient": "Mushroom", "unfilled": 0,
                                           "use_spoken": [{"name": "mushrooms", "quantity": 2, "check": True}]}]},
                               {**dish, "name": "Gifted tart", "stock_status": "check_recent_gifts",
                                "recount_before_cooking": [{"action": "Recount Wheat after your gift."}]}]}

        async def dishes(said_counts: SaidCounts, only_said_counts: bool, offset: int):
            return answer(said_counts, only_said_counts, offset)

        asked = []
        commands = ["kitchen", "4 apples 3 eggs, turnip", "next", "pear 2 and flour", "", "kitchen", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.play.find_dishes_from_my_bag", dishes):
            output = self.run_plan("--interactive")
        said = [("apples", 4), ("eggs", 3), ("turnip", None)]
        self.assertEqual(asked, [(said, True, 0), (said, True, 6), ([("pear", 2), ("flour", None)], True, 0)])
        self.assertIn("nothing you type in this kitchen is kept", output)
        self.assertIn("turnip: not an item in the public list.", output)
        self.assertIn("Tart 0 | Chef 1 | Oven | You have enough for one", output)
        self.assertIn("Tart 6", output)
        self.assertIn("Fish: 2 still unfilled", output)
        self.assertIn("Royal tart | Chef 1 | Oven | Enough, if the grade is right\n     Wheat grade: rare", output)
        self.assertIn("Mushroom stew | Chef 1 | Oven | Could work, check amounts or kinds\n"
                      "     Needs 2 × Mushroom. Check the amount and kind of your mushrooms.", output)
        self.assertIn("Gifted tart | Chef 1 | Oven | Recount after your gift\n     Recount Wheat after your gift.", output)
        self.assertEqual(output.count("the count saved for your planet is used"), 1)

    def test_kitchen_answer_uses_the_planet_the_player_chose(self):
        for uid in ("42", "43"):
            record_collection_entry(uid, "one", "critter.1", "Koi", "discovered", "creatures")

        async def dishes(said_counts: SaidCounts, only_said_counts: bool, offset: int, uid: str | None = None, server: str | None = None):
            asked.append((uid, server))
            return {"status": "needs_bag_counts"}

        asked = []
        with patch("builtins.input", side_effect=["kitchen wheat", "", ""] * 3), patch("petit_mcp.play.find_dishes_from_my_bag", dishes):
            self.run_plan("--interactive", "--uid", "42", "--server", "one")
            self.run_plan("--interactive")
            self.run_plan("--interactive", "--uid", "44", "--server", "one")
        self.assertEqual(asked, [("42", "one"), (None, None), ("44", "one")])

    def test_kitchen_asks_again_when_one_ingredient_has_two_amounts(self):
        async def dishes(said_counts: SaidCounts, only_said_counts: bool, offset: int):
            return {"status": "needs_bag_counts", "said_counts": {
                "matched": {"apple": {"id": "crop.1"}, "apples": {"id": "crop.1"}},
                "unresolved": [{"item_id": "crop.1", "reason": "conflicting_quantities", "quantities": [4, 5]},
                               {"name": "fruit", "group": "Fruit", "reason": "conflicting_quantities", "quantities": [2, 3]}]}}

        with patch("builtins.input", side_effect=["kitchen apple 4, apples 5, fruit 2, fruit 3", "", ""]), patch(
                "petit_mcp.play.find_dishes_from_my_bag", dishes):
            output = self.run_plan("--interactive")
        self.assertIn("apple, apples: you gave 4 and 5. Type it once with one amount.", output)
        self.assertIn("fruit: you gave 2 and 3.", output)

    def test_unknown_words_and_help_lead_to_the_command_with_that_word(self):
        with patch("builtins.input", side_effect=["cook 4 apples", "help seeds", "help zzz", "hello", ""]):
            output = self.run_plan("--interactive")
        first, seeds, unknown, hello = output.split("press Enter to close.")[1:5]
        self.assertIn("Type 'kitchen' to count ingredients", first)
        self.assertIn("Type 'seeds wheat 3, rice 2'", seeds)
        self.assertNotIn("'kitchen'", seeds)
        self.assertIn("Nothing here about zzz", unknown)
        self.assertIn("'kitchen'", unknown)
        self.assertNotIn("This may be", hello)

    def test_collect_list_shows_the_page_then_only_adds_confirmed_new_names(self):
        record_collection_entry("42", "one", "critter.1", "Koi", "discovered", "creatures", "By the pond")
        commands = ["collect list", "1", "Cancel me", "", "",
                    "collect list", "1", "Koi", "Moth", "moth", "Beetle", "", "1", "collection", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch") as public:
            output = self.run_plan("--interactive", "--uid", "42", "--server", "one")
            public.assert_not_called()
        self.assertIn("Review creatures", output)
        self.assertIn("Kept existing report | Koi", output)
        self.assertIn("By the pond", output)
        self.assertIn("Look for Moth.", output)
        with patch("builtins.input", side_effect=["collection POND", ""]):
            filtered = self.run_plan("--interactive", "--uid", "42", "--server", "one")
        self.assertIn("By the pond", filtered)
        self.assertNotIn("Beetle", filtered)
        rows = play.journal().collection_entries("42", "one", None, None, 25, 0)["entries"]
        self.assertEqual([(r["name"], r["state"]) for r in rows],
                         [("Moth", "wanted"), ("Beetle", "wanted"), ("Koi", "discovered")])

    def test_add_and_read_personal_collection_notes_on_one_planet_offline(self):
        self.run_plan("--uid", "42", "--server", "one", "bag", "record", "--id", "crop.1", "0")
        record_collection_entry("42", "two", "local.mint", "Blaue Minze", "wanted", "plants", "Private elsewhere")
        commands = ["collect", "Blaue Minze", "2", "By the pond", "1",
                    "collect", "blaue minze", "2", "collect", "Blaue Minze", "3", "Use an oven", "2",
                    "collect", "Cancel me", "5", "Unsaved clue", "", "collection MINZE", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch") as public:
            output = self.run_plan("--interactive", "--uid", "42", "--server", "one")
            public.assert_not_awaited()
        self.assertIn("Already wanted in plants", output)
        self.assertIn("Blaue Minze | dishes | local.", output)
        self.assertIn("Use an oven", output)
        self.assertNotIn("Private elsewhere", output)
        notes = play.journal().collection_entries("42", "one", None, None, 25, 0)["entries"]
        self.assertCountEqual([(row["name"], row["category"], row["note"], row["state"]) for row in notes],
                              [("Blaue Minze", "plants", "By the pond", "wanted"),
                               ("Blaue Minze", "dishes", "Use an oven", "discovered")])
        with patch("builtins.input", side_effect=["found minze", "1", "collection", ""]):
            output = self.run_plan("--interactive", "--uid", "42", "--server", "one")
        self.assertIn("Marked Blaue Minze discovered.", output)
        self.assertIn("By the pond", output)

    def test_find_and_return_one_named_target_without_replacing_its_clue(self):
        record_collection_entry("42", "one", "local.herb", "Mint", "wanted", "plants", "Near the gate",
                                datetime.fromisoformat("2026-03-01T10:00:00Z"))
        record_collection_entry("42", "one", "local.sweet", "Mint", "wanted", "dishes", "Bring sugar",
                                datetime.fromisoformat("2026-03-02T10:00:00Z"))
        record_collection_entry("42", "two", "local.herb", "Mint", "wanted", note="Another planet")
        args = ("--interactive", "--uid", "42", "--server", "one")
        with patch("builtins.input", side_effect=["found mint", "", "found mint", "1", ""]), \
                patch("petit_mcp.catalogue.fetch") as lookup:
            output = self.run_plan(*args)
            lookup.assert_not_awaited()
        self.assertIn("Mint | dishes | local.sweet", output)
        self.assertIn("Mint | plants | local.herb", output)
        self.assertNotIn("Another planet", output)
        self.assertEqual(output.count("Marked Mint discovered."), 1)
        saved, = play.journal().collection_entries("42", "one", "discovered", None, 25, 0)["entries"]
        self.assertEqual((saved["entry_id"], saved["note"]), ("local.sweet", "Bring sugar"))
        with patch("builtins.input", side_effect=["rewant mint", "1", ""]):
            output = self.run_plan(*args)
        self.assertIn("Marked Mint wanted.", output)
        self.assertIn("Bring sugar", output)
        self.assertEqual(play.journal().collection_entries("42", "one", "discovered", None, 25, 0)["entries"], [])

    def test_want_plan_and_record_a_catch_for_one_planet(self):
        record_collection_entry("42", "one", "critter.2", "Snail", "wanted", "creatures", "my private clue")
        record_collection_entry("42", "two", "critter.3", "Other planet", "wanted", "creatures")
        koi = {"name": {"eng": "Rain Koi"}, "id": "critter.1", "kind": "critter",
               "habitat": "InlandRiver", "extra": [{"label": "Shadow size", "value": "Large"}],
               "spawn": [{"weather": ["rain"], "hours": [[18, 6]], "biomes": [{"id": "planetoid.starsea"}]}]}
        tables = {"/critter": [koi], "/entities": [koi], "/islet": [
            {"kind": "islet", "id": "islet.1", "name": "Lake", "creatures": [{"id": "critter.1"}],
             "unlock": {"game": "Find the dock"}},
            {"kind": "islet", "id": "islet.2", "name": "Coral Cove", "creatures": [{"id": "critter.1"}],
             "unlock": {"game": "Take the ferry"}}]}

        def public(path, **params):
            self.assertNotIn("critter.3", str(params))
            self.assertNotIn("my private clue", str(params))
            return {"status": "ok", "data": tables[path]}

        commands = ["want koi", "1", "outing starsea", "outing stops", "outing for my private clue",
                    "outing rain 0 for koi", "outing stops", "outing dry rain", "outing 24", "10",
                    "outing rain 12", "outing off", "wanted", "caught koi", "1", "caught snail", "1", "want koi", "1", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch", side_effect=public):
            output = self.run_plan("--interactive", "--uid", "42", "--server", "one")
        self.assertIn("Marked Rain Koi wanted.", output)
        self.assertIn("Check Lake for Rain Koi.", output)
        self.assertIn("Rain Koi · Inland river · Shadow size Large", output)
        self.assertIn("Type 'outing stops' to compare 2 islets.", output)
        self.assertIn("Coral Cove\n  Listed here: Rain Koi\n  Access: Take the ferry", output)
        self.assertIn("Coral Cove\n  Fits your report: Rain Koi\n  Access: Take the ferry", output)
        self.assertIn("Access: Find the dock", output)
        self.assertIn("Try Rain Koi at 19:00 today in game if the other conditions hold.", output)
        self.assertIn("Check Lake for Rain Koi. Access: Find the dock", output)
        self.assertEqual(output.count("Outing: rain | 00:00"), 2)
        self.assertIn("Wanted creatures matching: my private clue", output)
        self.assertIn("Your note for Snail: my private clue", output)
        self.assertIn("Wanted creatures matching: koi", output)
        self.assertIn("Already discovered", output)
        self.assertNotIn("Other planet", output)
        entries = play.journal().collection_entries("42", "one", "discovered", None, 25, 0)
        self.assertEqual({row["name"]: row["note"] for row in entries["entries"]}, {"Snail": "my private clue", "Rain Koi": ""})
        self.assertNotIn("Outing:", self.run_plan("--uid", "42", "--server", "one"))

    def test_hint_without_a_planet_reveals_names_only_on_request(self):
        river = {"kind": "critter", "habitat": "InlandRiver", "spawn": [{"hours": [[18, 6]]}]}
        rows = [{**river, "id": f"critter.{n}", "name": f"Night fin {n}",
                 "extra": [{"label": "Shadow size", "value": "Small"}]} for n in range(10)]
        rows.append({**river, "id": "critter.10", "name": "Pebble dace"})
        commands = ["hint", "hint river small large", "hint trees 24", "hint river 0 small", "", ""]
        with patch("petit_mcp.catalogue.current_season", return_value="winter"), patch(
                "builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch",
                return_value={"status": "ok", "data": rows}) as fetch:
            output = self.run_plan("--interactive")
            fetch.assert_awaited_once_with("/critter", langs="eng")
        self.assertIn("Season: winter, from the public calendar", output)
        self.assertIn("Choose a habitat", output)
        self.assertIn("one shadow size", output)
        self.assertIn("hour 0 to 23", output)
        self.assertIn("Fits your clues: 10 | Unconfirmed: 1", output)
        self.assertNotIn("Night fin", output)
        self.assertNotIn("Pebble dace", output)
        self.assertEqual(play.list_goals()["goals"], [])
        with patch("builtins.input", side_effect=["hint inlandriver small 0", "names", "more", "keep", "Bridge", ""]), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": rows}):
            output = self.run_plan("--interactive")
        self.assertIn("Night fin 0 | Fits your clues", output)
        self.assertIn("Pebble dace | Unconfirmed: shadow size", output)
        self.assertEqual(play.list_goals()["goals"][0]["bookmark"], "hint inlandriver small 0")

    def test_keep_a_repeatable_clue_even_if_the_directory_is_offline(self):
        inputs = ["hint river small 0", "keep", "", "hint river small 0", "keep", "Look near the Bridge", ""]
        with patch("builtins.input", side_effect=inputs), patch("petit_mcp.catalogue.fetch",
                return_value={"status": "unavailable"}):
            output = self.run_plan("--interactive")
        self.assertIn("Saved Look near the Bridge", output)
        goals = play.list_goals()["goals"]
        self.assertEqual(len(goals), 1)
        self.assertEqual(goals[0]["bookmark"], "hint river small 0")
        with patch("builtins.input", side_effect=["find bridge", ""]):
            self.assertIn("hint river small 0", self.run_plan("--interactive"))

    def test_check_saved_sighting_by_title_without_revealing_or_saving_twice(self):
        play.save_goal("one", "Old bridge", bookmark="hint river small 0")
        play.save_goal("two", "Tree", bookmark="hint trees")
        play.save_goal("three", "New bridge", bookmark="Bring a picnic")
        before = play.list_goals()
        row = {"kind": "critter", "habitat": "InlandRiver", "id": "critter.1", "name": "Night fin",
               "spawn": [{"hours": [[18, 6]]}], "extra": [{"label": "Shadow size", "value": "Small"}]}
        with patch("petit_mcp.catalogue.current_season", return_value=None), patch(
                "builtins.input", side_effect=["hint saved bridge", "1", "keep", ""]), patch(
                "petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [row]}) as fetch:
            output = self.run_plan("--interactive")
            fetch.assert_awaited_once_with("/critter", langs="eng")
        self.assertIn("1 | open | priority 3 | time unknown | Old bridge", output)
        self.assertIn("Fits your clues: 1", output)
        self.assertNotIn("Night fin", output)
        self.assertEqual(play.list_goals(), before)
        with patch("builtins.input", side_effect=["hint saved bridge", "1", "names", ""]), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": [row]}):
            self.assertIn("Night fin | Fits your clues", self.run_plan("--interactive"))

    def test_saved_clue_choice_can_cancel_and_revalidates_edited_bookmarks_locally(self):
        play.save_goal("one", "Pond", bookmark="hint river 28")
        play.save_goal("two", "Old bridge", bookmark="hint saved pond")
        commands = ["hint saved", "", "hint saved tree", "hint saved pond", "2", "hint saved pond", "1", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch") as fetch:
            output = self.run_plan("--interactive")
            fetch.assert_not_awaited()
        self.assertIn("No matching clues", output)
        self.assertIn("hour 0 to 23", output)
        self.assertIn("Choose a habitat", output)

    def test_outing_needs_one_planet_and_a_number_before_saving(self):
        with patch("builtins.input", side_effect=["want koi", "outing rain", ""]), patch("petit_mcp.catalogue.fetch") as lookup:
            output = self.run_plan("--interactive")
            lookup.assert_not_awaited()
        self.assertIn("one saved planet", output)
        record_collection_entry("42", "one", "local.1", "Snail", "wanted", "creatures")
        with patch("builtins.input", side_effect=["caught", "", ""]):
            self.run_plan("--interactive")
        self.assertIn("Look for Snail.", self.run_plan())

    def test_keepsakes_compare_open_footprints_and_keep_the_same_visit(self):
        stage = {"neighbor": [{"name": {"eng": "Gale"}, "ref": "neighbor.7"}], "stage": 1}
        tables = {
            "/datasets/season-of-snowfall": {"sections": [{"id": "neighbor-keepsakes", "rows": [
                {**stage, "track": {"eng": "Free"}, "cost": 6, "reward": [{"name": {"eng": "Snow pear"}}]},
                {**stage, "track": {"eng": "Travel Pass"}, "repeat": 3, "reward": [{"name": {"eng": "Bell"}}]}]}]},
            "/datasets/daily-tasks": {"sections": [{"id": "footprints", "rows": [
                {"task": {"eng": "Garden"}, "goal": {"eng": "Water trees"},
                 "reward": [{"name": {"eng": "Snowspring Archiboo"}, "qty": 2}]}]}]}}
        commands = ["keepsake", "tasks trees", "1", "keepsake Gale", "0 5 2", "keepsake Gale", "0 ? 2",
                    "tasks done 1", "keepsake Gale", "0 5 2", "keepsake Gale", "? 3 2", "keepsake Gale", "", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "data": tables[path]}), patch(
                "petit_mcp.snowfall.datetime", wraps=datetime) as clock:
            clock.now.return_value = snowfall.START
            output = self.run_plan("--interactive")
        self.assertIn("followed by a Neighbor: Gale", output)
        self.assertIn("Free | Snow pear", output)
        self.assertIn("Travel Pass | Bell", output)
        self.assertIn("Extra copy: 3 Archiboos separately", output)
        self.assertEqual(output.count("3 more to earn | after open Footprints: 1"), 1)
        self.assertIn("0–4 more to earn | after open Footprints: 0–2", output)
        self.assertIn("Open Footprints: 0 possible Archiboos", output)
        self.assertIn("Include the last completed stage", output)
        self.assertIn("6 Archiboos from the start", output)

    def test_find_a_keepsake_across_neighbors_then_budget_just_one(self):
        rows = []
        for name, cost in [("Gale", 6), ("Lily", 8)]:
            neighbor = [{"name": {"eng": name}, "ref": name.lower()}]
            rows.extend([
                {"neighbor": neighbor, "stage": 1, "cost": cost, "track": {"eng": "Free"},
                 "reward": [{"name": {"eng": "Pear"}}]},
                {"neighbor": neighbor, "stage": 1, "track": {"eng": "Travel Pass"},
                 "reward": [{"name": {"eng": "Snow Bell"}, "qty": 2, "ref": "bell.7"}]}])
        table = {"sections": [{"id": "neighbor-keepsakes", "rows": rows}]}
        commands = ["keepsake / Snow Bell", "keepsake Gale / bell.7", "0 5 2", "keepsake / missing", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}):
            output = self.run_plan("--interactive")
        self.assertIn("Gale | stage 1 | 6 Archiboos from the start", output)
        self.assertIn("Lily | stage 1 | 8 Archiboos from the start", output)
        self.assertIn("Gale | stage 1 | 3 more to earn", output)
        self.assertEqual(output.count("Travel Pass | Snow Bell x 2"), 3)
        self.assertNotIn("Free | Pear", output)
        self.assertIn("No matching Keepsake", output)

    def test_collection_focus_changes_only_this_visit(self):
        play.journal().remember({"role": {"uid": "42", "server": "test"}, "source": "HoYoLAB Planet Card",
                                 "observed_at": "2026-03-01T10:00:00Z", "facts": {"omnidex": {"categories": [
                                     {"type_id": 2, "collected": 4, "total": 5}, {"type_id": 1, "collected": 2, "total": 30}]}}})
        with patch("builtins.input", side_effect=["focus explore", "focus off", "focus explore", ""]):
            output = self.run_plan("--interactive")
        self.assertEqual(output.count("Open the plants category"), 2)
        self.assertEqual(output.count("Open the creatures category"), 2)
        self.assertIn("Try 'focus finish' for plants", output)
        self.assertIn("Open the plants category", self.run_plan())

    def test_subgroups_plan_a_reward_before_sign_in_and_do_not_persist(self):
        table = {"sections": [{"id": "collection-milestones", "rows": [
            {"category": {"eng": "Flowers"}, "count": 10, "reward": [{"name": {"eng": "Ribbon"}, "qty": 2}]},
            {"category": {"eng": "Fish"}, "count": 20}]}, {"id": "archivist-ranks", "rows": [{"score": 0}]}]}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "source": "Fixture", "data": table}) as fetch:
            result = self.run_plan("--minutes", "15", "--subgroup", "flowers", "9", "--subgroup", "fish", "0")
            self.assertIn("flowers: 9 recorded, next reward at 10 for Ribbon x 2", result)
            self.assertIn("player supplied for this request", result)
            self.assertNotIn("Ribbon", self.run_plan())
            fetch.assert_awaited_once_with("/datasets/omnidex", langs="eng")
        for values in [("plants", "5"), ("fish", "-1"), ("flowers", "1", "--subgroup", "flowers", "2"),
                       ("crops", "1", "--no-reward"), ("fish", "2", "goal", "list")]:
            with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                self.run_plan("--subgroup", *values)

    def test_interactive_counts_can_be_corrected_replaced_and_cleared(self):
        table = {"sections": [{"id": "collection-milestones", "rows": [
            {"category": {"eng": "Flowers"}, "count": 10}, {"category": {"eng": "Fish"}, "count": 20}]},
            {"id": "archivist-ranks", "rows": [{"score": 0}]}]}
        commands = ["rewards", "Flowers 9 fish 0", "rewards fish", "rewards fish 1 fish 2",
                    "rewards", "", "7", "rewards fish 18", "rewards fish 20", "rewards card", "rewards off", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "source": "Fixture", "data": table}):
            output = self.run_plan("--interactive", "--no-reward")
        self.assertIn("Supply one count per subgroup", output)
        self.assertIn("Give each track a count", output)
        self.assertEqual(output.count("flowers: 9 recorded"), 2)
        self.assertIn("This visit's discovery counts: flowers 9, fish 0", output)
        self.assertIn("fish: 18 recorded, next reward at 20", output)
        self.assertIn("No higher reward is listed", output)
        self.assertIn("supply a discovery count", output)
        final = output.rsplit("Your Petit Planet play plan", 1)[1]
        self.assertIn("Your session: 7 minutes", final)
        self.assertNotIn("supply a discovery count", final)
        self.assertNotIn("This visit's discovery counts", final)

    def test_plot_report_can_be_corrected_completed_and_removed_without_changing_the_goal(self):
        guide = {"sections": [
            {"id": "grades", "rows": [{"grade": "Plump", "level": 3, "how": "Plant in groups."}]},
            {"id": "care", "rows": [{"check": "The plot is watered", "effect": "Water helps."},
                                     {"check": "Pests are on the plant", "effect": "Lower quality."}]}]}
        seeds = {"sections": [{"id": "crops", "rows": [{"crop": "Wheat"}]}]}
        self.run_plan("goal", "set", "orchard", "Visit the orchard", "--estimate", "5")
        commands = ["plot wheat", "dry pests 2 plump", "plot rice", "dry watered", "plot watered", "plot cleared",
                    "plot wheat", "", "7", "plot off", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {
                "status": "ok", "data": guide if path == "/datasets/farming" else seeds}):
            output = self.run_plan("--minutes", "12", "--interactive")
            original, dry, pests, clear, shorter, removed = output.split("Your Petit Planet play plan")[1:]
            self.assertIn("1. Visit the orchard", original)
            self.assertIn("1. Wheat · Water this plot.", dry)
            self.assertIn("Use just one value", dry)
            self.assertIn("1. Wheat · Remove the pests.", pests)
            self.assertIn("1. Visit the orchard", clear)
            self.assertIn("Reported watered and free of pests", clear)
            self.assertIn("Requires Farming Skill 3 | reported level 2", shorter)
            self.assertIn("Unallocated: 2 minutes", shorter)
            self.assertNotIn("Plot check |", removed)
            self.assertNotIn("Plot check |", self.run_plan("--interactive"))

    def test_boards_share_a_move_but_keep_their_own_numbers_and_credit(self):
        table = {"sections": [
            {"id": "footprints", "rows": [{"set": n, "task": "Lucky Wheel", "goal": "Spin the wheel"} for n in (1, 4)]},
            {"id": "bazaar-first-tasks", "rows": [{"task": "Hat Trick", "goal": "Spin the wheel"}]},
            {"id": "bazaar-first-rewards", "rows": [{"count": 3, "reward": [{"name": "Jelly", "qty": 5}]}]},
            {"id": "footprints-starter", "rows": [{"set": 1, "task": "Sell", "goal": "Sell fish"},
                                                   {"set": 2, "task": "Sell", "goal": "Sell bugs"}]}]}
        commands = ["tasks", "wheel", "", "tasks shared", "2 3 3", "tasks sell", "2", "tasks total 2", "tasks done 1",
                    "tasks done 2", "7", "tasks reopen 1", "tasks wheel", "3", "tasks remove 3", "", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}) as fetch:
            output = self.run_plan("--interactive")
            for call in fetch.await_args_list:
                self.assertEqual(call.args, ("/datasets/daily-tasks",))
                self.assertEqual(call.kwargs, {"langs": "eng"})
            self.assertNotIn("Your task boards", self.run_plan("--interactive"))
        self.assertIn("Lucky Wheel (set 1)", output)
        self.assertIn("Lucky Wheel (set 4)", output)
        self.assertIn("Spin the wheel | check 1, 2", output)
        self.assertIn("Spin the wheel | check 2", output)
        self.assertIn("1. Sell bugs", output)
        final = output.rsplit("Your Petit Planet play plan", 1)[1]
        self.assertIn("Your session: 7 minutes", final)
        self.assertIn("1. [open] Footprints | Lucky Wheel (set 4)", final)
        self.assertIn("2. [done] First Bazaar | Hat Trick", final)
        self.assertIn("First Bazaar: 2 completed, 1 more to reach 3 for Jelly x 5", final)
        self.assertNotIn("Sell bugs", final)
        self.assertNotIn("3. [open]", final)

    def test_find_a_shared_task_by_set_keeps_the_other_boards_title(self):
        table = {"sections": [
            {"id": "footprints", "rows": [{"set": n, "task": "Lucky Wheel", "goal": "Spin"} for n in (3, 4)]
             + [{"set": 3, "task": "Flowers", "goal": "Water flowers"}]},
            {"id": "mingle", "rows": [{"task": "Go fishing"}, {"task": "Spin"}]},
            {"id": "bazaar-first-tasks", "rows": [{"task": "Pond", "goal": "Go fishing"}]}]}
        with patch("builtins.input", side_effect=["tasks shared set 3", "1 2", ""]), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}):
            output = self.run_plan("--interactive")
        self.assertIn("1. [open] Footprints | Lucky Wheel (set 3)", output)
        self.assertIn("2. [open] Mingle | Spin", output)
        self.assertIn("Spin | check 1, 2", output)
        self.assertNotIn("Lucky Wheel (set 4)", output)
        self.assertNotIn("Pond", output)
        self.assertNotIn("Flowers", output)

    def test_manual_checklist_defers_guide_until_requested_and_keeps_counters(self):
        table = {"sections": [{"id": "footprints", "rows": [
            {"task": "Wheel", "goal": "Play the wheel", "set": n} for n in (3, 4)]}]}
        commands = ["tasks manual", "1", "Wheel", "3", "tasks done 1", "tasks total 2",
                    "tasks add", "1", "Wheel", "4", "tasks guide", "tasks manual", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}) as fetch:
            output = self.run_plan("--interactive", "--minutes", "15")
        fetch.assert_awaited_once_with("/datasets/daily-tasks", langs="eng")
        manual, guided, final = output.rsplit("Your Petit Planet play plan", 2)
        self.assertNotIn("Play the wheel", manual)
        self.assertIn("Play the wheel | check 2", guided)
        self.assertNotIn("Play the wheel", final)
        self.assertNotIn("guide is unavailable", final)
        self.assertIn("Using your entries only", final)
        for plan in (guided, final):
            self.assertIn("1. [done] Footprints | Wheel (set 3)", plan)
            self.assertIn("2. [open] Footprints | Wheel (set 4)", plan)
            self.assertIn("First Bazaar: 2 completed", plan)

    def test_enter_tasks_during_an_outage_without_reopening_a_completed_counter(self):
        commands = ["tasks wheel", "tasks add", "1", "Wheel", "3", "tasks done 1",
                    "tasks add", "1", " wheel ", "3", "tasks add", "1", "Wheel", "4",
                    "tasks add", "2", "Other", "0", "tasks add", "", "7", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}) as fetch:
            output = self.run_plan("--interactive")
        self.assertIn("Type 'tasks add'", output)
        self.assertIn("Already on your checklist", output)
        self.assertIn("positive whole number", output)
        final = output.rsplit("Your Petit Planet play plan", 1)[1]
        self.assertIn("1. [done] Footprints | Wheel (set 3)", final)
        self.assertIn("2. [open] Footprints | Wheel (set 4)", final)
        self.assertNotIn("Other", final)
        for call in fetch.await_args_list:
            self.assertEqual(call.args, ("/datasets/daily-tasks",))
            self.assertEqual(call.kwargs, {"langs": "eng"})

    def test_board_corrections_keep_the_previous_report_when_lookup_fails(self):
        data = {"sections": [{"id": "mingle", "rows": [{"task": "Wave"}]}]}
        commands = ["tasks wave", "1 2", "tasks wave", "1", "tasks remove 0", "tasks total -1",
                    "tasks", "", "tasks total 0", "tasks total off", "tasks remove 1", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": data} for _ in range(3)]
                + [{"status": "rate_limited"}] * 2):
            output = self.run_plan("--interactive")
        self.assertIn("No tasks added", output)
        self.assertIn("Choose a task number", output)
        self.assertIn("Enter the completed total", output)
        _, counted, cleared, final = output.rsplit("Your Petit Planet play plan", 3)
        self.assertIn("guide is unavailable", counted)
        self.assertIn("First Bazaar: 0 completed", counted)
        self.assertNotIn("First Bazaar: 0 completed", cleared)
        self.assertIn("1. [open] Mingle | Wave", cleared)
        self.assertNotIn("Your task boards", final)

    def test_keep_the_whole_recorded_bag_without_needing_a_market_or_catalogue(self):
        self.run_plan("--uid", "1", "--server", "fixture", "bag", "record", "--id", "crop.1", "4")
        output = self.run_plan("--sell-from-bag", "--keep", "crop.1", "4")
        self.assertIn("Keep your recorded harvest", output)
        self.assertIn("4 recorded, keep 4, 0 available", output)
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("--sell", "Wheat", "2", "--keep", "crop.1", "4")

    def test_cook_before_selling_prices_only_surplus_and_explains_a_shortage(self):
        self.run_plan("--uid", "42", "--server", "fixture", "bag", "record", "--id", "crop.1", "4")
        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": "Pear Tart", "crafts": crafts, "requirements": [
                {"label": "Pear", "quantity": crafts * 2, "alternatives": [{"id": "crop.1", "name": "Pear"}]}]}
        lookup = {"status": "ok", "matched": {"Pear Tart": {"slug": "pear-tart"}}, "unresolved": []}
        with patch("petit_mcp.recipes.plan", side_effect=recipe), patch("petit_mcp.catalogue.match_names", return_value=lookup) as names:
            served = self.run_plan("--cook-before-selling", "Pear Tart", "2")
            self.assertIn("4 x Pear [crop.1]", served)
            self.assertIn("4 recorded, keep 4, 0 available", served)
            short = self.run_plan("--cook-before-selling", "pear-tart", "3")
            self.assertIn("Pear: 2 still unfilled", short)
            names.assert_awaited_once_with(["Pear Tart"], "eng", kind="recipe")
            with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                self.run_plan("--cook-before-selling", "pear-tart", "0")

    def test_gather_lists_a_shop_purchase_once_and_keeps_other_clues(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "forage.1", "0")
        ingredients = [{"id": "forage.1", "name": "Meat"}, {"id": "forage.2", "name": "Berry"}]
        recipe = {"status": "ok", "name": "Pie", "requirements": [
            {"label": item["name"], "quantity": 1, "alternatives": [item]} for item in ingredients]}
        entries = [{**ingredients[0], "extra": [{"label": "How to get", "value": "Glenn's Goods: 10 Dough"}]},
                   {**ingredients[1], "extra": [{"label": "Picked from", "value": "Berry bush"}]}]
        with patch("petit_mcp.recipes.plan", return_value=recipe), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": entries}):
            output = self.run_plan(*role, "recipe", "pie", "--find-stops")
        self.assertEqual(output.count("Glenn's Goods"), 1)
        self.assertIn("1 x Meat at 10 Dough each", output)
        self.assertIn("Picked from Berry bush", output)

    def test_gather_for_one_more_or_the_whole_packing_list(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "5")
        self.run_plan(*role, "bag", "record", "--id", "forage.2", "8")

        def recipe(slug, crafts, language, *, listed=None):
            return {"status": "ok", "name": "Tart", "crafts": crafts, "requirements": [
                {"label": "Fruit", "quantity": crafts, "alternatives": [{"id": "forage.2"}]},
                {"label": "Fruit", "quantity": crafts * 2, "alternatives": [{"id": "crop.1"}]}]}

        def public(path, ids, langs):
            self.assertEqual(path, "/entities")
            if ids == "crop.1":
                return {"status": "ok", "data": [{"id": ids, "name": "Pear", "locations": [{"id": "planetoid.orchard"}],
                        "extra": [{"label": "Grows on", "value": "Pear tree"}]}]}
            self.assertEqual(ids, "planetoid.orchard")
            return {"status": "ok", "data": [{"id": ids, "name": "Orchard"}]}

        with patch("petit_mcp.recipes.plan", side_effect=recipe), patch("petit_mcp.catalogue.fetch", side_effect=public):
            output = self.run_plan(*role, "recipe", "tart", "--find-stops")
            self.assertIn("For craft 3:", output)
            self.assertIn("Orchard", output)
            self.assertIn("Tart | 1 x Fruit — Pear (Grows on Pear tree)", output)
            with patch("builtins.input", side_effect=["kitchen", "gather tart", "pack tart 4", "", "gather", ""]):
                visit = self.run_plan(*role, "--interactive")
            self.assertIn("Tart | 1 x Fruit — Pear", visit)
            self.assertIn("Tart | 3 x Fruit — Pear", visit)
        self.assertIn("crop.1 | 5", self.run_plan(*role, "bag", "list"))

    def test_recipe_command_uses_one_planets_dated_bag_and_explains_the_next_craft(self):
        self.run_plan("--uid", "42", "--server", "fixture", "bag", "record", "--id", "crop.1", "5")
        self.run_plan("--uid", "42", "--server", "other", "bag", "record", "--id", "crop.1", "25")
        dish = {"status": "ok", "name": "Birnentorte", "requirements": [
            {"label": "Obst", "quantity": 2, "alternatives": [{"id": "crop.1", "name": "Birne"},
                                                             {"id": "crop.2", "name": "Apfel"}]}]}
        lookup = {"status": "ok", "matched": {"Birnentorte": {"slug": "pear-tart"}}, "unresolved": []}
        with patch("petit_mcp.recipes.plan", return_value=dish), patch("petit_mcp.catalogue.match_names", return_value=lookup) as names:
            output = self.run_plan("--server", "fixture", "recipe", "Birnentorte", "--language", "deu")
            names.assert_awaited_once_with(["Birnentorte"], "deu", kind="recipe")
        lookup["matched"] = {"birnentorte": {"slug": "pear-tart"}}
        with patch("petit_mcp.recipes.plan", side_effect=[{"status": "not_found"}, dish]) as recipes, \
                patch("petit_mcp.catalogue.match_names", return_value=lookup):
            self.assertEqual(self.run_plan("--server", "fixture", "recipe", "birnentorte", "--language", "deu"), output)
            self.assertEqual([call.args[0] for call in recipes.await_args_list], ["birnentorte", "pear-tart"])
        self.assertIn("2 complete crafts", output)
        self.assertIn("For craft 3:", output)
        self.assertIn("Obst: 1 still unfilled", output)
        self.assertIn("Check uncounted stacks: Apfel", output)
        self.assertIn("5 x Birne | counted", output)
        with patch("petit_mcp.recipes.plan", return_value=dish), patch("petit_mcp.ingredients.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = datetime.fromisoformat("2026-03-01T10:00:00Z")
            early = self.run_plan("--server", "fixture", "recipe", "pear-tart", "--language", "deu")
        self.assertIn("dated after the plan before cooking: crop.1", early)
        self.assertIn("0 complete crafts", early)

    def test_bag_updates_keep_newer_counts_and_distinguish_zero_from_forgetting(self):
        role = ["--uid", "42", "--server", "fixture"]
        when = "2026-03-01T10:00:00Z"
        result = self.run_plan(*role, "bag", "record", "--id", "crop.1", "0", "--source", "screenshot", "--at", when)
        self.assertIn("crop.1 | 0", result)
        self.assertIn("Kept the newer count", self.run_plan("bag", "record", "--id", "crop.1", "8", "--at", "2026-02-28T10:00:00Z"))
        self.assertIn("crop.1 | 0 | screenshot", self.run_plan("bag", "list"))
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("bag", "record", "--id", "crop.1", "7", "--source", "screenshot")
        self.assertIn("Forgot the count", self.run_plan("bag", "forget", "crop.1"))
        self.assertIn("No bag counts recorded", self.run_plan(*role, "bag", "list"))

    def test_named_bag_entry_returns_candidates_without_overwriting_a_count(self):
        role = ["--uid", "42", "--server", "fixture"]
        rows = [{"id": "crop.14", "kind": "crop", "name": "Wheat"}]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": rows}):
            self.assertIn("Recorded crop.14 | 10", self.run_plan(*role, "bag", "record", "Wheat", "10"))
        rows.append({"id": "crop.15", "kind": "crop", "name": "Wheat"})
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": rows}), redirect_stderr(StringIO()) as err, self.assertRaises(SystemExit):
            self.run_plan("bag", "record", "Wheat", "5")
        self.assertIn("crop.14, crop.15", err.getvalue())
        self.assertIn("crop.14 | 10", self.run_plan("bag", "list"))

    def test_enter_edit_and_reopen_from_an_empty_journal(self):
        with patch("builtins.input", side_effect=[
            "add", "Orchard", "10", "9", "5", "Start behind the shed", "15",
            "goals", "2", "1", "Pick pears", "6", "", "", "finish", "",
        ]):
            output = self.run_plan("--interactive")
        self.assertNotIn("goal set", output)
        self.assertIn("1. Orchard", output)
        self.assertIn("1 | open | priority 5 | 10 minutes | Orchard", output)
        self.assertIn("Finished Pick pears.", output)
        self.assertIn("Your session: 9 minutes.", output)
        with patch("builtins.input", side_effect=["goals", "1", "", "", "", "", "reopen", ""]):
            reopened = self.run_plan("--interactive")
        self.assertIn("1. Pick pears", reopened)
        saved = self.run_plan("goal", "list")
        self.assertIn("open | priority 5 | 6 minutes | Pick pears", saved)
        self.assertIn("Start behind the shed", saved)

    def test_goal_entry_never_replaces_a_namesake_or_saves_partial_input(self):
        self.run_plan("goal", "set", "garden", "Garden", "--priority", "5")
        with patch("builtins.input", side_effect=[
            "add", "", "add", "x" * 301, "", "", "", "add", "Garden", "3", "", "",
            "goals", "1", "Renamed", EOFError,
        ]):
            output = self.run_plan("--interactive")
        self.assertIn("Goal not saved.", output)
        saved = self.run_plan("goal", "list")
        self.assertEqual(saved.count("| Garden"), 2)
        self.assertIn("garden | open | priority 5 | time unknown | Garden", saved)

    def test_prices_keeps_crop_grades_separate_and_saves_targets_between_visits(self):
        state = Path(os.environ["PETIT_STATE_DIR"])
        rows = [{"id": 41, "name": "Sweet Pear", "unit_price": 0},
                {"id": 42, "name": "Sweet Pear", "unit_price": 25}]
        shop = {"source": "Starmigo", "kind": "shop", "observed_at": "2026-03-01T10:00:00Z",
                "facts": {"crops": rows, "crop_refresh_end_unix": 4102444800}}
        (state / "shop.json").write_text(json.dumps(shop))
        commands = ["prices", "history Sweet Pear", "history 41", "try 41 18", "try 42 25",
                    "watch Sweet Pear 20", "remove sweet pear",
                    "watch 42 20", "watch 42 0", "", ""]
        with patch("builtins.input", side_effect=commands):
            output = self.run_plan("--interactive")
        self.assertIn("Sweet Pear [41] | 0", output)
        self.assertIn("one ID: 41, 42", output)
        self.assertIn("Home bids for 41", output)
        self.assertIn("Displays with a confirmed price | 1 of 1", output)
        self.assertIn("At least 18 Dough per unit | 0 of 1 confirmed home price periods", output)
        self.assertIn("At least 25 Dough per unit | 1 of 1 confirmed home price periods", output)
        self.assertIn("Last seen at 25 Dough", output)
        self.assertNotIn("41 | target 18", output)
        self.assertIn("Use an ID | IDs: 41, 42", output)
        self.assertIn("42 | target 20 Dough per unit | Target met | home 25", output)
        self.assertIn("Check your price entry", output)
        self.assertIn("Check your price watch for 42", self.run_plan())
        shop["facts"]["crop_refresh_end_unix"] = 1
        (state / "shop.json").write_text(json.dumps(shop))
        with patch("builtins.input", side_effect=["prices", "remove 42", "", ""]):
            expired = self.run_plan("--interactive")
        self.assertIn("Refresh your shop before checking", expired)
        self.assertNotIn("Sweet Pear [42] | 25", expired)
        self.assertIn("No price targets saved.", expired)

    def test_shortening_a_visit_reorders_a_watch_without_taking_time_from_the_goal(self):
        state = Path(os.environ["PETIT_STATE_DIR"])
        now = datetime.now().astimezone()
        common = {"source": "Starmigo", "visit": "fixture", "observed_at": now.isoformat()}
        shop = {"crops": [{"id": 1, "name": "Wheat", "unit_price": 17}], "crop_refresh_end_unix": int(now.timestamp()) + 600}
        board = {"entries": [{"id": 1, "unit_price": 22, "visit_code": "Garden", "stale_period": False},
                             {"id": 1, "unit_price": 20, "visit_code": "Hill", "stale_period": False}]}
        for kind, facts in [("shop", shop), ("crop_list", board)]:
            (state / (kind + ".json")).write_text(json.dumps({**common, "kind": kind, "facts": facts}))
        watch_crop_price("Wheat", 20)
        with patch("builtins.input", side_effect=["prices", "try Wheat 21", "", ""]):
            preview = self.run_plan("--interactive").split("Trial only.")[1]
        self.assertIn("1 | Try 21 Dough per unit | Target met | board 22 | Visit code: Garden", preview)
        self.assertNotIn("Backup: Hill", preview)
        self.assertIn("Home: 17 Dough per unit | 4 below target", preview)
        self.run_plan("goal", "set", "orchard", "Plant fruit", "--estimate", "3")
        with patch("builtins.input", side_effect=["finish", "undo", "5", ""]):
            output = self.run_plan("--minutes", "15", "--interactive")
        long, finished, restored, short = output.split("Your Petit Planet play plan")[1:]
        for plan in (long, restored):
            self.assertIn("1. Check your price watch for Wheat", plan)
            self.assertIn("This price period ends during your visit.", plan)
            self.assertIn("Visit code: Garden", plan)
            self.assertIn("Backup: Hill | 20 Dough per unit", plan)
            self.assertIn("Home: 17 Dough per unit | 3 below target", plan)
            self.assertIn("price period ends ", plan)
            self.assertIn("2. Plant fruit", plan)
        self.assertIn("Your session: 12 minutes", finished)
        self.assertIn("1. Plant fruit", short)
        self.assertIn("2. Check your price watch for Wheat", short)
        self.assertNotIn("ends during your visit", short)
        self.run_plan("goal", "set", "lake", "Go fishing", "--estimate", "10")
        with_fishing = self.run_plan("--minutes", "15")
        self.assertIn("Check before “Go fishing”", with_fishing)
        self.assertIn("Unallocated: 2 minutes", with_fishing)

    def test_equally_important_goals_keep_the_order_they_were_added_in(self):
        for key, title in (("z", "Water the orchard"), ("m", "Pick plums"), ("a", "Sweep the porch")):
            self.run_plan("goal", "set", key, title, "--estimate", "5")
        for options in ((), ("--minutes", "20")):
            with self.subTest(options):
                plan = self.run_plan(*options)
                self.assertLess(plan.index("Water the orchard"), plan.index("Pick plums"))
                self.assertLess(plan.index("Pick plums"), plan.index("Sweep the porch"))

    def test_try_first_for_one_visit_and_restore_priority(self):
        self.run_plan("goal", "set", "orchard", "Plant fruit", "--estimate", "10", "--priority", "5")
        self.run_plan("goal", "set", "hill", "Visit Hill", "--estimate", "4")
        saved = self.run_plan("goal", "list")
        visit = self.run_plan("--minutes", "12", "--first-goal", "hill")
        self.assertIn("1. Visit Hill", visit)
        self.assertIn("“Visit Hill” takes the place of “Plant fruit”", visit)
        self.assertIn("6 more minutes free", visit)
        short = self.run_plan("--minutes", "5", "--first-goal", "orchard")
        self.assertIn("Plant fruit needs more time", short)
        with patch("builtins.input", side_effect=["first", "2", "first", "", "first off", ""]):
            output = self.run_plan("--minutes", "12", "--interactive")
        initial, changed, _ = output.split("Your Petit Planet play plan")[1:]
        self.assertIn("“Visit Hill” would replace “Plant fruit”. You’d have 8 min free instead of 2.", initial)
        self.assertIn("“Plant fruit” would replace “Visit Hill”. You’d have 2 min free instead of 8.", changed)
        self.assertEqual(output.count("1. Plant fruit"), 2)
        self.assertIn("1. Visit Hill", output)
        with patch("builtins.input", side_effect=["estimate", "2", "2", "first", "", "skip", "first", "", ""]):
            output = self.run_plan("--minutes", "12", "--interactive")
        self.assertIn("2 minutes this visit | Visit Hill", output)
        self.assertIn("Same goals, in a different order.", output)
        self.assertIn("Skipped. Go back and type 'back 1'", output)
        self.assertEqual(self.run_plan("goal", "list"), saved)

    def test_skip_releases_time_without_finishing_or_overwriting_undo(self):
        self.run_plan("goal", "set", "orchard", "Plant fruit", "--estimate", "10", "--priority", "5")
        self.run_plan("goal", "set", "hill", "Visit Hill", "--estimate", "4")
        before = self.run_plan("goal", "list")
        with patch("builtins.input", side_effect=["help", "skip", "finish", "undo", "back 2", "back 1", ""]):
            output = self.run_plan("--minutes", "15", "--interactive")
        self.assertEqual(output.count("seeds wheat 3, rice 2"), 1)
        self.assertIn("Skipped this visit: Plant fruit | back 1", output)
        self.assertIn("Your session: 15 minutes. Recorded goals use 4 minutes.", output)
        self.assertIn("1. Visit Hill", output)
        self.assertIn("Your session: 11 minutes.", output)
        self.assertIn("You skipped every open goal", output)
        self.assertIn("Reopened Visit Hill.", output)
        self.assertIn("Use the number shown", output)
        self.assertIn("1. Plant fruit", output.rsplit("Your Petit Planet play plan", 1)[-1])
        self.assertEqual(self.run_plan("goal", "list"), before)
        one = self.run_plan("--skip-goal", "orchard")
        self.assertIn("1. Visit Hill", one)
        self.assertNotIn("back 1", one)
        self.assertIn("1. Plant fruit", self.run_plan())
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("--skip-goal", "not a valid id")

    def test_visit_estimate_survives_undo_until_reset_or_an_explicit_saved_edit(self):
        self.run_plan("goal", "set", "garden", "Check sprouts")
        before = self.run_plan("goal", "list")
        with patch("builtins.input", side_effect=["estimate", "1", "0", "3", "finish", "undo", "estimate off", ""]):
            output = self.run_plan("--minutes", "5", "--interactive")
        self.assertIn("Enter a whole number from 1 to 1440", output)
        self.assertIn("Trying 3 minutes for Check sprouts", output)
        self.assertEqual(output.count("1. Check sprouts"), 2)
        self.assertIn("Your session: 2 minutes.", output)
        self.assertIn("No estimate yet: Check sprouts", output.rsplit("Your Petit Planet play plan", 1)[-1])
        self.assertEqual(self.run_plan("goal", "list"), before)
        with patch("builtins.input", side_effect=["estimate", "1", "3", "goals", "1", "", "7", "", "", ""]):
            output = self.run_plan("--minutes", "5", "--interactive")
        self.assertIn("Outside this budget: Check sprouts (7 min)", output)

    def test_reset_one_visit_estimate_leaves_the_other_in_place(self):
        self.run_plan("goal", "set", "garden", "Check sprouts", "--priority", "5", "--estimate", "8")
        self.run_plan("goal", "set", "fish", "Go fishing", "--estimate", "12")
        before = self.run_plan("goal", "list")
        with patch("builtins.input", side_effect=["estimate", "1", "3", "estimate", "2", "4", "estimate reset", "1", ""]):
            output = self.run_plan("--minutes", "12", "--interactive")
        last = output.rsplit("Your Petit Planet play plan", 1)[-1]
        self.assertIn("Restored the saved estimate for Check sprouts.", output)
        self.assertIn("Recorded goals use 12 minutes.", last)
        self.assertIn("2. Go fishing", last)
        self.assertEqual(last.count("Using your estimate for this visit."), 1)
        self.assertEqual(self.run_plan("goal", "list"), before)

    def test_interactive_visit_accounts_for_only_the_finished_goal(self):
        self.run_plan("goal", "set", "orchard", "Plant fruit", "--estimate", "10", "--priority", "5")
        self.run_plan("goal", "set", "hill", "Visit Hill", "--estimate", "4", "--note", "Pack pears")
        original = self.run_plan("goal", "list")
        with patch("builtins.input", side_effect=["finish", "changes", "undo", "4", "finish", "undo", ""]):
            output = self.run_plan("--minutes", "15", "--interactive")
        self.assertIn("Finished Plant fruit.", output)
        self.assertIn("Your session: 5 minutes. Recorded goals use 4 minutes.", output)
        self.assertIn("1. Visit Hill", output)
        self.assertIn("Changes in your saved readings", output)
        self.assertIn("That uses the planned time", output)
        self.assertIn("Reopened Visit Hill.", output)
        self.assertEqual(self.run_plan("goal", "list"), original)

    def test_interactive_one_time_budget_survives_undo_and_ignores_invalid_input(self):
        self.run_plan("goal", "set", "garden", "Water seedlings", "--estimate", "10")
        with patch("builtins.input", side_effect=["finish", "0", "7", "undo", EOFError]):
            output = self.run_plan("--minutes", "17", "--interactive")
        self.assertIn("Choose a listed action", output)
        self.assertEqual(output.count("Your session: 7 minutes"), 3)
        self.assertIn("Outside this budget: Water seedlings", output)
        self.assertNotIn("Your session:", self.run_plan())

    def test_goal_lifecycle(self):
        self.assertIn("goal set", self.run_plan())
        self.run_plan("goal", "set", "garden", "Plan my garden", "--estimate", "10", "--priority", "5")
        for _ in range(2):
            plan = self.run_plan("--minutes", "15")
            self.assertIn("1. Plan my garden", plan)
            self.assertIn("Unallocated: 5 minutes", plan)
            self.run_plan("goal", "set", "garden", "Plan my garden", "--estimate", "10", "--priority", "5")
        self.run_plan("goal", "finish", "garden")
        self.assertEqual(self.run_plan("goal", "list").strip(), "garden | done | priority 5 | 10 minutes | Plan my garden")
        self.assertNotIn("1. Plan my garden", self.run_plan())
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("goal", "set", "garden", "Invalid replacement", "--estimate", "0")
        self.assertIn("garden | done", self.run_plan("goal", "list"))
        self.run_plan("goal", "set", "garden", "Water seedlings")
        self.assertIn("1. Water seedlings", self.run_plan())

    def test_explain_why_two_open_goals_were_left_out(self):
        self.run_plan("goal", "set", "garden", "Water plants", "--estimate", "10", "--priority", "5")
        self.run_plan("goal", "set", "bake", "Make a cake", "--estimate", "8")
        self.run_plan("goal", "set", "fish", "Try the pond")
        plan = self.run_plan("--minutes", "15")
        self.assertIn("1. Water plants", plan)
        self.assertIn("Unallocated: 5 minutes", plan)
        self.assertIn("Outside this budget: Make a cake (8 min)", plan)
        self.assertIn("With 18 minutes in total, keep all scheduled goals and add Make a cake.", plan)
        self.assertIn("No estimate yet: Try the pond", plan)
        self.run_plan("goal", "set", "lake", "Meet a friend", "--estimate", "9", "--priority", "1")
        self.assertIn("Meet a friend (9 min) | 27 minutes total to include it and keep scheduled goals",
                      self.run_plan("--minutes", "15"))
        self.assertIn("With 2 more minutes, your first scheduled goal would be Water plants.",
                      self.run_plan("--minutes", "8"))

    def test_resume_uses_only_this_visits_time_and_order(self):
        self.run_plan("goal", "set", "pond", "Clear the pond", "--priority", "5", "--estimate", "4")
        self.run_plan("goal", "set", "pear", "Reading corner", "--estimate", "10", "--bookmark", "Pick a lamp")
        original = self.run_plan("goal", "list")
        with patch("builtins.input", side_effect=["resume", "", "resume", "7", "3", ""]):
            output = self.run_plan("--minutes", "5", "--interactive")
        self.assertIn("Resume Reading corner?", output)
        self.assertIn("Enter a whole number from 1 to 5", output)
        self.assertIn("Your first choice for this visit.", output)
        self.assertIn("Unallocated: 2 minutes", output)
        with patch("builtins.input", side_effect=["resume", "3", ""]):
            chosen = self.run_plan("--minutes", "5", "--interactive", "--first-goal", "pear")
        before, after = chosen.split("Your first choice for this visit.", 1)
        self.assertIn("Reading corner needs more time", before)
        self.assertIn("Pick a lamp", before)
        self.assertIn("Type 'resume'", before)
        self.assertIn("Pick a lamp", after)
        self.assertEqual(self.run_plan("goal", "list"), original)
        with patch("builtins.input", side_effect=["resume", ""]):
            output = self.run_plan("--interactive")
        self.assertIn("Your first choice for this visit.", output)

    def test_return_to_a_bookmark_without_changing_the_visit_order_or_the_note(self):
        self.run_plan("goal", "set", "pond", "Clear the pond", "--priority", "5", "--estimate", "10")
        self.run_plan("goal", "set", "pear", "Reading corner", "--note", "Under the pear tree",
                      "--bookmark", "Seat placed")
        self.assertIn("Seat placed", self.run_plan("goal", "list", "pear SEAT"))
        with patch("builtins.input", side_effect=["bookmark", "1", "Choose a lamp", "find corner", ""]):
            output = self.run_plan("--interactive")
        self.assertIn("Bookmark saved for Reading corner.", output)
        match = self.run_plan("goal", "list", "lamp PEAR")
        self.assertIn("Choose a lamp", match)
        self.assertNotIn("Clear the pond", match)
        self.assertIn("No matching goals", self.run_plan("goal", "list", "seat"))
        ordered = self.run_plan()
        self.assertLess(ordered.index("Clear the pond"), ordered.index("Choose a lamp"))
        self.assertEqual(ordered.count("Under the pear tree"), 1)
        self.assertIn("Under the pear tree", self.run_plan("--minutes", "10"))
        self.run_plan("goal", "finish", "pear")
        self.assertIn("pear | done", self.run_plan("goal", "list", "lamp"))
        self.run_plan("goal", "edit", "pear", "--clear-bookmark")
        self.assertIn("Under the pear tree", self.run_plan("goal", "list"))
        self.assertNotIn("Choose a lamp", self.run_plan("goal", "list"))

    def test_finished_goal_keeps_its_note_until_the_player_clears_it(self):
        self.run_plan("goal", "set", "garden", "Plant flowers", "--note", " Start by the pond ")
        self.run_plan("goal", "finish", "garden")
        self.assertIn("Start by the pond", self.run_plan("goal", "list"))
        self.run_plan("goal", "set", "garden", "Plant three flowers")
        self.assertIn("Start by the pond", self.run_plan())
        self.run_plan("goal", "set", "garden", "Plant three flowers", "--note", "")
        self.assertNotIn("Start by the pond", self.run_plan("goal", "list"))

    def test_partial_goal_edit_preserves_unmentioned_fields(self):
        self.run_plan("goal", "set", "garden", "Plant flowers", "--estimate", "10", "--priority", "5")
        self.run_plan("goal", "finish", "garden")
        self.run_plan("goal", "edit", "garden", "--note", "Start by the pond")
        saved = self.run_plan("goal", "list")
        self.assertIn("garden | done | priority 5 | 10 minutes | Plant flowers", saved)
        self.assertIn("Start by the pond", saved)
        self.run_plan("goal", "edit", "garden", "--reopen", "--clear-estimate", "--clear-note")
        saved = self.run_plan("goal", "list")
        self.assertIn("garden | open | priority 5 | time unknown | Plant flowers", saved)
        self.assertNotIn("pond", saved)
        for args in [("garden",), ("missing", "--note", "No such goal"), ("garden", "--priority", "2", "--estimate", "0")]:
            with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                self.run_plan("goal", "edit", *args)
        self.assertEqual(self.run_plan("goal", "list"), saved)

    def test_choose_one_of_two_saved_planets(self):
        for uid, name in (("100", "Amber fish"), ("200", "Blue fish")):
            record_collection_entry(uid, "test", "local.fish", name, "wanted")
        choices = self.run_plan()
        self.assertIn("UID 100 | server test", choices)
        self.assertIn("UID 200 | server test", choices)
        self.assertIn("UID 100 | server test", self.run_plan("--uid", "999"))
        selected = self.run_plan("--uid", "100", "--server", "test")
        self.assertIn("Amber fish", selected)
        self.assertNotIn("Blue fish", selected)
        with patch("builtins.input", side_effect=["3", "2"]):
            picked = self.run_plan("--choose-planet", "--minutes", "15")
        self.assertIn("Choose one of the numbers shown", picked)
        self.assertIn("Your session: 15 minutes", picked)
        self.assertIn("Blue fish", picked)
        self.assertNotIn("Amber fish", picked)
        with patch("builtins.input", return_value=""):
            shared = self.run_plan("--choose-planet")
        self.assertNotIn("Planning for UID", shared)

    def test_visit_replaces_harvest_without_losing_target_or_overwriting_bag(self):
        role = ["--uid", "42", "--server", "fixture"]
        self.run_plan(*role, "bag", "record", "--id", "crop.1", "4")
        shop = {"status": "ok", "visit": "one", "observed_at": "2026-03-01T10:00:00Z", "crop_period_expired": False,
                "facts": {"crop_refresh_end_unix": 4102444800, "crops": [
                    {"id": 1, "name": "Sweet Pear", "unit_price": 5}, {"id": 2, "name": "Corn", "unit_price": 3}]}}
        board = {"visit": "one", "observed_at": shop["observed_at"], "facts": {"entries": []}}
        commands = ["harvest Sweet Pear 4, Corn 2", "harvest Sweet Pear 1, Corn 0", "raise 10",
                    "harvest Corn 2", "harvest off", "harvest 1 4", "harvest off",
                    "kitchen", "keep crop.1 4", "", "harvest Corn 5", "10", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.server.get_market_observation",
                side_effect=lambda kind="shop": {"shop": shop, "crop_list": board}[kind]):
            visit = self.run_plan(*role, "--interactive")
        original, limited, replaced, cleared, by_id, _, packed, timed = visit.split("Your Petit Planet play plan")[2:]
        self.assertIn("Total: 26 Dough", original)
        self.assertIn("positive whole quantities", original)
        self.assertIn("From this sale: 10 Dough", limited)
        self.assertIn("Still needed: 4 Dough", replaced)
        self.assertNotIn("Your harvest", cleared)
        self.assertIn("Total: 20 Dough", by_id)
        self.assertNotIn("From this sale", by_id)
        self.assertIn("Use 'sell off'", packed)
        self.assertIn("4 recorded, keep 4, 0 available", timed)
        self.assertIn("crop.1 | 4", self.run_plan(*role, "bag", "list"))

    @patch("petit_mcp.catalogue._read_public_reference", new=AsyncMock(return_value={"status": "source_unavailable"}))
    def test_harvest_lists_home_and_visit_stacks_and_handles_missing_prices(self):
        state = Path(os.environ["PETIT_STATE_DIR"])
        common = {"source": "Starmigo", "visit": "fixture", "observed_at": "2026-03-01T10:00:00Z"}
        shop = [{"id": 1, "name": "Wheat", "unit_price": 17}, {"id": 4, "name": "Corn", "unit_price": 0}]
        board = [{"id": 2, "name": "Turnip", "unit_price": 12, "visit_code": "Garden", "stale_period": False}]
        for kind, facts in [("shop", {"crops": shop, "crop_refresh_end_unix": 4102444800}),
                            ("crop_list", {"entries": board})]:
            (state / (kind + ".json")).write_text(json.dumps({**common, "kind": kind, "facts": facts}))
        stacks = ["--sell", "Wheat", "2", "--sell", "Turnip", "8"]
        answer = self.run_plan(*stacks)
        self.assertIn("2 x Wheat: home at 17 = 34 Dough", answer)
        self.assertIn("8 x Turnip: Garden at 12 = 96 Dough", answer)
        self.assertIn("Total: 130 Dough", answer)
        limited = self.run_plan(*stacks, "--target-dough", "50")
        self.assertIn("2 x Turnip: Garden at 12 = 24 Dough", limited)
        self.assertIn("From this sale: 58 Dough", limited)
        self.assertIn("Left from the priced stacks: 6 x Turnip", limited)
        self.assertIn("Staying home? 2 x Wheat at 17 = 34 Dough.", limited)
        self.assertIn("Still needed at home: 16 Dough on confirmed bids.", limited)
        self.assertIn("Check missing home bids for Turnip.", limited)
        self.assertIn("Alternative: sell all priced stacks instead", limited)
        board.append({**board[0], "visit_code": "Hill", "unit_price": 8})
        (state / "crop_list.json").write_text(json.dumps({**common, "kind": "crop_list", "facts": {"entries": board}}))
        with patch("builtins.input", side_effect=["skip buyer Garden", "stay home", "buyers", ""]):
            trial = self.run_plan(*stacks, "--interactive", "--target-dough", "50")
        self.assertIn("Skipping buyers this visit: Garden", trial)
        self.assertIn("2 x Turnip: Hill at 8 = 16 Dough", trial)
        self.assertIn("Home bids only this visit.", trial)
        self.assertIn("Still needed: 16 Dough", trial)
        self.assertEqual(trial.count("From this sale: 58 Dough"), 2)
        backup = self.run_plan(*stacks, "--target-dough", "50")
        self.assertIn("If Garden is unavailable: 2 x Wheat at home + 2 x Turnip at Hill = 50 Dough.", backup)
        with patch("builtins.input", side_effect=["raise 50", "raise 150", "raise off", ""]):
            visit = self.run_plan(*stacks, "--interactive")
        self.assertIn("From this sale: 58 Dough", visit)
        self.assertIn("Still needed: 20 Dough", visit)
        self.assertEqual(visit.count("Alternative: sell all priced stacks instead"), 2)
        with self.assertRaises(SystemExit):
            self.run_plan("--target-dough", "50")
        partial = self.run_plan(*stacks, "--sell", "Pear", "3")
        self.assertIn("3 x Pear: no confirmed bid", partial)
        self.assertIn("Priced stacks: 130 Dough", partial)
        self.assertNotIn("Total: 130", partial)
        unknown = self.run_plan("--sell", "Pear", "3")
        self.assertIn("No stack has a confirmed price.", unknown)
        self.assertNotIn("0 Dough", unknown)
        unchecked = self.run_plan("--sell", "Pear", "3", "--target-dough", "17")
        self.assertIn("No confirmed bid raises Dough", unchecked)
        self.assertIn("Priced stacks: 0 Dough", self.run_plan("--sell", "Pear", "3", "--sell", "Corn", "2"))
        board.append({**board[0], "id": 3, "unit_price": 21})
        (state / "crop_list.json").write_text(json.dumps({**common, "kind": "crop_list", "facts": {"entries": board}}))
        ambiguous = self.run_plan("--sell", "Turnip", "8")
        self.assertIn("2 | Turnip", ambiguous)
        self.assertIn("3 | Turnip", ambiguous)
        self.assertNotIn("Total:", ambiguous)
        self.assertIn("Total: 168 Dough", self.run_plan("--sell", "3", "8"))
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("--sell", "Turnip", "0")

    def test_round_reports_one_birthday_and_undo_restores_the_stop_without_changing_minutes(self):
        role = {"uid": "42", "server": "one"}
        play.journal().remember({"role": role, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                                 "facts": {"neighbors": {"entries": [{"name": "Willow"}, {"name": "Alias"}, {}]}}})
        table = [{"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Willow"},
                  "birthday": {"value": {"month": 12, "day": 31}}, "lovedGifts": [{"id": "item.1"}]}]
        self.run_plan("bag", "record", "--id", "item.1", "1")
        self.run_plan("goal", "set", "garden", "Plant pears", "--estimate", "5")
        commands = ["birthdays invalid", "birthdays 2026-12-31", "round", "visited 3", "visited 1 Pear Tart",
                    "finish", "undo visit", "undo", "round", "visited 1 Pear Tart", "birthdays off",
                    "birthdays 2027-01-01", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}), patch(
                "petit_mcp.catalogue.describe_items", return_value={}):
            output = self.run_plan("--interactive", "--minutes", "12")
        self.assertIn("Use the date shown in game", output)
        self.assertIn("uncertain residents: Alias", output)
        self.assertIn("Roster rows without a name: 1", output)
        self.assertIn("a number from the open stops", output)
        self.assertIn("1. Willow (birthday)", output)
        self.assertIn("2. Alias", output)
        before, after = output.split("Removed the visit report.")
        self.assertIn("one item.1 (loved)", before)
        self.assertIn("Birthday visits already recorded this round: Willow", before)
        restored, reopened, *_ = after.split("Your Petit Planet play plan")[1:]
        self.assertIn("Look for Willow for a birthday visit", restored)
        self.assertIn("Your session: 7 minutes", restored)
        self.assertIn("Your session: 12 minutes", reopened)
        self.assertIn("New in-game date", after)
        self.assertIn("No birthday was confirmed", after)
        reports = play.list_neighbor_visits(**role)["visits"]
        self.assertEqual([(r["name"], r["gift"]) for r in reports], [("Willow", "Pear Tart")])
        self.assertIn("item.1 | 1 |", self.run_plan("bag", "list"))

    def test_preview_week_keeps_today_and_uses_only_fictional_gifts_in_practice(self):
        commands = ["birthdays 2027-01-01", "birthdays week 2026-12-31", "round", "", ""]
        with patch("builtins.input", side_effect=commands), patch("petit_mcp.catalogue.fetch") as fetch:
            output = self.run_plan("--sample", "--interactive")
        fetch.assert_not_called()
        self.assertIn("2026-12-31 | Cove | 1 x Wheat (loved)", output)
        self.assertIn("2027-01-01 | Dawn | 1 x Wheat (loved)", output)
        self.assertIn("Unconfirmed birthdays: Vale", output)
        self.assertNotIn("New in-game date", output)
        self.assertIn("1. Dawn (birthday)", output)

    def test_round_gifts_uses_one_count_and_a_report_does_not_spend_it(self):
        role = {"uid": "42", "server": "one"}
        play.journal().remember({"role": role, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                                 "facts": {"neighbors": {"entries": [{"name": "Vale"}, {"name": "Cove"}]}}})
        play.journal().record_ingredient(**role, item_id="item.1", quantity=1, observed_at=datetime.fromisoformat("2026-03-01T10:00:00Z"))
        table = [{"id": f"neighbor.{i}", "kind": "neighbor", "name": {"eng": name},
                  "lovedGifts": [{"id": "item.1"}], "birthday": {"value": {"month": 3, "day": day}}}
                 for i, (name, day) in enumerate([("Cove", 2), ("Vale", 1)])]
        commands = ["birthdays week 2026-03-01", "birthdays 2026-03-01", "round gifts", "visited 1 Pear", "round gifts", "", ""]
        with patch("builtins.input", side_effect=commands), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}) as fetch, patch(
                "petit_mcp.catalogue.describe_items", return_value={"item.1": {"id": "item.1", "name": "Pear"}}):
            output = self.run_plan("--interactive")
        preview, first, second = output.split("Gift preview |")
        self.assertIn("2026-03-01 | Vale | 1 x Pear (loved)", preview)
        with patch("builtins.input", side_effect=["birthdays week 2026-03-01", ""]), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}), patch(
                "petit_mcp.catalogue.describe_items", return_value={"item.1": {"id": "item.1", "name": "Pear"}}), patch(
                "petit_mcp.server.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = datetime.fromisoformat("2026-03-01T09:59:00Z")
            early = self.run_plan("--interactive")
        self.assertIn("Check these counts dated after the plan before packing: item.1", early)
        self.assertIn("Check the roster observation time", early)
        self.assertNotIn("No confirmed birthdays", early)
        with patch("petit_mcp.server.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = datetime.fromisoformat("2026-03-01T09:59:00Z")
            waiting = self.run_plan("--visits-since", "2026-03-01T08:00:00Z")
        self.assertIn("Neighbor round | Check roster time", waiting)
        self.assertIn("Check the observation time of the later roster", waiting)
        self.assertNotIn("0 left", waiting)
        self.assertNotIn("1 x Pear (loved)", early)
        self.assertIn("2026-03-02 | Cove | The counted favorites are set aside", preview)
        self.assertIn("1. Vale (birthday)\n      1 x Pear (loved)", first)
        self.assertIn("2. Cove\n      The counted favorites are set aside", first)
        self.assertIn("1. Cove\n      Recount Pear", second)
        self.assertNotIn("Vale (birthday)", second)
        self.assertNotIn("Vale", str(fetch.await_args_list))
        self.assertIn("item.1 | 1 |", self.run_plan("bag", "list"))
        self.assertEqual(play.list_neighbor_visits(**role)["visits"][0]["gift"], "Pear")
        with patch("builtins.input", side_effect=["round", "", "round gifts", "visited 1", ""]), patch(
                "petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}) as offline:
            output = self.run_plan("--interactive")
        offline.assert_awaited_once()
        self.assertIn("You can still record visits.", output)
        self.assertIn("Recorded a visit to Cove", output)

    def test_round_gifts_previews_the_same_learned_dish_and_bond_memo_as_packing(self):
        fixture = CookedGiftBudgetCatalogue()
        book = play.journal()
        book.remember({"role": fixture.role, "source": "card", "observed_at": fixture.stamp,
                       "facts": {"neighbors": {"entries": [{"name": "Aster"}, {"name": "Brook", "favor_level": 2}]}}})
        book.record_neighbor_report(neighbor_reports.Entry(**fixture.role, report_id=uuid4(), report=neighbor_reports.Bond(
            type="bond", neighbor="Brook", source="player_report", bond_level=2, observed_at=fixture.stamp)))
        book.record_ingredient(**fixture.role, item_id="crop.8", quantity=3, observed_at=datetime.fromisoformat(fixture.stamp))
        book.record_recipe_book([recipe_book.RecipeBookEntry.model_validate(fixture.learned)])

        async def public_data(path, **params):
            if path == "/datasets/bond-levels":
                return {"status": "ok", "source": "fixture", "data": {"sections": [{"id": "bond-memos",
                    "columns": [{"key": "neighbor", "type": "items"}, {"key": "level"}, {"key": "memo"}],
                    "rows": [{"neighbor": [{"ref": "neighbor.2"}], "level": 3, "memo": {"eng": "The Orchard Bell"}}]}]}}
            return await fixture.fetch(path, **params)

        start = "2026-03-01T10:01:00Z"
        with patch("petit_mcp.catalogue.fetch", side_effect=public_data):
            with patch("builtins.input", side_effect=["round gifts", "", "round pack", ""]):
                result = self.run_plan("--interactive", "--visits-since", start)
            preview, packed = result.split("Your Petit Planet play plan")[1:]
            for step in (preview, packed):
                self.assertIn("The saved roster predates this round", step)
                self.assertIn("Some bag counts predate this round", step)
                self.assertIn("1 x Wheat (loved)", step)
                self.assertIn("Cook one Garden Soup", step)
                self.assertIn("Set aside 2 x Wheat. Check the Oven before cooking.", step)
                self.assertIn("Next listed Bond Memo at level 3 · The Orchard Bell", step)
            self.assertNotIn("Recorded bag:", preview)
            self.assertIn("3 recorded, keep 3, 0 available", packed)

            book.record_cooking_report(cooking_progress.CookingReport(
                **fixture.role, report_id="oven", observed_at=fixture.stamp, locked_cookware=["Oven"]))
            with patch("builtins.input", side_effect=["round gifts", "", ""]):
                locked = self.run_plan("--interactive", "--visits-since", start)
            self.assertIn("Unlock it before cooking", locked)
            self.assertNotIn("Cook one Garden Soup", locked)
        self.assertEqual(book.ingredient_counts(**fixture.role)[0]["quantity"], 3)
        self.assertEqual(book.latest_visits(**fixture.role), [])

    def test_pack_the_round_before_pricing_and_retry_without_losing_the_round(self):
        role = {"uid": "42", "server": "one"}
        play.journal().remember({"role": role, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                                 "facts": {"neighbors": {"entries": [{"name": "Vale"}, {"name": "Cove"}]}}})
        play.journal().record_ingredient(**role, item_id="crop.1", quantity=2, observed_at=datetime.fromisoformat("2026-03-01T10:00:00Z"))
        table = [{"id": f"neighbor.{i}", "kind": "neighbor", "name": {"eng": name},
                  "lovedGifts": [{"id": "crop.1"}]} for i, name in enumerate(["Vale", "Cove"])]
        args = ["--visits-since", "2026-03-01T10:00:00Z", "--pack-round-gifts"]
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}), patch(
                "petit_mcp.catalogue.describe_items", return_value={"crop.1": {"id": "crop.1", "name": "Pear"}}):
            output = self.run_plan(*args)
            self.assertIn("Packed for the Neighbor round:\n   2 x Pear [crop.1]", output)
            self.assertIn("2 recorded, keep 2, 0 available", output)
            self.assertIn("Cove\n      1 x Pear (loved)", output)
            commands = ["round pack", "round", "visited 1 Pear", "round unpack", ""]
            with patch("builtins.input", side_effect=commands):
                run = self.run_plan("--interactive")
            _, both, left, unpacked = run.split("Your Petit Planet play plan")[1:]
            self.assertIn("2 x Pear [crop.1]", both)
            self.assertIn("1 x Pear [crop.1]", left)
            self.assertIn("Recount Pear", left)
            self.assertIn("Recorded this round: Cove", unpacked)
            self.assertNotIn("Packed for the Neighbor round", unpacked)
            self.assertNotIn("Recorded bag:", unpacked)
            future = datetime.now(UTC) + timedelta(seconds=90)
            play.journal().record_ingredient(**role, item_id="crop.1", quantity=2, observed_at=future)
            waiting = self.run_plan(*args)
            self.assertIn("dated after the plan before packing: crop.1", waiting)
            self.assertNotIn("2 x Pear [crop.1]", waiting)
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
            with self.assertRaisesRegex(SystemExit, "check gifts"):
                self.run_plan(*args)
            with patch("builtins.input", side_effect=["round pack", "round unpack", ""]):
                retry = self.run_plan("--interactive")
            self.assertIn("Surplus pricing paused", retry)
            self.assertNotIn("Recorded bag:", retry)
        self.assertIn("crop.1 | 2 |", self.run_plan("bag", "list"))

    def test_kitchen_reports_round_gifts_are_already_set_aside(self):
        commands = ["round pack", "kitchen", "", ""]
        with patch("builtins.input", side_effect=commands):
            output = self.run_plan("--sample", "--interactive", "--visits-since", "2026-12-31T10:00:00+00:00")

        kitchen = output.split("Kitchen | UID", 1)[1].split("Enter minutes to replan", 1)[0]
        self.assertIn("Gifts are set aside for the remaining Neighbor round.", kitchen)
        self.assertNotIn("Pack gifts for the remaining Neighbor round first.", kitchen)

    def test_lowest_favor_first_keeps_plan_and_visit_picker_in_sync(self):
        play.journal().remember({"role": {"uid": "42", "server": "garden"}, "source": "card",
                                 "observed_at": "2026-03-01T10:00:00Z",
                                 "facts": {"neighbors": {"entries": [{"name": "Cove"}, {"name": "Vale", "favor_level": 0}]}}})
        with patch("builtins.input", side_effect=["round", "", ""]):
            output = self.run_plan("--interactive", "--lowest-favor-first", "--visits-since", "2026-03-01T09:00:00Z")
        self.assertLess(output.index("Vale | Favor 0"), output.index("Cove | Favor unknown"))
        self.assertIn("1. Vale", output)

    def test_round_requires_one_planet_and_cancel_does_not_save_a_visit(self):
        for server in ("one", "two"):
            play.journal().remember({"role": {"uid": "42", "server": server}, "source": "card",
                                     "observed_at": "2026-03-01T10:00:00Z",
                                     "facts": {"neighbors": {"entries": [{"name": "Cove"}]}}})
        with patch("builtins.input", side_effect=["round", "birthdays 2026-12-31", ""]):
            self.assertEqual(self.run_plan("--interactive").count("Choose one saved planet"), 2)
        with patch("builtins.input", side_effect=["round", "", "round", "visited 1", "round", ""]):
            output = self.run_plan("--interactive", "--server", "two")
        self.assertIn("All named stops have visit reports", output)
        self.assertIn("Wrap up your Neighbor round", output)
        self.assertEqual(play.list_neighbor_visits("42", "one")["visits"], [])
        self.assertEqual(len(play.list_neighbor_visits("42", "two")["visits"]), 1)

    def test_resume_visits_from_local_midnight_then_start_fresh_without_erasing_reports(self):
        role = {"uid": "42", "server": "garden"}
        start = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0, fold=0).astimezone()
        book = play.journal()
        book.remember({"role": role, "source": "card", "observed_at": start.isoformat(),
                       "facts": {"neighbors": {"entries": [{"name": "Cove"}, {"name": "Vale"}]}}})
        record_neighbor_visit(**role, name="Cove", visited_at=start, gift="Pear")
        with patch("builtins.input", side_effect=["round today", "round", "", "round now", "round", "", ""]):
            output = self.run_plan("--interactive")
        first, fresh = output.split("Neighbor round | UID 42 | server garden | since ")[1:]
        self.assertIn("Visited: Cove", first)
        self.assertIn("1. Vale", first)
        self.assertNotIn("Visited: Cove", fresh)
        self.assertIn("2. Cove", fresh)
        self.assertEqual(play.list_neighbor_visits(**role)["visits"][0]["gift"], "Pear")

    def test_birthday_lookup_without_a_roster_keeps_the_players_plan(self):
        self.run_plan("goal", "set", "fish", "Go fishing")
        output = self.run_plan("--birthdays-on", "2026-12-31")
        self.assertIn("Go fishing", output)
        self.assertIn("matching planet with a saved roster", output)

    def test_visit_commands_share_reports_with_the_planner_and_undo_only_the_selected_visit(self):
        first = ["--uid", "42", "--server", "one"]
        second = ["--uid", "42", "--server", "two"]
        when = "2026-03-01T10:00:00+01:00"
        self.run_plan(*first, "visit", "record", "Cove", "--at", when, "--gift", "Pear", "--note", "West garden")
        self.run_plan("visit", "record", "Cove", "--at", when, "--gift", "Berry")
        one = self.run_plan("visit", "list", "cove")
        self.assertIn("Gift: Berry", one)
        self.assertNotIn("Pear", one)
        self.assertEqual(len(one.splitlines()), 1)
        self.assertIn("Wrap up", self.run_plan("--visits-since", when))
        self.run_plan(*second, "visit", "record", "Cove", "--at", when)
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("visit", "undo", "Cove", when)
        self.assertIn("Removed", self.run_plan(*first, "visit", "undo", "Cove", when))
        self.assertIn("No matching", self.run_plan(*first, "visit", "list"))
        self.assertIn("Cove", self.run_plan(*second, "visit", "list"))
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan(*second, "visit", "record", "Cove", "--at", "2026-03-01T14:00:00")

    def test_visit_recommendation_dates_the_roster_even_after_a_newer_reading(self):
        observed = "2026-03-01T10:00:00Z"
        role = {"uid": "1", "server": "test"}
        book = play.journal()
        book.remember({"role": role, "source": "card", "observed_at": observed,
                       "facts": {"neighbors": {"entries": [{"name": "Orchard Friend"}]}}})
        book.remember({"role": role, "source": "chronicle", "observed_at": "2026-05-04T10:00:00Z",
                       "facts": {"record_card": {"residents": 3}}})
        output = self.run_plan()
        self.assertIn("Look for Orchard Friend", output)
        self.assertIn(f"dated Planet Card | observed {play.observation_time(observed)}", output)
        recorded = datetime.fromisoformat("2026-03-01T10:30:00Z")
        record_neighbor_visit(**role, name="Orchard Friend", visited_at=recorded)
        finished = self.run_plan("--visits-since", "2026-03-01T11:30:00+01:00")
        self.assertIn("Wrap up your Neighbor round", finished)
        self.assertIn("Neighbor round | 0 left | 1 reported", finished)
        self.assertIn("Recorded this round: Orchard Friend", finished)
        self.assertNotIn("Look for Orchard Friend", finished)
        self.assertIn("Look for Orchard Friend", self.run_plan("--visits-since", "2026-03-01T10:31:00Z"))
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("--visits-since", "2026-03-01")
