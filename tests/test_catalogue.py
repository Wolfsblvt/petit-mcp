"""Verify that cached reference data and provider backoff survive repeated agent calls."""

import unittest
from unittest.mock import patch

import httpx

from petit_mcp import catalogue


class CatalogueTraffic(unittest.IsolatedAsyncioTestCase):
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
