"""Render the operator's community connection instructions without reading player accounts."""

from html import escape
from importlib.resources import files
from string import Template
from urllib.parse import urlsplit


def setup_page(resource: str, windows_url: str | None) -> str:
    download = "<p>Use the Windows collector build supplied by your workspace operator, or the source instructions below.</p>"
    if windows_url:
        address = urlsplit(windows_url)
        if address.scheme != "https" or not address.hostname or address.username or address.password or address.fragment:
            raise ValueError("Set PETIT_WINDOWS_DOWNLOAD_URL to the public HTTPS address of the collector build.")
        download = f'<p><a class="download" href="{escape(windows_url, quote=True)}">Download the Windows x64 collector</a></p>'
    template = files("petit_mcp").joinpath("templates", "connect.html").read_text(encoding="utf-8")
    return Template(template).substitute(resource=escape(resource, quote=True), windows_download=download)
