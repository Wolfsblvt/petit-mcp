"""One synthetic salon table for both MCP servers and the phone."""

import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import call, patch

from petit_mcp import server
from test_flower_breeding import ROLE, STAMP

TOOL = "plan_hair_dye"
TABLE = json.loads((Path(__file__).parents[1] / "products/ios/Tests/PlanetCoreTests/Fixtures/sample-hair-dye.json").read_text())
SOURCE = {"status": "ok", "data": TABLE}
SAID = [{"name": "white lilies", "quantity": 40}, {"name": "red roses", "quantity": 30}]


class HairDye(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.source = self.enterContext(patch("petit_mcp.catalogue.fetch", return_value=SOURCE))

    async def plan(self, **args):
        _, result = await server.mcp.call_tool(TOOL, args)
        return result

    async def test_lavender_is_a_family_with_multiple_pairs_and_no_assumed_stock(self):
        tool = next(t for t in await server.mcp.list_tools() if t.name == TOOL)
        self.assertTrue(tool.annotations.readOnlyHint)
        self.assertIn("lavender", tool.description)
        answer = await self.plan(target="lavender")
        self.assertEqual(answer["interpreted_family"], "Purple")
        self.assertEqual([p["pair"] for p in answer["pairs"]], [["Red", "Blue"], ["Pink", "Blue"]])
        self.assertIn("random", answer["rule"])
        self.assertIn("Spellbubbles", answer["rule"])
        self.assertIn("plan_flower_breeding", answer["grow"])
        self.assertEqual(answer["per_matching_color"], {"Common": 30, "Uncommon": 3, "Rare": 2, "Stellar": 1})
        for side in answer["flowers_by_color"].values():
            self.assertEqual(side["checked"], [])
            self.assertEqual(side["other_flowers"], "unknown")
        self.assertEqual(answer["flowers_by_color"]["Red"]["uncounted_examples"]["Common"], "Red Sunflower")
        self.source.assert_awaited_once_with("/datasets/hair-dye", langs="eng")

    async def test_red_roses_need_a_name_and_the_spoken_counts_are_ephemeral(self):
        answer = await self.plan(said_counts=SAID)
        pair, = answer["pairs"]
        self.assertEqual((pair["family"], pair["status"]), ("Pink", "if_confirmed"))
        self.assertEqual(answer["checks"][0]["if_color"], "Red")
        self.assertEqual(answer["flowers_by_color"]["White"]["checked"][0]["said_now"], 40)
        self.assertNotIn("use", pair)
        self.assertEqual((await self.plan())["status"], "need_counts")
        self.assertEqual(self.source.await_args_list, [call("/datasets/hair-dye", langs="eng")] * 2)

    async def test_dated_bag_zero_and_spoken_override(self):
        await server.mcp.call_tool("record_bag_counts", {**ROLE, "counts": {"forage.1": 40, "forage.2": 0},
                                                         "observed_at": STAMP})
        spoken = await self.plan(said_counts=[SAID[0], {"name": "Red Sunflower", "quantity": 30}])
        self.assertEqual(spoken["pairs"][0]["use"], ["30 × White Lily", "30 × Red Sunflower"])
        saved = await self.plan(language="deu", target="Rosatöne")
        pair, = saved["pairs"]
        self.assertEqual(pair["pair"], ["Weiß", "Rot"])
        white, red = [saved["flowers_by_color"][color]["checked"][0] for color in pair["pair"]]
        self.assertEqual((white["name"], red["name"]), ("Weiße Lilie", "Rote Sonnenblume"))
        self.assertEqual((white["short_by"], red["short_by"]), (0, 30))
        self.assertEqual(red["counted_at"][:10], STAMP[:10])
        self.assertEqual(self.source.await_args_list, [call("/datasets/hair-dye", langs="eng"),
                                                       call("/datasets/hair-dye", langs="deu,eng")])

    async def test_two_colors_do_not_spend_one_stack_twice_or_assume_mixing(self):
        twin = {"name": "Twin Bell", "quantity": 4}
        answer = await self.plan(said_counts=[twin])
        self.assertEqual(answer["pairs"][0]["status"], "check_second_flower_type")
        mixed = await self.plan(said_counts=[twin, {"name": "Ruby Bell", "quantity": 3}])
        self.assertEqual(mixed["pairs"][0]["status"], "check_mixed_rarities")
        self.assertNotIn("use", mixed["pairs"][0])
        conflict = await self.plan(said_counts=[twin, {"name": "forage.5", "quantity": 1}])
        self.assertEqual(conflict["status"], "need_counts")
        self.assertTrue(conflict["checks"])

    async def test_changed_source_and_unknown_shade(self):
        self.assertEqual((await self.plan(target="fictional"))["status"], "choose_family")
        self.source.return_value = {"status": "ok", "data": {"sections": []}}
        self.assertEqual((await self.plan(target="lavender"))["status"], "source_schema_changed")
