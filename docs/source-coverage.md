# Source coverage

## Meaning

This table states what the companion can support from each source and where a player or assistant still has to supply information.

| Question | Current evidence | Limit |
| --- | --- | --- |
| Which planet and how far along? | The official Planet Card produced personal profile, total Omnidex and six category totals for a consenting global player. | Upstream update time was unavailable. Discovery counts do not identify individual entries. |
| What changed since last time or a given date? | Compare two saved reads for the same UID and server, including per-category discoveries. Supplying a timestamp selects the last observation on or before that instant. The answer gives the actual observation dates. | Fields recorded at only one end are marked incomparable. Events between reads and the names of individual discoveries remain unknown. |
| What are today's crop bids? | A real Starmigo shop showed three crop bids, each matching the MCP reading. A headless refresh recovered the shop and market boards. | Bid period and time observed matter. An empty board is a valid observation. |
| Where should I sell? | Match the shop's crop ID against current rows returned by the Greenmarket Board, then compare proceeds for a supplied quantity. | A listed visit code may cease to work. Results cover the returned board only. |
| Did a crop reach my target price? | Save a target per unit with `watch_crop_price`. Your next plan and `list_crop_watches` compare it with the current-period home bid and matching board readings. | Checks run on demand using saved observations. An expired period needs a refresh. |
| What does my shop stock? | The first-party shop supplies seed and goods lists when available. | The connector currently returns display names and IDs. A listing is distinct from inventory. |
| What's on the web check-in calendar? | The public HoYoLAB monthly reward sequence works without sign-in. With an SDK account connection, the tool also requests today's status and optional recent reward history. | The public calendar has been verified live. Personal check-in reads have been tested with fixtures. The separate Planet Card sign-in currently supplies profile and Omnidex data. |
| What do I need to cook or craft? | Search Miracle Parade for a recipe, then use `plan_recipe` with its slug and the number of crafts. It multiplies material quantities, keeps acceptable substitutions together, and returns reported equipment and unlock details. | A recipe entry does not establish that the player knows it or owns its ingredients. Missing quantities remain unknown. |
| Which Neighbors live here? | Planet Card has a separate Neighbor request. The adapter can retain identified facts from a successful response. | A live named roster, Bond, gifts and daily interactions still need field-level qualification. |
| How much time do I have, and what matters to me? | The local journal stores player goals, priorities and time estimates. | These are deliberate player records. |
| What is in my bag, where are my planted crops, and which quests are done? | No supported automatic source has been established. | Leave these facts unknown until a source supplies them. |

Sources include the [official Planet Card](https://act.hoyolab.com/app/hyg-game-record/index.html), [official Starmigo link](https://hoyo.link/AdzZrKdB8), [pinned Chronicle client](https://github.com/seriaati/genshin.py/blob/002cb7b676c8121b48ff23d85c5fb244e6d92581/genshin/client/components/chronicle/planet.py) and [Miracle Parade API](https://api.miracleparade.com/docs).
