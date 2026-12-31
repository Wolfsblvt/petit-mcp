"""Exercise the saved-bag gift answer over a real local MCP stdio connection."""

import json
import os
import sys
from tempfile import TemporaryDirectory
import unittest

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


class NeighborGiftStdioTests(unittest.IsolatedAsyncioTestCase):
    async def answer(self, price_status="ok", keep_in_bag=None):
        child = r'''
import os
from petit_mcp import catalogue, server
from petit_mcp.stdio import main

neighbor = {
    "id": "neighbor.medowlyn", "kind": "neighbor", "slug": "medowlyn",
    "name": {"eng": "Medowlyn"},
    "lovedGifts": [{"id": "forage.1"}, {"id": "forage.2"}],
    "likedGifts": [{"id": "forage.3"}], "dislikedGifts": [],
}
items = [
    {"id": "forage.1", "kind": "forage", "name": {"eng": "Wildgrass"}, "sellPrice": 1},
    {"id": "forage.2", "kind": "forage", "name": {"eng": "Sleepymoon Nightgown"}, "sellPrice": 100},
    {"id": "forage.3", "kind": "forage", "name": {"eng": "Fluffy Clouds Plush"}, "sellPrice": 84},
]

async def detail(kind, slug, language):
    return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": neighbor}

async def describe_items(refs, language, **kwargs):
    return {row["id"]: {"id": row["id"], "name": items[int(row["id"].split(".")[1]) - 1]["name"]["eng"]}
            for row in refs}

async def fetch(path, **params):
    if path == "/forage":
        if os.environ.get("PETIT_TEST_PRICE_STATUS") == "ok":
            return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": items}
        return {"status": os.environ.get("PETIT_TEST_PRICE_STATUS", "source_unavailable"), "source": "fixture"}
    if path in ("/furniture", "/clothing", "/recipe", "/item", "/crop", "/critter"):
        return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z", "data": []}
    raise AssertionError(path)

catalogue.detail = detail
catalogue.describe_items = describe_items
catalogue.fetch = fetch
main([])
'''
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-c", child], env={
                "PETIT_STATE_DIR": state,
                "PETIT_TEST_PRICE_STATUS": price_status,
            })
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                at = "2026-03-01T10:00:00Z"
                recorded = await client.call_tool("record_bag_counts", {
                    "uid": "42", "server": "garden",
                    "counts": {"forage.1": 2, "forage.2": 5, "forage.3": 3},
                    "observed_at": at,
                })
                self.assertFalse(recorded.isError, recorded.content)
                gift = await client.call_tool("record_neighbor_visit", {
                    "uid": "42", "server": "garden", "name": "Medowlyn",
                    "gift": "forage.2", "visited_at": "2026-02-28T10:00:00Z",
                })
                self.assertFalse(gift.isError, gift.content)
                arguments = {"uid": "42", "server": "garden", "slug": "medowlyn", "language": "eng"}
                if keep_in_bag:
                    arguments["keep_in_bag"] = keep_in_bag
                result = await client.call_tool("plan_neighbor_gift_from_journal", arguments)
                self.assertFalse(result.isError, result.content)
                self.assertEqual(result.structuredContent, json.loads(result.content[0].text))
                return result.structuredContent

    async def test_original_medowlyn_bag_answers_the_affordable_gift_question_over_stdio(self):
        answer = await self.answer()

        self.assertEqual(answer["suggestion"]["id"], "forage.2")
        affordable = answer["gift_options"]["affordable_first"]
        self.assertEqual((affordable["id"], affordable["reaction"], affordable["normal_sale_value_forgone"],
                          affordable["remaining_after_substitution"]), ("forage.1", "loved", 1, 1))

        reserved = await self.answer(keep_in_bag={"forage.1": 2})
        self.assertEqual(reserved["suggestion"]["id"], "forage.2")
        affordable = reserved["gift_options"]["affordable_first"]
        self.assertEqual((affordable["id"], affordable["reaction"], affordable["normal_sale_value_forgone"],
                          affordable["remaining_after_substitution"]), ("forage.3", "liked", 84, 2))
        self.assertNotIn("forage.1", [row["id"] for row in reserved["recorded_choices"]])

    async def test_unavailable_price_listing_keeps_the_normal_gift_answer(self):
        answer = await self.answer(price_status="source_unavailable")

        self.assertEqual(answer["suggestion"]["id"], "forage.2")
        self.assertNotIn("affordable_first", answer.get("gift_options", {}))
