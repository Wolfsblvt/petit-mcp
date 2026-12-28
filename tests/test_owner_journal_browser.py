"""Exercise the hosted recovery journey using an isolated browser, TLS OAuth fixture and PostgreSQL."""

import asyncio
import base64
from contextlib import asynccontextmanager
from datetime import UTC, datetime, timedelta
from hashlib import sha256
from html import escape
from ipaddress import ip_address
import json
import os
from pathlib import Path
import socket
import ssl
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from urllib.parse import urlencode
from uuid import uuid4

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID
import httpx
import jwt
from starlette.applications import Starlette
from starlette.responses import HTMLResponse, JSONResponse, RedirectResponse
from starlette.routing import Route
import uvicorn

from petit_mcp.community import CommunityJournal, CommunitySettings, PRIVATE_JOURNAL, READ, WRITE, application
from petit_mcp.owner_journal import OwnerOAuth
from test_journal_pages import GREEN_PNG, PNG


def listener():
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    return sock


def tls(root):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Synthetic owner journey")])
    now = datetime.now(UTC)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(minutes=5))
            .not_valid_after(now + timedelta(hours=1)).add_extension(x509.BasicConstraints(ca=True, path_length=None), True)
            .add_extension(x509.SubjectAlternativeName([x509.DNSName("localhost"), x509.IPAddress(ip_address("127.0.0.1"))]), False)
            .sign(key, hashes.SHA256()))
    cert_path, key_path = root / "fixture.crt", root / "fixture.key"
    cert_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    key_path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    return cert_path, key_path


@asynccontextmanager
async def serving(app, sock, cert, key):
    server = uvicorn.Server(uvicorn.Config(app, ssl_certfile=str(cert), ssl_keyfile=str(key), access_log=False, log_level="warning"))
    task = asyncio.create_task(server.serve(sockets=[sock]))
    try:
        async with asyncio.timeout(10):
            while not server.started:
                if task.done():
                    await task
                    raise RuntimeError("Fixture server did not start")
                await asyncio.sleep(.02)
        yield
    finally:
        server.should_exit = True
        await task
        sock.close()


class SyntheticIssuer:
    """A real HTTP authorization-code transaction, with consent, PKCE, and revocable access tokens."""

    def __init__(self, issuer, resource):
        self.issuer, self.resource = issuer, resource
        self.redirect = resource.removesuffix("/mcp") + "/journal/callback"
        self.signing = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        self.players = {name: str(uuid4()) for name in ("alice", "bob", "empty")}
        self.codes, self.grants = {}, {}
        self.last_access = None
        self.grant_client = "owner-client"
        self.grant_scope = f"{READ} {PRIVATE_JOURNAL}"
        self.grant_active = True
        self.introspection_available = True
        self.introspection_delay = 0
        self.app = Starlette(routes=[Route("/authorize", self.authorize), Route("/consent", self.consent, methods=["POST"]),
            Route("/token", self.exchange, methods=["POST"]), Route("/introspect", self.introspect, methods=["POST"])])

    def token(self, player, scope, client_id="ordinary-client", *, issuer=None, audience=None):
        now = datetime.now(UTC)
        return jwt.encode({"iss": issuer or self.issuer, "sub": self.players[player], "aud": audience or self.resource,
            "scope": scope, "iat": now, "jti": str(uuid4()), "client_id": client_id, "exp": now + timedelta(minutes=5)},
            self.signing, algorithm="RS256", headers={"typ": "at+jwt"})

    async def authorize(self, request):
        fields = dict(request.query_params)
        assert fields["client_id"] == "owner-client" and fields["redirect_uri"] == self.redirect
        assert fields["resource"] == self.resource and fields["scope"] == f"{READ} {PRIVATE_JOURNAL}"
        # A remembered issuer session alone must not reopen private pages.
        assert fields["prompt"] == "login"
        assert fields["response_type"] == "code" and fields["code_challenge_method"] == "S256"
        hidden = "".join(f'<input type="hidden" name="{escape(k)}" value="{escape(v)}">' for k, v in fields.items())
        return HTMLResponse('<h1>Choose your synthetic account</h1><form action="/consent" method="post">' + hidden +
            '<button name="player" value="alice">Continue as Alice</button><button name="player" value="bob">Continue as Bob</button>'
            '<button name="player" value="empty">Continue as Empty</button><button name="player" value="cancel">Cancel</button></form>')

    async def consent(self, request):
        fields = dict(await request.form())
        state = fields["state"]
        if fields["player"] == "cancel":
            result = {"error": "access_denied", "state": state}
        else:
            code = str(uuid4())
            self.codes[code] = fields
            result = {"code": code, "state": state, "iss": self.issuer}
        return RedirectResponse(self.redirect + "?" + urlencode(result), 303)

    @staticmethod
    def authorized(request):
        expected = base64.b64encode(b"owner-client:synthetic-secret").decode()
        return request.headers.get("authorization") == "Basic " + expected

    async def exchange(self, request):
        assert self.authorized(request)
        fields = await request.form()
        code = self.codes.pop(fields["code"])
        challenge = base64.urlsafe_b64encode(sha256(fields["code_verifier"].encode()).digest()).decode().rstrip("=")
        assert challenge == code["code_challenge"] and fields["redirect_uri"] == self.redirect
        assert fields["resource"] == self.resource and fields["grant_type"] == "authorization_code"
        access = self.token(code["player"], self.grant_scope, self.grant_client)
        self.grants[access] = self.grant_active
        self.last_access = access
        return JSONResponse({"access_token": access, "token_type": "Bearer", "expires_in": 300})

    async def introspect(self, request):
        assert self.authorized(request)
        if self.introspection_delay:
            await asyncio.sleep(self.introspection_delay)
        if not self.introspection_available:
            return JSONResponse({}, status_code=503)
        return JSONResponse({"active": self.grants.get((await request.form())["token"], False)})


@unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL") and os.environ.get("PETIT_TEST_OWNER_BROWSER") == "1",
                     "requires a disposable PostgreSQL database and isolated Playwright browser")
class OwnerBrowserJourney(unittest.IsolatedAsyncioTestCase):
    # psycopg's Windows async transport requires a selector loop. Playwright needs a
    # subprocess-capable loop, so run that isolated client on its own thread on Windows.
    loop_factory = asyncio.SelectorEventLoop

    async def test_recover_from_community_home(self):
        from playwright.async_api import async_playwright, expect

        with TemporaryDirectory() as directory:
            cert, key = tls(Path(directory))
            trust = ssl.create_default_context(cafile=str(cert))
            service_sock, issuer_sock = listener(), listener()
            origin = f"https://127.0.0.1:{service_sock.getsockname()[1]}"
            issuer_url = f"https://localhost:{issuer_sock.getsockname()[1]}"
            issuer = SyntheticIssuer(issuer_url, origin + "/mcp")
            settings = CommunitySettings(issuer_url, issuer_url + "/keys", issuer.resource,
                os.environ["PETIT_TEST_DATABASE_URL"], private_journal_client_id="owner-client",
                owner_oauth=OwnerOAuth(issuer_url + "/authorize", issuer_url + "/token", issuer_url + "/introspect", "synthetic-secret"))
            keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=issuer.signing.public_key()))
            app = application(settings, keys)
            await CommunityJournal(settings).prepare()
            entry = str(uuid4())
            personal_entry = str(uuid4())
            role = {"uid": "42", "server": "fixture"}
            with patch.dict(os.environ, {"SSL_CERT_FILE": str(cert)}):
                async with serving(issuer.app, issuer_sock, cert, key), serving(app, service_sock, cert, key):
                    async with httpx.AsyncClient(verify=trust, headers={"Accept": "application/json, text/event-stream"}) as client:
                        for player, title in (("alice", "A quiet orchard"), ("bob", "Bob’s own page")):
                            access = issuer.token(player, f"{READ} {WRITE}")

                            async def call(name, args):
                                answer = await client.post(issuer.resource, headers={"Authorization": "Bearer " + access},
                                    json={"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}})
                                self.assertEqual(answer.status_code, 200)
                                result = answer.json()["result"]
                                self.assertFalse(result["isError"], result)
                                return json.loads(result["content"][0]["text"])

                            saved = await call("remember_journal_page", {"entry_id": entry, "planet": role, "title": title,
                                "player_text": "Snow by the bench <script>alert(1)</script>", "agent_note": f"{player} saw footprints", "pictures_base64": [PNG, GREEN_PNG]})
                            kept = await call("keep_journal_page_private", {"entry_id": entry, "planet": role,
                                "expected_saved_at": saved["recorded_at"], "expected_storage": "hosted_workspace"})
                            self.assertEqual(kept["status"], "private")
                            if player == "alice":
                                personal = await call("remember_journal_page", {"entry_id": personal_entry,
                                    "title": "A personal note", "player_text": "A new path", "agent_note": "A thought for tomorrow"})
                                self.assertEqual((await call("keep_journal_page_private", {"entry_id": personal_entry,
                                    "expected_saved_at": personal["recorded_at"], "expected_storage": "hosted_workspace"}))["status"], "private")

                        endpoint = origin + "/mcp/v1/private-journal-pages"
                        for access in (issuer.token("alice", READ), issuer.token("alice", f"{READ} {PRIVATE_JOURNAL}")):
                            self.assertEqual((await client.get(endpoint, headers={"Authorization": "Bearer " + access})).status_code, 403)

                    async def browser_journey():
                        async with async_playwright() as playwright:
                            browser = await playwright.chromium.launch(headless=True,
                                executable_path=os.environ.get("PETIT_TEST_OWNER_BROWSER_EXECUTABLE"))
                            try:
                                context = await browser.new_context(ignore_https_errors=True, viewport={"width": 390, "height": 844})
                                page = await context.new_page()
                                page.set_default_timeout(5000)
                                await page.goto(origin)
                                await page.get_by_role("link", name="Open your private journal").click()
                                await expect(page.get_by_role("heading", name="Open your private pages")).to_be_visible()

                                async def sign_in(player):
                                    await page.get_by_role("button", name="Sign in to your private pages").click()
                                    await expect(page.get_by_role("heading", name="Choose your synthetic account"),
                                                 f"Sign-in must reach the issuer (current page: {await page.title()})").to_be_visible(timeout=5000)
                                    await page.get_by_role("button", name=player).click()

                                await sign_in("Cancel")
                                await expect(page.get_by_text("Sign-in was cancelled.", exact=False)).to_be_visible()
                                await page.get_by_role("button", name="Sign in to your private pages").click()
                                await page.goto(origin + "/journal/callback?state=wrong&code=invalid")
                                await expect(page.get_by_text("Sign-in could not be completed.", exact=False)).to_be_visible()
                                # An ordinary token returned from the owner client's exchange cannot create a visit.
                                issuer.grant_client = "ordinary-client"
                                await sign_in("Continue as Alice")
                                await expect(page.get_by_text("Sign-in could not be completed.", exact=False)).to_be_visible()
                                issuer.grant_client = "owner-client"
                                issuer.grant_scope = READ
                                await sign_in("Continue as Alice")
                                await expect(page.get_by_text("Sign-in could not be completed.", exact=False)).to_be_visible()
                                issuer.grant_scope = f"{READ} {PRIVATE_JOURNAL}"
                                issuer.grant_active = False
                                await sign_in("Continue as Alice")
                                await expect(page.get_by_text("Sign-in could not be completed.", exact=False)).to_be_visible()
                                issuer.grant_active = True
                                await sign_in("Continue as Empty")
                                await expect(page.get_by_text("No private pages", exact=False)).to_be_visible()
                                await page.get_by_role("button", name="Sign out").click()
                                await sign_in("Continue as Alice")
                                await page.goto(origin + "/journal/callback?state=wrong&code=invalid")
                                await expect(page.get_by_role("link", name="A quiet orchard")).to_be_visible()
                                await expect(page.get_by_text("Bob’s own page")).to_have_count(0)
                                await page.get_by_role("link", name="A personal note").click()
                                personal_url = page.url
                                await expect(page.get_by_text("No original picture was saved with this page.")).to_be_visible()
                                async with page.expect_download() as downloaded_text:
                                    await page.get_by_role("link", name="Save page text").click()
                                text_download = await downloaded_text.value
                                text_content = Path(await text_download.path()).read_text(encoding="utf-8")
                                self.assertIn("A new path", text_content)
                                self.assertIn("A thought for tomorrow", text_content)
                                issuer.introspection_delay = 1
                                await page.evaluate("""() => {
                                    const status = document.getElementById('progress');
                                    new MutationObserver(() => {
                                        if (!status.hidden && status.getBoundingClientRect().height > 0)
                                            console.info('Owner journal pending is visible');
                                    }).observe(status, {attributes: true, attributeFilter: ['hidden']});
                                }""")
                                async with page.expect_console_message(predicate=lambda message: message.text == "Owner journal pending is visible"):
                                    await page.get_by_role("link", name="Back to your pages").click()
                                issuer.introspection_delay = 0
                                await page.get_by_role("link", name="A quiet orchard").click()
                                await expect(page.get_by_text("alice saw footprints")).to_be_visible()
                                await expect(page.get_by_text("Snow by the bench <script>alert(1)</script>")).to_be_visible()
                                await expect(page.get_by_role("img")).to_have_count(2)
                                detail_url = page.url
                                for number, original in enumerate((PNG, GREEN_PNG), 1):
                                    async with page.expect_download() as downloaded:
                                        await page.get_by_role("link", name=f"Save original picture {number} of 2").click()
                                    download = await downloaded.value
                                    self.assertEqual(Path(await download.path()).read_bytes(), base64.b64decode(original))
                                    self.assertTrue(download.suggested_filename.endswith("-2.png" if number == 2 else ".png"))
                                missing = await context.request.get(page.url.replace("/journal?", "/journal/original?") + "&picture=3")
                                self.assertEqual(missing.status, 404)
                                self.assertEqual(await page.evaluate("document.documentElement.scrollWidth <= innerWidth"), True)
                                if proof := os.environ.get("PETIT_TEST_OWNER_SCREENSHOT"):
                                    await page.screenshot(path=proof, full_page=True)
                                await page.set_viewport_size({"width": 1100, "height": 800})
                                self.assertTrue(await page.evaluate("document.documentElement.scrollWidth <= innerWidth"))
                                if proof:
                                    await page.screenshot(path=str(Path(proof).with_name("private-page-desktop.png")), full_page=True)

                                owner_access = issuer.last_access
                                issuer.grants[owner_access] = False
                                await page.reload()
                                await expect(page.get_by_text("Your owner access has ended", exact=False)).to_be_visible()
                                async with httpx.AsyncClient(verify=trust) as check:
                                    self.assertEqual((await check.get(endpoint, headers={"Authorization": "Bearer " + owner_access})).status_code, 403)
                                await sign_in("Continue as Bob")
                                forbidden = await page.goto(personal_url)
                                self.assertEqual(forbidden.status, 404)
                                await expect(page.get_by_text("A thought for tomorrow")).to_have_count(0)
                                await page.goto(detail_url)
                                await expect(page.get_by_text("bob saw footprints")).to_be_visible()
                                await expect(page.get_by_text("alice saw footprints")).to_have_count(0)
                                issuer.introspection_available = False
                                await page.reload()
                                await expect(page.get_by_text("Your owner access has ended", exact=False)).to_be_visible()
                                await context.close()
                            finally:
                                await browser.close()
                    if os.name == "nt":
                        await asyncio.to_thread(lambda: asyncio.run(browser_journey()))
                    else:
                        await browser_journey()
