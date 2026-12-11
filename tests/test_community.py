"""Use authenticated HTTP to exercise distinct player workspaces and optional write grants."""

import asyncio
from contextlib import asynccontextmanager
from datetime import UTC, datetime, timedelta
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from uuid import uuid4

from cryptography.hazmat.primitives.asymmetric import rsa
import httpx
import jwt
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client

from petit_mcp.community import CommunityJournal, CommunitySettings, READ, WRITE, application
from petit_mcp.share import share_to_workspace
from petit_mcp.share_auth import CollectorLogin
from petit_mcp.submitted import SubmittedCard
from test_share import FixtureVault


class HostedPlayerJourney(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.settings = CommunitySettings("https://id.example.test/", "https://id.example.test/keys",
            "https://community.example.test/mcp", os.environ.get("PETIT_TEST_DATABASE_URL", "unused"))
        self.signing = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)

    @asynccontextmanager
    async def running(self):
        async with self.app.router.lifespan_context(self.app), httpx.AsyncClient(transport=httpx.ASGITransport(app=self.app),
                base_url="https://community.example.test", headers={"Accept": "application/json, text/event-stream"}) as client:
            self.http = client
            yield

    def token(self, player, scopes):
        claims = {"iss": self.settings.issuer, "sub": player, "aud": self.settings.resource, "scope": scopes,
                  "iat": datetime.now(UTC), "jti": str(uuid4()),
                  "client_id": "test-client", "exp": datetime.now(UTC) + timedelta(minutes=5)}
        return jwt.encode(claims, self.signing, algorithm="RS256", headers={"typ": "at+jwt"})

    async def call(self, access, name, arguments=None):
        response = await self.http.post("/mcp", headers={"Authorization": "Bearer " + access},
            json={"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments or {}}})
        response.raise_for_status()
        return response.json()["result"]

    async def test_discovery_and_optional_write_consent(self):
        async with self.running():
            response = await self.http.post("/mcp", json={})
            self.assertEqual(response.status_code, 401)
            discovery = await self.http.get("/.well-known/oauth-protected-resource/mcp")
            self.assertEqual(discovery.json()["scopes_supported"], [READ, WRITE])
            result = await self.call(self.token("reader", READ), "save_goal", {"id": "garden", "title": "Plan a garden"})
            self.assertTrue(result["isError"])
            self.assertIn("planet.write", result["content"][0]["text"])
            workspace = await self.call(self.token("reader", READ), "get_workspace")
            self.assertFalse(json.loads(workspace["content"][0]["text"])["write_allowed"])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_two_accounts_reusing_one_goal_id_only_see_their_own_plan(self):
        await CommunityJournal(self.settings).prepare()
        alice, bob = (self.token(str(uuid4()), f"{READ} {WRITE}") for _ in range(2))
        async def answer(token, name, arguments=None):
            result = await self.call(token, name, arguments)
            self.assertFalse(result["isError"], result["content"])
            return json.loads(result["content"][0]["text"])
        async with self.running():
            try:
                await asyncio.gather(answer(alice, "save_goal", {"id": "garden", "title": "Plant carrots", "minutes": 5}),
                                     answer(bob, "save_goal", {"id": "garden", "title": "Place table", "minutes": 15}))
                plans = await asyncio.gather(*(answer(t, "what_should_i_do_next", {"minutes": 10}) for t in (alice, bob)))
                self.assertEqual(plans[0]["recommendations"][0]["action"], "Plant carrots")
                self.assertEqual(plans[1]["recommendations"], [])
                await answer(alice, "delete_goal", {"id": "garden"})
                self.assertEqual((await answer(alice, "list_goals"))["goals"], [])
                self.assertEqual((await answer(bob, "list_goals"))["goals"][0]["title"], "Place table")
                card = {"role": {"uid": "42", "server": "test"}, "source": "HoYoLAB Planet Card",
                        "observed_at": "2026-01-02T00:00:00Z", "facts": {"omnidex": {"collected": "8",
                            "categories": [{"type_id": 2, "collected": 4, "total": 5}]}}}
                other_workspace = (await answer(bob, "get_workspace"))["workspace_id"]
                mismatch = await self.call(alice, "share_planet_observation", {"card": card, "expected_workspace": other_workspace})
                self.assertTrue(mismatch["isError"])
                with TemporaryDirectory() as local:
                    login = CollectorLogin(Path(local) / "login.sqlite3", self.settings.resource, FixtureVault())
                    self.http.headers["Authorization"] = "Bearer " + alice
                    async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                        async with ClientSession(read, write) as session:
                            await session.initialize()
                            submitted = SubmittedCard.model_validate(card)
                            self.assertEqual(await share_to_workspace(session, login, submitted, lambda *_: False), "cancelled")
                            self.assertEqual((await answer(alice, "list_planets"))["roles"], [])
                            self.assertEqual(await share_to_workspace(session, login, submitted, lambda *_: True), "saved")
                            self.assertEqual(await share_to_workspace(session, login, submitted,
                                lambda *_: self.fail("An approved share prompted again")), "already_saved")
                self.assertEqual((await answer(bob, "list_planets"))["roles"], [])
                self.assertEqual((await answer(bob, "get_saved_planet", card["role"]))["status"], "no_saved_observation")
                self.assertEqual((await answer(alice, "get_saved_planet", card["role"]))["facts"]["omnidex"]["collected"], 8)
                suggestion = (await answer(alice, "what_should_i_do_next"))["recommendations"][0]
                self.assertEqual(suggestion["source"], "player-shared collector reading")
                self.assertIn("plants", suggestion["action"])
                self.assertEqual((await answer(bob, "remove_shared_planet", card["role"]))["removed_observations"], 0)
                second = {**card, "facts": {"profile": {"level": 9}}}
                self.assertEqual((await answer(bob, "share_planet_observation", {"card": second}))["status"], "saved")
                self.assertEqual((await answer(alice, "remove_shared_planet", card["role"]))["removed_observations"], 1)
                self.assertEqual((await answer(bob, "get_saved_planet", card["role"]))["facts"], second["facts"])
                self.assertEqual((await answer(bob, "remove_shared_planet", card["role"]))["removed_observations"], 1)
            finally:
                await asyncio.gather(*(answer(t, "delete_goal", {"id": "garden"}) for t in (alice, bob)))
