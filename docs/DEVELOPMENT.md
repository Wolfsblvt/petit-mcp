# Running the companion

## Meaning

Start with [a first visit in the iPhone simulator](planet-journal/README.md#try-a-first-visit-offline), [a local play plan](#your-first-play-plan) or [the portable Windows build](#portable-windows-build). Dear Little Planet runs independently on the phone. For a local MCP installation, the stdio client and server run under the same player account.

## Start a server

Install [uv](https://docs.astral.sh/uv/) and Python 3.12 or newer. From the repository root run `uv sync --locked`. Use `uv run petit-mcp` to start the MCP stdio server. It waits for a client on standard input. Point your MCP client at the absolute checkout directory using the example in the README.

For a practice connection, have your client run `uv run --locked petit-mcp --sample`. The client should show **Petit Planet (sample)** on initialization. Ask “What changed since yesterday?” or “Who pays at least 20 for Wheat? Give me a backup too.” The sample has a new Neighbor named Dawn and two fictional buyers offering 22 and 20. The account refresh tool is absent. Edits last for one server process, so a client that starts a new process for every question will reset your practice journal between questions. Restart without `--sample` to return to your own data.

Run `uv run --locked --extra community python -m unittest discover -s tests` for the offline suite, including a real MCP client session. The community extra supplies the PostgreSQL driver. Tests that need a live PostgreSQL database skip when one isn’t configured. Run `uv build` to create the wheel and source distribution. For the optional browser connector test, install the browser extra and Microsoft Edge, then run `uv run --extra browser python tests/test_connector.py`. That test uses a dedicated temporary profile and synthetic shop response.

Run `node --test products/chrome/collector.test.mjs products/ios/Tests/Browser/planet-card.test.mjs` with Node.js 24 to exercise the Chrome extension and shared Card reader with synthetic browser responses. The Linux CI suite runs this command alongside the Python checks; it does not open a user's browser or contact HoYoLAB.

## Recall a picture in a fresh conversation

The single-player Python server has a journal for selected text and original PNG or JPEG files. A journal page is available to assistants connected to that installation. Use a private directory and a trusted client. An original can include location metadata, player names or a UID. Crop or redact a copy before saving if needed. The phone and community workspace have separate storage.

Try a personal page from a checkout. Choose the same private state directory your MCP uses. Omit the photo for a text-only entry, or omit the words for a picture. To keep it on one planet, supply both `--uid` and `--server`.

```sh
uv run python -m petit_mcp.pages --state-dir PATH --image bench.png --title "River bench" --text "I moved it to face the sunset."
```

In a new conversation ask “Why did I move the bench? Open the original picture.” Search with `search_journal_pages`, then use the returned `entry_id` and the same planet in `open_journal_picture`. Search returns numbered picture references alongside the words. Open a specific reference with `picture_number`, which defaults to 1. Opening returns the original image as MCP image content. A text-only client may be unable to show it. Search for words such as `bench sunset`. The words can appear in separate fields on the same page. Omit the query to browse newest first. Set `oldest_first: true` for “When did I first write about the old bridge?” The answer counts every match in `matching_pages`. The `voice` filter accepts `all`, `player` and `agent`.

For “Find the pictures from Sunday,” use `pictures_only: true` and give the start of Sunday as `since` and the start of Monday as `before`. Use the player’s UTC offset at each boundary, for example `2026-03-29T00:00:00+01:00` and `2026-03-30T00:00:00+02:00` in Berlin. Both MCP servers use the event time when given, otherwise the save time. The end is exclusive. Filters apply before pagination. Searching page words does not read text inside a picture.

Add `--private` when saving to keep a page out of assistant recall from the start. The kept-page card can withdraw recall after a save. Only the local command can turn recall back on. Use the same state directory and planet for each operation.

```sh
uv run python -m petit_mcp.pages --state-dir PATH --browse
uv run python -m petit_mcp.pages --state-dir PATH --entry-id UUID --set-recall off
uv run python -m petit_mcp.pages --state-dir PATH --entry-id UUID --copy-picture copy.png
```

Browse shows 20 pages at a time, including private ones. Continue with `--offset 20`. Replace `off` with `on` to allow future recall. Use `--delete` with the ID to permanently remove a page. An excluded page remains in personal backups. The setting controls access through these MCP tools. Anyone with filesystem access to the journal can still read it. Start a fresh conversation after excluding a page because a client may remember previous answers.

Ask the assistant to “remember this” for a direct save. The `remember_journal_page` tool accepts exact player words and a separate agent note. Clients with the original PNG or JPEG bytes can pass one base64 image with `image_base64` or up to 32 originals in order with `pictures_base64`, totaling up to 20 MiB. The receipt lists every saved original by number and digest. An identical retry with the same UUID returns the existing page. A different order requires a new page ID. To capture a group from local Files, repeat `--image` in order. Use `--picture-number` when copying an original back to Files.

Use `correct_journal_page` to replace the current correction while retaining the original words. Use `forget_journal_page` to remove that page and its image from the active journal. This cannot recall copies already sent to clients or saved in backups. A full `petit-data export` includes pictures and corrections (first supported in `petit-player-v16`). Version 30 and later keep several originals in order. Restore into a fresh directory. Readings-only exports exclude the pages.

The kept-page MCP App checks the saved text and correction through `search_journal_pages`, then retrieves the original through `open_journal_picture` with the same scope, entry ID and save time. It displays the MCP image block directly when the host supports it. An old card whose page is no longer available has no live page actions. **Keep just for me** calls `keep_journal_page_private` for that saved instance. The stored page, both voices and original remain in the journal, while search, picture open, correction, forget and save replay through MCP cannot recover its contents. A replay returns a content-free `private` receipt. Undo is no longer available for a withheld page. App-only tool visibility is a presentation hint. The server enforces the recall flag independently. Earlier conversations and already disclosed copies may remain with the client or provider.

Undo calls `undo_journal_save` with the newly saved page's `undo_id`, `recorded_at` and original journal scope. Undo removes the page and original picture and retains only its scoped UUID to prevent subsequent retries from recreating it. These retries return `taken_back`. A new explicit keep request uses a fresh page UUID and requires the original picture again if the player wants it included. A changed, removed or copied page cannot be taken back with an earlier receipt. The explicit `forget_journal_page` operation remains available for recallable pages when the player asks to remove a page. Full private backups containing take-back decisions use `petit-player-v22`; a deliberate restore of an earlier archive can still restore its earlier contents.

### Keep several moments from the desktop album

Select individual screenshot files, or an album folder containing the pictures you want to keep. The local command imports its immediate PNG and JPEG files, each as its own page. It keeps the original bytes and skips pictures already saved in the same journal. An unreadable file is reported beside the successful saves. Retrying the selection preserves existing pages and their visibility.

```sh
uv run python -m petit_mcp.pages --state-dir PATH --moments "PhotoAlbum" --use-album-dates
```

Use `--use-album-dates` only after checking that the game's numeric filenames give the dates you expect. Other filenames leave the capture time unknown. Omit the flag if you want to add dates later, or give `--happened-at` with an offset when all selected pictures share the same capture time. Include `--uid` and `--server` to choose a planet, or omit both for your personal journal. Add `--private` if the entire batch is only for you. Use `--browse` afterwards to find the new page IDs, and ask your connected assistant to recall the saved pages when their visibility allows it.

To take the same selected moments to the phone, add `--phone-packet moments.json` with a new destination filename. The packet contains the saved pages for the selected originals, their individual dates and visibility, and the original pictures. A page already containing several originals is included only when all of those originals are selected. The receipt identifies omitted pages. You can explicitly export a whole page with `--export-page`. If some pictures cannot be read, the receipt reports those files and the packet contains the successful selection. Transfer it privately to Files, then use **Back up or restore pages → Choose a journal backup** in the corresponding phone journal. The file is readable by anyone who has access to it.

### Move a single page to Planet Journal

Run the command below on the machine with your single-player journal. Replace the ID with one from the local browse list and use a new filename. For planet pages, add the same UID and server you used when saving.

`uv run python -m petit_mcp.pages --state-dir PATH --entry-id UUID --export-page bench.petitjournal`

Tap the file to choose a destination journal in the newer phone app. Use a `.json` filename and the journal’s **Choose a journal backup** button in an older build.

The unencrypted file contains only the selected page, both voices, the current correction, its recall setting and the original picture if present. Transfer it privately to Files. In the phone’s matching journal, [preview and add the page](planet-journal/README.md#take-your-pages-to-another-device). An existing copy with a changed correction or privacy setting is skipped. The phone and server copies evolve independently.

## Private player data

### Your first play plan

For a practice visit, run `uv run --locked petit-plan --sample --interactive` or open **Try a Sample Planet.cmd** on Windows. The planner starts with a 15-minute budget, two goals and two sample readings. Type `skip` to try baking instead of watering, `back 1` to bring watering back and `18` to fit both. Use `changes` to spot a new resident, `round` to record a visit, or `prices` followed by `try Wheat 20` to compare two buyers. The codes are fictional.

The sample uses a fresh temporary journal. Closing the session discards your changes. The example above works without signing in or reaching a game service. Commands that request public guides still need internet access. Omit `--sample` to use your own journal.

To try fishing before a higher-priority gardening goal, open **Choose a first goal** in the play card. Pick fishing to preview the change against the plan on screen. Choose **Try this goal first** to replan. The planner compares the new order with your usual priorities, keeping the same skips and time estimates. It names goals that change places, shows the difference in free minutes and reserves ingredients for linked goals that fit. **Use usual goal order** removes the preference. Neither choice edits your journal.

With no time limit, the plan suggests up to three goals. The picker still offers every open goal you haven’t skipped. Picking one outside the top three moves it into the plan and leaves the displaced goal open.

In the interactive terminal, type `first` to preview a different order. The numbered list shows which goals would move in or out and how much free time would change, using this visit’s estimates and skips. Press Enter to keep the current plan or choose a goal by number. Type `first off` to restore the usual order. You can also start a visit with `uv run petit-plan --minutes 15 --first-goal fish` using an ID from `goal list`.

Both Python servers accept an open goal ID as `first_goal_id` on `what_should_i_do_next`. The response’s `first_choice` explains whether that goal was scheduled, skipped, too long, missing an estimate or no longer open. The choice applies to player goals. Urgent checks such as a price target about to expire can still appear above them.

When the choice needs an estimate or exceeds the visit, `first_choice` includes the goal’s note and bookmark if present. Ask how much time the player wants to spend on a step. Keep the same first goal and add those minutes to `visit_estimates` under its ID. In the interactive terminal, type `resume` and enter the minutes. Once the goal fits, its context appears on the move. The saved estimate stays unchanged.

To pick a collection activity, the planner looks for your newest wanted entry in the suggested Omnidex category. If none matches, it shows your latest other wish. Only your reports supply item names. The dated card supplies category counts.

When two approaches suggest different categories, open **More in this plan** if needed and choose **Try least explored** or **Try closest to finishing**. The first uses the lowest share collected and the second uses the fewest discoveries left. In the interactive terminal, use `focus explore`, `focus finish` or `focus off` to restore your usual choice. An assistant can pass `collection_focus` as `least_complete` or `nearest_finish`. These choices apply only to this visit.

From the source checkout, run `uv run --locked petit-plan --interactive --minutes 15` and type `add` to save a goal. A ten-minute goal leaves five minutes for the rest of the visit. The [interactive controls](#portable-windows-build) also work in the terminal.

Ask “How much wheat would I have to sell for three rice seeds?” Both Python servers accept `seed_order` on `what_should_i_do_next`. For example, pass `{"seed_order":{"crops":{"Rice":3},"available_dough":2},"harvest":[{"crop":"Wheat","quantity":5}]}`. On the private server, `"crop":"Wheat","quantity":5` in place of `harvest` gives the same comparison. For recorded surplus, replace `harvest` with `keep_in_bag` and your reserves by item ID. Give the hosted server a shop label. A seed shortfall becomes a sale target. The MCP checks all confirmed bids before trimming the list of trips. It suggests the fewest units across home and at most one buyer, preferring home on a tie. The buyer can differ from the one that pays most for the whole harvest. The play card shows quantities, bids and the remaining budget. Expand **Compare selling all available stacks instead** to see the other route. The two estimates use the same crops. Use **Edit seed quantities or budget** to change several crops and your trip budget together. Over-limit crops appear first. Enter zero Dough to fund the whole order from a sale, or leave the budget blank to use recorded Dough if one planet matches and has a saved balance. Choose **Reprice seeds** to recalculate the same visit and sale. Your saved counts stay the same. Confirm the quoted bids and seed prices before selling. Explicit harvest quantities should already exclude anything you want to keep.

In an assistant, try “I have 15 minutes. My wheat has pests, and I haven’t checked the water yet. What first?” Both MCP servers accept a single `plot` report in `what_should_i_do_next`. A confirmed care problem goes before ordinary goals. An unconfirmed check follows them. The plan leaves your goal estimates intact. In a compatible interactive card, **Check a growing crop** lets you update or remove the report. Switching to another planet clears it. For the full fertilizer and skill reference, ask for `plan_crop_care`.

After you check the plot in game, use **I watered it** or **I cleared the pests** beside the recommendation. If a condition is still unknown, choose the answer that matches what you see. Each button updates just that part of the current report.

Try “It’s raining at 10 pm on my planet. Which of my wanted creatures should I look for first?” Both MCP servers accept `creature_outing` in `what_should_i_do_next`, for example `{"weather":"rain","planet_hour":22}`. Choose one planet. In a compatible play-plan card, **Plan a creature outing** also lets you select the season and location, check the next 25 entries or clear the request. Switching planets clears the conditions.

To check a specific group, add `query` to `creature_outing` or `plan_creature_outing`. For example, `{"query":"bridge","planet_hour":22}` checks the wanted creatures whose journal entries mention the bridge. The journal filters before paging. The catalogue receives public IDs or a directory request without the search text.

The plan shows your own clues beside the suggested catches, including when you preview another hour. An assistant can use `outing_plan.journal_entries` to find the original `entry_id` for a catch you report. If two entries on the same page match the same creature, the plan counts it once and keeps both notes. If the intended entry is unclear, ask which to change before using `set_collection_state`.

For something you can’t name, open **What did I see?** in the play-plan card. Pick a habitat, add any conditions you remember and choose **Give me a hint**. The counts include possibilities with missing details. **Show possible names** reveals up to ten at a time. **Hide names** returns to the clues. Changing a condition clears the result. This public lookup works before you choose a planet. It leaves your wanted list, journal and visit plan alone.

With write access, choose **Keep these clues**, enter a title, then choose **Save as a goal**. This creates a goal across your planets and leaves the current visit unchanged. You can keep your observation even when the directory is offline. The `narrow_creature_sighting` result supplies a `bookmark` such as `hint river small rain 22` for `save_goal`. Use a fresh ID when creating a goal.

Open **Find saved goals** in the play plan or the visit preview in **What changed?**. Search by title, note, recipe slug or bookmark, including a sighting you just saved. Try `bridge 00:00` or `small shadow`. Leave the field blank and choose **Show goals** for the whole journal. **Try first this visit** recalculates the visit with the selected open goal first. If it needs a shorter estimate, enter minutes for this visit only. Finished, skipped and put-away goals stay out of the visit.

You can also ask for a new plan. Both the play plan and the visit preview in **What changed?** can show **Check saved clues** on the suggested goal or the offer to resume it. In a host with tool access, this checks the saved conditions without changing the outing you’re planning. Only the conditions, language and paging options go to the lookup. Names stay hidden until you ask. Ask “What was that shadow by the bridge?” to find an older clue. The assistant can use the `sighting` fields from `list_goals(query="bridge")` directly with `narrow_creature_sighting`, even for a goal you put away. An incomplete command stays readable as a note.

When the card suggests a wanted creature, **Check outing conditions** opens the controls. Enter what you know and press **Check wanted creatures** to check the list for this planet. **Listed here** means the creature appears in the location’s catalogue. Give an hour, season or weather to check a window. Only a matching window can put a catch ahead of ordinary goals. Uncertain stops stay visible beside the controls. The plan leaves goal durations alone and never records a catch. Ask for `plan_creature_outing` for the detailed conditions and alternative stops.

Include the in-game hour to see when to check again. For a night window of 18:00–06:00, a noon visit suggests 19:00 today. The planner skips uncertain boundary hours, holds the other reported conditions fixed and groups the earliest later matches on this page. If an islet fits that window, it names a stop, the catches to look for there and any listed access requirement. Check the weather again before you go. The time refers to your planet’s clock.

When several stops are available, **Compare islets** checks the current page again. The list shows each islet’s access requirement when known and separates catches that fit your report from ones with uncertain conditions. You can hide and reopen the list without another lookup. Comparing stops leaves the visit and the assistant’s context unchanged.

Leave Location on **Any** to see a later Starsea opportunity even when the same creature is available on the mainland now. In an interactive card, tap **Preview** to check that hour for the same planet and page of wanted creatures. The plan and preview include the habitat, shadow size and catch difficulty when listed for the suggested creatures. The preview keeps your season and weather. It leaves the original hour in the plan and sends no change to the assistant’s context.

For a scriptable sequence, use a stable goal ID such as `garden`. Reusing an ID with `goal set` replaces that goal.

```sh
uv run --locked petit-plan goal set garden "Plan my garden" --estimate 10 --priority 5
uv run --locked petit-plan --minutes 15
uv run --locked petit-plan goal finish garden
uv run --locked petit-plan goal list
```

Update just the fields you want with `uv run --locked petit-plan goal edit garden --estimate 5 --note "Start by the pond"`. The first move and the goal list show that note. A finished goal stays finished when you edit it. Use `--reopen` to put it back in the plan, or `--clear-note` and `--clear-estimate` to remove those values. An assistant can make the same changes with `edit_goal`.

To leave a stopping point, use `uv run --locked petit-plan goal edit garden --bookmark "Seat placed. Pick a lamp next time."` The bookmark is separate from the goal’s note, time and priority. Try `uv run --locked petit-plan goal list "lamp"` or type `find lamp` in the interactive planner. Type `bookmark` there to choose an open goal and update its stopping point. To remove it, use `goal edit garden --clear-bookmark`.

When you see **Resume** in the interactive planner, type `resume` to try your latest open bookmark first. If it has no estimate or needs more time than you have, enter the minutes you want to spend on it today. Press Enter at that prompt to cancel. `first off` restores the usual order and `estimate reset` lets you remove a temporary estimate. The saved plan stays intact.

Type `pause corner` in the interactive planner, choose a goal by number and use `unpause corner` to bring it back. You can also use `uv run --locked petit-plan goal edit garden --pause` and `--reopen`. The time and recipe reservations for that goal become available again, so check the updated surplus before selling. Saved recipes, counts and bookmarks stay intact. For just one visit, use `skip` or `skip keep`.

The Python journal shares general goals across your planets. A saved setup belongs to the planet identified in that setup. Your assistant can use `list_goals(query="lamp")` to find words in titles, notes, bookmarks, story entries, recipe slugs and setup requirements, including completed goals. Newest bookmarks come first. The visit planner still follows your chosen order, priorities and time. `edit_goal` accepts a `story_entry` with `kind` set to `attempt` or `guess` and `text` containing the player’s words. See [Export or restore a player](#export-or-restore-a-player) for supported backup versions. Readings-only exports leave goals and saved checklists in the journal.

To keep a pictured setup in the Python journal, use `save_goal` with its `setup` field. Supply `planet` (UID and server), `requirements` (visible names and quantities, plus exact `item_id` choices the player confirmed), and optionally `name`, `captured_at`, and `journal_page_id`. A later `plan_saved_setup_goal(goal_id="garden")` checks the current dated bag for that planet. Changing the setup through `edit_goal` affects the saved checklist without applying any counts. Select the planet when planning a visit with multiple saved planets.

To remember a recipe with a goal, use `uv run --locked petit-plan goal edit picnic --craft "Gingerbread Cookie" 2` after creating the picnic goal. Use the catalogue slug to save offline or an English name for a catalogue lookup. Repeat `--craft` in the same command for more recipes. The new list replaces the old one. Omit the option to keep the list, or use `goal edit picnic --clear-crafts` to remove it. Only slugs and batch counts are saved. The catalogue supplies the ingredients when you check the recipes or plan a sale.

What were those plums for? Open `kitchen` and type `uses Plum` or `uses crop.1` with the exact item ID from your bag. On the play card, enter a name or ID under **Recipes on open goals** and choose **Find uses**. This checks saved batches across your journal, including goals you skipped today. It leaves out finished goals and recipes linked only for this visit. The card moves matching goals to the top. Expand a line with several options to see names and IDs, then choose **Check ingredients** for the whole goal. In the kitchen, use `options 1`, `check 1` or `stops 1` for the first matching goal. The same number beside two dishes means they share a goal. To check several goals at once, choose **Check matching goals together** or type `check matches`. Use `stops matches` to include gathering places. These checks cover the matches shown so far. Load more results before checking if the search offers another page. One ingredient slot can accept several alternatives. Check your packing list before you sell.

To see what’s missing for the picnic, open `kitchen`, type `check saved` and choose the goal. Use `stops saved` to look up gathering places and shop estimates too. Both check that goal alone against your planet’s full recorded bag, even when it doesn’t fit this visit. They leave the bag, reservations and visit unchanged. On the play card, choose **Check ingredients**, then **Find gathering stops** if you need directions. A recipe your assistant linked without saving it appears under **Recipes on open goals** with **This visit only**. Choose **Unlink for this visit** to release just that goal’s batches and reprice the bag. Other reservations stay in place.

In the interactive planner, open `kitchen`, type `link saved` and choose the goal. The planner uses its batches when the goal fits this visit. To keep them even when you skip it, type `reserve`. After adjusting your links, type `remember recipes` to replace one goal’s saved list with its current batches. Use `clear recipes` to forget that goal’s list or `link off` to clear the visit links without changing your saved recipes.

To skip the first goal and protect its ingredients in the same step, use `skip keep` at the main prompt. The planner uses the current visit’s linked batches if you set them, otherwise the goal’s saved recipes. Choose one planet and end any explicit harvest comparison with `harvest off` first. Use `release` in the kitchen to go back to packing only when the goal fits.

If the bag comes up short, the planner can offer numbered changes at the main prompt. For example, `batch 1` might cut breakfast from three pies to two and keep the picnic pie. Read the goal name beside each number before choosing. The planner checks the revised list and prices any surplus for this visit. To go back to the saved quantities, open `kitchen` and use `link saved` again. For extra crafts, use `pack` with the original quantity.

With a saved Starmigo shop and crop board from the same visit, add the stacks you want to sell. For example, `uv run --locked petit-plan --sell Wheat 2 --sell Potato 8` shows which stacks to sell at home, which to take to one listed buyer, and their proceeds in Dough. If several grades share a name, rerun with the item ID shown. A missing bid leaves that crop unpriced and the plan shows the subtotal for the other stacks.

During an interactive visit, enter `harvest Wheat 2, Potato 8` to set or replace the entire list. A replacement keeps your Dough target. Use `harvest off` to clear both before pricing your recorded bag. To switch from a bag sale to explicit stacks, use `sell off` in the kitchen first. That clears this visit’s packing list and target. Neither action changes saved counts.

For one visit, type `stay home` to use only current home bids, or `skip buyer Sample Hill` to leave out that exact Star Code. Repeat with another code if needed. Type `buyers` to consider everyone again. From the command line, use `--home-only` or repeat `--skip-buyer CODE`. These choices apply to harvest estimates, pricing surplus after packing and price watch suggestions. They leave the saved watches and counts unchanged.

If you only need 50 Dough, add `--target-dough 50` to a harvest or recorded bag sale. In an interactive plan, type `raise 50` to change the amount or `raise off` to return to the full harvest. The planner uses the fewest priced units it can, preferring home on a tie. If the target is out of reach, it shows the shortfall.

On the interactive play card, choose **Compare a harvest** or **Edit harvest stacks**. Enter the crops you want to sell and their quantities. Select the market ID if two grades share a name. Set units to zero to leave a stack out. Removing every stack clears the sale and its target. The card sends your changes to the assistant when you choose **Price harvest**. A recorded bag sale uses its own packing controls instead.

Choose **Raise a specific amount** and enter the Dough you want from the sale. **Find smallest sale** keeps this visit’s packing choices. Compare the full sale as an alternative. Both routes use the same stacks. With an assistant, give `what_should_i_do_next` a `target_dough` and your harvest or bag sale options. A seed order calculates its own target from the shortfall.

If a visit wins, open **Stay home** to see how to raise the same amount without a trip. A buyer might pay 18 Dough for two Wheat. At home, two Wheat at 5 and two Corn at 3 would cover a 16 Dough target exactly. The comparison uses the same quantities after packing. If confirmed home bids fall short, it shows the gap and flags any missing bids. These sales are alternatives. Choose one before selling.

If that buyer is unavailable, look for **Try … instead**. With six Corn in your bag and another buyer offering 7 each, three Corn would raise 21 Dough. That leaves three Corn and both Wheat. Selling the whole harvest to maximize proceeds is a separate choice. The buyer for that sale can differ from the one who gets you to your target with the fewest units.

If you already recorded your bag, ask “What should I sell first if I keep four of these for cooking?” Give the item’s catalogue ID or let the assistant look it up. In the terminal, use `uv run --locked petit-plan --sell-from-bag --keep crop.14 4`, replacing the example ID with yours. Omit `--keep` to price all eligible recorded surplus. Select a planet with `--uid` and `--server` when you have more than one. The plan shows its dated counts, reserves and unpriced crops. A sale estimate leaves the bag unchanged.

Open **What to keep before selling** on the play card to check where each stack goes. If you have open recipe goals, select a counted item under **Minimum to keep** and choose **Find recipe goals**. This searches by exact item ID. Choose **Back to your bag** to return to the picker with your unfinished minimum intact.

Suppose you counted ten Wheat. The plan uses three for a loaf and one for a gift to Vale. A minimum of six keeps two more, leaving four unallocated. A minimum of twelve leaves you two short. The MCP answer carries this calculation by item ID in `recorded_harvest.keep_breakdown` on the visit and `keep_breakdown` on the direct sale tool. You can check the allocation against dated counts even if the shop prices have expired. Refresh prices before choosing a buyer.

After you sell or gather in the game, check your bag. With journal writes enabled, pick **Stack to correct** on the packing list and enter the total you see now, including anything you plan to keep. **Save count and replan** records just that stack on the displayed planet. Use zero for an empty stack. **Recheck plan** retries the comparison without saving again. Changing **Minimum to keep** alone still leaves the journal untouched.

To find out how many crafts your counted stacks cover, run `uv run --locked petit-plan recipe "Gingerbread Cookie"`. The answer includes the dated counts it used and what you would need for one more craft. Use a catalogue slug or supply a localized recipe name with `--language`, for example `--language deu`. If several planets have counts, put `--uid` and `--server` before `recipe` to select one.

Add `--find-stops` after the recipe name to see possible gathering locations for **one more craft**. For example, if you have five plums and each tart takes two, the lookup looks for the one plum missing from the third tart. In the interactive kitchen, use `gather NAME` or `gather 1` for the first dish in a comparison.

To reserve ingredients by dish, run `uv run --locked petit-plan --cook-before-selling "Gingerbread Cookie" 4`. Enter an English recipe name or the lowercase slug from its catalogue page. Repeat the flag for other dishes. The player terminal lists the ingredients set aside across the whole cooking plan and prices the remaining harvest. If the bag cannot cover it, the plan shows what to check first.

Enter an absolute count with `uv run --locked petit-plan --uid UID --server SERVER bag record Wheat 10`. Name matching uses the public index for the selected language. If several items match, choose one of the returned IDs and rerun with `bag record --id ITEM_ID 10`. Exact ID entry works offline. Use `bag list` to read back the item, source and observation time. For a count transcribed from an image, add `--source screenshot --at 2026-03-01T10:00:00+01:00` with its actual capture time. Record zero for a known empty stack or use `bag forget ITEM_ID` to remove its record.

Run `uv run --locked petit-plan --uid UID --server SERVER --minutes 15 before-reset --game-server europe --local-timezone Europe/Berlin` to plan from that planet’s saved Footprints and bag. `--server` selects the journal record, and `--game-server` selects the published reset schedule. Use `--next-reset-at` with the displayed time and its UTC offset if you have a confirmed reset time. Omit `--minutes` to use your saved visit budget. Recipe quantities linked to open goals are set aside automatically. Add `--gift-reserve ITEM_ID QTY` for gifts you plan to bring or `--keep ITEM_ID QTY` for a total minimum to hold. Put these flags after `before-reset`. Run `before-reset --help` for snow reports and the other clock options.

To include resident birthdays, give the date on your in-game calendar, for example `uv run --locked petit-plan --birthdays-on 2026-12-31`. The planner checks your selected planet’s saved roster and suggests gifts from its dated bag counts. With multiple planets, pick one with `--uid` and `--server`. In an MCP client, ask “What should I do first for resident birthdays on December 31, 2026?”

Combine the birthday date with `--sell-from-bag` or `--cook-before-selling` when you plan both errands. The planner packs the selected birthday gifts first, allocates the remaining ingredients across your crafts, then prices surplus crops. A manual `--keep` quantity is the minimum you want to retain in total. The plan leaves your recorded bag unchanged.

Ask “What should I do next? Visit lower favor levels first and pack gifts for everyone left today.” For `what_should_i_do_next`, combine `lowest_favor_first`, `visits_since` and `pack_round_gifts`. In the terminal, add `--lowest-favor-first` to your round. Requested birthdays keep priority. The remaining stops use the dated Planet Card levels, with unknown levels last. The order can change who gets the only copy of a favorite. It never changes your saved bag counts.

If you’ve already visited some Neighbors, tell the assistant when your round began, including your time zone. The terminal equivalent is `--visits-since 2026-12-31T09:00:00+01:00`. The planner skips visits you recorded from that instant onward. Birthday gifts are allocated to the remaining stops. When every named candidate has a visit report, the planner tells you the round is finished.

Record a visit with `uv run --locked petit-plan visit record "Neighbor name" --gift "Gift name"`. Omit the gift when you only want to record the visit. Use `visit list` to see reports, then `visit undo "Neighbor name" TIMESTAMP` to remove one by the exact time shown. With several planets, put `--uid UID --server SERVER` before `visit`. The assistant reads the same reports.

Use `uv run --locked petit-plan visit reports` to see confirmed chats and requests by source and report ID. Add `--type chat` or `--type request` to filter. The interactive round also shows requests reported open for this planet. Ask the assistant to record or correct one with `record_neighbor_report`. A reported request is attached to its planet’s Neighbor session. General desktop goals keep their existing shared scope.

The planner asks you to recount a stack if a later gift report matches its exact catalogue ID or its name in your selected language, ignoring case. A name can match several grades. If you only know the gift date, the planner checks whether that local day could extend past the count. It leaves the quest reward difference unknown and skips smaller batches that would rely on that stack. Check for this warning when comparing surplus, choosing a dish or checking ingredients for a saved goal. A single recipe’s largest batch can depend on alternatives beyond the first craft. The recipe, sale and seed estimates still use the recorded quantities. Check the listed stacks in game and record fresh counts to update the estimates. A visit never deducts items automatically.

The estimate is your own. The plan fits open goals into the time you give it. Reusing an ID with `goal set` replaces its title, estimate and priority and reopens it. An assistant connected to this journal can use the same goals. If the journal contains several planets, the terminal shows the saved UID and server choices. Pass both with `--uid` and `--server` to see one planet's collection and Neighbor suggestions.

### Choose the player folder

`PETIT_STATE_DIR` selects your journal and saved market observations. The default is `.petit-planet` under your home directory. Use a private folder outside the source checkout. Each installation directory represents **one player**. Keep separate folders for separate players. Local SQLite stores goals and Chronicle history. The browser profile is local sign-in state and deserves the same protection as your normal browser profile.

For a custom folder, put `--state-dir PATH` before `goal` or the session options on each `petit-plan` command. Pass that same path to `petit-connect --state-dir PATH` and set `PETIT_STATE_DIR` in your MCP client's server environment. A portable Windows build uses its adjacent `Player` folder by default.

The `public-tables` folder inside it holds the last copy of each whole Miracle Parade table your server read, such as shops or crops. When the catalogue does not answer, the server uses a copy up to seven days old and keeps its original reading time. Searches and single entries are never written there. You can delete the folder at any time.

### Starmigo market

In an assistant that supports MCP Apps, **Where to sell** puts the recommended harvest sale alongside the home estimate and shows which stacks go where. **Stay home this time** and **Skip** reprice the same sale through the connected server. These choices apply to this sale. The play-plan card shows a segment for each timed step and calls out steps whose time is unknown.

The private and community servers also offer cards for catches, shop offers, ways to earn Dough, and the steps before reset. Catches puts the highest known normal one-star shop prices first when asked about pay and saved collection needs first otherwise. **More catches** opens the rest of the page, including uncertain conditions and prices. **Right now** uses the game server’s clock. Shop offers keeps published prices apart from dated shelf sightings. Dough shows the units for each option and distinguishes old quotes from current ones.

Before reset puts the updating countdown and the reset time above the actions. It uses the supplied player time zone and labels the UTC fallback. Reset-sensitive steps precede later deadlines and checks with unknown timing. Earlier Footprints reports identify rewards to recheck in game. The play budget remains a separate input. If the assistant supports calls from cards, you can change conditions, page through results, try a budget, or recheck the plan. **Record as caught** saves an individual catch to the planet named in the card and uses that connection’s existing write access.

On the harvest sale, play plan, seed shopping, changes and crop quote cards, **Copy code** copies the displayed visit code without a server call. These resources request [MCP Apps clipboard write access](https://apps.extensions.modelcontextprotocol.io/api/interfaces/app.McpUiResourcePermissions.html). If the host declines, the card selects the code for manual copying. Expired crop bids lose their copy actions. Seed stops are dated sightings and may have changed.

Ask “Did my sign-in work?” to inspect `get_connection_status`. It lists the sections actually saved for each role and the age and period of market observations. A browser profile on disk by itself does not establish a successful read.

While the sign-in window is open, a second terminal can read the same receipts with `petit-connect --status --state-dir PATH`. Use the private state directory on the host you want to inspect. The command prints observation times, available sections and the latest local and imported refresh receipts by source. For each planet, check `complete_planet_card_at` to verify a new Card even when a more recent snapshot came from the SDK. It omits player identifiers and works offline.

With Microsoft Edge installed, use `uv sync --locked --extra browser`, then `uv run --extra browser petit-connect --state-dir PATH`. Use the same private directory in your MCP client's configuration. The helper opens the official Starmigo page in a dedicated browser profile. Sign in there, open your shop and any listing board you want to observe, then close the window. The helper saves each recognized successful market read immediately. A later `--refresh` attempts a headless shop refresh using this profile. This development route has been tested with a synthetic browser response and the real signed-out landing page. Live role and region behavior remain under qualification.

The private market path has now also been exercised with a signed-in global account. The displayed crop prices matched the local MCP observation. The board returned crop listings and an empty seed list. Other accounts, languages and regions still need qualification. Use `find_crop_buyers` with a crop and quantity after a joint shop and board refresh. The tool reports the number of listings examined and preserves a visit code when a listing shares one.

Windows defaults to Edge and Linux to Chrome. Set `PETIT_BROWSER_CHANNEL` in the MCP environment if the collector uses a different installed channel. Once connected, `refresh_player_data` refreshes a selected source without showing a window. `get_saved_planet` reads the last saved card when the collector is offline.

The Linux Chrome and Windows Edge/Chrome collectors use the browser's session restoration to retain session-only cookies inside a dedicated Default profile across separate visits. Under the collector's exclusive profile reservation and browser-lock check, they retire the previous visit's disposable tab-navigation files before opening a new browser. This preserves fresh-page navigation without replaying old pages before the request guards are installed. Browser cookie protection and provider expiry remain in force. Other browser channels currently use their ordinary profile startup behavior. Signing in again can be necessary if the provider invalidates the session.

#### Sign in or reconnect the collector

The [regular Chrome collector preview](#regular-chrome-collector-preview) reads the selected Planet Card, web check-in and Starmigo market using sign-ins in regular Chrome. The portable Windows connection is described [below](#portable-windows-build). The instructions below cover the separate collector profile.

On Linux with Google Chrome, finish any active collector run, then open the official pages in regular Chrome with the collector’s dedicated profile.

```bash
petit-connect --all --state-dir PATH --sign-in-browser /usr/bin/google-chrome
```

Use the installed Chrome executable’s absolute path if it differs. On Windows, pass the absolute path to the installed `msedge.exe`, or add `--channel chrome` and pass the path to `chrome.exe` if the collector uses Chrome. Use the same browser channel as the scheduled collector. Both managed routes reserve the dedicated profile until the browser closes. [Chromium’s user data directory documentation](https://chromium.googlesource.com/chromium/src/+/main/docs/user_data_dir.md)

`--all` in this sign-in command opens Starmigo, Planet Card and web check-in. Omit `--all` to open only Starmigo, or replace it with `--planet-card` or `--web-check-in`. Starmigo and HoYoLAB can require separate sign-ins. When several sources on one collector report sign-in required, `get_connection_status` and `petit-connect --status` include `reconnect_actions` with the combined route and the sources that reported it. When each affected page shows your data, close the collector browser window.

After regular browser sign-in, run `petit-connect --refresh --all --state-dir PATH` for Starmigo and Planet Card, and `petit-connect --refresh --web-check-in --state-dir PATH` for web check-in. If you signed in with `--channel chrome` on Windows, add `--channel chrome` to every refresh as well. Without it, the refresh opens the profile in Edge. The scheduled collector can do both, including transfer when the MCP runs separately. Use `petit-connect --status --state-dir PATH` to check the observation time for each affected source. On a separate MCP, confirm the new dates with `get_connection_status` after transfer.

For a market refresh, check `updated` and `missing_boards`. A new shop with only one matching board is `partial`. Use the shop and matching board within their own price periods and skip the other board. A visit with no confirmed newer shop reading is `refresh_unconfirmed`. For a separate collector, `finished_at` identifies a newly observed completion. `previous_attempt_at` means the request timed out without a newer receipt. Check the dates with `get_connection_status` before retrying.

If a refresh reports `profile_in_use`, finish the sign-in or other refresh using this collector profile, then retry. You can ask the assistant for the saved Planet Card and market while the window is open. The refresh status keeps the last successful date alongside the latest attempt.

When the Greenmarket Board opens, crop and seed listings can arrive in either order. The collector waits for the board button, saves each list as it arrives and waits up to ten seconds for both. A successful shop refresh can still have an older or missing board. Check each list’s date and `same_visit_as_shop` in `petit-connect --status` before comparing buyers. A matching visit can still have expired prices.

To keep Starmigo and Planet Card fresh while you play, close the sign-in window and run `petit-connect --refresh --all --interval-minutes 30 --state-dir PATH` on the collector host. It reads Starmigo and Planet Card, waits 30 minutes after the pass finishes, and repeats until you press Ctrl+C. Omit the interval for a single pass. Add `--channel chrome` on Windows if this profile uses Chrome. To collect web check-in too, use [the scheduled collector below](#keep-a-private-server-current), which runs the web check-in read separately. If a browser session expires, the last saved readings remain available. Stop the repeating command, reconnect in the visible official page, and restart it.

Ask “When did my collector last succeed?” The `get_connection_status` tool separates this installation’s attempts (`local_refresh`) from a separate collector’s attempts (`collector_refresh`). Each source reports its latest completed attempt and last success. Each reading still has its own observation time. `section_readings` gives the latest date and source for each planet section, including older roster and collection readings. Missing sections are `null`. Both the tool and `petit-connect --status` include these dates. Empty history means no attempt was recorded here.

An interactive reconnect updates each source’s status as soon as its page closes with a saved reading. If you finish the shop and close the Planet Card early, the shop success stands. Web check-in needs its own successful read. On a separate server, check again after the next transfer.

The private first-move plan includes `reading_times` for saved sections behind suggestions, even when no failure was reported. Omnidex and Neighbor dates can differ when a later card omitted a section. The shop, crop board and seed board also have separate dates. For a time-sensitive choice, refresh the relevant source and check the new section dates. A completed refresh can still leave an older section in use.

The full private `export-readings --stdout` to `ingest-readings --stdin` pipe carries source, status and timestamps for those attempts. Upgrade both ends to see failures on the receiver. File exports and single-role exports omit this history. If a scheduled attempt reports `sign_in_required`, [reconnect the affected source](#sign-in-or-reconnect-the-collector). Existing readings remain available.

### Crop price notifications

Ask your assistant to watch a crop and a minimum bid per unit, for example “Tell me when Wheat reaches 8.” Any game language works. The watch is saved under the English name your market readings carry. To receive alerts on a phone or desktop, subscribe to an access-controlled topic on an ntfy server you trust. Configure these values in the private environment of this player's collector.

| Variable | Value |
| --- | --- |
| `PETIT_NTFY_SERVER` | HTTPS server origin, such as `https://notify.example.org`. For a local receiver, HTTP on loopback also works. |
| `PETIT_NTFY_TOPIC` | The topic to which the player has subscribed. |
| `PETIT_NTFY_TOKEN` | A publish token if the server requires one. Supply it from your secret manager. |

If a target is met and its price period ends during your visit, the planner puts the match ahead of routine goals. The card and terminal show the deadline and any listed visit code. Check the bid in game before traveling. Travel time is unknown, so a watch takes no minutes from your budget. In the interactive terminal, `finish` still names and completes the first planned goal.

The planner also checks the estimated finish times of your goals in order. If a bid closes in ten minutes and you plan three minutes of watering followed by ten minutes of fishing, the watch says to check before fishing. The assistant gets the same goal in `check_before_goal_id`. With no visit budget, a deadline within the estimated goals still brings the watch forward. The calculation stops at the first missing estimate. The play card and the visit preview on the changes card update this warning on the device as time passes. They assume you’re starting now and use the estimates and prices in that answer. Replan to pick up completed goals, a different order or newer prices.

The play card withdraws expired crop bids, buyer codes and projected proceeds when the window closes, including when you reopen an older result. When a watched bid would expire during your visit, it can move ahead of routine goals. When it ends, the next suggestion takes its place. The card uses the last submitted plan and the current time. Your seed list, quantity edits and unsubmitted minutes stay in place. After a new shop reading arrives, **Recheck saved bids** recalculates the last submitted visit where the assistant supports tool calls. Use **Reprice seeds** instead to include a quantity you just edited. Neither button refreshes the game itself.

Check saved prices once with `uv run petit-connect --state-dir PATH --notify-watches`. To refresh and check while you play, run the command below and keep the collector running. Stop it with Ctrl+C. To remove an individual watch, ask the assistant to forget it.

```sh
uv run --locked --extra browser petit-connect --state-dir PATH --refresh --interval-minutes 30 --notify-watches
```

If your private MCP imports market readings from another machine, run the command on the MCP host against the directory containing your watches and omit `--refresh`. Each interval checks the latest imported readings and needs no browser on that host.

The topic receives the crop, observed bid, home or board location, target, observation time and price-period deadline. Check visit details privately through MCP. Each topic gets one alert per watch threshold and price period. A later period or changed target can qualify again. Without the delivery flag the collector only records observations. [ntfy phone subscriptions](https://docs.ntfy.sh/subscribe/phone/).

Ask “Did my crop alert go through?” on the collector's MCP to read its local receipts. **Accepted** means ntfy acknowledged the message. **Rejected** and **unreachable** can retry on a subsequent check while the price still qualifies. If the service supplies a retry delay, the collector respects it for that alert. **Unconfirmed** means an interrupted attempt may have arrived. Check your subscription before relying on it. The collector suppresses another attempt for that period and threshold. The destination, access token and delivery history stay outside portable player exports.

### Configure Chronicle reads

In the interactive play plan, type `checkin` to see the public monthly web rewards. Type `checkin 3` if you have already claimed three rewards this month and want to see the fourth. The assistant can do the same with `get_web_check_in(days_claimed=3)`. When you omit the count, only a live SDK status can supply it. A saved browser reading stays dated. The next reward in the sequence might be for a later day.

For web check-in, close the dedicated sign-in window and run `petit-connect --web-check-in --state-dir PATH`. The collector opens the official check-in page headlessly and listens for its personal status response. If the event page stays open without a response, the same browser profile requests the event’s status once with a read-only GET. This request follows no redirects. Read the result in `get_web_check_in.last_browser_reading`, including its observation time, whether the account had checked in, and its monthly claimed-day count. A failed refresh preserves the last good reading. This account-level result has no planet UID. Full backups preserve it (first supported in `petit-player-v7`), and private readings packets use `petit-readings-v3` or later. Both ends must support that format. The collector does not submit a claim.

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

Full backups preserve player-reported Neighbor visits (first supported in `petit-player-v9`). It restores each dated report, gift and note to its planet. Readings-only exports and reading imports omit this private journal, including when a full backup is used as the input to an import.

Use `petit-data export --state-dir PATH --file player.json` in the installed environment. Save the export in a private location. It contains your goals, crop price watches, dated ingredient counts, named collection entries and notes, Chronicle history and latest market observations, including any visit codes shared on the board. The command refuses to overwrite an existing export. Full exports use v21 or a newer format when the records require it. A journal with a kept decorating look or a recorded finish date exports as `petit-player-v29`. Restore keeps the original `finished_at` instant for weekly recaps. Goals without a recorded date stay undated. The Python restore command reads `petit-player-v1` through `petit-player-v34`. Version 32 carries dated player-reported Omnidex counts. Readings-only exports leave player notes, discoveries, targets and bag counts on the original device.

Version 34 stores earlier Dough counts in `dough_history` alongside the newest count in `ingredient_counts`. Each row keeps the planet, amount, observation time and source. A wallet with at most one count per planet uses the file version its other records require.

Version 31 keeps the original `journal_page` and ordered `supporting_journal_pages` on a goal. Each link has the page’s `scope` and `entry_id`. Restore checks the links against the recallable pages in the same file. A missing, private or repeated page in a goal’s story stops the restore. Older phone corrections can have an unknown correction date. The full backup still carries private pages for the player.

Version 30 adds the later originals of a journal page, in order.

Version 28 and later carry `told_planets` with UID, server, date, optional name and optional reported galaxy. Older rows open without a galaxy. Restore keeps both fields. The phone transfers the galaxy for the matching planet in either direction and leaves the planet name in the source file. A conflicting saved galaxy stays on the phone and appears in the import preview.

The v20 packet introduced `recipe_book_entries` with `uid`, `server`, `recipe_id`, `name`, `mark` (`learned` or `locked`) and offset-bearing `observed_at`. It includes all required earlier full-backup fields, even when empty. These observations are separate from collection entries. Restore preserves the selected planet and the recorded time, and readings-only export and ingest omit the recipe book.

Version 23 adds `cooking_reports`. Each report belongs to its UID/server and retains its own observation time and report ID. The community workspace export and reviewed clear include cooking reports for the authenticated player.

Version 24 adds `neighbor_gift_days` alongside the earlier records, including any cooking reports. Each date-only gift keeps its planet, Neighbor, local date, IANA time zone, gift, note and provenance. An exact visit still retains its timestamp in `neighbor_visits`. Readings-only exports omit both types of gift report. Community workspace exports carry their own `neighbor_gift_days` records when present, and reviewed workspace clear covers those records.

Version 25 adds `neighbor_reports` for confirmed chats, requests and Bond Memos. Each row carries the UID, server, report ID and source. Chats keep an exact timestamp or a local date and time zone. Requests keep the reported objective and game status, with a title or observation time when known. A restored request appears in the desktop Neighbor round. On the phone, importing a new report into the matching planet creates its own play goal. Use the native backup to preserve local goal estimates, priorities, and checkmarks.

Version 26 adds Snowfall progress to `neighbor_reports`. Saved reports keep their ID, source, confirmed facts and exact observation time when known. A missing observation time stays unknown after transfer. Backups with chat and request evidence alone keep version 25.

Version 33 adds the `bond` type to `neighbor_reports` for any Neighbor. Its fields are `neighbor`, `bond_level`, `source` and an offset-bearing `observed_at`. Each entry keeps its existing planet and report ID fields. Only exports containing Bond reports use version 33.

Version 27 adds `crop_field_reports` for saved Crown beds. Each report carries its planet, UUID, name, crop, target grade, source, known observation time and confirmed field and stock. Use `petit-data import-crop-field-reports --file player.json --state-dir PATH --uid UID --server SERVER` to add beds for the matching planet to an existing desktop journal. The command also reads the version 28 export written when a journal page has more than one picture. A conflict leaves the existing report available for review. Run `petit-plan --uid UID --server SERVER fields` to list available report IDs. Add the exact report ID to that command to check a bed.

To add just these reports to an existing desktop journal, use `petit-data import-neighbor-reports --file player.json --state-dir PATH --uid UID --server SERVER`. It keeps the desktop version when the same report ID has different facts and reports the conflict. Other planets’ records stay in the source file.

The v21 full packet also carries `museum_donations` with `uid`, `server`, `creature_id`, `name`, `mark` (`donated` or `not_donated`), `source` (`screenshot` or `player_report`) and offset-bearing `observed_at`. Earlier full packets restore with no donation marks. Readings-only export and ingest omit the marks. Restore preserves the recorded date and provenance, while new writes reject implausibly future observations.

Use `petit-data restore --file player.json --state-dir NEW_PATH` to restore to a fresh directory, then point the MCP client at that directory. Browser profiles and upstream sessions stay on their original device. Reconnect there or sign in on the destination for new reads.

### Refresh a private server from a separate collector

Full player backups include saved play preferences. Session length and collection focus first appeared in `petit-player-v6`. The reward priority first appeared in `petit-player-v10` and is preserved even when the choice is false. Use a companion that supports the format named in your backup. A readings export omits preferences. Ingesting readings from a full backup also preserves the receiving player's own preferences.

Full backups preserve bag counts transcribed from screenshots, first supported in `petit-player-v11`. Restoring it retains both capture time and source. Existing manual counts and older full backups remain readable. The on-device journal keeps the original bag table writable by earlier Windows companions. Editing a count through one of those companions marks the replacement as a player report.

After collecting, run `petit-data export-readings --state-dir COLLECTOR_PATH --file readings.json` with a fresh private output filename. Transfer that file through your own private channel. On the server, run `petit-data ingest-readings --file readings.json --state-dir SERVER_PATH` as the service user. Choose the directory belonging to the same player. This local operator command has no public upload endpoint.

A full `export-readings` file can also carry a saved HoYoLAB check-in. In Planet Journal, [import the check-in separately](planet-journal/tasks-and-neighbors.md#web-check-in-rewards) to review its original date and count before saving. The app reads `web_check_in` from `petit-readings-v3` and `petit-readings-v4` files. A progress-only import never selects an account.

To move a single planet to the iPhone journal, add `--uid UID --server SERVER` to `export-readings`. The file contains just that planet’s dated observations, including any recorded residents. A missing match leaves the output file uncreated. The selector leaves account-wide check-in, market readings and other planets behind. In the portable Windows folder, run `Runtime\python.exe companion.py export-readings --uid UID --server SERVER --file my-planet.petitreadings`, transfer the file privately, then tap it to review in the newer phone app. Use a `.json` filename and **Import progress readings** in an older build.

If you already operate both installations over SSH, you can pipe a readings update into the same player's server without creating a packet file. Both installations need the pipe options. Use your established service account and its installed executable. For example, in a shell with a byte-preserving pipe:

```sh
petit-data export-readings --state-dir /private/collector --stdout | ssh -T player-host '/opt/petit/bin/petit-data ingest-readings --state-dir /private/player --stdin'
```

The export stream contains private player readings, including any displayed visit codes. The receiver prints only import counts. A truncated packet fails before the journal changes. Repeating a completed transfer keeps existing goals and preferences and skips readings the receiver already has. Check the command's exit status and the receiver's counts before relying on an update.

### Keep a private server current

Run the collector on a computer that stays on. [Sign in on the collector](#sign-in-or-reconnect-the-collector) with `/private/collector` as your private state directory, then close the sign-in window. If your server uses a separate directory, schedule the **whole** cycle below with the same user and installed environment. A repeating local refresh alone leaves the remote journal unchanged.

```bash
set -euo pipefail
result=0
petit-connect --refresh --all --state-dir /private/collector || result=1
petit-connect --refresh --web-check-in --state-dir /private/collector >/dev/null || result=1
petit-data export-readings --state-dir /private/collector --stdout |
  ssh -T -o BatchMode=yes player-host '/opt/petit/bin/petit-data ingest-readings --state-dir /private/player --stdin'
exit "$result"
```

For example, use a systemd user timer to start this Bash script at login and 15 minutes after each run finishes. Use absolute paths in the service. When both accounts are on one machine, use the authorized local receiver command in place of SSH. Keep the installation private to one player. The separate web check-in request reads the reward status without claiming anything. Each successful source travels even if another fails.

Verify two scheduled runs with `get_connection_status` in the connected assistant. Compare the Planet Card, shop, both lists and web check-in times individually. If a date stops moving, compare it with `petit-connect --status --state-dir /private/collector`. If the collector’s date has advanced and the MCP still shows the old date, check the export and import step. For an expired login, pause the timer, let the current run finish, [reconnect](#sign-in-or-reconnect-the-collector) and resume the timer after closing the sign-in window.

#### Regular Chrome collector preview

This preview uses the existing sign-ins in regular Chrome. It tries already-open official Planet Cards until it can freshly read the selected planet and region, without activating, navigating or closing those tabs. It fetches fresh profile and Omnidex data and retains the visible Neighbor roster only when it matches the new index. When there is no Card, the collector opens one inactive official Card and retains it across refreshes and extension-worker suspension. Close it normally if desired; the next read can reuse an existing Card or replace the closed one. If the available Cards show another planet, open the selected planet yourself. The collector does not change the selection. Taking over a newly opened tab stops that visit and leaves the tab with you.

If Chrome unloads the retained collector document, a refresh first looks for a loaded matching Card. Existing loading or undecided Cards share the bounded opportunity to become readable. When no such reading is available, the collector can reload its own inactive discarded tab once and wait within the normal read deadline. Tab ownership lasts only for the browser session and ends when the player takes over, even if they switch away again during an opening or reload. The interrupted visit is not published; later read-only use of the player-owned Card is still possible. After a Chrome restart, restored tabs are treated as player tabs. If only unloaded Cards remain, the collector opens one fresh inactive Card for the new session and leaves the old restored tabs alone. Such a tab may remain after a restart; later alarms reuse the new collector document rather than opening additional copies. Chrome's ordinary memory-discard settings continue to apply.

Web check-in reads the exact event status from the same verified official Card document, using a credentialed GET without redirects. The injected reader bounds each provider request by the remaining collector deadline. It checks the selected UID and region again after the request and publishes the event status only after the native host accepts the Card reading. Keep one HoYoLAB account in this Chrome profile. The Card identifies the displayed planet, and the check-in response does not independently identify which account owns it. Starmigo retains its separate inactive-tab visit and sign-in. Chrome keeps the sign-ins. The extension sends selected fields through [Native Messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging) to the local player journal.

For collector diagnosis, the extension uses its session storage for the retained tab identifier and the latest fixed `lastCardRead` and `lastCheckInRead` outcomes. These include the read route, status and UTC time, and survive service-worker suspension until Chrome or the extension restarts. They contain no account identifiers, cookies, URLs or provider payloads. An explicit provider denial is distinguished from an incomplete read, and a failed refresh preserves the previous saved reading.

On Linux, from a persistent source checkout, use an existing private collector directory and a fresh extension directory. Run the first command, then load that directory with **Load unpacked** in `chrome://extensions`. Use that extension’s exact ID in the second command along with the intended planet and Chrome user-data directory. In `chrome://version`, take the parent of **Profile Path**. For example, if it ends in `google-chrome/Profile 1`, pass `google-chrome`. For Chrome started with a custom user-data directory, use that directory.

```bash
uv run --locked python -m petit_mcp.chrome_collector stage . /private/petit-browser
uv run --locked python -m petit_mcp.chrome_collector register /path/to/chrome/user-data /private/player PLANET_UID SERVER EXTENSION_ID
```

In regular Chrome, open the official Planet Card and confirm it shows the selected planet. Open Starmigo and check that it shows your intended game's shop. Then choose **Read game data** from Chrome’s extension menu. While Chrome is running, the collector attempts a read every 15 minutes. It loads market first and the Card and check-in afterward, then retries an incomplete source once. Sign-in failures require reconnecting to the official site. Use `petit-connect --status --state-dir /private/player` to confirm which dates advanced. If a board read fails, the new home quote remains usable. A board saved from an earlier visit is excluded from that price comparison.

While Chrome is running, the extension’s native host can also receive **Refresh now** requests on the private `refresh.sock`. With a shared player directory, the host listens there and writes directly to the journal. If the collector and MCP run as the same operating-system user with separate private directories, pass `--refresh-state /private/mcp-player` to `register`. That user must own the socket directory with mode 0700. The host transfers readings through the existing same-player import, including refresh results. Use one listener per directory. A listener already running retains its socket until stopped through its own service controls.

If the MCP runs under a separate service account, leave `--refresh-state` unset. Keep the collector journal and its socket under the Chrome user. Transfer readings through the existing authorized export/import route, with the receiving service account performing the import. For **Refresh now**, the relay can run `python -m petit_mcp.chrome_collector request /private/collector planet_card` as the Chrome user, substituting `market` or `web_check_in` for another source. The CLI waits up to 120 seconds for the browser’s receipt so the relay can transfer it even when the chat’s refresh call has already returned. It prints only the source and status, and exits nonzero when a fresh or partial reading is unavailable. Transfer the receipt even when the request reports failure. Verify scheduled and requested reads at the MCP before transferring collector custody. Keep the private directories owned by their respective accounts.

The Linux preview has been reviewed and exercised with a signed-in regular Chrome installation. Availability still depends on the official pages and their sign-in state. Check the reading timestamps after unattended use or a browser restart.

On Linux, to remove the connection, remove the extension in Chrome, then remove its exact `com.wolfsblvt.petit_planet.json` manifest from the Chrome user-data directory’s `NativeMessagingHosts` directory and the `petit-chrome-host` launcher from the private player directory. Keep the saved readings.

### Refresh on demand

When a separate collector runs on the same Linux machine as one private MCP, the operator can place a Unix datagram socket named `refresh.sock` inside the server's private state directory. Keep the directory private to the server user and the socket mode 0600. The socket takes precedence over a local browser profile. With no socket, the original same-profile refresh still works.

For example, the following Bash listener uses `socat` as the journal owner. Run the loop as the collector operator. Replace `/private/collect-and-import` with the script above, modified to select just the requested source. On Linux, `petit-connect` reserves the dedicated profile for each browser visit and holds it for the full reconnect window. The separate lock in this example coordinates the collection and import operation. Limit the listener to one instance and remove only its own stale socket before a restart.

```bash
sudo -n -u player socat -u UNIX-RECV:/private/player/refresh.sock,mode=0600,unlink-close STDOUT |
while IFS= read -r source; do
  case "$source" in
    market|planet_card|web_check_in)
      flock -w 25 /private/collector/collector.lock /private/collect-and-import "$source" </dev/null ||
        echo "Refresh incomplete for $source" >&2 ;;
  esac
done
```

The three source names select `petit-connect --refresh`, `--refresh --planet-card` or `--refresh --web-check-in`, respectively. Keep the export and import for every pass. The [tool](private-origin.md#refresh-during-play) waits up to 25 seconds for a newer journal reading. A busy or slow collector can still complete after that. The socket carries only the source name and a newline. Browser credentials stay on the collector.

The collector sends Chronicle observations, the latest market views and dated home crop bids. History preserves crop IDs, names, unit bids, read times and reported crop-period deadlines. Single-view readings exports retain the older format when the latest shop carries all the available prices. Update both ends before transferring a multi-reading packet (`petit-readings-v2`) or restoring a full player backup.

Historical seed and goods displays travel in `petit-readings-v4` when the latest shop alone cannot recover them, and in full player backups (first supported in `petit-player-v8`). Update the receiver before importing these files. Each historical shelf contains only its section, observation time, item IDs and display names. An older installation can contribute its last saved shop as the first baseline.

The server keeps goals created through MCP. Replaying a packet adds each dated snapshot once. Older packets can fill historical gaps while preserving the newest market view. Conflicting readings at the same timestamp abort the import. Read `get_saved_planet`, `get_market_observation` and `get_crop_price_history` through the server to check the result. A state directory is private to one player. Use a separate directory before switching game accounts.

## Portable Windows build

Open **Try a Sample Planet.cmd** for the [temporary practice visit](#your-first-play-plan). Close it and open **My Play Plan.cmd** when you want to keep your progress.

Start without signing in by opening **My Play Plan.cmd** and typing `add`. Enter a goal title, then an optional estimate, priority and note. Use `goals` to see the numbered list and select a goal to edit or reopen. Leave a field blank to keep it. Goals are shared across this local journal’s planets. The visit’s planet selection controls which readings the planner uses.

**My Play Plan.cmd** opens an interactive session. After the first recommendation, enter a number of minutes to replan or type `changes` to compare your saved readings. If a player goal comes first, `finish` marks it done. With a time budget the planner subtracts just that goal’s estimate. Enter the actual time left to adjust it. Type `undo` to reopen the last goal or press Enter to close. The usual budget stays unchanged. From source, run `uv run petit-plan --choose-planet --interactive` for the same prompts.

Type `help` or `?` for more commands and examples, or `help fish` for the ones about a word. A line the planner doesn’t know shows matching examples too. Type `skip` to set the suggested goal aside for this visit. The next plan can use all of its minutes. Type the command beside the skipped goal, such as `back 1`, to bring it back. The next time you open the planner all open goals are eligible again. From the terminal, use `uv run petit-plan --skip-goal garden` with an ID from `goal list`. Repeat the option to skip several goals.

Type `estimate` to try a different goal time. Choose an open goal by number and enter the minutes you expect to spend this visit. Finishing the goal subtracts that time. Undo restores the previous budget and keeps the visit estimate. Type `estimate reset` and choose a goal to restore only its saved time. Use `estimate off` to return to all saved times. Changing a saved time through `goals` also replaces that goal’s temporary estimate.

If several planets are saved, **My Play Plan.cmd** offers a numbered list with each UID and server. Pick one for this visit or press Enter to keep the shared plan. From a terminal, `uv run petit-plan --choose-planet --minutes 15` opens the same picker with a fifteen-minute budget.

Type `keepsake` to list Snowfall Neighbors, then `keepsake Heyu` to compare rewards. Enter the last completed stage, the amount still needed on the next stage and your current Archiboos. For example, `0 ? 4` means no completed stages, unknown partial progress and four on hand. Press Enter to browse without counts. During the season the comparison includes potential earnings from the open Footprints you selected with `tasks`. Run the comparison again after checking off tasks and enter your actual balance. These counts stay out of the saved journal.

Run `petit-plan --uid UID --server SERVER visit reports --type snowfall` to find saved or imported report IDs. In an interactive visit with that planet selected, enter `keepsake saved UUID` to budget from one report. Add `/ REWARD` to narrow the matches. Enter `invitation saved UUID` to check the reported encounters, Bond and timing.

Use `keepsake / NAME` with an exact English reward name or catalogue ID to find it across Neighbors. Use `keepsake Heyu / NAME` to budget for it on Heyu’s track. Each stage shows one cost for both tracks. Extra copies cost more, and Travel Pass rewards require pass access.

Type `seeds wheat 3, rice 2` to compare a seed list with the selected planet’s recorded Dough. Try `seeds 20 / wheat 3, rice 2` to use 20 Dough for this estimate only. Costs and limits come from the public crop table. If changing a single quantity would fit your budget and the listed limits, the planner shows the alternatives and how much Dough each would leave. All prices must be known for this comparison. The suggested route checks your saved home shelf first, then picks the visit code with the most remaining seed names at each step. The full board list keeps alternatives if a shop has sold out. Check stock and quantities in game before traveling. This command leaves the wallet and bag unchanged.

If changing one quantity can’t bring the list within budget and purchase limits, **Keep the most crop types** suggests a smaller order when possible. It fits one seed of each requested crop first, cheapest first, then adds the cheapest remaining units in your order. Ties follow request order. Both MCP servers return this estimate as `variety_option`. **Try this smaller list** recalculates the route and any harvest shortfall in the card. In the terminal, enter the smaller quantities with `seeds` for their route.

If you’ve already priced a harvest for the visit, `seeds` also checks whether a sale could cover a shortfall. For example, start `uv run petit-plan --interactive --sell Wheat 5` and enter `seeds 2 / rice 3`. With a recorded bag, you can use `sell` in the kitchen first. The calculation uses quantities left after packing. It checks every buyer in the same dated market for the fewest units that cover the gap. It can use confirmed bids even when another stack has no price. If an order exceeds a listed limit, adjust the quantities before planning a sale. Replan if the readings change or the bid window closes.

Type `plot wheat` to check a plot. Enter what you see, for example `dry pests 2 plump` for an unwatered stage with pests, Farming Skill 2 and a Plump target. Leave out unknown details or use `?` for a general check. After tending the plot, `plot watered` and `plot cleared` update just those conditions. Use `plot off` to return to the rest of the plan. Plot reports last for this visit only.

On one saved planet, type `want koi` to search the public English creature list locally. Enter a result number to mark it wanted, or press Enter to cancel. Use `wanted` to review your list and `caught koi` to mark a creature discovered after you catch it. Your notes stay with the entry. A search cannot turn a discovery back into a wanted entry.

Use `collect` on one saved planet to add a personal entry in any Omnidex category without looking it up online. Enter its name, category and optional clue, then choose Wanted or Discovered to save it. Press Enter at that last step to cancel. A personal entry gets a local ID and leaves account totals untouched. For a wanted creature, use the full English name, such as `Calico Koi`. The next `outing` can check a unique exact name against the public list without sending it to the catalogue. If you only know part of the name, use `want koi` to choose a specific creature.

To add several entries, type `collect list`, choose a category and enter one name per line. A blank line brings up the list for review. Choose Wanted or Discovered for all new names, or press Enter to cancel. Repeats count once. Previously saved names in that category keep their dates, clues and states. Among new wanted names, the first is suggested first.

Type `collection` to read dated notes for all categories and both states, or type `collection mint` to filter by part of a name, category or clue. For example, `collection bridge` finds notes about the bridge even if you forgot the creature’s name. For any saved collection target, type `found mint` and choose the matching number to record your discovery. Use `rewant mint` to put it back on the wanted list. Leave off the name to see all candidates on this planet. Check the category and ID when two items share a name, or press Enter to cancel. Each change keeps your clue and replans the visit.

Try `hint river small rain 22` for a small river shadow at 10 pm in the rain. Type `hint` to see the habitat names. Only the habitat is required. Add a shadow size (`small`, `medium` or `large`) and any of the outing conditions below. Type `names` at the prompt to reveal possible creatures, then `more` for another page if offered. Press Enter to return to the same plan. This works without a saved planet and never marks a discovery.

When checking a new clue, type `keep` and give it a title like “Look near the bridge”. This creates a goal shared across your planets. Press Enter instead of entering a title to cancel. The bookmark holds just your `hint` command, even when the directory is offline or you’ve already revealed names.

Later, type `hint saved bridge` to find that clue or `hint saved` to list all clue bookmarks. Pick a number to check the original conditions against the directory again. Names stay hidden until you type `names`. Checking a saved clue leaves your goals unchanged. If you replace the bookmark with a personal note, you can still read it with `find bridge` but it no longer offers the lookup.

Use `outing rain 22` for a rainy 10 pm visit. Each new report replaces the previous conditions. Combine an hour from 0 to 23, a season, weather (`rain`, `snow` or `dry`) and a location (`starsea`, `hexia` or `taffeh`). Omit anything unknown. Add `for` followed by part of a name or written clue, as in `outing rain 22 for bridge` or `outing for koi`. Use `outing next` for the next 25 targets and `outing off` to clear the report. The conditions disappear when you close the shortcut. Your collection stays saved.

On one saved planet, type `birthdays 2026-12-31` with the date shown in game. The plan checks residents from the dated Planet Card against the community catalogue. It sets aside matching gifts from your recorded bag before planning dishes and surplus. Use `birthdays off` to skip this check. Changing the in-game date starts a fresh round.

For a seven-day preview, type `birthdays week 2026-12-31` or choose **Preview seven days** in the assistant’s birthday panel. The preview uses the full recorded bag once across the week. It leaves today’s plan, visits and sale estimate alone. In `--sample` mode, this example works offline. Cove and Dawn have fictional birthdays on December 31 and January 1. Both love Wheat. Vale’s birthday is unknown.

For gift ideas at every remaining stop, type `round gifts`. The companion looks up public preferences on Miracle Parade and matches the names and counts locally. It previews one shared bag, with birthday stops first. When a learned dish fits the remaining ingredients, the preview can suggest cooking it for a Neighbor. It checks reported cookware locks and shows the next listed Bond Memo when the saved roster has a matching favor level. Check the roster and bag warnings before choosing. This preview uses the full recorded bag and leaves your cooking and sale plans alone. At the main prompt, use `round pack` to set aside gifts for the remaining stops before cooking and pricing the surplus. Use `round unpack` to return to the usual birthday and cooking choices. If the guide is offline, you can still log visits and retry `round pack` later. For a one-time plan, use `--pack-round-gifts --visits-since 2026-03-01T10:00:00+01:00` with your own start time.

Type `round` to see open stops by number. When you check birthdays, the numbered list puts those residents first. Check the names and event in game. After a visit, type `visited 1` or `visited 1 Plum Tart` in that list to record the visit and optional gift on this planet. The plan shows who’s left and who has a report for this round. Use `undo visit` at the main prompt to remove the latest report you just made. Goal undo and minutes stay separate.

Returning later today? Type `round today` to skip visits reported since midnight on this device. Use `round now` to start fresh. Both commands replan for the selected planet and leave reports in your journal. Otherwise the round starts when you first record a visit from the list or use `round pack`, unless you supplied `--visits-since`. Closing the plan ends the filter. Update any gifts you used in `kitchen` before relying on your remaining counts. Reporting a visit releases its birthday reservation without subtracting stock.

Type `prices` from the main prompt to see saved home bids and price targets. Try `history Wheat` to see the observed range and compare the newest bid with earlier prices across up to 14 home displays, or `try Wheat 20` to see how many confirmed home price periods reached 20 Dough per unit and when you last saw that bid or better. The trial also checks the latest shop and any paired buyer board. It leaves your price targets unchanged. Use `watch Wheat 20` to save a target. The history compares individual displays and separately counts earlier price periods with a better bid. Ten checks during one period count once in that comparison. If several grades share a name, use the displayed Starmigo ID. Use `remove Wheat` to remove a target saved by name. Press Enter to replan. Targets stay in this journal across visits. Starmigo supplies no planet ID.

Type `kitchen apple 4, egg 3` to see dishes for ingredients you name. This works without a saved planet and keeps nothing.

Type `kitchen` on a saved planet. Use `count Apple 4` if you have four apples. This replaces the saved count for that item. Enter zero for an empty stack or use `forget ITEM_ID` to return it to unknown. Type `bag` to see dated counts and IDs. An ambiguous English name stays unsaved. Use `id ITEM_ID 4` with the exact ID to record a count offline.

Try `dishes 2 Cooking Pot` to check six alternatives at a time for Chef Level 2. Either filter can be omitted. Use `next` to keep the filters and turn the page. A dish number opens the batch estimate, dated counts and what you still need for one more craft. You can also use `recipe Aromatic Fruit Tea` directly. Each comparison uses your whole bag independently. The planner leaves your stock unchanged. Press Enter to return to the same visit.

In the kitchen, try `discover with Egg` for an unrecorded dish or `dishes with Wheat` to compare recipes with your bag. Give the English ingredient name or a specific ID such as `forage.30215`. The first list distinguishes cooking links from ingredient labels. The bag comparison opens each recipe on the page and puts listed options first. Check grade requirements and the allocation before relying on a sale estimate. Select a number to see what the recipe needs, or type `next` for another page.

In the kitchen, `discover` lists recipes you haven’t marked discovered on this planet, even before you count your bag. It accepts the same filters, for example `discover 2 Cooking Pot`. Check your Omnidex for any dishes you already know. In either list, `want 1` saves the first recipe as wanted and `found 1` records your discovery. Both use the catalogue recipe ID. Personal entries from `collect` stay separate even if their names match. Your clue and ingredient counts stay intact. Run the list again after each change because the order can change.

To plan several dishes together, use `pack 1 2` for two crafts of dish 1 on the current page or `pack Aromatic Fruit Tea 2` by name. Add other dishes the same way. Press Enter to check the whole menu against one shared bag and price only the surplus. If the ingredients fall short, the plan shows what to check before selling. Reopen `kitchen` to see the list and change a total. Use zero to remove a dish.

Back at the visit prompt, type `gather` to look up stops for the **whole packing list**. Each ingredient slot needs its quantity just once, even when several locations or substitutes could cover it. Check uncounted stacks before heading out. The lookup sends public item and place IDs to Miracle Parade and leaves saved quantities alone.

If a dish depends on an activity, type `link 1 2` and choose an open goal by number. You can also use a recipe name. By default the estimate includes those two batches of dish 1 only when the goal fits. Type `reserve` in the kitchen and choose that goal to keep the ingredients even if you skip it. Type `release` and choose the goal again to return to the default. Neither command changes your saved counts or schedules the goal. A separate `pack` entry for the same dish adds batches you want either way.

Finishing a linked goal pauses the sale estimate because you may have used ingredients. If you finished by mistake, use `undo` from the plan before changing the links.

Otherwise open `kitchen` and type `unlink`. Check the bag and choose the finished goal by number. If you now have three plums, for example, use `id ITEM_ID 3` with the exact ID shown for that stack. Press Enter to reprice the bag. Other goals keep their reservations, including ingredients set aside for later. Unlinking leaves saved recipes intact and never subtracts ingredients. Use `link off` only to clear every goal link for the visit.

Use `keep crop.14 4` with an ID from `bag` to keep at least four in total, including any set aside for dishes or gifts. Use `sell` alone to check surplus without adding a reservation, or `sell off` to clear the list and stop pricing. These choices last for this visit. They never sell items or change the saved counts.

Type `rewards` to compare Omnidex discoveries. Enter the counts you know, for example `flowers 9 fish 0`. Changing the visit length keeps those counts. Type `rewards fish 18` to replace the entire list, `rewards card` to return to the saved card alone or `rewards off` to put your usual activities first. Your counts and changes to reward priority expire when you close the plan.

Use `tasks add` to enter a board, title and optional set number even if the guide is unavailable. These tasks stay with this visit.

If the guide is slow, use `tasks manual`. With no checklist yet, it asks for your first task. With an existing list, it switches to your entries immediately. Use `tasks add` to keep adding counters. Replanning skips the task guide until you use `tasks guide` to match objectives and rewards again. Both modes keep your checkmarks and First Bazaar total. Explicit searches still use the public guide.

Use `tasks shared` to find objectives listed on two or more boards. Try `tasks shared wheel` or `tasks shared set 3` to narrow the list and keep the matching tasks on other boards. A repeated task has a separate choice for each set, but those sets still belong to one board. Type `tasks wheel` to search the English task table by board, name or objective. Enter the numbers for the tasks you see, separated by spaces. The plan groups activities that could advance several counters. Check each counter in game, then use the numbers under **Your task boards** to mark a task complete (`tasks done 1`), reopen it (`tasks reopen 1`) or remove it (`tasks remove 1`).

Enter `tasks total 2` if your First Bazaar board shows two completed tasks. The planner uses that total for milestones and keeps it separate from individual checkmarks. Use `tasks total off` to clear it. The checklist lasts for this visit and never updates the game.

On Windows x64, run `python tools/build_windows_bundle.py --output artifacts/Petit-Planet-Windows-x64.zip` using Python 3.14, uv and the Windows .NET Framework C# compiler. The builder checks the official CPython 3.14.11 embedded archive against its published SHA-256, installs the locked browser dependencies, stages the shared Chrome extension and compiles the windowless native messaging launcher. The ZIP is unsigned. Extract it into a private folder and open **Connect Petit Planet.cmd**.

1. In your ordinary Chrome profile, open `chrome://extensions`, enable Developer mode and load the extracted **Chrome Extension** folder with **Load unpacked**. Copy its exact ID into the connection console.
2. Select your Planet Card UID and exact server identifier. The console lists existing saved roles. For a new journal, the Card displays its UID and the server is the `region` parameter of its `role/basicInfo` request (Chrome DevTools Network). Keep private URLs and request headers to yourself.
3. Reload the extension after registration, open the official Card and Starmigo shop to confirm the intended account, and click **Read game data**. The extension's alarm collects every 15 minutes while Chrome is running. It reuses the Card and closes temporary market tabs unless you take them over.
4. Open **My Play Plan.cmd** or use `get_connection_status` in your local MCP to see the saved dates. The MCP's `refresh_player_data` asks the existing Chrome collector through a current-user-only Windows named pipe, keyed to this journal. When Chrome is unavailable or signed out, use dated readings and reconnect from the same regular profile.

For a manual refresh, click **Read game data** in Chrome or run `Runtime\python.exe companion.py refresh` from the extracted folder. For [crop watch alerts](#crop-price-notifications), `Runtime\python.exe companion.py collector --notify-watches --refresh --interval-minutes 30` requests fresh market readings through the selected Windows collector before dispatching matching watches. Keep regular Chrome open while using its connection. Restart the command when changing collectors. If Chrome is unavailable, the command keeps the prior readings and skips alert delivery for that failed pass.

The installer registers one native host under the current user's Chrome `NativeMessagingHosts` key, with a manifest restricted to the exact extension ID and a fixed local journal. No administrator access is needed. It refuses to overwrite a registered connection. Use **Disconnect regular Chrome.cmd** after removing the extension in Chrome. It removes the matching native host registration and connection files while keeping the journal. Disconnect before moving or replacing the package folder, or changing the selected journal or extension ID. The alternate **Connect dedicated Edge.cmd** keeps the previous separate-profile route available. Disconnect regular Chrome before selecting that route for MCP refreshes.

You can read the same plan from source with `uv run petit-plan --state-dir PATH`. Add `--minutes 15 --reward` to try a reward-focused session, or `--no-reward` to skip reward hunting this time. The portable equivalent is `Runtime\python.exe companion.py plan` with the same options. These session choices leave your saved preferences intact.

Try `uv run petit-plan --minutes 15 --subgroup flowers 9 --subgroup fish 0` before signing in. Each count is a discovery total in your Omnidex. You can also give `insects`, `shore-dwellers` or `crops`. Leave unknown totals out. These counts request reward advice for this session and require an internet connection to check the public thresholds.

Type `dates` to see the latest saved source and local time for each section of the selected planet without losing your place in the comparison. A newer profile can arrive without a Neighbor list. An empty list has its own date. You can also run `uv run petit-plan --uid 42 --server garden dates` with your own UID and server.

In **My Play Plan.cmd** or an interactive visit, type `changes today` or `changes yesterday` to compare readings since local midnight on that date. For a particular time, try `changes 2026-03-01 09:00` in your computer's time zone or `changes 2026-03-01T08:00Z` in UTC. Use `changes next` and `changes previous` for more collection reports on the same planet. Entering a new visit length keeps your place. Plain `changes` goes back to the latest two readings per section.

From a terminal, run `uv run petit-plan --state-dir PATH changes`, or `Runtime\python.exe companion.py plan changes` from the Windows companion. Each section compares its latest two saved readings. For a particular visit, use `changes --since 2026-03-02T09:00:00+01:00`. If you have several planets, put `--uid UID --server SERVER` before `changes`. Crop bids and shop shelves use the collector's own readings even when you haven't picked a planet.

Use `changes --source "HoYoLAB Planet Card"` or `changes --source "HoYoLAB Battle Chronicle"` to compare counters within one source. These names also work as `source` on `get_observed_changes`, `get_progress_timeline` and `get_returning_player_brief`. The filter applies before choosing a baseline. Keep it when passing the timeline’s `next_since` as the next page’s `since`.

Looking for a collection to revisit? **What changed?** and the terminal show unfinished Omnidex categories with the same collected count and total at both ends of a comparison from one source. The least complete comes first. The same list appears as `unchanged_unfinished` in `get_observed_changes` and under `planet_progress` in the returning player brief. Matching counts say nothing about play time or which items you found between readings.

In **What changed?**, choose a planet and open **What should I do first?**. Enter your available minutes. The preview can show the latest open bookmark even if it doesn’t fit. Give it a shorter estimate to **Resume this visit**, or use **Choose a first goal** to compare another idea. **Use usual goal order** restores the order while keeping this preview’s estimates and skips. The comparison and saved plan stay intact.

In the **What changed?** card, **Crop bids** shows when the latest price period ends. The label changes to **Bid period ended** when it closes. Historical prices stay visible. Open **Home price history** to see a grade’s earlier quotes, each with its own observation time and period end when available.

To see named items, ask “Which catches did I report since Monday morning?” or run `uv run petit-plan changes --since 2026-03-02T08:00:00+01:00`. With a single matching planet, **Your collection reports** shows the latest report for each wanted or discovered item dated strictly after that time. A note edit can update the date. Earlier states and forgotten entries are unavailable. Omnidex totals alone never supply names.

The summary leaves out note text. In an interactive visit, type the command printed next to an item, such as `changes note 26`, to read just its note. Numbers follow the report order across pages. Go back to the page that showed the command to use it again. In the **What changed?** card, choose **Read my note** on the item.

**Next reports** and **Previous reports** page through that planet’s journal without including notes. In the terminal, keep the same date and planet and use the displayed `--collection-offset`. On either MCP server, pass `collection_reports.next_offset` as `collection_offset` to `get_returning_player_brief`. The separate `list_collection_entries` tool includes journal notes and accepts `since`, state and category filters. Pass `query` to match part of a name, category or clue before pagination.

The extracted folder contains `read-me.txt` with the local MCP client configuration. The collector and server use the same adjacent `Player` folder, or an explicit `PETIT_STATE_DIR`. Keep that folder when replacing the software. The distribution build takes application sources from the checkout and never needs a player's directory. This is a local Windows route. ChatGPT web and mobile still require remote service access.

## Catalogue provider

Catalogue tools read the documented [Miracle Parade community API](https://api.miracleparade.com/docs). Search returns source IDs, kinds and slugs. Pass the kind and slug to the detail tool to read the entry. Static sell values, market bids and player-supplied quantities carry different meanings. [API terms](https://github.com/ptrlrd/miracle-parade/blob/main/API_TERMS.md).

The running server reuses public catalogue responses for the freshness interval supplied by the provider. A cache hit retains the original observation time. After a rate limit, the tool reports the remaining retry delay and can still answer from a fresh cached entry. Private planet and market observations use separate storage.

## Native game operations

The iOS target bundles [its required-reason API manifest](../products/ios/App/PrivacyInfo.xcprivacy). The app uses standard defaults for local journal identifiers and the Share inbox’s App Group file timestamps to order batches on-device. Review the [Apple reason list](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) if either use changes. Before App Store submission, inspect the signed archive’s combined privacy report, including dependencies, and review the App Store Connect disclosures for its optional provider connections.

**About Dear Little Planet** shows the app version, source, project license and bundled notices. When updating the iOS Swift package pins, check the `MCP` target’s dependency list and copy the exact runtime license and notice files to [OpenSourceNotices](../products/ios/App/OpenSourceNotices). The current app uses Swift MCP SDK, EventSource, Swift Log and Swift System. The SDK’s pinned license describes its MIT and Apache transition. SwiftNIO is used by the SDK’s conformance server, and DocC is used by the documentation toolchain.

For a signed development or Ad Hoc build, provision the app and both embedded extensions. All three profiles must match their bundle IDs and cover the intended devices. [Apple’s Ad Hoc provisioning guide](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile)

| Target | Bundle identifier | App Group |
| --- | --- | --- |
| PlanetJournal | `com.wolfsblvt.petitplanet.journal` | Same group as JournalShare |
| JournalShare | `com.wolfsblvt.petitplanet.journal.share` | Same group as PlanetJournal |
| JournalPlanetWidget | `com.wolfsblvt.petitplanet.journal.widget` | Same group as PlanetJournal |

The app, Share extension and widget use [the same entitlement file](../products/ios/Share/Journal.entitlements). When signing under another team, use your own registered IDs and update the container in [SharedScreenshots.swift](../products/ios/Sources/PlanetCore/SharedScreenshots.swift) and [HomeScreenPlan.swift](../products/ios/Sources/PlanetCore/HomeScreenPlan.swift) to match the group. The Share extension bundles [its own privacy manifest](../products/ios/Share/PrivacyInfo.xcprivacy) for the shared inbox’s App Group file timestamps. The unsigned device build checks that declaration in the packaged extension. One widget shows an illustrated globe. The other reads a small copy of the current plan that the app writes to the App Group. Both open the app through a deep link.

On the signed build, share two pictures from Photos, reopen the app, file a picture, remove the shared batch and verify the saved page survives. Add the journal widget, select a landmark in the app, then tap the widget and check that it opens the selected place. Add **Your next step**, change a goal in Today, return to the Home Screen and check that the widget follows. The unsigned IPA verifies the presence and bundle identity of each extension. Installation, App Group access and widget behavior require a device.

On a Mac, open `products/ios/PlanetJournal.xcodeproj` in Xcode. Choose the **PlanetJournal** scheme and run it on an iPhone simulator.

From `products/ios`, run `swift test` with Swift 6.1 or later. The macOS workflow also runs the app on an iPhone simulator. The shared sample lives in `Tests/PlanetCoreTests/Fixtures/progress.json`.

The [iOS localization guide](ios-localization.md) covers translations, the catalogue check, the Xcode export command and the German simulator journey.

For a quick check after a journal change, manually run **Test native companion** on the revision to test. The manual run saves and undoes a screenshot page, revisits a batch with a damaged picture, finds a screenshot by its visible text and exercises three iPhone relaunches covering Write along, an unfinished draft and a saved page. It skips the Swift package suite and other UI tests. Draft pull requests skip the automatic Mac job. To check a draft on a Mac, manually run **Test native companion** on its branch and select the Swift-only build or a focused simulator journey. Marking a pull request ready for review triggers those checks and the iPhone and iPad simulators. A complete run splits the iPhone journeys between three simulators that work at the same time. Pushes to `main` run the Swift package and Planet Card checks with the iPhone simulator.

Select **Run the Swift package tests on macOS and skip iPhone and iPad simulators** when you need the native data and tool tests without a device journey. This runs the Planet Card reader and the Swift package suite, then builds the app and UI tests for Simulator. It does not run device journeys.

Select **Build and run the focused iPad journeys without starting an iPhone simulator** to exercise harvest comparison, screenshot search, and journal recovery on a fresh iPad simulator independently.

Set `phone_test` to a method name from `JournalNavigationTests` to reproduce a journey on iPhone. Separate related method names with commas and no spaces to run them on the same simulator without rebuilding between tests. The run fails if any selected method has no passing result. Set `ipad_test` with the same method-name syntax to choose specific iPad journeys, together with `ipad_only` or `include_ipad`. Leave it blank to run the established iPad checks.

The [iPhone accessibility journeys](../products/ios/AppUITests/JournalNavigationTests.swift) run Apple’s audit at the largest accessibility text size. For a focused run, select `testRoomsPassTheAccessibilityAuditWithTheLargestText` and the relevant methods starting with `testLargeText`. Read all `AUDIT` lines in the simulator log and compare the reported frames with the `Accessibility - …` attachments in the screenshot artifact. Judge contrast in those pictures: the simulator has flagged plain white on dark text and missed white words on a white button, so contrast lines never fail a journey. Lines for hidden grabbers and for one-line fields are also only reported. The log names checks the simulator could only partially perform. Use VoiceOver separately to verify reading order, announcements and navigation.

To photograph the answer cards in their difficult states, select `testPhotographAnswerCardPictures` with `phone_test`, with `ipad_test`, or on the Duo simulator. A simulator build started with `-AnswerCardPictures` opens [a page of synthetic cards](../products/ios/App/AnswerCardPictures.swift) in place of the journal. The journey steps through them at ordinary text, at the largest text and in dark surroundings. It keeps two pictures of each as `Answer card · …` attachments. Device builds leave the page out. `testAskForTheNextActivityFromLocalTools` and `testCompareTwoStacksAtOneBuyer` attach the same two kinds of card as the sample planet’s own tools build them.

To see the book’s rooms at night, select **Set the iPhone simulator to dark appearance** with `testPhotographBookRoomsAtNight`. Without it the simulator can stay light, and the journey says it was skipped.

For motion or gesture reviews, select `record_phone_video` with a focused `phone_test`. The workflow keeps the MP4 in the `phone-journey-video` artifact for seven days. Ordinary runs still capture screenshots. [Example recording run](https://github.com/Wolfsblvt/petit-mcp/actions/runs/50661132304)

Select **Run the iPhone journeys on an iPhone Duo simulator** for a fresh Duo device. Set `phone_test` to `testDuoKeepsTheSelectedRoomAcrossHinge` to check that the room survives opening and closing. The hinge test uses Xcode 27.3 and the iOS 27.3 simulator runtime. The runner downloads that runtime when it is missing, so allow time for a large download. Other Duo journeys use the newest compatible installed runtime. [Room continuity test run](https://github.com/Wolfsblvt/petit-mcp/actions/runs/50582226939) · [Apple’s XCTest hinge API](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_3-release-notes#UI-Automation)

For hands-on checks, keep a picture comparison, journal draft or Sprout conversation open while switching displays in Xcode’s Device Hub. Check the same interactions on a physical Duo before reporting device support. [Apple’s Device Hub guide](https://developer.apple.com/documentation/xcode/interacting-with-your-app-in-device-hub)

A main-branch push queues a full native run while the current run finishes. GitHub keeps the newest pending revision. Simulator results still apply to the revision tested. [GitHub Actions concurrency](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency)

#### Capture current app pictures

On a Mac with full Xcode 27 selected and an iOS 27 or later simulator runtime supporting both device models, run this from the checkout root:

```sh
python3 tools/capture_app_pictures.py
```

The command builds the app once in Release configuration for Simulator. It uses two disposable simulators, sets the status bar to 9:41 with a full battery, and drives the app through its normal controls in English. A capture-only compilation condition includes the synthetic journal records and the screenshot journey. Ordinary builds and test runs omit both. The journal illustration uses the app’s artwork. “Sample companion” identifies the authored fixture note, and the run never requests model inference or signs into an account.

Without a Mac, start **Capture app pictures** under Actions. It runs the same command and keeps the pictures and logs as `app-pictures`. It also runs on a pull request that changes the capture script.

Each run prints its own directory under `artifacts/app-pictures/`. Review the JPEGs at listing size before delivery. The script checks the pixel dimensions of the native captures and exports them without cropping or resizing.

| File in the run directory | Screen | Device and pixels |
| --- | --- | --- |
| `iphone/01-first-move.jpg`, `ipad/01-first-move.jpg` | Sample visit with the first goal, its priority and minutes left | iPhone 17 Pro, 1206 × 2622 · iPad Pro 13-inch (M5), 2752 × 2064 |
| `iphone/02-journal-page.jpg`, `ipad/02-journal-page.jpg` | Open dated page with an illustration and both voices. On iPad it sits beside the list of pages | Same respective sizes |
| `iphone/03-saved-places.jpg`, `ipad/03-saved-places.jpg` | My little planet with a saved landmark you can open | Same respective sizes |
| `guide/iphone-first-visit.png`, `guide/iphone-sample-planet.png` | First launch and the sample planet’s Dishes suggestion | 1206 × 2622 |

Use the guide PNGs to replace the matching files under `docs/images/` after review. The [first-visit guide](planet-journal/README.md#try-a-first-visit-offline) uses both. The root README and website use the sample planet PNG. Review the alt text with the replacements.

Saved places fills slot 3 when a real Sprout answer is unavailable. To capture the planned answer, use the signed submission build on an Apple Intelligence-capable device in the intended display class. Keep a synthetic picture and note in the journal, allow it to be recalled by the on-device model, and ask about that place. Capture the genuine answer with its journal-page link visible after verifying that the link opens the intended page. Check the resulting file against [Apple’s screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/). Duo capture needs its own qualified layout and display.

For a failed run, the output directory retains the build log, device test logs and any result bundles already written. Run the same command after resolving the reported failure to get a new output directory.

For a device build, manually run **Build unsigned iPhone app** on the desired revision. Its `planet-journal-unsigned` artifact contains `PlanetJournal-unsigned.ipa`, a Release build for `iphoneos` with bundle ID `com.wolfsblvt.petitplanet.journal`. The device and simulator jobs both use Xcode 27. The device job checks the compiler and the packaged SDK so picture prompts don’t disappear from a successful build. The workflow summary gives the SDK and the IPA’s SHA-256. A distribution operator can verify that digest and sign the build for authorized devices.

The same run starts the Release app on a simulated iPhone Duo and iPhone with [`start-check.sh`](../products/ios/start-check.sh). Sign a build only after its `start` job has passed. The simulator normally gives an app 8 MB of stack on the main thread and a real iPhone 1 MB, so one build passed every journey and still closed on opening on a phone. The project now sets 1 MB for the simulator too, and the start check repeats the start with 512 KB.

If a page runs out of stack, the journey’s log shows a crash in `__swift_instantiateConcreteTypeFromMangledNameV2`, and the run keeps the crash report. Large lists cause this most often. Use `RoomLink` for links in a long list, `LateRows` for groups of rows and `sealed()` between a page and the sheets around it. They live in [GuidePage.swift](../products/ios/App/GuidePage.swift).

The [Planet Journal guide](planet-journal/README.md) covers the player experience on iPhone and iPad.

- <a name="try-a-first-visit-offline"></a>[Try a first visit offline](planet-journal/README.md#try-a-first-visit-offline)
- <a name="explore-the-guides"></a>[Explore the guides](planet-journal/README.md#explore-the-guides)
- <a name="connect-a-planet-or-import-readings"></a>[Connect a planet or import readings](planet-journal/saved-data.md#connect-a-planet-or-import-readings)
- <a name="switch-accounts-or-remove-local-data"></a>[Switch accounts or remove local data](planet-journal/saved-data.md#switch-accounts-or-remove-local-data)
- <a name="move-a-planet-or-play-plan"></a>[Move a planet or play plan](planet-journal/saved-data.md#move-a-planet-or-play-plan)
- <a name="compare-prices-and-plan-a-sale"></a>[Compare prices and plan a sale](planet-journal/crops-and-bids.md#compare-prices-and-plan-a-sale)
- <a name="ask-the-journal"></a>[Ask the journal](planet-journal/README.md#ask-the-journal)
- <a name="plan-the-first-move-on-your-phone"></a>[Plan the first move on your phone](planet-journal/README.md#plan-the-first-move-on-your-phone)
