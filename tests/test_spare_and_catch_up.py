"""Player questions through both MCP servers, with synthetic public tables and private journals."""

import json
from datetime import UTC, datetime, timedelta
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server, spare
from petit_mcp.community import CommunityJournal, READ
from petit_mcp.ingredients import PlanetRole
from petit_mcp.visits import GiftReports
import test_community
from test_personal_answers import call


ROLE = {"uid": "42", "server": "garden"}
BRIEF = "get_returning_player_brief"
BAG = "review_bag_space"
STAMP = "2025-01-02T10:00:00+00:00"
ROSTER = {"status": "observed", "observed_at": STAMP, "entries": [{"name": "Vale"}], "unnamed_rows": 0}
KOI = "critter.10"
KOI_NAME = {"eng": "Calico Koi", "deu": "Kalikokoi"}
KOI_TABLES = {
    "/critter": [{"id": KOI, "kind": "critter", "category": "fish", "name": KOI_NAME,
                  "sellPrice": {"game": 35}, "rarity": {"value": 3}, "cooksInto": [{"id": "recipe.10"}]}],
    "/recipe": [{"id": "recipe.10", "kind": "recipe", "slug": "fixture-koi-dish", "name": "Fixture Koi Dish"}],
    "/search-index": [{"id": KOI, "kind": "critter", "name": KOI_NAME["deu"]}],
}
COUNTS = {"crop.1": 8, "forage.2": 1, "forage.3": 3, "item.4": 0, "local.5": 1}
GOAL = {"id": "lunch", "title": "Secret picnic", "crafts": {"berry-pie": 2}, "done": False}
TABLES = {
    "/crop": [{"id": "crop.1", "kind": "crop", "name": {"eng": "Berry", "deu": "Beere"},
               "sellPrice": {"game": 6}, "countsAs": [{"key": "fruit", "name": "Fruit"}]}],
    "/forage": [{"id": "forage.2", "kind": "forage", "name": {"eng": "Milk", "deu": "Milch"}},
                {"id": "forage.3", "kind": "forage", "name": {"eng": "Wheat", "deu": "Weizen"},
                 "countsAs": [{"key": "grain", "name": "Grain"}]}],
    "/recipe": [
        {"id": "recipe.1", "kind": "recipe", "slug": "berry-pie", "name": {"eng": "Pie", "deu": "Kuchen"},
         "dish": {"slots": [{"label": "Fruit", "qty": 2, "options": [
             {"classKey": "fruit", "count": 1, "fits": []}]}]}},
        {"id": "recipe.2", "kind": "recipe", "slug": "milk", "name": {"eng": "Milkshake", "deu": "Milchshake"},
         "extra": [{"label": "Ingredients", "value": "Milk + Fruit"}]},
        {"id": "recipe.3", "kind": "recipe", "slug": "bread", "name": {"eng": "Bread", "deu": "Brot"},
         "extra": [{"label": "Ingredients", "value": "Wheat + Egg"}]},
    ],
    "/neighbor": [
        {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Vale", "deu": "Tal"},
         "lovedGifts": [{"id": "crop.1"}], "likedTags": {"value": ["plant:grain"]}},
        {"id": "neighbor.2", "kind": "neighbor", "name": "Other", "likedGifts": [{"id": "crop.1"}]},
    ],
    "/search-index": [{"id": "crop.1", "name": "Beere", "kind": "crop"}],
    "/datasets/upgrades": {"sections": [{"id": "my-house", "rows": [
        {"house": "Small Cottage", "storage": 100, "cost": [{"name": "Dough", "qty": 1200}], "days": 1},
        {"house": {"eng": "Cozy Villa", "deu": "Villa"}, "storage": 300, "unlock": "Reach a Home Rating of 1,000",
         "cost": [{"name": "Dough", "qty": 150000}], "days": 1}]}]},
    "/news": [{"date": "2025-01-02", "officialId": "123", "title": {"eng": "News", "deu": "Neu"}},
              {"date": "2024-12-31", "officialId": "456", "title": "Old"}],
    "/datasets/events": {"sections": [{"rows": [
        {"name": "Old", "start": "2024-12-01", "end": "2024-12-31"},
        {"name": "Missed", "start": "2024-12-01", "end": "2025-01-02"},
        {"name": {"deu": "Heute", "eng": "Today"}, "start": "2025-01-01", "end": "2025-01-15T16:00:00+08:00"},
        {"name": "Long", "start": "2025-01-03", "end": "2025-01-22"},
        {"name": "Tomorrow", "start": "2025-01-16", "end": "2025-01-18"},
        {"name": "Mail", "start": "2025-01-01", "untilClaimed": "yes"},
    ]}]},
    "/datasets/redeem-codes": {"sections": [{"id": "codes", "rows": [
        {"code": "TRYME", "reward": {"deu": "Blume"}}, {"code": "CLOSED", "state": "expired"}]}]},
}


class PlayerQuestions(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.requests = []

        async def fetch(path, **params):
            self.requests.append((path, params))
            return {"status": "ok", "source": "fixture", "data": TABLES.get(path, [])}

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=fetch))

    async def test_one_bag_reserves_batches_once_and_names_spare_uses(self):
        book = server.journal()
        book.record_bag_counts(**ROLE, counts=COUNTS, observed_at=datetime.fromisoformat(STAMP))
        book.remember({"role": ROLE, "source": "fixture", "observed_at": STAMP, "facts": {"neighbors": ROSTER}})
        await call("save_goal", GOAL)
        await call("save_goal", {**GOAL, "id": "finished", "done": True})
        await call("record_recipe_book", {"entries": [
            {**ROLE, "recipe_id": key, "mark": "learned", "name": key, "observed_at": STAMP}
            for key in ("recipe.1", "recipe.2")]})
        result = await call(BAG, {"language": "de", "keep_in_bag": {"crop.1": 1}})
        stacks = {row["item_id"]: row for row in result["stacks"]}
        self.assertEqual(stacks.keys(), COUNTS.keys())
        berry = stacks["crop.1"]
        self.assertEqual((berry["name"], berry["spare"], berry["dough_for_spare"]), ("Beere", 2, 12))
        self.assertEqual([r["quantity"] for r in berry["keep_for"]], [4, 1, 1])
        self.assertEqual(berry["neighbor_preferences"][0]["neighbor"], "Tal")
        self.assertEqual(berry["gift_options"], ["Tal"])
        # A shared trait is a likely gift, not a listed one, and no empty list says "nobody" in between.
        self.assertEqual(stacks["forage.3"]["likely_gift_for"], ["Tal"])
        self.assertNotIn("gift_options", stacks["forage.3"])
        self.assertNotIn("likely_gift_for", berry)
        dishes = {row["recipe_id"]: row for row in result["dishes"]}
        self.assertEqual(dishes[berry["dish_options"][0]]["name"], "Kuchen")
        self.assertEqual(dishes[berry["dish_options"][0]]["uses"], {"crop.1": 2})
        self.assertEqual(stacks["forage.2"]["spare"], 0)
        self.assertEqual(dishes[stacks["forage.3"]["dish_options"][0]]["check_ingredients"], ["Egg"])
        self.assertEqual(stacks["item.4"]["spare"], 0)
        self.assertNotIn("dish_options", stacks["local.5"])
        self.assertNotIn("dough_for_spare", stacks["local.5"])
        self.assertEqual({row["item_id"]: row["quantity"] for row in book.ingredient_counts(**ROLE)}, COUNTS)
        self.assertTrue(all(set(params) <= {"langs"} and (path.count("/") == 1 or path == "/datasets/upgrades") for path, params in self.requests))
        requests = self.requests.copy()
        self.requests.clear()
        self.assertEqual([(row["house"], row["storage"], row["home_rating"]) for row in result["more_room"]["houses"]],
                         [("Small Cottage", 100, 0), ("Villa", 300, 1000)])
        # Without any count the answer still says how to get more room, and names nothing private.
        empty = await call(BAG, {"planet": {"uid": "77", "server": "island"}, "language": "de"})
        self.assertEqual((empty["status"], len(empty["more_room"]["houses"])), ("needs_bag_counts", 2))
        self.assertEqual(self.requests, [("/datasets/upgrades", {"langs": "deu,eng"})])
        self.requests.clear()
        await call(BAG, {"language": "de"})
        self.assertEqual(requests, self.requests)

    async def test_every_stack_keeps_its_price_and_only_creatures_have_a_rarity(self):
        role = PlanetRole(**ROLE)
        records = [{"item_id": key, "quantity": 1, "observed_at": STAMP, "source": "player_report"}
                   for key in ("crop.1", "critter.7", "critter.8")]
        creatures = [{"id": "critter.7", "kind": "critter", "name": "Moonfish", "rarity": {"value": 3}, "sellPrice": {"value": 90}},
                     {"id": "critter.8", "kind": "critter", "name": "Minnow", "rarity": {"value": None}}]
        gifted = GiftReports({"crop.1": datetime(2025, 1, 3, tzinfo=UTC)})
        with patch.dict(TABLES, {"/critter": creatures}):
            answer = await spare.review(role, records, [], {}, {}, gifted, "eng", None, None)
        berry, moonfish, minnow = answer["stacks"]
        self.assertIn("recount_before_use", berry)
        self.assertEqual((berry["normal_unit_price"], "rarity" in berry, "dough_for_spare" in berry), (6, False, False))
        self.assertEqual((moonfish["normal_unit_price"], moonfish["rarity"]), (90, "rare"))
        self.assertEqual(minnow["rarity"], "none listed")

    async def test_two_koi_keep_their_spare_uses_as_gallery_marks_change(self):
        unknown = {"status": "unknown", "optional_reserve": {"keep_in_bag": {KOI: 1}}}
        with patch.dict(TABLES, KOI_TABLES):
            spoken = await call(BAG, {"language": "de", "said_counts": [{"name": KOI_NAME["deu"], "quantity": 2}]})
            self.assertIsNone(spoken["role"])
            self.assertEqual(spoken["stacks"][0]["gallery"], unknown)
            book = server.journal()
            book.record_bag_counts(**ROLE, counts={KOI: 2}, observed_at=datetime.fromisoformat(STAMP))
            args = {"planet": ROLE, "language": "de"}
            first = (await call(BAG, args))["stacks"][0]
            self.assertEqual(first["gallery"], unknown)
            for day, state in ((3, "not_donated"), (4, "donated")):
                date = STAMP.replace("-02T", f"-0{day}T")
                await call("record_museum_donations", {"entries": [
                    {**ROLE, "creature_id": KOI, "name": KOI_NAME["eng"], "mark": state,
                     "observed_at": date, "source": "player_report"}]})
                current = (await call(BAG, args))["stacks"][0]
                advice = current.pop("gallery")
                self.assertEqual(current, {key: value for key, value in first.items() if key != "gallery"})
                self.assertEqual((advice["status"], datetime.fromisoformat(advice["observed_at"])),
                                 (state, datetime.fromisoformat(date)))
                if state == "not_donated":
                    self.assertEqual(advice["optional_reserve"], unknown["optional_reserve"])
                    protected = (await call(BAG, {**args, **advice["optional_reserve"]}))["stacks"][0]
                    self.assertEqual((protected["spare"], protected["dough_for_spare"]), (1, 35))
                    self.assertNotIn("optional_reserve", protected["gallery"])
                else:
                    self.assertEqual(advice["compare_exhibit_in_game"], ["stars", "radiant"])
            self.assertEqual((first["name"], first["spare"], first["dough_for_spare"]), (KOI_NAME["deu"], 2, 70))
            self.assertIn("recipe.10", first["dish_options"])
            reserved = (await call(BAG, {**args, "keep_in_bag": {KOI: 1}}))["stacks"][0]
            self.assertEqual((reserved["spare"], reserved["dough_for_spare"]), (1, 35))

    async def test_hosted_koi_advice_uses_only_the_callers_selected_planet(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)
        reader, other = hosted.token("reader", READ), hosted.token("other", READ)
        saved = []

        async def marks(journal, player, uid, server):
            return {"entries": saved if (player, uid, server) == ("reader", ROLE["uid"], ROLE["server"]) else []}

        with (patch.dict(TABLES, KOI_TABLES),
              patch.object(CommunityJournal, "list_museum_donations", marks),
              patch.object(CommunityJournal, "ingredient_counts", return_value=[
                  {"item_id": KOI, "quantity": 2, "observed_at": STAMP}]),
              patch.object(CommunityJournal, "list", return_value=[]),
              patch.object(CommunityJournal, "recipe_planning_evidence", return_value={}),
              patch.object(CommunityJournal, "roster", return_value={}),
              patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({}))):
            async with hosted.running():
                async def koi(token, planet):
                    result = await hosted.call(token, BAG, {"planet": planet, "language": "de"})
                    stack = result["structuredContent"]["stacks"][0]
                    self.assertEqual((stack["name"], stack["spare"], stack["dough_for_spare"]),
                                     (KOI_NAME["deu"], 2, 70))
                    return stack["gallery"]

                self.assertEqual((await koi(reader, ROLE))["status"], "unknown")
                for state, day in (("not_donated", 3), ("donated", 4)):
                    date = STAMP.replace("-02T", f"-0{day}T")
                    saved[:] = [{"creature_id": KOI, "mark": state, "observed_at": date, "source": "screenshot"}]
                    advice = await koi(reader, ROLE)
                    self.assertEqual((advice["status"], advice["observed_at"]), (state, date))
                self.assertEqual(advice["compare_exhibit_in_game"], ["stars", "radiant"])
                for token, planet in ((reader, {**ROLE, "uid": "43"}), (other, ROLE)):
                    scoped = await koi(token, planet)
                    self.assertEqual(scoped["status"], "unknown")
                    self.assertNotIn("observed_at", scoped)

    async def test_a_full_bag_with_many_recipes_fits_in_one_reply(self):
        def named(kind, number, **more):
            return {"id": f"{kind}.{number}", "kind": kind, "name": f"Synthetic {kind} number {number}", **more}

        forage = [named("forage", n, sellPrice={"game": 6}) for n in range(90)]
        cooked = [named("recipe", n, slug=f"dish-{n}", extra=[{"label": "Ingredients", "value": " + ".join(
            forage[(n * step) % 90]["name"] for step in (1, 7, 11))}]) for n in range(300)]
        book = server.journal()
        book.record_bag_counts(**ROLE, counts={row["id"]: 40 for row in forage}, observed_at=datetime.fromisoformat(STAMP))
        await call("record_recipe_book", {"entries": [
            {**ROLE, "recipe_id": f"recipe.{n}", "mark": "learned", "name": f"dish {n}", "observed_at": STAMP}
            for n in range(40)]})
        with patch.dict(TABLES, {"/forage": forage, "/recipe": cooked}):
            result = await call(BAG, {})
        self.assertEqual(len(result["stacks"]), 90)
        self.assertEqual(datetime.fromisoformat(result["counted_at"]), datetime.fromisoformat(STAMP))
        self.assertTrue(all(row["dish_options"] and row["more_dishes"] for row in result["stacks"]))
        # Replies travel without padding between fields.
        self.assertLess(len(json.dumps(result, separators=(",", ":"))), 45_000)

    async def test_both_questions_are_visible_in_a_short_introduction(self):
        tools = {tool.name: tool for tool in await server.mcp.list_tools()}
        for name in (BAG, BRIEF):
            self.assertIn(name, server.instructions[:2000])
            self.assertTrue(tools[name].annotations.readOnlyHint)
            self.assertIn("language", tools[name].inputSchema["properties"])

    async def test_chat_only_and_ambiguous_planets(self):
        result = await call(BAG, {"said_counts": [{"name": "Beere", "quantity": 3}], "language": "de"})
        self.assertEqual(result["stacks"][0]["spare"], 3)
        self.assertEqual(server.journal().planning_roles(), [])
        for uid in ("52", "53"):
            server.journal().tell_planet(uid, "test", None)
        self.assertEqual((await call(BAG, {}))["status"], "choose_planet")

    async def test_missing_recipe_and_conflicting_chat_counts_are_visible(self):
        book = server.journal()
        book.record_bag_counts(**ROLE, counts=COUNTS, observed_at=datetime.fromisoformat(STAMP))
        await call("save_goal", GOAL)
        with patch.dict(TABLES, {"/recipe": []}):
            result = await call(BAG, {"language": "de", "said_counts": [
                {"name": "Beere", "quantity": 3}, {"name": "Beere", "quantity": 5}]})
        berry = next(row for row in result["stacks"] if row["item_id"] == "crop.1")
        self.assertIsNone(berry["spare"])
        self.assertNotIn("dough_for_spare", berry)
        self.assertEqual(result["unchecked_plans"][0]["goal"], GOAL["title"])
        self.assertEqual(result["allocation_scope"], "known requirements only")

    async def test_public_recap_without_a_baseline_and_without_sending_dates(self):
        args = {"since": STAMP, "game_date": "2025-01-15", "language": "de", "include_game": True}
        with patch("petit_mcp.server.datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromisoformat("2025-01-15T07:00:00Z")
            result = await call(BRIEF, args)
        game = result["game"]
        self.assertEqual(game["first_check"]["name"], "Heute")
        self.assertEqual([n["title"] for n in game["announcements"]["announcements"]], ["Neu"])
        events = game["events"]
        self.assertEqual([e["name"] for e in events["ended_since_visit"]], ["Missed"])
        self.assertEqual([e["name"] for e in events["running"]], ["Long"])
        self.assertEqual(events["ending_soon"][0]["ends"], "2025-01-15T16:00:00+08:00")
        self.assertEqual(events["check_in_game"][0]["name"], "Mail")
        self.assertEqual([c["code"] for c in game["codes_to_try"]["entries"]], ["TRYME"])
        requests = self.requests.copy()
        self.requests.clear()
        result = await call(BRIEF, {"away_days": 14, "language": "de"})
        self.assertEqual(requests, self.requests)
        self.assertEqual(self.requests[0], ("/news", {"limit": 20}))
        self.assertEqual(result["game"]["codes_to_try"]["entries"][0]["reward"], "Blume")
        self.assertEqual(result["game"]["since_date"], (datetime.now(UTC) - timedelta(days=14)).date().isoformat())
        self.requests.clear()
        await call(BRIEF, {"since": STAMP})
        self.assertEqual(self.requests, [])

    async def test_same_day_cutoff_and_code_deadline(self):
        codes = {"sections": [{"id": "codes", "rows": [{"code": "QUICK", "until": "2025-01-15T12:00:00Z"}]}]}
        with patch.dict(TABLES, {"/datasets/redeem-codes": codes}), patch("petit_mcp.server.datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromisoformat("2025-01-15T08:00:00Z")
            game = (await call(BRIEF, {"away_days": 14}))["game"]
        self.assertEqual(game["first_check"]["code"], "QUICK")
        self.assertFalse(game["events"]["ending_soon"])
        self.assertEqual(game["events"]["ended_since_visit"][0]["ends"], "2025-01-15T16:00:00+08:00")

    async def test_hosted_read_scope_and_partial_public_results(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)
        reader = hosted.token("reader", READ)
        other = hosted.token("other", READ)

        async def counts(journal, player, uid, server):
            if player != "reader":
                return []
            return [{"item_id": "crop.1", "quantity": 5, "observed_at": STAMP},
                    {"item_id": "forage.2", "quantity": 9, "observed_at": "2099-01-01T10:00:00Z"}]

        with patch.object(CommunityJournal, "ingredient_counts", counts), \
                patch.object(CommunityJournal, "list_museum_donations", return_value={"entries": []}), \
                patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({"Berry": datetime.now(UTC)})), \
                patch.object(CommunityJournal, "list", return_value=[]), \
                patch.object(CommunityJournal, "recipe_planning_evidence", return_value={}), \
                patch.object(CommunityJournal, "roster", return_value=ROSTER), \
                patch.object(CommunityJournal, "planets", return_value=[]), \
                patch.object(CommunityJournal, "planning_roles", return_value=[]), \
                patch.object(CommunityJournal, "shops", return_value=[]):
            async with hosted.running():
                result = await hosted.call(reader, BAG, {"planet": ROLE, "language": "de"})
                stacks = result["structuredContent"]["stacks"]
                self.assertIn("recount_before_use", stacks[0])
                self.assertTrue(all(row["spare"] is None for row in stacks))
                self.assertEqual((await hosted.call(other, BAG, {"planet": ROLE}))["structuredContent"]["stacks"], [])
                with patch.dict(TABLES, {"/news": None}):
                    brief = (await hosted.call(reader, BRIEF, {"away_days": 14}))["structuredContent"]
                    self.assertEqual(brief["shop_status"], "no_matching_shared_shop")
                    self.assertEqual(brief["game"]["announcements"]["status"], "source_schema_changed")
                    self.assertEqual(brief["game"]["codes_to_try"]["entries"][0]["code"], "TRYME")
                    response = await hosted.http.get("/mcp/v1/returning-brief", headers={"Authorization": "Bearer " + reader},
                                                     params={"include_game": "true", "language": "de"})
                    self.assertEqual(response.json()["game"]["codes_to_try"]["entries"][0]["reward"], "Blume")
                    self.assertEqual(response.headers["cache-control"], "private, no-store")
