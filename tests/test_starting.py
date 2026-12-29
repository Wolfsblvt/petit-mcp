"""A player can start with only a conversation: say counts, name a planet, and ask about selling without live prices."""

from datetime import UTC, datetime
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import httpx
from mcp.server.fastmcp.exceptions import ToolError
from pydantic import ValidationError

from petit_mcp import catalogue, community, server, spare, starting
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal
from petit_mcp.server import private_dir
from petit_mcp.visits import GiftReports
from petit_mcp.transfer import export_player, import_crop_field_reports, player_packet, restore_player

WHEAT = {"id": "forage.1", "kind": "forage", "name": "Wheat", "slug": "wheat", "sellPrice": {"game": 12, "value": 12},
         "cooksInto": [{"id": "recipe.1", "kind": "recipe"}]}
POTATO = {"id": "forage.2", "kind": "forage", "name": "Potato", "slug": "potato", "sellPrice": {"game": 24, "value": 24}}
MILK = {"id": "forage.3", "kind": "forage", "name": "Milk", "slug": "milk", "sellPrice": {"game": 2, "value": 2}}
PORRIDGE = {"id": "recipe.1", "kind": "recipe", "slug": "sample-porridge", "name": "Sample Porridge",
            "extra": [{"label": "Ingredients", "value": "Wheat + Wheat + Milk"}]}
# Listed first in the menu, but nothing in the sample bags feeds it.
STEW = {"id": "recipe.9", "kind": "recipe", "slug": "sample-stew", "name": "Sample Stew"}
CARD = {**PORRIDGE, "dish": {"slots": [
    {"label": "Wheat", "qty": 2, "options": [{"fits": [{"id": "forage.1"}]}]},
    {"label": "Milk", "qty": 1, "options": [{"fits": [{"id": "forage.3"}]}]}]}}
ITEMS = {row["id"]: row for row in (WHEAT, POTATO, MILK, PORRIDGE, STEW)}


class StartByTalking(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.requests = []
        self.cards = {"sample-porridge": CARD}
        state = TemporaryDirectory()
        self.addCleanup(state.cleanup)
        client = self.http_client = httpx.AsyncClient

        def respond(request):
            path = request.url.path.removeprefix("/v1")
            self.requests.append(str(request.url))
            if path == "/search-index":
                language = request.url.params.get("lang", "eng")
                return httpx.Response(200, json=[{"id": row["id"], "kind": row["kind"], "slug": row["slug"],
                                                  "name": catalogue.localized(row["name"], language)}
                                                 for row in ITEMS.values()])
            if path == "/datasets/cooking":
                return httpx.Response(200, json={"sections": [{"id": "dishes", "rows": [
                    {"chef": 1, "dish": [{"ref": dish["id"], "name": dish["name"]}]}
                    for dish in ITEMS.values() if dish["kind"] == "recipe"]}]})
            if path in ("/forage", "/recipe", "/crop", "/item", "/critter", "/clothing", "/furniture"):
                return httpx.Response(200, json=[row for row in ITEMS.values() if row["kind"] == path[1:]])
            if path == "/entities":
                return httpx.Response(200, json=[ITEMS[key] for key in request.url.params["ids"].split(",") if key in ITEMS])
            if path.startswith("/recipe/") and path.removeprefix("/recipe/") in self.cards:
                return httpx.Response(200, json=self.cards[path.removeprefix("/recipe/")])
            if path == "/retrieve":
                asked = request.url.params["q"]
                return httpx.Response(200, json={"chunks": [
                    {"title": "Sample beginner guide", "path": "/guides/beginner-guide", "text": "Water the sample wheat."},
                    {"title": "Sample choices", "path": "/guides/things-you-cannot-undo", "text": f"Sample answer to {asked}."},
                    {"title": "Another page", "path": "/guides/hair-dye", "text": "Not for the first day."}]})
            return httpx.Response(404)

        for patcher in (patch.dict("os.environ", {"PETIT_STATE_DIR": state.name}),
                        patch.object(catalogue, "_responses", catalogue.OrderedDict()),
                        patch.object(catalogue, "_retry_at", {}), patch.object(catalogue, "_in_flight", {}),
                        patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kwargs: client(
                            transport=httpx.MockTransport(respond), **kwargs))):
            patcher.start()
            self.addCleanup(patcher.stop)

    async def test_a_new_player_is_told_to_keep_talking_not_to_connect_first(self):
        planets = await server.list_planets()
        self.assertEqual(planets["status"], "no_planet_yet")
        self.assertIn("nothing needs connecting first", planets["next"])
        self.assertIn("beginner guide", planets["next"])
        self.assertIn("Nothing needs connecting first", server.PLAYER_QUESTIONS)
        self.assertIn("said_counts", server.PLAYER_QUESTIONS)

    async def test_the_first_plan_of_a_new_player_brings_the_beginner_pages_and_a_goal_replaces_them(self):
        _, plan = await server.mcp.call_tool("what_should_i_do_next", {"minutes": 20})
        excerpts = [row["excerpt"] for row in plan["first_days"]["passages"]]
        self.assertEqual(excerpts.count("Water the sample wheat."), 1)
        self.assertEqual(len(excerpts), 1 + len(starting.FIRST_DAYS))
        self.assertNotIn("Not for the first day.", excerpts)
        asked = [url for url in self.requests if "/retrieve" in url]
        self.assertEqual(len(asked), len(starting.FIRST_DAYS))
        await server.mcp.call_tool("save_goal", {"id": "orchard", "title": "Visit the sample orchard", "minutes": 5})
        _, plan = await server.mcp.call_tool("what_should_i_do_next", {"minutes": 20})
        self.assertNotIn("first_days", {key for key, value in plan.items() if value is not None})
        self.assertEqual(len([url for url in self.requests if "/retrieve" in url]), len(asked))

    async def test_counts_said_in_chat_answer_a_cooking_question_without_a_planet_or_saving(self):
        _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", {"said_counts": [
            {"name": "wheat", "quantity": 12}, {"name": "potatoes", "quantity": 5}, {"name": "milk", "quantity": 3}]})
        self.assertEqual(menu["said_counts"]["counts"], {"forage.1": 12, "forage.2": 5, "forage.3": 3})
        self.assertFalse(menu["said_counts"]["saved"])
        self.assertNotIn("role", menu)
        dish, = menu["dishes"]
        self.assertEqual(dish["recipe_id"], "recipe.1")
        self.assertEqual(dish["stock_status"], "covered_by_recorded_counts")
        self.assertIn("at least one stack", menu["menu_scope"])
        self.assertEqual(server.journal().planning_roles(), [])
        self.assertEqual((await server.list_planets())["status"], "no_planet_yet")

    async def test_unknown_said_names_are_returned_instead_of_guessed(self):
        _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", {"said_counts": [
            {"name": "wheat", "quantity": 4}, {"name": "moon cheese", "quantity": 1}]})
        self.assertEqual(menu["said_counts"]["counts"], {"forage.1": 4})
        self.assertEqual([row["name"] for row in menu["said_counts"]["unresolved"]], ["moon cheese"])
        self.assertIn("Ask which item", menu["said_counts"]["action"])

    async def test_spoken_kinds_fill_one_menu_and_leave_unknown_amounts_open(self):
        mushroom = {"key": "mushroom", "name": {"eng": "Mushroom", "deu": "Pilze"}}
        oyster = {"id": "forage.5", "kind": "forage", "name": "Sample Oyster Mushroom", "slug": "sample-oyster",
                  "countsAs": [mushroom]}
        shiitake = {**oyster, "id": "forage.6", "name": "Sample Shiitake", "slug": "sample-shiitake"}
        potato = {**POTATO, "name": {"eng": "Potato", "deu": "Kartoffel"}}
        fish = {"id": "critter.1", "kind": "critter", "name": "Sample Perch", "slug": "sample-perch",
                "creatureClass": {"eng": "Freshwater Fish", "deu": "Süßwasserfisch"}}
        plants = [{**POTATO, "id": f"forage.{key}", "name": f"Sample {kind}",
                   "countsAs": [{"name": {"eng": kind}}]}
                  for key, kind in ((7, "Vegetables"), (8, "Fruit"), (9, "Grains"))]
        self.cards.update({
            "sample-skillet": {"id": "recipe.5", "kind": "recipe", "slug": "sample-skillet", "name": "Sample Skillet",
                "extra": [{"label": "Ingredients", "value": "Mushroom + Mushroom + Potato"}],
                "dish": {"slots": [{"label": "Mushroom", "qty": 1, "options": [{"fits": [oyster, shiitake]}]}] * 2 + [
                                   {"label": "Potato", "qty": 1, "options": [{"fits": [potato]}]}]}},
            "sample-chowder": {"id": "recipe.4", "kind": "recipe", "slug": "sample-chowder", "name": "Sample Chowder",
                "extra": [{"label": "Ingredients", "value": "Mushroom + Potato + Fish"}],
                "dish": {"slots": [{"label": "Mushroom", "qty": 1, "options": [{"fits": [oyster, shiitake]}]},
                                   {"label": "Potato", "qty": 1, "options": [{"fits": [potato]}]},
                                   {"label": "Fish", "qty": 1, "options": [{"fits": [fish]}]}]}},
        })
        foods = {row["id"]: row for row in (oyster, shiitake, potato, fish, *plants, *self.cards.values())}
        english = {"said_counts": [{"name": "mushrooms"}, {"name": "potatoes"}]}
        german = {"language": "deu", "said_counts": [{"name": "Pilze"}, {"name": "Kartoffeln"}]}
        with patch.dict(ITEMS, foods):
            for args in (english, german):
                _, first = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "limit": 1})
                head, = first["dishes"]
                self.assertEqual((head["name"], head["stock_status"]), ("Sample Skillet", "check_spoken_ingredients"))
                self.assertEqual([slot["needed"] for slot in head["slots"]], [1, 1, 1])
                self.assertEqual(first["said_counts"]["counts"], {})
                self.assertFalse(first["said_counts"]["saved"])
                self.assertEqual(first["next_offset"], 1)
                _, more = await server.mcp.call_tool("find_dishes_from_my_bag", {**args, "offset": 1})
                chowder, = more["dishes"]
                self.assertEqual(chowder["stock_status"], "need_more_ingredients")
                self.assertEqual([(slot["ingredient"], slot["unfilled"]) for slot in chowder["slots"] if slot["unfilled"]],
                                 [("Fish", 1)])
            resource = "https://planet.example/mcp"
            hosted = community.application(community.CommunitySettings(
                "https://auth.example", "https://auth.example/keys", resource, "db-fixture"))
            token = community.AccessToken(token="test-token", client_id="fixture", scopes=[community.READ],
                                          resource=resource, subject="sample-player")
            with patch.object(community.PlayerTokenVerifier, "verify_token", return_value=token), \
                    patch.object(community.CommunityJournal, "planning_roles", return_value=[]):
                async with hosted.router.lifespan_context(hosted), self.http_client(
                        transport=httpx.ASGITransport(app=hosted)) as client:
                    response = await client.post(resource, headers={"Accept": "application/json, text/event-stream",
                        "Authorization": "Bearer test-token"}, json={"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                        "params": {"name": "find_dishes_from_my_bag", "arguments": english}})
                    response.raise_for_status()
            result = response.json()["result"]
            self.assertFalse(result.get("isError"), result)
            community_menu = result["structuredContent"]
            _, private_menu = await server.mcp.call_tool("find_dishes_from_my_bag", english)
            self.assertEqual(community_menu["dishes"], private_menu["dishes"])
            self.assertEqual(community_menu["said_counts"], private_menu["said_counts"])
            for quantity, expected in ((1, "need_more_ingredients"), (2, "covered_by_recorded_counts")):
                _, counted = await server.mcp.call_tool("find_dishes_from_my_bag", {"said_counts": [
                    {"name": "mushrooms", "quantity": quantity}, {"name": "potato", "quantity": 1}]})
                skillet = next(dish for dish in counted["dishes"] if dish["name"] == "Sample Skillet")
                self.assertEqual(skillet["stock_status"], expected)
                self.assertEqual(sum(slot["unfilled"] for slot in skillet["slots"]), max(2 - quantity, 0))
            for language, words in (("eng", ("fish", "vegetables", "fruit", "grain")),
                                    ("deu", ("Fische", "Gemüse", "Obst", "Getreide"))):
                _, groups = await server.mcp.call_tool("find_dishes_from_my_bag", {"language": language,
                    "said_counts": [{"name": word, "quantity": 2} for word in words]})
                self.assertEqual([row["kind"] for row in groups["said_counts"]["groups"]],
                                 ["Fish", "Vegetables", "Fruit", "Grains"])
            _, exact = await server.mcp.call_tool("find_dishes_from_my_bag", {"said_counts": [
                {"name": "Sample Shiitake", "quantity": 2}, {"name": "potato", "quantity": 1}]})
            self.assertEqual([slot["use"] for slot in exact["dishes"][0]["slots"][:2]], [{"forage.6": 1}] * 2)
            self.assertNotIn("groups", exact["said_counts"])
            role = {"uid": "7", "server": "os_euro"}
            server.record_ingredient_count(**role, item_id="critter.1", quantity=2)
            _, saved = await server.mcp.call_tool("find_dishes_from_my_bag", {**role, "said_counts": [
                {"name": "mushrooms", "quantity": 2}, {"name": "potato", "quantity": 1}]})
            self.assertEqual([dish["stock_status"] for dish in saved["dishes"]], ["covered_by_recorded_counts"] * 2)

    async def test_spoken_cooking_guidance_is_in_the_opening(self):
        name = "find_dishes_from_my_bag"
        cooking = server.instructions[:2000].split(name, 1)[1].split(";", 1)[0]
        self.assertIn("mushrooms", cooking)
        self.assertIn("said_counts", cooking)
        self.assertIs(community.PLAYER_QUESTIONS, server.PLAYER_QUESTIONS)
        tool = next(tool for tool in await server.mcp.list_tools() if tool.name == name)
        self.assertIn("mushrooms", tool.description[:200])
        self.assertIn("Pass quantities only if given", tool.description[:200])

    async def test_dish_discovery_shows_public_ingredients_without_a_saved_planet(self):
        _, menu = await server.mcp.call_tool("plan_dish_discoveries", {})
        self.assertEqual(menu["status"], "ok")
        self.assertEqual(menu["role"], {"uid": None, "server": None})
        dish = next(row for row in menu["dishes"] if row["recipe_id"] == "recipe.1")
        self.assertEqual(dish["listed_ingredients"], "Wheat + Wheat + Milk")
        self.assertNotIn("stock_status", dish)

    async def test_a_told_planet_is_listed_as_told_and_stays_one_planet_after_a_reading(self):
        with self.assertRaises(ValidationError):
            starting.ToldPlanet(uid="abc", game_server="europe")
        with self.assertRaises(ValidationError):
            starting.ToldPlanet(uid="1", game_server="os_euro")
        saved = server.remember_my_planet(starting.ToldPlanet(uid="100000042", game_server="europe", name="Quiet Landing"))
        self.assertEqual(saved["status"], "remembered")
        role = {"uid": "100000042", "server": "os_euro"}
        told, = (await server.list_planets())["roles"]
        self.assertEqual(told, {**role, "name": "Quiet Landing", "source": starting.TOLD, "readings": "none yet"})
        self.assertNotIn("last_seen", told)
        self.assertEqual((await server.list_planets())["status"], "told_by_player")
        self.assertEqual(server.journal().planning_roles(), [role])

        server.record_ingredient_count(**role, item_id="forage.1", quantity=9)
        server.journal().remember({"role": role, "source": "HoYoLAB Planet Card",
                                   "observed_at": datetime.now(UTC).isoformat(), "facts": {"profile": {"level": 3}}})
        joined, = (await server.list_planets())["roles"]
        self.assertEqual(joined["told_name"], "Quiet Landing")
        self.assertTrue(joined["told_by_player"])
        self.assertIn("last_seen", joined)

        renamed = server.remember_my_planet(starting.ToldPlanet(uid="100000042", game_server="europe", name="Loud Landing"))
        self.assertEqual(renamed["status"], "updated")
        self.assertEqual(server.forget_told_planet(**role)["removed"], True)
        self.assertNotIn("told_name", (await server.list_planets())["roles"][0])
        counted, = (await server.list_ingredient_counts(**role))["counts"]
        self.assertEqual((counted["name"], counted["quantity"], counted["source"]), ("Wheat", 9, "player_report"))

        neighbor = {"uid": "100000043", "server": "os_euro"}
        server.journal().remember({"role": neighbor, "source": "HoYoLAB Planet Card",
                                   "observed_at": datetime.now(UTC).isoformat(), "facts": {"profile": {"level": 5}}})
        self.assertEqual(server.forget_planet_readings(**role)["removed_readings"], 1)
        self.assertEqual(server.forget_planet_readings(**role)["removed_readings"], 0)
        left = {row["uid"]: row for row in (await server.list_planets())["roles"]}
        self.assertIsNone(left[role["uid"]]["last_seen"])
        self.assertIsNotNone(left[neighbor["uid"]]["last_seen"])
        self.assertEqual(len((await server.list_ingredient_counts(**role))["counts"]), 1)

    async def test_old_journal_keeps_a_name_when_a_galaxy_is_added(self):
        import sqlite3

        path = private_dir() / "companion.sqlite3"
        with sqlite3.connect(path) as db:
            db.execute("""CREATE TABLE told_planets (uid TEXT, server TEXT, name TEXT, told_at TEXT, PRIMARY KEY(uid,server))""")
            db.execute("INSERT INTO told_planets VALUES ('42','os_euro','Pond','2026-03-01T10:00:00Z')")
        planet = starting.ToldPlanet(uid="42", game_server="europe", galaxy="Hexia")
        server.remember_my_planet(planet)
        self.assertEqual(Journal(path).told_planets(), [{"uid": "42", "server": "os_euro", "name": "Pond", "galaxy": "Hexia"}])

    async def test_a_named_planet_survives_a_full_backup_and_no_readings_export_carries_it(self):
        server.remember_my_planet(starting.ToldPlanet(uid="100000042", game_server="europe", name="Quiet Landing"))
        server.remember_my_planet(starting.ToldPlanet(uid="100000043", game_server="asia"))
        server.remember_my_planet(starting.ToldPlanet(uid="100000042", game_server="europe", galaxy="Hexia"))
        with TemporaryDirectory() as root:
            path, restored = Path(root) / "player.json", Path(root) / "restored"
            self.assertEqual(export_player(private_dir(), path)["told_planets"], 2)
            self.assertNotIn("told_planets", player_packet(private_dir(), readings_only=True)[0])
            self.assertEqual(restore_player(path, restored)["told_planets"], 2)
            book = Journal(restored / "companion.sqlite3")
            self.assertEqual(book.told_planets(), server.journal().told_planets())
            again = Path(root) / "again.json"
            export_player(restored, again)
            packet, repeated = json.loads(path.read_text(encoding="utf-8")), json.loads(again.read_text(encoding="utf-8"))
            self.assertEqual(packet["format"], "petit-player-v28")
            self.assertEqual(repeated["told_planets"], packet["told_planets"])
            self.assertEqual(packet["told_planets"][0]["galaxy"], "Hexia")
            self.assertEqual(packet["told_planets"][0]["name"], "Quiet Landing")
            self.assertNotIn("galaxy", packet["told_planets"][1])
            book.forget_told_planet("100000042", "os_euro")
            self.assertEqual(len(book.told_planets()), 1)
            # A backup with a named planet still opens for the single-planet report imports.
            self.assertEqual(import_crop_field_reports(path, restored, ("100000042", "os_euro"))["added"], 0)
            for change in ({"format": "petit-player-v27"}, {"told_planets": [{"uid": "x", "server": "os_euro", "name": None}]}):
                path.write_text(json.dumps({**packet, **change}), encoding="utf-8")
                with self.assertRaises(ValueError):
                    restore_player(path, Path(root) / "refused")
                self.assertFalse((Path(root) / "refused").exists())

    async def test_saved_and_said_counts_combine_for_one_answer(self):
        role = {"uid": "7", "server": "os_euro"}
        server.record_ingredient_count(**role, item_id="forage.1", quantity=1)
        server.record_ingredient_count(**role, item_id="forage.3", quantity=2)
        _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", {**role, "said_counts": [{"name": "Wheat", "quantity": 6}]})
        self.assertEqual(menu["role"], role)
        dish, = menu["dishes"]
        self.assertEqual(dish["stock_status"], "covered_by_recorded_counts")
        self.assertEqual(server.dated_ingredient_counts(**role, item_ids=["forage.1"])["counts"][0]["quantity"], 1)

    async def test_only_what_the_player_named_leaves_the_saved_bag_out(self):
        role = {"uid": "7", "server": "os_euro"}
        server.record_ingredient_count(**role, item_id="forage.3", quantity=2)
        ask = {**role, "said_counts": [{"name": "Wheat", "quantity": 6}]}
        for only, stock in ((False, "covered_by_recorded_counts"), (True, "need_more_ingredients")):
            _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", {**ask, "only_said_counts": only})
            self.assertEqual([dish["stock_status"] for dish in menu["dishes"]], [stock])
        with self.assertRaisesRegex(ToolError, "as said_counts"):
            await server.mcp.call_tool("find_dishes_from_my_bag", {**role, "only_said_counts": True})

    async def test_an_item_named_without_an_amount_uses_its_saved_count_or_stays_unknown(self):
        role = {"uid": "7", "server": "os_euro"}
        server.record_ingredient_count(**role, item_id="forage.1", quantity=6)
        ask = {"said_counts": [{"name": "Wheat"}], "only_said_counts": True}
        _, saved = await server.mcp.call_tool("find_dishes_from_my_bag", {**role, **ask})
        self.assertEqual(saved["said_counts"]["counts"], {})
        self.assertNotIn("assumed_amounts", saved["said_counts"])
        server.record_ingredient_count(**role, item_id="forage.1", quantity=0)
        _, none_left = await server.mcp.call_tool("find_dishes_from_my_bag", {**role, **ask})
        self.assertEqual(none_left["said_counts"]["counts"], {})
        server.forget_ingredient_count(**role, item_id="forage.1")
        _, unknown = await server.mcp.call_tool("find_dishes_from_my_bag", {**role, **ask})
        self.assertEqual(unknown["said_counts"]["unknown_amounts"], ["Wheat"])
        self.assertEqual(unknown["said_counts"]["counts"], {})

    async def test_an_unnamed_planet_means_the_only_saved_one_and_never_one_of_several(self):
        role = {"uid": "7", "server": "os_euro"}
        now = datetime.now(UTC).isoformat()
        server.record_bag_counts(**role, counts={"forage.2": 4, "forage.3": 2})
        await server.mcp.call_tool("record_cooking_report", {"report": {
            **role, "report_id": "kitchen", "observed_at": now, "source": "player_report", "chef_level": 2}})
        await server.mcp.call_tool("record_recipe_book", {"entries": [
            {**role, "recipe_id": "recipe.1", "name": "Sample Porridge", "mark": "learned", "observed_at": now}]})
        ask = {"said_counts": [{"name": "Wheat", "quantity": 6}]}
        # Potato Mash uses only the saved potatoes, so it does not answer a question about wheat.
        mash = {"id": "recipe.2", "kind": "recipe", "slug": "sample-mash", "name": "Sample Mash"}
        potato = {**POTATO, "cooksInto": [{"id": "recipe.2", "kind": "recipe"}]}
        with patch.dict(ITEMS, {"recipe.2": mash, "forage.2": potato}):
            _, menu = await server.mcp.call_tool("find_dishes_from_my_bag", ask)
        self.assertEqual(menu["role"], role)
        self.assertIn("only saved planet", menu["planet_used"])
        self.assertIn("just named", menu["menu_scope"])
        dish, = menu["dishes"]
        self.assertEqual((dish["recipe_id"], dish["journal_state"], dish["stock_status"]),
                         ("recipe.1", "discovered", "covered_by_recorded_counts"))
        self.assertEqual((menu["chef_level_evidence"]["level"], dish["chef_level_check"]["status"]), (2, "reached"))
        _, bag = await server.mcp.call_tool("find_dishes_from_my_bag", {})
        self.assertEqual(bag["role"], role)

        server.remember_my_planet(starting.ToldPlanet(uid="8", game_server="asia"))
        _, several = await server.mcp.call_tool("find_dishes_from_my_bag", ask)
        self.assertEqual(len(several["planets"]), 2)
        self.assertNotIn("role", several)
        self.assertNotIn("chef_level_evidence", several)
        _, choose = await server.mcp.call_tool("find_dishes_from_my_bag", {})
        self.assertEqual(choose["status"], "choose_planet")

    def test_a_list_of_goals_points_at_journal_pages_for_a_forgotten_wish(self):
        self.assertIn("search_journal_pages", server.list_goals()["also_check"])
        self.assertNotIn("also_check", server.list_goals(goal_id="lantern-path"))

    def test_a_goal_saved_in_other_words_is_named_when_a_search_finds_nothing(self):
        server.save_goal("lantern-path", "Finish the lantern path")
        server.save_goal("old-bench", "Move the bench", done=True)
        missed = server.list_goals("Laternenweg")
        self.assertEqual((missed["goals"], missed["other_open_goals"]),
                         ([], [{"id": "lantern-path", "title": "Finish the lantern path"}]))
        self.assertNotIn("other_open_goals", server.list_goals("lantern"))
        self.assertNotIn("other_open_goals", server.list_goals(goal_id="missing"))

    async def test_selling_without_live_prices_ranks_by_normal_price_and_keeps_learned_dish_ingredients(self):
        role = {"uid": "7", "server": "os_euro"}
        server.record_bag_counts(**role, counts={"forage.1": 9, "forage.2": 6, "forage.3": 2})
        await server.mcp.call_tool("record_recipe_book", {"entries": [
            {**role, "recipe_id": "recipe.1", "name": "Sample Porridge", "mark": "learned",
             "observed_at": datetime.now(UTC).isoformat()}]})
        sale = await server.plan_recorded_harvest_sale(**role)
        self.assertEqual(sale["status"], "needs_fresh_prices")
        guide = sale["normal_prices"]
        self.assertIn("may pay differently", guide["caveat"])
        self.assertEqual([row["item_id"] for row in guide["stacks"]], ["forage.2", "forage.1", "forage.3"])
        potato, wheat, milk = guide["stacks"]
        self.assertEqual((potato["normal_unit_price"], potato["sell"], potato["normal_value_of_sell"]), (24, 6, 144))
        self.assertEqual((wheat["keep"], wheat["sell"]), (2, 7))
        self.assertEqual((milk["keep"], milk["sell"]), (1, 1))
        self.assertIn("Sample Porridge (learned dish)", wheat["keep_for"])
        self.assertEqual(guide["normal_total_if_sold"], 144 + 84 + 2)

    async def test_two_dishes_that_share_a_grain_are_covered_by_one_reservation(self):
        # Porridge takes any grain and the milk drink takes only wheat, so the one wheat stays for the drink.
        grain = {"countsAs": [{"key": "grain", "name": "Grain"}]}
        rice = {"id": "forage.4", "kind": "forage", "name": "Rice", "sellPrice": 12, **grain}
        tables = {"/forage": [{**WHEAT, **grain}, rice, MILK], "/recipe": [
            {**PORRIDGE, "extra": [{"label": "Ingredients", "value": "Grain + Grain"}]},
            {"id": "recipe.2", "kind": "recipe", "slug": "wheat-milk", "name": "Wheat Milk",
             "extra": [{"label": "Ingredients", "value": "Wheat + Milk"}]}]}

        async def fetch(path, **params):
            return {"status": "ok", "source": catalogue.SOURCE, "data": tables.get(path, [])}

        stamp = "2026-03-01T10:00:00+00:00"
        records = [{"item_id": key, "quantity": count, "observed_at": stamp}
                   for key, count in (("forage.1", 1), ("forage.4", 4), ("forage.3", 1))]
        learned = {"recipe.1": "discovered", "recipe.2": "discovered"}
        with patch.object(catalogue, "fetch", side_effect=fetch):
            held = await spare.set_aside(PlanetRole(uid="7", server="os_euro"), records, [], learned, GiftReports({}), "eng")
        self.assertEqual({key: row["quantity"] for key, row in held["keep"].items()},
                         {"forage.1": 1, "forage.4": 2, "forage.3": 1})
        self.assertEqual(held["keep"]["forage.1"]["for"], ["Wheat Milk (learned dish)"])

    async def test_the_selling_answers_agree_and_ask_for_a_recount_after_a_gift(self):
        role = {"uid": "7", "server": "os_euro"}
        server.record_bag_counts(**role, counts={"forage.1": 9, "forage.2": 6, "forage.3": 2})
        await server.mcp.call_tool("record_recipe_book", {"entries": [
            {**role, "recipe_id": "recipe.1", "name": "Sample Porridge", "mark": "learned",
             "observed_at": datetime.now(UTC).isoformat()}]})
        server.record_neighbor_visit(**role, name="Vale", gift="Potato")
        guide = (await server.plan_recorded_harvest_sale(**role))["normal_prices"]
        _, earn = await server.mcp.call_tool("plan_earn_dough", {"planet": role})
        self.assertEqual({row["item_id"]: row["sell"] for row in guide["stacks"]},
                         {row["item_id"]: row["quantity"] for row in earn["sell"]})
        self.assertEqual([row["name"] for row in guide["recount_before_sale"]], ["Potato"])
        self.assertIn("forage.2", earn["recount"])
        self.assertEqual(guide["normal_total_if_sold"], 84 + 2)

    async def test_the_public_catalogue_never_learns_which_items_are_in_the_bag(self):
        role = {"uid": "7", "server": "os_euro"}
        server.record_bag_counts(**role, counts={"forage.1": 9, "forage.2": 6})
        await server.list_ingredient_counts(**role)
        await server.plan_recorded_harvest_sale(**role)
        await server.mcp.call_tool("find_dishes_from_my_bag", {"said_counts": [{"name": "potatoes", "quantity": 5}]})
        self.assertTrue(self.requests)
        self.assertFalse([url for url in self.requests if "forage." in url or "otato" in url])

    async def test_a_named_harvest_gets_normal_prices_when_no_market_was_read(self):
        from petit_mcp.harvest import HarvestStack
        sale = await server.plan_harvest_sale([HarvestStack(crop="Potatoes", quantity=3), HarvestStack(crop="forage.1", quantity=2)])
        self.assertIn(sale["status"], starting.NO_LIVE_PRICES)
        self.assertEqual([(row["item_id"], row["normal_value_of_sell"]) for row in sale["normal_prices"]["stacks"]],
                         [("forage.2", 72), ("forage.1", 24)])


class PlanetRows(unittest.TestCase):
    def test_merged_rows_never_give_a_told_planet_a_reading_date(self):
        rows = starting.merge_planets([{"uid": "1", "server": "os_usa", "last_seen": "2026-12-01T00:00:00+00:00"}],
                                      [{"uid": "1", "server": "os_usa", "name": None}, {"uid": "2", "server": "os_asia", "name": "Dew"}])
        self.assertEqual(rows, [{"uid": "1", "server": "os_usa", "last_seen": "2026-12-01T00:00:00+00:00", "told_by_player": True},
                                {"uid": "2", "server": "os_asia", "name": "Dew", "source": starting.TOLD, "readings": "none yet"}])

    def test_connection_problems_stay_visible_beside_told_planets(self):
        listing = starting.planet_list([], [{"uid": "2", "server": "os_asia", "name": None}], [], "rate_limited")
        self.assertEqual((listing["status"], listing["connection_status"]), ("told_by_player", "rate_limited"))
