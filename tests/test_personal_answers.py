"""Answers that use what the player already saved: named stacks, dated Chef Levels, liked dishes and Footprint dishes."""

from collections import Counter
from datetime import UTC, datetime, timedelta, timezone
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import AsyncMock, patch
from zoneinfo import ZoneInfo

from petit_mcp import catalogue, cooking_progress, neighbors, server
from petit_mcp.before_reset import VisitClock

ROLE = {"uid": "42", "server": "garden"}
BERRY, GRAIN = "crop.7", "forage.1"
ENTRIES = [{"id": "recipe.1", "kind": "recipe", "slug": "berry-tart", "name": "Sample Tart",
            "extra": [{"label": "Ingredients", "value": "Fruit + Grain"}]},
           {"id": "recipe.2", "kind": "recipe", "slug": "grain-bowl", "name": "Sample Bowl"}]
TABLES = {"/crop": [{"id": BERRY, "name": "Sample Berry", "countsAs": [{"key": "sample-berry", "name": "Sample Berry"},
                                                                     {"key": "fruit", "name": "Fruit"}]}],
          "/forage": [{"id": GRAIN, "name": "Sample Grain", "countsAs": [{"key": "grain", "name": "Grain"}]}],
          "/search-index": [{"id": BERRY, "name": "Sample Berry"}, {"id": GRAIN, "name": "Sample Grain"}, *ENTRIES]}
WHOLE_TABLES = set(TABLES)
CARDS = {"berry-tart": [{"label": "Fruit", "qty": 2, "options": [
             {"classKey": "fruit", "expandable": True, "count": 30, "fits": [{"id": "crop.99", "name": "Listed Fruit"}]}]},
                        {"label": "Grain", "qty": 1, "options": [{"fits": [{"id": GRAIN, "name": "Sample Grain"}]}]}],
         "grain-bowl": [{"label": "Grain", "qty": 9, "options": [{"fits": [{"id": GRAIN, "name": "Sample Grain"}]}]}]}


async def call(name, arguments):
    """Go through the MCP tool layer so arguments are validated as a client would send them."""
    result = await server.mcp.call_tool(name, arguments)
    out = result[1] if isinstance(result, tuple) else result
    return out["result"] if isinstance(out, dict) and set(out) == {"result"} else out


def public(tables=TABLES):
    calls = []

    async def fetch(path, **params):
        calls.append((path, params))
        if path in WHOLE_TABLES:
            if path not in tables:
                return {"status": "source_unavailable", "source": catalogue.SOURCE}
            data = tables[path]
        elif path == "/datasets/cooking":
            data = {"sections": [{"id": "dishes", "rows": [
                {"chef": 5 if item["id"] == "recipe.1" else 1, "category": "Simple", "cookware": "Cooking Pot",
                 "dish": [{"ref": item["id"], "name": item["name"]}]} for item in ENTRIES]}]}
        elif path in ("/entities", "/recipe"):
            data = ENTRIES
        elif path.startswith("/recipe/"):
            slug = path.split("/")[-1]
            item = next(row for row in ENTRIES if row["slug"] == slug)
            data = {**item, "dish": {"cookware": "Cooking Pot", "source": {"type": "chef", "chefLevel": 5 if slug == "berry-tart" else 1},
                                     "slots": CARDS[slug]}}
        elif path in ("/neighbor", "/datasets/quests"):
            data = [] if path == "/neighbor" else {"sections": []}
        else:
            raise AssertionError(f"Unexpected public request: {path}")
        return {"status": "ok", "source": catalogue.SOURCE, "data": data}
    return fetch, calls


class NamedStacks(unittest.IsolatedAsyncioTestCase):
    async def test_names_come_from_whole_tables_and_plans_continue_when_they_are_down(self):
        fetch, calls = public()
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            await call("record_bag_counts", {**ROLE, "counts": {BERRY: 3, GRAIN: 2}})
            await call("record_recipe_book", {"entries": [{**ROLE, "recipe_id": "recipe.1", "name": "Sample Tart", "mark": "learned",
                                                           "observed_at": datetime.now(UTC).isoformat()}]})
            menu = await call("find_dishes_from_my_bag", ROLE)
            down, down_calls = public({})
            with patch("petit_mcp.catalogue.fetch", side_effect=down):
                fallback = await call("find_dishes_from_my_bag", ROLE)

        tart = next(row for row in menu["dishes"] if row["recipe_id"] == "recipe.1")
        self.assertEqual(tart["stock_status"], "covered_by_recorded_counts")
        self.assertIn("Sample Berry", {row.get("name") for row in tart["counts_used"]})
        self.assertNotIn("bag_names", menu)
        for path, params in calls + down_calls:
            # The bag stays private: whole tables are requested without any of the player's item IDs.
            if path in WHOLE_TABLES:
                self.assertEqual(params, {"lang": "eng"} if path == "/search-index" else {"langs": "eng"})
            self.assertNotIn(BERRY, repr(params))
        self.assertEqual(fallback["bag_names"]["status"], "source_unavailable")
        tart = next(row for row in fallback["dishes"] if row["recipe_id"] == "recipe.1")
        self.assertNotEqual(tart["stock_status"], "covered_by_recorded_counts")


class SavedChefLevel(unittest.IsolatedAsyncioTestCase):
    def test_a_stated_level_wins_over_the_saved_report(self):
        reports = [{**ROLE, "report_id": "seen", "observed_at": "2026-03-01T10:00:00+00:00", "source": "screenshot", "chef_level": 4}]
        saved = cooking_progress.chef_level_evidence(None, reports)
        self.assertEqual((saved["level"], saved["source"], saved["report_id"]), (4, "saved_cooking_report", "seen"))
        self.assertEqual(cooking_progress.chef_level_evidence(6, reports), {"level": 6, "source": "player_supplied"})
        self.assertIsNone(cooking_progress.chef_level_evidence(None, []))

    async def test_dish_and_quest_answers_name_the_report_behind_the_level(self):
        fetch, _ = public()
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            await call("record_bag_counts", {**ROLE, "counts": {BERRY: 3, GRAIN: 2}})
            await call("record_recipe_book", {"entries": [{**ROLE, "recipe_id": "recipe.1", "name": "Sample Tart", "mark": "learned",
                                                           "observed_at": datetime.now(UTC).isoformat()}]})
            await call("record_cooking_report", {"report": {**ROLE, "report_id": "evening", "source": "screenshot",
                                                            "observed_at": datetime.now(UTC).isoformat(), "chef_level": 4}})
            menu = await call("find_dishes_from_my_bag", ROLE)
            quest = await call("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Tart"})
            stated = await call("resolve_quest_dish", {**ROLE, "dish_clue": "Sample Tart", "chef_level": 5})

        self.assertEqual(menu["chef_level_evidence"]["report_id"], "evening")
        tart = next(row for row in menu["dishes"] if row["recipe_id"] == "recipe.1")
        self.assertEqual(tart["chef_level_check"], {"status": "above_current_level", "required": 5, "levels_to_go": 1})
        self.assertEqual(quest["chef_level_evidence"]["source"], "saved_cooking_report")
        self.assertEqual(quest["matches"][0]["recipe"]["chef_level_check"]["status"], "above_current_level")
        self.assertEqual(stated["chef_level_evidence"], {"level": 5, "source": "player_supplied"})
        self.assertEqual(stated["matches"][0]["recipe"]["chef_level_check"], {"status": "reached", "required": 5})


class LikedDish(unittest.IsolatedAsyncioTestCase):
    stop = {"name": "Rose", "category_hints": {"likes": ["Fruit dishes"], "avoids": []}}
    bag = {BERRY: {"item_id": BERRY, "name": "Sample Berry", "quantity": 3, "observed_at": "2026-03-01T10:00:00+00:00"},
           GRAIN: {"item_id": GRAIN, "name": "Sample Grain", "quantity": 2, "observed_at": "2026-03-01T10:00:00+00:00"}}
    card = {"status": "ok", "recipe_id": "recipe.1", "name": "Sample Tart", "station": "Cooking Pot", "requirements": [
        {"label": "Fruit", "quantity": 2, "alternatives": [{"id": BERRY}, {"id": "crop.99"}], "options_partial": True, "other_fits": 28},
        {"label": "Grain", "quantity": 1, "alternatives": [{"id": GRAIN}], "options_partial": False}]}

    async def suggest(self, remaining, states=None):
        with patch("petit_mcp.recipes.plan_dish_card", AsyncMock(return_value=self.card)):
            return await neighbors.liked_dish_suggestion(self.stop, {"recipe.1": ENTRIES[0]}, states or {"recipe.1": "discovered"},
                                                         self.bag, remaining, {}, "eng")

    async def test_a_learned_covered_dish_is_a_suggestion_with_an_unknown_reaction(self):
        remaining = {BERRY: {"quantity": 3, "usable_quantity": 3}, GRAIN: {"quantity": 2, "usable_quantity": 2}}
        dish = await self.suggest(remaining)
        self.assertEqual((dish["recipe_id"], dish["reaction"], dish["stock_status"]),
                         ("recipe.1", "unknown", "covered_by_recorded_counts"))
        self.assertEqual(dish["fits_documented_likes"], ["Fruit dishes"])
        self.assertEqual({row["name"]: row["quantity"] for row in dish["counts_used"]}, {"Sample Berry": 2, "Sample Grain": 1})
        self.assertEqual(remaining[BERRY]["usable_quantity"], 3)
        self.assertIsNone(await self.suggest(remaining, {"recipe.1": "unrecorded"}))

    async def test_a_stack_a_gift_may_have_used_needs_a_recount_first(self):
        dish = await self.suggest({BERRY: {"quantity": 3, "usable_quantity": None}, GRAIN: {"quantity": 2, "usable_quantity": 2}})
        self.assertEqual(dish["stock_status"], "check_recent_gifts")
        self.assertEqual(dish["recount_before_cooking"][0]["name"], "Sample Berry")
        self.assertIsNone(await self.suggest({BERRY: {"quantity": 1, "usable_quantity": 1}, GRAIN: {"quantity": 2, "usable_quantity": 2}}))


    async def test_a_round_offers_a_second_dish_before_repeating_one_the_bag_covers_once(self):
        second = {**ENTRIES[0], "slug": "another-tart", "name": {"eng": "Another Tart"}}
        cards = {"recipe.1": self.card,
                 "recipe.2": {**self.card, "recipe_id": "recipe.2", "name": "Another Tart", "requirements": [
                     {"label": "Grain", "quantity": 1, "alternatives": [{"id": GRAIN}], "options_partial": False}]}}
        remaining = {BERRY: {"quantity": 3, "usable_quantity": 3}, GRAIN: {"quantity": 2, "usable_quantity": 2}}

        async def suggest(earlier, corpus):
            with patch("petit_mcp.recipes.plan_dish_card", AsyncMock(side_effect=lambda key, *_, **__: cards[key])):
                return await neighbors.varied_dish_suggestion(self.stop, earlier, corpus, dict.fromkeys(corpus, "discovered"),
                                                              self.bag, remaining, {}, "eng")

        tart = {"Rose": Counter({BERRY: 2, GRAIN: 1})}
        both = {"recipe.1": ENTRIES[0], "recipe.2": second}
        varied = await suggest(tart, both)
        self.assertEqual(varied["recipe_id"], "recipe.2")
        self.assertNotIn("competes_for_ingredients_with", varied)
        repeated = await suggest(tart, {"recipe.1": ENTRIES[0]})
        self.assertEqual((repeated["recipe_id"], repeated["competes_for_ingredients_with"]), ("recipe.1", ["Rose"]))
        self.assertEqual(remaining[BERRY], {"quantity": 3, "usable_quantity": 3})


class FootprintDish(unittest.IsolatedAsyncioTestCase):
    now = datetime.now(UTC)
    clock = VisitClock(now, ZoneInfo("Europe/Berlin"), timezone(timedelta(hours=1)), now + timedelta(hours=1), "published_server_schedule")
    stamp = (now - timedelta(minutes=10)).isoformat()
    records = [{"item_id": BERRY, "quantity": 3, "observed_at": stamp, "source": "player_report"},
               {"item_id": GRAIN, "quantity": 2, "observed_at": stamp, "source": "player_report"}]
    learned = {"recipe.1": "discovered", "recipe.2": "discovered"}

    async def dish(self, *, states=None, records=None, reports=(), bag=None):
        fetch, _ = public()
        with patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            return await cooking_progress.footprint_dish(ROLE, self.learned if states is None else states, list(reports),
                                                         self.records if records is None else records, {}, bag, self.clock, "eng")

    async def test_names_a_learned_dish_the_bag_covers_after_protected_stock(self):
        named = await self.dish()
        self.assertEqual(named["status"], "dish_named")
        self.assertIn("Cook Sample Tart", named["action"])
        self.assertIn("Sample Berry ×2", named["action"])
        protected = await self.dish(bag={"keep_breakdown": {BERRY: {"keep_quantity": 2}}})
        self.assertEqual(protected["status"], "no_covered_dish")
        self.assertIn("set aside", protected["action"])

    async def test_says_what_to_check_when_a_cap_or_missing_record_prevents_a_dish(self):
        capped = await self.dish(states={"recipe.1": "discovered"}, reports=[{**ROLE, "report_id": "today", "observed_at": self.stamp, "source": "screenshot",
                                                                              "dishes": {"recipe.1": {"daily_cap_reached": True}}}])
        self.assertEqual(capped["status"], "daily_cap_reported")
        self.assertEqual((await self.dish(states={}))["status"], "needs_learned_recipes")
        self.assertEqual((await self.dish(records=[]))["status"], "needs_bag_counts")


if __name__ == "__main__":
    unittest.main()
