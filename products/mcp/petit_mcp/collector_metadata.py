"""Public OAuth client description for the desktop collector of a community installation."""

from typing import Literal
from urllib.parse import urljoin

from mcp.shared.auth import OAuthClientMetadata

CALLBACK = "http://127.0.0.1:41283/callback"
DOCUMENT_PATH = "/oauth/desktop-collector.json"


class NativeClientMetadata(OAuthClientMetadata):
    """Identify a native public client for both registration and URL-based discovery."""

    application_type: Literal["native"] = "native"


def client_metadata(*, offline_access: bool = False) -> NativeClientMetadata:
    return NativeClientMetadata(client_name="Petit Planet collector", redirect_uris=[CALLBACK],
        token_endpoint_auth_method="none",
        scope="planet.read planet.write" + (" openid offline_access" if offline_access else ""),
        client_uri="https://github.com/Wolfsblvt/petit-mcp")


def document(resource: str, *, offline_access: bool = False) -> dict:
    return {**client_metadata(offline_access=offline_access).model_dump(mode="json", exclude_none=True),
            "client_id": urljoin(resource, DOCUMENT_PATH)}
