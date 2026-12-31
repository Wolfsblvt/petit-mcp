from datetime import UTC, date, datetime, timedelta
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import AsyncMock, call, patch
from uuid import uuid4

from petit_mcp import bag_names, before_reset, neighbors, recipes, server
from petit_mcp.journal import Journal
from petit_mcp.visits import DayGift, Visit
from offline import without_public_tables


class CookingCatalogue:
    """Synthetic public catalogue large enough to expose paging before eligibility."""

    role = {"uid": "42", "server": "garden"}
    request = {**role, "slug": "fixture", "language": "deu", "learned_only": True}
    guide = {"likes": ["desserts"], "avoids": ["dishes containing seafood"], "checked": "2026-03-01"}

    def __init__(self):
        self.calls = []
        self.neighbor = {"kind": "neighbor", "id": "neighbor.1", "slug": "fixture", "name": "Cove",
                         "lovedGifts": [{"id": f"recipe.{i}"} for i in range(1, 12)],
                         "likedGifts": [{"id": "recipe.12"}], "dislikedGifts": [{"id": "recipe.36"}],
                         "extra": [{"label": "Also likes", "value": "Desserts"},
                                   {"label": "Also dislikes", "value": "Dishes containing fish"}]}
        self.dishes = [{"kind": "recipe", "id": f"recipe.{i}", "slug": f"dish-{i}",
                        "name": {"eng": f"Dish {i:02}", "deu": f"Gericht {i:02}"},
                        "extra": [{"label": "Dish type", "value": "Dessert"},
                                  {"label": "Ingredients", "value": "Fish (Rare) + Wheat" if i == 22 else "Wheat"}],
                        "dish": {"cookware": "Oven", "slots": [{"label": "Wheat", "qty": 2,
                            "options": [{"fits": [{"id": "forage.1" if i >= 13 else f"forage.{i + 1}", "name": "Wheat"}]}]}]}}
                       for i in range(1, 37)]
        self.table = {"sections": [{"id": "dishes", "rows": [
            {"chef": i, "cookware": "Oven", "dish": [{"ref": dish["id"], "name": dish["name"]}]}
            for i, dish in enumerate(self.dishes, 1)]}, {"id": "dish-effects", "rows": [
                {"dish": [{"ref": dish["id"]} for dish in self.dishes], "gift": "Joy", "gift_chance": 50}]}]}

    async def fetch(self, path, **params):
        self.calls.append((path, params))
        if path == "/neighbor/fixture":
            data = self.neighbor
        elif path == "/recipe":
            data = self.dishes
        elif path == "/datasets/cooking":
            data = self.table
        elif path == "/entities":
            ids = set(params["ids"].split(","))
            data = [dish for dish in self.dishes if dish["id"] in ids]
        elif path.startswith("/recipe/dish-"):
            data = self.dishes[int(path.removeprefix("/recipe/dish-")) - 1]
        elif path in ("/furniture", "/clothing", "/forage", "/item", "/crop", "/critter"):
            data = []
        elif path in ("/search-index", "/datasets/quests"):
            data = []
        else:
            raise AssertionError(path)
        return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": data}

    async def seed(self, call):
        await call("record_bag_counts", {**self.role, "counts": {"forage.1": 2, "forage.11": 0},
                                       "observed_at": "2026-03-01T10:00:00Z"})
        entries = [{**self.role, "recipe_id": f"recipe.{i}", "name": f"Dish {i}", "mark": "learned",
                    "observed_at": "2026-03-01T10:00:00Z"} for i in (10, 11, 12, *range(22, 33))]
        entries.append({**self.role, "recipe_id": "recipe.33", "name": "Dish 33", "mark": "locked",
                        "observed_at": "2026-03-01T10:00:00Z"})
        await call("record_recipe_book", {"entries": entries})

    async def pages(self, call):
        first = await call("plan_neighbor_gift_from_journal", self.request)
        second = await call("plan_neighbor_gift_from_journal", {**self.request, "category_cooking_offset": 8})
        return first, second


class GiftChoiceTests(unittest.TestCase):
    def test_affordable_choice_preserves_price_and_remaining_count(self):
        choices = [
            {"id": "forage.1", "reaction": "loved", "usable_quantity": 5,
             "normal_sell_price": 100, "repeats_last_reported_gift": True},
            {"id": "forage.2", "reaction": "loved", "usable_quantity": 2,
             "normal_sell_price": 1, "remaining_if_substituted": 1},
        ]

        options = neighbors.distinct_gift_options(choices)["gift_options"]

        self.assertEqual(options["affordable_first"]["id"], "forage.2")
        self.assertEqual(options["affordable_first"]["normal_sale_value_forgone"], 1)
        self.assertEqual(options["affordable_first"]["remaining_after_substitution"], 1)
        self.assertEqual(options["surplus_first"]["id"], "forage.1")

    def test_unknown_price_and_recount_choice_are_not_affordable_swaps(self):
        choices = [
            {"id": "forage.1", "reaction": "loved", "usable_quantity": 5,
             "normal_sell_price": 100, "repeats_last_reported_gift": True},
            {"id": "forage.2", "reaction": "loved", "usable_quantity": 2},
            {"id": "forage.3", "reaction": "loved", "recount": "check this stack",
             "normal_sell_price": 0},
        ]

        options = neighbors.distinct_gift_options(choices)["gift_options"]

        self.assertNotIn("affordable_first", options)

    def test_equal_or_higher_price_is_not_an_affordable_swap(self):
        choices = [
            {"id": "forage.1", "reaction": "loved", "usable_quantity": 5, "normal_sell_price": 1},
            {"id": "forage.2", "reaction": "loved", "usable_quantity": 2, "normal_sell_price": 1},
            {"id": "forage.3", "reaction": "liked", "usable_quantity": 2, "normal_sell_price": 84},
        ]

        self.assertNotIn("affordable_first", neighbors.distinct_gift_options(choices, "forage.1").get("gift_options", {}))

    def test_affordable_choice_needs_a_known_default_price(self):
        choices = [
            {"id": "forage.1", "reaction": "loved", "usable_quantity": 5},
            {"id": "forage.2", "reaction": "loved", "usable_quantity": 2, "normal_sell_price": 1},
        ]

        self.assertNotIn("affordable_first", neighbors.distinct_gift_options(choices, "forage.1").get("gift_options", {}))

    def test_round_choice_missing_from_usable_alternatives_is_not_repriced_against_another_choice(self):
        choices = [
            {"id": "forage.2", "reaction": "loved", "usable_quantity": 2, "normal_sell_price": 100},
            {"id": "forage.3", "reaction": "liked", "usable_quantity": 1, "normal_sell_price": 84},
        ]

        self.assertNotIn("affordable_first", neighbors.distinct_gift_options(choices, "forage.1").get("gift_options", {}))


class CookedGiftBudgetCatalogue:
    """One stack to share between a ready gift, a cooked gift, a recipe and a sale."""

    role = {"uid": "42", "server": "garden"}
    stamp = "2026-03-01T10:00:00Z"
    stalk = {"id": "crop.8", "name": "Wheat", "kind": "crop"}
    soup = {"id": "recipe.1", "name": "Garden Soup", "slug": "garden-soup", "kind": "recipe"}
    pie = {"id": "recipe.2", "name": "Orchard Pie", "slug": "orchard-pie", "kind": "recipe"}
    names = ["Aster", "Brook", "Cove"]
    facts = {"crops": [{"id": 8, "name": "Wheat", "unit_price": 5}], "crop_refresh_end_unix": 4102444800}

    async def fetch(self, path, **params):
        residents = [{"id": f"neighbor.{index}", "kind": "neighbor", "slug": name.lower(), "name": name,
                      "lovedGifts": [{"id": gift["id"]}]}
                     for index, (name, gift) in enumerate(zip(self.names, (self.stalk, self.soup, self.pie)), 1)]
        if path == "/neighbor":
            data = residents
        elif path == "/neighbor/aster":
            data = residents[0]
        elif path == "/entities":
            data = [item for item in (self.stalk, self.soup, self.pie) if item["id"] in params["ids"].split(",")]
        elif path == "/datasets/crop-grades":
            data = {"sections": [{"rows": [{"item": [{"ref": "crop.8", "name": "Wheat"}], "grade": "Regular"}]}]}
        elif path in ("/recipe/garden-soup", "/recipe/bread"):
            dish = self.soup if path.endswith("garden-soup") else {"id": "recipe.3", "name": "Bread", "kind": "recipe"}
            data = {**dish, "dish": {"cookware": "Oven", "slots": [{"label": "Wheat", "qty": 2,
                "options": [{"fits": [self.stalk]}]}]}}
        elif path == "/search-index":
            data = []
        else:
            raise AssertionError(path)
        return {"status": "ok", "source": "fixture", "observed_at": self.stamp, "data": data}

    @property
    def learned(self):
        return {**self.role, "recipe_id": "recipe.1", "name": "Garden Soup", "mark": "learned", "observed_at": self.stamp}


class VisitPlanning(unittest.IsolatedAsyncioTestCase):
    async def test_category_cooking_keeps_conflicts_and_unknown_reactions(self):
        rows = [{"kind": "recipe", "id": f"recipe.{i}", "extra": [
            {"label": "Dish type", "value": "Dessert"},
            {"label": "Ingredients", "value": ingredient}]} for i, ingredient in
            ((1, "Wheat"), (2, "Fish (Rare) + Wheat"), (3, "Wheat"))]
        gifts = {"exact_avoid_items": {"disliked": [{"id": "recipe.3"}], "conflicting": []}}
        guide = {"likes": ["desserts"], "avoids": []}
        published = {"likes": [], "avoids": ["dishes containing fish"]}
        async def dishes(*args, **kwargs):
            self.assertEqual(args[0], {"recipe.1": "discovered"})
            self.assertEqual(kwargs["recipe_ids"], {"recipe.1", "recipe.2"})
            return {"status": "ok", "dishes": [{"recipe_id": key, "journal_state": args[0].get(key, "unrecorded")}
                                              for key in sorted(kwargs["recipe_ids"])]}
        async def compare(candidates, *args, **kwargs):
            return [{**dish, "stock_status": "covered_by_recorded_counts"} for dish in candidates]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": rows}) as fetch, \
                patch("petit_mcp.recipes.discoveries", side_effect=dishes), \
                patch("petit_mcp.recipes.compare_dishes", side_effect=compare):
            result = await neighbors.category_cooking_gifts(gifts, {}, {"recipe.1": "discovered"}, [],
                {"uid": "42", "server": "garden"}, {}, "deu", 0, guide, published, learned_only=False, gift_effect=None)
        fetch.assert_awaited_once_with("/recipe", langs="deu,eng")
        first, conflict = result["dishes"]
        self.assertEqual((first["reaction"], first["plausible"], first["journal_state"]), ("unknown", True, "discovered"))
        self.assertFalse(conflict["plausible"])
        self.assertEqual(conflict["reaction"], "unknown")

    async def test_future_recipe_mark_cannot_reserve_a_cooked_gift(self):
        fixture = CookingCatalogue()
        now = datetime.now(UTC)
        later = now + timedelta(seconds=90)

        async def call(name, args):
            _, answer = await server.mcp.call_tool(name, args)
            return answer

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fixture.fetch), \
                patch("petit_mcp.neighbors.category_hints", return_value=fixture.guide):
            await call("record_bag_counts", {**fixture.role, "counts": {"forage.11": 2},
                                            "observed_at": "2026-03-01T10:00:00Z"})
            await call("record_recipe_book", {"entries": [{**fixture.role, "recipe_id": "recipe.10",
                "name": "Dish 10", "mark": "learned", "observed_at": later.isoformat()}]})
            with patch("petit_mcp.recipe_book.datetime", wraps=datetime) as planner_time:
                planner_time.now.return_value = now
                before = await call("plan_neighbor_gift_from_journal", fixture.request)
                planner_time.now.return_value = later
                after = await call("plan_neighbor_gift_from_journal", fixture.request)
            book = await call("list_recipe_book", fixture.role)

        self.assertIsNone(before["cooking"]["suggested_recipe_id"])
        self.assertEqual(before["cooking"]["matching_or_unconfirmed"], 0)
        self.assertEqual(before["cooking"]["future_recipe_marks"][0]["recipe_id"], "recipe.10")
        self.assertEqual(after["cooking"]["suggested_recipe_id"], "recipe.10")
        self.assertNotIn("future_recipe_marks", after["cooking"])
        self.assertEqual(book["entries"][0]["mark"], "learned")

    async def test_cooking_pages_filter_before_pagination_at_the_private_tool(self):
        fixture = CookingCatalogue()
        async def call(name, args):
            _, answer = await server.mcp.call_tool(name, args)
            return answer
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fixture.fetch), \
                patch("petit_mcp.neighbors.category_hints", return_value=fixture.guide):
            await fixture.seed(call)
            first, second = await fixture.pages(call)
            self.assertEqual(first["role"], fixture.role)
            plain = {key: value for key, value in fixture.request.items() if key != "learned_only"}
            offered = (await call("plan_neighbor_gift_from_journal", plain))["dishes_to_cook"]["dishes"]
            self.assertEqual(len(offered), 3)
            self.assertTrue(all((dish["journal_state"], dish["reaction"]) == ("discovered", "unknown") for dish in offered))
            self.assertEqual(offered[0]["because_they_like"], ["Desserts"])
            self.assertEqual([(row["item_id"], row["count"]) for row in offered[0]["uses"]], [("forage.1", 2)])
            cooking = first["cooking"]
            self.assertEqual(cooking["matching_or_unconfirmed"], 3)
            self.assertIsNone(cooking["next_offset"])
            self.assertEqual({dish["recipe_id"] for dish in cooking["dishes"]}, {"recipe.10", "recipe.11", "recipe.12"})
            self.assertIsNone(cooking["suggested_recipe_id"])
            a, b = [result["cooking"]["category_cooking"] for result in (first, second)]
            self.assertEqual((a["matching_or_unconfirmed"], a["next_offset"], b["matching_or_unconfirmed"], b["next_offset"]), (11, 8, 11, None))
            self.assertEqual(len(a["dishes"]), 8)
            self.assertEqual({dish["recipe_id"] for dish in a["dishes"] + b["dishes"]}, {f"recipe.{i}" for i in range(22, 33)})
            self.assertTrue(all(dish["plausible"] for dish in a["dishes"]))
            conflict = b["dishes"][-1]
            self.assertEqual((conflict["recipe_id"], conflict["reaction"], conflict["plausible"]), ("recipe.22", "unknown", False))
            self.assertTrue(conflict["category_hint_matches"]["likes"])
            self.assertTrue(conflict["catalogue_category_matches"]["avoids"])
            self.assertTrue(all(dish["stock_status"] == "covered_by_recorded_counts" for dish in a["dishes"]))
            all_dishes = await call("plan_neighbor_gift_from_journal", {**fixture.request, "learned_only": False,
                "include_cooking": True, "category_cooking_offset": 16, "gift_effect": "Joy"})
            choices = all_dishes["cooking"]["category_cooking"]["dishes"]
            self.assertIn("locked", {dish["journal_state"] for dish in choices})
            self.assertIn("unrecorded", {dish["journal_state"] for dish in choices})
            self.assertTrue(all(dish["meal_effects"][0]["when"] == "gifted" for dish in choices))
            await call("record_bag_counts", {**fixture.role, "counts": {"forage.11": 2}, "observed_at": "2026-03-02T10:00:00Z"})
            fixture.calls.clear()
            ready = await call("plan_neighbor_gift_from_journal", fixture.request)
            self.assertEqual(ready["cooking"]["suggested_recipe_id"], "recipe.10")
            self.assertNotIn("category_cooking", ready["cooking"])
            self.assertEqual(sum(path == "/recipe" for path, _ in fixture.calls), 1)  # Existing bag clue corpus only.
            self.assertEqual(sum(path == "/datasets/cooking" for path, _ in fixture.calls), 1)
            self.assertEqual({path for path, _ in fixture.calls if path.startswith("/recipe/")},
                             {"/recipe/dish-10", "/recipe/dish-11", "/recipe/dish-12"})

            async def report(key, day):
                await call("record_cooking_report", {"report": {**fixture.role, "report_id": f"{key}-{day}",
                    "observed_at": f"2026-03-{day:02d}T10:00:00Z", key: ["Oven"]}})
                return (await call("plan_neighbor_gift_from_journal", fixture.request))["cooking"]

            await call("record_cooking_report", {"report": {**fixture.role, "report_id": "later-oven",
                "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat(), "cookware": ["Oven"]}})
            waiting = (await call("plan_neighbor_gift_from_journal", fixture.request))["cooking"]
            self.assertIsNone(waiting["suggested_recipe_id"])
            self.assertIn("dated after this plan", waiting["dishes"][0]["cookware_action"])
            blocked = await report("locked_cookware", 3)
            self.assertIsNone(blocked["suggested_recipe_id"])
            dish = next(row for row in blocked["dishes"] if row["recipe_id"] == "recipe.10")
            self.assertEqual(dish["stock_status"], "check_cookware")
            self.assertEqual(dish["cookware_evidence"]["report_id"], "locked_cookware-3")
            self.assertEqual(dish["counts_used"][0]["quantity"], 2)
            self.assertTrue(all(row["cookware_action"] for row in blocked["category_cooking"]["dishes"]))
            conflict = await report("cookware", 3)
            self.assertIsNone(conflict["suggested_recipe_id"])
            self.assertIn("disagree", conflict["dishes"][0]["cookware_action"])
            usable = await report("cookware", 4)
            self.assertEqual(usable["suggested_recipe_id"], "recipe.10")
            # With nothing published about the Neighbor, the counted bag still gives the player something to try.
            taste, hints = fixture.neighbor, fixture.guide
            fixture.neighbor = {key: value for key, value in taste.items() if key not in {"lovedGifts", "likedGifts", "extra"}}
            with patch("petit_mcp.neighbors.category_hints", return_value=None):
                for request in (plain, {**plain, "include_cooking": True}):
                    tests = await call("plan_neighbor_gift_from_journal", request)
                    self.assertIn("any gift is a test", tests["taste_unknown"])
                    dish = tests["dishes_to_cook"]["dishes"][0]
                    self.assertNotIn("reaction", dish)
                    self.assertEqual((dish["journal_state"], dish["uses"][0]["count"]), ("discovered", 2))
                    held = await call("plan_neighbor_gift_from_journal", {**request, "keep_in_bag": {"forage.1": 1, "forage.11": 1}})
                    self.assertNotIn("dishes_to_cook", held)
            fixture.neighbor, fixture.guide = taste, hints
            # A favorite in the bag answers the question without a cooking lookup.
            await call("record_bag_counts", {**fixture.role, "counts": {"recipe.12": 1}, "observed_at": "2026-03-05T10:00:00Z"})
            fixture.calls.clear()
            in_hand = await call("plan_neighbor_gift_from_journal", plain)
            self.assertEqual(in_hand["suggestion"]["id"], "recipe.12")
            self.assertNotIn("dishes_to_cook", in_hand)
            self.assertNotIn("/datasets/cooking", {path for path, _ in fixture.calls})

    async def test_gift_comparison_checks_required_fish_and_seafood_slots(self):
        resident = {"kind": "neighbor", "id": "neighbor.1", "slug": "aster", "name": {"eng": "Aster"}}
        hints = {"likes": ["desserts"], "avoids": ["dishes containing fish", "dishes containing seafood"]}
        dishes = [
            {"id": f"recipe.{i}", "name": f"Sample Dish {i}", "extra": [
                {"label": {"eng": "Dish type"}, "value": {"eng": "Dessert"}},
                {"label": {"eng": "Ingredients"}, "value": {"eng": label}},
            ]}
            for i, label in enumerate((
                "Fish (Rare) + Wheat",
                "Fish or Seafood + Wheat",
                "Sea Urchin + Lobster",
                "Saltwater Fish (Stellar) + Shrimp",
            ), 1)
        ]
        with patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "source": "fixture", "data": resident}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": dishes}), \
                patch("petit_mcp.neighbors.category_hints", return_value=hints):
            report = await server.show_neighbor_gift_comparison("aster", [dish["id"] for dish in dishes])

        explicit, flexible, seafood, mixed = report["gifts"]["unlisted"]
        self.assertEqual(explicit["category_hint_matches"], {
            "likes": [{"hint": "desserts", "trait": "dish type"}],
            "avoids": [{"hint": "dishes containing fish", "trait": "ingredients"}],
        })
        self.assertEqual(flexible["category_hint_matches"]["avoids"], [])
        self.assertEqual(seafood["category_hint_matches"]["avoids"], [
            {"hint": "dishes containing seafood", "trait": "ingredients"},
        ])
        self.assertEqual(mixed["category_hint_matches"]["avoids"], [
            {"hint": "dishes containing fish", "trait": "ingredients"},
            {"hint": "dishes containing seafood", "trait": "ingredients"},
        ])
        self.assertIsNone(report["suggestion"])

    async def test_visit_joins_the_whole_public_gift_list_to_one_planets_private_journal(self):
        fixture = CookingCatalogue()
        role = fixture.role
        stamp = "2026-03-01T10:00:00Z"
        request = {"slug": "fixture", "candidates": ["recipe.13"]}
        gift = {"gift": "Cloud Tart", "reaction": "She asked for seconds"}

        async def public(path, **params):
            if path == "/datasets/neighbor-routines":
                return {"status": "ok", "data": {"sections": []}}
            return await fixture.fetch(path, **params)

        async def call(tool, **arguments):
            result = await server.mcp.call_tool(tool, arguments)
            return result[1] if isinstance(result, tuple) else json.loads(result[0].text)

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public):
            empty = await call("plan_neighbor_visit", **request)
            self.assertEqual(empty["visit_journal"], {"status": "no_planet"})
            chosen_empty = await call("plan_neighbor_visit", **request, planet=role)
            self.assertEqual(chosen_empty["visit_journal"]["status"], "nothing_saved")
            await call("record_bag_counts", **role, counts={"recipe.1": 2, "recipe.12": 1, "recipe.36": 9, "recipe.99": 7},
                       observed_at=stamp)
            bag_only = (await call("plan_neighbor_visit", **request))["visit_journal"]
            self.assertEqual([(row["name"], row["reaction"], row["quantity"]) for row in bag_only["bag_gifts"]],
                             [("Dish 01", "loved", 2), ("Dish 12", "liked", 1)])
            self.assertTrue(all(row["counted_at"].startswith("2026-03-01T10:00:00") for row in bag_only["bag_gifts"]))
            self.assertEqual(bag_only["gifts"], [])
            other = {"uid": "44", "server": role["server"]}
            await call("record_bag_counts", **other, counts={"recipe.99": 7}, observed_at=stamp)
            unlisted = (await call("plan_neighbor_visit", **request, planet=other))["visit_journal"]
            self.assertEqual((unlisted["bag_status"], unlisted["bag_gifts"]), ("no_listed_gift", []))
            self.assertIn("None of its 1 counted items", unlisted["bag_note"])
            self.assertNotIn("bag_note", bag_only)
            for day in range(2, 9):
                await call("record_neighbor_visit", **role, name="Cove", visited_at=f"2026-03-{day:02d}T12:00:00Z",
                           gift="Dish 01" if day == 8 else f"Gift {day}")
            await call("record_neighbor_visit", **role, name="Cove", visited_at="2026-03-10T12:00:00Z")
            await call("record_neighbor_visit", **role, name="fixture", gift="Silver Bun", note="She smiled",
                       gifted_on="2026-03-09", time_zone="UTC")
            await call("record_neighbor_visit", **role, name="Another Neighbor", gift="Hidden gift")
            await call("record_neighbor_visit", uid="43", server=role["server"], name="Cove", gift="Other planet gift")

            ambiguous = (await call("plan_neighbor_visit", **request, gift_given=gift))["visit_journal"]
            self.assertEqual(ambiguous["status"], "choose_planet")
            self.assertNotIn("gifts", ambiguous)
            self.assertNotIn("save_gift", ambiguous)
            report = (await call("plan_neighbor_visit", **request, planet=role, gift_given=gift))["visit_journal"]
            self.assertEqual(len(report["gifts"]), 5)
            self.assertEqual(report["gifts"][0]["gift"], "Dish 01")
            self.assertIn("recount", report["bag_gifts"][0])
            self.assertIn("more_gifts", report)
            self.assertEqual((report["gift_days"][0]["gift"], report["gift_days"][0]["note"]), ("Silver Bun", "She smiled"))
            self.assertEqual(report["gift_days"][0]["gifted_on"], "2026-03-09")
            self.assertEqual(report["gift_given"], {**gift, "saved_by_lookup": False,
                                                   "source": "player report in this conversation"})
            self.assertNotIn("Cloud Tart", str(await call("list_neighbor_visits", **role, name="Cove")))
            save = report["save_gift"]
            await call(save["tool"], **save["arguments"], visited_at="2026-03-11T12:00:00Z")
            saved = (await call("plan_neighbor_visit", **request, planet=role))["visit_journal"]
            self.assertEqual((saved["gifts"][0]["gift"], saved["gifts"][0]["note"]), ("Cloud Tart", "She asked for seconds"))
            for private_value in ("recipe.99", "Cloud Tart", "Silver Bun", "She asked for seconds", "Other planet gift"):
                self.assertNotIn(private_value, str(fixture.calls))

    async def test_reported_bond_uses_only_the_next_requirement_for_the_exact_neighbor(self):
        resident = {"kind": "neighbor", "id": "neighbor.1", "slug": "aster", "name": {"eng": "Aster"}}
        columns = [{"key": "neighbor", "type": "items"}, {"key": "level"}, {"key": "memo"}]
        rows = [
            {"neighbor": [{"ref": "neighbor.13"}], "level": 3, "memo": {"eng": "Other Memo"}},
            {"neighbor": [{"ref": "neighbor.1"}], "level": 3, "memo": {"eng": "Sample Memo", "deu": "Beispielnotiz"}},
            {"neighbor": [{"ref": "neighbor.1"}], "level": 5, "memo": {"eng": "Later Memo"}},
        ]
        table = {"sections": [{"id": "bond-memos", "columns": columns, "rows": rows}]}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.detail", side_effect=lambda *args: {
                "status": "ok", "source": "fixture", "data": resident}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **params: {
                    "status": "ok", "source": "fixture", "data": table}) as fetch:
            request = {"slug": "aster", "language": "deu"}
            _, basic = await server.mcp.call_tool("plan_neighbor_visit", request)
            self.assertNotIn("next_bond", basic)
            self.assertEqual(basic["pastimes"]["status"], "not_listed")
            fetch.assert_awaited_once_with("/datasets/neighbor-routines", langs="deu,eng")
            fetch.reset_mock()
            _, plan = await server.mcp.call_tool("plan_neighbor_visit", {**request, "bond_level": 2})
            fetch.assert_awaited_with("/datasets/bond-levels", langs="deu,eng")
            _, gap = await server.mcp.call_tool("plan_neighbor_visit", {**request, "bond_level": 3})
            roles = [{"uid": uid, "server": "test"} for uid in ("42", "43")]
            for role in roles:
                await server.mcp.call_tool("record_neighbor_report", {**role, "report_id": str(uuid4()), "report": {
                    "type": "bond", "neighbor": "Aster", "bond_level": 2, "source": "player_report",
                    "observed_at": "2026-03-01T10:00:00Z"}})
            _, several = await server.mcp.call_tool("plan_neighbor_visit", request)
            _, chosen = await server.mcp.call_tool("plan_neighbor_visit", {**request, "planet": roles[0]})

        self.assertEqual(plan["next_bond"]["requirements"], ["Beispielnotiz"])
        self.assertEqual(plan["next_bond"]["target_bond_level"], 3)
        # Several planets leave the gift answer whole and only the saved Bond open.
        self.assertEqual((several["status"], several["saved_bond"]["status"]), ("ok", "choose_planet"))
        self.assertNotIn("next_bond", several)
        self.assertEqual(chosen["next_bond"]["target_bond_level"], 3)
        self.assertEqual(gap["next_bond"]["status"], "no_listed_requirement")
        self.assertEqual(gap["next_bond"]["requirements"], [])

    async def test_a_visit_tells_what_the_resident_tends_to_do_and_when(self):
        resident = {"kind": "neighbor", "id": "neighbor.1", "slug": "aster", "name": {"eng": "Aster"}}

        def row(activity, hours, **extra):
            return {"activity": {"eng": activity, "deu": activity + " (de)"}, "hours": {"eng": hours},
                    "likes": {"eng": "Any weather"}, "early": {"eng": "Sometimes"}, "close": {"eng": "Often"}, **extra}

        table = {"sections": [
            {"id": "neighbor-13", "rows": [row("Someone else", "1:00–2:00")]},
            {"id": "neighbor-1", "rows": [row("Reading", "No set time"), row("Fishing", "6:00–9:00", avoids={"eng": "Rain"}),
                                          *(row(f"Idle {i}", "No set time") for i in range(5))]}]}
        with patch("petit_mcp.catalogue.detail", side_effect=lambda *args: {"status": "ok", "source": "fixture", "data": resident}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "source": "fixture", "data": table}) as fetch:
            _, visit = await server.mcp.call_tool("plan_neighbor_visit", {"slug": "aster", "language": "deu"})
            self.assertEqual(visit["pastimes"]["at_set_hours"], [
                {"activity": "Fishing (de)", "hours": "6:00–9:00", "likes": "Any weather", "avoids": "Rain", "early": "Sometimes", "close": "Often"}])
            self.assertEqual([entry["activity"] for entry in visit["pastimes"]["any_time"]],
                             ["Reading (de)", "Idle 0 (de)", "Idle 1 (de)", "Idle 2 (de)"])
            self.assertEqual(visit["pastimes"]["more"], 2)
            self.assertIn("not a timetable", visit["pastimes"]["note"])
            fetch.return_value = {"status": "source_unavailable"}
            _, visit = await server.mcp.call_tool("plan_neighbor_visit", {"slug": "aster"})
            self.assertEqual((visit["status"], visit["pastimes"]["status"]), ("ok", "source_unavailable"))

    async def test_source_categories_compare_public_candidates_without_assigning_a_reaction(self):
        entry = {"id": "neighbor.1", "kind": "neighbor", "slug": "aster", "name": "Aster", "extra": [
            {"label": {"eng": "Also likes"}, "value": {"eng": "Grilled dishes, Black", "deu": "Grillgerichte, Schwarz"}},
            {"label": {"eng": "Also dislikes"}, "value": {"eng": "Drinks", "deu": "Getränke"}},
        ]}
        items = [
            {"id": "recipe.1", "name": {"deu": "Grillgemüse"}, "extra": [
                {"label": {"eng": "Dish type"}, "value": {"eng": "Grilled Dish · Simple", "deu": "Grillgericht"}}]},
            {"id": "recipe.2", "name": {"deu": "Tee"}, "extra": [
                {"label": {"eng": "Dish type"}, "value": {"eng": "Drink · Simple", "deu": "Getränk"}}]},
        ]
        with patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "source": "fixture", "data": entry}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": items}) as lookup:
            result = await server.show_neighbor_gift_comparison("aster", ["recipe.1", "recipe.2"], language="deu")
        grill, tea = result["gifts"]["unlisted"]
        self.assertEqual(grill["catalogue_category_matches"], {
            "likes": [{"hint": "Grilled dishes", "trait": "dish type"}], "avoids": []})
        self.assertEqual(tea["catalogue_category_matches"], {
            "likes": [], "avoids": [{"hint": "Drinks", "trait": "dish type"}]})
        self.assertEqual(result["neighbor_profile"]["facts"]["also likes"], "Grillgerichte, Schwarz")
        self.assertIsNone(result["suggestion"])
        self.assertIsNone(result["category_hints"])
        self.assertEqual([args for args in lookup.await_args_list if args.args[0] == "/entities"],
                         [call("/entities", ids="recipe.1,recipe.2", langs="deu,eng")])

    async def test_cooking_gifts_uses_only_exact_favorites_and_the_selected_planet(self):
        role = {"uid": "42", "server": "garden"}
        resident = {"id": "neighbor.1", "kind": "neighbor", "name": "Aster", "slug": "aster",
                    "lovedGifts": [{"id": "recipe.1"}, {"id": "recipe.3"}, {"id": "recipe.4"}],
                    "likedGifts": [{"id": "recipe.2"}], "dislikedGifts": [{"id": "recipe.4"}]}
        rows = [{"dish": [{"ref": f"recipe.{i}", "name": f"Dish {i}"}], "cookware": "Oven"} for i in (1, 2, 4, 5)]

        async def detail(kind, slug, language):
            if kind == "neighbor":
                return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": resident}
            i = slug.removeprefix("dish-")
            return {"status": "ok", "data": {"kind": "recipe", "id": f"recipe.{i}", "dish": {
                "source": {"type": "neighbor", "neighbor": {"id": "neighbor.1", "name": {"eng": "Aster"}}},
                "slots": [
                {"label": "Fruit", "qty": 2, "options": [{"fits": [{"id": f"forage.{i}"}]}]}
            ]}}}

        def table(path, **params):
            if path == "/search-index":
                return {"status": "ok", "data": []}
            self.assertEqual(path, "/datasets/cooking")
            return {"status": "ok", "data": {"sections": [
                {"id": "dishes", "rows": rows},
                {"id": "dish-effects", "rows": [
                    {"dish": [{"ref": "recipe.1"}, {"ref": "recipe.4"}, {"ref": "recipe.5"}],
                     "gift": "Sample Effect", "gift_chance": 50},
                    {"dish": [{"ref": "recipe.2"}], "effect": "Sample Effect", "chance": 100},
                ]},
            ]}}

        def descriptions(refs, language):
            return {row["id"]: {"id": row["id"], "slug": row["id"].replace("recipe.", "dish-"),
                                "name": row["id"]} for row in refs}

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.detail", side_effect=detail), \
                patch("petit_mcp.catalogue.fetch", side_effect=table) as lookup, \
                patch("petit_mcp.catalogue.describe_items", side_effect=descriptions):
            server.record_bag_counts(**role, counts={"forage.1": 2, "forage.2": 0},
                                     observed_at=datetime.fromisoformat("2026-03-01T10:00:00Z"))
            server.record_bag_counts(**{**role, "server": "hill"}, counts={"forage.2": 5})
            server.record_collection_entry(**role, entry_id="recipe.1", name="Dish 1", state="discovered")
            request = {**role, "slug": "aster"}
            _, basic = await server.mcp.call_tool("plan_neighbor_gift_from_journal", request)
            self.assertNotIn("cooking", basic)
            self.assertEqual([(dish["name"], dish["uses"][0]["count"]) for dish in basic["dishes_to_cook"]["dishes"]], [("Dish 1", 2)])
            _, included = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {**request, "include_cooking": True})
            with patch.object(Journal, "recipe_planning_evidence", return_value={"recipe.1": "locked"}):
                _, locked = await server.mcp.call_tool("plan_neighbor_gift_from_journal", request)
            self.assertNotIn("dishes_to_cook", locked)
            _, learned = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {**request, "learned_only": True})
            _, effect = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {
                **request, "gift_effect": "Sample Effect"})
            _, other = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {
                **request, "server": "hill", "learned_only": True})
            server.record_neighbor_visit(**role, name="Sample Neighbor", gift="forage.1",
                                         visited_at=datetime.fromisoformat("2026-03-01T12:00:00Z"))
            _, after_gift = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {**request, "learned_only": True})
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**role, "recipe_id": "recipe.2", "name": "Dish 2", "mark": "learned",
                 "observed_at": "2026-03-02T10:00:00Z"}]})
            _, with_book = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {**request, "learned_only": True})
            self.assertEqual({dish["recipe_id"] for dish in with_book["cooking"]["dishes"]}, {"recipe.1", "recipe.2"})
            dish = next(row for row in with_book["cooking"]["dishes"] if row["recipe_id"] == "recipe.2")
            self.assertEqual(dish["recipe_evidence"]["recipe_book"]["mark"], "learned")
        self.assertNotIn("cooking", basic)
        ready, short = included["cooking"]["dishes"]
        self.assertEqual((ready["recipe_id"], ready["reaction"], ready["journal_state"], ready["stock_status"]),
                         ("recipe.1", "loved", "discovered", "covered_by_recorded_counts"))
        self.assertEqual(ready["recipe_source"]["neighbor"]["id"], "neighbor.1")
        self.assertEqual((short["recipe_id"], short["reaction"], short["journal_state"], short["stock_status"]),
                         ("recipe.2", "liked", "unrecorded", "need_more_ingredients"))
        self.assertEqual([dish["recipe_id"] for dish in learned["cooking"]["dishes"]], ["recipe.1"])
        self.assertEqual(learned["cooking"]["suggested_recipe_id"], "recipe.1")
        self.assertEqual(effect["cooking"]["gift_effect"], "Sample Effect")
        matching, = effect["cooking"]["dishes"]
        self.assertEqual((matching["recipe_id"], matching["reaction"], matching["stock_status"]),
                         ("recipe.1", "loved", "covered_by_recorded_counts"))
        self.assertEqual(matching["meal_effects"][0]["when"], "gifted")
        self.assertEqual(matching["meal_effects"][0]["chance_percent"], 50)
        self.assertEqual(other["cooking"]["status"], "no_learned_recipe_gifts_recorded")
        self.assertEqual(after_gift["cooking"]["dishes"][0]["stock_status"], "check_recent_gifts")
        self.assertIsNone(after_gift["cooking"]["suggested_recipe_id"])

    async def test_explicit_candidates_show_catalogue_traits_without_confirming_reaction(self):
        entry = {"id": "neighbor.1019", "kind": "neighbor", "slug": "heyu", "name": {"eng": "Heyu"},
                 "lovedGifts": [{"id": "recipe.1"}], "likedGifts": [], "dislikedGifts": []}
        candidate = {"id": "furniture.2", "kind": "furniture", "name": {"eng": "Sample Table"},
                     "extra": [{"label": {"eng": "Color"}, "value": {"eng": "White, Black"}},
                               {"label": {"eng": "Material"}, "value": {"eng": "Wood"}},
                               {"label": {"eng": "Quality"}, "value": {"eng": "Rare"}}]}
        with patch("petit_mcp.catalogue.detail", side_effect=lambda *args: {
                "status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": entry
        }), patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [candidate]}) as lookup:
            result = await server.plan_neighbor_visit("heyu", ["furniture.2"])
            unlisted, = result["gifts"]["unlisted"]
            self.assertEqual(unlisted["name"], "Sample Table")
            self.assertEqual(unlisted["catalogue_traits"], {"color": "White, Black", "material": "Wood"})
            self.assertEqual(unlisted["category_hint_matches"], {
                "likes": [{"hint": "white", "trait": "color"}, {"hint": "black", "trait": "color"}], "avoids": []})
            self.assertIsNone(result["suggestion"])
            self.assertEqual([args for args in lookup.await_args_list if args.args[0] == "/entities"],
                             [call("/entities", ids="recipe.1,furniture.2", langs="eng")])
            lookup.reset_mock()
            self.assertEqual(await server.show_neighbor_gift_comparison("heyu", ["furniture.2"]),
                             {key: value for key, value in result.items() if key != "visit_journal"})
            self.assertEqual([args for args in lookup.await_args_list if args.args[0] == "/entities"],
                             [call("/entities", ids="recipe.1,furniture.2", langs="eng")])
            lookup.reset_mock()
            journal = await neighbors.gift_from_records("heyu", "eng", [{"item_id": "furniture.2", "quantity": 3,
                "observed_at": "2026-03-01T10:00:00Z"}], {})
            self.assertIsNone(journal["suggestion"])
            self.assertTrue(journal["category_candidates"][0]["plausible"])
            self.assertEqual(journal["category_candidates"][0]["exact_reaction"], "unknown")
            self.assertEqual(lookup.await_args_list[0].kwargs["ids"], "recipe.1")
            self.assertTrue(all(call.kwargs == {"langs": "eng"} for call in lookup.await_args_list[1:]))

    async def test_translated_candidate_keeps_positive_and_negative_category_evidence_without_promoting_a_gift(self):
        entry = {"id": "neighbor.1", "kind": "neighbor", "slug": "harpeno", "name": "Sample Neighbor"}
        hints = {"likes": ["multicolored items", "wood"], "avoids": ["glass", "laptops"]}
        card = {"id": "furniture.1", "kind": "furniture", "name": {"deu": "Beispielstuhl"}, "extra": [
            {"label": {"eng": "Color"}, "value": {"eng": "Multicolor", "deu": "Bunt"}},
            {"label": {"eng": "Material"}, "value": {"eng": "Wood, Glass", "deu": "Holz, Glas"}},
            {"label": {"eng": "Type"}, "value": {"eng": "Laptop stands", "deu": "Laptop-Ständer"}},
        ]}
        with patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": entry}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [card]}) as fetch, \
                patch("petit_mcp.neighbors.category_hints", return_value=hints):
            _, result = await server.mcp.call_tool("plan_neighbor_visit", {
                "slug": "harpeno", "candidates": ["furniture.1"], "language": "deu"})
        item, = result["gifts"]["unlisted"]
        self.assertEqual(item["catalogue_traits"]["material"], "Holz, Glas")
        self.assertEqual(item["category_hint_matches"], {
            "likes": [{"hint": "multicolored items", "trait": "color"}, {"hint": "wood", "trait": "material"}],
            "avoids": [{"hint": "glass", "trait": "material"}]})
        self.assertNotIn("comparison_traits", item)
        self.assertIsNone(result["suggestion"])
        self.assertEqual([args for args in fetch.await_args_list if args.args[0] == "/entities"],
                         [call("/entities", ids="furniture.1", langs="deu,eng")])

    async def test_saved_round_clues_share_public_corpus_and_never_reserve(self):
        residents = [
            {"id": "neighbor.1", "kind": "neighbor", "slug": "aster", "name": "Aster",
             "dislikedGifts": [{"id": "furniture.2"}],
             "extra": [{"label": "Also likes", "value": "White, Flowers"}]},
            {"id": "neighbor.2", "kind": "neighbor", "slug": "brook", "name": "Brook",
             "extra": [{"label": "Also likes", "value": "White"}, {"label": "Also dislikes", "value": "Metal"}]},
        ]
        items = [{"id": f"furniture.{i}", "kind": "furniture", "name": f"Fixture {i}",
                  "extra": [{"label": "Color", "value": "White"}, {"label": "Material", "value": material}]}
                 for i, material in ((1, "Wood"), (2, "Metal"), (3, "Wood"))]
        at = "2026-03-01T10:00:00+00:00"
        records = [{"item_id": key, "quantity": quantity, "observed_at": at}
                   for key, quantity in (("furniture.1", 2), ("furniture.2", 1), ("furniture.3", 0), ("private.42", 7))]

        async def public(path, **params):
            return {"status": "ok", "source": "fixture", "observed_at": at,
                    "data": residents if path == "/neighbor" else items if path == "/furniture" else []}

        with patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
            result = await neighbors.pack_round({"suggestions": [{"name": name} for name in ("Aster", "Brook", "Private alias")]},
                records, "eng", {"furniture.1": datetime.fromisoformat("2026-03-01T11:00:00+00:00")})
        aster, brook, private = result["suggestions"]
        self.assertEqual(result["packing_list"], [])
        self.assertEqual([row["id"] for row in aster["category_candidates"]], ["furniture.1", "furniture.2"])
        self.assertTrue(aster["category_candidates"][0]["recount"])
        self.assertEqual(aster["category_candidates"][1]["exact_reaction"], "disliked")
        self.assertFalse(aster["category_candidates"][1]["plausible"])
        self.assertEqual(aster["unsupported_category_hints"], ["Flowers"])
        self.assertFalse(brook["category_candidates"][1]["plausible"])
        self.assertEqual(private["gift_status"], "unmatched_name")
        self.assertEqual(sum(call.args == ("/furniture",) for call in fetch.await_args_list), 1)
        self.assertNotIn("private.42", str(fetch.await_args_list))
        self.assertNotIn("Private alias", str(fetch.await_args_list))
        self.assertNotIn("furniture.1", str(fetch.await_args_list))

    async def test_round_clues_show_stock_already_packed_for_another_neighbor(self):
        residents = [
            {"id": "neighbor.1", "kind": "neighbor", "slug": "aster", "name": "Aster",
             "lovedGifts": [{"id": "furniture.1"}]},
            {"id": "neighbor.2", "kind": "neighbor", "slug": "brook", "name": "Brook",
             "extra": [{"label": "Also likes", "value": "White"}]},
        ]
        items = [{"id": f"furniture.{i}", "kind": "furniture", "name": f"Fixture {i}",
                  "extra": [{"label": "Color", "value": "White"}]} for i in (1, 2)]
        at = "2026-03-01T10:00:00+00:00"
        records = [{"item_id": f"furniture.{i}", "quantity": i, "observed_at": at} for i in (1, 2)]

        async def public(path, **params):
            return {"status": "ok", "source": "fixture", "observed_at": at,
                    "data": residents if path == "/neighbor" else items if path == "/furniture" else []}

        with patch("petit_mcp.catalogue.fetch", side_effect=public):
            result = await neighbors.pack_round({"suggestions": [{"name": "Aster"}, {"name": "Brook"}]},
                                               records, "eng", {})
        aster, brook = result["suggestions"]
        self.assertEqual(aster["gift"]["id"], "furniture.1")
        self.assertNotIn("gift", brook)
        spare, assigned = brook["category_candidates"]
        self.assertEqual([spare["id"], assigned["id"]], ["furniture.2", "furniture.1"])
        self.assertEqual((spare["planned_pack_quantity"], spare["planned_remaining_quantity"]), (0, 2))
        self.assertEqual((assigned["quantity"], assigned["counted_at"]), (1, at))
        self.assertEqual((assigned["planned_pack_quantity"], assigned["planned_remaining_quantity"]), (1, 0))
        self.assertTrue(assigned["plausible"])
        self.assertEqual([(row["id"], row["pack_quantity"]) for row in result["packing_list"]],
                         [("furniture.1", 1)])

    async def test_category_advice_cannot_promote_an_unlisted_gift(self):
        entry = {"id": "neighbor.1019", "kind": "neighbor", "slug": "heyu", "name": {"eng": "Heyu"},
                 "lovedGifts": [{"id": "sample.tea"}], "likedGifts": [], "dislikedGifts": [],
                 "galaxy": {"game": "petit-planet", "value": "sample-galaxy"},
                 "unlock": {"value": {"eng": "Meet during the sample event"}},
                 "extra": [{"label": {"eng": "Also likes"}, "value": {"eng": "White"}},
                           {"label": {"eng": "Voyage skills"}, "value": {"eng": "Expert: Harvesting"}}]}
        with patch("petit_mcp.catalogue.detail", side_effect=lambda *a: {
                "status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": entry
        }), patch("petit_mcp.catalogue.describe_items", return_value={}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": []}):
            visit = await server.plan_neighbor_visit("heyu", ["sample.white"])
            self.assertEqual(visit["category_hints"]["likes"], ["white", "black", "desserts"])
            self.assertEqual(visit["category_hints"]["avoids"], ["dishes containing fish", "dishes containing seafood"])
            self.assertEqual(visit["gifts"]["unlisted"], [{"id": "sample.white"}])
            self.assertEqual(visit["neighbor_profile"], {
                "galaxy": "sample-galaxy", "encounter": "Meet during the sample event",
                "facts": {"also likes": "White", "voyage skills": "Expert: Harvesting"}})
            self.assertIsNone(visit["suggestion"])
            entry["giftProfile"] = {"game": "none", "value": "none"}
            staff = await server.plan_neighbor_visit("heyu")
            self.assertIn("None in the game data", staff["neighbor_profile"]["gift_tastes"])
            entry["giftProfile"] = {"game": "known", "value": "known"}
            journal = await neighbors.gift_from_records("heyu", "eng", [{"item_id": "sample.white", "quantity": 3}], {})
            self.assertEqual(journal["category_hints"], visit["category_hints"])
            self.assertEqual(journal["neighbor_profile"], visit["neighbor_profile"])
            self.assertIsNone(journal["suggestion"])
            self.assertEqual(journal["check_bag_for"], [{"id": "sample.tea", "reaction": "loved"}])
            itinerary = {"suggestions": [{"name": "Heyu"}]}
            with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **params: {"status": "ok", "data": [entry]}):
                round_plan = await neighbors.pack_round(itinerary, [{"item_id": "sample.white", "quantity": 3}], "eng", {})
            self.assertEqual(round_plan["suggestions"][0]["category_hints"], visit["category_hints"])
            self.assertEqual(round_plan["packing_list"], [])
        self.assertIsNone(neighbors.category_hints("unknown"))

    async def test_a_neighbor_with_no_published_taste_points_to_the_counted_bag(self):
        source = {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z"}
        quiet = {"id": "neighbor.900", "kind": "neighbor", "slug": "quiet", "name": {"eng": "Quiet"}}
        with patch("petit_mcp.catalogue.detail", return_value={**source, "data": quiet}):
            unknown = await neighbors.gift_from_records("quiet", "eng", [], {})
        self.assertIn("No source lists anything Quiet likes", unknown["taste_unknown"])
        hinted = {**quiet, "extra": [{"label": {"eng": "Also likes"}, "value": {"eng": "White"}}]}
        loved = {**quiet, "lovedGifts": [{"id": "sample.tea"}]}
        for entry in (hinted, loved):
            with patch("petit_mcp.catalogue.detail", return_value={**source, "data": entry}), \
                    patch("petit_mcp.catalogue.fetch", return_value={**source, "data": []}):
                self.assertNotIn("taste_unknown", await neighbors.gift_from_records("quiet", "eng", [], {}))

    async def test_published_traits_find_a_likely_gift_in_the_bag(self):
        source = {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z"}
        sunny = {"id": "neighbor.901", "kind": "neighbor", "slug": "sunny", "name": {"eng": "Sunny"},
                 "likedTags": {"value": ["color:yellow", "creature:beetle"]}, "dislikedTags": {"value": ["creature:aquatic-creature"]},
                 "extra": [{"label": {"eng": "Also likes"}, "value": {"eng": "Yellow, Beetles"}},
                           {"label": {"eng": "Also dislikes"}, "value": {"eng": "Fish"}}]}
        # Some Neighbors publish only the traits, with no readable list of likes.
        terse = {**sunny, "extra": []}
        root = {"id": "forage.1", "kind": "forage", "name": {"eng": "Sample Root"},
                "countsAs": [{"key": "yellow-vegetable", "name": {"eng": "Yellow Vegetable"}}]}
        fish = {"id": "critter.1", "kind": "critter", "category": "fish", "name": {"eng": "Sample Fish"}}
        grain = {"id": "forage.2", "kind": "forage", "name": {"eng": "Sample Grain"}}
        tables = {"/forage": [root, grain], "/critter": [fish]}

        async def public(path, **params):
            return {**source, "data": [entry] if path == "/neighbor" else tables.get(path, [])}

        def bag(*ids):
            return [{"item_id": key, "quantity": 6, "observed_at": "2026-03-01T10:00:00Z"} for key in ids]

        for entry in (sunny, terse):
            with patch("petit_mcp.catalogue.detail", side_effect=lambda *args: {**source, "data": dict(entry)}), \
                    patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
                visit = await neighbors.gift_from_records("sunny", "eng", bag("forage.1", "forage.2", "critter.1"), {}, reserves={"forage.1": 2})
                stop, = (await neighbors.pack_round({"suggestions": [{"name": "Sunny"}]}, bag("forage.1", "forage.2", "critter.1"), "eng", {}))["suggestions"]
                self.assertNotIn("forage.1", str(fetch.await_args_list))
            for answer in (visit, stop):
                root_clue, fish_clue = answer["category_candidates"]
                self.assertEqual(root_clue["catalogue_category_matches"]["likes"],
                                 [{"hint": "yellow", "trait": "counts as Yellow Vegetable"}])
                self.assertTrue(root_clue["plausible"])
                self.assertEqual(root_clue["exact_reaction"], "unknown")
                self.assertFalse(fish_clue["plausible"])
                self.assertEqual(answer["unsupported_category_hints"], ["Beetles"] if entry is sunny else [])
            self.assertIsNone(visit["suggestion"])
            self.assertEqual(visit["also_counted_without_a_clue"], ["Sample Grain"])
            self.assertNotIn("also_counted_without_a_clue", stop)
            self.assertNotIn("taste_unknown", visit)
            self.assertEqual(visit["category_candidates"][0]["usable_quantity"], 4)

    async def test_unavailable_catalogue_keeps_dated_category_hints_without_a_gift_suggestion(self):
        unavailable = {"status": "source_unavailable", "source": "fixture"}
        with patch("petit_mcp.catalogue.detail", return_value=unavailable):
            visit = await server.plan_neighbor_visit("heyu", ["sample.white"])
            journal = await neighbors.gift_from_records("heyu", "eng", [{"item_id": "sample.white", "quantity": 3}], {})
            for answer in (visit, journal):
                self.assertEqual(answer["status"], "source_unavailable")
                self.assertIn("desserts", answer["category_hints"]["likes"])
                self.assertTrue(answer["category_hints"]["checked"])
                self.assertNotIn("suggestion", answer)
                self.assertNotIn("recorded_choices", answer)
            self.assertEqual(await server.plan_neighbor_visit("unknown"),
                             {**unavailable, "visit_journal": {"status": "no_planet"}})

    async def test_a_neighbor_answers_to_the_name_the_player_uses(self):
        entry = {"id": "neighbor.3", "kind": "neighbor", "slug": "sample-keeper", "name": {"eng": "Sample Keeper", "deu": "Musterhändler"},
                 "description": {"eng": "Runs the sample shop.", "deu": "Führt den Musterladen."},
                 "lovedGifts": [], "likedGifts": [], "dislikedGifts": []}

        def respond(path, **params):
            data = {"/neighbor": [entry], "/neighbor/sample-keeper": entry}.get(path)
            return {"status": "ok", "source": "fixture", "data": data} if data else {"status": "not_found"}
        with patch("petit_mcp.catalogue.fetch", side_effect=respond):
            for said, language in (("sample-keeper", "eng"), ("Sample Keeper", "eng"), ("MUSTERHÄNDLER", "deu"), ("Sample Keeper", "deu")):
                with self.subTest(said=said, language=language):
                    plan = await server.plan_neighbor_visit(said, language=language)
                    self.assertEqual(plan["neighbor"]["id"], "neighbor.3")
            self.assertEqual(plan["neighbor_profile"]["about"], "Führt den Musterladen.")
            for said in ("Nobody", "Nobody Here"):
                missing = await server.plan_neighbor_visit(said)
                self.assertEqual((missing["status"], missing["listed_neighbors"]), ("not_found", ["Sample Keeper"]))

    async def test_pre_launch_profiles_keep_their_encounter_caution_without_gift_advice(self):
        without_public_tables(self)
        for slug in ("frostia", "nerina"):
            entry = {"id": "neighbor.sample", "kind": "neighbor", "slug": slug,
                     "lovedGifts": [], "likedGifts": [], "dislikedGifts": []}
            with self.subTest(slug=slug), patch("petit_mcp.catalogue.detail", return_value={
                "status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": entry
            }):
                visit = await server.plan_neighbor_visit(slug)
            self.assertIn("before planning a visit or gift", visit["category_hints"]["caution"])
            self.assertEqual(visit["category_hints"]["likes"], [])
            self.assertEqual(visit["category_hints"]["checked"], "2026-12-16")
            self.assertIsNone(visit["suggestion"])

    async def test_gift_round_uses_the_most_recent_roster_available_at_plan_time(self):
        fixture = CookedGiftBudgetCatalogue()
        now = datetime.now(UTC).replace(microsecond=0)
        later = now + timedelta(seconds=90)
        earlier = now - timedelta(minutes=2)
        role = fixture.role
        book_args = {**role, "gifted_since": earlier.isoformat(), "lowest_favor_first": True}

        async def public_data(path, **params):
            if path == "/datasets/bond-levels":
                return {"status": "ok", "source": "fixture", "observed_at": fixture.stamp, "data": {"sections": []}}
            return await fixture.fetch(path, **params)

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                patch.object(server, "get_market_observation", return_value={"status": "no_observation"}), \
                patch("petit_mcp.server.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = now
            book = server.journal()
            card = {"role": role, "source": "fixture", "observed_at": later.isoformat(),
                    "facts": {"neighbors": {"entries": [{"name": "Brook", "favor_level": 1}]}}}
            book.remember(card)
            await server.mcp.call_tool("record_bag_counts", {**role, "counts": {"crop.8": 2}, "observed_at": now.isoformat()})
            _, waiting = await server.mcp.call_tool("plan_neighbor_gift_round", book_args)
            _, named = await server.mcp.call_tool("plan_neighbor_gift_round", {**book_args, "candidates": ["Aster", "Brook"]})
            _, promised = await server.mcp.call_tool("plan_neighbor_gift_round", {
                **book_args, "candidates": ["Aster"], "keep_in_bag": {"crop.8": 3}})
            self.assertEqual(promised["reserve_checks"], {"crop.8": {"requested": 3, "counted": 2, "shortfall": 1}})
            self.assertEqual(promised["packing_list"], [])
            _, birthdays = await server.mcp.call_tool("plan_resident_birthdays", {**role, "starting": now.date().isoformat()})
            self.assertEqual(birthdays["status"], "roster_observation_pending")
            self.assertEqual(birthdays["pending_roster_at"], later.isoformat())
            self.assertEqual(server.get_observed_neighbors(**role)["entries"][0]["name"], "Brook")
            self.assertEqual(waiting["suggestions"], [])
            self.assertEqual(waiting["packing_list"], [])
            self.assertIn("observation time", waiting["roster_action"])
            self.assertIn("observation time", server.plan_neighbor_round(**role)["action"])
            self.assertEqual(named["pending_roster_at"], later.isoformat())
            self.assertEqual([stop["name"] for stop in named["suggestions"]], ["Aster", "Brook"])
            self.assertTrue(all("favor_level" not in stop for stop in named["suggestions"]))
            self.assertEqual(named["packing_list"][0]["id"], "crop.8")
            book.remember({**card, "observed_at": earlier.isoformat(), "facts": {
                "neighbors": {"entries": [{"name": "Aster", "favor_level": 2}]}}})
            _, visit = await server.mcp.call_tool("what_should_i_do_next", {**book_args, "pack_round_gifts": True})
            round_plan = visit["neighbor_round"]
            self.assertEqual(round_plan["remaining"], ["Aster"])
            self.assertEqual(round_plan["roster_observed_at"], earlier.isoformat())
            self.assertEqual(round_plan["pending_roster_at"], later.isoformat())
            self.assertEqual(round_plan["favor_levels"], {"Aster": 2})
            self.assertEqual(round_plan["packing_list"][0]["pack_quantity"], 1)
            self.assertEqual(visit["reading_times"]["neighbors"], earlier.isoformat())
            self.assertEqual(server.plan_neighbor_round(**role)["suggestions"][0]["name"], "Aster")
            planner_time.now.return_value = later
            _, opened = await server.mcp.call_tool("plan_neighbor_gift_round", book_args)
            self.assertEqual([stop["name"] for stop in opened["suggestions"]], ["Brook"])
            self.assertEqual(opened["suggestions"][0]["favor_level"], 1)
            self.assertNotIn("pending_roster_at", opened)

    async def test_packed_play_plan_uses_saved_bond_for_the_next_memo(self):
        role = {"uid": "42", "server": "test"}
        observed_at = "2026-03-01T10:00:00Z"
        resident = {"kind": "neighbor", "id": "neighbor.1", "slug": "fixture",
                    "name": {"eng": "Fixture Neighbor"}, "lovedGifts": []}
        memos = {"sections": [{"id": "bond-memos",
                               "columns": [{"key": "neighbor", "type": "items"}, {"key": "level"}, {"key": "memo"}],
                               "rows": [{"neighbor": [{"ref": "neighbor.1"}], "level": 3,
                                         "memo": {"eng": "The Orchard Bell"}}]}]}
        async def public_data(path, **_):
            return {"status": "ok", "source": "fixture", "observed_at": observed_at,
                    "data": {"/neighbor": [resident], "/datasets/bond-levels": memos,
                             "/search-index": [{"id": "recipe.0", "name": "Unrelated dish"}]}[path]}

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                patch.object(server, "get_market_observation", return_value={"status": "no_observation"}):
            server.journal().remember({"role": role, "observed_at": observed_at, "source": "fixture",
                "facts": {"neighbors": {"entries": [{"name": "Fixture Neighbor", "favor_level": 7}]}}})
            _, favor_only = await server.mcp.call_tool("plan_neighbor_gift_round", {
                **role, "gifted_since": observed_at, "candidates": ["Fixture Neighbor"],
            })
            self.assertNotIn("next_bond", favor_only["suggestions"][0])
            await server.mcp.call_tool("record_neighbor_report", {**role, "report_id": str(uuid4()), "report": {
                "type": "bond", "neighbor": "Fixture Neighbor", "bond_level": 2,
                "source": "player_report", "observed_at": observed_at,
            }})
            _, play = await server.mcp.call_tool("what_should_i_do_next", {
                **role, "gifted_since": observed_at, "pack_round_gifts": True,
            })
            _, standalone = await server.mcp.call_tool("plan_neighbor_gift_round", {
                **role, "gifted_since": observed_at, "candidates": ["Fixture Neighbor"], "keep_order": True,
            })
        route = play["neighbor_round"]
        stop, = route["gift_stops"]
        self.assertIn("next_bond", stop)
        self.assertEqual(route["role"], role)
        self.assertEqual(stop["favor_level"], 7)
        self.assertEqual(stop["reported_bond"]["bond_level"], 2)
        self.assertEqual(stop["next_bond"]["requirements"], ["The Orchard Bell"])
        self.assertEqual(stop["next_bond"]["target_bond_level"], 3)
        self.assertEqual(stop["next_bond"], standalone["suggestions"][0]["next_bond"])
        self.assertEqual(datetime.fromisoformat(route["roster_observed_at"]), datetime.fromisoformat(observed_at))
        self.assertEqual(route["packing_list"], [])

    def test_dated_favor_in_round_and_comparison_requires_two_known_levels(self):
        role = {"uid": "42", "server": "test"}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}):
            book = server.journal()
            for day, entries in enumerate(([{"name": "Vale"}], [{"name": "Vale", "favor_level": 2}],
                                           [{"name": "Vale", "favor_level": 3}]), 1):
                book.remember({"role": role, "source": "card", "observed_at": f"2026-03-0{day}T10:00:00Z",
                               "facts": {"neighbors": {"entries": entries}}})
                if day == 2:
                    self.assertEqual(book.changes(**role, neighbor_roster=True)["favor_level_changes"], [])
            self.assertEqual(server.get_observed_neighbors(**role)["entries"][0]["favor_level"], 3)
            self.assertEqual(server.plan_neighbor_round(**role)["suggestions"][0]["favor_level"], 3)
            self.assertEqual(book.changes(**role, neighbor_roster=True)["favor_level_changes"],
                             [{"name": "Vale", "before": 2, "after": 3}])

    async def test_later_dated_gifts_wait_for_their_time(self):
        role = {"uid": "42", "server": "test"}
        round_start, now = (datetime(2026, 3, 2, hour, tzinfo=UTC) for hour in (8, 12))
        with TemporaryDirectory() as state:
            book = Journal(Path(state) / "journal.sqlite3")
            for name, stamp, gift in (("Aster", now - timedelta(hours=1), "crop.8"), ("Aster", now + timedelta(hours=1), "crop.9"),
                                      ("Brook", now + timedelta(hours=1), "crop.8")):
                book.record_visit(Visit(**role, name=name, visited_at=stamp, gift=gift))
            book.record_day_gift(DayGift(**role, name="Cove", gift="crop.8", gifted_on=date(2026, 3, 3), time_zone="UTC"))
            early = book.gifted_neighbors_since(**role, since=round_start, at=now)
            history = book.latest_neighbor_gifts(**role, at=now)
            visits = book.latest_visits(**role, at=now)
            arrived = book.gifted_neighbors_since(**role, since=round_start, at=now + timedelta(days=1))

        self.assertEqual({name: datetime.fromisoformat(at) for name, at in early.items()}, {"aster": now - timedelta(hours=1)})
        self.assertEqual({name: row["gift"] for name, row in history.items()}, {"aster": "crop.8"})
        self.assertEqual([(row["name"], row["gift"]) for row in visits], [("Aster", "crop.8")])
        self.assertEqual(set(arrived), {"aster", "brook", "cove"})

    async def test_play_plan_keeps_cooked_gift_ingredients_out_of_the_sale(self):
        fixture = CookedGiftBudgetCatalogue()
        shop = {"status": "ok", "observed_at": fixture.stamp, "crop_period_expired": False, "facts": fixture.facts}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fixture.fetch), \
                patch.object(server, "get_market_observation", return_value=shop):
            book = server.journal()
            book.remember({"role": fixture.role, "observed_at": fixture.stamp, "source": "fixture",
                           "facts": {"neighbors": {"entries": [{"name": name} for name in fixture.names]}}})
            await server.mcp.call_tool("record_recipe_book", {"entries": [fixture.learned]})
            await server.mcp.call_tool("record_bag_counts", {**fixture.role, "counts": {"crop.8": 7}, "observed_at": fixture.stamp})
            cutoff = {**fixture.role, "gifted_since": fixture.stamp}
            _, standalone = await server.mcp.call_tool("plan_neighbor_gift_round", cutoff)
            _, visit = await server.mcp.call_tool("what_should_i_do_next", {
                **cutoff, "pack_round_gifts": True, "home_only": True, "crafts_before_sale": {"bread": 1}})
            self.assertEqual(book.ingredient_counts(**fixture.role)[0]["quantity"], 7)
            await server.mcp.call_tool("record_bag_counts", {**fixture.role, "counts": {"crop.8": 4},
                                                              "observed_at": "2026-03-01T10:00:01Z"})
            _, short = await server.mcp.call_tool("what_should_i_do_next", {
                **cutoff, "pack_round_gifts": True, "home_only": True, "crafts_before_sale": {"bread": 1}})

        self.assertEqual(standalone["cooking_ingredients_reserved"], {"crop.8": 2})
        sale = visit["recorded_harvest"]
        self.assertEqual(sale["stacks"][0]["available_to_sell"], 2)
        self.assertEqual(sale["sale"]["home"]["total_proceeds"], 10)
        self.assertEqual(sale["recipe_reserve"]["quantities"], {"crop.8": 2})
        round_plan = visit["neighbor_round"]
        self.assertEqual(round_plan["cooking_ingredients_reserved"], {"crop.8": 2})
        aster, brook, cove = round_plan["gift_stops"]
        self.assertEqual(aster["gift"]["id"], "crop.8")
        self.assertEqual(brook["cooking_gift"]["id"], "recipe.1")
        self.assertNotIn("cooking_gift", cove)
        self.assertEqual(sale["keep_breakdown"]["crop.8"]["gift_quantity"], 3)
        self.assertIn("Garden Soup for Brook", sale["keep_breakdown"]["crop.8"]["summary"])
        shortage = short["recorded_harvest"]
        self.assertEqual(shortage["status"], "check_recipe_before_sale")
        self.assertEqual(shortage["keep_breakdown"]["crop.8"]["keep_quantity"], 3)
        ingredient = shortage["crafting_plan"]["recipes"][0]["requirements"][0]
        self.assertEqual(ingredient["stock"]["unfilled"], 1)
        self.assertNotIn("sale", shortage)

    async def test_unconfirmed_cooking_card_does_not_hold_stock_for_a_gift(self):
        fixture = CookedGiftBudgetCatalogue()
        shop = {"status": "ok", "observed_at": fixture.stamp, "crop_period_expired": False, "facts": fixture.facts}
        cutoff = {**fixture.role, "gifted_since": fixture.stamp}
        card_status = "recipe_card_mismatch"

        async def public_data(path, **params):
            if path == "/recipe/garden-soup":
                if card_status == "recipe_card_mismatch":
                    return await fixture.fetch("/recipe/bread", **params)
                return {"status": "ok", "data": {**fixture.soup,
                    "materials": [{"item": fixture.stalk, "qty": 2}]}}
            return await fixture.fetch(path, **params)

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                patch.object(server, "get_market_observation", return_value=shop):
            server.journal().remember({"role": fixture.role, "observed_at": fixture.stamp, "source": "fixture",
                "facts": {"neighbors": {"entries": [{"name": name} for name in fixture.names]}}})
            await server.mcp.call_tool("record_recipe_book", {"entries": [fixture.learned]})
            await server.mcp.call_tool("record_bag_counts", {
                **fixture.role, "counts": {"crop.8": 7}, "observed_at": fixture.stamp,
            })
            for card_status in ("recipe_card_mismatch", "craft_recipe"):
                with self.subTest(card=card_status):
                    _, round_plan = await server.mcp.call_tool("plan_neighbor_gift_round", cutoff)
                    _, visit = await server.mcp.call_tool("what_should_i_do_next", {
                        **cutoff, "pack_round_gifts": True, "home_only": True, "crafts_before_sale": {"bread": 1},
                    })
                    for plan, key in ((round_plan, "suggestions"), (visit["neighbor_round"], "gift_stops")):
                        brook = next(stop for stop in plan[key] if stop["name"] == "Brook")
                        self.assertEqual(brook["recipe_card_check"]["status"], card_status)
                        self.assertEqual(brook["recipe_card_check"]["recipe_id"], fixture.soup["id"])
                        self.assertNotIn("cooking_gift", brook)
                        self.assertFalse(plan.get("cooking_ingredients_reserved"))
                        self.assertEqual(plan["packing_list"][0]["pack_quantity"], 1)
                    sale = visit["recorded_harvest"]
                    self.assertEqual(sale["recipe_reserve"]["quantities"], {"crop.8": 2})
                    self.assertEqual(sale["stacks"][0]["available_to_sell"], 4)
                    self.assertEqual(sale["sale"]["home"]["total_proceeds"], 20)

    async def test_future_count_waits_in_the_shared_gift_recipe_and_sale_bag(self):
        fixture = CookedGiftBudgetCatalogue()
        now = datetime.now(UTC).replace(microsecond=0)
        future = now + timedelta(seconds=90)
        shop = {"status": "ok", "observed_at": now.isoformat(), "crop_period_expired": False, "facts": {
            **fixture.facts, "crops": [*fixture.facts["crops"], {"id": 9, "name": "Rice", "unit_price": 5}],
        }}
        cutoff = {**fixture.role, "gifted_since": fixture.stamp}

        async def public_data(path, **params):
            result = await fixture.fetch(path, **params)
            if path == "/datasets/crop-grades":
                result["data"]["sections"][0]["rows"].append({"item": [{"ref": "crop.9", "name": "Rice"}]})
            return result

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                patch.object(server, "get_market_observation", return_value=shop), \
                patch("petit_mcp.server.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = now
            server.journal().remember({"role": fixture.role, "observed_at": fixture.stamp, "source": "fixture",
                "facts": {"neighbors": {"entries": [{"name": name} for name in fixture.names]}}})
            await server.mcp.call_tool("record_recipe_book", {"entries": [fixture.learned]})
            await server.mcp.call_tool("record_bag_counts", {
                **fixture.role, "counts": {"crop.8": 7}, "observed_at": future.isoformat(),
            })
            await server.mcp.call_tool("record_bag_counts", {
                **fixture.role, "counts": {"crop.9": 2}, "observed_at": now.isoformat(),
            })
            _, preview = await server.mcp.call_tool("plan_neighbor_gift_round", cutoff)
            request = {**cutoff, "pack_round_gifts": True, "home_only": True}
            _, plan = await server.mcp.call_tool("what_should_i_do_next", request)
            _, recipe = await server.mcp.call_tool("what_should_i_do_next", {**request, "crafts_before_sale": {"bread": 1}})

            for result in (preview, plan["neighbor_round"]):
                self.assertEqual(result["packing_list"], [])
                self.assertFalse(result.get("cooking_ingredients_reserved"))
                self.assertEqual([row["item_id"] for row in result["future_counts"]], ["crop.8"])
            sale = plan["recorded_harvest"]
            self.assertEqual([row["item_id"] for row in sale["future_counts"]], ["crop.8"])
            self.assertEqual([row["item_id"] for row in sale["stacks"]], ["crop.9"])
            self.assertEqual(sale["sale"]["home"]["total_proceeds"], 10)
            self.assertEqual(recipe["recorded_harvest"]["status"], "check_recipe_before_sale")

            _, single = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {**fixture.role, "slug": "aster"})
            direct_sale = await server.plan_recorded_harvest_sale(**fixture.role, home_only=True)
            self.assertIsNone(single["suggestion"])
            self.assertEqual(direct_sale["sale"]["home"]["total_proceeds"], 10)
            self.assertEqual(single["future_counts"], preview["future_counts"])
            self.assertEqual(direct_sale["future_counts"], preview["future_counts"])
            self.assertEqual(direct_sale["stacks"], sale["stacks"])

            planner_time.now.return_value = future
            _, single = await server.mcp.call_tool("plan_neighbor_gift_from_journal", {**fixture.role, "slug": "aster"})
            self.assertEqual(single["suggestion"]["id"], "crop.8")
            self.assertNotIn("future_counts", single)
            _, usable = await server.mcp.call_tool("what_should_i_do_next", request)
            self.assertEqual(usable["neighbor_round"]["packing_list"][0]["id"], "crop.8")
            self.assertEqual(usable["neighbor_round"]["cooking_ingredients_reserved"], {"crop.8": 2})
            self.assertEqual(usable["recorded_harvest"]["sale"]["home"]["total_proceeds"], 30)
            self.assertNotIn("future_counts", usable["neighbor_round"])

    async def test_reset_overlap_keeps_an_optional_gift_from_using_the_confirmed_round_budget(self):
        fixture = CookedGiftBudgetCatalogue()
        shop = {"status": "ok", "observed_at": fixture.stamp, "crop_period_expired": False, "facts": fixture.facts}
        cutoff = {**fixture.role, "gifted_since": fixture.stamp}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fixture.fetch), \
                patch.object(server, "get_market_observation", return_value=shop):
            server.journal().remember({"role": fixture.role, "observed_at": fixture.stamp, "source": "fixture", "facts": {
                "neighbors": {"entries": [{"name": name} for name in fixture.names]}}})
            await server.mcp.call_tool("record_recipe_book", {"entries": [fixture.learned]})
            await server.mcp.call_tool("record_neighbor_visit", {**fixture.role, "name": "Aster", "gift": "Sample button",
                "gifted_on": "2026-03-01", "time_zone": "UTC"})
            await server.mcp.call_tool("record_bag_counts", {**fixture.role, "counts": {"crop.8": 3}, "observed_at": fixture.stamp})
            _, standalone = await server.mcp.call_tool("plan_neighbor_gift_round", cutoff)
            _, visit = await server.mcp.call_tool("what_should_i_do_next", {**cutoff, "pack_round_gifts": True, "home_only": True})
            _, first_only = await server.mcp.call_tool("plan_neighbor_gift_round", {**cutoff, "limit": 1})
            await server.mcp.call_tool("record_bag_counts", {**fixture.role, "counts": {"crop.8": 2},
                                                              "observed_at": "2026-03-01T10:00:01Z"})
            _, scarce = await server.mcp.call_tool("plan_neighbor_gift_round", cutoff)
            await server.mcp.call_tool("record_neighbor_visit", {**fixture.role, "name": "Brook", "gift": "Sample ribbon",
                "gifted_on": "2026-03-01", "time_zone": "UTC"})
            await server.mcp.call_tool("record_bag_counts", {**fixture.role, "counts": {"crop.8": 3},
                                                              "observed_at": "2026-03-01T10:00:02Z"})
            _, possible = await server.mcp.call_tool("plan_neighbor_gift_round", cutoff)

        for result, stops in ((standalone, standalone["suggestions"]), (visit["neighbor_round"], visit["neighbor_round"]["gift_stops"])):
            by_name = {stop["name"]: stop for stop in stops}
            pending = by_name["Aster"]
            self.assertTrue(pending["gift_timing_uncertain"]["cutoff_uncertain"])
            self.assertNotIn("gift", pending)
            self.assertEqual(pending["gift_if_needed"]["id"], "crop.8")
            self.assertEqual(by_name["Brook"]["cooking_gift"]["id"], "recipe.1")
            self.assertEqual(result["packing_list"], [])
            self.assertEqual(result["cooking_ingredients_reserved"], {"crop.8": 2})
        self.assertEqual(visit["recorded_harvest"]["stacks"][0]["available_to_sell"], 1)
        self.assertEqual(first_only["suggestions"][0]["name"], "Brook")
        scarce_stops = {stop["name"]: stop for stop in scarce["suggestions"]}
        self.assertNotIn("gift_if_needed", scarce_stops["Aster"])
        self.assertEqual(scarce_stops["Brook"]["cooking_gift"]["id"], "recipe.1")
        possible_stops = {stop["name"]: stop for stop in possible["suggestions"]}
        self.assertEqual(possible_stops["Brook"]["cooking_gift_if_needed"]["ingredients_used"], {"crop.8": 2})
        self.assertNotIn("cooking_gift", possible_stops["Brook"])
        self.assertEqual(possible["cooking_ingredients_reserved"], {})
        self.assertEqual(possible["remaining_counts"]["crop.8"]["usable_quantity"], 3)

    async def test_reserve_the_whole_round_before_cooking_and_selling(self):
        day = date(2026, 3, 1)
        since = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        role = {"uid": "42", "server": "one"}
        choices = {**role, "birthdays_on": day, "visits_since": since, "pack_round_gifts": True}
        vale = {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Vale"}, "slug": "vale",
                "birthday": {"value": {"month": 3, "day": 1}}, "lovedGifts": [{"id": "crop.1"}],
                "likedGifts": [{"id": "crop.2"}]}
        brook = {"id": "neighbor.2", "kind": "neighbor", "name": {"eng": "Brook"}, "slug": "brook",
                 "lovedGifts": [{"id": "crop.1"}]}
        with TemporaryDirectory() as tmp, patch.dict("os.environ", {"PETIT_STATE_DIR": tmp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": [vale, brook]}) as fetch, \
                patch("petit_mcp.catalogue.describe_items", return_value={}):
            server.journal().remember({"role": role, "observed_at": since.isoformat(), "source": "fixture",
                                       "facts": {"neighbors": {"entries": [{"name": "Brook"}, {"name": "Vale", "favor_level": 0}]}}})
            server.record_bag_counts(**role, counts={"crop.1": 1})
            for prioritize, recipient in [(False, "Brook"), (True, "Vale")]:
                play = await server.what_should_i_do_next(**role, visits_since=since, pack_round_gifts=True,
                                                          lowest_favor_first=prioritize)
                stops = play["neighbor_round"]
                self.assertEqual(stops["remaining"][0], recipient)
                self.assertEqual(stops["favor_levels"], {"Vale": 0})
                self.assertEqual([s["name"] for s in stops["gift_stops"] if s.get("gift")], [recipient])
                self.assertEqual(play["recorded_harvest"]["status"], "all_reserved")
            fetch.reset_mock()
            server.record_bag_counts(**role, counts={"crop.1": 1, "crop.2": 1})
            result = await server.what_should_i_do_next(**choices)
            self.assertEqual(fetch.await_args_list, [call("/neighbor", langs="eng"), call("/crop", langs="eng")])
            route, bag = result["neighbor_round"], result["recorded_harvest"]
            self.assertEqual(route["remaining"], ["Vale", "Brook"])
            self.assertEqual([s["gift"]["id"] for s in route["gift_stops"]], ["crop.2", "crop.1"])
            self.assertEqual(result["birthday_plan"]["packing_list"], route["packing_list"][:1])
            self.assertEqual(bag["round_reserve"], route["packing_list"])
            self.assertNotIn("birthday_reserve", bag)
            self.assertEqual(bag["status"], "all_reserved")
            recipe = {"status": "ok", "requirements": [{"label": "Wheat", "quantity": 1, "alternatives": [{"id": "crop.2"}]}]}
            with patch("petit_mcp.recipes.plan", return_value=recipe):
                short = await server.what_should_i_do_next(**choices, crafts_before_sale={"buns": 1})
                self.assertEqual(short["recorded_harvest"]["status"], "check_recipe_before_sale")
                server.record_neighbor_visit(**role, name="Brook", visited_at=since, note="Keep this private")
                updated = await server.what_should_i_do_next(**choices, crafts_before_sale={"buns": 1})
                self.assertEqual(updated["neighbor_round"]["remaining"], ["Vale"])
                self.assertEqual(updated["recorded_harvest"]["recipe_reserve"]["quantities"], {"crop.2": 1})
                self.assertEqual(updated["recorded_harvest"]["status"], "all_reserved")
                self.assertNotIn("Keep this private", str(updated))
            self.assertEqual([r["quantity"] for r in server.journal().ingredient_counts(**role)], [1, 1])
            with self.assertRaisesRegex(ValueError, "visits_since"):
                await server.what_should_i_do_next(**role, pack_round_gifts=True)
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
                with self.assertRaises(neighbors.GiftGuideUnavailable):
                    await server.what_should_i_do_next(**choices)

            server.record_neighbor_visit(**role, name="Vale", visited_at=since, gift="Earlier gift")
            server.record_neighbor_visit(**role, name="Vale", visited_at=since + timedelta(minutes=5))
            gifting = await server.what_should_i_do_next(
                **role, birthdays_on=day, gifted_since=since, pack_round_gifts=True)
            route, bag = gifting["neighbor_round"], gifting["recorded_harvest"]
            self.assertEqual(route["gifted_since"], since.isoformat())
            self.assertEqual(route["remaining"], ["Brook"])
            self.assertEqual(route["reported"], ["Vale"])
            self.assertEqual([item["id"] for item in bag["round_reserve"]], ["crop.1"])
            self.assertIn("Birthday gifts already recorded", gifting["birthday_plan"]["message"])
            self.assertNotIn("Keep this private", str(gifting))
            self.assertEqual([r["quantity"] for r in server.journal().ingredient_counts(**role)], [1, 1])

    async def test_gift_after_count_follows_the_stack_until_recount_or_correction(self):
        counted = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        given = datetime.fromisoformat("2026-03-01T11:30:00+01:00")
        later = datetime.fromisoformat("2026-03-01T11:00:00+00:00")
        role = {"uid": "42", "server": "one"}
        vale = {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Vale"}, "slug": "vale",
                "birthday": {"value": {"month": 3, "day": 1}}, "lovedGifts": [{"id": "forage.1"}]}
        with TemporaryDirectory() as tmp, patch.dict("os.environ", {"PETIT_STATE_DIR": tmp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": [vale]}), \
                patch("petit_mcp.catalogue.detail", side_effect=lambda *_: {
                    "status": "ok", "source": "fixture", "observed_at": counted.isoformat(), "data": vale}), \
                patch("petit_mcp.catalogue.describe_items", return_value={"forage.1": {"id": "forage.1", "name": "Pear"}}):
            server.journal().remember({"role": role, "observed_at": counted.isoformat(), "source": "fixture",
                                       "facts": {"neighbors": {"entries": [{"name": "Vale"}]}}})
            server.record_ingredient_count(**role, item_id="forage.1", quantity=1, observed_at=counted)
            server.record_neighbor_visit("42", "two", "Brook", later, gift="Pear")
            server.record_neighbor_visit(**role, name="Cove", visited_at=counted, gift="Pear")
            fresh = await server.plan_neighbor_gift_round(**role)
            self.assertNotIn("recount", fresh["packing_list"][0])
            server.record_neighbor_visit(**role, name="Cove", visited_at=given, gift="PEAR", note="Private note")
            server.record_neighbor_visit(**role, name="Cove", visited_at=later)
            packed = await server.plan_neighbor_gift_round(**role)
            self.assertEqual(packed["suggestions"][0]["gift_status"], "recount_before_packing")
            self.assertEqual(packed["packing_list"][0]["counted_quantity"], 1)
            self.assertNotIn("Private note", str(packed))
            single = await server.plan_neighbor_gift_from_journal(**role, slug="vale")
            first = await server.what_should_i_do_next(**role, birthdays_on=counted.date())
            for gift in [single["suggestion"], packed["packing_list"][0], first["birthday_plan"]["suggestions"][0]["gift"]]:
                self.assertEqual(datetime.fromisoformat(gift["gifted_at"]), given)
                self.assertIn("Recount Pear", gift["recount"])
            self.assertIn("Recount Pear", first["recommendations"][0]["reason"])
            server.forget_neighbor_visit(**role, name="Cove", visited_at=given)
            self.assertEqual(await server.plan_neighbor_gift_round(**role), fresh)
            server.record_neighbor_visit(**role, name="Cove", visited_at=given, gift="FORAGE.1")
            by_id = await server.plan_resident_birthdays(**role, starting=counted.date())
            self.assertIn("recount", by_id["packing_list"][0])
            server.record_ingredient_count(**role, item_id="forage.1", quantity=1, observed_at=later)
            updated = await server.plan_neighbor_gift_round(**role)
            self.assertNotIn("recount", updated["packing_list"][0])

    async def test_resident_birthdays_cross_year_and_share_only_public_catalogue_inputs(self):
        residents = ["Willow", "Birch", "Juniper", "February", "Busted", "Private alias", "Twin"]
        rows = [("Juniper", 1, 2), ("Birch", 1, 1), ("Willow", 12, 31), ("February", 2, 29),
                ("Busted", 2, 31), ("Twin", 1, 1), ("Twin", 12, 31)]
        table = [{"id": f"neighbor.{i}", "kind": "neighbor", "name": {"eng": name},
                  "birthday": {"value": {"month": month, "day": day}}, "lovedGifts": [{"id": "item.1"}],
                  "unlock": {"value": {"eng": "Meet on a sample islet"}}}
                 for i, (name, month, day) in enumerate(rows)]
        stamp = "2026-12-30T12:00:00+00:00"
        with patch("petit_mcp.server.datetime", wraps=datetime) as planner_time, \
                TemporaryDirectory() as tmp, patch.dict("os.environ", {"PETIT_STATE_DIR": tmp}), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}) as fetch, patch(
                "petit_mcp.catalogue.describe_items", return_value={}) as gifts:
            planner_time.now.return_value = datetime.fromisoformat(stamp)
            server.journal().remember({"role": {"uid": "42", "server": "one"}, "observed_at": stamp, "source": "fixture",
                                       "facts": {"neighbors": {"entries": [{"name": n} for n in residents],
                                                               "returned_count": len(residents) + 1}}})
            server.record_ingredient_count("42", "one", "item.1", 1, datetime.fromisoformat(stamp))
            result = await server.plan_resident_birthdays(date(2026, 12, 31), uid="42", server="one", days=2)
            self.assertEqual([(r["name"], r["days_until"]) for r in result["suggestions"]], [("Willow", 0), ("Birch", 1)])
            self.assertEqual(result["suggestions"][1]["birthday_on"], "2027-01-01")
            self.assertNotIn("sample islet", str(result))
            self.assertIn("Already lives on this planet", result["suggestions"][0]["where"])
            self.assertEqual(result["packing_list"][0]["pack_quantity"], 1)
            self.assertEqual(result["unnamed_roster_rows"], 1)
            self.assertEqual({r["name"]: r["reason"] for r in result["unresolved"]},
                             {"Busted": "unknown_birthday", "Twin": "ambiguous_name", "Private alias": "unmatched_name"})
            self.assertCountEqual(fetch.await_args_list,
                                  [call("/neighbor", langs="eng"), call("/item", langs="eng")])
            self.assertNotIn("Private alias", str(gifts.await_args))
            day = date(2026, 12, 31)
            planner_time.now.return_value = datetime.fromisoformat(stamp) - timedelta(minutes=1)
            early = await server.what_should_i_do_next(birthdays_on=day)
            self.assertEqual(early["birthday_plan"]["future_counts"][0]["item_id"], "item.1")
            self.assertEqual(early["birthday_plan"]["packing_list"], [])
            week = await server.plan_resident_birthdays(day, uid="42", server="one")
            self.assertEqual(week["future_counts"], early["birthday_plan"]["future_counts"])
            self.assertEqual(week["packing_list"], [])
            self.assertEqual(week["status"], "roster_observation_pending")
            self.assertEqual(week["pending_roster_at"], stamp)
            self.assertEqual(week["suggestions"], [])
            planner_time.now.return_value = datetime.fromisoformat(stamp)
            session = await server.what_should_i_do_next(birthdays_on=day)
            first = session["recommendations"][0]
            self.assertIn("Willow", first["action"])
            self.assertIn("one item.1 (loved)", first["reason"])
            self.assertEqual(first["observed_at"], stamp)
            self.assertEqual(session["birthday_plan"]["days"], 1)
            self.assertNotIn("neighbor_round", session)
            quiet = await server.what_should_i_do_next(birthdays_on=date(2027, 1, 3))
            self.assertIn("No birthday was confirmed", quiet["birthday_plan"]["message"])
            self.assertTrue(quiet["birthday_plan"]["unresolved"])
            since = datetime.fromisoformat("2026-12-31T12:00:00+01:00")
            server.record_neighbor_visit("42", "one", "WILLOW", since, gift="Player gift", note="Private note")
            planner_time.now.return_value = since
            round_plan = await server.what_should_i_do_next(birthdays_on=day, visits_since=since)
            self.assertEqual(round_plan["birthday_plan"]["already_visited"][0]["name"], "Willow")
            self.assertEqual(round_plan["birthday_plan"]["packing_list"], [])
            self.assertNotIn("Willow", str(round_plan["recommendations"]))
            self.assertIn("Birch", str(round_plan["recommendations"]))
            route = round_plan["neighbor_round"]
            self.assertEqual(route["reported"], ["Willow"])
            self.assertEqual(route["remaining"], sorted(residents[1:]))
            self.assertEqual(route["roster_observed_at"], stamp)
            self.assertEqual(route["unnamed_rows"], 1)
            self.assertNotIn("Player gift", str(round_plan))
            self.assertNotIn("Private note", str(round_plan))
            unfiltered = await server.what_should_i_do_next(birthdays_on=day)
            self.assertIn("Willow", unfiltered["recommendations"][0]["action"])
            with patch.dict(table[1], birthday={"value": {"month": 12, "day": 31}}):
                server.record_neighbor_visit("42", "one", "Birch", since)
                server.forget_neighbor_visit("42", "one", "Willow", since)
                remaining = await server.what_should_i_do_next(birthdays_on=day, visits_since=since)
                self.assertEqual([s["name"] for s in remaining["birthday_plan"]["suggestions"]], ["Willow"])
                self.assertIn("one item.1 (loved)", remaining["recommendations"][0]["reason"])
                route = remaining["neighbor_round"]
                self.assertEqual(route["birthdays"], ["Willow"])
                self.assertEqual(route["remaining"], ["Willow", *sorted(residents[2:])])
                self.assertEqual(route["reported"], ["Birch"])
            server.journal().remember({"role": {"uid": "43", "server": "two"}, "observed_at": stamp,
                                       "source": "fixture", "facts": {}})
            before = fetch.await_count
            multiple = await server.what_should_i_do_next(birthdays_on=day, visits_since=since)
            self.assertNotIn("neighbor_round", multiple)
            self.assertEqual(multiple["birthday_plan"]["status"], "choose_role")
            missing_roster = await server.what_should_i_do_next(birthdays_on=day, uid="43", server="two")
            self.assertEqual(missing_roster["birthday_plan"]["status"], "no_neighbor_observation")
            self.assertEqual(fetch.await_count, before)
            leap = await server.plan_resident_birthdays(date(2028, 2, 28), uid="42", server="one", days=2)
            self.assertEqual([r["birthday_on"] for r in leap["suggestions"]], ["2028-02-29"])
            ordinary = await server.plan_resident_birthdays(date(2027, 2, 28), uid="42", server="one", days=2)
            self.assertEqual(ordinary["suggestions"], [])
            missing = await server.plan_resident_birthdays(date(2027, 1, 1), uid="42", server="other")
            self.assertEqual(missing["status"], "no_neighbor_observation")

    async def test_gift_round_shares_stacks_across_stops_and_keeps_private_names_local(self):
        def person(name, loved, liked=(), disliked=()):
            def refs(ids):
                return [{"id": item} for item in ids]
            return {"id": "neighbor." + name, "kind": "neighbor", "name": {"eng": name}, "slug": name.lower(),
                    "lovedGifts": refs(loved), "likedGifts": refs(liked), "dislikedGifts": refs(disliked)}
        table = [person("Aster", ["forage.1"], ["forage.2"]), person("Brook", ["forage.1"]),
                 person("Cove", ["forage.2", "forage.3"], disliked=["forage.3"]), person("Dawn", ["forage.4"])]
        at = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        with TemporaryDirectory() as tmp, patch.dict("os.environ", {"PETIT_STATE_DIR": tmp}), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "source": "fixture",
                                                                         "data": table}) as fetch, patch(
                "petit_mcp.catalogue.describe_items", return_value={}) as names:
            for item, amount in (("forage.1", 1), ("forage.2", 1), ("forage.3", 9)):
                server.record_ingredient_count("42", "one", item, amount, at)
            server.record_ingredient_count("42", "other", "forage.4", 1, at)
            server.record_neighbor_visit("42", "one", "Cove", at)
            result = await server.plan_neighbor_gift_round("42", "one", ["Aster", "Brook", "Cove", "Dawn", "Private alias"], at)
            stops = {stop["name"]: stop for stop in result["suggestions"]}
            self.assertEqual(stops["Aster"]["gift"]["id"], "forage.2")
            self.assertEqual(stops["Brook"]["gift"]["reaction"], "loved")
            self.assertEqual(stops["Dawn"]["gift_status"], "check_unrecorded_favorites")
            self.assertEqual(stops["Private alias"]["gift_status"], "unmatched_name")
            self.assertEqual(result["already_visited_since"][0]["name"], "Cove")
            self.assertEqual({row["id"]: row["pack_quantity"] for row in result["packing_list"]}, {"forage.1": 1, "forage.2": 1})
            # Only whole public tables are read; nothing names this player's stacks or roster.
            self.assertCountEqual(fetch.await_args_list,
                                  [call("/neighbor", langs="eng"), call("/search-index", lang="eng"),
                                   call("/forage", langs="eng")])
            self.assertNotIn("Private alias", str(names.await_args))
            self.assertEqual([r["quantity"] for r in server.journal().ingredient_counts("42", "one")], [1, 1, 9])
            server.journal().remember({"role": {"uid": "42", "server": "one"}, "source": "HoYoLAB Planet Card",
                                       "observed_at": at.isoformat(), "facts": {"neighbors": {"entries": [
                                           {"name": "Aster", "favor_level": 3}, {"name": "Brook", "favor_level": 0},
                                           {"name": "Cove", "favor_level": 0}, {"name": "Dawn"}]}}})
            route = await server.plan_neighbor_gift_round("42", "one", ["Dawn", "Aster", "Brook", "Cove"],
                                                         at, limit=1, lowest_favor_first=True)
            self.assertEqual(route["suggestions"][0]["name"], "Brook")
            self.assertEqual(route["suggestions"][0]["gift"]["id"], "forage.1")
            self.assertEqual(route["already_visited_since"][0]["name"], "Cove")
            self.assertEqual(route["roster_observed_at"], at.isoformat())
            ordered = server.plan_neighbor_round("42", "one", ["Abc", "Aster", "brook"], lowest_favor_first=True)
            self.assertEqual([s["name"] for s in ordered["suggestions"]], ["brook", "Aster", "Abc"])
            with self.assertRaisesRegex(ValueError, "keep_order"):
                server.plan_neighbor_round("42", "one", ["Aster"], keep_order=True, lowest_favor_first=True)
            # Aster can switch to the liked item so the second stop need not go empty.
            limited = await server.plan_neighbor_gift_round("42", "one", ["Aster", "Brook", "Cove"], keep_order=True)
            self.assertEqual(sum(r["pack_quantity"] for r in limited["packing_list"]), 2)
            self.assertEqual([s.get("gift", {}).get("id") for s in limited["suggestions"]],
                             ["forage.2", "forage.1", None])
            self.assertEqual(limited["suggestions"][2]["gift_status"], "recorded_stock_allocated_to_other_visits")
            reversed_route = await server.plan_neighbor_gift_round("42", "one", ["Aster", "Cove", "Brook"], keep_order=True)
            self.assertEqual([s.get("gift", {}).get("id") for s in reversed_route["suggestions"]],
                             ["forage.1", "forage.2", None])
            later = datetime.fromisoformat("2026-03-01T10:15:00Z")
            server.record_neighbor_visit("42", "one", "Aster", at, gift="forage.2")
            server.record_neighbor_visit("42", "one", "aster", later)
            server.record_neighbor_visit("42", "other", "Cove", later, gift="forage.4")
            legacy = datetime.fromisoformat("2026-03-01T09:59:59Z")
            server.record_neighbor_visit("42", "one", "Brook", legacy, gift="forage.1")
            daily = await server.plan_neighbor_gift_round("42", "one", ["Cove", "Aster", "Brook"],
                                                         keep_order=True, gifted_since=at)
            self.assertEqual([stop["name"] for stop in daily["suggestions"]], ["Cove", "Brook"])
            self.assertEqual(daily["already_gifted_since"], [{"name": "Aster", "last_reported_gift_at": "2026-03-01T10:00:00.000000+00:00"}])
            self.assertEqual(daily["already_visited_since"], [])
            self.assertEqual(daily["already_gifted_count"], 1)

            now = datetime.now(UTC)
            clock = before_reset.ClockReport(next_reset_at=now + timedelta(hours=5))
            server.record_neighbor_visit("42", "one", "Aster", now - timedelta(minutes=1), gift="forage.2")
            today = await server.plan_neighbor_gift_round("42", "one", ["Aster"], clock=clock)
            self.assertEqual(today["suggestions"], [])
            self.assertIn("for_tomorrow", today["next_round"])
            tomorrow = await server.plan_neighbor_gift_round("42", "one", ["Aster"], clock=clock, for_tomorrow=True)
            self.assertEqual([stop["name"] for stop in tomorrow["suggestions"]], ["Aster"])
            self.assertIn("after the next reset", tomorrow["planned_for"]["round"])
            self.assertNotIn("next_round", tomorrow)
            with self.assertRaises(ValueError):
                await server.plan_neighbor_gift_round("42", "one", ["Aster"], gifted_since=at, for_tomorrow=True)

    async def test_affordable_neighbor_gift_is_a_same_stop_swap_with_price_and_remainder(self):
        resident = {"id": "neighbor.medowlyn", "kind": "neighbor", "slug": "medowlyn",
                    "name": {"eng": "Medowlyn"},
                    "lovedGifts": [{"id": "forage.1"}, {"id": "forage.2"}], "likedGifts": [],
                    "dislikedGifts": []}
        at = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        descriptions = {"forage.1": {"id": "forage.1", "name": "Wildgrass"},
                        "forage.2": {"id": "forage.2", "name": "Nightgown"}}
        prices = {"status": "ok", "items": {"forage.1": {"sellPrice": 1}, "forage.2": {"sellPrice": 100}}}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": [resident]}), \
                patch("petit_mcp.catalogue.describe_items", return_value=descriptions), \
                patch("petit_mcp.catalogue.held_items", return_value=prices):
            server.record_bag_counts("42", "one", {"forage.1": 2, "forage.2": 5}, at)
            server.record_neighbor_visit("42", "one", "Medowlyn", at - timedelta(days=1), gift="forage.2")

            answer = await server.plan_neighbor_gift_round("42", "one", ["Medowlyn"], gifted_since=at)

        self.assertIn("gift_options", answer["suggestions"][0], answer)
        choices = answer["suggestions"][0]["gift_options"]
        self.assertEqual(choices["surplus_first"]["id"], "forage.2")
        self.assertEqual(choices["affordable_first"]["id"], "forage.1")
        self.assertEqual(choices["affordable_first"]["normal_sale_value_forgone"], 1)
        self.assertEqual(choices["affordable_first"]["remaining_after_substitution"], 1)

    async def test_use_a_spare_liked_gift_before_a_loved_one_that_needs_recounting(self):
        vale = {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Vale"}, "slug": "vale",
                "lovedGifts": [{"id": "item.1"}], "likedGifts": [{"id": "item.2"}]}
        brook = {**vale, "id": "neighbor.2", "name": {"eng": "Brook"}, "slug": "brook",
                 "lovedGifts": [{"id": "item.2"}], "likedGifts": []}
        at = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        with TemporaryDirectory() as tmp, patch.dict("os.environ", {"PETIT_STATE_DIR": tmp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": [vale, brook]}), \
                patch("petit_mcp.catalogue.detail", side_effect=lambda *_: {
                    "status": "ok", "source": "fixture", "observed_at": at.isoformat(), "data": vale}), \
                patch("petit_mcp.catalogue.describe_items", return_value={}):
            server.record_ingredient_count("42", "one", "item.1", 1, at)
            server.record_ingredient_count("42", "one", "item.2", 1, at)
            server.record_neighbor_visit("42", "one", "Cove", at.replace(hour=11), gift="item.1")
            single = await server.plan_neighbor_gift_from_journal("vale", uid="42", server="one")
            self.assertEqual(single["suggestion"]["id"], "item.2")
            self.assertIn("recount", single["recorded_choices"][1])
            solo = await server.plan_neighbor_gift_round("42", "one", ["Vale"])
            self.assertEqual(solo["packing_list"][0]["id"], "item.2")
            both = await server.plan_neighbor_gift_round("42", "one", ["Vale", "Brook"])
            stops = {stop["name"]: stop for stop in both["suggestions"]}
            self.assertEqual(stops["Brook"]["gift"]["id"], "item.2")
            self.assertEqual(stops["Vale"]["gift_status"], "recount_before_packing")
            ordered = await server.plan_neighbor_gift_round("42", "one", ["Cove", "Vale", "Brook"], since=at,
                                                           keep_order=True, limit=1)
            self.assertEqual(ordered["suggestions"][0]["name"], "Vale")
            self.assertEqual(ordered["already_visited_since"][0]["name"], "Cove")
            self.assertEqual(ordered["packing_list"][0]["id"], "item.2")
            server.record_ingredient_count("42", "one", "item.1", 1, at.replace(hour=12))
            refreshed = await server.plan_neighbor_gift_round("42", "one", ["Vale"])
            self.assertEqual(refreshed["packing_list"][0]["id"], "item.1")

    async def test_round_uses_confirmed_substitutes_before_asking_for_a_recount(self):
        aster = {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Aster"}, "slug": "aster",
                 "lovedGifts": [{"id": "forage.1"}], "likedGifts": [{"id": "forage.2"}]}
        brook = {"id": "neighbor.2", "kind": "neighbor", "name": {"eng": "Brook"}, "slug": "brook",
                 "lovedGifts": [{"id": "forage.2"}], "likedGifts": [{"id": "forage.3"}]}
        role = {"uid": "42", "server": "test"}
        at = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": [aster, brook]}), \
                patch("petit_mcp.catalogue.describe_items", return_value={}):
            server.record_bag_counts(**role, observed_at=at, counts={"forage.1": 1, "forage.2": 1, "forage.3": 1})
            server.record_neighbor_visit(**role, name="Cove", visited_at=at.replace(hour=11), gift="forage.1")
            planned = await server.plan_neighbor_gift_round(**role, candidates=["Aster", "Brook"], keep_order=True)
            server.record_bag_counts(**role, observed_at=at.replace(hour=12), counts={"forage.3": 0})
            fallback = await server.plan_neighbor_gift_round(**role, candidates=["Aster", "Brook"], keep_order=True)

        self.assertEqual([row["id"] for row in planned["packing_list"]], ["forage.2", "forage.3"])
        self.assertTrue(all("recount" not in row for row in planned["packing_list"]))
        first, second = planned["suggestions"]
        self.assertEqual(first["gift"]["id"], "forage.2")
        self.assertEqual(second["gift"]["id"], "forage.3")
        pear = next(row for row in first["recorded_choices"] if row["id"] == "forage.1")
        self.assertIn("recount", pear)
        first, second = fallback["suggestions"]
        self.assertEqual(first["gift_status"], "recount_before_packing")
        self.assertEqual(first["gift"]["id"], "forage.1")
        self.assertEqual(second["gift"]["id"], "forage.2")

    async def test_round_cooks_from_confirmed_stock_and_reoffers_a_recount(self):
        residents = [
            {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Aster"}, "slug": "aster",
             "lovedGifts": [{"id": "forage.1"}, {"id": "recipe.1"}]},
            {"id": "neighbor.2", "kind": "neighbor", "name": {"eng": "Brook"}, "slug": "brook",
             "lovedGifts": [{"id": "forage.1"}]},
        ]
        descriptions = {
            "forage.1": {"id": "forage.1", "name": "Pear"},
            "recipe.1": {"id": "recipe.1", "name": "Soup", "slug": "sample-soup"},
        }
        recipe = {"status": "ok", "recipe_id": "recipe.1", "station": "Cooking Pot",
                  "requirements": [{"label": "Grain", "quantity": 2, "alternatives": [{"id": "crop.1", "name": "Grain"}]}]}
        role = {"uid": "42", "server": "test"}
        at = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": residents}), \
                patch("petit_mcp.catalogue.describe_items", return_value=descriptions), \
                patch.object(recipes, "plan", return_value=recipe):
            server.record_bag_counts(**role, observed_at=at, counts={"forage.1": 1, "crop.1": 2})
            server.record_neighbor_visit(**role, name="Cove", visited_at=at.replace(hour=11), gift="Pear")
            await server.mcp.call_tool("record_recipe_book", {"entries": [
                {**role, "recipe_id": "recipe.1", "name": "Soup", "mark": "learned", "observed_at": at.isoformat()},
            ]})
            planned = await server.plan_neighbor_gift_round(**role, candidates=["Aster", "Brook"], keep_order=True)
            held = await server.plan_neighbor_gift_round(**role, candidates=["Aster", "Brook"], keep_order=True,
                                                        keep_in_bag={"crop.1": 1})

        aster, brook = planned["suggestions"]
        self.assertIn("cooking_gift", aster)
        self.assertEqual(aster["cooking_gift"]["id"], "recipe.1")
        self.assertNotIn("gift", aster)
        self.assertEqual(planned["cooking_ingredients_reserved"], {"crop.1": 2})
        self.assertEqual(brook["gift_status"], "recount_before_packing")
        self.assertEqual(brook["gift"]["id"], "forage.1")
        self.assertEqual([(row["id"], row["pack_quantity"]) for row in planned["packing_list"]], [("forage.1", 1)])
        self.assertEqual(held["suggestions"][0]["gift_status"], "recount_before_packing")
        self.assertEqual(held["cooking_ingredients_reserved"], {})

    async def test_unavailable_catalogue_keeps_the_visit_plan(self):
        itinerary = {"suggestions": [{"name": "Heyu"}, {"name": "Vale"}], "status": "planned"}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "7"}):
            result = await neighbors.pack_round(itinerary, [], "eng", {})
        self.assertEqual(result["gift_status"], "rate_limited")
        self.assertEqual(result["gift_reference"]["retry_after"], "7")
        heyu, vale = result["suggestions"]
        self.assertEqual(heyu["name"], "Heyu")
        self.assertEqual(heyu["category_hints"], neighbors.category_hints("heyu"))
        self.assertEqual(vale, {"name": "Vale"})
        self.assertEqual(result["packing_list"], [])
        self.assertNotIn("gift", heyu)

    async def test_round_cooking_and_direct_gifts_share_remaining_stock(self):
        at = "2026-03-01T10:00:00+00:00"
        recipe = {"id": "recipe.1", "name": "Soup", "slug": "fixture-soup"}
        root = {"id": "forage.1", "name": "Root"}
        refs = {"recipe.1": recipe, "forage.1": root}
        entries = {}
        for name, gift in (("Aster", root), ("Brook", recipe), ("Cove", recipe)):
            entry = {"kind": "neighbor", "id": f"neighbor.{name}", "name": {"eng": name}, "lovedGifts": [gift]}
            entries[name.casefold()] = [(entry, neighbors.preferences_for(entry))]
        itinerary = {"suggestions": [{"name": name} for name in ("Aster", "Brook", "Cove")]}
        records = [{"item_id": "forage.1", "quantity": 3, "observed_at": at}]
        detail = {"status": "ok", "recipe_id": recipe["id"],
                  "requirements": [{"label": "Root", "quantity": 1, "alternatives": [root]}]}
        with patch.object(neighbors, "neighbor_index", return_value=({"status": "ok"}, entries, list(refs.values()))), \
                patch.object(neighbors, "gift_names", return_value=refs), patch.object(recipes, "plan", return_value=detail), \
                patch.object(bag_names, "labelled", AsyncMock(side_effect=lambda records, language: (records, None))):
            result = await neighbors.pack_round(itinerary, records, "eng", {}, reserves={"forage.1": 1},
                                                states={"recipe.1": "discovered"})
        aster, brook, cove = result["suggestions"]
        self.assertEqual(aster["gift"]["id"], "forage.1")
        self.assertEqual(brook["cooking_gift"]["id"], "recipe.1")
        self.assertNotIn("cooking_gift", cove)
        self.assertEqual(cove["cooking_choices"][0]["stock_status"], "need_more_ingredients")
        self.assertEqual(result["cooking_ingredients_reserved"], {"forage.1": 1})
        self.assertEqual(result["remaining_counts"]["forage.1"]["quantity"], 1)
        self.assertEqual(result["remaining_counts"]["forage.1"]["usable_quantity"], 0)
        self.assertEqual(aster["gift"]["remaining_after_round"], 1)

    async def test_round_packs_complete_grade_matches_without_reserving_incomplete_ones(self):
        at = "2026-03-01T10:00:00+00:00"
        oat = {"id": "forage.1", "name": "Oat"}
        barley = {"id": "forage.2", "name": "Plump Barley"}
        refs = {
            "recipe.1": {"id": "recipe.1", "name": "Grade Soup", "slug": "grade-soup"},
            "recipe.2": {"id": "recipe.2", "name": "Oat Soup", "slug": "oat-soup"},
            "recipe.3": {"id": "recipe.3", "name": "Barley Bun", "slug": "barley-bun"},
        }
        entries = {}
        for name, recipe in zip(("Baker", "Cook", "Dyer"), refs.values()):
            entry = {"kind": "neighbor", "id": f"neighbor.{name}", "name": {"eng": name}, "lovedGifts": [recipe]}
            entries[name.casefold()] = [(entry, neighbors.preferences_for(entry))]
        slots = {
            "grade-soup": {"label": "Grain", "quantity": 2, "grade": "rare", "options_partial": True, "alternatives": [oat]},
            "oat-soup": {"label": "Oat", "quantity": 2, "alternatives": [oat]},
            "barley-bun": {"label": "Barley", "quantity": 1, "grade": "rare", "options_partial": False, "alternatives": [barley]},
        }
        records = [{"item_id": oat["id"], "quantity": 2, "observed_at": at},
                   {"item_id": barley["id"], "quantity": 1, "observed_at": at}]
        states = dict.fromkeys(refs, "discovered")
        cards = {entry["slug"]: entry["id"] for entry in refs.values()}

        def cooking_card(slug, _, __, *, dish_only, listed=None):
            self.assertTrue(dish_only)
            return {"status": "ok", "recipe_id": cards[slug], "requirements": [slots[slug]],
                    "station": "Oven" if slug == "barley-bun" else "Cooking Pot"}

        with patch.object(neighbors, "neighbor_index", return_value=({"status": "ok"}, entries, list(refs.values()))), \
                patch.object(neighbors, "gift_names", return_value=refs), \
                patch.object(recipes, "plan", side_effect=cooking_card), \
                patch.object(bag_names, "labelled", AsyncMock(side_effect=lambda records, language: (records, None))):
            preview = await neighbors.pack_round({"suggestions": [{"name": "Baker"}]}, records, "eng", {}, states=states)
            itinerary = {"suggestions": [{"name": name} for name in ("Baker", "Cook", "Dyer")]}
            round_plan = await neighbors.pack_round(itinerary, records, "eng", {}, states=states)
            locked_plan = await neighbors.pack_round(itinerary, records, "eng", {}, states=states, cookware={
                "cooking pot": {"value": "locked", "observed_at": at, "report_id": "pot-lock", "source": "screenshot"},
            })

        choice, = preview["suggestions"][0]["cooking_choices"]
        self.assertEqual(choice["stock_status"], "check_ingredient_grades")
        self.assertEqual(preview["cooking_ingredients_reserved"], {})
        baker, cook, dyer = round_plan["suggestions"]
        self.assertNotIn("cooking_gift", baker)
        self.assertEqual(cook["cooking_gift"]["id"], "recipe.2")
        self.assertEqual(dyer.get("cooking_gift", {}).get("id"), "recipe.3")
        self.assertEqual(round_plan["cooking_ingredients_reserved"], {oat["id"]: 2, barley["id"]: 1})
        _, locked_cook, oven_cook = locked_plan["suggestions"]
        self.assertNotIn("cooking_gift", locked_cook)
        self.assertEqual(locked_cook["cookware_check"]["evidence"]["report_id"], "pot-lock")
        self.assertEqual(locked_cook["cooking_choices"][0]["stock_status"], "check_cookware")
        self.assertEqual(oven_cook["cooking_gift"]["id"], "recipe.3")
        self.assertEqual(locked_plan["cooking_ingredients_reserved"], {barley["id"]: 1})
        self.assertEqual(locked_plan["remaining_counts"][oat["id"]]["quantity"], 2)

    async def test_round_protects_selected_goal_and_keeps_other_planets_out(self):
        at = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        root = {"id": "forage.1", "name": "Root"}
        entry = {"kind": "neighbor", "id": "neighbor.1", "name": {"eng": "Vale"}, "lovedGifts": [root]}
        detail = {"status": "ok", "requirements": [{"label": "Root", "quantity": 1, "alternatives": [root]}]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch.object(neighbors, "neighbor_index", return_value=({"status": "ok"},
                             {"vale": [(entry, neighbors.preferences_for(entry))]}, [root])), \
                patch.object(neighbors, "gift_names", return_value={"forage.1": root}), \
                patch.object(recipes, "plan", return_value=detail), \
                patch.object(bag_names, "labelled", AsyncMock(side_effect=lambda records, language: (records, None))):
            server.record_ingredient_count("42", "one", "forage.1", 2, at)
            server.record_ingredient_count("42", "two", "forage.1", 9, at)
            server.save_goal("order", "Quest soup", crafts={"fixture-soup": 1})
            result = await server.plan_neighbor_gift_round("42", "one", ["Vale"],
                                                         goal_ids=["order"], keep_in_bag={"forage.1": 1})
        self.assertEqual(result["reserved_counts"], {"forage.1": 2})
        self.assertEqual(result["packing_list"], [])
        self.assertEqual(result["suggestions"][0]["gift_status"], "recorded_favorites_reserved")
        self.assertEqual(result["remaining_counts"]["forage.1"]["quantity"], 2)

    async def test_play_plan_shows_gift_evidence_before_packing(self):
        role = {"uid": "42", "server": "garden"}
        old = "2026-03-01T04:00:00Z"
        cutoff = datetime.fromisoformat("2026-03-01T06:00:00Z")
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}):
            book = Journal(Path(temp) / "companion.sqlite3")
            book.remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": old, "facts": {"neighbors": {
                "entries": [{"name": "Vale"}], "returned_count": 1}}})
            book.finish_refresh("planet_card", "sign_in_required")
            missing = (await server.what_should_i_do_next(**role, gifted_since=cutoff))["neighbor_round"]
            self.assertEqual(missing["stock_status"], "needs_bag_counts")
            self.assertEqual(missing["refresh_warnings"]["planet_card"]["status"], "sign_in_required")
            self.assertIn("predates", missing["roster_action"])
            self.assertEqual(missing["remaining"], ["Vale"])

            server.record_ingredient_count(**role, item_id="forage.1", quantity=2, observed_at=datetime.fromisoformat(old))
            dated = (await server.what_should_i_do_next(**role, gifted_since=cutoff))["neighbor_round"]
            self.assertEqual(dated["stock_status"], "counts_precede_round")
            self.assertEqual(datetime.fromisoformat(dated["oldest_counted_at"]), datetime.fromisoformat(old))
            book.finish_refresh("planet_card", "refreshed")
            server.record_ingredient_count(**role, item_id="forage.1", quantity=2, observed_at=cutoff)
            recovered = (await server.what_should_i_do_next(**role, gifted_since=cutoff))["neighbor_round"]
            self.assertNotIn("refresh_warnings", recovered)
            self.assertEqual(recovered["stock_status"], "dated_counts")

    def test_roster_reading_survives_partial_card_and_is_scoped_to_role(self):
        with TemporaryDirectory() as temp:
            journal = Journal(Path(temp) / "player.sqlite3")
            role = {"uid": "1", "server": "test"}
            early = {"role": role, "source": "HoYoLAB Planet Card", "observed_at": "2026-03-01T10:00:00+00:00",
                     "facts": {"neighbors": {"returned_count": 1, "entries": [{"npc_name": "Fixture"}]}}}
            later = {**early, "observed_at": "2026-03-02T10:00:00+00:00", "facts": {"profile": {"level": 7}}}
            journal.remember(early)
            journal.remember(later)
            seen = journal.observed_neighbors("1", "test")
            self.assertEqual(seen["entries"], early["facts"]["neighbors"]["entries"])
            self.assertEqual((seen["observed_at"], seen["latest_card_at"]), (early["observed_at"], later["observed_at"]))
            self.assertEqual(journal.observed_neighbors("1", "another")["status"], "no_neighbor_observation")
            journal.remember({**later, "facts": {"neighbors": {"returned_count": 0, "entries": []}}})
            self.assertEqual(journal.observed_neighbors("1", "test")["returned_count"], 0)

    async def plan(self, candidate_ids, *, loves=(), likes=(), dislikes=(), names_available=True):
        def refs(ids):
            return [{"id": key, "kind": "furniture"} for key in ids]
        person = {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Fixture"},
                  "birthday": {"value": {"month": 2, "day": 22}},
                  "lovedGifts": refs(loves), "likedGifts": refs(likes), "dislikedGifts": refs(dislikes)}
        names = {"status": "ok", "data": [{"id": "furniture.1", "name": {"eng": "Test gift"}}]} if names_available else {"status": "rate_limited"}
        with patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": person}), patch(
                "petit_mcp.catalogue.fetch", return_value=names):
            return await neighbors.visit("fixture", "eng", candidate_ids)

    async def test_journal_gifts_keep_positive_zero_unknown_and_other_planets_separate(self):
        favorites = [{"id": f"forage.{i}"} for i in range(1, 5)]
        person = {"kind": "neighbor", "name": {"eng": "Fixture"}, "lovedGifts": favorites[:3],
                  "likedGifts": favorites[3:], "dislikedGifts": [favorites[1]]}
        at = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        with TemporaryDirectory() as tmp, patch.dict("os.environ", {"PETIT_STATE_DIR": tmp}), \
                patch("petit_mcp.catalogue.detail", side_effect=lambda *_: {
                    "status": "ok", "source": "fixture", "observed_at": at.isoformat(), "data": person}), \
                patch("petit_mcp.catalogue.describe_items", return_value={}) as lookup:
            for item, amount in (("forage.1", 0), ("forage.2", 7), ("forage.4", 2), ("local.private-note", 4)):
                server.record_ingredient_count("42", "one", item, amount, at)
            server.record_ingredient_count("42", "two", "forage.3", 5, at)
            gift = await server.plan_neighbor_gift_from_journal("fixture", uid="42", server="one")
            self.assertEqual(gift["suggestion"], {"id": "forage.4", "reaction": "liked", "quantity": 2,
                                                 "counted_at": at.isoformat(timespec="microseconds"),
                                                 "reserved_quantity": 0, "usable_quantity": 2,
                                                 "repeats_last_reported_gift": False, "remaining_after_gift": 1})
            self.assertEqual([r["id"] for r in gift["check_bag_for"]], ["forage.3"])
            self.assertEqual([r["id"] for r in gift["recorded_zero"]], ["forage.1"])
            self.assertEqual([r["id"] for r in gift["recorded_choices"]], ["forage.4"])
            self.assertNotIn("local.private-note", str(lookup.await_args))
            server.record_ingredient_count("42", "one", "forage.1", 1, at)
            self.assertEqual((await server.plan_neighbor_gift_from_journal("fixture", uid="42", server="one"))["suggestion"]["reaction"], "liked")
            reserved = await server.plan_neighbor_gift_from_journal("fixture", uid="42", server="one", keep_in_bag={"forage.4": 2})
            self.assertEqual(reserved["suggestion"]["reaction"], "loved")

    async def test_only_offer_a_positive_match_from_supplied_items(self):
        result = await self.plan(["furniture.2", "furniture.9", "furniture.1"], loves=["furniture.1", "furniture.3"],
                                 likes=["furniture.2"], dislikes=["furniture.4"])
        self.assertEqual(result["suggestion"]["name"], "Test gift")
        self.assertEqual(result["birthday"]["month"], 2)
        self.assertEqual(result["gifts"]["unlisted"], [{"id": "furniture.9"}])
        self.assertEqual([row["id"] for row in result["gifts"]["loved"]], ["furniture.1"])
        empty = await self.plan([], loves=["furniture.1"])
        self.assertIsNone(empty["suggestion"])

    async def test_dislikes_conflicts_and_missing_names(self):
        result = await self.plan(None, loves=["furniture.1"], dislikes=["furniture.1", "furniture.2"], names_available=False)
        self.assertIsNone(result["suggestion"])
        self.assertEqual(result["gifts"]["conflicting"][0]["id"], "furniture.1")
        self.assertEqual(result["gifts"]["disliked"][0]["id"], "furniture.2")
        empty = await self.plan(["furniture.8"])
        self.assertIsNone(empty["suggestion"])
        self.assertEqual(empty["gifts"]["unlisted"][0]["id"], "furniture.8")
