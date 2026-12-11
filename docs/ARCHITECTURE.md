# Companion architecture

## Meaning

One Python application serves a local player over MCP stdio. Its read and planning functions can also support future authenticated service clients.

| Component | Responsibility |
| --- | --- |
| `account.py` | Bound-role discovery, independent Chronicle profile and progress reads, source errors |
| `market.py` and `connect.py` | Recognize the official Starmigo shop and board responses, retain selected display fields, save observations while the player uses a dedicated profile |
| `catalogue.py` | Read Miracle Parade reference data, share simultaneous identical public lookups within the server, honor source cache lifetimes and report request failures |
| `alerts.py` | Send qualifying crop watches from an opted-in collector to its configured ntfy topic and retain local receipts |
| `recipes.py` | Turn a recipe into scaled cooking slots or crafting materials, resolving linked item names in one request |
| `ingredients.py` | Compare cooking slots and alternatives with recorded item counts, tracking how much of each stack remains available |
| `journal.py` | Local goals and observations scoped to a verified role |
| `server.py` | MCP operations, recommendation ordering and evidence accompanying an answer |

The private prototype uses one local SQLite journal and a directory for one player's browser connection. Hosted operation will require separate service identity, verified account ownership, durable multi-user storage, revocation and an operated endpoint. A local stdio process has a different trust boundary from that service.
