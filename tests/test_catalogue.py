"""Verify that cached reference data and provider backoff survive repeated agent calls."""

import asyncio
import unittest
from unittest.mock import patch

import httpx

from petit_mcp import catalogue


class CatalogueTraffic(unittest.IsolatedAsyncioTestCase):
    async def test_simultaneous_readers_share_only_the_same_public_query(self):
        requests = []
        started = asyncio.Event()
        both_languages = asyncio.Event()
        release = asyncio.Event()

        async def respond(request):
            language = request.url.params["langs"]
            requests.append(language)
            started.set()
            if len(set(requests)) == 2:
                both_languages.set()
            await release.wait()
            return httpx.Response(200, json={"language": language}, headers={"Cache-Control": "no-store"})

        real_client = httpx.AsyncClient
        transport = httpx.MockTransport(respond)
        with patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kw: real_client(transport=transport, **kw)):
            path = "/recipe/concurrent-example"
            first = asyncio.create_task(catalogue.fetch(path, langs="eng"))
            await asyncio.wait_for(started.wait(), 2)
            others = [asyncio.create_task(catalogue.fetch(path, langs=lang)) for lang in ("eng", "eng", "deu")]
            await asyncio.wait_for(both_languages.wait(), 2)
            first.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await first
            release.set()
            english, duplicate, german = await asyncio.gather(*others)
            self.assertCountEqual(requests, ["eng", "deu"])
            self.assertEqual(english.pop("data"), duplicate["data"])
            self.assertEqual(german["data"]["language"], "deu")
            await catalogue.fetch(path, langs="eng")
            self.assertCountEqual(requests, ["eng", "eng", "deu"])

    async def test_reported_item_uses_are_paged_by_relation_and_local_ids_stay_local(self):
        def result(*_, **params):
            self.assertEqual(params, {"langs": "eng"})
            return {"status": "ok", "source": "fixture", "data": [
                {"relation": "lovedBy", "entities": [{"id": "neighbor.12", "name": {"eng": "Medowlyn"}}]},
                {"relation": "usedIn", "entities": [{"id": f"recipe.{i}", "slug": f"dish-{i}"} for i in range(3)]}]}
        with patch.object(catalogue, "fetch", side_effect=result) as lookup:
            with self.assertRaises(ValueError):
                await catalogue.item_uses("local.bag-note", "eng", None, 2, 0)
            lookup.assert_not_awaited()
            page = await catalogue.item_uses("forage.50000", "eng", None, 2, 0)
            lookup.assert_awaited_once_with("/forage/forage.50000/backlinks", langs="eng")
            gifts, recipes = page["uses"]
            self.assertEqual(gifts["entries"][0]["name"], "Medowlyn")
            self.assertEqual(recipes["next_offset"], 2)
            end = await catalogue.item_uses("forage.50000", "eng", "usedIn", 2, 2)
            self.assertEqual(len(end["uses"]), 1)
            self.assertEqual(end["uses"][0]["entries"][0]["slug"], "dish-2")
            self.assertIsNone(end["uses"][0]["next_offset"])

    async def test_source_max_age_and_endpoint_retry_after(self):
        calls = []

        def respond(request):
            calls.append(request)
            if request.url.path.endswith("/search"):
                return httpx.Response(429, headers={"Retry-After": "15"})
            return httpx.Response(200, json={"id": "test"}, headers={"Cache-Control": "public, max-age=60", "Age": "50"})

        real_client = httpx.AsyncClient
        transport = httpx.MockTransport(respond)
        with patch.object(catalogue, "_responses", catalogue.OrderedDict()), patch.object(catalogue, "_retry_at", {}), \
                patch.object(catalogue, "monotonic", return_value=100) as clock, \
                patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kw: real_client(transport=transport, **kw)):
            first = await catalogue.fetch("/recipe/test", langs="eng")
            first.pop("data")
            cached = await catalogue.fetch("/recipe/test", langs="eng")
            self.assertEqual((cached["data"]["id"], cached["retrieval"]), ("test", "cached"))
            await catalogue.fetch("/search", q="first")
            clock.return_value = 110
            limited = await catalogue.fetch("/search", q="second")
            self.assertEqual(limited["retry_after"], "5")
            await catalogue.fetch("/recipe/test", langs="eng")
            self.assertEqual(len(calls), 3)
            clock.return_value = 116
            await catalogue.fetch("/search", q="second")
            self.assertEqual(len(calls), 4)
