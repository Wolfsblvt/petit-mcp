# Companion architecture

## Meaning

The Python application serves a single player's journal over stdio or authenticated HTTP. The native iPhone journal uses a separate Swift core and a local MCP connection to answer questions about the selected planet. The player can also open a first-party Planet Card and review a reading before saving it.

## Current Python implementation

| Component | Responsibility |
| --- | --- |
| `account.py` | Bound-role discovery, independent Chronicle profile and progress reads, source errors |
| `market.py` and `connect.py` | Recognize the official Starmigo shop and board responses, retain selected display fields, save observations while the player uses a dedicated profile |
| `catalogue.py` | Read Miracle Parade reference data, share simultaneous identical public lookups within the server, honor source cache lifetimes and report request failures |
| `alerts.py` | Send qualifying crop watches from an opted-in collector to its configured ntfy topic and retain local receipts |
| `recipes.py` | Turn a recipe into scaled cooking slots or crafting materials, resolving linked item names in one request |
| `arbor.py` | Match a dated tree level to its next reward and compare named milestones with a player's Luca budget |
| `memos.py` | Find Memo instructions, match explicitly named prerequisites to their feature unlocks and filter by Neighbor |
| `daily_tasks.py` | Match player-reported board tasks with their published objectives and identify activities shared by several open tasks |
| `snowfall.py` | Budget Snowspring Archiboos for a Keepsake and use reported Starsea encounters and Bond levels to plan a seasonal invitation |
| `ingredients.py` | Compare cooking slots and alternatives with recorded item counts, tracking how much of each stack remains available |
| `neighbors.py` and `visits.py` | Order visits using the roster and journal, then match public gift preferences to the same planet’s dated bag and allocate a shared packing list |
| `journal.py` | Local goals and observations scoped to a verified role |
| `server.py` | MCP operations, recommendation ordering and evidence accompanying an answer |

MCP clients can read `what_should_i_do_next` from `structuredContent` using its advertised output schema. Each recommendation includes the action, reason and source, alongside evidence specific to that activity. The session budget and settings describe which goal estimates fit and where the player's preferences came from. A client reading the JSON text still receives the existing plan. In the structured result, a null optional reward or harvest field means that comparison was not supplied.

The private installation uses SQLite and a directory for one player's dedicated browser connection. A remote origin can instead receive normalized readings from that collector. The [private HTTP guide](private-origin.md) describes the access boundary. A community service for unrelated players also needs per-player authorization, storage isolation, revocation and an operated endpoint.

## Selected native architecture

The [Swift package](../products/ios/Package.swift) reads normalized, role-scoped Planet Cards and Chronicle observations. Its progress comparison reports gains, decreases and fields observed on only one date. It preserves both source names and times.

The local history uses a Core Data SQLite file per local journal ID in Application Support. It saves the role, source, observation time and recognized progress counters. Later sections from the same observation extend that reading. The [SwiftUI journal](../products/ios/App/PlanetJournalView.swift) shows changes and dated readings offline. Files imports and player-selected Planet Cards have separate journals. The built-in sample opens independently.

The [Planet Card sheet](../products/ios/App/PlanetCardSheet.swift) opens HoYoLAB in the app’s WebKit data store. At the player’s request, an isolated script on the official card reads the profile and Omnidex for the displayed UID and region through the first-party resources used by that page. WebKit handles sign-in. Only recognized progress counters, their observation time, source and role reach the review screen. Saving takes a distinct player action. Account-bound role discovery and physical-device login remain under development.

The [local MCP session](../products/ios/Sources/PlanetTools/LocalPlanetSession.swift) connects a client and server through the Swift SDK’s in-memory transport. Opening a planet scopes the session to its saved readings. The questions screen discovers the available tools and invokes the chosen operation through MCP. The tools can show counters from the latest reading, recommend a collection visit and compare two dated readings. The app opens no network listener for these calls.

The selected assistant design uses Apple’s on-device model by default. Optional Apple Private Cloud Compute, OpenAI and Claude providers change where inference runs while tool execution remains on the phone. Model-directed tool selection and discovery are part of that design.

The [native goal journal](../products/ios/Sources/PlanetCore/PlayGoals.swift) stores player-authored goals and session budgets in an atomic Application Support document. A single actor serves the device’s windows. The home plan has its own scope. Saved planet plans carry the local journal ID, UID and server, and the sample uses an in-memory journal. The native list and the MCP session use the same priority and time-budget calculation.

Port the useful Python behavior and source semantics without requiring Python, a desktop collector or a hosted Petit endpoint on the native path. The current private/hosted distributions remain independent products. See [the native companion design](ios-companion.md) for the execution boundary, account-access work, provider qualifications and public distribution acceptance.
