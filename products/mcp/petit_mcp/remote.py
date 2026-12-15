"""Single-player Streamable HTTP origin behind Cloudflare Access Managed OAuth."""

import asyncio
import base64
from dataclasses import dataclass
from http.client import HTTPException, HTTPSConnection
import os
import re
from typing import Any
from urllib.parse import urlsplit
from uuid import UUID

import jwt
from mcp.server.transport_security import TransportSecuritySettings
from mcp.types import ToolAnnotations
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field
from starlette.responses import JSONResponse
import uvicorn

from .ingredients import PlanetRole
from .server import mcp, remember_journal_page


class ChatAttachment(BaseModel):
    """Top-level ChatGPT file parameter. Never retain the temporary URL."""
    model_config = ConfigDict(extra="forbid", hide_input_in_errors=True)
    download_url: str = Field(repr=False)
    file_id: str
    mime_type: str = ""
    file_name: str = ""


MAX_ATTACHMENT_BYTES = 20 * 1024 * 1024


def read_attachment(file: ChatAttachment) -> str:
    """Read only from the file service, with no redirects, URL logging or forwarded credentials."""
    host = "files.oaiusercontent.com"
    if not file.file_id.strip() or not file.download_url.startswith(f"https://{host}/"):
        raise ValueError("This attachment source is unsupported. No page was saved.")
    if file.mime_type and file.mime_type not in {"image/png", "image/jpeg", "application/octet-stream"}:
        raise ValueError("Attach a PNG or JPEG. No page was saved.")
    connection = HTTPSConnection(host, timeout=15)
    try:
        connection.request("GET", file.download_url.removeprefix(f"https://{host}"))
        with connection.getresponse() as response:
            if response.status != 200:
                raise OSError("Attachment unavailable")
            data = response.read(MAX_ATTACHMENT_BYTES + 1)
            if len(data) <= MAX_ATTACHMENT_BYTES and response.length:
                raise OSError("Incomplete attachment")
    except (HTTPException, OSError, UnicodeError, ValueError):
        raise ValueError("Could not read the attachment. Reattach the picture and retry with the same page ID.") from None
    finally:
        connection.close()
    if len(data) > MAX_ATTACHMENT_BYTES:
        raise ValueError("Attach an image of at most 20 MiB. No page was saved.")
    return base64.b64encode(data).decode("ascii")


@mcp.tool(meta={"openai/fileParams": ["picture"]},
          annotations=ToolAnnotations(readOnlyHint=False, destructiveHint=False, idempotentHint=True, openWorldHint=True))
def remember_journal_attachment(picture: ChatAttachment, entry_id: UUID, title: str = "", player_text: str = "",
                                agent_note: str = "", happened_at: AwareDatetime | None = None,
                                planet: PlanetRole | None = None) -> dict[str, Any]:
    """When asked to remember an attached ChatGPT screenshot, save the original PNG or JPEG in this private journal.
    Pass the actual file input. Use a new UUID per memory and reuse it for retries. Preserve exact player words
    separately from your agent note. Omit unknown event time. Omit planet for the personal book.
    If saving fails, say so. Never silently substitute a caption for a picture."""
    return remember_journal_page(entry_id, title, player_text, agent_note, happened_at, read_attachment(picture), planet)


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
