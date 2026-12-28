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
| `ingredient_groups.py` | Rebuild a slot's whole ingredient list from the public crop, forage and creature tables and the card's own total, keeping a player's own stacks and a few cheap options in view and counting the rest. The phone does the same in `IngredientTables.swift` and `RecipeGuide.swift` |
| `recipe_book.py` | Validate dated learned and locked marks for a selected planet, reconcile them with legacy discovery evidence and preserve both sources in recipe advice |
| `cooking_progress.py` | Validate dated cooking-screen reports, reconcile independent Chef Level, XP, proficiency and game-day observations, compare public milestones and budget alternate dish rotations and quest recipes against the selected planet's bag |
| `museum.py` | Validate dated, sourced donation marks keyed by canonical creature ID and planet, independent of discovery and goals |
| `arbor.py` | Match a dated tree level to its next reward and compare named milestones with a player's Luca budget |
| `memos.py` | Find Memo instructions, match explicitly named prerequisites to their feature unlocks and filter by Neighbor |
| `daily_tasks.py` | Match player-reported board tasks with their published objectives and identify activities shared by several open tasks |
| `saved_tasks.py` | Keep a dated personal or planet-specific board in SQLite. Revision checks protect counter edits and full replacements, while the reading-only transfer leaves these reports private |
| `snowfall.py` | Budget Snowspring Archiboos for a Keepsake and use reported Starsea encounters and Bond levels to plan a seasonal invitation |
| `ingredients.py` | Compare cooking slots and alternatives with recorded item counts, tracking how much of each stack remains available. |
| `bag_names.py` | Name dated stacks from the whole public name index on the companion's host, and match transcribed stack labels. Plans continue with catalogue IDs when the index is down |
| `vignettes.py` and `gathering.py` | Compare the public Vignette directory locally against a planet's dated bag and supplied observations, then resolve acquisition and crafting for a selected setup using the same count comparison |
| `catching.py` | What can I catch: the public creature table narrowed by kind, season, in-game hour, weather, region or habitat, with a planet's own discoveries and donation marks joined on this host. It leaves out catalogue descriptions |
| `gift_finder.py` | Who would like this: start from one item and show each Neighbor's listed reaction, from an exact gift listing or a liked trait, with the Neighbors on a planet first, their dated Favor and gifts reported since the reset |
| `neighbors.py` and `visits.py` | Order visits using the roster and journal, then match public gift preferences to the same planet’s dated bag and allocate a shared packing list. A stop without a packed gift can suggest a learned dish that fits a documented like, without reserving its ingredients |
| `journal.py` | Local goals shared across planets and observations scoped to a verified role |
| `bag_changes.py` | Keep up with me: match said item names, change each saved count from its own count, repeat safely by `change_id` and take a change back |
| `week.py` | Tell me my week: join pages, places, visits, cooking, donations, discoveries, finished goals and profile readings for a stretch, separating when it happened from when it was written down |
| `pages.py` and `community_pages.py` | Dated journal pages with both voices, an optional place and an original picture. Private pages stay out of recall |
| `outings.py` | Take me somewhere: the phone's outing selection over recallable pages and open goals with a creature clue, hint first |
| `book.py` | A little book to keep and a postcard: one offline, script-free HTML file from chosen pages. Made files wait briefly in memory, in each player's own share, for their owner's card or single-use link, and are made one at a time. The file's handle goes to the card alone. Pages and size are chosen from stored records before any picture is read. A postcard's pictures are new upright JPEG copies made with Pillow |
| `places.py` | Revisit a place: one named corner's journal pages in order, its first and latest picture, and open goals that mention it |
| `invitations.py` | Traveling invitation cards in the phone's file format, shared as text or a file. Received words are presented as the sender's |
| `traveling_recipes.py` | Pass the Bowl recipe cards in the phone's file format, one changed ingredient per version |
| `goal_edits.py` and `planning.py` | Apply the same goal changes in both journals and schedule open goals within the player's time budget |
| `server.py` | MCP operations, recommendation ordering and evidence accompanying an answer |

MCP clients can read `what_should_i_do_next` from `structuredContent` using its advertised output schema. Each recommendation includes the action, reason and source, alongside evidence specific to that activity. The session budget and settings describe which goal estimates fit and where the player's preferences came from. A client reading the JSON text still receives the existing plan. In the structured result, a null optional reward or harvest field means that comparison was not supplied.

The private installation uses SQLite and a directory for one player's dedicated browser connection. A remote origin can instead receive normalized readings from that collector. The [private HTTP guide](private-origin.md) describes the access boundary. A community service for unrelated players also needs per-player authorization, storage isolation, revocation and an operated endpoint.

Recipe-book observations occupy their own SQLite and PostgreSQL tables keyed by planet and canonical recipe ID. Community rows also carry the authenticated issuer and player. Both save paths reject observations more than two minutes in the future, preserve a newer mark and require explicit confirmation to replace a contradictory mark at the same instant. Recipe planners join the dated marks and original collection entries in one read. Full v20 player files retain the marks, and the community workspace's export and reviewed erase include them. Reading-only transfer leaves them in the player's journal.

## Selected native architecture

The [Swift package](../products/ios/Package.swift) reads normalized, role-scoped Planet Cards and Chronicle observations. Its progress comparison reports gains, decreases and fields observed on only one date. It preserves both source names and times and flags mixed sources or simultaneous observations. In “What changed on my planet?”, choose a reading source to compare two readings from that source. The local MCP operation `compare_planet_readings` applies the same optional `source` filter before choosing either end of the interval, including a `since` baseline.

The local `get_returning_player_brief` operation joins progress, resident lists, player collection reports, home bids and shop shelves in one answer. A selected planet scopes progress, resident lists and player reports. Home shop displays belong to this device’s saved Starmigo history and have no planet ID. Each section chooses its own latest and baseline readings. The `source` filter applies to planet counters. A report offset pages player reports after the same comparison date. The app opens this operation from Saved readings or Ask the journal. [Native report operations](../products/ios/Sources/PlanetTools/ReadingReport.swift)

The local history uses a Core Data SQLite file per local journal ID in Application Support. It saves the role, source, observation time, planet and galaxy names, recognized progress counters, dated profile activity and any observed Neighbor roster. Later sections from the same observation extend that reading. The [SwiftUI journal](../products/ios/App/PlanetJournalView.swift) shows changes and dated readings including resident names offline. Files imports and player-selected Planet Cards have separate journals. The built-in sample opens independently.

[Saved data](../products/ios/App/SavedDataView.swift) reviews one journal, UID and server or the device plan. It compares each store with the reviewed content before changing it. The two stores have separate commits. Removing the plan first keeps the planet accessible if writing the plan file fails. If the readings cannot be removed, the app reports the cleared plan and keeps the planet row for another review. No assistant tool performs this removal.

The [Planet Card sheet](../products/ios/App/PlanetCardSheet.swift) opens HoYoLAB in the app’s WebKit data store. At the player’s request, an isolated script on the official card reads the profile and Omnidex for the displayed UID and region through the first-party resources used by that page. WebKit handles sign-in. The review shows the role, observation time, progress counters and any reported registration time, last login and online status. Saving takes a distinct player action. Profile activity stays with that observation through import, storage and export. It never counts toward progress. Account-bound role discovery and physical-device login remain under development.

The [local MCP session](../products/ios/Sources/PlanetTools/LocalPlanetSession.swift) connects a client and server through the Swift SDK’s in-memory transport. Opening a planet scopes the session to its saved readings. The questions screen discovers the available tools and invokes the chosen operation through MCP. The tools can show counters from the latest reading, recommend a collection visit and compare two dated readings. The app opens no network listener for these calls.

On compatible devices, native chat uses Apple’s Foundation Models framework. It discovers local journal questions over MCP, can look up a public recipe and can change a play goal at the player’s request. The on-device model is the default. Xcode 27 builds on iOS 27 also offer [Private Cloud Compute](https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute) in a separate conversation. Tool selection starts locally. The chosen answering model can discover more operations and receive their results. Each conversation owns its transcript and interrupted tool results. The journal and MCP operations stay on the phone.

The [web check-in guide](../products/ios/Sources/PlanetCore/WebCheckIn.swift) reads HoYoLAB’s public monthly sequence without cookies. It preserves repeated rewards and uses an optional player count locally to find the next occurrence of a chosen reward. This request is independent of the Planet Card and cannot read personal status or claim a reward.

The simulator exercises chat availability. Physical device answers, the Apple cloud entitlement and distribution eligibility remain to be verified. [API chat](planet-journal/README.md#openai-or-claude-api-chat) offers OpenAI and Claude separately from Apple conversations. The player chooses a provider and a model. Each conversation opens a fresh public guide catalogue unless the player includes their journal. Saving a key is optional and uses a separate device-only Keychain item per provider.

Chat keeps each local MCP reply alongside the answer. Only the tool text goes into model history. Timed price replies carry an on-device check for the same journal, planet and inputs. Chat can repeat those reads against the open shop display and the current plan. A saved recipe check omits any online gathering search. Rechecking leaves the original message and model transcript intact.

[ModelTurn](../products/ios/Sources/PlanetTools/ModelTurn.swift) handles one question in the [OpenAI Responses](https://developers.openai.com/api/docs/guides/function-calling) or [Claude Messages](https://platform.claude.com/docs/en/agents-and-tools/tool-use/handle-tool-calls) format. It advertises the open MCP catalogue and runs complete tool requests locally. It keeps results in memory for the next request, rejects repeated call IDs and stops after an uncertain operation.

[ModelExchange](../products/ios/Sources/PlanetTools/ModelExchange.swift) sends the question and tool results to the selected provider in one ephemeral URL session. It uses the player’s API key only for that turn. A separate account lookup lists [OpenAI models](https://developers.openai.com/api/reference/resources/models/methods/list) or pages through [Claude models](https://platform.claude.com/docs/en/api/models/list) without a journal. A listed model may lack tool support. Both paths use [Claude API version 2026-10-21](https://platform.claude.com/docs/en/api/migration-2026-10-21) for Anthropic requests. The direct API connections and Keychain still need independent review and live verification on a phone.

For [streamed Responses](https://developers.openai.com/api/docs/guides/streaming-responses), only a completed response can run tools. Claude uses a complete Messages body. After a lost follow-up, resuming the same turn sends the saved tool results again. After an answer, `followUp` starts a new question with the same model, provider and local MCP session. The in-memory history preserves the [Responses output items](https://developers.openai.com/api/docs/guides/conversation-state) or [Messages content blocks](https://platform.claude.com/docs/en/build-with-claude/working-with-messages), including prior tool results. The new question has its own receipts and rejects call IDs already used in its history.

The package tests use synthetic replies and a real in-process journal. Neither provider is connected to the app yet. Account access, consent, network transport and live inference remain unverified.

The [native goal journal](../products/ios/Sources/PlanetCore/PlayGoals.swift) stores player-authored goals and session budgets in an atomic Application Support document. A single actor serves the device’s windows. The home plan has its own scope. Saved planet plans carry the local journal ID, UID and server, and the sample uses an in-memory journal. The native list and the MCP session use the same priority and time-budget calculation.

Cooking goals can retain the public recipe details the player selected. Opening a goal or asking the local MCP for its saved recipe reads the same plan-scoped copy. A fresh catalogue lookup sends the recipe name or slug to Miracle Parade.

The [home shop journal](../products/ios/Sources/PlanetCore/HomeShop.swift) stores a dated crop display from Files or the official global Starmigo event. The [live reader](../products/ios/Sources/PlanetCore/StarmigoShop.swift) reads the home shop in WebKit’s isolated client world. When the player includes the board, it also reads the global event’s default crop listings during the same visit. WebKit supplies its own session. The projection keeps home crop IDs, labels, bids and price deadline. [Shop shelves](../products/ios/Sources/PlanetCore/ShopShelf.swift) keep only item IDs and labels per dated seed or goods display. The app and personal `get_shop_stock_changes` compare each shelf’s latest display with its previous display or with the last one at or before `since`. A missing ID on the earlier display makes additions uncertain. On the later display it makes removals uncertain. For the board it keeps the row count and current listings identified by crop, bid and buyer code. The player reviews the result before saving it. The source supplies no planet ID.

[Home price history](../products/ios/Sources/PlanetCore/CropPriceHistory.swift) stores dated home bids alongside the selected display. Older records contain no board or buyer listings. History is local to the device and exact grade ID. The personal plan’s `get_crop_price_history` operation pages the same dated comparisons as the native view. Missing or conflicting quotes interrupt adjacent changes.

The import also keeps an optional crop board when the latest home display belongs to the same collector visit. The [crop comparison](../products/ios/Sources/PlanetCore/CropBoard.swift) matches item IDs, groups current listings by buyer code, and excludes buyers whose bids disagree or are incomplete. It reports the best confirmed reachable bid on the displayed board and the gain for one stack over its home bid. The shop’s deadline bounds a current recommendation.

The [Omnidex guide](../products/ios/Sources/PlanetCore/OmnidexProgress.swift) ranks unfinished categories from one dated reading. Each planet’s plan remembers whether to rank by discoveries remaining or fraction collected. Partially reported categories are visible in the guide and excluded from the ranking.

Port the useful Python behavior and source semantics without requiring Python, a desktop collector or a hosted Petit endpoint on the native path. The current private/hosted distributions remain independent products. See [the native companion design](ios-companion.md) for the execution boundary, account-access work, provider qualifications and public distribution acceptance.
