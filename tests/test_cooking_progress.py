"""Cooking reports and rotations through a real MCP client with a synthetic public catalogue."""

from datetime import UTC, datetime, timedelta
from functools import partial
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import ANY, patch

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from petit_mcp import catalogue, cooking_progress, recipes, server
from petit_mcp.journal import Journal
from petit_mcp.transfer import export_player, restore_player

ROLE = {"uid": "42", "server": "test"}
STAMP = "2026-03-01T10:00:00Z"
ENTRIES = [{"id": f"recipe.{i}", "kind": "recipe", "slug": f"dish-{i}", "name": name}
           for i, name in enumerate(("Sample Soup", "Sample Tea", "Sample Congee", "Future Pie"), 1)]
PAGED_ENTRIES = ENTRIES + [{"id": f"recipe.{i}", "kind": "recipe", "slug": f"dish-{i}", "name": f"Sample Dish {i}"}
                           for i in range(5, 13)]
REPORT = {**ROLE, "report_id": "first", "observed_at": STAMP, "source": "screenshot", "chef_level": 6,
          "chef_xp": 30, "chef_xp_target": 50, "learned_total": 43, "game_day": "day-one",
          "cookware": ["Cooking Pot"], "dishes": {"recipe.1": {"proficiency_percent": 40, "daily_cap_reached": True},
                                                "recipe.2": {"proficiency_percent": 30, "remaining_today": 3}}}


async def public_fixture(path, *, entries=ENTRIES, **params):
    if path == "/datasets/cooking":
        data = {"sections": [
            {"id": "chef-levels", "rows": [{"level": 6}, {"level": 7, "requirement": "4 dishes at Proficient proficiency or better"},
                                           {"level": 8, "requirement": "50 dishes discovered", "unlocks": "Can discover Banquet Dishes"},
                                           {"level": 10, "requirement": "8 dishes at Proficient proficiency or better"}]},
            {"id": "proficiency", "rows": [{"level": 1, "from": 0}, {"level": 2, "from": 10}, {"level": 3, "from": 50}]},
            {"id": "dishes", "rows": [{"chef": 7 if i == 4 else 1, "category": "Simple", "cookware": "Cooking Pot",
                                       "dish": [{"ref": item["id"], "name": item["name"]}]} for i, item in enumerate(entries, 1)]}]}
    elif path in ("/entities", "/recipe", "/search-index"):
        data = entries
    elif path == "/forage":
        data = [{"id": "forage.1", "kind": "forage", "name": "Sample Grain", "slug": "sample-grain"}]
    elif path in ("/crop", "/critter"):
        data = []
    elif path.startswith("/recipe/"):
        item = next(row for row in entries if row["slug"] == path.split("/")[-1])
        grain_per_dish = 2 if item["id"] == "recipe.2" else 1
        data = {**item, "dish": {"cookware": "Cooking Pot", "source": {"type": "chef", "chefLevel": 1}, "slots": [
            {"label": "Grain", "grade": "Normal", "qty": grain_per_dish, "options": [{"fits": [
                {"id": "forage.1", "name": "Sample Grain", "sellPrice": 12}]}]}]}}
    elif path == "/datasets/quests":
        data = {"sections": [{"id": "neighbor-memos", "rows": [{"memo": "A Bowl of Congee", "description": "Prepare Sample Congee."}]}]}
    elif path == "/neighbor":
        data = []
    else:
        raise AssertionError(f"Unexpected public fixture request: {path}")
    return {"status": "ok", "source": catalogue.SOURCE, "data": data}


paged_catalogue = partial(public_fixture, entries=PAGED_ENTRIES)


async def seed_paged_cooking(call, role, observed_at):
    await call("record_recipe_book", {"entries": [
        {**role, "recipe_id": item["id"], "name": item["name"], "mark": "learned", "observed_at": observed_at}
        for item in PAGED_ENTRIES if item["id"] != "recipe.4"
    ]})
    await call("record_bag_counts", {**role, "counts": {"forage.1": 7}, "observed_at": observed_at})
    await call("record_cooking_report", {"report": {**REPORT, **role, "observed_at": observed_at, "game_day": None}})


class CookingProgressJourney(unittest.IsolatedAsyncioTestCase):
    def test_an_appliance_report_counts_in_every_game_language(self):
        report = {"report_id": "kitchen", "observed_at": STAMP, "source": "player_report",
                  "cookware": ["Kochtopf"], "locked_cookware": ["Oven", "Blender"]}
        cookware = cooking_progress.report_view([report], None)["cookware"]
        for appliance, names in recipes.COOKWARE_NAMES.items():
            for language, name in names.items():
                with self.subTest(appliance, language=language):
                    self.assertEqual(cookware[recipes.cookware_key(name)]["value"], "available" if appliance == "cooking pot" else "locked")
        self.assertEqual(recipes.cookware_key("Máy Ép\\nTrái Cây"), "blender")

    def test_unknown_game_day_retains_dated_cap_without_applying_it(self):
        report = cooking_progress.CookingReport.model_validate({**REPORT, "game_day": None})
        view = cooking_progress.report_view([json.loads(report.model_dump_json(exclude_none=True))], "day-two")
        historical = view["last_daily_observations"]["recipe.1"]["daily_cap_reached"]
        self.assertTrue(historical["value"])
        self.assertIsNone(historical["game_day"])
        self.assertNotIn("daily_cap_reached", view["dishes"]["recipe.1"])

    async def test_newer_cap_flag_without_a_count_only_allows_a_trial(self):
        async def record(report_id, minute, **dish):
            await server.mcp.call_tool("record_cooking_report", {"report": {
                **ROLE, "report_id": report_id, "observed_at": f"2026-03-01T10:{minute:02}:00Z",
                "game_day": "day-one", "chef_level": 6, "dishes": {"recipe.2": dish},
            }})

        async def tea_plan():
            _, answer = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "game_day": "day-one"})
            rotation = answer["rotations"]["proficiency_first"]["actions"]
            return next(row["crafts"] for row in rotation if row["recipe_id"] == "recipe.2")

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**ROLE, "recipe_id": "recipe.2", "name": "Sample Tea", "mark": "learned", "observed_at": STAMP}
            ]})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 12}, "observed_at": STAMP})
            await record("three-left", 0, remaining_today=3)
            self.assertEqual(await tea_plan(), 3)
            await record("below-cap", 5, daily_cap_reached=False)
            self.assertEqual(await tea_plan(), 1)
            await record("two-left", 10, remaining_today=2)
            self.assertEqual(await tea_plan(), 2)

    async def test_a_level_reached_just_now_needs_no_exact_time(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            before = datetime.now(UTC)
            await server.mcp.call_tool("record_cooking_report", {"report": {**ROLE, "report_id": "level", "chef_level": 7}})
            saved, = server.list_cooking_reports(**ROLE)["reports"]
            self.assertEqual(saved["chef_level"], 7)
            self.assertTrue(before <= datetime.fromisoformat(saved["observed_at"]) <= datetime.now(UTC))
            with self.assertRaisesRegex(Exception, "capture time"):
                await server.mcp.call_tool("record_cooking_report", {"report": {
                    **ROLE, "report_id": "screen", "chef_level": 8, "source": "screenshot"}})

    async def test_disagreeing_daily_reports_only_pause_the_affected_dish(self):
        async def record(report_id, minute, **dish):
            await server.mcp.call_tool("record_cooking_report", {"report": {
                **ROLE, "report_id": report_id, "source": "screenshot", "observed_at": f"2026-03-01T10:{minute:02}:00Z",
                "game_day": "day-one", "chef_level": 6, "dishes": {"recipe.2": dish},
            }})

        async def plan(day="day-one"):
            _, answer = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "game_day": day})
            tea = next(row for row in answer["candidates"] if row["recipe_id"] == "recipe.2")
            rotations = [{row["recipe_id"]: row["crafts"] for row in choice["actions"]}
                         for choice in answer["rotations"].values()]
            return tea, rotations

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**ROLE, "recipe_id": "recipe.2", "name": "Sample Tea", "mark": "learned", "observed_at": STAMP}
            ]})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 12}, "observed_at": STAMP})
            await record("capped", 0, daily_cap_reached=True)
            await record("open", 0, daily_cap_reached=False)
            flags = await plan()
            await record("two-left", 5, remaining_today=2)
            await record("none-left", 5, remaining_today=0)
            counts = await plan()
            await record("capped-again", 10, daily_cap_reached=True)
            await record("one-left", 10, remaining_today=1)
            mixed = await plan()
            await record("newer", 15, remaining_today=2)
            restored = await plan()
            tomorrow = await plan("day-two")

        for (tea, rotations), ids in [(flags, {"capped", "open"}), (counts, {"two-left", "none-left"}),
                                      (mixed, {"capped-again", "one-left"})]:
            self.assertEqual(tea["when"], "check_daily_limit")
            self.assertEqual(set(tea["daily_limit_check"]["report_ids"]), ids)
            self.assertIsNone(tea["remaining_proficiency_cooks"])
            for rotation in rotations:
                self.assertNotIn("recipe.2", rotation)
                self.assertIn("recipe.1", rotation)
        self.assertEqual(restored[0]["when"], "today_check")
        self.assertEqual(restored[1][0]["recipe.2"], 2)
        self.assertEqual(tomorrow[1][0]["recipe.2"], 1)

    async def test_dishes_one_ingredient_away_come_grouped_by_what_to_get(self):
        lines = {"recipe.1": "Grains + Fish", "recipe.2": "Grains + Fish", "recipe.3": "Grains + Milk + Milk", "recipe.4": "Grains + Egg"}

        async def fixture(path, **params):
            answer = await public_fixture(path, **params)
            if path == "/recipe":
                answer["data"] = [{**row, "extra": [{"label": {"eng": "Ingredients"}, "value": {"eng": lines[row["id"]]}}]}
                                  for row in ENTRIES]
            elif path == "/forage":
                answer["data"] = [{**answer["data"][0], "countsAs": [{"name": {"eng": "Grains"}}]}]
            return answer

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=fixture):
            _, empty = await server.mcp.call_tool("find_dishes_from_my_bag", {**ROLE, "one_ingredient_away": True})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 3}, "observed_at": STAMP})
            await server.mcp.call_tool("record_cooking_report", {"report": {**ROLE, "report_id": "level", "observed_at": STAMP,
                                                                            "chef_level": 6}})
            _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", {**ROLE, "one_ingredient_away": True})
            _, other = await server.mcp.call_tool("find_dishes_from_my_bag", {**ROLE, "one_ingredient_away": True, "cookware": "Oven"})

        self.assertNotIn("one_ingredient_away", empty)
        self.assertEqual(menu["dishes_one_away"], 3)
        fish, egg = menu["one_ingredient_away"]
        self.assertEqual((fish["get_one"], fish["opens"], [dish["name"] for dish in fish["dishes"]]),
                         ("Fish", 2, ["Sample Soup", "Sample Tea"]))
        # Future Pie needs Chef Level 7, so the egg opens nothing yet.
        self.assertEqual((egg["get_one"], egg["opens"], egg["dishes"], egg["above_chef_level"]), ("Egg", 0, [], 1))
        self.assertEqual(other["one_ingredient_away"], [])
        self.assertTrue(menu["menu"]["one_ingredient_away"])

    async def test_later_recipe_mark_stays_out_of_both_cooking_rotations(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**ROLE, "recipe_id": "recipe.1", "name": "Sample Soup", "mark": "learned",
                 "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()}
            ]})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 7}, "observed_at": STAMP})
            await server.mcp.call_tool("record_cooking_report", {"report": {**ROLE, "report_id": "level",
                "observed_at": STAMP, "chef_level": 6}})
            _, answer = await server.mcp.call_tool("plan_cooking_progress", ROLE)
            _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", {**ROLE, "learned_only": True})
            _, quest = await server.mcp.call_tool("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Soup"})

        self.assertEqual(answer["known_learned_ids"], [])
        self.assertEqual(answer["future_recipe_marks"][0]["recipe_id"], "recipe.1")
        self.assertEqual(menu["status"], "needs_learned_recipes")
        self.assertEqual(menu["future_recipe_marks"], answer["future_recipe_marks"])
        self.assertEqual(quest["matches"][0]["learned_evidence"]["state"], "pending")
        for rotation in answer["rotations"].values():
            self.assertNotIn("recipe.1", [row["recipe_id"] for row in rotation["actions"]])

    async def test_cooking_reports_dated_after_the_plan_wait_for_their_capture(self):
        now = datetime.now(UTC)
        later = now + timedelta(seconds=90)

        async def plan():
            _, answer = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "game_day": "day-one"})
            _, quest = await server.mcp.call_tool("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Soup"})
            return answer, quest["matches"][0]["recipe"]

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**ROLE, "recipe_id": "recipe.1", "name": "Sample Soup", "mark": "learned", "observed_at": STAMP}
            ]})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 7}, "observed_at": STAMP})
            await server.mcp.call_tool("record_cooking_report", {"report": {
                **ROLE, "report_id": "locked", "observed_at": STAMP, "chef_level": 6, "locked_cookware": ["Cooking Pot"],
            }})
            await server.mcp.call_tool("record_cooking_report", {"report": {
                **ROLE, "report_id": "later", "observed_at": later.isoformat(), "chef_level": 8, "cookware": ["Cooking Pot"],
                "game_day": "day-one", "repeat_xp_cap_reached": True,
                "dishes": {"recipe.2": {"proficiency_percent": 60, "remaining_today": 0}},
            }})
            with patch.object(cooking_progress, "datetime", wraps=datetime) as planner_time:
                planner_time.now.return_value = now
                before, earlier_quest = await plan()
                planner_time.now.return_value = later
                after, later_quest = await plan()
            _, saved = await server.mcp.call_tool("list_cooking_reports", ROLE)

        self.assertEqual(before["report"]["facts"]["chef_level"]["value"], 6)
        self.assertEqual(before["report"]["future_reports"][0]["report_id"], "later")
        self.assertNotIn("recipe.2", before["report"]["dishes"])
        self.assertIsNone(before["repeat_xp_cap_reached"])
        self.assertEqual(earlier_quest["cookware_evidence"]["value"], "locked")
        self.assertEqual(before["rotations"]["proficiency_first"]["actions"], [])
        self.assertEqual(after["report"]["facts"]["chef_level"]["value"], 8)
        self.assertEqual(after["observed_tier_3_or_higher"], ["recipe.2"])
        self.assertTrue(after["repeat_xp_cap_reached"])
        self.assertEqual(later_quest["cookware_evidence"]["value"], "available")
        self.assertEqual(after["rotations"]["proficiency_first"]["actions"][0]["recipe_id"], "recipe.1")
        self.assertEqual({row["report_id"] for row in saved["reports"]}, {"locked", "later"})

    async def test_cookware_progress_uses_newer_reports_for_the_same_appliance(self):
        async def record(report_id, minute, **facts):
            await server.mcp.call_tool("record_cooking_report", {"report": {
                **ROLE, "report_id": report_id, "observed_at": f"2026-03-01T10:{minute:02}:00Z", **facts,
            }})

        async def plan():
            _, answer = await server.mcp.call_tool("plan_cooking_progress", ROLE)
            soup = next(row for row in answer["candidates"] if row["recipe_id"] == "recipe.1")
            return soup, [action["recipe_id"] for action in answer["rotations"]["proficiency_first"]["actions"]]

        async def quest():
            _, answer = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": "Sample Congee", "order_reward_dough": 20,
            })
            return answer["matches"][0]["recipe"]

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**ROLE, "recipe_id": "recipe.1", "name": "Sample Soup", "mark": "learned", "observed_at": STAMP}
            ]})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 7}, "observed_at": STAMP})
            await record("pot-locked", 0, chef_level=6, locked_cookware=["Cooking Pot"])
            await record("oven", 5, cookware=["Oven"])
            locked, locked_dishes = await plan()
            locked_quest = await quest()
            await record("pot-available", 10, cookware=["cooking pot"])
            opened, opened_dishes = await plan()
            await record("pot-conflict", 10, locked_cookware=["Cooking Pot"])
            conflict, conflict_dishes = await plan()
            conflict_quest = await quest()
            await record("pot-rechecked", 15, cookware=["Cooking Pot"])
            checked, checked_dishes = await plan()
            checked_quest = await quest()

        self.assertEqual(locked["when"], "check_unlock")
        self.assertNotIn("recipe.1", locked_dishes)
        self.assertEqual(locked_quest["cookware_evidence"]["value"], "locked")
        self.assertIn("cookware_action", locked_quest)
        self.assertEqual(locked_quest["order_reward_comparison"]["difference_before_other_costs"], 8)
        self.assertEqual(opened["when"], "today_check")
        self.assertEqual(opened["cookware_evidence"]["report_id"], "pot-available")
        self.assertIn("recipe.1", opened_dishes)
        self.assertEqual(conflict["when"], "check_unlock")
        self.assertIsNone(conflict["cookware_evidence"]["value"])
        self.assertEqual(set(conflict["cookware_evidence"]["conflicting_reports"]), {"pot-available", "pot-conflict"})
        self.assertNotIn("recipe.1", conflict_dishes)
        self.assertIsNone(conflict_quest["cookware_evidence"]["value"])
        self.assertIn("cookware_action", conflict_quest)
        self.assertEqual(checked["when"], "today_check")
        self.assertIn("recipe.1", checked_dishes)
        self.assertEqual(checked_quest["cookware_evidence"]["value"], "available")
        self.assertNotIn("cookware_action", checked_quest)

    async def test_rotation_waits_for_matching_unlocked_recipe_cards(self):
        wrong_card = True

        async def catalogue_cards(path, **params):
            if wrong_card and path == "/recipe/dish-3":
                return await public_fixture("/recipe/dish-1", **params)
            return await public_fixture(path, **params)

        async def mark_tea(mark, stamp):
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**ROLE, "recipe_id": "recipe.2", "name": "Sample Tea", "mark": mark, "observed_at": stamp},
            ]})

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=catalogue_cards):
            await server.mcp.call_tool("record_cooking_report", {"report": {
                **ROLE, "report_id": "level", "chef_level": 6, "observed_at": STAMP,
            }})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 5}, "observed_at": STAMP})
            await mark_tea("locked", STAMP)
            _, before = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "set_aside": {"forage.1": 1}})
            wrong_card = False
            await mark_tea("learned", "2026-03-01T10:01:00Z")
            _, after = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "set_aside": {"forage.1": 1}})

        candidates = {row["recipe_id"]: row for row in before["candidates"]}
        with self.subTest(evidence="reported lock"):
            self.assertEqual(candidates["recipe.2"]["recipe_evidence"]["recipe_book"]["mark"], "locked")
            self.assertEqual(candidates["recipe.2"]["when"], "check_unlock")
        with self.subTest(evidence="mismatched detail"):
            self.assertEqual(candidates["recipe.3"]["detail_status"], "recipe_card_mismatch")
            self.assertEqual(candidates["recipe.3"]["stock_status"], "incomplete_recipe")
            self.assertEqual(candidates["recipe.3"]["when"], "check_unlock")
        for rotation in before["rotations"].values():
            self.assertEqual([row["recipe_id"] for row in rotation["actions"]], ["recipe.1"])
            self.assertEqual(rotation["allocated_counts"], {"forage.1": 1})
        for rotation in after["rotations"].values():
            self.assertEqual({row["recipe_id"] for row in rotation["actions"]}, {"recipe.1", "recipe.2", "recipe.3"})
            self.assertEqual(rotation["allocated_counts"], {"forage.1": 4})

    async def test_harvest_and_forage_leads_find_a_dish_before_paging(self):
        async def harvest_catalogue(path, **params):
            if path == "/crop":
                return {"status": "ok", "data": [{"id": "crop.1", "cooksInto": [{"id": "recipe.12"}]}]}
            if path == "/forage":
                return {"status": "ok", "data": [{"id": "forage.1", "cooksInto": PAGED_ENTRIES}]}
            if path == "/recipe":
                return {"status": "ok", "data": PAGED_ENTRIES}
            result = await paged_catalogue(path, **params)
            if path.startswith("/recipe/"):
                fruit = "crop.1" if path == "/recipe/dish-12" else "crop.2"
                result["data"]["dish"]["slots"].append({"label": "Fruit", "qty": 1, "options": [
                    {"fits": [{"id": fruit, "name": "Sample Fruit"}]}]})
            return result

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=harvest_catalogue) as lookup:
            await server.mcp.call_tool("record_cooking_report", {"report": REPORT})
            await server.mcp.call_tool("record_bag_counts", {
                **ROLE, "counts": {"crop.1": 2, "forage.1": 2}, "observed_at": STAMP})
            args = {**ROLE, "set_aside": {"crop.1": 1, "forage.1": 1}}
            _, plan = await server.mcp.call_tool("plan_cooking_progress", args)
            self.assertEqual({row["item_id"] for row in plan["pantry_reference"]}, {"crop.1", "forage.1"})
            sent = [str(call) for call in lookup.await_args_list]
            self.assertFalse([call for call in sent if "crop.1" in call or "forage.1" in call])
            rotation = plan["rotations"]["discovery_first"]
            self.assertEqual([row["recipe_id"] for row in rotation["actions"]], ["recipe.12"])
            self.assertEqual(rotation["allocated_counts"], {"crop.1": 1, "forage.1": 1})
            _, reserved = await server.mcp.call_tool("plan_cooking_progress", {
                **ROLE, "set_aside": {"crop.1": 2, "forage.1": 1}})
            self.assertEqual([row["item_id"] for row in reserved["pantry_reference"]], ["forage.1"])
            self.assertNotIn("crop.1", reserved["rotations"]["discovery_first"]["allocated_counts"])
            self.assertEqual({row["item_id"]: row["quantity"] for row in server.dated_ingredient_counts(**ROLE)["counts"]},
                             {"crop.1": 2, "forage.1": 2})

    async def test_the_plan_counts_a_stack_the_card_does_not_name_and_stays_short(self):
        berries = [{"id": f"forage.{100 + i}", "slug": f"berry-{i}", "kind": "forage", "name": {"eng": f"Berry {i}"},
                    "sellPrice": {"value": i + 1}, "countsAs": [{"key": "fruit"}]} for i in range(40)]
        strawberry = {"id": "crop.5", "slug": "strawberry", "kind": "crop", "name": {"eng": "Strawberry"},
                      "sellPrice": {"value": 24}, "countsAs": [{"key": "fruit"}]}

        async def fruit_catalogue(path, **params):
            if path in ("/crop", "/forage"):
                return {"status": "ok", "source": catalogue.SOURCE, "data": [strawberry] if path == "/crop" else berries}
            if path == "/recipe":
                return {"status": "ok", "source": catalogue.SOURCE, "data": ENTRIES}
            result = await public_fixture(path, **params)
            if path == "/recipe/dish-1":
                example = berries[0]
                result["data"]["dish"]["slots"] = [{"label": "Fruit", "qty": 1, "grade": None, "options": [{
                    "classKey": "fruit", "count": 41, "partial": False,
                    "fits": [{"kind": "forage", "id": example["id"], "name": example["name"], "sellPrice": 1}]}]}]
            return result

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=fruit_catalogue):
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**ROLE, "recipe_id": "recipe.1", "name": "Sample Soup", "mark": "learned", "observed_at": STAMP}]})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"crop.5": 5}, "observed_at": STAMP})
            _, answer = await server.mcp.call_tool("plan_cooking_progress", ROLE)
        soup = next(row for row in answer["candidates"] if row["recipe_id"] == "recipe.1")
        self.assertEqual(soup["stock_status"], "covered_by_recorded_counts")
        line, = soup["ingredients"]
        self.assertEqual((line["slot"], line["held"], line["more_fits"]), ("Fruit", ["Strawberry [crop.5] ×5 · use 1"], 37))
        self.assertEqual(line["cheap_options"], ["Berry 0", "Berry 1", "Berry 2"])
        self.assertNotIn("more_may_fit", line)
        self.assertEqual({row["recipe_id"] for row in answer["rotations"]["proficiency_first"]["actions"]}, {"recipe.1"})

    async def test_only_the_leading_dishes_spell_out_their_slots(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=paged_catalogue):
            await server.mcp.call_tool("record_cooking_report", {"report": REPORT})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 3}, "observed_at": STAMP})
            _, answer = await server.mcp.call_tool("plan_cooking_progress", ROLE)
        rows = answer["candidates"]
        self.assertGreater(len(rows), cooking_progress.DETAILED_DISHES)
        for index, row in enumerate(rows):
            self.assertEqual("ingredients" in row, index < cooking_progress.DETAILED_DISHES)
            self.assertEqual("slots_still_unfilled" in row, index >= cooking_progress.DETAILED_DISHES)
            self.assertNotIn("requirements", row)
        self.assertIn(str(cooking_progress.DETAILED_DISHES), answer["candidate_detail"])

    async def test_a_fully_reserved_stack_keeps_its_recount_after_a_gift(self):
        reserves = {"forage.1": 3}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_cooking_report", {"report": REPORT})
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 3}, "observed_at": STAMP})
            await server.mcp.call_tool("record_neighbor_visit", {
                **ROLE, "name": "Rose", "visited_at": "2026-03-01T10:01:00Z", "gift": "forage.1"})
            _, rotation = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "set_aside": reserves})
            _, quest = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": "Sample Congee", "set_aside": reserves})
            _, recipe = await server.mcp.call_tool("plan_recipe_from_journal", {**ROLE, "slug": "dish-3", "set_aside": reserves})
            _, corrected = await server.mcp.call_tool("plan_recipe_from_journal", {
                **ROLE, "slug": "dish-3", "set_aside": reserves, "counts_for_this_check": {"forage.1": 2}})
        for checks in (rotation["reserve_checks"], quest["reserve_checks"], recipe["stock_comparison"]["reserve_checks"]):
            check = checks["forage.1"]
            self.assertEqual((check["requested"], check["counted"]), (3, 3))
            self.assertNotIn("shortfall", check)
            self.assertIn("A reported gift may have used that stack", check["recount"]["action"])
        # The dish itself says which stack to count again, rather than calling it missing or something to buy.
        lines = [line for dish in rotation["candidates"] for line in dish.get("ingredients", []) if "recount_first" in line]
        self.assertTrue(lines)
        self.assertIn("×3 before a reported gift", lines[0]["recount_first"][0])
        self.assertNotIn("Sample Grain", lines[0].get("cheap_options", []))
        self.assertEqual(corrected["stock_comparison"]["reserve_checks"],
                         {"forage.1": {"requested": 3, "counted": 2, "shortfall": 1}})

    async def test_a_described_quest_dish_matches_its_words_in_any_order(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            _, found = await server.mcp.call_tool("resolve_quest_dish", {**ROLE, "dish_clue": "a congee of samples, please"})
            _, single = await server.mcp.call_tool("resolve_quest_dish", {**ROLE, "dish_clue": "anything with a sample in it"})
        self.assertEqual(found["matches"][0]["name"], "Sample Congee")
        self.assertFalse(found["matches"][0]["exact_name"])
        self.assertEqual(single["status"], "no_matches")

    async def test_an_ingredient_finds_titles_when_no_dish_is_named(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            _, found = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": "he wants something with congee in it", "ingredient_clue": "congee"})
        self.assertEqual(found["matches"][0]["name"], "Sample Congee")
        self.assertFalse(found["matches"][0]["exact_name"])

    async def test_a_quest_that_names_only_ingredients_lists_dishes_with_a_slot_for_each(self):
        def named(eng, deu):
            return {"eng": eng, "deu": deu}

        def food(item_id, eng, deu, *groups):
            return {"id": item_id, "name": named(eng, deu), "countsAs": [{"name": named(*group)} for group in groups]}

        def dish(number, eng, deu, line, zeile):
            return {"id": f"recipe.{number}", "kind": "recipe", "slug": f"dish-{number}", "name": named(eng, deu),
                    "extra": [{"label": named("Ingredients", "Zutaten"), "value": named(line, zeile)},
                              {"label": named("Cooked in", "Zubereitet in"), "value": named("Oven", "Ofen")}]}

        vegetables = ("Vegetables", "Gemüse")
        dishes = [dish(1, "Golden Rice", "Goldreis", "Egg + Vegetables + Rice (Stellar)", "Ei + Gemüse + Reis (Stellar)"),
                  dish(2, "Red Stew", "Roter Eintopf", "Tomato + Fish", "Tomate + Fisch"),
                  dish(3, "Veggie Bowl", "Gemüseschale", "Vegetables + Fish", "Gemüse + Fisch"),
                  dish(4, "Egg Cup", "Eierbecher", "Egg", "Ei")]
        tables = {"/recipe": dishes, "/crop": [food("crop.1", "Tomato", "Tomate", ("Tomato", "Tomate"), vegetables),
                                                food("crop.2", "Leek", "Lauch", vegetables)],
                  "/forage": [food("forage.9", "Egg", "Ei", ("Egg", "Ei"))],
                  "/critter": [{"id": "critter.1", "name": named("Pond Carp", "Teichkarpfen"),
                                "creatureClass": named("Freshwater Fish", "Süßwasserfisch"),
                                "extra": [{"label": named("Habitat", "Lebensraum"),
                                           "value": named("Sample Pond", "Beispielteich")}]}]}

        async def public(path, **params):
            if path in tables:
                return {"status": "ok", "source": catalogue.SOURCE, "data": tables[path]}
            if path == "/search-index":
                return {"status": "ok", "source": catalogue.SOURCE, "data": [
                    {**{key: row[key] for key in ("id", "kind", "slug")}, "name": row["name"][params["lang"]]} for row in dishes]}
            return await public_fixture(path, entries=[{**row, "name": row["name"]["eng"]} for row in dishes], **params)

        async def ask(clue, foods=None, language="eng"):
            _, answer = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": clue, "language": language, **({"ingredient_clue": foods} if foods else {})})
            return answer

        def titles(answer):
            return [row["name"] for row in answer["by_ingredients"]["dishes"]]

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public):
            in_words = await ask("something with eggs and tomatoes")
            in_german = await ask("etwas mit beidem", ["Ei", "Tomate"], "deu")
            with_fish = await ask("a fish dish", ["tomato", "fish"])
            fish_group = await ask("etwas mit Fisch", ["Fisch"], "deu")
            no_dish = await ask("all of it", ["egg", "fish"])
            unknown = await ask("sparkly", ["moon dust", "egg"])
            alone = await ask("egg")
            titled = await ask("Red Stew", ["egg"])

        # A tomato is one of the vegetables, so the rice has a slot for both foods.
        self.assertEqual(titles(in_words), ["Golden Rice"])
        self.assertTrue(in_words["matches"][0]["takes_named_ingredients"])
        self.assertEqual(titles(in_german), ["Goldreis"])
        self.assertEqual(in_german["by_ingredients"]["dishes"][0]["ingredients"], "Ei + Gemüse + Reis (Stellar)")
        self.assertEqual(set(titles(fish_group)), {"Roter Eintopf", "Gemüseschale"})
        self.assertEqual(fish_group["by_ingredients"]["where_to_get_ingredients"]["Fisch"][0]["name"], "Teichkarpfen")
        self.assertEqual(in_german["by_ingredients"]["dishes"][0]["cooked_in"], "Ofen")
        # The dish that names the tomato comes before the one that takes any vegetable.
        self.assertEqual(titles(with_fish), ["Red Stew", "Veggie Bowl"])
        self.assertEqual(no_dish["by_ingredients"]["total"], 0)
        self.assertEqual(no_dish["by_ingredients"]["no_dish_takes_all"]["egg"]["closest"][0]["name"], "Egg Cup")
        self.assertEqual(unknown["by_ingredients"]["not_recognised"], ["moon dust"])
        self.assertEqual(titles(unknown), ["Egg Cup", "Golden Rice"])
        self.assertNotIn("Veggie Bowl", [row["name"] for row in alone["matches"]])
        self.assertNotIn("by_ingredients", titled)

    async def test_explicit_reserves_separate_recorded_shortfalls_from_unknown_stock(self):
        reserves = {"forage.1": 4, "material.2": 1, "material.3": 2, "material.4": 0}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_cooking_report", {"report": REPORT})
            await server.mcp.call_tool("record_bag_counts", {
                **ROLE, "counts": {"forage.1": 3, "material.2": 0}, "observed_at": STAMP})
            _, rotation = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "set_aside": reserves})
            _, quest = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": "Sample Congee", "set_aside": reserves, "order_reward_dough": 20})
            _, preview = await server.mcp.call_tool("plan_recipe_from_journal", {
                **ROLE, "slug": "dish-3", "set_aside": reserves, "counts_for_this_check": {"forage.1": 5}})
            self.assertEqual(server.dated_ingredient_counts(**ROLE)["counts"][0]["quantity"], 3)
        expected = {"forage.1": {"requested": 4, "counted": 3, "shortfall": 1},
                    "material.2": {"requested": 1, "counted": 0, "shortfall": 1},
                    "material.3": {"requested": 2, "action": ANY}}
        self.assertEqual(rotation["reserve_checks"], expected)
        self.assertEqual(quest["reserve_checks"], expected)
        self.assertEqual(quest["matches"][0]["recipe"]["stock_comparison"]["reserve_checks"], {"forage.1": expected["forage.1"]})
        self.assertNotIn("reserve_checks", preview["stock_comparison"])
        self.assertEqual(preview["stock_comparison"]["slots"][0]["use"], {"forage.1": 1})
        self.assertTrue(all(not page["actions"] for page in rotation["rotations"].values()))

    async def test_future_pantry_count_waits_for_the_observation_across_cooking_tools(self):
        now = datetime.now(UTC).replace(microsecond=0)
        later = now + timedelta(seconds=90)
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await server.mcp.call_tool("record_cooking_report", {"report": REPORT})
            await server.mcp.call_tool("record_bag_counts", {
                **ROLE, "counts": {"forage.1": 7}, "observed_at": later.isoformat()})
            _, plan = await server.mcp.call_tool("plan_cooking_progress", {**ROLE, "game_day": "day-one"})
            _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", ROLE)
            _, quest = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": "Sample Congee", "set_aside": {"forage.1": 6}, "order_reward_dough": 20})
            args = {**ROLE, "slug": "dish-3"}
            _, recipe = await server.mcp.call_tool("plan_recipe_from_journal", args)
            _, check = await server.mcp.call_tool("plan_recipe_from_journal", {
                **args, "counts_for_this_check": {"forage.1": 1}})
            _, session = await server.mcp.call_tool("plan_crafting_session", {
                **ROLE, "crafts_by_recipe": {"dish-2": 1, "dish-3": 1}})
            self.assertEqual(server.dated_ingredient_counts(**ROLE)["counts"][0]["quantity"], 7)

        for rotation in plan["rotations"].values():
            self.assertEqual(rotation["actions"], [])
        self.assertEqual(plan["pantry_reference"], [])
        self.assertEqual(menu["status"], "needs_bag_counts")
        match = quest["matches"][0]["recipe"]
        self.assertIsNone(match["order_reward_comparison"]["difference_before_other_costs"])
        self.assertEqual(session["stock_comparison"]["allocated_counts"], {})
        for result in (plan, menu, quest, recipe["stock_comparison"], session["stock_comparison"]):
            self.assertEqual([row["item_id"] for row in result["future_counts"]], ["forage.1"])
        self.assertEqual(recipe["stock_comparison"]["status"], "check_unrecorded_counts")
        self.assertEqual(check["stock_comparison"]["status"], "covered_by_recorded_counts")
        self.assertEqual(check["stock_comparison"]["records_used"][0]["source"], "this_check")
        self.assertNotIn("future_counts", check["stock_comparison"])

    async def test_day_only_gift_requires_a_recount_for_cooking_and_quest_rewards(self):
        async def call(tool, args):
            result = await server.mcp.call_tool(tool, {**ROLE, **args})
            return result[1] if isinstance(result, tuple) else json.loads(result[0].text)

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=public_fixture):
            await call("record_bag_counts", {"counts": {"forage.1": 3}, "observed_at": STAMP})
            await call("record_neighbor_visit", {"name": "Vale", "gift": "Sample Grain", "gifted_on": "2026-03-01",
                                                 "time_zone": "Europe/Berlin"})
            recipe = await call("plan_recipe_from_journal", {"slug": "dish-3"})
            check = await call("plan_recipe_from_journal", {"slug": "dish-3", "counts_for_this_check": {"forage.1": 1}})
            menu = await call("find_dishes_from_my_bag", {})
            session = await call("plan_crafting_session", {"crafts_by_recipe": {"dish-2": 2}})
            quest = await call("resolve_quest_dish", {"dish_clue": "Sample Congee", "order_reward_dough": 20})
            self.assertEqual(server.dated_ingredient_counts(**ROLE)["counts"][0]["quantity"], 3)
            await call("record_bag_counts", {"counts": {"forage.1": 3}, "observed_at": "2026-03-01T23:00:00Z"})
            recounted = await call("resolve_quest_dish", {"dish_clue": "Sample Congee", "order_reward_dough": 20})

        stock = recipe["stock_comparison"]
        warning, = stock["recount_before_cooking"]
        self.assertEqual(warning["item_id"], "forage.1")
        self.assertTrue(warning["order_uncertain"])
        self.assertEqual(warning["time_zone"], "Europe/Berlin")
        self.assertNotIn("gifted_at", warning)
        self.assertNotIn("recount_before_cooking", check["stock_comparison"])
        self.assertNotIn("smaller_batches", session["stock_comparison"])
        self.assertEqual({row["stock_status"] for row in menu["dishes"]}, {"check_recent_gifts"})
        self.assertIsNone(quest["matches"][0]["recipe"]["order_reward_comparison"]["difference_before_other_costs"])
        self.assertEqual(recounted["matches"][0]["recipe"]["order_reward_comparison"]["difference_before_other_costs"], 8)

    async def test_report_and_shared_rotation_across_mcp_restarts(self):
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=[str(Path(__file__).resolve())],
                                           env={"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""})
            for visit in range(2):
                async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                    initial = await client.initialize()
                    self.assertIn("plan_cooking_progress", initial.instructions)

                    async def call(name, args):
                        result = await client.call_tool(name, args)
                        self.assertFalse(result.isError, result.content)
                        return result.structuredContent

                    if visit == 0:
                        marks = await call("compare_recipe_book", {**ROLE, "observed_at": STAMP,
                            "marks": {"Sample Soup": "learned", "Sample Tea": "learned", "Sample Congee": "unknown"}})
                        await call("record_recipe_book", {"entries": marks["recipe_book_entries"]})
                        await call("record_bag_counts", {**ROLE, "counts": {"forage.1": 7}, "observed_at": STAMP})
                        self.assertEqual((await call("record_cooking_report", {"report": REPORT}))["status"], "recorded")
                    else:
                        plan = await call("plan_cooking_progress", {**ROLE, "game_day": "day-one", "set_aside": {"forage.1": 2}})
                        self.assertEqual([row["level"] for row in plan["milestones"]], [7, 8])
                        self.assertEqual(plan["gate_progress"]["level_8"]["remaining_from_report"], 7)
                        self.assertEqual([row["recipe_id"] for row in plan["later_reset"]], ["recipe.1"])
                        for rotation in plan["rotations"].values():
                            self.assertEqual(rotation["allocated_counts"], {"forage.1": 5})
                            self.assertEqual({row["recipe_id"]: row["crafts"] for row in rotation["actions"]},
                                             {"recipe.2": 2, "recipe.3": 1})
                        self.assertEqual(plan["future_discoveries"]["dishes"][0]["recipe_id"], "recipe.4")
                        later = await call("plan_cooking_progress", {**ROLE, "game_day": "day-two"})
                        self.assertEqual(later["later_reset"], [])
                        quest = await call("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Conge",
                            "memo_query": "A Bowl of Congee", "ingredient_clue": "Grain", "order_reward_dough": 20})
                        match = quest["matches"][0]
                        self.assertEqual(match["recipe_id"], "recipe.3")
                        self.assertFalse(match["exact_name"])
                        self.assertTrue(match["named_in_memo"])
                        self.assertEqual(match["recipe"]["station"], "Cooking Pot")
                        self.assertEqual(match["recipe"]["requirements"][0]["grade"], "Normal")
                        self.assertEqual(match["recipe"]["order_reward_comparison"]["difference_before_other_costs"], 8)
                        self.assertEqual(match["learned_evidence"], "unrecorded")
                        self.assertNotIn("clue_conflict", quest)
                        conflicting = await call("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Tea",
                            "memo_query": "A Bowl of Congee", "order_reward_dough": 20, "set_aside": {"forage.1": 6}})
                        self.assertEqual(conflicting["clue_conflict"]["exact_name_matches"], [{"recipe_id": "recipe.2", "name": "Sample Tea"}])
                        self.assertEqual(conflicting["clue_conflict"]["memo_matches"], [{"recipe_id": "recipe.3", "name": "Sample Congee"}])
                        tea, congee = conflicting["matches"][:2]
                        self.assertTrue(tea["exact_name"])
                        self.assertTrue(congee["named_in_memo"])
                        self.assertIsNone(tea["recipe"]["order_reward_comparison"]["listed_raw_sell_value"])
                        self.assertEqual(congee["recipe"]["order_reward_comparison"]["listed_raw_sell_value"], 12)
                        await call("record_cooking_report", {"report": {
                            **ROLE, "report_id": "second", "observed_at": STAMP, "game_day": "day-one",
                            "dishes": {"recipe.2": {"daily_cap_reached": True}},
                        }})
                        conflict = await call("plan_cooking_progress", {**ROLE, "game_day": "day-one"})
                        tea = next(row for row in conflict["candidates"] if row["recipe_id"] == "recipe.2")
                        self.assertEqual(tea["daily_limit_check"]["report_ids"], ["first", "second"])
                        for rotation in conflict["rotations"].values():
                            self.assertEqual([row["recipe_id"] for row in rotation["actions"]], ["recipe.3"])
                        await call("forget_cooking_report", {**ROLE, "report_id": "second"})
                        await call("record_bag_counts", {
                            **ROLE, "counts": {"forage.1": 7}, "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                        waiting = await call("plan_cooking_progress", {**ROLE, "game_day": "day-one"})
                        self.assertEqual(waiting["rotations"]["proficiency_first"]["actions"], [])
                        self.assertEqual(waiting["future_counts"][0]["item_id"], "forage.1")
                        reserved = await call("resolve_quest_dish", {
                            **ROLE, "dish_clue": "Sample Congee", "order_reward_dough": 20, "set_aside": {"forage.1": 6}})
                        self.assertIsNone(reserved["matches"][0]["recipe"]["order_reward_comparison"]["listed_raw_sell_value"])
                        self.assertEqual(reserved["future_counts"], waiting["future_counts"])
                        self.assertEqual((await call("list_cooking_reports", {**ROLE, "server": "other"}))["reports"], [])
                        correction = {**REPORT, "learned_total": 44}
                        self.assertEqual((await call("record_cooking_report", {"report": correction}))["status"], "correction_required")
                        self.assertEqual((await call("record_cooking_report", {"report": correction, "correct": True}))["status"], "recorded")
                        self.assertEqual((await call("list_cooking_reports", ROLE))["reports"][0]["learned_total"], 44)
                        await call("forget_cooking_report", {**ROLE, "report_id": "first"})
                        self.assertEqual((await call("list_cooking_reports", ROLE))["reports"], [])
                        self.assertEqual(len((await call("list_recipe_book", ROLE))["entries"]), 2)

    async def test_real_mcp_uses_dated_cookbook_counters_across_a_reported_reset(self):
        now = datetime.now(UTC).replace(microsecond=0)
        reset = now - timedelta(hours=2)
        previous = (reset - timedelta(milliseconds=1)).isoformat()
        early_window = {"next_reset_at": (reset + timedelta(hours=5)).isoformat(), "local_timezone": "America/Los_Angeles"}
        current_window = {"next_reset_at": (reset + timedelta(days=1)).isoformat(), "local_timezone": "America/Los_Angeles"}
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=[str(Path(__file__).resolve())],
                                           env={"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""})
            async with stdio_client(params) as channels, ClientSession(*channels) as client:
                await client.initialize()

                async def call(name, args):
                    result = await client.call_tool(name, args)
                    self.assertFalse(result.isError, result.content)
                    return result.structuredContent

                book = await call("compare_recipe_book", {**ROLE, "observed_at": previous,
                    "marks": {"Sample Soup": "learned", "Sample Tea": "learned"}})
                await call("record_recipe_book", {"entries": book["recipe_book_entries"]})
                await call("record_bag_counts", {**ROLE, "counts": {"forage.1": 7}, "observed_at": previous})
                await call("record_cooking_report", {"report": {**REPORT, "observed_at": previous, "game_day": None,
                                                                 "repeat_xp_cap_reached": True}})
                before = await call("plan_cooking_progress", {**ROLE, "clock": early_window})
                self.assertEqual([row["recipe_id"] for row in before["later_reset"]], ["recipe.1"])
                self.assertTrue(before["repeat_xp_cap_reached"])

                await call("record_cooking_report", {"report": {**ROLE, "report_id": "at-reset", "source": "screenshot",
                    "observed_at": reset.isoformat(), "dishes": {"recipe.2": {"remaining_today": 1}}}})
                after = await call("plan_cooking_progress", {**ROLE, "clock": current_window})
                self.assertEqual(datetime.fromisoformat(after["cooking_reset"]["game_day_started_local"]), reset)
                self.assertEqual(after["cooking_reset"]["basis"], "player_report")
                self.assertIsNone(after["repeat_xp_cap_reached"])
                self.assertEqual(after["later_reset"], [])
                self.assertTrue(after["report"]["last_daily_observations"]["recipe.1"]["daily_cap_reached"]["value"])
                self.assertEqual(after["report"]["dishes"]["recipe.1"]["proficiency_percent"]["value"], 40)
                self.assertEqual(after["report"]["dishes"]["recipe.2"]["remaining_today"]["value"], 1)
                soup, = [row for row in after["candidates"] if row["recipe_id"] == "recipe.1"]
                self.assertTrue(soup["daily_cap_unknown"])
                self.assertTrue((await client.call_tool("plan_cooking_progress", {**ROLE, "game_day": "day-one",
                                                                                "clock": current_window})).isError)

    async def test_desktop_cooking_continuation_restarts_with_the_new_game_day(self):
        reset = datetime.now(UTC).replace(microsecond=0) - timedelta(hours=2)
        before_clock = {"next_reset_at": (reset + timedelta(hours=5)).isoformat()}
        after_clock = {"next_reset_at": (reset + timedelta(days=1)).isoformat()}
        options = {**ROLE, "target_level": 9, "set_aside": {"forage.1": 2}}
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=[str(Path(__file__).resolve()), "--paged"],
                                           env={"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""})
            async with stdio_client(params) as channels, ClientSession(*channels) as client:
                await client.initialize()

                async def call(name, args):
                    result = await client.call_tool(name, args)
                    self.assertFalse(result.isError, result.content)
                    return result.structuredContent

                await seed_paged_cooking(call, ROLE, (reset - timedelta(seconds=1)).isoformat())
                first = await call("plan_cooking_progress", {**options, "clock": before_clock})
                more = first.get("next_page") or {"offset": first["next_offset"]}
                same_day = await call("plan_cooking_progress", {**options, "clock": before_clock, **more})
                restarted = await call("plan_cooking_progress", {**options, "clock": after_clock, **more})
                no_clock = await client.call_tool("plan_cooking_progress", {**options, **more})

                self.assertEqual(first["next_offset"], 10)
                self.assertEqual([row["recipe_id"] for row in same_day["later_reset"]], ["recipe.1"])
                self.assertIsNone(same_day["next_page"])
                self.assertEqual(restarted["candidates"][0]["recipe_id"], "recipe.1")
                self.assertEqual(restarted["next_page"]["offset"], 10)
                self.assertEqual(datetime.fromisoformat(restarted["next_page"]["previous_game_day_start"]), reset)
                self.assertTrue(restarted["page_restarted"])
                self.assertEqual(restarted["target_level"], 9)
                self.assertEqual(restarted["reserved_counts"], {"forage.1": 2})
                self.assertTrue(no_clock.isError)

    def test_backup_keeps_reports_but_readings_only_omit_them(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            book = Journal(root / "original" / "companion.sqlite3")
            book.record_cooking_report(cooking_progress.CookingReport.model_validate(REPORT))
            export_player(root / "original", root / "full.json")
            packet = json.loads((root / "full.json").read_text(encoding="utf-8"))
            self.assertEqual(packet["format"], "petit-player-v23")
            restore_player(root / "full.json", root / "restored")
            self.assertEqual(Journal(root / "restored" / "companion.sqlite3").cooking_reports(**ROLE), book.cooking_reports(**ROLE))
            export_player(root / "original", root / "readings.json", readings_only=True)
            self.assertNotIn("cooking_reports", json.loads((root / "readings.json").read_text(encoding="utf-8")))

    async def test_quest_uses_the_cooking_table_teacher_for_the_exact_card(self):
        async def with_teacher(path, **params):
            result = await public_fixture(path, **params)
            if path == "/datasets/cooking":
                result["data"]["sections"].append({"id": "secret-recipes", "rows": [{
                    "dish": [{"ref": "recipe.2", "name": {"eng": "Alternate title"}}],
                    "neighbor": [{"ref": "neighbor.7", "name": {"eng": "Vale"}}]}]})
            elif path == "/recipe/dish-2":
                result["data"]["dish"]["source"] = {"type": "obtained", "text": {"eng": "Neighbor activity"}}
            return result

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=with_teacher):
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 3}, "observed_at": STAMP})
            await server.mcp.call_tool("record_cooking_report", {"report": {**ROLE, "report_id": "pot",
                "observed_at": STAMP, "locked_cookware": ["Cooking Pot"]}})
            await server.mcp.call_tool("record_recipe_book", {"entries": [{**ROLE, "recipe_id": "recipe.2",
                "name": "Sample Tea", "mark": "locked", "observed_at": STAMP}]})
            _, answer = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": "Sample Te", "ingredient_grade": "Normal",
                "set_aside": {"forage.1": 1}, "order_reward_dough": 30})
            tea = answer["matches"][0]
            self.assertEqual(tea["recipe_id"], "recipe.2")
            self.assertEqual(tea["listed_recipe_teachers"][0]["id"], "neighbor.7")
            self.assertEqual(tea["listed_recipe_teachers"][0]["name"], "Vale")
            self.assertEqual(tea["learned_evidence"]["state"], "locked")
            self.assertIn("Unlock", tea["recipe"]["cookware_action"])
            self.assertEqual(tea["recipe"]["order_reward_comparison"]["difference_before_other_costs"], 6)
            self.assertTrue(all("listed_recipe_teachers" not in row for row in answer["matches"][1:]))
            _, short = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": "Sample Tea", "set_aside": {"forage.1": 2}, "order_reward_dough": 30})
            self.assertIsNone(short["matches"][0]["recipe"]["order_reward_comparison"]["listed_raw_sell_value"])

    async def test_quest_dish_uses_memo_titles_and_explicit_requirements(self):
        async def catalogue_with_memos(path, **params):
            if path != "/datasets/quests":
                return await public_fixture(path, **params)
            return {"status": "ok", "source": catalogue.SOURCE, "data": {"sections": [
                {"id": "neighbor-memos", "rows": [
                    {"memo": "Brew a pot of Sample Tea", "neighbor": [{"name": "Sample Soup"}]},
                    {"memo": "Dinner Bell", "unlock": "Prepare Sample Congee."}]},
                {"id": "feature-unlocks", "rows": [
                    {"feature": "Sample Soup Club", "unlock": 'Finish the memo "Dinner Bell"'}]}]}}

        async def lookup(title, clue="Sample"):
            _, result = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": clue, "memo_query": title})
            return result

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=catalogue_with_memos):
            tea = await lookup("Brew a pot of Sample Tea")
            self.assertEqual(tea["matches"][0]["name"], "Sample Tea")
            self.assertEqual([m["name"] for m in tea["matches"] if m["named_in_memo"]], ["Sample Tea"])
            conflict = await lookup("Brew a pot of Sample Tea", "Sample Soup")
            self.assertEqual(conflict["clue_conflict"]["memo_matches"], [{"recipe_id": "recipe.2", "name": "Sample Tea"}])
            for title in ("Dinner Bell", "Sample Soup Club"):
                result = await lookup(title)
                self.assertEqual([m["name"] for m in result["matches"] if m["named_in_memo"]], ["Sample Congee"])

    async def test_quest_dish_exposes_card_and_allocated_price_disagreement(self):
        async def conflicting_catalogue(path, **params):
            result = await public_fixture(path, **params)
            if path == "/recipe/dish-2":
                result["data"]["id"] = "recipe.20"
            elif path == "/recipe/dish-3":
                result["data"]["dish"]["slots"].append({"label": "Filling", "qty": 1,
                    "options": [{"fits": [{"id": "forage.1", "name": "Sample Grain", "sellPrice": 14}]}]})
            return result

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=conflicting_catalogue):
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 7}, "observed_at": STAMP})
            _, result = await server.mcp.call_tool("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Tea",
                "memo_query": "A Bowl of Congee", "order_reward_dough": 30})

        tea, congee = result["matches"][:2]
        self.assertEqual(tea["recipe"]["status"], "recipe_card_mismatch")
        self.assertEqual(tea["recipe"]["card_id"], "recipe.20")
        self.assertNotIn("requirements", tea["recipe"])
        self.assertEqual(congee["recipe"]["stock_comparison"]["status"], "covered_by_recorded_counts")
        price = congee["recipe"]["order_reward_comparison"]
        self.assertEqual(price["conflicting_price_items"], ["forage.1"])
        self.assertIsNone(price["listed_raw_sell_value"])
        self.assertIsNone(price["difference_before_other_costs"])

    async def test_furniture_cards_do_not_get_quest_cooking_plans(self):
        craft = {"id": "recipe.20", "kind": "recipe", "slug": "sample-tea-cart",
                 "name": "Inspo Card: Sample Tea Cart", "output": {"id": "furniture.1", "kind": "furniture"}}

        async def catalogue_with_craft(path, **params):
            if path == "/search-index":
                return await public_fixture(path, entries=[craft, *ENTRIES], **params)
            if path == "/recipe/sample-tea-cart":
                return {"status": "ok", "source": catalogue.SOURCE, "data": {**craft,
                    "materials": [{"item": {"id": "forage.1", "name": "Sample Grain"}, "qty": 1}]}}
            return await public_fixture(path, **params)

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=catalogue_with_craft):
            await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 7}, "observed_at": STAMP})
            _, exact = await server.mcp.call_tool("resolve_quest_dish", {
                **ROLE, "dish_clue": craft["name"], "order_reward_dough": 30,
            })
            _, nearby = await server.mcp.call_tool("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Tea"})
            craft_plan = await server.plan_recipe(craft["slug"], crafts=1)

        craft_match = exact["matches"][0]
        self.assertEqual(craft_match["recipe_id"], craft["id"])
        self.assertEqual(craft_match["recipe"]["status"], "craft_recipe")
        self.assertNotIn("stock_comparison", craft_match["recipe"])
        self.assertNotIn("order_reward_comparison", craft_match["recipe"])
        self.assertEqual(nearby["matches"][0]["recipe_id"], "recipe.2")
        self.assertNotIn(craft["id"], [match["recipe_id"] for match in nearby["matches"]])
        self.assertEqual(craft_plan["requirements"][0]["quantity"], 1)

    async def test_quest_slot_clues_rank_fuzzy_dishes_and_preserve_name_evidence(self):
        dreamy = {"id": "recipe.20", "kind": "recipe", "slug": "dish-20", "name": "Dreamy Sample Congee"}

        async def catalogue_with_graded_dish(path, **params):
            result = await public_fixture(path, entries=[*ENTRIES, dreamy], **params)
            if path == "/recipe/dish-20":
                result["data"]["dish"]["slots"] = [
                    {"label": "Grain (Stellar)", "grade": "stellar", "qty": 1,
                     "options": [{"fits": [{"id": "forage.2", "name": "Golden Grain"}]}]},
                    {"label": "Meat", "qty": 1, "options": [{"fits": [{"id": "forage.3", "name": "Meat"}]}]},
                ]
            return result

        async def quest(dish_clue="Sample Conge", **clues):
            _, answer = await server.mcp.call_tool("resolve_quest_dish", {**ROLE, "dish_clue": dish_clue, **clues})
            return answer["matches"]

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch.object(catalogue, "fetch", side_effect=catalogue_with_graded_dish):
            (plain, *_) = await quest()
            self.assertEqual(plain["recipe_id"], "recipe.3")
            (by_name, *_) = await quest(ingredient_clue="Golden Grain")
            self.assertEqual(by_name["recipe_id"], dreamy["id"])

            (by_grade, *_) = await quest(ingredient_clue="Grain", ingredient_grade="stellar")
            self.assertEqual(by_grade["recipe_id"], dreamy["id"])
            self.assertFalse(by_grade["exact_name"])
            self.assertEqual([slot["grade"] for slot in by_grade["recipe"]["ingredient_clue_matches"]], ["stellar"])

            grade_only = await quest(ingredient_grade="stellar")
            self.assertEqual(grade_only[0]["recipe_id"], dreamy["id"])
            different_slots = await quest(ingredient_clue="Meat", ingredient_grade="stellar")
            self.assertFalse(any(row["recipe"].get("ingredient_clue_matches") for row in different_slots))

            (exact, *_) = await quest("Sample Congee", ingredient_grade="stellar")
            self.assertEqual(exact["recipe_id"], "recipe.3")
            self.assertTrue(exact["exact_name"])
            self.assertEqual(exact["recipe"]["ingredient_clue_matches"], [])
            (memo, *_) = await quest(memo_query="A Bowl of Congee", ingredient_grade="stellar")
            self.assertEqual(memo["recipe_id"], "recipe.3")
            self.assertTrue(memo["named_in_memo"])


if __name__ == "__main__":
    fixture = paged_catalogue if "--paged" in sys.argv else public_fixture
    with patch.object(catalogue, "fetch", side_effect=fixture):
        server.mcp.run()
