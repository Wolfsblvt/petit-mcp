# Community planning origin

## Meaning

This development server lets two authenticated players maintain separate plans and Planet Card readings in one PostgreSQL database. Each player can save a goal, ask what fits a play session, look up a recipe and check the public monthly reward calendar. Public registration, direct game-account linking, and hosted background refresh are under development. The public project currently offers source code.

## Remember a place together

Ask “Remember this bench. I moved it for the sunset.” Choose the connected workspace and specify a planet, or keep it in the workspace’s personal book. A write connection can save a dated page, record a correction or forget a page. A client with read access to that workspace can search either voice or both and open the original picture. Other players have separate books, even when they use identical planet numbers.

Saving here sends your selected text and original picture to the community host. The save receipt identifies the hosted workspace as the destination. Check the image for names, identifiers and location metadata first. A page can hold up to 32 PNG or JPEG originals in order, 20 MiB combined. A ChatGPT attachment saves one. The [ChatGPT file route](private-origin.md#remember-an-attached-screenshot) has the same client limitations as the private origin.

Ask to see an old page with its picture. A compatible card shows the title, date, both voices and the original, with **Next picture** for pages with more than one. In a text-only chat, the assistant can give the saved words and date. Use a chat with journal cards to see the hosted picture.

Ask “Save this just for me” to start with assistant recall off or “Hide that page from yourself” for an existing page. The card's **Keep just for me** button still works. If separate owner access is unavailable, the workspace declines the private save before storing anything. Keep the page in your local phone journal in that case. When the request succeeds, your page and originals stay on the community host and you can read them through your private journal below. This chat may still contain words and pictures it already received. Exports and operator backups have their own lifetimes.

Workspace MCP export includes recallable words, corrections and numbered picture references. Withheld pages contribute a count to the reviewed workspace, but their IDs, words and picture references are excluded from MCP exports and search. Retrieve each recallable original with `open_journal_picture` and its `picture_number`; use the independent owner route below for withheld originals. A reviewed workspace clear includes withheld pages. Undo and clearing a withheld page retain only the scoped UUID needed to prevent delayed saves from recreating it. Hosted journal writes and reviewed clear serialize within the authenticated workspace. If a privacy withdrawal changes the reviewed data while clear is waiting, review the new revision before clearing again.

### Take a picture off one page

A write connection can [add a picture to a saved page](private-origin.md#add-a-picture-to-a-page) or [remove or replace one picture](private-origin.md#take-a-picture-off-one-page) in its hosted workspace. The connected private companion and phone keep their own copies.

### Keep a page with a goal

Ask “Save a goal from that page about the pond” or “Add today’s page to my greenhouse goal.” [The same goal tools](private-origin.md#remember-why-you-made-a-goal) work in your workspace. Saving and adding pages require `planet.write`. With `planet.read`, `list_goals` shows the current words and corrections from your recallable pages. Workspace export keeps their links alongside the page records. Withdrawing a page hides its link and title from both answers.

### Recover a withheld hosted page

Open the community Home address and choose **Open your private journal**. Sign in with the same companion account you connected to your assistant, using the separate owner consent. Your private journal opens without needing a planet number or page ID. Select a page to read your words, Sprout's note and any correction, and see the original picture. **Save original picture** downloads the verified saved bytes to your device. **Save page text** saves the title, date, journal, both voices and any correction as plain text, including pages without a picture. Sign out when you finish on a shared browser. That closes your private journal here and leaves you signed in at the sign-in service, so sign out there too if others use the browser. Opening the private journal again asks the sign-in service for your account each time. If you cancel sign-in, your grant ends, or the owner service cannot confirm access, reconnect from the journal. A temporarily unavailable recovery route does not erase the hosted pages.

The community server's separate HTTPS owner endpoint is `GET /mcp/v1/private-journal-pages`. It requires an authorization-server grant of `planet.read` and `planet.journal.private` for the same player and the client ID configured in `PETIT_PRIVATE_JOURNAL_CLIENT_ID`. Reserve this client and grant for owner-operated recovery. Ordinary MCP clients receive neither that grant nor any tool for retrieving withheld content, including clients that disregard app-only visibility hints.

Start with `GET /mcp/v1/private-journal-pages` without a planet or page ID. It lists withheld pages from all your journals, including planets with no other workspace records. Each result includes its `scope`, `entry_id` and both voices. The endpoint returns up to 20 pages in a stable newest-first order and supplies `next_offset` only when there are more. Pass that value as `offset` to continue. Changes to the journal between requests can shift this list; start again if the contents change.

Select the returned `scope` to list only that journal. To retrieve a particular original, give both `scope` and `entry_id` from the chosen row. The response includes the first verified original in `image_base64` with its saved `image_format` and `image_sha256`. `pictures` lists every original in order, and each one after the first carries its own `image_base64`. The personal scope is `personal`; alternatively give the planet's `uid` and `server` together instead of `scope`. An `entry_id` alone addresses the personal book. Save the response privately on the device and decode the image there. Keep the owner's access token in the recovery client. The endpoint sends `Cache-Control: private, no-store`.

Provision and qualify the separate owner web client and scope before enabling hosted withdrawal. Without a complete owner web configuration the hosted card refuses new withdrawal and the page remains recallable. The operator can deliberately select legacy bearer-only recovery for an existing separately authorized API client retrieving previously withheld pages. Incomplete or invalid web configuration disables private reads altogether until repaired. Home and the private journal describe the available recovery path. This recovery scope is intentionally outside ordinary MCP discovery. The browser journey uses a confidential authorization-code client with PKCE and active-token introspection; the token stays server-side for the current browser visit. Real owner-client registration, consent and recovery against a hosted deployment remain to be qualified.

## Take me somewhere

Ask “Take me somewhere” with a mood and how many minutes you have. The workspace gives a hint first and the outing on request, with the page or saved clue behind it. Ask for somewhere you haven’t thought about in a while to start with the place your journal has been quiet about for longest. It reads only your own recallable pages for the chosen planet or the personal book, plus your open goals with a `hint` clue. Pages you kept private never shape a suggestion. Another player’s pages never appear, even for the same planet number. A read-only connection can ask for outings. Keeping a memory afterwards needs write access and saves the outing’s place with the page.

Ask “How has my river bench changed?” to revisit a place you named on your pages, or ask about an open goal at a place with no memory yet. The workspace keeps memory pages and open goals distinct; a goal is a plan, not evidence that something happened. It names the first and latest memory picture so the assistant can open both beside each other. Pages kept just for you stay out.

Ask “What can I fish in winter, and where?” or “Who should I give my strawberries to?” The workspace answers from the public catalogue and tells your own discoveries, donations and Neighbors apart from what it does not know. It reads only your marks and roster for the planet you name, and sends none of them to the catalogue. A read-only connection can ask both.

Ask “I want to decorate my house in a cozy cottage style, what should I get?” to get furniture sets and pieces that suit the mood, with the reason shown apart from what the catalogue lists. Opening a set lists shop prices and, when you say which pieces you have, what is still missing. Keeping the look with your goals needs write access; a read-only connection can ask for ideas and reopen a kept look. Your words and pieces are compared on this server and never sent to the catalogue.

Traveling invitations and **Pass the Bowl** recipes work the same as on the [private origin](private-origin.md#take-me-somewhere). Making or opening a card stores nothing in the workspace.

A [little book to keep](private-origin.md#a-little-book-to-keep) and a postcard work as on the private origin, from your own recallable pages only. A read-only connection can make one. Only the session that made the file can collect it through the card. In hosts that can only open links, the card makes a link under `/books/` that works once and expires after ten minutes. A browser carries no workspace token, so this link is the one handover that the owner's sign-in does not guard. The link is made inside the owner's session and never reaches the assistant, because the file's handle goes to the card alone. In an app that shows no card, this server cannot hand the file over, and the assistant is told to say so plainly and suggest an app that shows cards. A link check or preview that only asks for the headers does not use the link up. Files are made one at a time, so a second request waits its turn. Made files stay in the server's memory only. A restart or a second server instance forgets them, and you can ask for the book again. Each player has their own share of the waiting space, so another player's files never push yours out. Taking a page back, keeping it private, removing it or clearing the workspace also drops any waiting file that holds it, and its link. A file that was being made at that moment is not kept, and the player is asked to try again. A postcard's pictures are new copies without the original photo's capture details, such as where and when it was taken. A book keeps the originals when they fit and otherwise uses print copies without capture details. A selection that needs multiple files comes back as volumes with dates and page counts.

## Look up a web check-in reward

Ask for this month’s HoYoLAB web rewards. In the card, choose **Find a reward** to see its first appearance. Enter the number you’ve claimed this month to find the next occurrence and how many more check-ins it takes. The workspace uses the public calendar. It can’t check your account or claim rewards. Edits inside the card stay there.

## Plan from a shared planet

Ask “What should I do first in 15 minutes?” or “What changed since Friday?” In assistants that support MCP Apps, the plan and visit summary open as cards. When a comparison needs a choice, pick a planet by UID and server and a shop by label. The card keeps your original time budget or comparison date. A market label alone cannot identify your planet. In a text-only client, tell the assistant which entries to use.

Ask which published Vignette to try next, optionally for a desired creature or reward. `discover_vignettes` ranks candidates using the selected planet’s dated bag counts in your authenticated workspace. For a named Vignette, ask what its setup needs. The published checklist card compares specific item requirements, shows the listed area and reward, and keeps flexible categories open for in-game confirmation. A write connection can save the source-linked checklist as a goal. See [Vignette planning](private-origin.md#plan-a-vignette) for the interaction.

The visit summary compares shared planet counters, home crop bids and shelves on their own dates. Only the latest shared Neighbor list is available, so the workspace cannot compare past rosters.

Ask for a **Snowfall Keepsake** by reward or Neighbor. The card shows the track, stage cost or personal shortfall, pass requirement and any listed extra-copy price. During the season, **Find open Footprints** lets you select tasks and compare their possible earnings against a reward. Remove tasks from the estimate without changing your reported balance. Browsing the returned matches stays inside the card.

Give your assistant the open task titles and board names or use **Find tasks for this visit** on an interactive play-plan card. Pick the tasks you see in game and choose **Add to plan**. **Your task boards** groups common objectives and shows alternatives for ambiguous titles. Mark, reopen or remove one board’s task at a time. If the guide is unavailable, choose **Skip task guide this visit**. The planner uses the entries you report until you choose **Use task guide**. Ask for the closest Omnidex reward to compare the next thresholds against the counts you shared.

### Save a task board for the next chat

Choose **Save checklist for [planet]** under **Your task boards** on the Play Plan card, or ask the assistant to keep the counters you confirmed. If a board already exists, you can open it or continue with the current visit. `save_task_checklist` stores the board in the signed-in workspace. Leave out the planet to keep a personal board before you’ve shared one. Include the capture time if known and leave unreadable screenshot checkmarks unset. To update one counter, read `get_saved_task_checklist`, then pass its revision and the counter’s zero-based index to `set_saved_task_done`. The original capture time and the other counters stay as recorded. Workspace export and reviewed clear include these boards.

Ask “What should I do before reset?” with the planet’s UID and server, the game server or a reported reset time, and your time zone. The plan can use the saved Footprints and dated bag, keep ingredients for open recipes and explicitly planned gifts, and price the remaining crop stacks using the shared shop you select. A supplied checklist or harvest overrides that part for the visit. The first-move planner can also use your selected planet’s saved board. When you leave the planet unspecified, it uses the board of your only known planet if there is one, otherwise your personal board. Check counters marked for recheck before counting on rewards.

To try a shorter visit, change **Minutes for this visit** on the play-plan card and choose **Replan**. Your selected planet and shop carry over. The workspace keeps your usual budget for next time.

Ask “What does my next Luca Arbor level award?” The planner uses the latest tree level you shared for that planet, even when a newer card only contains Omnidex data. You can also name a milestone and give your available Luca to check the remaining cost. [Arbor source coverage](source-coverage.md)

### Plan a round of Neighbor visits

On an interactive play-plan card, select one planet and open **Plan a Neighbor round**. Choose **Who’s left today?** to skip visits recorded since midnight on your device. You can also use this button beside a suggested visit. For another start, enter your local time and choose **Skip recorded visits**. The assistant receives the start time. **Include everyone** clears the filter without changing your journal.

The card opens the round and shows who’s left and whose visit you’ve recorded. Birthdays you checked come first, followed by Neighbors with no visit report and then those you last visited longest ago. The `neighbor_round` result includes the source and names, leaving out past gifts and notes. A missing report means the actual visit is unknown.

Open **Plan birthday visits** to check birthdays for the same round. Enter the date shown in game and choose **Check birthdays**. The card lists gifts and unconfirmed names. **Skip birthdays** returns the reserved gifts to the available bag for this plan. Changing the in-game date clears the visit filter. Switching planets clears both.

Give the assistant the date shown in game and ask “Whose birthday is coming up this week?” `plan_resident_birthdays` matches names from the shared roster to catalogue dates, beginning with that day. Unnamed residents, uncertain matches and missing dates stay separate. Check the event in game.

For today’s visit, give `what_should_i_do_next` the in-game date as `birthdays_on` and the start of your round as `visits_since` with its time zone. The plan skips visits you have already recorded this round. If you also ask to price your recorded bag at a named shop, it sets aside gifts for the remaining birthday visits before allocating ingredients for recipes and pricing the surplus. The counts in your bag stay unchanged. On the play card, open **What to keep before selling**, choose an item and enter a **Minimum to keep**. **Update estimate** uses that total, including any units already reserved for gifts or recipes. Switching planets restores the original request.

If the count itself is wrong, open **What to keep before selling** on the play card for one planet. With write access, pick the exact stack under **Stack to correct**. Enter the full amount you see in the game under **Current bag count**, including what you plan to keep. Enter 0 for an empty stack. **Save count and replan** records just that stack. If the plan fails to reload, **Recheck plan** reads it again without saving twice. You can check dated counts even when prices have expired. The card waits for fresh prices before suggesting a buyer.

For all remaining visits, choose **Check gifts for this round** and then **Pack gifts and price surplus**. The second step checks the current round again, packs birthdays first and prices the recorded bag. Your assistant can request this directly with `pack_round_gifts: true`, `visits_since` and `shop_label`. A birthday gift can change to cover another stop. **Stop packing round gifts** returns to the previous rules for birthdays and recipes. Changing planets clears the round. If the guide is unavailable, retry before selling.

Preview the names in your last saved Planet Card Neighbor section before sharing them. Use the same command without `--preview` to choose the workspace and confirm. Substitute your own service URL, collector directory and role.

```sh
petit-share --server https://companion.example.org/mcp --state-dir /path/to/private-state --uid 42 --region test --neighbor-roster --preview
```

Ask “Who on my roster should I visit first?” The assistant can use `list_shared_neighbor_rosters` to find the planet and `plan_neighbor_round` to compare its displayed names with your own visit reports. You can also read the dated names with `get_observed_neighbors`. An empty shared roster stays empty. Giving the planner your own list lets you visit someone else. The collector shares the UID, region, reading time, names and the count of rows without a name. Residency, Bond and Starsea encounter counts remain unknown.

Ask “Whose friendship should I raise first?” with `plan_neighbor_bonds`. Give the Bond levels you checked for this answer. The server compares your shared roster, dated Snowfall reports, visits, discoveries and learned recipes locally. The public requests contain only the full Neighbor and Bond tables’ language codes. Choose a named reward or ask for someone you haven’t visited lately. A single named lookup works before you share a roster.

Ask “Who should move in next?” with `plan_neighbor_invitation`. It works with `planet.read` even before your first share. The comparison uses the latest shared roster when available. Give your galaxy, a favorite or a perk and any Bond levels you checked in Starcove. A missing name leaves residency unknown. **Treat moving in as permanent.** Check your free slots before choosing in game.

To answer “What favor level did the Card show for each Neighbor?”, add `--include-favor-levels` to the roster preview above. Remove `--preview` to authorize that selection separately. Keep the flag on future runs if you want to send levels. A names-only approval never authorizes levels. A service that lacks support will refuse this selection before upload.

The assistant can read matched levels alongside names in the roster and visit plan. Zero is a reported level. An absent value is unknown. A newer roster replaces the previous one, so it never gives old levels a new date. Sharing levels for the same reading can fill gaps without changing existing values.

Ask “What gifts can I take on that round?” With `plan_neighbor_gift_round`, the assistant can pack from the dated counts you recorded for that planet. One shared stack can be divided across visits. If there are too few items, the plan identifies the Neighbors who still need a gift and any favorites you can check in your bag.

With write access, ask “Remember that I gave Vale a cherry yesterday.” Confirm the planet, local date and time zone with the assistant if needed. The report can be recalled in a later conversation. To correct it, reuse the same Neighbor, date and time zone. You can also ask to forget that gift. If the reported day overlaps the start of the round, check whether you already gave the gift before packing. Recount a matching bag stack if the gift could have come after its count.

Ask for a different gift and a surplus-first option. The planner can offer both when their recorded counts support it. Use `keep_in_bag` or `goal_ids` to protect supplies for other plans. In a round, choose a swap for one stop at a time so the other gifts stay packed. Workspace export and reviewed workspace clear include date-only gifts for the connected player.

Ask “Who have I chatted with since reset?” With `plan_neighbor_chats`, supply the game server or a confirmed next reset for the selected planet. Date-only chats that cross reset need a recheck. Confirmed open requests appear in the Neighbor round. The assistant can use `record_neighbor_report` with a stable report ID, then `list_neighbor_reports` to retrieve the exact report before a correction. Recording, correcting and forgetting require the workspace write grant.

Use `export_neighbor_reports` for a player backup of one planet’s Neighbor evidence. Backups with Snowfall reports use version 26. Chats and requests can travel in version 25. Use `import_neighbor_reports` with the backup’s `neighbor_reports` array and the matching UID and server to add them to your connected workspace. Matching reports can be retried. A differing report with the same ID waits for a deliberate correction. Workspace export and reviewed clear also include these records.

Filter `list_neighbor_reports` by `report_type: snowfall` to find saved progress. Give `planet` (the UID and server) and `saved_report_id` to `plan_snowfall_keepsake` or `plan_snowfall_invitation`. The Keepsake card shows the saved observation time when known. An invitation check with an undated saved report asks you to verify the timing in game.

To see whether your saved Footprints cover a Keepsake shortfall, pass that planet and `use_saved_checklist=true` to `plan_snowfall_keepsake`. Leave out the planet to use your personal board. Give `clock` with your game server or a confirmed reset time to check the counters against the game day. Adding or removing a task in the Keepsake card changes the estimate for this visit. The saved board keeps its original counters and capture time.

Use `export_crop_field_reports` to copy one planet's saved Crown beds in a version 27 player file. Pass its `crop_field_reports` array to `import_crop_field_reports` with that planet's UID and server. An identical report can be imported again. A differing report with the same UUID waits for an explicit correction. Ask `list_crop_field_reports` for the exact saved report before passing it as `replacing` to `record_crop_field_report`. Give the planner `planet` and `saved_report_id` to reuse a bed while keeping its original observation date. Workspace export and reviewed clear include the saved beds.

The usual Planet Card share covers profile and Omnidex data. The roster has its own repeat-sharing permission for each planet and workspace. Add `--refresh-first --non-interactive` to upload a new roster after approval. Add `--forget` to the roster selector to clear both roster permissions locally. To erase the hosted names and levels and keep your other planet data, use `remove_shared_neighbor_roster`.

### Read your account from a native client

A client can use the development origin directly over HTTPS. Request an OAuth access token for this installation’s exact `/mcp` resource, then send it in the `Authorization: Bearer` header. The server selects the workspace from the signed-in account. The endpoints below return JSON.

| Request | Required scopes | Result |
| --- | --- | --- |
| `GET /mcp/v1/workspace` | `planet.read` | Workspace ID, display label, write permission, saved play preferences, shared planets, Neighbor rosters, home shops, crop boards and seed boards |
| `POST /mcp/v1/play-plan` | `planet.read` | Ranked recommendations, time budget, goal counts, selected planets and optional reward or harvest comparisons |
| `GET /mcp/v1/returning-brief` | `planet.read` | Changes in your shared Planet Card, home crop bids, seeds and goods. Select `uid`, `server` and `shop_label` as needed. For a public recap use `away_days` or `include_game=true` with an optional `since` timestamp with offset. Optional `game_date` and `language` set the calendar day and catalogue language. |
| `GET /mcp/v1/planets/{server}/{uid}` | `planet.read` | Latest shared Planet Card, its observation and receipt times, reported source and available facts |
| `GET /mcp/v1/planets/{server}/{uid}/neighbors` | `planet.read` | Latest separately shared Neighbor names, optional favor levels and observation time. An empty reading returns 200. A missing reading returns 404. |
| `GET /mcp/v1/shops/{label}` | `planet.read` | Latest shared home shop, its observation and receipt times, stock sections and crop price expiry |
| `PATCH /mcp/v1/preferences` | `planet.read planet.write` | The player's preferences after the change |

Planet entries include the UID, region (`server`) and `last_seen` observation time. Shops include the player's label, `last_seen` and the number of readings. Crop and seed boards include the label and `board_observed_at`. An empty list means the player has not shared that kind of reading. Each market label belongs to its player, who can say which planet it describes.

Send `{}` to the play-plan endpoint to use the player's saved preferences. For a single session, send an object such as `{"minutes":15,"prioritize_reward":true,"language":"eng"}`. The endpoint accepts the same options as `what_should_i_do_next`, including `uid`, `server`, `shop_label`, `collection_focus`, `use_saved_preferences` and a `harvest` list of crop names and quantities. A native client can display the recommended actions, reasons and observation dates directly. Session overrides leave saved preferences intact. An invalid request returns HTTP 422.

Use the identifiers from the overview to open a reading. For example, a planet with region `test` and UID `42` is at `/mcp/v1/planets/test/42`. An unshared or removed reading returns HTTP 404. A saved shop can have an expired crop period. Its prices describe the observation time.

For example, send `{"default_minutes": 20}` as JSON to save a twenty-minute session. The assistant uses that budget on its next play plan. Omit a setting to keep it or supply `null` to clear it. Session length ranges from 1 to 1440 minutes and `collection_focus` accepts `nearest_finish` or `least_complete`. A missing or invalid token returns HTTP 401, missing permission returns 403, and invalid preferences return 422.

Set `prioritize_reward` to `true` if you usually want the nearest Omnidex reward first. You can override that choice for one session. When dishes are the sole closest track, the planner offers a recipe to check against your in-game discovery mark. If you have recorded ingredients for that planet, it compares up to six eligible dishes with your bag and reports the counts used. Changing your bag can change the dish it suggests.

Send `{"minutes":15,"subgroup_counts":{"flowers":9,"fish":0}}` to ask for reward advice even before sharing a card. You can supply a nonnegative discovery count for any of `fish`, `insects`, `shore-dwellers`, `crops` and `flowers`. Omit unknown counts. The planner uses these values for this request only. Combining counts with `"prioritize_reward":false` is invalid.

### Ask your assistant

You can include a `checklist` in a native or MCP play-plan request. Send the task titles, boards and completion marks the player selects. Matching Footprints and Bazaar objectives appear together in the recommendations for that session. The read-only request leaves the workspace unchanged. [Daily task examples](source-coverage.md)

Ask “What changed on this planet while I was away?” On the **What changed?** card, choose **Show progress history** under **Planet progress**. Use **Later readings** or **Earlier readings** to move through your shared readings five at a time. Give a starting time to compare from the last reading on or before that time. With no starting time, history starts at your first shared reading for the selected planet and source.

Choose **How fresh are my readings?** to see which sources supplied each section and when. This uses all shared readings for the selected planet, even when you’ve narrowed the comparison to one source. Your comparison stays open. In chat, `get_reading_coverage` takes the UID and server. It can date a separately shared Neighbor list even without a shared planet profile. An empty list means the reading included a list with no entries. A missing list leaves the roster unknown.

In a text conversation, ask for `get_progress_timeline` to see the same consecutive comparisons. The assistant can follow `next_since` onto the next page. A counter omitted from the next reading is marked separately from a decrease. Ask for `get_observed_changes` for just the net changes.

Ask for Planet Card readings only or Battle Chronicle readings only to compare counters from the same source. The timeline, net changes and visit summary accept `source` set to `HoYoLAB Planet Card` or `HoYoLAB Battle Chronicle`. That choice leaves the shop comparison alone.

The MCP connection points assistants to `petit://guide` during initialization. A client with resource support can read the guide before the player shares anything. It explains how to start a play session, choose a market label, and interpret the dates and coverage of each source.

Ask “What was I keeping the wheat for?” A read-only connection can use [`find_goals_by_ingredient`](source-coverage.md) to check open goals in your workspace against the public catalogue. The same connection can check several open goals with `plan_crafting_session` and `goal_ids`. Use `list_goals` instead to search your own notes, bookmarks and recipe slugs without a catalogue request.

Try “Plan fifteen minutes and skip planting this time.” Give `what_should_i_do_next` the saved goal IDs in `skip_goal_ids`, or use **Skip goal for now** and **Bring back** on the play card. The planner tries other goals against the unchanged budget. Skipped goals remain open. The selection applies to this request and follows the card while you adjust the visit. A read-only connection can use it.

Ask “How long would I need to fit fishing too?” For goals outside the budget, `session_plan.minutes_to_include` maps each eligible goal ID to the shortest total visit that keeps all scheduled goals and includes that one. The planner respects the current order, skips and estimates. It leaves out goals that need more than 1,440 minutes together. When more choices are available, open **Fit another goal** on the card to try one.

If you have a hard stop, open **Choose a first goal**. Pick fishing to see what would change before you press **Try this goal first**. The card uses `first_goal_previews` from the current plan, so each selection compares against the visit on screen without another request. In an untimed plan it shows changes to the first three goals. Applying a choice passes `first_goal_id` for this visit only.

If fishing takes longer than you have or has no estimate, check your note and bookmark beside the first choice. Enter the minutes you can spend on one step and choose **Use for this visit**. This works with read access and keeps your saved estimate, priorities and other temporary times intact.

The tools shown to an assistant follow the player's connection. A read-only connection can inspect a planet and plan an activity. A connection granted `planet.write` also offers actions such as saving a goal or sharing a new reading. In a ChatGPT workspace, **Use dynamic tools** discovers the tools for each member's connection. With a shared tool snapshot, an administrator can review and refresh it when capabilities change. Every write still checks the player's grant on the server. [OpenAI custom MCP server setup](https://developers.openai.com/api/docs/guides/custom-mcp-server)

For clients that can connect several accounts, the server provides a read-only profile with a stable workspace ID and a short label such as “Planet workspace a1b2c3d4e5f6”. Reconnecting the same account or granting it write access preserves the ID. The profile returns no email address, planet UID, or journal data. Each tool advertises the OAuth scopes it requires. The issuer must provide stable, non-reassigned subject identifiers for its accounts. This contract has been exercised through authenticated MCP clients. Actual ChatGPT account selection still needs a live connection. [OpenAI multi-account profile contract](https://developers.openai.com/plugins/build/auth#support-multiple-accounts)

Ask “What can I cook with the bag I last counted?” The assistant can filter the cooking table by your Chef Level and cookware and check one dish at a time against the same dated counts. On each page, recipes listing your chosen ingredient come first, then the comparison ranks by stock coverage within each group. Unknown ingredient options and quality requirements are visible. Ask for a combined crafting plan before spending the same ingredients on several dishes.

In clients that support interactive cards, **Show discovery ideas** leaves out discoveries recorded on this planet. Change the ingredient by name or ID. **Compare with my bag** uses the same filters and includes known dishes. Expand one dish, enter the number of crafts and choose **Check my bag** to see a batch estimate. If you come up short, choose **Find gathering stops** to see possible sources for the missing ingredients. One substitute can fill a slot even if several places offer it. If your play plan suggests Dishes, **Browse dish ideas** opens those checks inside the visit. The menu and these checks use read access only.

The portable Windows build includes **Share with workspace.cmd**. After connecting the first-party pages, open it and choose a saved Planet Card, home shop or paired Greenmarket Board. Enter the trusted service's HTTPS MCP address. The collector uses the same service sign-in, workspace confirmation and per-reading permissions as the command line. The ZIP can be built from source using the [Windows build instructions](DEVELOPMENT.md#portable-windows-build).

Ask the assistant to remember your usual session length or whether you prefer to work on the nearest or least-complete Omnidex categories. Your hosted workspace keeps these choices for the next visit. Give a different duration or focus for today, or ask it to forget a saved choice. Your workspace export includes both settings and clearing the workspace removes them.

You can keep a collection journal even before sharing a Planet Card. Tell the assistant “I’m looking for this fish on my planet. Remember where I want to try next.” With your planet’s UID and server, it can record a wanted entry, recommend it on your next visit, and mark it discovered when you tell it you found one. You can list entries by category, edit the note or forget the entry. Your notes appear in a full workspace export and are removed by a confirmed workspace clear.

For a hint about an unidentified creature, try “I saw a shadow in the river. What should I look for?” A read-only connection can use [`narrow_creature_sighting`](source-coverage.md) without a planet or a wanted list. In a play-plan card with tool access, open **What did I see?**, pick a habitat and choose **Give me a hint**. Choose **Show possible names** only when you want to see them. The lookup leaves your collection unchanged.

Want to try again later? With write access, choose **Keep these clues**, enter a title and select **Save as a goal**. Or ask “Save those clues as Look near the bridge.” Your new goal is shared across your planets. You can keep the conditions even if the directory is offline. Open **Find saved goals** in a play plan or the visit preview in **What changed?**. Type “bridge”, select **Show goals** and choose **Check saved clues**. This read-only check keeps your other outing settings and hides possible names until you ask.

When planning a creature outing, supply the in-game season, clock hour, biome or weather (`rain`, `snow` or `dry`) to compare your wanted creatures with their listed spawn conditions. A page of saved catalogue selections sends only public creature IDs and the language to the creature lookup. For personal entries the companion requests the public creature directory by language and compares names locally. Your planet identity and personal notes stay in the workspace and its response to your assistant.

Tell the assistant how much time you have. It fits your recorded goals into one budget in priority order, gives you the sequence and the minutes left, and identifies goals that still need an estimate. Additional collection suggestions draw on the Planet Cards you have shared.

Try “Change watering to five minutes. Keep my note about starting by the pond.” With write access, the assistant can use `list_goals` to find the ID and `edit_goal` to change just `minutes`. For a one-time estimate, ask to try five minutes **for this visit only**. The planner uses `visit_estimates` and leaves the saved goal alone. On the play card, try estimates under **Goal times** or **Goals outside this plan**. With more than one temporary time, **Use saved time** restores one goal while keeping the others, including skipped goals.

An edit can also rename a goal, adjust its priority, change its note or reopen it with `done: false`. Use `null` to clear the estimate or note. A missing ID returns `not_found`. The first move and workspace export include saved goal notes. The workspace keeps your note when `save_goal` replaces a goal without supplying a new note.

With write access, ask “Put my reading corner away” to leave it out of future visits and packing. The assistant can use `edit_goal` with `paused` set to `true`. Supplies for that goal can appear as surplus in a new sale comparison. Use `list_goals` to find the idea again, then set `paused` to `false` to bring it back. Workspace exports include the pause. A one-visit skip still leaves the saved plan unchanged.

Try “Remember where I left the reading corner. The seat is in place, next I need a lamp.” An assistant can save this as a `bookmark` on the goal. The bookmark has its own date and leaves the note intact. Ask “Where was I with that lamp?” to search titles, notes and bookmarks with `list_goals(query="lamp")`. Results include finished goals, newest bookmarks first. Repeating the same bookmark keeps the original date. An `edit_goal` change with `bookmark` set to `null` clears it. Workspace exports include saved bookmarks. Goals apply across planets in this workspace.

With write access, use **Find saved goals → Add to the story** and choose **Save attempt** or **Save guess**. An assistant can do the same with `edit_goal` and `story_entry`. Find those dated entries with `list_goals` or keep a copy in `export_workspace_data`. Each entry stays in this workspace with its goal.

In **Find saved goals** on the play card or the visit preview in **What changed?**, choose **Ask about this goal**. Edit the draft, then choose **Send to chat** if your assistant offers it. Otherwise copy the question into chat. The draft includes the goal ID so the assistant can use `list_goals(goal_id="garden")` with the selected ID to read its current notes and bookmark. The question leaves your visit order alone.

With write access, open **Keep an idea** on either card. A title alone creates an open goal across your planets. Use **My note** for what matters to you (“warm light for reading”) and **Where I left it** for the next step (“choose a lamp”). Choose **Save idea**. When the card offers to resume the goal, you’ll see both together.

For the first scheduled goal, choose **Note or bookmark** beside its title. The card checks that exact goal in your journal before opening the editor. You can keep typing if a price watch moves ahead of the goal. To edit another idea, search for “lamp” in **Find saved goals** and choose **Edit note and bookmark**. Only changed fields are saved. Clear a field and choose **Save changes** to remove its text. For saved creature clues, choose **Edit note**. The clues stay in the bookmark.

Choose **Finish goal** on either card and check the title. For a timed visit, adjust the suggested minutes left or enter zero to end the visit. **Mark finished** updates your journal and shows what fits next if you have time. **Undo finish** on the confirmation reopens the goal and restores the previous visit settings. Your saved estimate, note and bookmark stay intact.

On the play card, batches linked to the finished goal move to extra crafts for this visit. Check your counts and adjust those batches if you used ingredients. Finishing alone leaves the bag counts unchanged. After replanning, the play card can share the goal ID, completion state and updated visit choices with your assistant. The preview in **What changed?** keeps its visit choices inside the card.

Want a break from an idea? In **Find saved goals**, choose **Put away for later** and review the title. **Put goal away** removes it from this visit and future plans. It costs no minutes. To leave it out just once, use **Skip goal for now** instead.

On the play card, check the batches listed before confirming. Putting a goal away removes its link for this visit, even if you were keeping those ingredients for later. Other recipes, gifts and minimums can still use them. **Review updated bag** shows the new plan. When the same dated count is available before and after, the confirmation shows how much you’re keeping if that amount changed. **Undo put away** restores the goal and your previous visit choices, including its packing link.

Coming back later? In **Find saved goals**, choose **Return to plan** for an idea you put away or **Reopen goal** for a finished one. With write access, this puts it back among your open goals and checks what fits in the current visit. Your saved time, notes and clues stay with it. **Undo reopening** on the confirmation returns it to its previous state.

With one planet selected, open **Find saved goals** on either card and search for a word like “picnic”. Choose **Check ingredients** for one open recipe goal, or check the matching recipe goals together. If two orders need the same wheat, the combined check uses each counted unit once. It compares the saved batches with this planet’s full recorded bag, including stacks you might have reserved elsewhere. It leaves the visit, reservations and counts alone. Recipe lookups use the public Miracle Parade catalogue.

Wondering why you kept that wheat? With open recipe goals, pick the counted item under **Minimum to keep** on the play card and choose **Find recipe goals**. This checks the exact item ID, so Wheat won’t match Plump Wheat. Choose **Back to your bag** to finish editing your minimum. Looking up a recipe leaves your counts and packing choices alone.

On the play card, choose **Keep these batches before selling** after checking the saved quantities. The card adds those goals to your packing list for this visit, even if they’re skipped or don’t fit. Other reservations and extra crafts still count. Check any shortages or choose **See sale comparison** for a current estimate. **Undo packing change** restores your previous packing choices. The card shares the updated choices with the assistant when the host supports it. If you previewed fewer batches, choose **Check original quantities** first. If this visit already uses different amounts for a goal, review **Recipes on open goals** before changing them.

When the latest bookmarked goal is open but isn’t first, the play card can offer **Resume this visit**. The preview explains which goals would move. If the goal needs a time estimate or takes longer than the whole visit, enter the minutes you have for a smaller step. Skipping that goal or choosing another first hides the offer. An assistant can read `bookmark_offer` from `what_should_i_do_next` and, on request, pass its `goal_id` as `first_goal_id`. When `needs_time` is true, add the player’s estimate to the current `visit_estimates`. This replans the visit without editing saved goals.

Ask “Save two batches of that recipe with my picnic goal.” The assistant can supply `crafts` on `save_goal` or `edit_goal` as a map of catalogue slugs to positive whole batch counts. Supply the complete list to replace it, omit it to keep it or edit it to `null` to clear it. Workspace exports include these lists. Saving a slug does not check the recipe or set aside ingredients.

Ask “What am I missing for the picnic?” or choose **Check ingredients** under the goal on the play card. All its recipes share the planet’s full recorded bag for this comparison. It ignores other reservations and leaves your visit unchanged. **Find gathering stops** looks up sources for missing items. An assistant can call `plan_crafting_session` with `goal_ids` and the planet’s UID and server, adding `find_stops: true` for locations. Ask “Can I make two extra buns and still keep the picnic?” to try `crafts_by_recipe` alongside the saved goals. Only include the extra batches in that field. [Check how saved and extra quantities add up](source-coverage.md#cooking-and-crafting).

To price the remaining bag, choose **Pack when scheduled**. If your assistant links a recipe to a goal without a saved list, the card labels it **This visit only**. Choose **Unlink for this visit** to release just that goal’s batches. The saved list and other reservations stay intact. The equivalent assistant request passes the chosen entries from `saved_goal_crafts` to `crafts_by_goal` in `what_should_i_do_next`. A linked goal uses ingredients only while scheduled unless you choose **Keep ingredients for later**. The public catalogue receives recipe and item identifiers. Counts stay in the workspace.

“Skip baking today, but keep the flour.” On one planet, **Skip and keep ingredients** frees the time and keeps the selected batches out of the sale in one step. The card prefers this visit’s linked quantities over the saved recipe list. The assistant can do the same by linking the batches and including the goal ID in both `skip_goal_ids` and `reserve_goal_ids` in one call. **Bring back** uses the ingredients once. Choose **Keep only when scheduled** in the bag to release the extra reservation. These choices last for this visit.

The authenticated `share_planet_observation` tool accepts one dated observation from a player's local collector. It selects the role, reported source, profile and aggregate Omnidex fields. The service records its provenance as a player-shared reading. Replaying a reading is safe. A later submission can add a missing section at the same timestamp, while conflicting values are reported to the caller.

Ask for `list_planets` to see which readings you have shared and which planets you named with `remember_my_planet`. When only one planet has saved records, reading and planning tools use it without its UID and server and name it in the answer. With several, they list them so you can choose. Anything that saves or removes a record still asks for the planet. A named planet is marked as told by the player until a shared reading for the same UID and server joins it. With neither, the assistant keeps helping from the conversation. `get_saved_planet` takes the UID and server from that list. When one planet matches, `what_should_i_do_next` uses its most nearly complete Omnidex category alongside the goals that fit your session. `remove_shared_planet` deletes that planet's readings in your workspace. Collection counts do not identify individual discoveries.

For a home galaxy, ask “Remember my planet in Hexia” and give the UID and game server. With write access, `remember_my_planet` can keep just the galaxy, even before a reading. `list_planets` shows it as `galaxy` or, alongside a reading, `told_galaxy`. Ask about Taffeh for one trip to override it. Use `forget_told_planet` to remove the name and galaxy you supplied. Shared readings stay until you remove them separately.

The assistant can also help you gather ingredients or choose a gift for a Neighbor. Tell it the quantities you have counted for a planet and ask it to remember them with `record_ingredient_count`. Then ask what you still need for a recipe. `plan_recipe_from_journal` uses your dated counts and keeps unknown stacks visible. If a later gift report matches an ingredient by name or ID, the recipe check asks you to count it again. The estimate uses the earlier count until you update it. A gift report alone can’t identify which grade you gave away. You can list or forget your counts independently of shared Planet Cards. Ask about a Neighbor to see the last counted stacks of listed favorites and the gifts you recorded for them. If you mention a gift they just received, the assistant can offer to keep your report and their reaction. The visit lookup itself leaves the journal untouched. See [gift source coverage](source-coverage.md#gift-categories) for the distinction between public preferences and player reports.

Ask “What changed since I last played?” for a returning-player brief. It compares your shared planet counters, home crop bids, seeds and goods. When your workspace has one planet and one shop, you can ask without choosing either. With several, select a planet by UID and server and a shop by its label. Each section gives its own observation dates. A shop label belongs to your workspace and can be selected independently of the planet.

Open **Change start date** on the card. Choose **Today**, **Yesterday** or a day on the calendar and **Use date** to compare from local midnight. The card keeps your planet, shop and source filter. **Latest two readings** returns to the most recent pair for each section.

For just the planet counters, use `get_observed_changes`. Give `since` and `until` with time zones to compare two past visits. Each selects the last shared reading on or before that time. With only `until`, the tool compares that reading with the previous one. With neither, it compares the latest two. The answer lists counters seen on just one card separately.

On the card, open **Show progress history → Compare two readings**. Choose a start and end, then tap **Compare selected readings**. You can choose a start, page forward and choose the end on a different page. The comparison stays with your selected planet and source.

Ask “What can I take to this Neighbor from my bag?” to match their listed favorites against counts recorded for this planet. The suggestion names the gift, the last count and its date. If no listed favorite is counted, it names spare stacks with a trait the Neighbor likes, such as a color. Their reaction to those stays unknown until you try one. The assistant can also start from an item and use `find_item_uses` to look up its reported gifts, crafts and dishes.

Ask “Which dishes can I try with my Wheat?” Give `plan_dish_discoveries` the public `ingredient_id` to find dishes you haven’t marked discovered on this planet. `find_dishes_from_my_bag` can include known dishes too. It checks each recipe on the page for the ingredient ID. A recipe may allow several alternatives, so the estimate can use a different ingredient from the same bag.

Want to try a less explored part of the game? Ask which category has the lowest completion percentage. `get_collection_progress` ranks the categories in your shared card, including counts and observation time. For a play plan that uses this choice, ask for `collection_focus="least_complete"`. The default recommends the category with the fewest discoveries left.

Ask “Which Omnidex reward am I closest to?” to compare your shared card with the public reward table. The answer includes the next threshold for each measured category and your archivist score. Give a narrower count, such as the number of fish species recorded, when you want to check a subgroup. The service sends only the table name and language to the catalogue.

When you know the names on an Omnidex page, ask to add them together as discovered or wanted. Use `add_collection_names` with one category and up to 500 names. The first spelling of a new name wins. Existing names in that category keep their state, date and clue. The result lists new local IDs and which names it left alone. Account totals stay the same.

For “I caught these, tick them off,” use `record_catch` with `names` and `language`. The server matches up to 50 names against the whole public index. Your list stays in the workspace. A wanted creature becomes discovered with its clue intact. If a name is missing, choose a suggested spelling or explicitly include it in `keep_as_said` to keep your words. Both `record_catch` and `take_back_catch` require `planet.write`. Keep the returned `undo` for a correction. A second report leaves the original date alone.

Forgot which planet? Ask “Where did I write about the bridge?” With a search phrase and neither `uid` nor `server`, `list_collection_entries` searches your collection journal across planets. Each result carries its own planet ID and region under `role`. Follow `next_offset` for more matches. Pick the right planet before asking for an outing or correcting a note.

In the play plan, open **Browse collection notes** even before choosing a planet. Enter `bridge` under **Name or clue** and choose **Search all planets**. You can narrow the results by category. If a wanted creature matches, **Plan outing** opens that planet’s outing form with your clue. Add the conditions you know and choose **Check wanted creatures**.

Remember the bridge but forgot the fish? Ask “Which wanted entries did I mark near the bridge?” The assistant can use `list_collection_entries` with `query="bridge"` and `state="wanted"`. It checks names, categories and your clues on the selected planet before paging through matches.

To update known entries by ID, `record_collection_page` can change their names and states while preserving notes and newer reports. Listings you leave out keep their previous state.

For a cooking book, use `compare_recipe_book` with the selected planet and the observed time, then ask to save the confirmed rows with `record_recipe_book`. `list_recipe_book` reads the planet's latest learned or locked marks. Saving and forgetting marks require `planet.write`. They belong to the authenticated workspace and the selected UID and server, participate in the workspace export and reviewed erase, and stay independent of collection goals.

For Omni-Gallery donations, use `plan_museum_donations` with a selected planet and observation time to resolve confirmed marks. `record_museum_donations` and `forget_museum_donation` require `planet.write`. `list_museum_donations` and `plan_saved_museum_donations` read the authenticated workspace's selected UID and server. Export and reviewed workspace erase include marks and provenance. All museum report and saved-mark planning reads the public creature and optional islet/Vignette directories and compares report labels and IDs locally, including on directory outage. Saved marks with missing catalogue references can still be compared with the dated bag. Unmatched report evidence remains unresolved, and planning leaves unknown donations unknown and does not change marks or collection goals.

For dishes, tell the assistant your Chef Level and the cookware you want to use. `plan_dish_discoveries` checks the cooking catalogue, puts wanted recipes first among matches and excludes dishes you marked discovered on this planet. When you choose one, the assistant can check its ingredient slots against your recorded bag. Your Omnidex dish total alone cannot identify a recipe you already know.

Ask “I want three White Daisies and two Pink Mooncycle Roses in my bag. Where could I gather both?” The companion compares the target quantities with your last counts, then groups the outstanding items by their catalogue locations. If a location covers several known shortages it appears first. An unchecked stack is a reminder to look in your bag before making the trip.

## Keep up with what you did, and tell me my week

With write access, `change_bag_by_name` keeps a planet's saved bag in step with “My friend gave me 3 strawberries” or “I used two eggs” and answers with what each stack is now. A stack without a saved count stays unknown, a use larger than the count is not saved, and repeating the same `change_id` never changes the bag twice. `undo_bag_change` takes a mistaken change back once. Bag changes for one planet take turns, so two calls never start from the same count. The change records that make this safe belong to your workspace, and a reviewed workspace clear removes them with everything else. See [Keep up with what I just did](private-origin.md#keep-up-with-what-i-just-did).

With read access, `what_did_i_do` tells your week from your workspace's pages, places, visits, cooking, donations, discoveries, finished goals and shared readings, keeping private pages out. See [Tell me my week](private-origin.md#tell-me-my-week). The workspace dates a goal when it is finished. `export_workspace_data` includes that date as `finished_at` on the goal. Earlier finished goals stay undated.

## Share a home shop

Ask “What did my home shop have?” or “How has my Wheat bid changed?” after sharing a Starmigo reading. A shop has no provider-supplied planet UID. Give it a label and keep a separate collector directory for each player. Use the same label on later shares to extend its history.

```sh
uv run --locked --extra sharing petit-share --state-dir /path/to/private-state --server https://companion.example.org/mcp --home-shop garden --preview
uv run --locked --extra sharing petit-share --state-dir /path/to/private-state --server https://companion.example.org/mcp --home-shop garden
```

The home shop preview shows the local crop bids, seeds, goods and reported crop-period deadline. A home shop approval covers only these fields under the chosen label in this workspace. After confirming once, `--non-interactive` can repeat that share.

Choose a start date and a planet on **What changed?** to see your collection reports since then. The summary shows which items have notes and leaves the text out. Choose **Read my note** to fetch that item’s note through your assistant. **Hide note** removes it from the card. If the report has changed, refresh the summary. In chat, the assistant can use `list_collection_entries` with the report’s `uid`, `server` and `entry_id`.

On the **What changed?** card, choose a planet and optionally a shop. Open **What should I do first?** and enter the minutes you have. **Find first move** uses open goals and the latest readings for that selection. Use **Skip goal for now** to try a different idea or **Bring back** to include that goal again. Open **Goals outside this plan** or **Goal times** to try a different estimate for a goal. Your latest open bookmark can appear with an offer to **Resume this visit**. If it needs more time, enter the minutes you want to try. **Choose a first goal** shows how another choice would change your plan. Skips, estimates and first choice carry across duration changes in this preview. **Use usual goal order** clears the first choice. **Use saved estimates** restores recorded times. Your saved goals and preferences stay the same. If a watched bid would expire during your visit, it can move ahead of routine goals in the preview. When the bid expires, the next suggestion takes its place. The card uses the saved offers and the current time. The comparison date and counter source filter stay with the history.

Use `list_shared_shops` to see the labels in your workspace. `get_shared_shop` returns the latest display, including its date. `get_crop_price_history` compares saved bids under one label. Ask “How often have I seen a better home price for this grade?” On the **What changed?** card, choose a shop and open **Home price history** under **Crop bids**. Pick a grade and choose **Compare prices** to read up to 14 recent displays under that label. Enter a minimum bid to check how often the confirmed home price periods on this page met your target. The optional `minimum_unit_bid` leaves watches unchanged. The observed range and counts of lower, equal and higher earlier bids cover just the returned page. Missing and conflicting quotes stay out of those counts. The separate `price_periods` result counts each earlier period once, using its reported end and only consistent bids observed before expiry. [How price periods are compared](private-origin.md). Ask “Was that a good price?” with `assess_home_crop_bids` and the shop label to compare each dated bid with the published base and price range for its harvest grade. The workspace downloads the public table and keeps your shop label and bids private. A play plan can surface home bids during the reported crop period. When several shops are available, supply a label. A shop's stock list describes what was displayed at the time of collection.

Ask “Which seeds appeared since my last visit?” with `get_shop_stock_changes`, your shop label, and either `seeds` or `goods`. Give a date with its timezone to look farther back. The companion compares two saved displays for that shelf and shows their dates. With a single reading it shows what was there and says that the earlier display is missing.

Ask “What can I sell without making a trip?” With `home_only: true`, a fresh shared home shop is enough. To exclude specific buyers instead, give `skip_buyer_codes` a list of exact Star Codes. These options work on `plan_harvest_sale`, `plan_recorded_harvest_sale` and `what_should_i_do_next`. The play card offers **Stay home this time**, **Skip** for the suggested buyer and **Compare all buyers** to reset the choice. This also filters the visit’s price watch suggestions. Your saved watches stay unchanged.

Ask “What sells best right now?” with `plan_earn_dough`. Add the shared shop `label` to compare fresh bids for the spare harvest. Without a label the answer uses Miracle Parade’s normal prices. Give the hour, weather and region you know. For catches and gathering, the server assumes the current published season unless you give another one or use `season: "year"`. The server checks your own workspace’s collection and bag. Counts you give for this comparison stay temporary.

Ask “My friend is coming over tomorrow, can you help me get my planet ready?” with `plan_friend_visit`, or use `part: "visiting"` before you go to theirs. `find_what_is_special` answers “What’s the most special thing about my planet?” from the pages, stories and goals in your own workspace. Nothing about your friend is saved. Public requests carry only a language.

Ask “Can you make me a checklist for this week?” with `plan_my_week`. It lists published event dates, birthdays from your shared roster and your open goals. Items you keep become goals in your own workspace, and finishing one ticks it off.

Ask “I have three days off, what’s a nice bigger thing to work towards?” with `plan_bigger_project`. It uses the goals, recipes, donations and Omnidex counts in your own workspace. Home Rating stays with your private server or phone, so say the number for this answer. Counts you say are not saved.

Ask “I found something dark red on the beach, what is it?” with `identify_what_i_found`. Only the whole public tables are requested, and your words are compared inside the service. Name a planet to see your saved discovery and donation marks beside each possibility.

For “Which missing fish can I catch together tonight?” use `find_what_to_catch` with `same_spot: true`, `kind: "fish"` and `planet_hour: "tonight"`. Give the planet for wanted and undonated creatures. Only the public tables go to Miracle Parade.

Ask “What can I catch right now?” with `planet_hour: "now"`. The hour comes from the planet's game server, from the only saved planet, or from `game_server`. `server_clock` gives that hour and when the creatures change. If the server is unknown, the answer asks for it and assumes no hour. Without an hour the whole list comes back, and `out_now: false` marks what isn't out at the moment. The 06:00 and 18:00 hours stay unconfirmed. `plan_earn_dough`, `plan_friend_visit`, `plan_creature_outing` and `plan_starsea_voyage` take “now” too.

Ask “What can I sell from my bag if I keep two wheat?” The `plan_recorded_harvest_sale` tool uses the recorded bag for a selected planet, your chosen shop label and the quantities to keep by catalogue ID. The shop label is optional there and in `plan_harvest_sale`. Without a shared shop or a current reading, `normal_prices` ranks the stacks at normal public prices and says that today's shop may pay differently. It holds back the same ingredients as `review_bag_space` and lists a stack under `recount_before_sale` when a gift may have used some of it. It prices identified grades at home and compares selling the surplus on one visit when a matching board is available. A newer standalone home reading can price your bag while the older board awaits a refresh. The calculation leaves your counts in place.

Ask “I want to bake four Gingerbread Cookies. What could I sell at my garden shop afterwards?” Give the sale tool `crafts_by_recipe` with the recipe slugs and craft counts, or give the first-move planner `crafts_before_sale` and your `shop_label`. The workspace allocates ingredients across all dishes before it prices the spare crops. If a dish is short, the plan identifies the unfilled slots. On the play card, choose the recipe under **Crafts before selling** and select **Recheck ingredients** to try another quantity against the same bag and shop. Zero skips the recipe for this comparison. For batches that depend on a goal, use `crafts_by_goal` with the open goal ID and its recipe counts. The planner includes these batches when the goal fits. To keep the ingredients even if the goal is skipped or takes too long, choose **Keep ingredients for later** or pass the linked goal ID in `reserve_goal_ids`. The planner counts each linked recipe batch once. Counts in `crafts_before_sale` are always additional. The JSON play-plan endpoint accepts the same options. Shop labels are independent of planet IDs, so the planner asks which shop to use when you omit the label.

The **Seed shopping** card in compatible assistants lets you adjust quantities and a trip budget for the same shop. A blank budget uses the selected planet’s recorded Dough when available. Zero is a budget of zero. The estimate leaves your wallet and bag unchanged.

To budget for seeds and cooking together, send `"seed_order": {"crops": {"Rice": 4}, "available_dough": 2}` with the play plan above. Omit `available_dough` to use the selected planet’s recorded balance. The plan compares the seed estimate with the priced surplus after setting aside ingredients and birthday gifts. For a known shortfall, `seed_plan.to_cover_gap` shows which units could cover it at confirmed bids. Only a shortfall with known prices and a complete sale estimate produces `seed_plan.after_sale`. The amount stays separate from your current balance. This works over MCP and the JSON play-plan endpoint.

Ask “How much Dough should I bring for three Wheat Seeds and four Rice Seeds, and can I buy both in one visit?” with `plan_seed_shopping`. Give your market label to see the home shelf and seed listings you shared under it. The planner checks home first and suggests the visit covering the most remaining seed names at each step. It shows what you still need to locate and keeps all listed alternatives with the board date. This is a suggested order. Check actual quantities and purchase limits in game before traveling. You can get the catalogue estimate before sharing a market.

To include visiting players’ seed listings, open the seed board in the local collector and preview it:

```sh
uv run --locked --extra sharing petit-share --state-dir /path/to/private-state --server https://companion.example.org/mcp --seed-board garden --preview
```

The preview shows the names, item IDs, visit codes, observation time and any reported stale flags. Repeat without `--preview` to approve this board for the displayed workspace. Home shops, crop boards and seed boards each have separate approvals. The workspace keeps the latest seed board for each label, including an observed empty board. Ask for `list_seed_boards` to see the dates. Use `--seed-board garden --forget` to stop repeat sharing and `remove_seed_board` to erase that label’s hosted seed listings and codes. A full export includes the retained listings.

To check whether you can afford that trip, supply a Dough budget or select the planet whose balance you recorded. `get_recorded_wallet` reads that planet’s dated currency counts. A shop label identifies a market, so selecting a shop and selecting the planet paying for the seeds are separate choices.

An assistant that can read images can save clearly legible bag counts from a screenshot you supply. Give it the planet and capture time. With `record_named_bag_counts`, the workspace matches transcribed names locally against the public catalogue in your language. Ambiguous names come back for clarification. The workspace stores accepted counts with their source and preserves a later player correction when the same screenshot is transcribed again. See [bag and screenshot coverage](source-coverage.md) for examples.

To stop repeat sharing for one label on this device, use the same command with `--home-shop garden --forget`. To delete that label's hosted history, ask for `remove_shared_shop`. Keeping local consent permits future shares from the collector.

## Compare buyers for a harvest

Choose **Copy code** beside a buyer, matching price watch or seed stop to take just the visit code into the game. If your assistant blocks clipboard writes, use your device’s Copy command on the selected code. The card never reads the clipboard. Check the date on a seed listing and confirm the offer in game.

Ask “I have two Wheat and three Corn. How much could I earn at home, and is one visit worth the trip?” The assistant can compare the total from selling at home with selling some stacks to a single listed buyer. It shows the gain and the visit code for a qualifying buyer. A partially priced harvest is identified as such.

If you’re raising Dough and the suggested buyer is unavailable, ask “Can I cover that at home?” or expand **Stay home**. When the best sale needs a visit, `target_sale.home_alternative` gives the fewest units needed at home or the remaining shortfall on confirmed bids. For a seed order, look under `seed_plan.to_cover_gap.home_alternative`. Check the bid window before using either route.

Ask “Who else could cover it?” or expand **Try … instead**. The planner includes `backup_buyer` beside `home_alternative` when a different buyer can reduce the shortfall or reach the target with fewer units than at home. It considers the whole observed board before shortening the displayed list. Pick one route. Each estimate starts from the same crops.

You can also give the same harvest when asking “What should I do first?” A confirmed buyer can lead your list alongside the goals that fit your session. The assistant uses your sole shared board automatically when you ask without naming a planet. If you name a planet or have multiple boards, choose the shop label you mean.

Open the home shop and Greenmarket Board in one collector visit. Preview the bids and listed visit codes on your device before choosing whether to send them to your own workspace.

```sh
uv run --locked --extra sharing petit-share --state-dir /path/to/private-state --server https://companion.example.org/mcp --crop-board garden --preview
```

To share, repeat the command without `--preview` and confirm the destination. Board sharing has its own approval, even if you already share a home shop called `garden`. Only the latest paired board per label is kept in the workspace. The planner needs a known, unexpired crop period to recommend a trip. If a repeat collection fails, the collector reports the failure on your device and keeps the previous hosted board.

Ask for `list_crop_boards` to see your labels and dates. To stop repeat uploads, add `--forget` to the board command. To erase the stored bids and visit codes, ask for `remove_crop_board` with that label. A full workspace export includes listed codes while the board is stored, including after the crop period ends.

## Export or clear hosted data

Ask for a summary of your hosted workspace with `get_workspace(include_data_summary=true)`. It gives the number of goals, ingredient counts, shared Planet Cards and home shop readings. To keep a copy, request `export_workspace_data` from a client you trust with your player data. The JSON includes every dated reading, goal and count in a consistent database snapshot. This full export becomes visible to the client that requests it.

For a planet’s Dough, `record_ingredient_count` accepts item ID `currency.200002`, the amount and its observation time. You can enter older counts without replacing the newest one, or correct a count by reusing its time. Give that exact time to `forget_ingredient_count` to remove one observation. Ask `get_recorded_wallet` with the full price as `target_dough` to estimate when your balance might cover it.

An export with earlier balances uses `petit-workspace-v2` and includes the older rows under `records.dough_history`. Save the `dough_player_file` object as JSON to open the wallet in the phone’s portable-player import or restore it into a fresh private installation. To bring phone or private-server Dough counts into your hosted workspace, ask a connected assistant with write access to replay only the wallet’s dated observations for the matching planet with `record_bag_counts`, keeping each row’s amount, source and time.

For a recipe or gift question, `list_ingredient_counts` can check just the exact catalogue item IDs for one of your planets. The response distinguishes an unrecorded stack from a recorded zero. If a later visit reports gifting that exact item ID, check the remaining count before relying on it.

With `planet.write`, you can [take back a deletion](private-origin.md#take-back-a-deletion) in the same workspace. The summary counts undoable deletions separately. The export omits their contents and receipts. You have seven days. Older copies are erased the next time any player deletes or restores something, or when the service starts. These receipts live on the running database and can disappear after a crash or restore.

For one saved planet, ask “Forget my planet and keep my journal pages.” The assistant shows the workspace, UID, server and counts from `preview_forget_planet`. With a read-only connection, you can see those counts. Reconnect with permission to make changes (`planet.write`) and review the fresh list before saying yes to **Delete this planet**. `forget_planet` uses the reviewed revision from your own workspace. The [same planet records and undo copies](private-origin.md#forget-my-planet) go together, including shared Cards and rosters. Other planets, general preferences, personal pages and market labels stay. Journal pages and pictures stay unless you specifically include them. There is no undo. Small page markers stay to prevent old saves from bringing back pages you took back or kept just for you.

Without recallable pages, the planet no longer appears in the saved list. Uploading another reading, importing, or restoring a backup can bring it back. To stop repeat uploads, stop the collector or run `petit-share` with the same server and state directory plus `--forget` on the collector device. This clears its sign-in and sharing permissions for that service. The service withdraws waiting books, postcards and links that contain a deleted page, including books made from several journals. Files you already saved, backups and previously shared copies stay where you put them. For just the shared readings, use `remove_shared_planet`. For just one bag count, use `forget_ingredient_count`.

To clear the journal, review the account and counts first. `clear_workspace_data` requires write access and the exact workspace and revision you reviewed. If the records change before the deletion starts, review the updated summary. A successful clear removes the reviewed records and all undoable deletions together. Your local journal and the identity provider's account remain separate. To stop future uploads, also forget the collector's local permission and revoke its grant at the authorization provider. Backup retention is a separate operator responsibility.

## Send your local reading to this workspace

Use this with a community server you trust. Get its HTTPS address from the operator. On the computer where you used `petit-connect --planet-card`, point the collector at the same private state directory. These examples use a placeholder server and directory.

```sh
uv run --locked --extra sharing petit-share --state-dir /path/to/private-state --server https://companion.example.org/mcp --preview
uv run --locked --extra sharing petit-share --state-dir /path/to/private-state --server https://companion.example.org/mcp
```

The preview shows the selected UID, region, time and sections locally. If several planets are present, select one with `--uid` and `--region`. Sharing sends that role, timestamp, reported source, and the available profile and aggregate Omnidex fields. Your game browser session stays on the computer.

On the first share, sign in to the companion service in your browser. Then check the destination shown in your terminal and confirm the planet. Compare the twelve characters shown by the collector with the workspace nickname in your assistant or the display value from `get_workspace`. The workspace responses omit your sign-in email. A cancelled confirmation leaves the reading on your computer. Repeating an approved share sends the latest locally saved reading. Use `--non-interactive` for repeat runs after approval.

If a device clock is more than two minutes ahead, the service refuses future-dated observations so they cannot displace your next visit. Roster dates must already be in the past. Check the clock and time zone, then collect a fresh reading. The service keeps the original time of accepted readings.

The collector protects its service authorization with Windows Credential Manager, macOS Keychain or Linux Secret Service. Run `petit-share` with the same server and directory plus `--forget` to clear the local sign-in and sharing permissions for that service. To remove existing hosted readings, use `remove_shared_planet` in your workspace. To revoke the service grant at its source, use the authorization provider's connected-app settings.

After confirming a share, you can have that computer refresh and upload a new reading while you play. Close the dedicated sign-in window first. For the home shop example above:

```sh
uv run --locked --extra browser --extra sharing petit-share --state-dir /path/to/private-state --server https://companion.example.org/mcp --home-shop garden --non-interactive --refresh-first --interval-minutes 30
```

For a Planet Card, replace `--home-shop garden` with the approved `--uid` and `--region`. Omit the interval for one attempt. Each pass checks the destination and current local permission before visiting the official source. An unavailable source or a visit returning another role leaves the hosted reading in place. Press Ctrl+C to stop the loop.

Ask the hosted assistant when a reading was taken, when it first reached the workspace, and whether the collector reported trouble afterward. Older readings can have an unknown receipt time. With `--refresh-first`, an unsuccessful visit sends a short failure reason for the approved planet or shop. The workspace attaches the report and its arrival time to the last shared reading. A newer reading starts with no failure report. No other planet's identity or upstream error text is sent. If the collector is offline, the workspace can only report what it last received.

For several recipes, use **Add to cooking list** on each dish, then **Check one bag for all**. Change filters or pages to find another dish. Adding one again updates its quantity. Removing one clears the old estimate. The list is temporary. In the play plan, choose **Keep these before selling** to add the list to the visit’s cooking quantities and price the remaining recorded stacks. Choose a shared shop if prompted. **Restore original crafts** returns to the quantities you started with. An explicitly entered harvest stays separate. You can also ask the assistant to use `plan_crafting_session` with the quantities you want to make. It shares the bag counts from your selected planet across the whole list and reports how much of each ingredient still needs gathering or checking.

If the whole list comes up short, choose **Try 1 × Pear Tart** or another suggested quantity. The preview checks the bag again with the other dishes unchanged. Choose **Check original quantities** to go back, or **Use preview in cooking list** to change the temporary list before reserving ingredients. A preview from a saved goal leaves the goal alone.

### Check a cooking list with saved goals

Start in the dish guide or choose **Browse dish ideas** on a Dishes suggestion in your play plan. When your plan suggests other activities instead, look under **Recipes on open goals**. Add the extra dishes you’re considering to your cooking list.

In the dish guide, **Include saved goals** reads your journal when you tap it. Only open goals with recipes appear. **Refresh saved goals** keeps selections with the same recipes and quantities. If an order changed, select it again to include the new amounts. Refreshing clears the estimate and keeps your temporary list. To set ingredients aside before a sale, use the play plan.

In **Cook together**, open **Include saved goals**, select a goal and choose **Check one bag for all**. Suppose you saved two pear tarts for a picnic and put two more on your list. The card checks four tarts against the same bag, along with any other dishes in the picnic or on your list.

If the card offers **Try 1 extra × Pear Tart**, use it to check three tarts while keeping the two for your picnic. Choose **Use preview in cooking list** to change the extras, then check the bag again.

For a bag sale, **Keep list and goals before selling** counts each selected goal once, even if you skip it. The list adds to any other extra crafts in this visit. **Undo packing change** restores the previous sale plan. Your saved goals and bag counts stay the same.

When checking a sale, the play card can offer **Bake a snack · Buns from 2 to 1**. Choose it to reprice the bag with one batch for that goal. Other goals that use buns keep their quantities. The card offers this shortcut only when one change can cover the list without removing a dish. **Restore original batches** under the goal brings back its starting quantities. For extra crafts, use **Restore original crafts**. All these choices affect this visit alone.

## Run a development installation

Give players the root URL of your community installation. Its setup page shows the exact HTTPS MCP address from your service configuration and explains how to connect an assistant, collect a reading on their computer and confirm the destination. Players can use goals before sharing game data. The setup page works without signing into a player account. Opening it does not connect a game account.

On Linux, install the source checkout with `uv sync --locked --extra community`. Supply a dedicated PostgreSQL database and a role with permission to create the application's table. Use your secret manager for the database connection string. The service uses the Python MCP SDK's OAuth resource-server support and an independently operated authorization server.

| Environment setting | Expected value |
| --- | --- |
| `PETIT_DATABASE_URL` | Connection string for the community database |
| `PETIT_WINDOWS_DOWNLOAD_URL` | Optional public HTTPS link to the Windows x64 collector ZIP you distribute. The setup page shows a download button when set. Use only a build you have verified and intend to distribute. |
| `PETIT_PUBLIC_URL` | HTTPS resource identifier ending in `/mcp` |
| `PETIT_OAUTH_ISSUER` | Exact issuer of the OAuth user access tokens |
| `PETIT_OAUTH_JWKS` | Fixed HTTPS signing-key endpoint for that issuer |
| `PETIT_OIDC_OFFLINE_ACCESS` | Set to `1` when your OpenID Connect issuer requires explicit offline consent to renew a player's session. Enable the `openid` and `offline_access` scopes on that issuer first. |
| `PETIT_PRIVATE_JOURNAL_CLIENT_ID` | Separately registered owner web client ID; reserve `planet.journal.private` for this client |
| `PETIT_OWNER_AUTHORIZATION_URL` | Issuer's HTTPS authorization endpoint |
| `PETIT_OWNER_TOKEN_URL` | Issuer's HTTPS token endpoint |
| `PETIT_OWNER_INTROSPECTION_URL` | Issuer's HTTPS token introspection endpoint |
| `PETIT_OWNER_CLIENT_SECRET` | Owner web client's secret, supplied from the secret manager |
| `PETIT_OWNER_LEGACY_BEARER_RECOVERY` | Set to `1` only for an explicitly selected existing bearer-only recovery client, with `PETIT_PRIVATE_JOURNAL_CLIENT_ID` set and all four web-client settings absent. The legacy client validates signed JWTs through expiry and cannot perform new hosted withdrawal. |
| `PETIT_PORT` | Optional loopback port, default 8187 |

On a Linux host with Docker Engine, build the image from this checkout with `docker build -t petit-planet:local .`. Keep the settings above in a private environment file outside the checkout. The command below uses the host network so the service can reach a host-local PostgreSQL instance and listen on the host’s loopback address. Run your HTTPS ingress on that host. PostgreSQL holds the player workspaces across container replacement.

```sh
docker run --rm --name petit-community --network host --env-file /private/petit-community.env petit-planet:local petit-community-http
```

Start with `uv run --locked --extra community petit-community-http`. It creates the journal tables and listens on IPv4 loopback. The resource publishes discovery at `/.well-known/oauth-protected-resource/mcp`. The authorization server handles consent, refresh and revocation.

The desktop collector publishes its public client metadata at `/oauth/desktop-collector.json` on the configured service origin. An issuer advertising `client_id_metadata_document_supported` can use that HTTPS URL as the client ID. Otherwise the collector requests dynamic client registration. Configure the issuer for native public clients, authorization code with S256 PKCE, the IPv4 loopback redirect `http://127.0.0.1:41283/callback`, and renewable user grants. The issuer must support one of these registration methods.

Configure the resource for delegated human users. Its access tokens must carry the configured resource as audience, the player's stable subject, the OAuth client ID and a space-separated scope grant in a signed RS256 access JWT. Issuer and subject together identify the workspace.

For owner recovery, register a separate confidential web client with the exact callback `https://<community-host>/journal/callback` (include any configured port), authorization code and S256 PKCE, `client_secret_basic` at the token and introspection endpoints, and permission to introspect its own access tokens. The authorization server must honor the `/mcp` resource indicator and issue the same stable subject as the player's ordinary MCP connection. Grant just `planet.read planet.journal.private`; ordinary and dynamically registered clients must be denied the private scope. Set the endpoint values from the same configured issuer's official metadata. The owner route checks the signed access JWT and introspects it before each browse or download, including direct bearer recovery when the web client is configured. A revoked or unverifiable token fails closed. No refresh token or offline grant is requested. The authorization request sends `prompt=login`. Confirm that the issuer then asks for the account’s credentials even when its own session is still open. The browser holds only opaque Secure, HttpOnly cookies. An unfinished sign-in is sealed into its browser’s cookie for ten minutes, so sign-in attempts use no server memory. The visit ends at access-token expiry, sign-out or server restart. Operate the current single-process server so the callback and subsequent visits reach that process. Keep callback query parameters and authorization headers out of ingress logs, serve all routes over HTTPS, and do not enable shared caching for journal responses.

If the issuer cannot provision a distinct confidential client that can introspect its own grant, keep hosted withdrawal disabled until a separately usable owner route is qualified. A public PKCE client with a locally validated short-lived JWT can only detect revocation at expiry without equivalent issuer-supported revocation evidence. The confidential route is selected here to avoid that exposure. Verify the actual provider grants and callback with a synthetic owner before enabling withdrawal for players. Existing withheld pages still need their recovery client available.

For an existing deployment that deliberately retains a previously provisioned bearer-only recovery client, set `PETIT_OWNER_LEGACY_BEARER_RECOVERY=1` alongside its client ID and leave all four web-client settings unset. This preserves the earlier signed-token recovery operation, including its access-token expiry boundary. A client ID alone does not enable private reads. When moving to web recovery, remove the legacy flag and configure all four web-client settings together. Present but empty fields, incomplete or invalid web settings, and simultaneous web and legacy selections return unavailable. Restore the web settings after a configuration error. Select legacy mode only for the already authorized earlier recovery posture, never as an automatic fallback for a broken introspected grant.

With offline access enabled, the collector asks for consent when it first opens the authorization page. A returning collector uses its saved refresh grant for this service's exact MCP URL. These permissions apply to the companion workspace. Players separately choose which game readings to share. Issuers that already provide renewable grants with the two planet scopes can keep the default settings. [OpenID Connect offline access](https://openid.net/specs/openid-connect-core-1_0.html#OfflineAccess).

Reading requires `planet.read`. Adding, replacing or deleting a goal also requires `planet.write`. Personal data is selected from the verified request. Reusing the same goal ID in two workspaces creates independent goals. Catalogue lookups are shared public reference data.

## Watch a crop price

Before deciding what to sell, you can ask “I want Plump Wheat. My Farming Skill is 2. What should I do for this plot?” The crop care planner can look up the grow conditions, next skill milestone, and fertilizers available at your reported level. Tell it if the plot is watered or has pests. This lookup works with a read-only connection and an empty workspace.

Tell the assistant “Watch Wheat at garden for a unit bid of at least 8.” Use the label you chose when sharing that market. You can name the crop in any game language. The watch is saved under the English name shared readings carry. You can save the target before sharing a reading, update it later or ask to forget it. Ask which watches are met, or ask what to do next. A matching bid includes the label, observation time, price and target. A board match also includes the visit code when the listing has one.

On **What changed?**, choose a shared shop and tap **Check my price watches**. This checks only that shop’s latest saved prices. When the matching grade is available in **Home price history**, try the target there to compare earlier home bids. Choose **Check buyers too** to try a minimum against the latest saved display without changing your watches. The assistant calls `list_crop_watches` with `label`, `crop` and `minimum_unit_bid` together for a `preview`. When a buyer meets your target, the card also checks the home bid. A backup buyer must meet the same minimum and beat any confirmed home bid. Both codes disappear when the price period ends.

The assistant checks the most recent shared home crop observation for each watched label. A board can contribute visiting prices only when it came with that home reading. Expired prices need a new reading. You can keep different targets at different markets. If you ask for advice on a particular planet, supply its market label to include its price watches. Hosted watches are checked when you ask.

## Plan a round of Neighbor visits

Tell the assistant which planet you played on, whom you visited and when. You can also name a gift or leave a note for next time. Correct a report using the same Neighbor name and visit time, or ask to forget that visit.

Ask “I can visit Rue, Aster or Vale. Whom should I see first?” The assistant can put Neighbors with no recorded visit first, followed by those you visited longest ago. Give it a starting time if you want to set aside everyone you already visited during this round. When you leave out the names, the hosted planner uses your separately shared Neighbor roster if available. Otherwise it uses the contacts in your visit journal. Check in-game for current presence and gift eligibility.

Visit notes belong to your player workspace and planet. They appear in your workspace export and are included when you clear the reviewed workspace.

## Recover hosted journals after a database loss

The community database holds every player's goals, bag counts, collection notes, play preferences, Planet Cards and shop history. Capture the dedicated database with a PostgreSQL role that can read all those tables. Use an operator-only archive directory and store completed archives under your backup access and retention policy. The archive contains private player data. Use a new filename for each capture.

```sh
umask 077
pg_dump --format=custom --no-unlogged-table-data --dbname=service=petit_source --file=player-journals.dump
pg_restore --list player-journals.dump
```

Here `petit_source` is a libpq service configured for the source database. For a recovery drill, create an empty isolated database from `template0` and configure a different service, `petit_recovery`, for that target. Connect as the intended owner of the restored tables. Keep the recovery service off the public ingress and use a trusted archive.

```sh
pg_restore --single-transaction --no-owner --no-acl --dbname=service=petit_recovery player-journals.dump
```

Start the matching companion version against the recovered database. Keep the configured OAuth issuer and stable player subjects so sign-in resolves the same workspaces. Reapply the target's database permissions. Using an authorized test account, read a known goal, count and dated observation through MCP, then compare the revision returned by `export_workspace_data` to a revision recorded at capture time for that workspace. Writes made after the capture belong to a later recovery point.

The Linux CI exercise captures two synthetic players, restores the archive into a different database, and checks each player's complete exported revision and records through authenticated MCP. A production recovery also needs the identity provider, operator access, service settings and an archive available after the host is lost. The database archive covers the journals. The collector's browser sign-in stays on the player's device. [PostgreSQL backup](https://www.postgresql.org/docs/17/app-pgdump.html) · [PostgreSQL restore](https://www.postgresql.org/docs/17/app-pgrestore.html).

## Exercise two players

Set `PETIT_TEST_DATABASE_URL` to a disposable PostgreSQL database and run `uv run --locked --extra community python -m unittest discover -s tests -p test_community.py`. The test uses a local signing key and two synthetic users, saves a differently named goal under the same ID for each, and compares their answers over Streamable HTTP. It also checks discovery, the read-only grant and clearing reviewed journal data.

A loopback exercise with `oidc-provider` 9.16.1 used its default refresh-token policy, dynamic registration, synthetic player consent, S256 PKCE and a resource-specific JWT to call `get_workspace`. After the local access grant expired, a fresh collector renewed it for the same MCP resource and read the same workspace without opening a browser. URL-based client identification is covered by the offline suite. Public ingress, the deployed issuer, ChatGPT consent, game-account linking, identity-account deletion and recovery still require qualification for a public installation.

The separate owner browser journey can be exercised against a disposable PostgreSQL database and isolated Chromium. Install the existing browser extra and its pinned Chromium browser, set `PETIT_TEST_DATABASE_URL` and `PETIT_TEST_OWNER_BROWSER=1`, then run `uv run --locked --extra community --extra browser python -m unittest discover -s tests -p test_owner_journal_browser.py`. The fixture uses HTTPS, synthetic accounts, signed resource-specific access JWTs, authorization-code consent, PKCE, client authentication and active-token introspection. It starts at the community Home and exercises recovery without a prior page selection. The fixture is independent of the actual public issuer and ingress.
