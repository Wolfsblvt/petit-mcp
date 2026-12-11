"""Exercise browser capture, private storage and disappearance of source fields."""

import asyncio
import json
from pathlib import Path
import tempfile
import unittest

from petit_mcp.connect import collect
from petit_mcp.market import API_HOST, API_PREFIX, MARKET_PAGE, observation, response_kind


class MarketTests(unittest.TestCase):
    def test_missing_and_explicitly_empty_are_distinct(self):
        record = observation("shop", {"retcode": 0, "data": {"goods": []}})
        self.assertEqual(record["facts"]["goods"], [])
        self.assertIsNone(record["facts"]["crops"])
        self.assertIsNone(observation("shop", {"retcode": -100}))
        self.assertIsNone(observation("shop", {"retcode": 0, "data": {}}))

    def test_exact_origins(self):
        self.assertIsNone(response_kind(f"https://other.example/{API_HOST}{API_PREFIX}/shop/home"))
        self.assertIsNone(response_kind(f"https://{API_HOST}{API_PREFIX}/market/publish"))


async def browser_specimen():
    """The owner entry point's browser/storage path with a synthetic first-party response."""
    api = f"https://{API_HOST}{API_PREFIX}/shop/home"

    async def fixture(page):
        html = f"<script>fetch('{api}')</script>"
        await page.route(MARKET_PAGE, lambda route: route.fulfill(body=html, content_type="text/html"))
        data = {"retcode": 0, "data": {"crops": [{"item_id": 41, "name": "Test crop", "price": 13}], "visit_code": {"code": "private-fixture"}}}
        await page.route(api, lambda route: route.fulfill(json=data, headers={"access-control-allow-origin": "*"}))

    with tempfile.TemporaryDirectory() as root:
        path = Path(root)
        assert await collect(path, "msedge", True, fixture=fixture)
        content = (path / "shop.json").read_text(encoding="utf-8")
        assert "private-fixture" not in content
        assert json.loads(content)["facts"]["crops"][0]["unit_price"] == 13


if __name__ == "__main__":
    asyncio.run(browser_specimen())
