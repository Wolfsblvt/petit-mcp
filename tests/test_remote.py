"""Exercise the private ingress contract through the actual Streamable HTTP ASGI app."""

import base64
from datetime import UTC, datetime, timedelta
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from uuid import uuid4

from cryptography.hazmat.primitives.asymmetric import rsa
import httpx
import jwt
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client

from petit_mcp.remote import Settings, application
from petit_mcp.journal import Journal
from petit_mcp.transfer import export_player, ingest_readings


class PrivateOriginTests(unittest.IsolatedAsyncioTestCase):
    async def check_attached_memory(self, session, tools, role):
        tool = tools["remember_journal_attachment"]
        self.assertEqual(tool.meta["openai/fileParams"], ["picture"])
        resource, = (await session.read_resource(tool.meta["ui"]["resourceUri"])).contents
        self.assertIn('id="kept-page"', resource.text)
        schema = tool.inputSchema
        picture = schema["$defs"][schema["properties"]["picture"]["$ref"].split("/")[-1]]
        self.assertEqual(set(picture["properties"]), {"file_name", "mime_type", "download_url", "file_id"})
        self.assertEqual(set(picture["required"]), {"download_url", "file_id"})
        self.assertTrue(all(field["type"] == "string" for field in picture["properties"].values()))
        png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        key = {"planet": role, "entry_id": str(uuid4())}
        file = {"file_id": "file-fixture", "download_url": "https://files.oaiusercontent.com/bench?test=temporary"}
        page = {**key, "picture": file, "player_text": "The trees frame the sunset."}
        with patch("petit_mcp.attachments.HTTPSConnection") as https:
            bad = {**file, "download_url": "https://example.test/bench"}
            self.assertTrue((await session.call_tool(tool.name, {**page, "picture": bad})).isError)
            https.assert_not_called()
            connection = https.return_value
            response = connection.getresponse.return_value.__enter__.return_value
            response.status = 302
            failure = await session.call_tool(tool.name, page)
            self.assertTrue(failure.isError)
            self.assertNotIn("test=temporary", str(failure))
            connection.request.assert_called_once_with("GET", "/bench?test=temporary")
            empty = await session.call_tool("search_journal_pages", key)
            self.assertEqual(empty.structuredContent["pages"], [])
            response.status = 200
            response.length = 0
            response.read.return_value = base64.b64decode(png)
            saved = await session.call_tool(tool.name, page)
            self.assertFalse(saved.isError, saved.content)
            self.assertTrue(saved.structuredContent["image_saved"])
            self.assertTrue(saved.structuredContent["undo_id"])
            self.assertEqual(saved.structuredContent["player_text"], page["player_text"])
            self.assertEqual(saved.structuredContent["storage"], "single_player_journal")
            self.assertNotIn("test=temporary", str(saved))
            retry = await session.call_tool(tool.name, page)
            self.assertEqual(retry.structuredContent["status"], "already_saved")
            self.assertIsNone(retry.structuredContent["undo_id"])
            self.assertEqual(retry.structuredContent["storage"], "single_player_journal")
            undone_key = {**key, "entry_id": str(uuid4())}
            undone_page = {**page, **undone_key}
            fresh = (await session.call_tool(tool.name, undone_page)).structuredContent
            undo = {**undone_key, "undo_id": fresh["undo_id"], "expected_saved_at": fresh["recorded_at"]}
            self.assertEqual((await session.call_tool("undo_journal_save", undo)).structuredContent["status"], "removed")
            https.reset_mock()
            replay = await session.call_tool(tool.name, undone_page)
            self.assertEqual(replay.structuredContent["status"], "taken_back")
            https.assert_not_called()
            self.assertTrue((await session.call_tool("open_journal_picture", undone_key)).isError)
            private_key = {**key, "entry_id": str(uuid4())}
            private_page = {**page, **private_key}
            kept = (await session.call_tool(tool.name, private_page)).structuredContent
            withdrawn = await session.call_tool("keep_journal_page_private", {**private_key,
                "expected_saved_at": kept["recorded_at"], "expected_storage": kept["storage"]})
            self.assertEqual(withdrawn.structuredContent["status"], "private")
            https.reset_mock()
            replay = await session.call_tool(tool.name, private_page)
            self.assertEqual(replay.structuredContent["status"], "private")
            self.assertNotIn(page["player_text"], str(replay))
            https.assert_not_called()
            self.assertTrue((await session.call_tool("open_journal_picture", private_key)).isError)
        original = await session.call_tool("open_journal_picture", key)
        self.assertEqual(original.content[0].data, png)
        return key, png

    async def test_admitted_player_can_return_to_a_dated_plan_over_http(self):
        settings = Settings("fixture-team", "fixture-app", "player@example.test", "https://planet.example.test/mcp")
        signing = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=signing.public_key()))
        app = application(settings, keys)
        def admitted_header(email, **overrides):
            claims = {"iss": settings.issuer, "sub": "fixture", "aud": settings.audience,
                      "exp": datetime.now(UTC) + timedelta(minutes=5), "email": email}
            claims.update(overrides)
            return {"Cf-Access-Jwt-Assertion": jwt.encode(claims, signing, algorithm="RS256")}

        payload = {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                   "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "fixture", "version": "1"}}}
        async with app.app.router.lifespan_context(app.app), httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="https://planet.example.test") as client:
            for email, expected in [(None, 401), ("other@example.test", 403), (settings.email, 200)]:
                headers = {"Accept": "application/json, text/event-stream"}
                if email:
                    headers.update(admitted_header(email))
                response = await client.post("/mcp", headers=headers, json=payload)
                self.assertEqual(response.status_code, expected)
                if expected == 200:
                    self.assertEqual(response.json()["result"]["serverInfo"]["name"], "Petit Planet")

            for name, changes in (("issuer", {"iss": "https://other.example.test"}),
                                  ("audience", {"aud": "another-app"}),
                                  ("expiry", {"exp": datetime.now(UTC) - timedelta(minutes=1)})):
                with self.subTest(claim=name):
                    headers = {"Accept": "application/json, text/event-stream", **admitted_header(settings.email, **changes)}
                    response = await client.post("/mcp", headers=headers, json=payload)
                    self.assertEqual(response.status_code, 401)
                    self.assertEqual(response.json()["error"], "authentication_required")

            assertion, = admitted_header(settings.email).items()
            for name, extra, expected in (("duplicate assertion", [assertion], 401),
                                          ("foreign host", [("Host", "elsewhere.example.test")], 421),
                                          ("foreign origin", [("Origin", "https://elsewhere.example.test")], 403),
                                          ("configured origin", [("Origin", "https://planet.example.test")], 200)):
                with self.subTest(request=name):
                    headers = [("Accept", "application/json, text/event-stream"), assertion, *extra]
                    response = await client.post("/mcp", headers=headers, json=payload)
                    self.assertEqual(response.status_code, expected)

            with TemporaryDirectory() as state, TemporaryDirectory() as collector, patch.dict(
                    os.environ, {"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""}):
                role = {"uid": "42", "server": "fixture"}
                observed = "2026-03-01T10:00:00+00:00"
                Journal(Path(collector) / "companion.sqlite3").remember({"role": role, "source": "HoYoLAB Planet Card",
                    "observed_at": observed, "facts": {"omnidex": {"categories": [{"type_id": 2, "collected": 14, "total": 16}]},
                                                      "neighbors": {"entries": [{"name": "Vale"}]}}})
                client.headers.update(admitted_header(settings.email))
                async with streamable_http_client(settings.public_url, http_client=client) as (read, write, _), ClientSession(read, write) as session:
                    await session.initialize()
                    tools = {tool.name: tool for tool in (await session.list_tools()).tools}
                    memory, picture_bytes = await self.check_attached_memory(session, tools, role)
                    self.assertIn("Refresh now", tools["refresh_player_data"].description)
                    self.assertEqual(tools["what_should_i_do_next"].title, "Plan my next play session")
                    resources = {str(item.uri): item for item in (await session.list_resources()).resources}
                    for name in ("what_should_i_do_next", "get_returning_player_brief", "plan_snowfall_keepsake",
                                 "plan_seed_shopping", "get_web_check_in", "plan_dish_discoveries", "find_dishes_from_my_bag",
                                 "show_neighbor_gift_comparison"):
                        view_uri = tools[name].meta["ui"]["resourceUri"]
                        self.assertEqual(resources[view_uri].mimeType, "text/html;profile=mcp-app")
                        view, = (await session.read_resource(resources[view_uri].uri)).contents
                        self.assertEqual(view.meta["ui"]["csp"], {"connectDomains": [], "resourceDomains": []})
                        copies_codes = name in ("what_should_i_do_next", "get_returning_player_brief", "plan_seed_shopping")
                        self.assertEqual(view.meta["ui"].get("permissions"), {"clipboardWrite": {}} if copies_codes else None)
                        self.assertIn("ui/notifications/tool-result", view.text)
                        self.assertIn(name, view.text)
                    schema = tools["what_should_i_do_next"].outputSchema
                    self.assertIn("recommendations", schema["required"])
                    self.assertIn("session_plan", schema["required"])
                    for tool in tools.values():
                        for flag in ("readOnlyHint", "destructiveHint", "openWorldHint"):
                            self.assertIsInstance(getattr(tool.annotations, flag), bool, (tool.name, flag))
                    self.assertFalse(tools["get_saved_planet"].annotations.destructiveHint)
                    self.assertTrue(tools["record_bag_counts"].annotations.destructiveHint)
                    status = json.loads((await session.call_tool("get_connection_status", {})).content[0].text)
                    self.assertEqual(status["status"], "no_saved_observations")
                    packet = Path(collector) / "readings.json"
                    export_player(Path(collector), packet, readings_only=True)
                    ingest_readings(packet, Path(state))
                    status = json.loads((await session.call_tool("get_connection_status", {})).content[0].text)
                    self.assertEqual(status["status"], "has_observations")
                    self.assertEqual(datetime.fromisoformat(status["planet_cards"][0]["last_seen"]), datetime.fromisoformat(observed))
                    self.assertFalse(status["local_browser_profile_present"])
                    self.assertIn("action", status["refresh_options"]["planet_card"][0])
                    self.assertTrue(tools["get_reading_coverage"].annotations.readOnlyHint)
                    report = await session.call_tool("get_reading_coverage", role)
                    self.assertFalse(report.isError)
                    sections = report.structuredContent["sections"]
                    self.assertEqual(sections["categories"]["source"], "HoYoLAB Planet Card")
                    self.assertFalse(sections["neighbors"]["empty"])
                    self.assertIsNone(sections["profile"])
                    self.assertNotIn("Vale", report.content[0].text)
                    goal = await session.call_tool("save_goal", {"id": "evening", "title": "Visit the orchard", "priority": 5, "minutes": 10})
                    self.assertFalse(goal.isError)
                    self.assertEqual(goal.structuredContent, {"id": "evening", "status": "saved"})
                    edited = await session.call_tool("edit_goal", {"id": "evening", "changes": {
                        "note": "Near the gate", "bookmark": "Bring a lamp"}})
                    self.assertEqual(edited.structuredContent, {"id": "evening", "status": "updated"})
                async with streamable_http_client(settings.public_url, http_client=client) as (read, write, _), ClientSession(read, write) as session:
                    await session.initialize()
                    response = await session.call_tool("what_should_i_do_next", {"minutes": 15})
                    self.assertFalse(response.isError)
                    plan = json.loads(response.content[0].text)
                    for field, value in plan.items():
                        self.assertEqual(response.structuredContent[field], value, field)
                    self.assertIsNone(response.structuredContent.get("harvest_comparison"))
                    self.assertEqual(plan["session_plan"]["ordered_goal_ids"], ["evening"])
                    self.assertEqual(plan["recommendations"][0]["note"], "Near the gate")
                    found = await session.call_tool("list_goals", {"query": "ORCHARD gate lamp"})
                    self.assertEqual(found.structuredContent["query"], "ORCHARD gate lamp")
                    goal, = found.structuredContent["goals"]
                    self.assertEqual(goal["bookmark"], "Bring a lamp")
                    self.assertEqual(plan["recommendations"][0]["bookmarked_at"], goal["bookmarked_at"])
                    self.assertEqual(plan["recommendations"][0]["bookmark"], goal["bookmark"])
                    self.assertEqual(plan["session_plan"]["remaining_minutes"], 5)
                    category = next(row for row in plan["recommendations"] if "observed_at" in row)
                    self.assertEqual(datetime.fromisoformat(category["observed_at"]), datetime.fromisoformat(observed))
                    self.assertIn("2 remaining", category["reason"])
                    visit, = [r for r in response.structuredContent["recommendations"] if "neighbor" in r]
                    self.assertEqual((visit["neighbor"], visit["roster_observed_at"]), ("Vale", observed))
                    for goal_id, expected in [("evening", "completed"), ("evening", "completed"), ("absent", "not_found")]:
                        result = await session.call_tool("finish_goal", {"id": goal_id})
                        self.assertEqual(json.loads(result.content[0].text), {"id": goal_id, "status": expected})
                        self.assertEqual(result.structuredContent, {"id": goal_id, "status": expected})
                    goals = (await session.call_tool("list_goals", {})).structuredContent["goals"]
                    self.assertEqual(goals, [{"id": "evening", "title": "Visit the orchard", "priority": 5, "minutes": 10,
                                              "done": 1, "note": "Near the gate", "bookmark": "Bring a lamp",
                                              "bookmarked_at": goal["bookmarked_at"]}])
                    following = await session.call_tool("what_should_i_do_next", {"minutes": 15})
                    self.assertEqual(following.structuredContent["session_plan"]["ordered_goal_ids"], [])
                async with streamable_http_client(settings.public_url, http_client=client) as (read, write, _), ClientSession(read, write) as reopened:
                    await reopened.initialize()
                    with patch("petit_mcp.attachments.HTTPSConnection") as https:
                        recalled = await reopened.call_tool("search_journal_pages", memory)
                        page, = recalled.structuredContent["pages"]
                        self.assertEqual(page["player_text"], "The trees frame the sunset.")
                        original = await reopened.call_tool("open_journal_picture", memory)
                        self.assertEqual(original.content[0].data, picture_bytes)
                        https.assert_not_called()
                    book = Journal(Path(state) / "companion.sqlite3")
                    roster_at = "2026-03-02T10:00:00+00:00"
                    book.remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": roster_at,
                                   "facts": {"neighbors": {"entries": [{"name": "Vale"}, {"name": "Fern"}]}}})
                    book.finish_refresh("planet_card", "sign_in_required")
                    profile_at = (datetime.now(UTC) + timedelta(seconds=1)).isoformat()
                    book.remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": profile_at,
                                   "facts": {"profile": {"level": 3}}})
                    recent = json.loads((await reopened.call_tool("get_saved_planet", role)).content[0].text)
                    self.assertEqual(recent["observed_at"], profile_at)
                    brief = (await reopened.call_tool("get_returning_player_brief", role)).structuredContent
                    self.assertEqual(brief["neighbor_roster"]["newly_listed"], ["Fern"])
                    self.assertEqual(brief["refresh_warnings"]["planet_card"]["observed_at"], roster_at)
                    coverage = (await reopened.call_tool("get_reading_coverage", role)).structuredContent
                    self.assertEqual(coverage["refresh_warnings"]["planet_card"]["status"], "sign_in_required")
