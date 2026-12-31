"""Synthetic plant names and a shared parent in two successive crosses."""

from tempfile import TemporaryDirectory
import unittest
from unittest.mock import call, patch

from petit_mcp import server

ROLE = {"uid": "42", "server": "one"}
STAMP = "2026-03-01T10:00:00Z"
TOOL = "plan_flower_breeding"


def flower(number, name, german, seed=False):
    row = {"colour": [{"ref": f"forage.{number}", "name": {"eng": name, "deu": german}}],
           "obtained": {"eng": "Seeds" if seed else "Breeding only"}}
    if seed:
        row["seed"] = [{"name": {"eng": name + " Seeds"}}]
    return row


def pair(result, a, b):
    return {field: [{"ref": f"forage.{key}"}] for field, key in zip(("result", "parentA", "parentB"), (result, a, b))}


FLOWERS = {"sections": [
    {"id": "pairs", "rows": [pair(3, 1, 1), pair(4, 3, 2), pair(5, 3, 4), pair(5, 4, 4),
                                 pair(56214, 52061, 50217)]},
    {"id": "colours", "rows": [
        flower(1, "White Lily", "Weiße Lilie", True), flower(2, "Purple Lily", "Lila Lilie", True),
        flower(3, "Coral Lily", "Korallenlilie"), flower(4, "Pink Lily", "Rosa Lilie"),
        flower(5, "Velvet Lily", "Samtblume"), flower(6, "Purple Rose", "Lila Rose", True),
        flower(52061, "Yellow Bellflower", "Gelbe Glockenblume", True),
        flower(50217, "Teal Bellflower", "Türkise Glockenblume", True),
        flower(56214, "Sky Blue Bellflower", "Himmelblaue Glockenblume"),
        flower(50205, "Blue Mooncycle Rose", "Blaue Edelrose", True)]}]}
SHOPS = {"sections": [{"id": "glenn-flower-tree-seeds", "rows": [
    {"item": [{"name": {"eng": "Purple Lily Seeds"}}], "price": 2, "currency": {"eng": "Dough"}}]}]}


async def fetch(path, **params):
    return {"status": "ok", "data": {"/datasets/flower-breeding": FLOWERS, "/datasets/shops": SHOPS}[path]}


class FlowerBreeding(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.source = self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=fetch))

    async def plan(self, **args):
        _, result = await server.mcp.call_tool(TOOL, args)
        return result

    async def test_purple_choices_are_seeds_and_the_query_stays_local(self):
        tool = next(t for t in await server.mcp.list_tools() if t.name == TOOL)
        self.assertIn("How do I start breeding flowers?", tool.description)
        self.assertIn("bed steps even when counts are unknown", tool.description)
        self.assertTrue(tool.annotations.readOnlyHint)
        result = await self.plan(target="purple")
        self.assertIn("leave an empty space beside them", result["planting_guidance"])
        self.assertIn("water both flowers each day", result["planting_guidance"])
        self.assertIn("chance, not a schedule", result["planting_guidance"])
        self.assertIn("https://gamewith.jp/petitplanet/582799", result["planting_guidance"])
        self.assertIn("https://wiki.biligame.com/xbgd/%E6%9D%82%E4%BA%A4", result["planting_guidance"])
        self.assertEqual(result["status"], "choose_flower")
        lily, rose = (p["steps"][0] for p in result["plans"])
        self.assertEqual((lily["name"], rose["name"]), ("Purple Lily", "Purple Rose"))
        self.assertEqual(lily["offers"][0]["price"], 2)
        self.assertEqual(rose["offers"], [])
        self.assertIn("no pair that breeds it", rose["origin"])
        self.assertIn("unknown", rose["seed_source"])
        self.assertNotIn("seed_source", lily)
        self.assertNotIn("parents", lily)
        self.assertNotIn("short_by", lily)
        self.assertEqual(self.source.await_args_list, [call("/datasets/flower-breeding", langs="eng"),
                                                       call("/datasets/shops", langs="eng")])

    async def test_beginner_bed_guidance_is_useful_without_counted_flowers(self):
        result = await self.plan()
        self.assertEqual(result["status"], "no_confirmed_pairs")
        self.assertIn("planting_guidance", result)
        self.assertIn("same species next to each other", result["planting_guidance"])

    async def test_blue_flower_queries_keep_each_species_and_id(self):
        results = [await self.plan(target=target, language="deu")
                   for target in ("blue", "blue flower", "blue flowers", "blau", "blaue", "blaue Blume", "blaue Blumen")]
        expected = {"forage.56214": "Himmelblaue Glockenblume", "forage.50205": "Blaue Edelrose"}
        for result in results:
            self.assertEqual(result["status"], "choose_flower")
            self.assertEqual({plan["target"]: plan["steps"][-1]["name"] for plan in result["plans"]}, expected)

    async def test_shared_parent_order_unknown_and_zero(self):
        server.record_bag_counts(**ROLE, counts={"forage.1": 0, "forage.2": 1})
        result = await self.plan(target="Samtblume", language="deu")
        steps = result["plans"][0]["steps"]
        self.assertEqual([s["id"] for s in steps], ["forage.1", "forage.3", "forage.2", "forage.4", "forage.5"])
        white, coral, purple, pink, velvet = steps
        self.assertEqual((white["needed"], white["short_by"], white["action"]), (2, 2, "buy_seeds"))
        self.assertEqual(coral["parents"], ["forage.1", "forage.1"])
        self.assertEqual(coral["check"], "uncounted")
        self.assertNotIn("short_by", coral)
        self.assertEqual((purple["name"], purple["action"]), ("Lila Lilie", "use_counted"))
        self.assertEqual(pink["parents"], ["forage.3", "forage.2"])
        self.assertEqual(velvet["other_pairs"], [["Rosa Lilie", "Rosa Lilie"]])
        self.assertIn("several tries", result["note"])
        self.assertEqual(self.source.await_args_list, [call("/datasets/flower-breeding", langs="deu,eng"),
                                                       call("/datasets/shops", langs="deu,eng")])

    async def test_bag_only_uses_available_pairs_and_preserves_reservations(self):
        await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 2, "forage.2": 1},
                                                         "observed_at": STAMP})
        first = await self.plan()
        self.assertEqual(first["can_breed"][0]["result"]["name"], "Coral Lily")
        self.assertEqual(first["parents"][0]["counted_at"][:10], STAMP[:10])
        await server.mcp.call_tool("save_goal", {"id": "garden", "title": "Garden", "setup": {
            "planet": ROLE, "requirements": [{"name": "White Lily", "item_id": "forage.1", "quantity": 1}]}})
        self.assertEqual((await self.plan())["can_breed"], [])
        step = (await self.plan(target="Coral Lily"))["plans"][0]["steps"][0]
        self.assertEqual((step["quantity"], step["reserved"], step["short_by"]), (2, 1, 1))
        server.finish_goal("garden")
        self.assertEqual((await self.plan())["can_breed"], first["can_breed"])
        server.record_bag_counts(**ROLE, counts={"forage.3": 1})
        ready = await self.plan()
        self.assertEqual([row["result"]["name"] for row in ready["can_breed"]], ["Pink Lily"])
        self.assertEqual((await self.plan(target="Pink Lily"))["plans"][0]["steps"][0]["action"], "use_counted")

    async def test_with_two_planets_ask_before_using_either(self):
        server.record_bag_counts(**ROLE, counts={"forage.1": 2})
        server.record_bag_counts(uid="43", server="one", counts={"forage.1": 0})
        self.assertEqual((await self.plan())["status"], "choose_planet")
        self.source.assert_not_awaited()
        self.assertEqual((await self.plan(planet=ROLE))["status"], "ok")

    async def test_an_open_recipe_holds_its_flower_without_disclosing_the_goal(self):
        server.record_bag_counts(**ROLE, counts={"forage.1": 2})
        server.save_goal("wreath", "A gift", crafts={"spring-wreath": 1})
        recipe = {"id": "recipe.9", "kind": "recipe", "slug": "spring-wreath",
                  "materials": [{"item": {"id": "forage.1"}, "qty": 1}]}
        self.source.side_effect = lambda path, **params: {
            "status": "ok", "data": {"/datasets/flower-breeding": FLOWERS, "/recipe": [recipe]}.get(path, [])}
        result = await self.plan()
        self.assertEqual(result["status"], "no_confirmed_pairs")
        self.assertTrue(all(c.kwargs == {"langs": "eng"} and "wreath" not in c.args[0]
                            for c in self.source.await_args_list))

    async def test_a_ready_alternative_skips_the_longer_route(self):
        server.record_bag_counts(**ROLE, counts={"forage.4": 2})
        steps = (await self.plan(target="Velvet Lily"))["plans"][0]["steps"]
        self.assertEqual([s["id"] for s in steps], ["forage.4", "forage.5"])
        self.assertEqual(steps[0]["needed"], 2)
        self.assertEqual(steps[1]["parents"], ["forage.4", "forage.4"])
        self.source.assert_awaited_once_with("/datasets/flower-breeding", langs="eng")

    async def test_unavailable_shop_keeps_the_seed_and_bad_guide_stops(self):
        self.source.side_effect = [{"status": "ok", "data": FLOWERS}, {"status": "unavailable"},
                                   {"status": "ok", "data": {"sections": []}}]
        result = await self.plan(target="Purple Lily")
        self.assertEqual(result["shops"]["status"], "unavailable")
        self.assertEqual(result["plans"][0]["steps"][0]["seed"], "Purple Lily Seeds")
        self.assertEqual((await self.plan())["status"], "source_schema_changed")
