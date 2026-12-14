"""Choose the local journal before registering MCP tools and handshake instructions."""

import argparse
from contextlib import nullcontext

from .sample import temporary_planet


def main(argv: list[str] | None = None) -> None:
    """Run one stdio server per client, with an optional disposable practice journal."""
    parser = argparse.ArgumentParser(prog="petit-mcp", description="Start the Petit Planet MCP server on stdio.")
    parser.add_argument("--sample", action="store_true", help="Practice on fictional readings until the server stops.")
    args = parser.parse_args(argv)
    with temporary_planet() if args.sample else nullcontext():
        from .server import mcp

        mcp.run(transport="stdio")


if __name__ == "__main__":
    main()
