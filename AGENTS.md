# Working on Petit Planet MCP

## Meaning

This repository owns an unofficial player companion and its MCP interface. Read [the vision](docs/VISION.md) and [the map](docs/PROJECT-MAP.md) before changing product behavior.

Keep public examples synthetic. Distinguish provider observations, catalogue reference data, player records and derived recommendations. A category total alone cannot identify an item a player owns. Keep private connection material and deployment configuration outside this checkout.

The maintainer works on main during early development. Squash accepted contributor pull requests. Preserve useful authorship.

Install with `uv sync --locked`. Run the offline suite with `uv run --locked --extra community python -m unittest discover -s tests`, package with `uv build`, and serve stdio with `uv run petit-mcp`. See [Development](docs/DEVELOPMENT.md) for private connections.
