"""Single-player Streamable HTTP origin behind Cloudflare Access Managed OAuth."""

import asyncio
from dataclasses import dataclass
import os
import re
from urllib.parse import urlsplit

import jwt
from mcp.server.transport_security import TransportSecuritySettings
from starlette.responses import JSONResponse
import uvicorn

from .server import mcp


@dataclass(frozen=True)
class Settings:
    team: str
    audience: str
    email: str
    public_url: str

    def __post_init__(self):
        if not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?", self.team):
            raise ValueError("Set PETIT_ACCESS_TEAM to your Access team slug.")
        url = urlsplit(self.public_url)
        if url.scheme != "https" or not url.hostname or url.path != "/mcp" or url.query or url.fragment or url.username or url.password:
            raise ValueError("Set PETIT_PUBLIC_URL to the HTTPS /mcp endpoint.")
        if not self.audience or not self.email:
            raise ValueError("Configure the Access application audience and admitted player email.")

    @property
    def issuer(self):
        return f"https://{self.team}.cloudflareaccess.com"


class PrivateOrigin:
    """Authenticate each request for a single player's state before passing it to MCP."""

    def __init__(self, app, settings: Settings, keys=None):
        self.app = app
        self.settings = settings
        self.keys = keys or jwt.PyJWKClient(settings.issuer + "/cdn-cgi/access/certs", timeout=5)

    def verify(self, token: str):
        signing_key = self.keys.get_signing_key_from_jwt(token)
        return jwt.decode(token, signing_key.key, algorithms=["RS256"], issuer=self.settings.issuer,
                          audience=self.settings.audience, options={"require": ["exp", "iss", "aud", "sub"]})

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        headers = [v for k, v in scope["headers"] if k.lower() == b"cf-access-jwt-assertion"]
        claims = None
        if len(headers) == 1:
            try:
                claims = await asyncio.to_thread(self.verify, headers[0].decode("ascii"))
            except jwt.PyJWKClientConnectionError:
                return await JSONResponse({"error": "authorization_keys_unavailable"}, 503)(scope, receive, send)
            except (UnicodeError, jwt.PyJWTError, ValueError):
                pass
        if not claims:
            return await JSONResponse({"error": "authentication_required"}, 401)(scope, receive, send)
        if claims.get("email") != self.settings.email:
            return await JSONResponse({"error": "access_denied"}, 403)(scope, receive, send)
        return await self.app(scope, receive, send)


def application(settings: Settings, keys=None):
    """Build the single-user origin. The managed edge serves client OAuth discovery."""
    public = urlsplit(settings.public_url)
    mcp.settings.stateless_http = True
    mcp.settings.json_response = True
    mcp.settings.transport_security = TransportSecuritySettings(
        enable_dns_rebinding_protection=True,
        allowed_hosts=[public.netloc, "127.0.0.1:*", "localhost:*"],
        allowed_origins=[f"https://{public.netloc}"],
    )
    return PrivateOrigin(mcp.streamable_http_app(), settings, keys)


def main():
    try:
        settings = Settings(*(os.environ[k] for k in ("PETIT_ACCESS_TEAM", "PETIT_ACCESS_AUDIENCE",
                                                      "PETIT_ACCESS_EMAIL", "PETIT_PUBLIC_URL")))
        if not os.environ.get("PETIT_STATE_DIR"):
            raise ValueError("Set PETIT_STATE_DIR to the admitted player's private storage directory.")
        port = int(os.environ.get("PETIT_PORT", "8186"))
    except (KeyError, ValueError) as error:
        raise SystemExit(f"Private origin configuration incomplete: {error}") from None
    uvicorn.run(application(settings), host="127.0.0.1", port=port, proxy_headers=False, access_log=False)
