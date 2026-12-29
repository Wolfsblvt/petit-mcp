"""One shopping list through the private and hosted MCP tool entry points."""

from datetime import datetime
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.community import CommunityJournal, READ
from petit_mcp.visits import GiftReports
import test_community
from test_personal_answers import call


TOOL = "plan_goal_shopping"
PLANET = {"uid": "42", "server": "garden"}
OTHER = {"uid": "77", "server": "island"}
STAMP = "2025-01-02T10:00:00+00:00"
GOALS = [
    {"id": "visit", "title": "Bake for the visit", "crafts": {"berry-pie": 1}},
    {"id": "tables", "title": "Make two side tables", "crafts": {"side-table": 2}},
    {"id": "setup", "title": "Build the Vignette", "setup": {
        "planet": PLANET, "requirements": [
            {"name": name, "quantity": amount} for name, amount in
            [("Softwood", 3), ("Lamp", 1), ("Model", 1), ("Poster", 1), ("Fern", 1), ("Stool", 1)]]}},
    {"id": "idea", "title": "Decorate the bridge"},
]
COUNTS = {"crop.1": 0, "forage.1": 2, "furniture.1": 0, "furniture.2": 0, "furniture.3": 0, "furniture.5": 0,
          "currency.200002": 100, "currency.7": 9}


def item(key, name, **details):
    return {"id": key, "kind": key.split(".")[0], "name": name, **details}


def offer(key, name, price, currency="Dough"):
    return {"item": [{"ref": key, "name": name}], "price": price, "currency": currency}


ITEMS = [
    item("crop.1", {"eng": "Berry", "deu": "Beere"}),
    item("crop.2", "Plum"),
    item("forage.1", "Softwood", locations=[{"id": "location.1", "name": "Birch grove"}]),
    item("furniture.1", "Lamp"),
    item("furniture.2", "Model", extra=[{"label": "Obtained from", "value": "Giftarium"}]),
    item("furniture.3", "Poster"),
    item("furniture.4", "Fern"), item("furniture.5", "Stool"),
    item("recipe.1", "Berry Pie", slug="berry-pie", dish={"slots": [
        {"label": "Berry", "qty": 2, "options": [{"fits": [{"id": "crop.1", "name": "Berry"}]}]}]}),
    item("recipe.2", "Side Table", slug="side-table", materials=[{"item": {"id": "forage.1"}, "qty": 2}]),
    item("recipe.3", "Plum Pie", slug="plum-pie", extra=[{"label": "Ingredients", "value": "Plum + Plum"}]),
    item("recipe.4", "Stool Plan", slug="stool-plan", output={"id": "furniture.5"}, outputQty=1),
]
TABLES = {
    "/datasets/shops": {"sections": [
        {"id": "glenn-furniture", "title": "Glenn's Goods", "rows": [offer("furniture.1", "Lamp", 120)]},
        {"id": "glenn-offers", "title": "Glenn's Offers", "rows": [offer("furniture.1", "Lamp", 60),
                                                               offer("furniture.3", "Poster", 20)]},
    ]},
    "/datasets/neighbor-services": {"sections": [{"id": "giftarium", "rows": [
        {"item": [{"ref": "furniture.2", "name": "Model"}], "price": [{"qty": 7, "name": "Omni-Voucher"}]},
    ]}]},
    "/currency": [item("currency.200002", "Dough"), item("currency.7", "Omni-Voucher")],
}


class GoalShopping(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.requests = []
        self.pages = []

        async def fetch(path, **params):
            self.requests.append((path, params))
            if path in TABLES:
                data = TABLES[path]
            elif path.startswith("/recipe/"):
                self.assertEqual(set(params), {"langs"})
                row = next((row for row in self.pages if row["slug"] == path.removeprefix("/recipe/")), None)
                return {"status": "ok", "source": "fixture", "data": row} if row else {"status": "not_found", "source": "fixture"}
            elif path == "/search-index":
                data = [{**row, "name": row["name"]} for row in ITEMS if isinstance(row["name"], str)]
            else:
                self.assertIn(path, {"/crop", "/critter", "/forage", "/recipe", "/item", "/furniture", "/clothing"})
                data = [row for row in ITEMS if row["kind"] == path[1:]]
            return {"status": "ok", "source": "fixture", "data": data}

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=fetch))

    async def save_goals(self):
        for goal in GOALS:
            await call("save_goal", goal)
        await call("save_goal", {**GOALS[1], "id": "finished", "done": True})
        await call("save_goal", {**GOALS[1], "id": "paused"})
        await call("edit_goal", {"id": "paused", "changes": {"paused": True}})

    async def test_joined_goals_share_one_bag_and_keep_each_currency_separate(self):
        await self.save_goals()
        server.journal().record_bag_counts(**PLANET, counts=COUNTS, observed_at=datetime.fromisoformat(STAMP))
        answer = await call(TOOL, {"language": "de"})
        self.assertEqual(answer["role"], PLANET)
        other = {line["item_id"]: line for line in answer["get_elsewhere"]}
        self.assertEqual(other["forage.1"]["quantity"], 5)
        self.assertEqual(other["forage.1"]["method"], "gather")
        self.assertEqual(other["forage.1"]["places"][0]["name"], "Birch grove")
        self.assertEqual({row["goal_id"] for row in other["forage.1"]["goals"]}, {"tables", "setup"})
        self.assertEqual(other["crop.1"]["name"], "Beere")
        self.assertEqual(other["crop.1"]["method"], "grow")
        self.assertEqual(other["furniture.5"]["crafting_options"][0]["slug"], "stool-plan")
        offers = {line["item_id"]: line for line in answer["buy"]}
        self.assertEqual(offers["furniture.1"]["subtotal"], 120)
        self.assertEqual(offers["furniture.3"]["shop_offers"][0]["availability"], "temporary_offer_unconfirmed")
        self.assertNotIn("subtotal", offers["furniture.3"])
        totals = {total["currency"]: total for total in answer["shop_totals"]}
        self.assertEqual((totals["Dough"]["amount"], totals["Dough"]["short_by"]), (120, 20))
        self.assertEqual((totals["Omni-Voucher"]["amount"], totals["Omni-Voucher"]["status"]),
                         (7, "covers_listed_subtotal"))
        self.assertEqual([(row["item_id"], row["status"]) for row in answer["check"]], [("furniture.4", "check_bag")])
        self.assertEqual(answer["goals_without_materials"], [{"goal_id": "idea", "goal": "Decorate the bridge"}])
        self.assertTrue(all(set(params) <= {"lang", "langs"} for _, params in self.requests))
        self.assertTrue(all("deu" in next(iter(params.values())) for path, params in self.requests if path != "/currency"))
        after = server.journal().ingredient_counts(**PLANET)
        self.assertEqual({row["item_id"]: row["quantity"] for row in after}, COUNTS)

    async def test_selected_goals_are_deduplicated_and_other_planet_setup_is_excluded(self):
        await self.save_goals()
        server.journal().record_bag_counts(**PLANET, counts=COUNTS, observed_at=datetime.fromisoformat(STAMP))
        server.journal().record_bag_counts(**OTHER, counts={"forage.1": 0}, observed_at=datetime.fromisoformat(STAMP))
        self.assertEqual((await call(TOOL, {}))["status"], "choose_planet")
        answer = await call(TOOL, {"planet": OTHER, "goal_ids": ["setup", "tables", "tables", "finished", "paused"]})
        self.assertEqual(answer["unavailable_goal_ids"], ["finished", "paused", "setup"])
        self.assertEqual(answer["get_elsewhere"][0]["quantity"], 4)
        self.assertEqual([row["goal_id"] for row in answer["get_elsewhere"][0]["goals"]], ["tables"])

    async def test_goal_without_saved_materials_names_the_goal_without_public_reads(self):
        await call("save_goal", GOALS[-1])
        answer = await call(TOOL, {})
        self.assertEqual(answer["status"], "no_saved_materials")
        self.assertEqual(answer["goals_without_materials"][0]["goal"], "Decorate the bridge")
        self.assertEqual(answer["buy"], [])
        self.assertEqual(answer["shop_totals"], [])
        self.assertEqual(self.requests, [])

    async def test_whole_table_ingredient_line_is_useful_but_provisional(self):
        await call("save_goal", {"id": "pie", "title": "Bake a pie", "crafts": {"plum-pie": 1}})
        server.journal().record_bag_counts(**PLANET, counts={"crop.2": 1}, observed_at=datetime.fromisoformat(STAMP))
        answer = await call(TOOL, {})
        self.assertEqual(answer["status"], "partial")
        self.assertEqual(answer["buy"], [])
        self.assertEqual(sum(row["quantity"] for row in answer["check"]), 1)
        self.assertTrue(all(row["status"] == "check_recipe" and row["basis"] == "ingredient_line"
                            for row in answer["check"]))

    async def test_the_public_page_of_a_saved_dish_confirms_its_quantities(self):
        await call("save_goal", {"id": "pie", "title": "Bake a pie", "crafts": {"plum-pie": 3}})
        server.journal().record_bag_counts(**PLANET, counts={"crop.2": 1}, observed_at=datetime.fromisoformat(STAMP))
        self.pages = [item("recipe.3", "Plum Pie", slug="plum-pie", dish={"slots": [
            {"label": "Plum", "qty": 2, "options": [{"fits": [{"id": "crop.2", "name": "Plum"}]}]}]})]
        answer = await call(TOOL, {})
        self.assertEqual((answer["status"], answer["check"]), ("planned", []))
        self.assertEqual([(row["name"], row["quantity"]) for row in answer["get_elsewhere"]], [("Plum", 5)])

    async def test_uncounted_substitute_can_free_a_stack_without_claiming_a_shortage(self):
        fixed = item("recipe.5", "Berry dish", slug="fixed", dish={"slots": [
            {"label": "Berry", "qty": 1, "options": [{"fits": [{"id": "crop.1"}]}]}]})
        flexible = item("recipe.6", "Fruit dish", slug="flexible", dish={"slots": [
            {"label": "Fruit", "qty": 1, "options": [{"fits": [{"id": "crop.1"}, {"id": "crop.2"}]}]}]})
        await call("save_goal", {"id": "first", "title": "Flexible dish", "crafts": {"flexible": 1}})
        await call("save_goal", {"id": "second", "title": "Fixed dish", "crafts": {"fixed": 1}})
        server.journal().record_bag_counts(**PLANET, counts={"crop.1": 1}, observed_at=datetime.fromisoformat(STAMP))
        with patch.dict(TABLES, {"/recipe": [fixed, flexible]}):
            answer = await call(TOOL, {})
        self.assertEqual(answer["get_elsewhere"], [])
        self.assertEqual(answer["buy"], [])
        self.assertEqual([(row["status"], row["goals"][0]["goal_id"]) for row in answer["check"]], [("check_bag", "first")])

    async def test_hosted_tool_reads_only_the_authenticated_workspace(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)
        reader, other = (hosted.token(player, READ) for player in ("reader", "other"))

        async def goals(journal, player):
            return [{**GOALS[1], "done": False}] if player == "reader" else [{**GOALS[-1], "done": False}]

        async def counts(journal, player, uid, server):
            self.assertEqual({"uid": uid, "server": server}, PLANET)
            return [{"item_id": "forage.1", "quantity": 2, "observed_at": STAMP}] if player == "reader" else []

        with patch.object(CommunityJournal, "list", goals), \
                patch.object(CommunityJournal, "planning_roles", return_value=[PLANET]), \
                patch.object(CommunityJournal, "ingredient_counts", counts), \
                patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})):
            async with hosted.running():
                answer = (await hosted.call(reader, TOOL, {}))["structuredContent"]
                empty = (await hosted.call(other, TOOL, {}))["structuredContent"]
        self.assertEqual(answer["get_elsewhere"][0]["quantity"], 2)
        self.assertEqual(empty["status"], "no_saved_materials")
        self.assertEqual(empty["get_elsewhere"], [])
