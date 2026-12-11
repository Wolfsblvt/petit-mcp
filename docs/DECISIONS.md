# Product decisions

## Meaning

These choices explain why the companion is built this way.

### Start with the player's next action

Different players prioritize different activities. Wolf selected “what should I do next/first” as the opening question. Selling a harvest and completing a collection both belong in that decision. Recommendations should use actual evidence and the player's priorities.

### Preserve source access for hosted modifications

Wolf selected AGPL-3.0-or-later. Use it for original project code. Upstream game data, art and catalogue material keep their own terms.

### Use the Python account client and MCP SDK

The maintained genshin.py client already handles bound roles and Petit Planet Chronicle requests. Building on it keeps signing and upstream identity handling in one place. A second backend runtime would add a protocol port or a bridge. Revisit this choice if the released client loses the necessary account paths.
