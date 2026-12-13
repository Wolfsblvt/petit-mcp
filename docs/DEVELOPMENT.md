# Running the companion

## Meaning

Start with [a first visit in the iPhone simulator](#try-a-first-visit-offline), [a local play plan](#your-first-play-plan) or [the portable Windows build](#portable-windows-build). Planet Journal runs independently on the phone. For a local MCP installation, the stdio client and server run under the same player account.

## Start a server

Install [uv](https://docs.astral.sh/uv/) and Python 3.12 or newer. From the repository root run `uv sync --locked`. Use `uv run petit-mcp` to start the MCP stdio server. It waits for a client on standard input. Point your MCP client at the absolute checkout directory using the example in the README.

Run `uv run python -m unittest discover -s tests` for the offline suite, including a real MCP client session. Run `uv build` to create the wheel and source distribution. For the end-to-end optional browser connector specimen, install the browser extra and Microsoft Edge, then run `uv run --extra browser python tests/test_connector.py`. That test uses a dedicated temporary profile and synthetic shop response.

## Private player data

### Your first play plan

To try fishing before a higher-priority gardening goal, open **Choose a first goal** in the play card. Pick fishing and choose **Try this goal first**. The planner compares the new order with your usual priorities, keeping the same skips and time estimates. It names goals that change places, shows the difference in free minutes and reserves ingredients for linked goals that fit. **Use usual goal order** removes the preference. Neither choice edits your journal.

With no time limit, the plan suggests up to three goals. The picker still offers every open goal you haven’t skipped. Picking one outside the top three moves it into the plan and leaves the displaced goal open.

In the interactive terminal, type `first` and choose a goal by number. Type `first off` to return to the usual order. You can also start a visit with `uv run petit-plan --minutes 15 --first-goal fish` using an ID from `goal list`.

Both Python servers accept an open goal ID as `first_goal_id` on `what_should_i_do_next`. The response’s `first_choice` explains whether that goal was scheduled, skipped, too long, missing an estimate or no longer open. The choice applies to player goals. Urgent checks such as a price target about to expire can still appear above them.

To pick a collection activity, the planner looks for your newest wanted entry in the suggested Omnidex category. If none matches, it shows your latest other wish. Only your reports supply item names. The dated card supplies category counts.

When two approaches suggest different categories, open **More in this plan** if needed and choose **Try least explored** or **Try closest to finishing**. The first uses the lowest share collected and the second uses the fewest discoveries left. In the interactive terminal, use `focus explore`, `focus finish` or `focus off` to restore your usual choice. An assistant can pass `collection_focus` as `least_complete` or `nearest_finish`. These choices apply only to this visit.

From the source checkout, run `uv run --locked petit-plan --interactive --minutes 15` and type `add` to save a goal. A ten-minute goal leaves five minutes for the rest of the visit. The [interactive controls](#portable-windows-build) also work in the terminal.

Ask “How much wheat would I have to sell for three rice seeds?” Both Python servers accept `seed_order` on `what_should_i_do_next`. For example, pass `{"seed_order":{"crops":{"Rice":3},"available_dough":2},"harvest":[{"crop":"Wheat","quantity":5}]}`. On the private server, `"crop":"Wheat","quantity":5` in place of `harvest` gives the same comparison. For recorded surplus, replace `harvest` with `keep_in_bag` and your reserves by item ID. Give the hosted server a shop label. A seed shortfall becomes a sale target. The MCP checks all confirmed bids before trimming the list of trips. It suggests the fewest units across home and at most one buyer, preferring home on a tie. The buyer can differ from the one that pays most for the whole harvest. The play card shows quantities, bids and the remaining budget. Expand **Compare selling all available stacks instead** to see the other route. The two estimates use the same crops. Use **Edit seed quantities or budget** to change several crops and your trip budget together. Over-limit crops appear first. Enter zero Dough to fund the whole order from a sale, or leave the budget blank to use recorded Dough if one planet matches and has a saved balance. Choose **Reprice seeds** to recalculate the same visit and sale. Your saved counts stay the same. Confirm the quoted bids and seed prices before selling. Explicit harvest quantities should already exclude anything you want to keep.

In an assistant, try “I have 15 minutes. My wheat has pests, and I haven’t checked the water yet. What first?” Both MCP servers accept a single `plot` report in `what_should_i_do_next`. A confirmed care problem goes before ordinary goals. An unconfirmed check follows them. The plan leaves your goal estimates intact. In a compatible interactive card, **Check a growing crop** lets you update or remove the report. Switching to another planet clears it. For the full fertilizer and skill reference, ask for `plan_crop_care`.

After you check the plot in game, use **I watered it** or **I cleared the pests** beside the recommendation. If a condition is still unknown, choose the answer that matches what you see. Each button updates just that part of the current report.

Try “It’s raining at 10 pm on my planet. Which of my wanted creatures should I look for first?” Both MCP servers accept `creature_outing` in `what_should_i_do_next`, for example `{"weather":"rain","planet_hour":22}`. Choose one planet. In a compatible play-plan card, **Plan a creature outing** also lets you select the season and location, check the next 25 entries or clear the request. Switching planets clears the conditions.

A matching window can put a catch ahead of ordinary goals. Uncertain stops stay visible beside the controls. The plan leaves goal durations alone and never records a catch. Ask for `plan_creature_outing` for the detailed conditions and alternative stops.

Include the in-game hour to see when to check again. For a night window of 18:00–06:00, a noon visit suggests 19:00 today. The planner skips uncertain boundary hours, holds the other reported conditions fixed and groups the earliest later matches on this page. If an islet fits that window, it names a stop, the catches to look for there and any listed access requirement. Check the weather again before you go. The time refers to your planet’s clock.

Leave Location on **Any** to see a later Starsea opportunity even when the same creature is available on the mainland now. In an interactive card, tap **Preview** to check that hour for the same planet and page of wanted creatures. The preview keeps your season and weather. It leaves the original hour in the plan and sends no change to the assistant’s context.

For a scriptable sequence, use a stable goal ID such as `garden`. Reusing an ID with `goal set` replaces that goal.

```sh
uv run --locked petit-plan goal set garden "Plan my garden" --estimate 10 --priority 5
uv run --locked petit-plan --minutes 15
uv run --locked petit-plan goal finish garden
uv run --locked petit-plan goal list
```

Update just the fields you want with `uv run --locked petit-plan goal edit garden --estimate 5 --note "Start by the pond"`. The first move and the goal list show that note. A finished goal stays finished when you edit it. Use `--reopen` to put it back in the plan, or `--clear-note` and `--clear-estimate` to remove those values. An assistant can make the same changes with `edit_goal`. Full player backups with goal notes use `petit-player-v12`. Readings-only exports leave player goals and notes in the journal.

With a saved Starmigo shop and crop board from the same visit, add the stacks you want to sell. For example, `uv run --locked petit-plan --sell Wheat 2 --sell Turnip 8` shows which stacks to sell at home, which to take to one listed buyer, and their proceeds in Dough. If several grades share a name, rerun with the item ID shown. A missing bid leaves that crop unpriced and the plan shows the subtotal for the other stacks.

During an interactive visit, enter `harvest Wheat 2, Turnip 8` to set or replace the entire list. A replacement keeps your Dough target. Use `harvest off` to clear both before pricing your recorded bag. To switch from a bag sale to explicit stacks, use `sell off` in the kitchen first. That clears this visit’s packing list and target. Neither action changes saved counts.

If you only need 50 Dough, add `--target-dough 50` to a harvest or recorded bag sale. In an interactive plan, type `raise 50` to change the amount or `raise off` to return to the full harvest. The planner uses the fewest priced units it can, preferring home on a tie. If the target is out of reach, it shows the shortfall.

On the interactive play card, choose **Compare a harvest** or **Edit harvest stacks**. Enter the crops you want to sell and their quantities. Select the market ID if two grades share a name. Set units to zero to leave a stack out. Removing every stack clears the sale and its target. The card sends your changes to the assistant when you choose **Price harvest**. A recorded bag sale uses its own packing controls instead.

Choose **Raise a specific amount** and enter the Dough you want from the sale. **Find smallest sale** keeps this visit’s packing choices. Compare the full sale as an alternative. Both routes use the same stacks. With an assistant, give `what_should_i_do_next` a `target_dough` and your harvest or bag sale options. A seed order calculates its own target from the shortfall.

If you already recorded your bag, ask “What should I sell first if I keep four of these for cooking?” Give the item’s catalogue ID or let the assistant look it up. In the terminal, use `uv run --locked petit-plan --sell-from-bag --keep crop.14 4`, replacing the example ID with yours. Omit `--keep` to price all eligible recorded surplus. Select a planet with `--uid` and `--server` when you have more than one. The plan shows its dated counts, reserves and unpriced crops. A sale estimate leaves the bag unchanged.

To find out how many crafts your counted stacks cover, run `uv run --locked petit-plan recipe "Gingerbread Cookie"`. The answer includes the dated counts it used and what you would need for one more craft. Use a catalogue slug or supply a localized recipe name with `--language`, for example `--language deu`. If several planets have counts, put `--uid` and `--server` before `recipe` to select one.

Add `--find-stops` after the recipe name to see possible gathering locations for **one more craft**. For example, if you have five pears and each tart takes two, the lookup looks for the one pear missing from the third tart. In the interactive kitchen, use `gather NAME` or `gather 1` for the first dish in a comparison.

To reserve ingredients by dish, run `uv run --locked petit-plan --cook-before-selling "Gingerbread Cookie" 4`. Enter an English recipe name or the lowercase slug from its catalogue page. Repeat the flag for other dishes. The player terminal lists the ingredients set aside across the whole cooking plan and prices the remaining harvest. If the bag cannot cover it, the plan shows what to check first.

Enter an absolute count with `uv run --locked petit-plan --uid UID --server SERVER bag record Wheat 10`. Name matching uses the public index for the selected language. If several items match, choose one of the returned IDs and rerun with `bag record --id ITEM_ID 10`. Exact ID entry works offline. Use `bag list` to read back the item, source and observation time. For a count transcribed from an image, add `--source screenshot --at 2026-03-01T10:00:00+01:00` with its actual capture time. Record zero for a known empty stack or use `bag forget ITEM_ID` to remove its record.

To include resident birthdays, give the date on your in-game calendar, for example `uv run --locked petit-plan --birthdays-on 2026-12-31`. The planner checks your selected planet’s saved roster and suggests gifts from its dated bag counts. With multiple planets, pick one with `--uid` and `--server`. In an MCP client, ask “What should I do first for resident birthdays on December 31, 2026?”

Combine the birthday date with `--sell-from-bag` or `--cook-before-selling` when you plan both errands. The planner packs the selected birthday gifts first, allocates the remaining ingredients across your crafts, then prices surplus crops. A manual `--keep` quantity is the minimum you want to retain in total. The plan leaves your recorded bag unchanged.

If you’ve already visited some Neighbors, tell the assistant when your round began, including your time zone. The terminal equivalent is `--visits-since 2026-12-31T09:00:00+01:00`. The planner skips visits you recorded from that instant onward. Birthday gifts are allocated to the remaining stops. When every named candidate has a visit report, the planner tells you the round is finished.

Record a visit with `uv run --locked petit-plan visit record "Neighbor name" --gift "Gift name"`. Omit the gift when you only want to record the visit. Use `visit list` to see reports, then `visit undo "Neighbor name" TIMESTAMP` to remove one by the exact time shown. With several planets, put `--uid UID --server SERVER` before `visit`. The assistant reads the same reports.

When pricing your recorded bag, the planner asks for a recount if you reported a matching gift after counting a stack of surplus crops. It compares the gift with the exact catalogue ID or the crop name in your selected language, ignoring case. A name can match several grades. The sale and seed estimates still use the recorded quantities. Check the listed stacks in game and record fresh counts to update the estimates. A visit never deducts items automatically.

The estimate is your own. The plan fits open goals into the time you give it. Reusing an ID with `goal set` replaces its title, estimate and priority and reopens it. An assistant connected to this journal can use the same goals. If the journal contains several planets, the terminal shows the saved UID and server choices. Pass both with `--uid` and `--server` to see one planet's collection and Neighbor suggestions.

### Choose the player folder

`PETIT_STATE_DIR` selects your journal and saved market observations. The default is `.petit-planet` under your home directory. Use a private folder outside the source checkout. Each installation directory represents **one player**. Keep separate folders for separate players. Local SQLite stores goals and Chronicle history. The browser profile is local sign-in state and deserves the same protection as your normal browser profile.

For a custom folder, put `--state-dir PATH` before `goal` or the session options on each `petit-plan` command. Pass that same path to `petit-connect --state-dir PATH` and set `PETIT_STATE_DIR` in your MCP client's server environment. A portable Windows build uses its adjacent `Player` folder by default.

### Starmigo market

Ask “Did my sign-in work?” to inspect `get_connection_status`. It lists the sections actually saved for each role and the age and period of market observations. A browser profile on disk by itself does not establish a successful read.

While the sign-in window is open, a second terminal can read the same receipts with `petit-connect --status --state-dir PATH`. Use the same private directory as the collector. The command prints observation times and available sections and omits player identifiers. It also works offline.

With Microsoft Edge installed, use `uv sync --locked --extra browser`, then `uv run --extra browser petit-connect --state-dir PATH`. Use the same private directory in your MCP client's configuration. The helper opens the official Starmigo page in a dedicated browser profile. Sign in there, open your shop and any listing board you want to observe, then close the window. The helper saves each recognized successful market read immediately. A later `--refresh` attempts a headless shop refresh using this profile. Upstream challenges require reopening the visible connector. This development route has been tested with a synthetic browser response and the real signed-out landing page. Live role and region behavior remain under qualification.

The private market path has now also been exercised with a signed-in global account. The displayed crop prices matched the local MCP observation. The board returned crop listings and an empty seed list. Other accounts, languages and regions still need qualification. Use `find_crop_buyers` with a crop and quantity after a joint shop and board refresh. The tool reports the number of listings examined and preserves a visit code when a listing shares one.

Use `petit-connect --all --state-dir PATH` to connect both official pages in sequence. Windows defaults to Edge and Linux to Chrome. Set `PETIT_BROWSER_CHANNEL` in the MCP environment if the collector uses a different installed channel. Once connected, `refresh_player_data` refreshes a selected source without showing a window. `get_saved_planet` reads the last saved card when the collector is offline.

If a refresh reports `profile_in_use`, finish the sign-in or other refresh using this collector profile, then retry. You can ask the assistant for the saved Planet Card and market while the window is open. The refresh status keeps the last successful date alongside the latest attempt.

When the Greenmarket Board opens, crop and seed listings can arrive in either order. The collector saves each as it arrives and waits up to ten seconds for both. A successful shop refresh can still have an older or missing board, so check the date on the particular listings you need.

To keep both readings fresh while you play, close the sign-in window and run `petit-connect --refresh --all --interval-minutes 30 --state-dir PATH` on the collector host. It checks each source immediately, waits 30 minutes after both attempts finish, and repeats until you press Ctrl+C. Omit the interval for a single pass. If a browser session expires, the last saved readings remain available. Stop the repeating command, reconnect in the visible official page, and restart it.

Ask “When did my collector last succeed?” on an MCP installation using that directory. `get_connection_status` reports the latest completed headless attempt and last successful refresh per source. Each reading still has its own observation time. An empty refresh history means this installation has no recorded headless attempt. These device-local results stay on the collector host when moving player readings to another installation.

### Crop price notifications

Ask your assistant to watch a crop and a minimum bid per unit, for example “Tell me when Wheat reaches 8.” To receive alerts on a phone or desktop, subscribe to an access-controlled topic on an ntfy server you trust. Configure these values in the private environment of this player's collector.

| Variable | Value |
| --- | --- |
| `PETIT_NTFY_SERVER` | HTTPS server origin, such as `https://notify.example.org`. For a local receiver, HTTP on loopback also works. |
| `PETIT_NTFY_TOPIC` | The topic to which the player has subscribed. |
| `PETIT_NTFY_TOKEN` | A publish token if the server requires one. Supply it from your secret manager. |

If a target is met and its price period ends during your visit, the planner puts the match ahead of routine goals. The card and terminal show the deadline and any listed visit code. Check the bid in game before traveling. Travel time is unknown, so a watch takes no minutes from your budget. In the interactive terminal, `finish` still names and completes the first planned goal.

The play card withdraws expired crop bids, buyer codes and projected proceeds when the window closes, including when you reopen an older result. Your seed list and quantity edits stay visible. After a new shop reading arrives, **Recheck saved bids** recalculates the last submitted visit where the assistant supports tool calls. Use **Reprice seeds** instead to include a quantity you just edited. Neither button refreshes the game itself.

Check saved prices once with `uv run petit-connect --state-dir PATH --notify-watches`. To refresh and check while you play, run the command below and keep the collector running. Stop it with Ctrl+C. To remove an individual watch, ask the assistant to forget it.

```sh
uv run --locked --extra browser petit-connect --state-dir PATH --refresh --interval-minutes 30 --notify-watches
```

If your private MCP imports market readings from another machine, run the command on the MCP host against the directory containing your watches and omit `--refresh`. Each interval checks the latest imported readings and needs no browser on that host.

The topic receives the crop, observed bid, home or board location, target, observation time and price-period deadline. Check visit details privately through MCP. Each topic gets one alert per watch threshold and price period. A later period or changed target can qualify again. Without the delivery flag the collector only records observations. [ntfy phone subscriptions](https://docs.ntfy.sh/subscribe/phone/).

Ask “Did my crop alert go through?” on the collector's MCP to read its local receipts. **Accepted** means ntfy acknowledged the message. **Rejected** and **unreachable** can retry on a subsequent check while the price still qualifies. If the service supplies a retry delay, the collector respects it for that alert. **Unconfirmed** means an interrupted attempt may have arrived. Check your subscription before relying on it. The collector suppresses another attempt for that period and threshold. The destination, access token and delivery history stay outside portable player exports.

### Configure Chronicle reads

In the interactive play plan, type `checkin` to see the public monthly web rewards. Type `checkin 3` if you have already claimed three rewards this month and want to see the fourth. The assistant can do the same with `get_web_check_in(days_claimed=3)`. When you omit the count, only a live SDK status can supply it. A saved browser reading stays dated. The next reward in the sequence might be for a later day.

For web check-in, close the dedicated sign-in window and run `petit-connect --web-check-in --state-dir PATH`. The collector opens the official check-in page headlessly and listens for its personal status response. Read the result in `get_web_check_in.last_browser_reading`, including its observation time, whether the account had checked in, and its monthly claimed-day count. A failed refresh preserves the last good reading. This account-level result has no planet UID. Full backups that include it use `petit-player-v7`, and private readings packets use `petit-readings-v3`. Both ends must support that format. The collector does not submit a claim.

Use the same connector with `--planet-card`. It opens the official [HoYoLAB Planet Card](https://act.hoyolab.com/app/hyg-game-record/index.html) in the dedicated profile. Sign in there and select your role. Each successful data section is saved to your local journal immediately. `get_planet_snapshot` can read the saved facts after the browser closes. `--planet-card --refresh` requests another observation from the same profile. A signed-in global player has verified the profile and aggregate Omnidex path. Neighbor data depends on what the official page returns.

Operators with an existing authorized HoYoLAB session may alternatively inject `PETIT_HOYOLAB_SESSION` from a private credential manager into the server process. The Chronicle adapter passes this value to genshin.py. It discovers bound Petit Planet roles, then reads profile and Omnidex for the selected UID. Multiple roles require a choice. Keep this secret out of tool arguments, chat transcripts, source and shared configuration.

The optional SDK connection uses HoYoLAB's connected account for the record-card request. Game UID and server select the planet within that account. The separate first-party browser connection continues to read the Planet Card and Starmigo display. A successful browser sign-in alone establishes no SDK session.

## Run the local MCP server in a container

From the source checkout, build with `docker build -t petit-planet:local .`. The image installs the locked Python environment and runs as an unprivileged user. Configure a stdio MCP client on the same computer to launch this command:

```sh
docker run --rm -i --mount type=volume,source=petit-player,target=/var/lib/petit-planet petit-planet:local
```

Clients using an `mcpServers` configuration can launch it directly.

```json
{
  "mcpServers": {
    "petit-planet": {
      "command": "docker",
      "args": ["run", "--rm", "-i", "--mount", "type=volume,source=petit-player,target=/var/lib/petit-planet", "petit-planet:local"]
    }
  }
}
```

Docker creates the named volume the first time you use it. A new container with the same volume will remember your goals and observations. Choose a different volume name for another player. Try asking the assistant to remember a ten-minute garden goal, reconnect, and ask what fits a fifteen-minute session.

The browser collector runs on the player's desktop. To bring a private readings packet into a container, mount the packet read-only and use the same named volume:

```sh
docker run --rm --mount type=volume,source=petit-player,target=/var/lib/petit-planet --mount type=bind,source=/absolute/path/readings.json,target=/input/readings.json,readonly petit-planet:local petit-data ingest-readings --state-dir /var/lib/petit-planet --file /input/readings.json
```

The container user (UID 10001 on Linux) needs permission to read the mounted packet. Keep the packet private. Rebuilding the image from an updated checkout and restarting the client uses the same player volume.

## Export or restore a player

A full backup with player-reported Neighbor visits uses `petit-player-v9` or later. It restores each dated report, gift and note to its planet. Readings-only exports and reading imports omit this private journal, including when a full backup is used as the input to an import.

Use `petit-data export --state-dir PATH --file player.json` in the installed environment. Save the export in a private location. It contains your goals, crop price watches, dated ingredient counts, named collection entries and notes, Chronicle history and latest market observations, including any visit codes shared on the board. The command refuses to overwrite an existing export. A full export containing collection entries uses `petit-player-v5` and needs a receiver that supports that format. Readings-only exports leave player notes, discoveries, targets and bag counts on the original device.

Use `petit-data restore --file player.json --state-dir NEW_PATH` to restore to a fresh directory, then point the MCP client at that directory. Browser profiles and upstream sessions stay on their original device. Reconnect there or sign in on the destination for new reads.

### Refresh a private server from a separate collector

Full player backups include saved play preferences. Session length and collection focus first appeared in `petit-player-v6`. Saving a reward priority selects `petit-player-v10`, including when the choice is false. Use a companion that supports the format named in your backup. A readings export omits preferences. Ingesting readings from a full backup also preserves the receiving player's own preferences.

An active bag count transcribed from a screenshot selects `petit-player-v11` for full backups. Restoring it retains both capture time and source. Existing manual counts and older full backups remain readable. The on-device journal keeps the original bag table writable by earlier Windows companions. Editing a count through one of those companions marks the replacement as a player report.

After collecting, run `petit-data export-readings --state-dir COLLECTOR_PATH --file readings.json` with a fresh private output filename. Transfer that file through your own private channel. On the server, run `petit-data ingest-readings --file readings.json --state-dir SERVER_PATH` as the service user. Choose the directory belonging to the same player. This local operator command has no public upload endpoint.

To move a single planet to the iPhone journal, add `--uid UID --server SERVER` to `export-readings`. The file contains just that planet’s dated observations, including any recorded residents. A missing match leaves the output file uncreated. The selector leaves account-wide check-in, market readings and other planets behind. In the portable Windows folder, run `Runtime\python.exe companion.py export-readings --uid UID --server SERVER --file my-planet.json`, transfer the file privately, then choose **Import progress readings** on the phone.

If you already operate both installations over SSH, you can pipe a readings update into the same player's server without creating a packet file. Both installations need the pipe options. Use your established service account and its installed executable. For example, in a shell with a byte-preserving pipe:

```sh
petit-data export-readings --state-dir /private/collector --stdout | ssh -T player-host '/opt/petit/bin/petit-data ingest-readings --state-dir /private/player --stdin'
```

The export stream contains private player readings, including any displayed visit codes. The receiver prints only import counts. A truncated packet fails before the journal changes. Repeating a completed transfer keeps existing goals and preferences and skips readings the receiver already has. Check the command's exit status and the receiver's counts before relying on an update.

The collector sends Chronicle observations, the latest market views and dated home crop bids. History preserves crop IDs, names, unit bids, read times and reported crop-period deadlines. Single-view exports retain the older format when the latest shop carries all the available prices. Update both ends before transferring a multi-reading packet (`petit-readings-v2`) or restoring a full history export (`petit-player-v4`).

Historical seed and goods displays travel in `petit-readings-v4` or `petit-player-v8` when the latest shop alone cannot recover them. Update the receiver before importing these files. Each historical shelf contains only its section, observation time, item IDs and display names. An older installation can contribute its last saved shop as the first baseline.

The server keeps goals created through MCP. Replaying a packet adds each dated snapshot once. Older packets can fill historical gaps while preserving the newest market view. Conflicting readings at the same timestamp abort the import. Read `get_saved_planet`, `get_market_observation` and `get_crop_price_history` through the server to check the result. A state directory is private to one player. Use a separate directory before switching game accounts.

## Portable Windows build

Start without signing in by opening **My Play Plan.cmd** and typing `add`. Enter a goal title, then an optional estimate, priority and note. Use `goals` to see the numbered list and select a goal to edit or reopen. Leave a field blank to keep it. Goals are shared across this local journal’s planets. The visit’s planet selection controls which readings the planner uses.

**My Play Plan.cmd** opens an interactive session. After the first recommendation, enter a number of minutes to replan or type `changes` to compare your saved readings. If a player goal comes first, `finish` marks it done. With a time budget the planner subtracts just that goal’s estimate. Enter the actual time left to adjust it. Type `undo` to reopen the last goal or press Enter to close. The usual budget stays unchanged. From source, run `uv run petit-plan --choose-planet --interactive` for the same prompts.

Type `help` or `?` for more commands and examples. Type `skip` to set the suggested goal aside for this visit. The next plan can use all of its minutes. Type the command beside the skipped goal, such as `back 1`, to bring it back. The next time you open the planner all open goals are eligible again. From the terminal, use `uv run petit-plan --skip-goal garden` with an ID from `goal list`. Repeat the option to skip several goals.

Type `estimate` to try a different goal time. Choose an open goal by number and enter the minutes you expect to spend this visit. Finishing the goal subtracts that time. Undo restores the previous budget and keeps the visit estimate. Use `estimate off` to return to all saved times, or change one goal’s saved time through `goals` to replace its temporary estimate.

If several planets are saved, **My Play Plan.cmd** offers a numbered list with each UID and server. Pick one for this visit or press Enter to keep the shared plan. From a terminal, `uv run petit-plan --choose-planet --minutes 15` opens the same picker with a fifteen-minute budget.

Type `keepsake` to list Snowfall Neighbors, then `keepsake Heyu` to compare rewards. Enter the last completed stage, the amount still needed on the next stage and your current Archiboos. For example, `0 ? 4` means no completed stages, unknown partial progress and four on hand. Press Enter to browse without counts. During the season the comparison includes potential earnings from the open Footprints you selected with `tasks`. Run the comparison again after checking off tasks and enter your actual balance. These counts stay out of the saved journal.

Use `keepsake / NAME` with an exact English reward name or catalogue ID to find it across Neighbors. Use `keepsake Heyu / NAME` to budget for it on Heyu’s track. Each stage shows one cost for both tracks. Extra copies cost more, and Travel Pass rewards require pass access.

Type `seeds wheat 3, rice 2` to compare a seed list with the selected planet’s recorded Dough. Try `seeds 20 / wheat 3, rice 2` to use 20 Dough for this estimate only. Costs and limits come from the public crop table. If changing a single quantity would fit your budget and the listed limits, the planner shows the alternatives and how much Dough each would leave. All prices must be known for this comparison. The suggested route checks your saved home shelf first, then picks the visit code with the most remaining seed names at each step. The full board list keeps alternatives if a shop has sold out. Check stock and quantities in game before traveling. This command leaves the wallet and bag unchanged.

If changing one quantity can’t bring the list within budget and purchase limits, **Keep the most crop types** suggests a smaller order when possible. It fits one seed of each requested crop first, cheapest first, then adds the cheapest remaining units in your order. Ties follow request order. Both MCP servers return this estimate as `variety_option`. **Try this smaller list** recalculates the route and any harvest shortfall in the card. In the terminal, enter the smaller quantities with `seeds` for their route.

If you’ve already priced a harvest for the visit, `seeds` also checks whether a sale could cover a shortfall. For example, start `uv run petit-plan --interactive --sell Wheat 5` and enter `seeds 2 / rice 3`. With a recorded bag, you can use `sell` in the kitchen first. The calculation uses quantities left after packing. It checks every buyer in the same dated market for the fewest units that cover the gap. It can use confirmed bids even when another stack has no price. If an order exceeds a listed limit, adjust the quantities before planning a sale. Replan if the readings change or the bid window closes.

Type `plot wheat` to check a plot. Enter what you see, for example `dry pests 2 plump` for an unwatered stage with pests, Farming Skill 2 and a Plump target. Leave out unknown details or use `?` for a general check. After tending the plot, `plot watered` and `plot cleared` update just those conditions. Use `plot off` to return to the rest of the plan. Plot reports last for this visit only.

On one saved planet, type `want koi` to search the public English creature list locally. Enter a result number to mark it wanted, or press Enter to cancel. Use `wanted` to review your list and `caught koi` to mark a creature discovered after you catch it. Your notes stay with the entry. A search cannot turn a discovery back into a wanted entry.

Use `collect` on one saved planet to add a personal entry in any Omnidex category without looking it up online. Enter its name, category and optional clue, then choose Wanted or Discovered to save it. Press Enter at that last step to cancel. A personal entry gets a local ID and leaves account totals untouched. Use `want` instead for a creature you want to match with habitat and weather information.

Type `collection` to read dated notes for all categories and both states, or `collection mint` to filter by name. For any saved collection target, type `found mint` and choose the matching number to record your discovery. Use `rewant mint` to put it back on the wanted list. Leave off the name to see all candidates on this planet. Check the category and ID when two items share a name, or press Enter to cancel. Each change keeps your clue and replans the visit.

Use `outing rain 22` for a rainy 10 pm visit. Each new report replaces the previous conditions. Combine an hour from 0 to 23, a season, weather (`rain`, `snow` or `dry`) and a location (`starsea`, `hexia` or `tafa`). Omit anything unknown. Use `outing next` for the next 25 targets and `outing off` to clear the report. The conditions disappear when you close the shortcut. Your collection stays saved.

On one saved planet, type `birthdays 2026-12-31` with the date shown in game. The plan checks residents from the dated Planet Card against the community catalogue. It sets aside matching gifts from your recorded bag before planning dishes and surplus. Use `birthdays off` to skip this check. Changing the in-game date starts a fresh round.

Type `round` to see open stops by number. When you check birthdays, the numbered list puts those residents first. Check the names and event in game. After a visit, type `visited 1` or `visited 1 Pear Tart` in that list to record the visit and optional gift on this planet. The plan shows who’s left and who has a report for this round. Use `undo visit` at the main prompt to remove the latest report you just made. Goal undo and minutes stay separate.

Reports stay in your journal. The round starts when you first record a visit from the list unless you supplied `--visits-since`. Closing the plan ends the filter. Update any gifts you used in `kitchen` before relying on your remaining counts. Reporting a visit releases its birthday reservation without subtracting stock.

Type `prices` from the main prompt to see saved home bids and price targets. Try `history Wheat` to see the observed range and compare the newest bid with earlier prices across up to 14 home displays, or `try Wheat 20` to see how many confirmed home price periods reached 20 Dough per unit and when you last saw that bid or better. The trial leaves your price targets unchanged. Use `watch Wheat 20` to save a target. The history compares individual displays and separately counts earlier price periods with a better bid. Ten checks during one period count once in that comparison. If several grades share a name, use the displayed Starmigo ID. Use `remove Wheat` to remove a target saved by name. Press Enter to replan. Targets stay in this journal across visits. Starmigo supplies no planet ID.

Type `kitchen` on a saved planet. Use `count Apple 4` if you have four apples. This replaces the saved count for that item. Enter zero for an empty stack or use `forget ITEM_ID` to return it to unknown. Type `bag` to see dated counts and IDs. An ambiguous English name stays unsaved. Use `id ITEM_ID 4` with the exact ID to record a count offline.

Try `dishes 2 Cooking Pot` to check six alternatives at a time for Chef Level 2. Either filter can be omitted. Use `next` to keep the filters and turn the page. A dish number opens the batch estimate, dated counts and what you still need for one more craft. You can also use `recipe Aromatic Fruit Tea` directly. Each comparison uses your whole bag independently. The planner leaves your stock unchanged. Press Enter to return to the same visit.

In the kitchen, try `discover with Egg` for an unrecorded dish or `dishes with Wheat` to compare recipes with your bag. Give the English ingredient name or a specific ID such as `forage.30215`. The first list distinguishes cooking links from ingredient labels. The bag comparison opens each recipe on the page and puts listed options first. Check grade requirements and the allocation before relying on a sale estimate. Select a number to see what the recipe needs, or type `next` for another page.

In the kitchen, `discover` lists recipes you haven’t marked discovered on this planet, even before you count your bag. It accepts the same filters, for example `discover 2 Cooking Pot`. Check your Omnidex for any dishes you already know. In either list, `want 1` saves the first recipe as wanted and `found 1` records your discovery. Both use the catalogue recipe ID. Personal entries from `collect` stay separate even if their names match. Your clue and ingredient counts stay intact. Run the list again after each change because the order can change.

To plan several dishes together, use `pack 1 2` for two crafts of dish 1 on the current page or `pack Aromatic Fruit Tea 2` by name. Add other dishes the same way. Press Enter to check the whole menu against one shared bag and price only the surplus. If the ingredients fall short, the plan shows what to check before selling. Reopen `kitchen` to see the list and change a total. Use zero to remove a dish.

Back at the visit prompt, type `gather` to look up stops for the **whole packing list**. Each ingredient slot needs its quantity just once, even when several locations or substitutes could cover it. Check uncounted stacks before heading out. The lookup sends public item and place IDs to Miracle Parade and leaves saved quantities alone.

If a dish depends on an activity, type `link 1 2` and choose an open goal by number. You can also use a recipe name. By default the estimate includes those two batches of dish 1 only when the goal fits. Type `reserve` in the kitchen and choose that goal to keep the ingredients even if you skip it. Type `release` and choose the goal again to return to the default. Neither command changes your saved counts or schedules the goal. A separate `pack` entry for the same dish adds batches you want either way.

Finishing a linked goal pauses the sale estimate because you may have used ingredients. Check the counts in `kitchen` and use `link off` to clear the visit’s links while keeping ordinary packing and minimums. If you finished by mistake, `undo` from the plan restores the goal and its links.

Use `keep crop.14 4` with an ID from `bag` to keep at least four in total, including any set aside for dishes or gifts. Use `sell` alone to check surplus without adding a reservation, or `sell off` to clear the list and stop pricing. These choices last for this visit. They never sell items or change the saved counts.

Type `rewards` to compare Omnidex discoveries. Enter the counts you know, for example `flowers 9 fish 0`. Changing the visit length keeps those counts. Type `rewards fish 18` to replace the entire list, `rewards card` to return to the saved card alone or `rewards off` to put your usual activities first. Your counts and changes to reward priority expire when you close the plan.

Use `tasks add` to enter a board, title and optional set number even if the guide is unavailable. These tasks stay with this visit.

If the guide is slow, use `tasks manual`. With no checklist yet, it asks for your first task. With an existing list, it switches to your entries immediately. Use `tasks add` to keep adding counters. Replanning skips the task guide until you use `tasks guide` to match objectives and rewards again. Both modes keep your checkmarks and First Bazaar total. Explicit searches still use the public guide.

Use `tasks shared` to find objectives listed on two or more boards. Try `tasks shared wheel` or `tasks shared set 3` to narrow the list and keep the matching tasks on other boards. A repeated task has a separate choice for each set, but those sets still belong to one board. Type `tasks wheel` to search the English task table by board, name or objective. Enter the numbers for the tasks you see, separated by spaces. The plan groups activities that could advance several counters. Check each counter in game, then use the numbers under **Your task boards** to mark a task complete (`tasks done 1`), reopen it (`tasks reopen 1`) or remove it (`tasks remove 1`).

Enter `tasks total 2` if your First Bazaar board shows two completed tasks. The planner uses that total for milestones and keeps it separate from individual checkmarks. Use `tasks total off` to clear it. The checklist lasts for this visit and never updates the game.

On Windows x64, run `python tools/build_windows_bundle.py --output artifacts/Petit-Planet-Windows-x64.zip` using Python 3.14 and uv. The builder checks the official CPython 3.14.11 embedded archive against its published SHA-256, installs the locked browser dependencies and includes the local stdio server. The resulting ZIP runs on Windows x64 with Microsoft Edge installed. Extract it into a private folder and open **Connect Petit Planet.cmd**. After connecting, open **My Play Plan.cmd** to see a suggested first move, the evidence for it and your saved play budget. The build is unsigned.

You can read the same plan from source with `uv run petit-plan --state-dir PATH`. Add `--minutes 15 --reward` to try a reward-focused session, or `--no-reward` to skip reward hunting this time. The portable equivalent is `Runtime\python.exe companion.py plan` with the same options. These session choices leave your saved preferences intact.

Try `uv run petit-plan --minutes 15 --subgroup flowers 9 --subgroup fish 0` before signing in. Each count is a discovery total in your Omnidex. You can also give `insects`, `shore-dwellers` or `crops`. Leave unknown totals out. These counts request reward advice for this session and require an internet connection to check the public thresholds.

In **My Play Plan.cmd** or an interactive visit, type `changes today` or `changes yesterday` to compare readings since local midnight on that date. For a particular time, try `changes 2026-03-01 09:00` in your computer's time zone or `changes 2026-03-01T08:00Z` in UTC. Use `changes next` and `changes previous` for more collection reports on the same planet. Entering a new visit length keeps your place. Plain `changes` goes back to the latest two readings per section.

From a terminal, run `uv run petit-plan --state-dir PATH changes`, or `Runtime\python.exe companion.py plan changes` from the Windows companion. Each section compares its latest two saved readings. For a particular visit, use `changes --since 2026-03-02T09:00:00+01:00`. If you have several planets, put `--uid UID --server SERVER` before `changes`. Crop bids and shop shelves use the collector's own readings even when you haven't picked a planet.

Use `changes --source "HoYoLAB Planet Card"` or `changes --source "HoYoLAB Battle Chronicle"` to compare counters within one source. These names also work as `source` on `get_observed_changes`, `get_progress_timeline` and `get_returning_player_brief`. The filter applies before choosing a baseline. Keep it when passing the timeline’s `next_since` as the next page’s `since`.

Looking for a collection to revisit? **What changed?** and the terminal show unfinished Omnidex categories with the same collected count and total at both ends of a comparison from one source. The least complete comes first. The same list appears as `unchanged_unfinished` in `get_observed_changes` and under `planet_progress` in the returning player brief. Matching counts say nothing about play time or which items you found between readings.

In the **What changed?** card, **Crop bids** shows when the latest price period ends. The label changes to **Bid period ended** when it closes. Historical prices stay visible. Open **Home price history** to see a grade’s earlier quotes, each with its own observation time and period end when available.

To see named items, ask “Which catches did I report since Monday morning?” or run `uv run petit-plan changes --since 2026-03-02T08:00:00+01:00`. With a single matching planet, **Your collection reports** shows the latest report for each wanted or discovered item dated strictly after that time. A note edit can update the date. Earlier states and forgotten entries are unavailable. Omnidex totals alone never supply names.

**Next reports** and **Previous reports** page through that planet’s journal without including notes. In the terminal, keep the same date and planet and use the displayed `--collection-offset`. On either MCP server, pass `collection_reports.next_offset` as `collection_offset` to `get_returning_player_brief`. The separate `list_collection_entries` tool accepts `since`, state and category filters and includes journal notes.

The extracted folder contains `read-me.txt` with the local MCP client configuration. The collector and server use the same adjacent `Player` folder, or an explicit `PETIT_STATE_DIR`. Keep that folder when replacing the software. The distribution build takes application sources from the checkout and never needs a player's directory. This is a local Windows route. ChatGPT web and mobile still require remote service access.

## Catalogue provider

Catalogue tools read the documented [Miracle Parade community API](https://api.miracleparade.com/docs). Search returns source IDs, kinds and slugs. Pass the kind and slug to the detail tool to read the entry. Static sell values, market bids and player-supplied quantities carry different meanings. [API terms](https://github.com/ptrlrd/miracle-parade/blob/main/API_TERMS.md).

The running server reuses public catalogue responses for the freshness interval supplied by the provider. A cache hit retains the original observation time. After a rate limit, the tool reports the remaining retry delay and can still answer from a fresh cached entry. Private planet and market observations use separate storage.

## Native game operations

### Try a first visit offline

On a Mac, open `products/ios/PlanetJournal.xcodeproj` in Xcode. Choose the **PlanetJournal** scheme and run it on an iPhone simulator.

1. Tap **Explore a sample planet** beside Sprout. The journal suggests Dishes because the sample has seven of eight discoveries. It can’t tell which dish is missing.
2. On that planet, open **Daily tasks** and turn on **Shared objectives only**. Find **Water the pear trees**. It appears on both Footprints and Mingle.
3. Choose **Add to this visit** for **Garden day · Set 1** and for the Mingle task. Tap **Selected (2)**. You should see one activity with two counters.
4. Choose **Save checklist** and go back to the planet. Mark just the Footprints task done. The Mingle task stays open. Use **Undo** to bring the first one back.

The three sample readings and your practice checklist stay separate from your own history. Leaving the sample discards your edits. Once you save or import a personal reading, the sample link moves beside **My play plan**.

### Explore the guides

Open **Memos and unlocks** to browse feature requirements or search by title, Neighbor name or catalogue ID. The phone downloads the English Miracle Parade quest table and filters it locally. A story may span several stages. Check the current objective in the game and edit the suggested note before saving a goal. Opening the guide on a planet saves to that planet’s plan. The main guide uses the device plan.

To try it offline, open **Explore a sample planet → Memos and unlocks** and plan the Orchard ferry. Two sample Memos share the required title. The guide keeps both clues visible so you can choose the relevant step.

Open **Crop care** from the journal or a planet. Pick a crop and target grade, enter your Farming Skill if known and report watering and pests for this stage. Leave either condition on **Unsure** to get a check instead of assuming a problem. The phone requests the English farming and crop tables from Miracle Parade. Plot details stay on the phone for this lookup. **Plan a plot check** opens an editable goal in the current play plan. The goal keeps the target and growing conditions so you can check the plot again when you visit.

In **Crop care → Plan seed shopping**, enter quantities for one or more crops and optionally how much Dough you have for this trip. A crop selected in **Crop care** starts at one seed. Choose **Change one quantity to fit** when a smaller order works. Tap an alternative to update that crop and leave all other quantities alone. If one change can’t make the list fit, **Try this smaller list** keeps as many crop types as possible, then adds the cheapest extra units within your order and the listed limits. Check the preview for skipped crops before tapping. Only the draft quantities change. The list and trip budget clear when you leave. Two sample Sunbean seeds cost 14 Dough, so a budget of 12 falls short by two. The local MCP operation `plan_seed_shopping` accepts `crops` as a map of English crop or seed names to quantities and an optional `available_dough`. Only the fixed public table is requested. Prices and limits are catalogue references. Check the shop for current stock.

On a planet, tap **Dough balance** in **Play plan** or **Seed shopping** to save an amount you counted in game. Zero is a count. **Forget this count** returns the balance to unknown. The dated count travels with the planet’s exported play plan. The local question **How much Dough did I count?** (`get_recorded_wallet`) reads it offline. Seed estimates use that count unless you enter a trip budget or supply `available_dough`. Clear the trip budget to use the saved count again. No estimate updates a saved count. The device plan has no wallet.

If the full list costs more than your budget, **Find … Dough in my crop bag** carries the shortfall into that planet’s bag. Check your counts or record a crop, then choose **Compare surplus for seeds**. The target starts at the missing amount. The comparison sets aside gifts and ingredients for the visit before pricing what’s left. Go back to your list to try a smaller order. The link needs a price for every seed and quantities within the listed limits. When the bag comparison is available to the assistant, the seed report gives it the same `target_dough` for `plan_bag_sale`.

**Explore a sample planet → Crop care** uses fictional Sunbeans offline. The local MCP operation `plan_crop_care` uses the public tables. Ask about a crop by its base name, with optional skill, target grade and current plot conditions.

Open **Web check-in rewards → Read this month’s rewards** for the public [HoYoLAB web event](https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=e202611201450041&biz=planet). Enter the number of rewards you’ve claimed this month to find the next one in order. With **Explore sample rewards**, enter 1 to see the tea at claim 2. Choose **Sample pear** under **Find a reward** to see how many more check-ins it takes to reach the next pear at claim 4. Clear the count to see the first occurrence. Your selection stays on this screen. The local tool `get_web_check_in_calendar` accepts optional `days_claimed` and `reward` (English name) in chat. The calendar cannot tell whether you’ve checked in today. Use **Open official web check-in** to see your account on HoYoLAB.

Open **Daily tasks** from the journal for a device checklist or from a planet for that planet’s checklist. With no open goals or saved checklist, **What should I do first? → Match daily tasks** opens the guide with **Shared objectives only** on.

To enter a task without a guide, choose **Add by name** in **Daily tasks** before selecting guide results, or in **Saved checklist**. Pick a board, type the title and add a set number if you see one. **Add task** keeps earlier checkmarks and the original checklist date. Swipe left on a saved counter and choose **Remove** to drop just that counter. Removing the last one clears the list.

The local assistant can use `add_saved_task` with `board`, `title` and an optional `set` in an open plan. Tasks entered by name stay separate from guide entries. Check the objective in game. The Keepsake budget counts only rewards from the guide.

To keep guide rewards, ask the assistant to save the matching tasks once you’ve confirmed which ones are open. `save_daily_tasks` takes an `open` list using the same board, title and set fields as `plan_daily_tasks`. If any task is missing or ambiguous, the whole request waits for clarification. Retrying a confirmed selection keeps earlier checkmarks. Public guide chat has no access to the saved list.

Search for a title, set or board. With the shared filter on, a match includes the other boards with the same objective, even under a different title. Turn off the filter to browse every task. When a task repeats across sets, select each open set separately. For example, checking off Set 3 leaves Set 4 open. The local assistant asks which set you mean if several match the same objective.

**Selected** puts shared activities first. To budget time for one, save it as a goal with your own estimate. For the next one-time Bazaar reward, choose **First Bazaar tasks** and enter your completed count.

If you spot another task after saving, select it in **Daily tasks** and choose **Add to saved checklist**. The journal keeps your original date, tasks and checkmarks. It adds only new counters. A task you typed without a set number already matches that title on that board. Remove it first if you want to use a specific set and its listed rewards instead. **Replace saved checklist** starts over with just the current selection.

If you lose connectivity or Miracle Parade asks the phone to wait, **Daily tasks**, **Omnidex rewards** and **Season of Snowfall** can use a public table still in the phone’s cache. The view and local tools mark the saved reference with its response date. Check the current tasks and rewards in game. Reopen the guide to try refreshing it. iOS can evict cached tables. Your own saved checklist stays in the journal and keeps the reference date if you selected tasks offline.

Choose **Save checklist** to keep the selected tasks in this plan. Open **Saved checklist** from the plan even offline. Mark or reopen each counter separately after checking the game. Goals and the First Bazaar total stay independent. Unsaved selections and the entered total disappear when you leave Daily tasks. The first-move answer suggests an open activity without assigning it a duration. In **What should I do first?** or on the planet, use **Mark done** for each board that actually counted it. Undo the last check there, or reopen any counter in **Saved checklist**. These buttons leave your goals and available minutes alone. On another device calendar day it asks you to verify the tasks. The app never assumes a game reset. Clear the checklist or confirm a replacement to start fresh.

Ask the local assistant for a partial name like “wheel” or a set like “Set 3”. On your own plan, a task or visit answer links to **Open Daily tasks**. The phone’s `search_daily_tasks` accepts a `query` and an optional `board`. Set `shared_only` to `true` to find shared objectives with or without a search word.

Ask **What’s left on my checklist?** for the saved date, unchecked objectives and completed counters in this plan. This offline answer uses the same saved copy as the checklist. In chat, name the board and counter to check it off or reopen it. The assistant can use `list_saved_tasks` and `set_saved_task_done` to change one local checkmark. Replacing the list gives the new counters fresh IDs, even when the same objective appears again. Ask how much a Keepsake would cost after the unchecked rewards on your saved list. The budget reads the current checkmarks with `use_saved_checklist` and keeps those potential earnings separate from your reported balance. If an unchecked Footprint lists Archiboos, **Compare unchecked Footprints** opens the Keepsake budget with those potential earnings. Verify the tasks are still available in game. Checked tasks do not contribute, and your balance changes only when you enter it.

The local `plan_daily_tasks` tool takes an array named `open` of board and title pairs, an optional set number per entry, and an optional `bazaar_first_completed` count. The English Miracle Parade table is fetched in full. Matching stays on the device. Verify active tasks, seasonal rewards and progress counters in game.

Open **Season of Snowfall** to look up a Neighbor Keepsake or check a move-in invitation. The phone loads the English reward table from Miracle Parade. Enter your last completed stage, the amount still needed for the next stage and your Archiboo balance. Blank means unknown. The calculator counts a shared stage once and keeps extra copies separate. Travel Pass items require a pass. Check your redemption status in game.

To see whether today’s tasks could cover the gap, start in **Daily tasks**. Add the open Footprints you see, tap **Selected**, then **Compare Snowfall Keepsakes**. Choose a reward and enter your progress and balance. During the season the estimate shows how much you need now and what would remain if you collected the listed rewards. The on-phone tool `plan_snowfall_keepsake` accepts the same `open` list as `plan_daily_tasks`. A shared objective on a Mingle board adds no Archiboos.

The [official invitation conditions](https://planet.hoyoverse.com/en-us/news/168255) work offline. Report current Starsea encounters and Bond level for one Neighbor. The local assistant has the same two operations through `plan_snowfall_keepsake` and `plan_snowfall_invitation`. Only a saved goal and its editable note persist. For an offline example, choose **Frost sail** on the sample planet. With stage 0 complete, 2 left on the first stage and 3 on hand, the shortfall is 7.

To catch up after a break, open an older entry under **Saved readings** and choose **Compare with latest reading**. Both sources and dates appear above the changed counters. Expand either list of counters seen in just one reading to check coverage. The local assistant can also compare from a timestamp, using this planet’s last saved reading at or before that time.

If a different source supplied the latest reading, you can also compare with the newest later reading from the original source when one exists. Expand **Unfinished collections with the same count** to see matching counts and totals, least complete first. The local journal answer includes these too. Neither comparison infers how you spent the time between readings.

Open **Recipe guide** to search Miracle Parade by a recipe name. Select a match to see the listed ingredients, quantities, ingredient options and cooking station when the catalogue supplies them. The lookup sends the search term or recipe slug to the community service. It works before connecting a planet.

For furniture and other crafting recipes, **Crafting materials** shows the quantity of each fixed material. Choose **Add crafting goal** in a planet’s guide to save the list and compare multiple crafts with its recorded bag offline. The phone looks up material names by their public catalogue IDs. When no name is available it keeps the ID so you can still record the matching stack.

Open **Luca Arbor rewards and costs** on a saved planet to see the next reward from its last dated tree level. You can also use **Luca Arbor guide** before importing a planet and enter a level yourself. Choose a node and enter how much Luca you have to compare its listed milestones. The phone fetches the public English table when you open the guide. It keeps the planet, level and budget on the device. Check which milestone you have unlocked in the game.

Open **Neighbor gift guide**, enter a Neighbor’s name and select a match to see their listed birthday and gift reactions. You can also ask on-device chat what to bring them. The app looks up public catalogue entries and resolves the listed gift IDs to names. Conflicting reactions appear together. A gift missing from the catalogue has an unknown reaction. Check your bag before setting out.

On a saved planet, open **Resident roster** to see who appeared on its most recent card with a Neighbor list. The source and date appear beneath the names. The roster works offline and identifies any entries the card left unnamed. Tap a name to open the gift guide with the search filled in. **Find Neighbor** sends the name to the public catalogue. You can also choose **Which Neighbors were listed?** in **Ask about this planet**. A newer reading with only a resident count leaves the dated list available.

When two dated cards for that planet include rosters, the roster also shows newly listed names, names no longer listed, and how many entries had no name on each card. Ask **Who changed on my resident list?** for the same comparison. In chat, give a date and time zone to compare with the last roster saved by that point. A card without a roster says nothing about who was there.

Open **Plan Neighbor visits** from the roster or the first-move screen to record whom you visited. The round suggests a listed Neighbor with no recorded visit first, then the least recently visited. A Neighbor you mark today leaves today’s suggestions. Undoing that mark restores any earlier visit history. Today follows the device calendar. Visit marks stay on this planet in this journal. On-device chat can read the round and record or correct a visit when you ask.

Open **Resident birthdays** from **First move** or **Resident roster** and choose the in-game date. A birthday on that date offers a visit stop. Marking or undoing it updates the same device-day report as **Plan Neighbor visits**. A visit leaves any gift goal open until you finish it. The next seven days include that date. The phone matches the dated names locally against the English Miracle Parade calendar. Missing birthdays and uncertain names appear separately. Tap a birthday on your own planet to choose a gift. An open gift plan appears beside the birthday, so you can check your bag before setting out. The local assistant can use **plan_resident_birthdays** with the same starting date.

Choose **Gift to bring** and **Save gift visit** to put that visit in the plan you opened. Changing the gift for an open visit preserves its priority and time estimate. Once you finish the visit, you can plan another. **What should I do first?** includes the selected gift when the visit fits. The gift, catalogue reaction, date saved and source remain available offline in the goal. The local assistant can also look up a gift, save the visit when asked, and read it back from this plan.

Choose **Add cooking goal** to keep those instructions on the phone. Open the goal in **My play plan** to read it offline, set a priority or estimate the time. To keep the dish on one planet, open that planet and choose **Recipe guide for this planet**. In on-device chat, ask “What ingredients did I save for this goal?” Older cooking goals can pick up the instructions by adding the same dish again under its original goal title. Your existing priority, estimate and completion status carry over. The ingredients describe what the dish calls for. Your planet’s inventory and recipe unlocks are separate records.

When a cooking goal fits this visit, **First move**, the planet journal and local chat tell you which ingredient slot to check for one craft. If the recorded quantities cover it, the recommendation gives the oldest count used and the listed cooking station when known. Open **Check ingredients for…** from the planet or first-move screen to correct a count and see the updated advice.

If a recipe or gift still needs items, choose **Find gathering stops**. The phone compares public locations for the unfilled slots after sharing your bag across the selected goals. A place with two ways to fill the same slot gets credit for one slot. Other items can have a picking or growing clue without a listed stop. Check uncounted stacks before travelling. Only public item and place IDs go to Miracle Parade. The sample cooking goal uses a fictional wheat field.

When Miracle Parade lists a single purchase price at Glenn’s Goods, **Gathering stops** and local assistant answers include a Dough estimate. Repeated ingredients share one line. The estimate skips substitutes, incomplete choices and known grade requirements. Re-save recipes kept before grade support to pick up their requirements. A price does not confirm stock.

For a saved recipe, ask chat “Where could I find the ingredients I’m missing?” The local `lookup_cooking_recipe` tool accepts `find_stops: true` alongside the craft counts and gift goals. With that option off, packing a saved recipe still works offline.

In a planet’s play plan, open the saved cooking goal and choose **Check ingredients in my bag**. Enter the number of crafts and tap a named ingredient to record how many you actually have. Zero means you counted none. Forgetting a count returns it to unknown. A crop matched through the public grade table shares its count with this planet’s crop bag. Other ingredients are kept by catalogue ID. Recipe searches and the grade table come from Miracle Parade. Your counts and the comparison stay on your device.

The packing list assigns each recorded unit to one ingredient slot. When the bag covers the dish, **Price the remaining harvest** sets aside the required units before comparing the device’s saved home and board prices. An estimate leaves all counts intact. In on-device chat try “Can I make two of my saved dish, and what harvest could I sell afterward?” For older saved dishes, adding the recipe again fills in the ingredient IDs used for the comparison.

Finishing a gift or recipe releases its reservation. An older count may include items you just used. The packing list and sale estimate flag those counts for a recheck, including possible ingredient alternatives. Tap the stack in **Crop bag** or the ingredient list and save what you see now. Until then, the estimate assumes the old count still holds. Reopening the goal undoes its warning. Older plans without finish times cannot flag earlier completions.

To try it offline, open **Explore a sample planet → Recipe guide for this planet → Try a sample cooking goal**. Count ten Wheat for the Sample Garden Loaf, then tap **Price the remaining harvest**. Four wheat go into the loaf. Selling the remaining six at Sample Garden would earn 126 Dough at the sample reading time.

Open **Recipe guide for this planet → Discover a dish** to look for a new recipe before counting the bag. Set an optional Chef Level and cookware. The phone matches English recipe names against this planet’s Dishes notes, leaves out reported discoveries and puts wanted dishes first among matching results. Incomplete conditions stay visible after confirmed matches. Unrecorded dishes may already be known in game. When several recipes share a name, check the recipe ID instead of treating a note as proof for all of them.

Expand a dish to add it to wanted, mark it discovered or open its ingredients and save a cooking goal. Marking a dish keeps the existing clue. **Return … to wanted** corrects the latest discovery. The sample planet uses two offline dishes. On a real planet only the public table and index are needed for the list. The local MCP operation `plan_dish_discoveries` accepts optional `chef_level`, `cookware` and `offset` and returns up to eight ideas. Pass a returned slug to `lookup_cooking_recipe` for details.

Both **Discover a dish** and the public menu under **What can I make?** offer an **Ingredient** filter. Try Wheat or Egg. The phone searches Miracle Parade’s public ingredient list locally. A cooking link or exact ingredient label suggests a dish to check. A label can describe a group such as fruit. The bag comparison puts recipes that explicitly list the selected item first on each page. Another ingredient can still cover the same slot. The assistant can pass an English name or exact forage ID in `ingredient` to `plan_dish_discoveries` or to `find_dishes_from_my_bag` with `browse` enabled.

On a planet, choose **Recipe guide for this planet → What can I make?** to try each saved dish against the same bag offline, including dishes from completed goals. With three Wheat counted in **Try two recipes together**, the crackers fit and the loaf is one short. Tap a dish to review the dated counts or update a stack.

For new ideas, **Check the menu** compares five public dishes at a time. Enter an optional Chef Level and choose cookware. Missing requirements stay unconfirmed. The phone requests Miracle Parade’s cooking table, recipe index, the selected page of recipe details and applicable crop grades. Bag quantities stay on the phone. The native `find_dishes_from_my_bag` tool uses saved recipes by default. For the public menu set `browse` to true and optionally pass `chef_level`, `cookware` and the previous page’s next `offset`.

For a saved gift visit on a planet, open the goal and choose **Check this gift in my bag**. Count the exact item, including zero if you have none. From a recipe, expand **Pack gifts too** to set aside one for each selected Neighbor. A gift and a recipe can share a counted stack even when the catalogue labels differ. The app prices only what remains after both fit. In **First move**, a leading gift or recipe opens the packing list with the other gifts and recipes that fit this visit. Finishing a goal never deducts inventory. Update your counts after playing.

The local assistant can pass open gift goal IDs as `gift_goals` on a saved recipe lookup. To record or forget a gift count with `change_crop_bag`, supply its catalogue item ID and use the saved gift goal ID in `recipe_goal_id`. A crop or forage gift saved without the grade table may need to be saved again online before you can enter its count.

For several recipes, open **Make other recipes too** on a planet’s ingredient screen. Enter a craft count beside each additional open goal you want to include. Even if you start with another activity, **Check ingredients for this visit** starts with one craft for each recipe that fits the plan. Clear a field to drop it from this comparison. Look beside the first recipe or gift in **First move**, or under **Pack for this visit** on the planet. The phone shares stacks across the selected goals and shows what each recipe needs before pricing any surplus. Your counts stay in the bag. The selection clears when you leave.

Choose **Try two recipes together** in the sample guide and count ten Wheat. Add one batch of Sample Wheat Crackers to the loaf. Together they use seven Wheat, leaving three worth 63 Dough at the sample reading time. In local chat, ask “Can I make the loaf and crackers together and sell what’s left?” The tool `lookup_cooking_recipe` takes an additional `also_make` list of saved goal IDs and craft counts for the same planet.

Tap **Use largest counted batch (2)** to plan two loaves from those same ten wheat. Pricing the remaining two wheat now gives 42 Dough. The calculation works offline for saved cooking and crafting goals, shares stacks across eligible slots, and keeps your original count. You can also ask on-device chat how many crafts the saved bag covers.

Open an ingredient or crafting material and choose **Read a bag screenshot**. Check that the selected line belongs to that item, correct the amount and capture time, then choose **Use this count** and **Save**. Your packing list shows the source and date. An exact market-grade match also updates the crop bag. An older image leaves newer counts alone. In the sample recipe, confirming the screenshot’s twelve wheat raises the largest batch to three loaves.

When one image covers several ingredients or gifts, open **Review counts from one screenshot** on the packing list. Check the capture time, choose a recognized line or enter a quantity for each visible stack, then use **Save counts**. Blank fields leave saved counts alone. Zero records an empty stack. A conflict with a newer count stops the whole save. Clear that row to save just the others, or correct the capture time.

### Connect a planet or import readings

**Import progress readings** reads the Planet Card and Chronicle observations from a `petit-data export-readings` JSON file through Files.

On the sample planet, open the oldest **Synthetic Planet Card**. Compare it with the latest reading to see the warning about mixed sources. Go back and choose **Compare with latest from Synthetic Planet Card**. Dishes rose from six to seven. Expand **Unfinished collections with the same count** to see Plants at three of eight on both cards.

To try reading directly, choose **Open HoYoLAB Planet Card**, sign in on the provider page and open the planet you want to keep. Choose **Review this card**, check the UID, region and progress, then choose **Save to this device**. The saved card is available offline. It records the planet you chose to view. Account ownership and other roles are still unverified. If the provider declines the read, check the sign-in and use **Reopen card**. The first-party data read has worked in a signed-in desktop browser. Physical iPhone sign-in and live reads still need verification.

### Switch accounts or remove local data

**Switching accounts on the same phone?** Clear the website sign-ins. When **Website data cleared** appears, tap **Review home crop bids** before saving a new shop display. Starmigo supplies no planet ID. Keeping both accounts’ displays in one history can make the journal compare prices and stock across accounts. Anyone using the app on this device can still open saved readings after sign-out.

| What you want to do | Where to go | What changes |
| --- | --- | --- |
| Sign in again | **Connection → Clear game website sign-ins → Clear sign-in** | Clears the app’s website data for both HoYoLAB and Starmigo. Saved readings, plans and shop history stay. |
| Forget a previous account’s shop history | **Home crop bids → Clear shop history → Forget all displays and buyer listings** | Removes the displays, shelves and buyer list and cancels the shop reminder. Price targets and bag counts stay. |
| Remove one saved planet | **Connection → Manage saved data → Planet Cards** or **Imported planets** | Check the source, UID, server and counts before choosing **Delete this planet**. It removes the readings, rosters and plan for that planet in that journal. A copy under the other source stays. |
| Reset the device plan | **Connection → Manage saved data → My device plan → Clear device plan** | Clears device goals, the device checklist, preferences and price watches. Planet plans, shop history and reminders stay. |

These controls leave exported files in Files. If you shared or copied a file elsewhere, manage those copies separately. To keep a planet before deleting it, [export both its plan and its readings](#move-a-planet-or-play-plan). There is no undo. If only the plan was cleared, the app tells you and you can review the remaining readings again.

### Move a planet or play plan

To move a saved plan to another installation, open **My play plan → Transfer play plan** for device goals, or **Plan this planet visit → Transfer play plan** on the planet you want to move. Choose **Export this plan to Files** and a private location accessible from the other installation. The JSON file contains that plan’s goals (including completed ones), recipe and gift details, bag counts, visits, time budget and collection focus. A planet plan also includes its UID and server.

For a planet, **Save both files in Planet Journal** saves a copy of the readings and the play plan in **Files → On My iPhone → Planet Journal**. The two JSON files share a timestamp. Check that the app shows both names. If only the readings could be written, keep that file and export the plan separately. These files contain your planet ID and personal progress. Keep them private and move both to the new device before removing the old app.

To choose another location for the readings, use **Export this planet’s readings to Files** on the same screen. This second file holds the selected planet’s saved dates, sources, progress counters and observed resident rosters. You can keep these exports in **On My iPhone → Planet Journal** and share them from Files, or save them to another private location. On the new installation, choose **Import progress readings** from the journal home screen. In Files, use **Browse** to open the folder where you saved or received the readings file. Select it to add the planet under **Imported planets**.

Open the matching planet’s plan or **My play plan** for device goals. Choose **Import a plan from Files**, select the play-plan file, review the two summaries and tap **Restore this plan** to replace the selected plan. The file includes any saved checklist and checkmarks. Restoring a file without one clears the current checklist. Export the current version first if you want to keep both. Other planets keep their own plans. Market observations and website sign-ins live separately.

When exporting separately, check the destination before saving each file. Files can reopen **On My iPhone** even if you saved the first file in **Planet Journal**. Open the same private folder for both files so you can find them together.

If you copy an export into the **Planet Journal** folder in Files, its name appears directly in the app when you import. Tap the readings file on the home screen and the plan file in the corresponding play plan. Use **Browse other locations…** to pick a file from iCloud or another provider.

From `products/ios`, run `swift test` with Swift 6.1 or later. The macOS workflow also runs the app on an iPhone simulator. The shared sample lives in `Tests/PlanetCoreTests/Fixtures/progress.json`.

### Compare prices and plan a sale

Open **Home crop bids → Explore a sample shop** and enter eight units. The sample wheat bid gives 136 Dough, and the sample pear has an unknown price. The preview leaves your personal shop empty.

For your own prices, open **Home crop bids → Open Starmigo shop** and sign in on the official global event page. To compare destinations, turn on **Include crop board and listed buyer codes**, then tap **Review crop bids**. Check the bids and price period. **Buyer listings to save** shows every retained code, item ID and bid, even when a price is missing or disagrees with another listing. Choose **Save this display** and reopen **Listed buyer codes** to see those rows offline. Enter your crop quantity in **Home crop bids** to see proceeds and gains. Saving replaces the previous shop and buyer list. Closing the preview keeps your previous reading available offline.

You can also open a readings export from Files. The app takes its newest readable crop display. Both routes keep item IDs, labels, unit bids, observation time and price-period end. Open **My play plan → Chat about this plan** and ask “What would eight of my wheat have sold for?” to use that reading. Starmigo supplies no planet ID for a shop display.

Choose **Home crop bids → Home price history** to compare one grade across saved home displays, including earlier observations in the file. The sample shop shows wheat at 13 and then 17 Dough per unit. **Across saved displays** counts confirmed quotes, shows the observed range and compares earlier bids with the newest one. The period comparison counts repeated checks of the same bid window once. It uses only consistently priced windows with a known end after each included observation. Personal chat uses just the page of bids it returns. Use **Watch this grade** to open the target editor with the grade selected when it is on the current display. A gap or conflicting quote breaks the comparison. The selected display still drives sale estimates and price watches, even when you deliberately open an older file. In personal chat, ask “How has my wheat price changed?” and choose an item ID if more than one grade matches.

Open **Home crop bids → Seeds and goods** to check what changed. In the sample shop, Rice Seeds appeared and the Blue Cup disappeared. Expand **Latest listings** to check all items shown. You can also ask **Which seeds and goods changed?** in your personal plan. Each shelf uses its two most recent dates, even if you open an older crop reading. A missing shelf leaves the earlier reading in place. An empty list means the shop showed no items. The displays tell you which items were listed, without prices or quantities.

Before saving a live display, expand the seeds or goods section to review what the app will keep. Only the selected display keeps buyer listings. Use **Clear shop history** to keep just the selected crop display and shelves from that exact time, or forget all displays before switching accounts. Forgetting them all cancels the device shop reminder. Price targets, bag counts, existing answers and original files are separate.

If your own shop reading includes a future price deadline, choose **Remind me before bids expire** and select how early to be reminded. The first reminder asks for iOS notification permission. Reopen **Home crop bids** to see, change or cancel it. Choosing a new reminder replaces the previous one. The notification uses the deadline saved in your reading and works offline.

Open **Home crop bids → Price watches** to choose an exact crop grade and the minimum Dough per unit. As you type, check how often the home bid reached that price and when you last saw it. The preview leaves your watches unchanged. Personal chat can try the same threshold with `minimum_unit_bid` in `get_crop_price_history` for the page it returns.

Try 20 for wheat in the sample shop. Neither of the two home prices reached 20. Tap **Watch this price** and you’ll see Sample Garden’s bid of 21, because a watch also checks listed buyers. Sample targets stay separate. Personal targets travel with the device plan and appear on **What should I do first? → My device plan** when a confirmed price meets them. The shop has no planet ID. Personal chat can check, change and remove these targets too.

When a matching bid’s price period ends within your visit, the device plan and local assistant suggest checking it before your goals. A match also comes first when no goal fits. Try changing the visit length to compare the order. The watch leaves your goals and remaining minutes untouched. Check the bid in game before traveling.

Each check uses the saved home display and any paired buyer board within its recorded period. Open a new reading to check newer bids. A watch does not start background polling or schedule a notification.

In the sample, Sample Garden offered 168 Dough for the same eight wheat, a gain of 32. Under **On the board only**, Sample Hill offered 96 Dough for eight turnips. The home display had no turnip bid, so the gain for that trip is unknown. The sample shows the decision at its recorded time. For your own comparison, open the shop and the crop board in one collector visit, export the readings and choose that file. **Home crop bids** and personal chat can use the listed buyer codes on your device. On a suggested trip, tap **Copy Star Code** to put that buyer’s visit code on your clipboard for the game. This also works for a mixed harvest, bag surplus or surplus after cooking. Check the bid and availability before traveling. An expired price period requires a new reading for a travel suggestion.

Open **Compare my harvest** and enter two wheat and eight turnips. A wide iPad window shows quantities and the comparison side by side. Narrow windows and accessibility text sizes use one scrolling list. The sample recommends selling the wheat at home for 34 Dough and taking the turnips to Sample Hill for 96, for a total of 130. Add a pear and the same 130 becomes a known subtotal because the pear has no confirmed bid. The comparison prefers a plan that prices every stack, uses at most one buyer visit, and keeps a crop at home when the bids tie. Enter **Dough to raise** to sell only enough units to meet a target. With the same two wheat and eight turnips, a target of 40 needs only the two wheat at Sample Garden. A target of 50 uses both wheat at home and two turnips at Sample Hill for 58. The planner minimizes units sold using confirmed bids, favors home on ties and shows any remaining shortfall. Clear the field to compare the whole harvest. The local MCP accepts `target_dough` with `harvest` in `get_home_crop_bids`.

Choose **Ask about this harvest** to carry the quantities, grade IDs and optional target into on-device chat. Edit the question before tapping **Send**. To get an answer without sending anything, tap **Ask the journal** and **Compare original harvest**. This checks the original quantities against the saved shop, even if you changed the draft. The sample uses a practice plan. Your own shop uses **My play plan**. The comparison works even when Apple Intelligence is unavailable.

On a selected planet, open **Crop bag → Record a crop count**. Choose a grade from the shop, enter an exact market item ID, or use **Find a crop by name** to search English harvest grades. The picker downloads the public Miracle Parade table. Search terms and counts stay on the device. Select the grade you saw in the game and enter the units you counted. Tap a saved count to update or forget it. A count of zero records that the bag was empty for that grade. **Compare bag at home shop** uses your selected planet’s counts with this device’s saved prices. **Pack for this visit** sets aside one craft or gift for each recipe or gift under **Next up**. It starts on when those goals are present. The estimate flags open packing goals outside the visit and waits for missing counts if the selected goals cannot be covered. Enter a minimum total to keep for each grade. If the visit needs five pears and you enter three, five stay in the bag. Open **Keep ingredients or gifts for later** to select additional open recipe or gift goals for this estimate. They share the same bag and leave the visit schedule unchanged. Switch off **Pack for this visit** to choose individual goals instead. **First move → Compare this visit’s surplus** carries over the minutes you entered. The local `plan_bag_sale` tool accepts the same one-time `available_minutes`. Give `reserve_goal_ids` to protect one craft or gift per named goal, including goals you skipped. A goal already in the visit is packed once. With `reserve_visit: false`, only the named goals and your manual minimums count. The estimate leaves your counts unchanged. In the sample planet, record ten wheat and keep four to price the six surplus wheat at 126 Dough. Enter **40** under **Dough to raise**. The planner suggests selling two of the six for 42 Dough. The local `plan_bag_sale` tool takes the same positive `target_dough` after packing and reserves. Clear the field to compare all six again. Sample counts stay in the sample session.

For a device build, manually run **Build unsigned iPhone app** on the desired revision. Its `planet-journal-unsigned` artifact contains `PlanetJournal-unsigned.ipa`, a Release build for `iphoneos` with bundle ID `com.wolfsblvt.petitplanet.journal`. The workflow summary gives the IPA’s SHA-256. A distribution operator can verify that digest and sign the build for authorized devices.

### Ask the journal

Open a saved or sample planet and choose **Ask about this planet**. Choose **What’s in my latest planet reading?** to see its date, source and recorded counts, including planet level when available. You can also ask for a collection recommendation or compare two visits. These questions work offline and use only the planet you opened.

To count from a bag image, choose **Read a bag screenshot** in the crop editor and pick one photo. In the sample planet, **Try the sample bag screenshot** opens a practice image with twelve wheat. Compare the preview with the recognized stack sizes, tap the matching line or type the visible quantity, and set the time you took the screenshot. **Use this count** returns to the editor. Verify the crop grade and tap **Save**. The journal stores your confirmed quantity and capture time. The photo and its recognized lines stay out of the journal and the assistant. An older image preserves a more recent count.

To copy a name instead, open **My collection notes → Add entry → Read a name from a screenshot**. Choose a line from the image. A stack like “Wheat ×12” suggests “Wheat”. Check the spelling and choose the category and status before saving. New drafts start as **Wanted**. A screenshot cannot establish a discovery or change official totals. Cancel to leave the journal untouched.

With Xcode 26 or later, **Chat on this device** can open an Apple Foundation Models session on a compatible iPhone with Apple Intelligence enabled and its model ready. Ask about the current planet and follow up within the same conversation. The model can call the local journal operations. The conversation lasts while that chat is open.

If Apple reports that the conversation filled the model’s context, read the journal results above the message before repeating any changes. **Send as new question** starts fresh with the same provider and journal access. Earlier messages stay visible on screen. Restate any details you need in the new question. The app does not automatically retry the interrupted request.

On iOS 27 with an Xcode 27 build, open **Private Cloud Compute** in Planet chat to check Apple cloud availability and read what the model receives. **Start cloud chat** opens a separate conversation. The on-device conversation stays local. Apple receives the cloud conversation, instructions and results from the tools it calls.

The initial choice offers public guides and information you type. Enable **Include this journal** before starting to use your saved records and make changes through chat. Those results can include your planet ID, buyer codes, inventory and notes. Return to Planet chat to continue on device. Starting a new cloud conversation lets you make a new choice.

The simulator can exercise the choice and disclosure. A cloud answer needs a compatible device, available quota and an eligible build. Check [Apple’s access requirements](https://developer.apple.com/private-cloud-compute/) before distribution. The project does not configure a signing entitlement or purchase additional quota. A denied or interrupted request stays with the selected provider.

In a new on-device chat, tap **Plan my next move offline** for an immediate recommendation. When you arrive from a visit or harvest, **Check this visit offline** or **Compare this harvest offline** uses the original choices and leaves your draft unsent. Choose **Ask the journal** in the toolbar for the full list of direct answers, even when Apple Intelligence is unavailable. These questions work offline. Try a different visit length or collection focus without changing your defaults. When the offline visit suggests a known Omnidex category, open the matching guide or notes directly below the answer. To compare planet readings or resident lists from a particular visit, turn on **Compare from a date** and select a local time. On the device plan, enter a quantity to price at each recorded home bid.

From **What should I do next?**, choose **Open this play plan**. Add a five-minute goal and go back. A twelve-minute visit now has seven minutes left if that’s your only goal. The direct answer reads your edits and keeps the visit length you entered. Answers about crop counts and Neighbor rounds also link to those records on the current planet. Try **How is my Omnidex coming along?** and then **Find my next reward** on the sample planet. The milestones use the bundled sample table.

In chat, the links follow the tools that ran. For example, a bag sale opens the same planet’s bag for review, and a dish comparison links to **What can I make?**. Home bids and price targets link to the device’s **Home crop bids** from the personal plan only. Guide links open the corresponding guide without entering a search or saving a goal. Earlier messages keep the readings from that turn.

### Plan the first move on your phone

Open **What should I do first?** on the journal home screen for a recommendation that works offline. After you save a Planet Card or import readings for one planet, the shortcut shows its UID, region and source. Tap it to start with that planet’s plan. With just one saved planet, the shortcut still names and opens it after a restart. With several, it starts on the device plan after a restart or a multi-planet import. Reviewing saved data keeps your selection. Deleting a planet removes it from the choices. The **Plan** menu lets you choose any saved planet or your device plan. Enter the minutes you have today to try a shorter or longer visit. Leaving the field empty uses your saved budget. A planet with a dated Omnidex reading can suggest which category to visit.

Choose **Add goal** on the first-move screen to start a plan. With a time budget, tap **Estimate** beside an untimed goal, or **Edit** beside a goal that does not fit. Saving recalculates this visit using the same time limit. **Edit this plan** also gives access to the selected planet’s readings export through **Transfer play plan**.

Finish the first goal directly from its recommendation. With a time budget, the button shows how much time will remain after subtracting that goal’s estimate. Adjust **Minutes for this visit** if it took longer or less time. Your usual budget stays the same. **Undo finish** reopens the most recent goal and restores the previous visit time unless you’ve changed it. You can also reopen completed goals from the play plan.

Open **Edit this plan** or **My play plan** to save goals with priorities from 1 to 5 and optional time estimates, then set **Time available**. Higher-priority goals get the first chance to fit. At the same priority, shorter estimates go first. A 10-minute goal in a 15-minute session leaves five minutes free. The plan shows goals that exceed the remaining time or need an estimate. Tap a goal to edit, finish, reopen or delete it. Your goals and saved budget survive restarting the app.

For goals specific to a saved planet, open it and choose **Plan this planet visit**. **What should I do next?** uses those goals and can suggest a separate collection visit from a dated reading. In on-device chat, asking “What fits in ten minutes?” can use a one-visit budget while keeping the saved one. **Chat about this plan** on the home plan uses the device goals. Sample-planet edits last for that sample visit.

Use **Note for this goal** to remember where to start or what to bring. For example, “Water my seedlings” can carry “Start by the pond.” The first-move view and assistant include your note when they suggest that goal. You can also ask the assistant to set or clear the note. Finishing and reopening the goal preserves it.

With two or more open goals, tap **Choose a first goal** to put one ahead of your usual priorities for this visit. The phone compares both orders using the same skips and time estimates. It shows which goals move in or out and how many free minutes you gain or lose. A goal that needs an estimate, takes too long or is skipped stays out of automatic packing. **Use usual goal order** restores the original order. Both **Check original visit** and **Check surplus for this visit** follow your choice. The local tools `plan_play_session` and `plan_bag_sale` accept an open `first_goal_id` from `list_play_goals`.

On **What should I do first?**, choose **Skip goal for now** to try another activity. This frees its time for other goals. **Compare this visit’s surplus** leaves out the skipped goal’s ingredients or gifts unless you select it under **Keep ingredients or gifts for later**. Tap **Bring back** to include it again. Closing the first-move screen or switching plans clears these choices. In chat, ask to skip the goal for this visit when planning or comparing surplus. The two local operations accept the same open goal IDs in `skip_goal_ids`.

If a longer visit would change your first scheduled goal, **Try … minutes** offers the shortest budget that would do it. This keeps the goals you skipped and any temporary estimates. For example, a ten-minute goal that won’t fit in four minutes can be tried with six more minutes. The usual budget stays saved. The local assistant reports the extra minutes and the new total in `plan_play_session`.

Choose **Keep all goals** to fit one extra goal without losing any already scheduled. For example, if you have five minutes of watering planned and want to visit your Neighbors for twenty minutes, try twenty-five minutes. A twenty-minute visit could drop watering.

Choose **Try a different time** beside a goal to test a duration for this visit. A temporary estimate changes the suggested order, the time left after finishing and which ingredients or gifts to set aside. Tap **This visit only** and **Use saved time** to restore the usual duration. Both `plan_play_session` and `plan_bag_sale` accept `visit_estimates`, a map from open goal IDs to whole minutes (1–1440). Supply the same estimates with each request. A skip takes precedence over an estimate.

Tap **Ask about this visit** to open an unsent question with your time, skipped goals and temporary estimates. For a direct answer without a model, choose **Ask the journal → Check original visit**. On a planet with a saved shop, **Check surplus for this visit** uses those same choices for packing. Both questions use the original goal IDs and the latest journal. Edits to the chat draft stay separate. If you finish or delete a goal while chatting, return to **First move** to open the revised visit.

When on-device chat is available, try “Remember to check the market. That takes eight minutes,” then “I finished checking the market.” The local tools can list goals, save estimates and mark goals complete or open again. Check **My play plan** or the selected planet’s plan to see the saved change. A repeated request for the same goal keeps its existing record.

Open a saved planet to see a collection activity when a dated reading includes both counts for an unfinished Omnidex category. The journal suggests the one with the fewest discoveries left and shows the source date. In the sample, Dishes has seven of eight discoveries. Open the in-game Omnidex to inspect individual entries.

Choose **View Omnidex progress** to see unfinished categories, completed ones and counts that need checking. **Closest to finishing** ranks by how many discoveries remain. **Least explored** ranks by the fraction already collected. Your choice is saved for this planet and also changes its next-visit recommendation. In chat, you can ask for the other focus for one visit. A newer reading containing only profile information leaves the dated category reading available.

When a planet or **First move** suggests Dishes, tap **Discover a dish** to compare ideas with that planet’s journal. For Creatures, tap **Plan a creature outing**. Other recognized categories open **My notes** for that category. Adding an entry there selects the category for you. You’ll find the same shortcuts beside unfinished categories in **View Omnidex progress**. In **Ask about this planet**, try **Which collection should I visit?** or **What should I do next?** Planet chat can also show the shortcut when it uses one of those journal tools. The link follows the focus used in that answer, including a one-visit choice. A count of seven out of eight tells you how close you are. Only your own records identify the dishes you’ve tried.

On **First move**, a different suggestion appears only when the two approaches lead to different categories. Tap **Try least explored** or **Try closest to finishing** to compare them without changing your preference. **Ask about this visit** carries your choice into the draft and **Check original visit**. Tap **Use usual focus** to switch back.

Choose **Find my next reward** to compare known counts with the English Miracle Parade milestones. The phone matches Dishes, Furniture and Clothing directly. Enter individual counts for Fish, Insects, Shore-Dwellers, Crops or Flowers when you know them. Leave a field blank for unknown. If several rewards are equally close, choose one to save as a goal. Only the goal and its note persist from this screen. The next Archivist rank uses the latest dated score separately.

Choose **My collection notes** from a planet’s play plan or Omnidex progress. Add a name and category, mark it **Wanted** and keep a clue about where to look. Mark it **Discovered** after finding it. You can reopen or remove an entry. The list travels with that planet’s plan. Restoring a plan replaces its notes, including when a file contains none.

The planet overview and **First move** show a wanted entry from the recommended category when possible, then fall back to your most recent other request. Choose **Mark … discovered** to record a find and see the next suggestion. **Return … to wanted** records a correction to the most recent find on this screen. Both keep your clue and leave the dated Omnidex totals unchanged.

**Filter by report date** starts at midnight on this device. Choose a different date and time to see entries reported strictly after it, or use **Show all dates**. The filter also works in **Ask the journal → What am I looking for?**. The local MCP collection list accepts a timestamp with a time zone, a category and a state. It includes your clues. Editing a clue changes the report date, so the list alone cannot establish when you first found an item.

Try “I want to find Blue fin in Creatures. Remember to check by the pond.” Later, say “I discovered Blue fin in Creatures.” The assistant can use **What am I looking for?** to check personal records. First-move suggestions favor a wanted entry in the current focus category, then the most recently updated want. These reports never fill gaps in the official totals or count as completed goals.

Choose **My collection notes → Plan a creature outing** to search English names and add a creature. Possible islets with more wanted creatures appear first. Choose the season, weather and hour you see in the game. **Location** can narrow the outing to Hexia, Tafa or the Starsea islets. **Any** ranks islets and shows each creature’s clues across locations. A mainland catch window cannot qualify an islet stop. Missing conditions and exact transition hours stay uncertain. Confirm unlocks and sightings in game.

Under **Your targets**, tap **Caught** beside a name to mark it discovered and recalculate the stops. **Undo catch** puts it back on the route. Both keep your clue and leave official counts alone.

On the sample planet, search for **Blue fin** and **Gold beetle**. Sample Bend lists both on a rainy summer night. At noon only the beetle remains possible on that islet. **Later on the islets** suggests checking for the fish at 19:00 if those conditions hold. Choose dry weather and that suggestion disappears. On Hexia at 22:00, check again at 7:00 the next morning for Blue fin. The calculation uses your reported hour, independent of the phone’s time zone.

For a real outing the app reads the public [creatures](https://api.miracleparade.com/v1/critter?langs=eng) and [islets](https://api.miracleparade.com/v1/islet?langs=eng) from Miracle Parade. Your names, notes and filters stay on the phone for matching. The local assistant can call `plan_creature_outing` on a planet with an optional `biome` of `planetoid.hexia`, `planetoid.tafa` or `planetoid.starsea`.

Before connecting a planet, open **Omnidex rewards** from the journal home screen or give the counts to chat in **My play plan**. This uses only the counts you enter and saves goals to the device plan. Open a particular planet to include its dated readings.

On the sample planet, enter 0 for Fish to see two equally close sample rewards. In local chat, ask which reward is closest and give any known subgroup counts. The local tool is `plan_omnidex_rewards`. It requests the public table and keeps the selected planet and counts on the phone.
