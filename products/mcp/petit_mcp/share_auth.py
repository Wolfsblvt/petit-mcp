"""Local OAuth storage and loopback callback for the player's community collector."""

import asyncio
from contextlib import closing, contextmanager
import json
import sqlite3
import time
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4
import webbrowser

import httpx
from cryptography.fernet import Fernet
from mcp.client.auth import OAuthClientProvider
from mcp.shared.auth import OAuthClientInformationFull, OAuthMetadata, OAuthToken, ProtectedResourceMetadata
from .collector_metadata import CALLBACK

VAULT_LABEL = "Petit Planet collector OAuth"


class CollectorLogin:
    """Keep only an encryption key in the OS vault, including on systems with short credential limits."""

    def __init__(self, path, resource: str, vault):
        self.path, self.resource = path, resource
        self.issuer_metadata = None
        self.resource_metadata = None
        self.expires_at = None
        self.refresh_in_progress = None
        with self.database() as conn:
            conn.execute("""CREATE TABLE IF NOT EXISTS login (resource TEXT PRIMARY KEY, key_id TEXT NOT NULL,
                client BLOB, tokens BLOB, expires REAL, metadata BLOB)""")
            conn.execute("""CREATE TABLE IF NOT EXISTS approvals (resource TEXT, workspace TEXT, uid TEXT, server TEXT,
                PRIMARY KEY (resource, workspace, uid, server))""")
            conn.execute("""CREATE TABLE IF NOT EXISTS shop_approvals (
                resource TEXT REFERENCES login(resource) ON DELETE CASCADE, workspace TEXT, label TEXT,
                PRIMARY KEY (resource, workspace, label))""")
            conn.execute("INSERT OR IGNORE INTO login(resource,key_id) VALUES (?,?)", (resource, uuid4().hex))
            key_id, client, tokens = conn.execute("SELECT key_id,client,tokens FROM login WHERE resource=?", (resource,)).fetchone()
            value = vault.get_password(VAULT_LABEL, key_id)
            if value is None:
                if client or tokens:
                    raise ValueError("The OS vault no longer has the key for this collector authorization.")
                value = Fernet.generate_key().decode("ascii")
                vault.set_password(VAULT_LABEL, key_id, value)
                if vault.get_password(VAULT_LABEL, key_id) != value:
                    raise ValueError("The OS vault could not preserve the collector authorization.")
            self.cipher = Fernet(value.encode("ascii"))

    @staticmethod
    def forget(path, resource: str, vault) -> bool:
        """Forget this destination even if its encryption key has already been lost."""
        if not path.is_file():
            return False
        with closing(sqlite3.connect(path, timeout=10)) as conn, conn:
            conn.execute("PRAGMA foreign_keys=ON")
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute("SELECT key_id FROM login WHERE resource=?", (resource,)).fetchone()
            if row is None:
                return False
            if vault.get_password(VAULT_LABEL, row[0]) is not None:
                vault.delete_password(VAULT_LABEL, row[0])
            conn.execute("DELETE FROM approvals WHERE resource=?", (resource,))
            conn.execute("DELETE FROM login WHERE resource=?", (resource,))
            return True

    @contextmanager
    def database(self):
        with closing(sqlite3.connect(self.path, timeout=10)) as conn, conn:
            yield conn

    async def set_tokens(self, tokens: OAuthToken):
        if self.refresh_in_progress and tokens.refresh_token is None:
            tokens.refresh_token = self.refresh_in_progress
        sealed = self.cipher.encrypt(tokens.model_dump_json().encode())
        expiry = None if tokens.expires_in is None else time.time() + tokens.expires_in
        with self.database() as conn:
            metadata = None
            if self.issuer_metadata:
                discovery = {"authorization_server": self.issuer_metadata.model_dump(mode="json"),
                             "protected_resource": self.resource_metadata.model_dump(mode="json") if self.resource_metadata else None}
                metadata = self.cipher.encrypt(json.dumps(discovery).encode())
            conn.execute("UPDATE login SET tokens=?, expires=?, metadata=? WHERE resource=?",
                         (sealed, expiry, metadata, self.resource))

    async def get_tokens(self):
        with self.database() as conn:
            sealed, expiry, metadata = conn.execute("SELECT tokens,expires,metadata FROM login WHERE resource=?",
                                                     (self.resource,)).fetchone()
        if not sealed:
            return None
        token = OAuthToken.model_validate_json(self.cipher.decrypt(sealed))
        self.expires_at = expiry
        self.issuer_metadata = self.resource_metadata = None
        if metadata:
            discovery = json.loads(self.cipher.decrypt(metadata))
            # Earlier collectors saved just the authorization server's discovery document.
            self.issuer_metadata = OAuthMetadata.model_validate(discovery.get("authorization_server", discovery))
            resource = discovery.get("protected_resource")
            self.resource_metadata = ProtectedResourceMetadata.model_validate(resource) if resource else None
        if expiry is not None:
            token.expires_in = max(0, int(expiry - time.time()))
        return token

    async def set_client_info(self, client: OAuthClientInformationFull):
        sealed = self.cipher.encrypt(client.model_dump_json().encode())
        with self.database() as conn:
            conn.execute("UPDATE login SET client=? WHERE resource=?", (sealed, self.resource))

    async def get_client_info(self):
        with self.database() as conn:
            sealed, = conn.execute("SELECT client FROM login WHERE resource=?", (self.resource,)).fetchone()
        return OAuthClientInformationFull.model_validate_json(self.cipher.decrypt(sealed)) if sealed else None

    def approved(self, workspace: str, role) -> bool:
        with self.database() as conn:
            return bool(conn.execute("SELECT 1 FROM approvals WHERE resource=? AND workspace=? AND uid=? AND server=?",
                                     (self.resource, workspace, role.uid, role.server)).fetchone())

    def approve(self, workspace: str, role):
        with self.database() as conn:
            conn.execute("INSERT OR IGNORE INTO approvals VALUES (?,?,?,?)", (self.resource, workspace, role.uid, role.server))

    def display_approved(self, workspace: str, label: str) -> bool:
        with self.database() as conn:
            return bool(conn.execute("SELECT 1 FROM shop_approvals WHERE resource=? AND workspace=? AND label=?",
                                     (self.resource, workspace, label)).fetchone())

    def approve_display(self, workspace: str, label: str):
        with self.database() as conn:
            conn.execute("INSERT OR IGNORE INTO shop_approvals VALUES (?,?,?)", (self.resource, workspace, label))

    @staticmethod
    def forget_display(path, resource: str, label: str):
        if path.is_file():
            with closing(sqlite3.connect(path, timeout=10)) as conn, conn:
                exists = conn.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='shop_approvals'").fetchone()
                if exists:
                    conn.execute("DELETE FROM shop_approvals WHERE resource=? AND label=?", (resource, label))


class CollectorOAuth(OAuthClientProvider):
    """Resume the SDK grant at the issuer that supplied its refresh endpoint."""

    async def _initialize(self):
        await super()._initialize()
        token = self.context.current_tokens
        if token is None:
            return
        metadata = self.context.storage.issuer_metadata
        client = self.context.client_info
        if not metadata or not client or str(metadata.issuer) != client.issuer:
            self.context.clear_tokens()
            return
        self.context.auth_server_url = client.issuer
        self.context.oauth_metadata = metadata
        self.context.protected_resource_metadata = self.context.storage.resource_metadata
        self.context.token_expiry_time = self.context.storage.expires_at

    async def _handle_token_response(self, response):
        self.context.storage.issuer_metadata = self.context.oauth_metadata
        self.context.storage.resource_metadata = self.context.protected_resource_metadata
        await super()._handle_token_response(response)

    async def _handle_refresh_response(self, response):
        # A successful refresh can leave the original refresh token in force (RFC 6749 §6).
        self.context.storage.refresh_in_progress = self.context.current_tokens.refresh_token
        try:
            return await super()._handle_refresh_response(response)
        finally:
            self.context.storage.refresh_in_progress = None


class BrowserConsent:
    """Accept an SDK authorization callback only on the collector's IPv4 loopback endpoint."""

    def __init__(self):
        self.result = asyncio.get_running_loop().create_future()
        self.state = None
        self.listener = None

    @staticmethod
    def authorization_url(url: str) -> str:
        """Ask for explicit consent when discovery selected OpenID Connect offline access."""
        address = httpx.URL(url)
        if "offline_access" in address.params.get("scope", "").split():
            return str(address.copy_set_param("prompt", "consent"))
        return url

    async def redirect(self, url: str):
        parts = urlsplit(url)
        if parts.scheme != "https" or not parts.hostname or parts.username or parts.password:
            raise ValueError("Use a trusted HTTPS authorization server.")
        self.state, = parse_qs(parts.query)["state"]
        callback = urlsplit(CALLBACK)
        self.listener = await asyncio.start_server(self.handle, callback.hostname, callback.port, limit=16384)
        if not await asyncio.to_thread(webbrowser.open, self.authorization_url(url)):
            raise ValueError("Open the collector in a desktop session with a browser.")

    async def handle(self, reader, writer):
        accepted = False
        try:
            headers = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=5)
            method, target, _ = headers.split(b"\r\n", 1)[0].decode("ascii").split(" ")
            parts = urlsplit(target)
            params = parse_qs(parts.query)
            states = params.get("state")
            if method == "GET" and parts.path == urlsplit(CALLBACK).path and states == [self.state] and not self.result.done():
                codes = params.get("code", [])
                if len(codes) == 1:
                    self.result.set_result((codes[0], self.state))
                    accepted = True
                elif params.get("error"):
                    self.result.set_exception(ValueError("Authorization was declined."))
            status = b"200 OK" if accepted else b"400 Bad Request"
            message = b"Return to Petit Planet to confirm sharing." if accepted else b"No authorization accepted."
            writer.write(b"HTTP/1.1 " + status + b"\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\n"
                         b"Referrer-Policy: no-referrer\r\nConnection: close\r\n\r\n" + message)
            await writer.drain()
        except (ValueError, OSError, TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError):
            pass
        finally:
            writer.close()

    async def callback(self):
        return await asyncio.wait_for(self.result, timeout=300)

    async def close(self):
        if self.listener:
            self.listener.close()
            await self.listener.wait_closed()
