"""Exercise the private ingress contract through the actual Streamable HTTP ASGI app."""

from datetime import UTC, datetime, timedelta
from types import SimpleNamespace
import unittest

from cryptography.hazmat.primitives.asymmetric import rsa
import httpx
import jwt

from petit_mcp.remote import Settings, application


class PrivateOriginTests(unittest.IsolatedAsyncioTestCase):
    async def test_only_admitted_player_can_initialize_mcp(self):
        settings = Settings("fixture-team", "fixture-app", "player@example.test", "https://planet.example.test/mcp")
        signing = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=signing.public_key()))
        app = application(settings, keys)
        payload = {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                   "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "fixture", "version": "1"}}}
        async with app.app.router.lifespan_context(app.app), httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="https://planet.example.test") as client:
            for email, expected in [(None, 401), ("other@example.test", 403), (settings.email, 200)]:
                headers = {"Accept": "application/json, text/event-stream"}
                if email:
                    claims = {"iss": settings.issuer, "sub": "fixture", "aud": settings.audience,
                              "exp": datetime.now(UTC) + timedelta(minutes=5), "email": email}
                    headers["Cf-Access-Jwt-Assertion"] = jwt.encode(claims, signing, algorithm="RS256")
                response = await client.post("/mcp", headers=headers, json=payload)
                self.assertEqual(response.status_code, expected)
                if expected == 200:
                    self.assertEqual(response.json()["result"]["serverInfo"]["name"], "Petit Planet")
