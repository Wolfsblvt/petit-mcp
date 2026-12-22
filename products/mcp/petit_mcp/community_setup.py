"""Render the operator's community connection instructions without reading player accounts."""

from html import escape
from importlib.resources import files
from string import Template
from urllib.parse import urlsplit


def setup_page(resource: str, windows_url: str | None, *, owner_browser: bool, legacy_owner_recovery: bool) -> str:
    download = "<p>Use the Windows collector build supplied by your workspace operator, or the source instructions below.</p>"
    if windows_url:
        address = urlsplit(windows_url)
        if address.scheme != "https" or not address.hostname or address.username or address.password or address.fragment:
            raise ValueError("Set PETIT_WINDOWS_DOWNLOAD_URL to the public HTTPS address of the collector build.")
        download = f'<p><a class="download" href="{escape(windows_url, quote=True)}">Download the Windows x64 collector</a></p>'
    recovery = "Revisit pages you kept away from Sprout’s recall. Use your separate owner sign-in to read both voices and save the original pictures."
    if legacy_owner_recovery:
        recovery = "Browser recovery is unavailable here. Earlier private pages can be recovered with your existing separately authorized owner recovery client."
    elif not owner_browser:
        recovery = "Private-page recovery is currently unavailable here. Open your journal for recovery information."
    template = files("petit_mcp").joinpath("templates", "connect.html").read_text(encoding="utf-8")
    return Template(template).substitute(resource=escape(resource, quote=True), windows_download=download,
                                         private_journal_intro=escape(recovery))
