"""Temporary ChatGPT file inputs for a player-selected screenshot or invitation card."""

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


IMAGE_TYPES = {"image/png", "image/jpeg", "application/octet-stream"}
CARD_TYPES = {"application/json", "text/plain", "application/octet-stream"}


def _download(file: ChatAttachment, limit: int) -> bytes:
    """Read only from the file service, with no redirects, URL logging or forwarded credentials."""
    host = "files.oaiusercontent.com"
    connection = HTTPSConnection(host, timeout=15)
    try:
        connection.request("GET", file.download_url.removeprefix(f"https://{host}"))
        with connection.getresponse() as response:
            if response.status != 200:
                raise OSError("Attachment unavailable")
            data = response.read(limit + 1)
            if len(data) <= limit and response.length:
                raise OSError("Incomplete attachment")
    except (HTTPException, OSError, UnicodeError, ValueError):
        raise ConnectionError from None
    finally:
        connection.close()
    return data


def _supported(file: ChatAttachment) -> bool:
    return bool(file.file_id.strip()) and file.download_url.startswith("https://files.oaiusercontent.com/")


def read_attachment(file: ChatAttachment) -> str:
    """Return a player-selected picture as base64."""
    if not _supported(file):
        raise ValueError("This attachment source is unsupported. No page was saved.")
    if file.mime_type and file.mime_type not in IMAGE_TYPES:
        raise ValueError("Attach a PNG or JPEG. No page was saved.")
    try:
        data = _download(file, MAX_ATTACHMENT_BYTES)
    except ConnectionError:
        raise ValueError("Could not read the attachment. Reattach the picture and retry with the same page ID.") from None
    if len(data) > MAX_ATTACHMENT_BYTES:
        raise ValueError("Attach an image of at most 20 MiB. No page was saved.")
    return base64.b64encode(data).decode("ascii")


def read_card_attachment(file: ChatAttachment, limit: int) -> bytes:
    """Return a received invitation file. Nothing is saved."""
    if not _supported(file):
        raise ValueError("This attachment source is unsupported.")
    if file.mime_type and file.mime_type not in CARD_TYPES:
        raise ValueError("Attach the invitation's .json file.")
    try:
        data = _download(file, limit)
    except ConnectionError:
        raise ValueError("Could not read the attachment. Attach the invitation file again.") from None
    if len(data) > limit:
        raise ValueError("This file is too large to be a traveling invitation.")
    return data
