"""Exercise browser capture, private storage and disappearance of source fields."""

import asyncio
import json
from pathlib import Path
import tempfile
import unittest
import sys

from petit_mcp.connect import collect
from petit_mcp.card import CARD_PAGE
from petit_mcp.journal import Journal
from petit_mcp.market import API_HOST, API_PREFIX, MARKET_PAGE, observation, response_kind
from petit_mcp import price_history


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
    channel = "msedge" if sys.platform == "win32" else "chrome"

    async def fixture(page):
        html = f"<script>fetch('{api}')</script>"
        await page.route(MARKET_PAGE, lambda route: route.fulfill(body=html, content_type="text/html"))
        data = {"retcode": 0, "data": {"crops": [{"item_id": 41, "name": "Test crop", "price": 13}], "visit_code": {"code": "private-fixture"}}}
        await page.route(api, lambda route: route.fulfill(json=data, headers={"access-control-allow-origin": "*"}))

    with tempfile.TemporaryDirectory() as root:
        path = Path(root)
        (path / "shop.json").write_text(json.dumps({"observed_at": "2026-01-01T00:00:00Z", "source": "Starmigo",
            "kind": "shop", "facts": {"crops": [{"id": 41, "name": "Test crop", "unit_price": 7}]}}))
        assert await collect(path, channel, True, fixture=fixture)
        content = (path / "shop.json").read_text(encoding="utf-8")
        assert "private-fixture" not in content
        assert json.loads(content)["facts"]["crops"][0]["unit_price"] == 13
        with Journal(path / "companion.sqlite3").open() as db:
            points = price_history.crop_timeline(price_history.combine(price_history.saved(db)), "41")["timeline"]
            assert [point["unit_bid"] for point in points] == [7, 13]

    async def card_fixture(page):
        prefix = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/"
        bodies = {"role/basicInfo": {"main_land_name": "Test garden", "level": 7},
                  "index": {"codex": {"total_progress": {"cur": 10, "total": 40}}},
                  "npc/basic": {"nap_list": [{"name": "Fixture neighbor"}]}}
        urls = {prefix + endpoint + "?uid=42&region=fixture": body for endpoint, body in bodies.items()}
        async def reply(route):
            await route.fulfill(json={"retcode": 0, "data": urls[route.request.url]},
                                headers={"access-control-allow-origin": "*"})
        await page.route(prefix + "**", reply)
        html = "<script>" + ";".join("fetch(" + json.dumps(url) + ")" for url in urls) + "</script>"
        await page.route(CARD_PAGE, lambda route: route.fulfill(body=html, content_type="text/html"))

    with tempfile.TemporaryDirectory() as root:
        path = Path(root)
        assert await collect(path, channel, True, page_url=CARD_PAGE, fixture=card_fixture)
        saved = Journal(path / "companion.sqlite3").latest("42", "fixture")
        assert saved["facts"]["profile"]["level"] == 7
        assert saved["facts"]["omnidex"]["collected"] == 10
        assert saved["facts"]["neighbors"]["returned_count"] == 1


if __name__ == "__main__":
    asyncio.run(browser_specimen())
