"""Player consent, destination selection and resumed collector grants with synthetic data."""

import asyncio
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import AsyncMock, patch
from urllib.parse import parse_qs, urlsplit

import httpx
from petit_mcp.collector_metadata import CALLBACK, client_metadata, document
from petit_mcp.journal import Journal
from petit_mcp.share import ShareError, fresh_reading, local_card, paired_board, seed_board, share_to_workspace
from petit_mcp.share_auth import BrowserConsent, CollectorLogin, CollectorOAuth

RESOURCE = "https://companion.example.test/mcp"
ISSUER = "https://id.example.test/"
CARD = {"source": "HoYoLAB Planet Card", "role": {"uid": "42", "server": "test"},
        "facts": {"profile": {"level": 9}, "private_note": "local fixture only"},
        "observed_at": "2026-03-04T10:00:00Z"}


class FixtureVault(dict):
    def get_password(self, label, key):
        return self.get((label, key))

    def set_password(self, label, key, value):
        self[label, key] = value

    def delete_password(self, label, key):
        del self[label, key]


class CollectorJourney(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.database = self.directory / "community-login.sqlite3"
        self.vault = FixtureVault()
        self.journal = Journal(self.directory / "companion.sqlite3")
        self.journal.remember(CARD)

    def test_command_preview_and_role_choice(self):
        result = subprocess.run([sys.executable, "-m", "petit_mcp.share", "--server", RESOURCE,
            "--state-dir", str(self.directory), "--preview"], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("profile", result.stdout)
        self.assertNotIn("local fixture", result.stdout)
        self.assertFalse(self.database.exists())
        self.journal.remember({**CARD, "role": {"uid": "43", "server": "test"}})
        with self.assertRaises(ShareError):
            local_card(self.directory, None, None)
        card = local_card(self.directory, "42", None)
        self.assertEqual(card.projected_facts(), {"profile": {"level": 9}})

    async def test_repeat_share_uses_only_readings_from_the_approved_role_in_this_visit(self):
        selected = local_card(self.directory, "42", "test")
        role = selected.role.model_dump()
        other = {**CARD, "role": {**role, "uid": "99"}}
        fresh = {**CARD, "observed_at": "2026-03-05T10:00:00Z", "facts": {"profile": {"level": 10}}}
        returned = [other]
        async def visit(*_, completed_readings):
            completed_readings.extend(returned)
            return {"status": "refreshed"}
        destination = {"workspace_id": "a" * 64, "write_allowed": True}
        login = CollectorLogin(self.database, RESOURCE, self.vault)
        with patch("petit_mcp.share.refresh_once", side_effect=visit) as refresh, \
                patch("petit_mcp.share.tool", new_callable=AsyncMock) as call:
            call.return_value = destination
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: False,
                                                      refresh_directory=self.directory), "cancelled")
            refresh.assert_not_awaited()
            login.approve(destination["workspace_id"], selected.role)
            with self.assertRaisesRegex(ShareError, "selected_reading_unavailable"):
                await share_to_workspace(None, login, selected, lambda *_: False, refresh_directory=self.directory)
            self.assertEqual([entry.args[1] for entry in call.await_args_list], ["get_workspace"] * 2 + ["report_collector_failure"])
            self.assertEqual(call.await_args.args[2], {"expected_workspace": destination["workspace_id"],
                             "planet": role, "reason": "selected_reading_unavailable"})
            returned.append(fresh)
            call.side_effect = [destination, {"status": "saved"}]
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: False,
                                                      refresh_directory=self.directory), "saved")
            payload = call.await_args.args[2]
            self.assertEqual(payload["expected_workspace"], destination["workspace_id"])
            self.assertEqual(payload["card"]["role"], role)
            self.assertEqual(payload["card"]["facts"], fresh["facts"])
        with patch("petit_mcp.share.refresh_once", return_value={"status": "no_complete_observation"}):
            with self.assertRaisesRegex(ShareError, "no_complete_observation"):
                await fresh_reading(self.directory, selected)

    async def test_separate_roster_preview_approval_and_absent_section(self):
        with self.assertRaisesRegex(ShareError, "no saved Planet Card Neighbor"):
            local_card(self.directory, "42", "test", roster=True)
        self.journal.remember({**CARD, "observed_at": "2026-03-05T10:00:00Z", "facts": {"neighbors": {"entries": [
            {"npc_name": "Aster", "npc_id": "unshared id", "level": 9}, {"name": "Vale", "favor_level": 0},
            {"status": "unshared status"}]}}})
        self.assertEqual(local_card(self.directory, "42", "test").projected_facts(), {"profile": {"level": 9}})
        self.journal.remember({**CARD, "observed_at": "2026-03-06T10:00:00Z"})
        selected = local_card(self.directory, "42", "test", roster=True)
        self.assertEqual(selected.names, ["Aster", "Vale"])
        self.assertEqual(selected.unnamed_rows, 1)
        args = [sys.executable, "-m", "petit_mcp.share", "--server", RESOURCE, "--state-dir", str(self.directory),
                "--uid", "42", "--region", "test", "--neighbor-roster"]
        preview = subprocess.run([*args, "--preview"], capture_output=True, text=True, timeout=30)
        self.assertEqual(preview.returncode, 0, preview.stderr)
        self.assertIn("Aster", preview.stdout)
        self.assertNotIn("favor_levels", preview.stdout)
        detailed = local_card(self.directory, "42", "test", roster=True, include_favor=True)
        self.assertEqual(detailed.favor_levels, {"Vale": 0})
        self.assertNotIn("unshared", preview.stdout)
        self.assertFalse(self.database.exists())
        workspace = {"workspace_id": "b" * 64, "write_allowed": True}
        login = CollectorLogin(self.database, RESOURCE, self.vault)
        login.approve(workspace["workspace_id"], selected.role)
        with patch("petit_mcp.share.tool", new_callable=AsyncMock) as call:
            call.return_value = workspace
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: False), "cancelled")
            self.assertEqual(call.await_count, 1)
            call.side_effect = [workspace, {"status": "saved"}]
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: True), "saved")
            _, tool_name, payload = call.await_args.args
            self.assertEqual(tool_name, "share_neighbor_roster")
            self.assertEqual(payload["roster"], {"role": CARD["role"], "observed_at": "2026-03-05T10:00:00Z",
                                               "names": ["Aster", "Vale"], "unnamed_rows": 1})
            call.side_effect = None
            with self.assertRaisesRegex(ShareError, "does not support"):
                await share_to_workspace(None, login, detailed, lambda *_: True)
            workspace["supports_favor_levels"] = True
            self.assertEqual(await share_to_workspace(None, login, detailed, lambda *_: False), "cancelled")
            call.side_effect = [workspace, {"status": "extended"}]
            self.assertEqual(await share_to_workspace(None, login, detailed, lambda *_: True), "extended")
            self.assertEqual(call.await_args.args[2]["roster"]["favor_levels"], {"Vale": 0})
            self.assertTrue(login.display_approved(workspace["workspace_id"], "roster-favor:42:test"))
        forgotten = subprocess.run([*args, "--forget"], capture_output=True, text=True, timeout=30)
        self.assertEqual(forgotten.returncode, 0, forgotten.stderr)
        self.assertFalse(login.display_approved(workspace["workspace_id"], "roster:42:test"))
        self.assertFalse(login.display_approved(workspace["workspace_id"], "roster-favor:42:test"))
        self.assertTrue(login.approved(workspace["workspace_id"], selected.role))

    async def test_roster_refresh_respects_selection_and_drops_ambiguous_matches(self):
        from petit_mcp.share import roster_reading
        fresh = {**CARD, "facts": {"neighbors": {"entries": [
            {"name": "Vale", "favor_level": 2}, {"name": "Aster", "favor_level": 7},
            {"name": "ASTER"}, {"name": "Mist", "favor_level": False}]}}}
        async def collect(*args, completed_readings, **kwargs):
            completed_readings.append(fresh)
            return {"status": "refreshed"}
        with patch("petit_mcp.share.refresh_once", side_effect=collect):
            for enabled in (True, False):
                initial = roster_reading(CARD["role"], CARD["observed_at"], {"entries": []}, include_favor=enabled)
                latest = await fresh_reading(self.directory, initial)
                self.assertEqual(latest.favor_levels, {"Vale": 2} if enabled else None)
                for bad in ({"Vale": True}, {"Vale": -1}, {"Unknown": 1}, {"Aster": 3}):
                    with self.assertRaises(ValueError):
                        type(latest).model_validate({**latest.model_dump(), "favor_levels": bad})

    async def test_browser_callback_accepts_the_current_consent(self):
        consent = BrowserConsent()
        start_server = asyncio.start_server
        async def open_ephemeral_port(callback, host, port, **opts):
            return await start_server(callback, host, 0, **opts)
        with patch("petit_mcp.share_auth.asyncio.start_server", new=open_ephemeral_port), patch(
                "petit_mcp.share_auth.webbrowser.open", return_value=True) as browser:
            await consent.redirect(ISSUER + "authorize?state=synthetic-state&scope=openid+offline_access")
            self.assertEqual(parse_qs(urlsplit(browser.call_args.args[0]).query),
                             {"state": ["synthetic-state"], "scope": ["openid offline_access"], "prompt": ["consent"]})
            ordinary = ISSUER + "authorize?state=synthetic-state&scope=planet.read"
            self.assertEqual(BrowserConsent.authorization_url(ordinary), ordinary)
        try:
            port = consent.listener.sockets[0].getsockname()[1]
            async with httpx.AsyncClient(base_url=f"http://127.0.0.1:{port}", trust_env=False) as client:
                refused = await client.get("/callback", params={"state": "unrelated", "code": "unused"})
                self.assertEqual(refused.status_code, 400)
                self.assertFalse(consent.result.done())
                allowed = await client.get("/callback", params={"state": "synthetic-state", "code": "synthetic-code"})
                self.assertEqual(allowed.status_code, 200)
                self.assertEqual(await consent.callback(), ("synthetic-code", "synthetic-state"))
        finally:
            await consent.close()

    def test_shop_preview_and_local_permissions_are_separate_from_card_approval(self):
        shop = {"source": "Starmigo", "kind": "shop", "observed_at": "2026-03-04T10:00:00Z",
                "facts": {"crops": [{"id": 13, "name": "Fixture crop", "unit_price": 17,
                                     "private": "never-preview"}], "goods": [], "visit_code": "never-preview"}}
        (self.directory / "shop.json").write_text(json.dumps(shop))
        result = subprocess.run([sys.executable, "-m", "petit_mcp.share", "--server", RESOURCE,
            "--state-dir", str(self.directory), "--home-shop", "garden", "--preview"], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Fixture crop", result.stdout)
        self.assertNotIn("never-preview", result.stdout)
        self.assertFalse(self.database.exists())
        login = CollectorLogin(self.database, RESOURCE, self.vault)
        role = local_card(self.directory, None, None).role
        login.approve("workspace-a", role)
        self.assertFalse(login.display_approved("workspace-a", "garden"))
        login.approve_display("workspace-a", "garden")
        self.assertFalse(login.display_approved("workspace-b", "garden"))
        self.assertFalse(login.display_approved("workspace-a", "other"))
        CollectorLogin.forget_display(self.database, RESOURCE, "garden")
        self.assertTrue(login.approved("workspace-a", role))
        self.assertFalse(login.display_approved("workspace-a", "garden"))
        login.approve_display("workspace-a", "garden")
        CollectorLogin.forget(self.database, RESOURCE, self.vault)
        restarted = CollectorLogin(self.database, RESOURCE, self.vault)
        self.assertFalse(restarted.display_approved("workspace-a", "garden"))

    async def test_crop_board_needs_a_paired_visit_and_separate_workspace_approval(self):
        crop = {"id": 13, "name": "Wheat", "unit_price": 17}
        visit = {"source": "Starmigo", "observed_at": CARD["observed_at"], "visit": "fixture-pair"}
        home = {**visit, "kind": "shop", "facts": {"crops": [crop], "goods": [{"name": "local-only"}]}}
        board = {**visit, "kind": "crop_list", "facts": {"entries": [
            {**crop, "visit_code": "destination-fixture", "owner": "local-only", "stale_period": False}]}}
        for reading in (home, board):
            (self.directory / (reading["kind"] + ".json")).write_text(json.dumps(reading), encoding="utf-8")
        preview = subprocess.run([sys.executable, "-m", "petit_mcp.share", "--server", RESOURCE,
            "--state-dir", str(self.directory), "--crop-board", "garden", "--preview"], capture_output=True,
            text=True, timeout=30, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        self.assertEqual(preview.returncode, 0, preview.stderr)
        self.assertIn("destination-fixture", preview.stdout)
        self.assertNotIn("local-only", preview.stdout)
        self.assertFalse(self.database.exists())
        with self.assertRaises(ShareError):
            paired_board("garden", home, {**board, "visit": "other"})

        board["facts"].update(board_refresh_end_unix=4102444800, reported_page_size=10, filter_item_id="13")
        selected = paired_board("garden", home, board)
        _, listings = selected.sale_inputs()
        self.assertEqual(listings["facts"]["filter_item_id"], "13")
        self.assertEqual(listings["facts"]["board_refresh_end_unix"], 4102444800)
        self.assertNotIn("owner", listings["facts"]["entries"][0])
        mine = {"workspace_id": "a" * 64, "write_allowed": True}
        login = CollectorLogin(self.database, RESOURCE, self.vault)
        login.approve_display(mine["workspace_id"], "garden")
        with patch("petit_mcp.share.tool", new_callable=AsyncMock) as call:
            call.return_value = mine
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: False), "cancelled")
            self.assertEqual([entry.args[1] for entry in call.await_args_list], ["get_workspace"])
            call.side_effect = [mine, {"status": "saved"}, {**mine, "workspace_id": "b" * 64}]
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: True), "saved")
            _, name, payload = call.await_args.args
            self.assertEqual(name, "share_crop_board")
            self.assertEqual(payload["expected_workspace"], mine["workspace_id"])
            self.assertEqual(payload["board"]["listings"][0]["visit_code"], "destination-fixture")
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: False), "cancelled")
        CollectorLogin.forget_display(self.database, RESOURCE, "board:garden")
        self.assertTrue(login.display_approved(mine["workspace_id"], "garden"))
        self.assertFalse(login.display_approved(mine["workspace_id"], "board:garden"))

    async def test_seed_board_shares_only_the_approved_display_and_requires_a_new_seed_reading_for_refresh(self):
        display = {"source": "Starmigo", "kind": "seed_list", "observed_at": CARD["observed_at"],
                   "facts": {"entries": [{"name": "Wheat Seeds", "id": 13, "visit_code": "seed-fixture",
                                          "stale_period": False, "seller": "unshared", "unit_price": 88}]}}
        display["facts"].update(board_refresh_end_unix=1, reported_page_size=10, filter_item_id="0")
        selected = seed_board("garden", display)
        restored = selected.shopping_input()["facts"]
        self.assertEqual(restored["board_refresh_end_unix"], 1)
        self.assertEqual(restored["reported_page_size"], 10)
        self.assertEqual(restored["filter_item_id"], "0")
        workspace = {"workspace_id": "a" * 64, "write_allowed": True}
        login = CollectorLogin(self.database, RESOURCE, self.vault)
        for key in ("garden", "board:garden"):
            login.approve_display(workspace["workspace_id"], key)
        with patch("petit_mcp.share.tool", new_callable=AsyncMock) as call:
            call.return_value = workspace
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: False), "cancelled")
            call.side_effect = [workspace, {"status": "saved"}]
            self.assertEqual(await share_to_workspace(None, login, selected, lambda *_: True), "saved")
            _, name, payload = call.await_args.args
            self.assertEqual(name, "share_seed_board")
            self.assertEqual(payload["board"]["listings"], [{"name": "Wheat Seeds", "id": 13, "visit_code": "seed-fixture", "stale_period": False}])
        async def refresh(directory, channel, source, *, completed_readings):
            completed_readings.append({**display, "facts": {"entries": []}})
            return {"status": "refreshed"}
        with patch("petit_mcp.share.refresh_once", side_effect=refresh):
            self.assertEqual((await fresh_reading(self.directory, selected)).listings, [])
        with patch("petit_mcp.share.refresh_once", return_value={"status": "refreshed"}):
            with self.assertRaises(ShareError):
                await fresh_reading(self.directory, selected)
        CollectorLogin.forget_display(self.database, RESOURCE, "seed:garden")
        self.assertFalse(login.display_approved(workspace["workspace_id"], "seed:garden"))
        self.assertTrue(login.display_approved(workspace["workspace_id"], "board:garden"))

    async def test_authorize_with_pkce_and_refresh_after_restart_without_browser(self):
        await self.exercise_grant(cimd=False)

    async def test_advertised_metadata_document_replaces_dynamic_registration(self):
        await self.exercise_grant(cimd=True)

    async def exercise_grant(self, *, cimd: bool):
        requests = []
        authorize_params = {}
        refresh_marker = "synthetic-only-refresh-01234"

        async def open_consent(url):
            self.assertEqual(urlsplit(url).netloc, "id.example.test")
            authorize_params.update(parse_qs(urlsplit(url).query))
            self.assertEqual(authorize_params["code_challenge_method"], ["S256"])
            self.assertEqual(authorize_params["scope"], ["planet.read planet.write"])
            expected_id = document(RESOURCE)["client_id"] if cimd else "collector-fixture"
            self.assertEqual(authorize_params["client_id"], [expected_id])

        async def callback():
            return "synthetic-code", authorize_params["state"][0]

        async def unexpected_browser(*_):
            self.fail("An approved collector required another browser interaction")

        def respond(request):
            url = str(request.url)
            if url == RESOURCE:
                if request.headers.get("authorization") in {"Bearer first-test-token", "Bearer refreshed-test-token"}:
                    return httpx.Response(200)
                return httpx.Response(401, headers={"WWW-Authenticate": 'Bearer resource_metadata="https://companion.example.test/.well-known/oauth-protected-resource/mcp"'})
            if request.url.path == "/.well-known/oauth-protected-resource/mcp":
                return httpx.Response(200, json={"resource": RESOURCE, "authorization_servers": [ISSUER],
                                                 "scopes_supported": ["planet.read", "planet.write"]})
            if url == ISSUER + ".well-known/oauth-authorization-server":
                return httpx.Response(200, json={"issuer": ISSUER, "authorization_endpoint": ISSUER + "authorize",
                    "token_endpoint": ISSUER + "oauth/token", "registration_endpoint": ISSUER + "register",
                    "client_id_metadata_document_supported": cimd,
                    "code_challenge_methods_supported": ["S256"], "response_types_supported": ["code"]})
            if url == ISSUER + "register":
                self.assertFalse(cimd)
                registration = json.loads(request.content)
                self.assertEqual(registration["redirect_uris"], [CALLBACK])
                self.assertEqual(registration["application_type"], "native")
                return httpx.Response(201, json={**registration, "client_id": "collector-fixture"})
            if url == ISSUER + "oauth/token":
                params = parse_qs(request.content.decode())
                grant, = params["grant_type"]
                self.assertEqual(params.get("resource"), [RESOURCE], grant)
                requests.append(grant)
                if grant == "authorization_code":
                    verifier = params["code_verifier"][0]
                    digest = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
                    self.assertEqual(authorize_params["code_challenge"], [digest])
                    self.assertEqual(params["code"], ["synthetic-code"])
                    access = "first-test-token"
                else:
                    self.assertEqual(params["refresh_token"], [refresh_marker])
                    access = "refreshed-test-token"
                issued = {"access_token": access, "token_type": "Bearer", "expires_in": 60, "scope": "planet.read planet.write"}
                if grant == "authorization_code":
                    issued["refresh_token"] = refresh_marker
                return httpx.Response(200, json=issued)
            self.fail("Unexpected test endpoint " + str(request.url.copy_with(query=None)))

        async def use_collector(login, redirect, callback):
            auth = CollectorOAuth(RESOURCE, client_metadata(), login, redirect, callback,
                                  client_metadata_url=document(RESOURCE)["client_id"])
            async with httpx.AsyncClient(transport=httpx.MockTransport(respond), auth=auth) as client:
                self.assertEqual((await client.post(RESOURCE)).status_code, 200)

        login = CollectorLogin(self.database, RESOURCE, self.vault)
        await use_collector(login, open_consent, callback)
        role = local_card(self.directory, None, None).role
        login.approve("workspace-a", role)
        with patch("time.time", return_value=2_000_000_000):
            resumed = CollectorLogin(self.database, RESOURCE, self.vault)
            self.assertTrue(resumed.approved("workspace-a", role))
            self.assertFalse(resumed.approved("workspace-b", role))
            await use_collector(resumed, unexpected_browser, unexpected_browser)
        with patch("time.time", return_value=2_000_000_120):
            await use_collector(CollectorLogin(self.database, RESOURCE, self.vault), unexpected_browser, unexpected_browser)
        self.assertEqual(requests, ["authorization_code", "refresh_token", "refresh_token"])
        self.assertNotIn(refresh_marker.encode(), self.database.read_bytes())
        # A previous installation stored just issuer metadata with the existing grant.
        with login.database() as conn:
            previous_format = login.cipher.encrypt(login.issuer_metadata.model_dump_json().encode())
            conn.execute("UPDATE login SET metadata=? WHERE resource=?", (previous_format, RESOURCE))
        existing = CollectorLogin(self.database, RESOURCE, self.vault)
        self.assertIsNotNone(await existing.get_tokens())
        self.assertEqual(str(existing.issuer_metadata.issuer), ISSUER)
        self.assertIsNone(existing.resource_metadata)
        other = CollectorLogin(self.database, "https://other.example.test/mcp", self.vault)
        other.approve("workspace-a", role)
        self.assertTrue(CollectorLogin.forget(self.database, RESOURCE, self.vault))
        self.assertFalse(CollectorLogin.forget(self.database, RESOURCE, self.vault))
        self.assertTrue(other.approved("workspace-a", role))
        self.assertEqual(len(self.vault), 1)
        restarted = CollectorLogin(self.database, RESOURCE, self.vault)
        self.assertIsNone(await restarted.get_tokens())
        self.assertFalse(restarted.approved("workspace-a", role))
