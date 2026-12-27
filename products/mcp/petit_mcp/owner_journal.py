"""Owner-operated web recovery of withheld hosted pages through a separate OAuth grant."""

import base64
from dataclasses import dataclass, field
from hashlib import sha256
from html import escape
from importlib.resources import files
import json
import os
from secrets import compare_digest, token_urlsafe
from string import Template
from time import time
from urllib.parse import quote_plus, urlencode, urlsplit
from uuid import UUID
import warnings

from cryptography.fernet import Fernet, InvalidToken
import httpx
from starlette.responses import HTMLResponse, RedirectResponse, Response
from starlette.routing import Route

from . import community_pages

HOME = "/journal"
CALLBACK = HOME + "/callback"
LOGIN = HOME + "/sign-in"
LOGOUT = HOME + "/sign-out"
ORIGINAL = HOME + "/original"
FLOW_COOKIE = "__Host-petit-owner-flow"
SESSION_COOKIE = "__Host-petit-owner-session"
FLOW_SECONDS = 600
PRIVATE = {"Cache-Control": "private, no-store", "Referrer-Policy": "no-referrer",
           "X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY"}


@dataclass(frozen=True)
class OwnerOAuth:
    """Endpoints provisioned by the configured issuer for the confidential owner web client."""

    authorization_url: str
    token_url: str
    introspection_url: str
    client_secret: str = field(repr=False)

    def __post_init__(self):
        endpoint_error = "Configure the owner's HTTPS OAuth endpoints."
        for value in (self.authorization_url, self.token_url, self.introspection_url):
            try:
                endpoint = httpx.URL(value)
            except httpx.InvalidURL:
                raise ValueError(endpoint_error) from None
            if (endpoint.scheme != "https" or not endpoint.host or endpoint.userinfo or endpoint.fragment or endpoint.query
                    or (endpoint.port is not None and not 1 <= endpoint.port <= 65535)):
                raise ValueError(endpoint_error)
        if not self.client_secret:
            raise ValueError("Configure the owner's confidential OAuth client secret.")


def owner_recovery_from_environment() -> tuple[OwnerOAuth | None, bool]:
    """Resolve web recovery or an explicitly selected pre-web bearer-only recovery posture."""
    names = ["PETIT_OWNER_" + key for key in
             ("AUTHORIZATION_URL", "TOKEN_URL", "INTROSPECTION_URL", "CLIENT_SECRET")]
    client_id = os.environ.get("PETIT_PRIVATE_JOURNAL_CLIENT_ID")
    legacy_requested = os.environ.get("PETIT_OWNER_LEGACY_BEARER_RECOVERY") == "1"
    if not any(name in os.environ for name in names):
        return None, bool(client_id) and legacy_requested
    # Even an explicitly empty field is evidence of attempted web configuration.
    # A broken web grant must never silently become JWT-only authorization.
    values = [os.environ.get(name) for name in names]
    try:
        if not all(values) or not client_id or legacy_requested:
            raise ValueError("Incomplete or conflicting owner OAuth configuration.")
        return OwnerOAuth(*values), False
    except ValueError:
        warnings.warn("Owner journal recovery is unavailable. Check the owner OAuth configuration.", stacklevel=2)
        return None, False


@dataclass(frozen=True)
class LoginFlow:
    state: str = field(repr=False)
    verifier: str = field(repr=False)


@dataclass(frozen=True)
class Visit:
    access: str = field(repr=False)
    expires: float


class OwnerJournal:
    """In-memory browser visits; the cookie identifies the visit, never carries OAuth credentials.

    Anyone can start a sign-in, so an unfinished one stays in that browser's sealed cookie and costs the server nothing.
    """

    def __init__(self, settings, journal, verifier, scopes):
        self.settings = settings
        self.journal = journal
        self.verifier = verifier
        self.scopes = scopes
        self.oauth = settings.owner_oauth
        self.origin = str(httpx.URL(settings.resource).copy_with(path="/")).rstrip("/")
        self.flow_seal = Fernet(Fernet.generate_key())
        self.visits: dict[str, Visit] = {}
        self.template = Template(files("petit_mcp").joinpath("templates", "owner-journal.html").read_text(encoding="utf-8"))

    def routes(self):
        return [Route(HOME, self.home), Route(LOGIN, self.sign_in, methods=["POST"]),
                Route(CALLBACK, self.callback), Route(LOGOUT, self.sign_out, methods=["POST"]),
                Route(ORIGINAL, self.original)]

    def prune(self):
        now = time()
        self.visits = {key: value for key, value in self.visits.items() if value.expires > now}

    @staticmethod
    def redirect(path=HOME):
        return RedirectResponse(path, status_code=303, headers=PRIVATE)

    @staticmethod
    def cookie(response, name, value, max_age):
        response.set_cookie(name, value, max_age=max_age, secure=True, httponly=True, samesite="lax", path="/")

    @classmethod
    def clear_cookie(cls, response, name):
        cls.cookie(response, name, "", 0)

    def seal_flow(self, flow):
        return self.flow_seal.encrypt(json.dumps([flow.state, flow.verifier]).encode()).decode()

    def open_flow(self, request):
        """Read the unfinished sign-in this server sealed for the browser, while it is still fresh."""
        try:
            sealed = request.cookies.get(FLOW_COOKIE, "").encode()
            return LoginFlow(*json.loads(self.flow_seal.decrypt(sealed, ttl=FLOW_SECONDS)))
        except InvalidToken:
            return None

    def same_origin(self, request):
        return request.headers.get("origin") == self.origin

    def sign_in_button(self):
        return f'<form method="post" action="{LOGIN}"><button>Sign in to your private pages</button></form>'

    def page(self, heading, body, *, signed_in=False, status=200):
        nonce = token_urlsafe(18)
        sign_out = f'<form method="post" action="{LOGOUT}"><button class="secondary">Sign out</button></form>' if signed_in else ""
        authorization_origin = "https://" + urlsplit(self.oauth.authorization_url).netloc if self.oauth else ""
        return HTMLResponse(self.template.substitute(heading=escape(heading), body=body, sign_out=sign_out, nonce=nonce),
            # A same-origin form POST needs its Origin header. Cross-origin navigation still sends no referrer.
            status_code=status, headers={**PRIVATE, "Referrer-Policy": "same-origin", "Content-Security-Policy":
                f"default-src 'none'; script-src 'nonce-{nonce}'; style-src 'unsafe-inline'; img-src data:; "
                f"form-action 'self' {authorization_origin}; base-uri 'none'; frame-ancestors 'none'"})

    def reconnect(self, message, *, status=401):
        response = self.page("Open your private pages", f"<p>{escape(message)}</p>" + self.sign_in_button(), status=status)
        self.clear_cookie(response, SESSION_COOKIE)
        return response

    async def sign_in(self, request):
        if not self.same_origin(request):
            return self.page("Sign-in refused", "<p>Open your journal from the companion home.</p>", status=403)
        if not self.oauth:
            return self.redirect()
        self.prune()
        self.visits.pop(request.cookies.get(SESSION_COOKIE), None)
        flow = LoginFlow(token_urlsafe(32), token_urlsafe(48))
        challenge = base64.urlsafe_b64encode(sha256(flow.verifier.encode()).digest()).decode().rstrip("=")
        query = urlencode({"response_type": "code", "client_id": self.settings.private_journal_client_id,
            "redirect_uri": self.origin + CALLBACK, "resource": self.settings.resource, "scope": " ".join(self.scopes),
            "state": flow.state, "code_challenge": challenge, "code_challenge_method": "S256",
            # Signing out here leaves the issuer's own session open. Ask for the account again on a shared browser.
            "prompt": "login"})
        response = self.redirect(self.oauth.authorization_url + "?" + query)
        self.cookie(response, FLOW_COOKIE, self.seal_flow(flow), FLOW_SECONDS)
        self.clear_cookie(response, SESSION_COOKIE)
        return response

    async def provider_post(self, url, data):
        # Credentials and token bodies stay in the server process. Never follow endpoint redirects.
        async with httpx.AsyncClient(timeout=10, follow_redirects=False) as client:
            response = await client.post(url, data=data,
                auth=(quote_plus(self.settings.private_journal_client_id), quote_plus(self.oauth.client_secret)))
            response.raise_for_status()
            result = response.json()
            if not isinstance(result, dict):
                raise ValueError("Invalid authorization server response.")
            return result

    async def active(self, token):
        """Require live revocation evidence for the configured owner web grant."""
        try:
            result = await self.provider_post(self.oauth.introspection_url, {"token": token.token, "token_type_hint": "access_token"})
            if result.get("active") is not True:
                return False
            if result.get("client_id", token.client_id) != token.client_id or result.get("sub", token.subject) != token.subject:
                return False
            scopes = result.get("scope", " ".join(token.scopes))
            return isinstance(scopes, str) and set(self.scopes).issubset(scopes.split())
        except (httpx.HTTPError, ValueError):
            return False

    async def owner_token(self, access):
        token = await self.verifier.verify_token(access)
        if (token and token.client_id == self.settings.private_journal_client_id
                and set(self.scopes).issubset(token.scopes) and await self.active(token)):
            return token
        return None

    async def callback(self, request):
        self.prune()
        flow = self.open_flow(request)
        params = request.query_params
        if (not self.oauth or not flow or len(params.getlist("state")) != 1
                or not compare_digest(flow.state.encode(), params["state"].encode())):
            return self.redirect(HOME + "?status=reconnect")
        # Only the matching flow continues. An unrelated callback must not sign out an existing visit.
        # The issuer accepts its code once, and this response clears the flow from the browser.
        result = "reconnect"
        visit = None
        if params.get("error") == "access_denied":
            result = "cancelled"
        elif (not params.get("error") and len(params.getlist("code")) == 1
                and params.get("iss", self.settings.issuer) == self.settings.issuer):
            try:
                grant = await self.provider_post(self.oauth.token_url, {"grant_type": "authorization_code",
                    "code": params["code"], "code_verifier": flow.verifier, "redirect_uri": self.origin + CALLBACK,
                    "resource": self.settings.resource})
                access = grant.get("access_token")
                if isinstance(access, str) and str(grant.get("token_type", "")).lower() == "bearer":
                    token = await self.owner_token(access)
                    if token:
                        visit = Visit(access, token.expires_at)
            except (httpx.HTTPError, ValueError):
                result = "unavailable"
        response = self.redirect(HOME if visit else HOME + "?status=" + result)
        self.clear_cookie(response, FLOW_COOKIE)
        self.clear_cookie(response, SESSION_COOKIE)
        if visit:
            key = token_urlsafe(32)
            self.visits[key] = visit
            self.cookie(response, SESSION_COOKIE, key, max(0, int(visit.expires - time())))
        return response

    async def signed_in(self, request):
        self.prune()
        key = request.cookies.get(SESSION_COOKIE)
        visit = self.visits.get(key)
        token = await self.owner_token(visit.access) if self.oauth and visit else None
        if not token:
            self.visits.pop(key, None)
        return token

    async def sign_out(self, request):
        if not self.same_origin(request):
            return self.page("Sign-out refused", "<p>Open your journal to sign out.</p>", status=403)
        self.visits.pop(request.cookies.get(SESSION_COOKIE), None)
        response = self.redirect()
        self.clear_cookie(response, SESSION_COOKIE)
        self.clear_cookie(response, FLOW_COOKIE)
        return response

    async def read(self, token, scope=None, entry_id=None, offset=0):
        async with self.journal.connect() as conn:
            return await community_pages.private_records(conn, (self.settings.issuer, token.subject), scope, entry_id, offset)

    @staticmethod
    def selection(request):
        query = request.query_params
        scope, entry_id = query.get("scope"), query.get("entry_id")
        offset = int(query.get("offset", "0"))
        if offset < 0 or bool(scope) != bool(entry_id) or (entry_id and offset):
            raise ValueError("Invalid page selection.")
        return scope, UUID(entry_id) if entry_id else None, offset

    async def home(self, request):
        if not self.oauth:
            if self.settings.legacy_owner_recovery:
                return self.page("Your private journal", "<p>Browser recovery is unavailable on this companion. "
                    "Use your existing separately authorized owner recovery client to retrieve earlier private pages. "
                    "Ask the companion operator if you need help.</p>", status=503)
            return self.page("Your private journal", "<p>Private-page recovery is unavailable on this companion. "
                "Ask its operator to restore the owner sign-in route. Your kept pages remain in the hosted journal.</p>", status=503)
        token = await self.signed_in(request)
        if not token:
            messages = {"cancelled": "Sign-in was cancelled. You can try again when you're ready.",
                        "unavailable": "The sign-in service is temporarily unavailable. Try again later.",
                        "reconnect": "Sign-in could not be completed. Please reconnect."}
            message = messages.get(request.query_params.get("status"),
                "Your private pages are just for you. Sign in with the same account you connected to your companion.")
            if request.cookies.get(SESSION_COOKIE):
                message = "Your owner access has ended or could not be confirmed. Reconnect to see your pages."
            return self.reconnect(message, status=200)
        try:
            scope, entry_id, offset = self.selection(request)
            data = await self.read(token, scope, entry_id, offset)
        except (RuntimeError, ValueError):
            return self.page("Your private journal", '<p>These pages could not be opened. <a href="/journal">Try again</a>.</p>',
                             signed_in=True, status=503)
        label = sha256((self.settings.issuer + "\0" + token.subject).encode()).hexdigest()[:12]
        intro = f'<p class="workspace">Planet workspace {label}</p>'
        if entry_id:
            if not data["pages"]:
                return self.page("Page unavailable", intro + '<p>This page is unavailable in your journal.</p><a href="/journal">Back to your pages</a>', signed_in=True, status=404)
            row = data["pages"][0]
            return self.page(row["title"] or "Untitled page", intro + render_page(row), signed_in=True)
        body = intro + '<p>These pages are kept away from Sprout’s future recall. The two voices and saved originals remain yours to revisit.</p>'
        if not data["pages"]:
            body += '<p class="empty">No private pages in this part of your journal yet.</p>'
        for row in data["pages"]:
            link = HOME + "?" + urlencode({"scope": row["scope"], "entry_id": row["entry_id"]})
            title = escape(row["title"] or "Untitled page")
            words = row["player_text"]
            preview = words[:180] + ("…" if len(words) > 180 else "")
            body += f'<article><h2><a href="{escape(link, quote=True)}">{title}</a></h2>{stamp(row)}<p>{escape(preview)}</p></article>'
        if offset:
            body += '<p><a href="/journal">Back to newest pages</a></p>'
        if data["next_offset"] is not None:
            body += f'<p><a href="{HOME}?offset={data["next_offset"]}">Older pages</a></p>'
        return self.page("Your private journal", body, signed_in=True)

    async def original(self, request):
        if not self.oauth:
            return self.redirect()
        token = await self.signed_in(request)
        if not token:
            return self.reconnect("Reconnect to save your original.")
        try:
            scope, entry_id, _ = self.selection(request)
            if not entry_id:
                raise ValueError("Choose a page first.")
            rows = (await self.read(token, scope, entry_id))["pages"]
        except (RuntimeError, ValueError):
            return self.page("Original unavailable", '<p>The original could not be recovered. <a href="/journal">Return to your pages</a>.</p>', signed_in=True, status=503)
        pictures = originals(rows[0]) if rows else []
        number = request.query_params.get("picture", "1")
        if number not in {str(index) for index in range(1, len(pictures) + 1)}:
            return self.page("Original unavailable", '<p>No original is available for this page. <a href="/journal">Return to your pages</a>.</p>', signed_in=True, status=404)
        extension, encoded = pictures[int(number) - 1]
        name = f"journal-{entry_id}" + ("" if number == "1" else f"-{number}")
        return Response(base64.b64decode(encoded), media_type="image/" + extension,
                        headers={**PRIVATE, "Content-Disposition": f'attachment; filename="{name}.{extension}"'})


def originals(row):
    """List each verified original's type and bytes in the order the player kept them."""
    if not row["image_base64"]:
        return []
    kept = [(row["image_format"], row["image_base64"]), *((picture["format"], picture["image_base64"]) for picture in row["pictures"][1:])]
    return [("png" if kind == "png" else "jpeg", encoded) for kind, encoded in kept]


def stamp(row):
    date = (row["happened_at"] or row["recorded_at"])[:10]
    location = "Personal journal" if row["scope"] == "personal" else "Planet " + row["scope"]
    return f'<p class="stamp"><time datetime="{escape(date)}">{escape(date)}</time> · {escape(location)}</p>'


def render_page(row):
    result = f'<p><a href="{HOME}">Back to your pages</a></p><article>{stamp(row)}'
    result += f'<h2>Your words</h2><p class="words">{escape(row["player_text"] or "No words saved.")}</p>'
    result += f'<h2>Sprout’s note</h2><p class="words">{escape(row["agent_note"] or "No note saved.")}</p>'
    if row["correction"]:
        result += f'<h2>Your correction</h2><p class="words">{escape(row["correction"])}</p>'
    pictures = originals(row)
    for number, (extension, encoded) in enumerate(pictures, 1):
        which = f" {number} of {len(pictures)}" if len(pictures) > 1 else ""
        link = ORIGINAL + "?" + urlencode({"scope": row["scope"], "entry_id": row["entry_id"],
                                           **({"picture": number} if number > 1 else {})})
        result += f'<figure><img alt="Original picture{which} kept with this page" src="data:image/{extension};base64,{escape(encoded, quote=True)}">'
        result += f'<figcaption><a class="save" href="{escape(link, quote=True)}" download>Save original picture{which}</a></figcaption></figure>'
    if not pictures:
        result += '<p>No original picture was saved with this page.</p>'
    words = "\n\n".join([row["title"] or "Untitled page", row["happened_at"] or row["recorded_at"], row["scope"],
                         "Your words\n" + row["player_text"], "Sprout's note\n" + row["agent_note"]])
    if row["correction"]:
        words += "\n\nYour correction\n" + row["correction"]
    encoded = base64.b64encode(words.encode()).decode()
    return result + f'<p><a href="data:text/plain;charset=utf-8;base64,{encoded}" download="journal-page.txt">Save page text</a></p></article>'
