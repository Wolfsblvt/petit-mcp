"""Keep a test away from the live public site."""

from unittest.mock import patch


def without_public_tables(test) -> None:
    """Public reads answer as unavailable, and nothing about them outlasts the test. Supply tables with a patch of your own."""
    for change in (
        patch("petit_mcp.catalogue._read_public_reference", return_value={"status": "source_unavailable"}),
        patch.dict("petit_mcp.catalogue._responses", clear=True),
        patch.dict("petit_mcp.catalogue._retry_at", clear=True),
    ):
        change.start()
        test.addCleanup(change.stop)
