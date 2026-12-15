"""Temporary ChatGPT file inputs for a player-selected screenshot."""

import base64
from http.client import HTTPException, HTTPSConnection

from pydantic import BaseModel, ConfigDict, Field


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
