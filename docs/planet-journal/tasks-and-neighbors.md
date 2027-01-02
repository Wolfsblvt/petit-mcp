# Daily tasks and Neighbor visits

## Meaning

Start with the counters you see in the game. A shared objective can give you a reason to do one activity first. Check each board separately to see what counted.

## Match daily tasks

Open **Daily tasks** from the journal for a device checklist or from a planet for that planet’s checklist. With no open goals or saved checklist, **What should I do first? → Match daily tasks** opens the guide with **Shared objectives only** on.

To enter a task without a guide, choose **Add by name** in **Daily tasks** before selecting guide results, or in **Saved checklist**. Pick a board, type the title and add a set number if you see one. **Add task** keeps earlier checkmarks and the original checklist date. Swipe left on a saved counter and choose **Remove** to drop just that counter. Removing the last one clears the list.

Search for a title, set or board. With the shared filter on, a match includes the other boards with the same objective, even under a different title. Turn off the filter to browse every task. When a task repeats across sets, select each open set separately. For example, checking off Set 3 leaves Set 4 open. The local assistant asks which set you mean if several match the same objective.

**Selected** puts shared activities first. To budget time for one, save it as a goal with your own estimate. For the next one-time Bazaar reward, choose **First Bazaar tasks** and enter your completed count.

### Save a checklist and keep it current

If you spot another task after saving, select it in **Daily tasks** and choose **Add to saved checklist**. The journal keeps your original date, tasks and checkmarks. It adds only new counters. When reviewing a saved screenshot, choose **Save confirmed tasks** to also recheck older counters with the same board, title and set. A task you typed without a set number already matches that title on that board. Confirm it directly in **Saved checklist**, or remove it first if you want to use a specific set and its listed rewards instead. **Replace saved checklist** starts over with just the current selection.

If you lose connectivity or Miracle Parade asks the phone to wait, **Daily tasks**, **Omnidex rewards** and **Season of Snowfall** can use a public table still in the phone’s cache. The view and local tools mark the saved reference with its response date. Check the current tasks and rewards in game. Reopen the guide to try refreshing it. iOS can evict cached tables. Your own saved checklist stays in the journal and keeps the reference date if you selected tasks offline.

Choose **Save checklist** to keep the selected tasks in this plan. Open **Saved checklist** from the plan even offline. In **What should I do first?** or on the planet, use **Mark done** for each board that actually counted the activity. Undo the last check there, or reopen a counter in **Saved checklist**. These buttons leave your goals and available minutes alone. Unsaved selections and the entered First Bazaar total disappear when you leave Daily tasks.

On another device calendar day, older counters appear under **Check in game**. After checking the game, tap **Confirm open** or **Mark done** for the counter you saw. The planner can use that counter immediately while the other rows keep their original observation dates. A counter confirmed since the list was created shows its own confirmation time. The app uses the device’s calendar day and leaves the game’s actual reset time for you to verify. Clear the checklist or confirm a replacement to start fresh.

### Ask about tasks in chat

The local assistant can use `add_saved_task` with `board`, `title` and an optional `set` in an open plan. Tasks entered by name stay separate from guide entries. Check the objective in game. The Keepsake budget counts only rewards from the guide.

To keep guide rewards, ask the assistant to save the matching tasks once you’ve confirmed which ones are open. `save_daily_tasks` takes an `open` list using the same board, title and set fields as `plan_daily_tasks`. If any task is missing or ambiguous, the whole request waits for clarification. Retrying a confirmed selection keeps earlier checkmarks. Public guide chat has no access to the saved list.

Ask the local assistant for a partial name like “wheel” or a set like “Set 3”. On your own plan, a task or visit answer links to **Open Daily tasks**. The phone’s `search_daily_tasks` accepts a `query` and an optional `board`. Set `shared_only` to `true` to find shared objectives with or without a search word.

Ask **What’s left on my checklist?** for the saved date, unchecked objectives, completed counters, individual confirmation times and rows to recheck. In chat, name the board and counter you confirmed in game. The assistant can use `list_saved_tasks` and `set_saved_task_done` to record its status. Replacing the list gives its counters fresh IDs, even when the same objective appears again. Ask what a Keepsake would cost after the rewards from your current open Footprints. **Compare unchecked Footprints** opens the same estimate from the saved checklist. Older and completed counters stay outside the estimate, and your balance changes only when you enter it.

If you check the same counter again after reset, tell Sprout when you checked it. `set_saved_task_done` accepts that time with a UTC offset in `confirmed_at`. A later confirmation updates just that counter even if it is still open. Repeating the same report keeps the saved time.

The local `plan_daily_tasks` tool takes an array named `open` of board and title pairs, an optional set number per entry, and an optional `bazaar_first_completed` count. The English Miracle Parade table is fetched in full. Matching stays on the device. Verify active tasks, seasonal rewards and progress counters in game.

## Season of Snowfall

Open **Season of Snowfall** to look up a Neighbor Keepsake or check a move-in invitation. The phone loads the English reward table from Miracle Parade. Enter your last completed stage, the amount still needed for the next stage and your Archiboo balance. Blank means unknown. The calculator counts a shared stage once and keeps extra copies separate. For a Travel Pass reward, report whether you have a Travel Pass or Wonder Travel Pass. If you have neither, you can compare free rewards at the same stage. **Travel Pass timing** shows the earlier sales cutoff separately from the Keepsake redemption window.

To see whether today’s tasks could cover the gap, start in **Daily tasks**. Add the open Footprints you see, tap **Selected**, then **Compare Snowfall Keepsakes**. Choose a reward and enter your progress and balance. During the season the estimate shows how much you need now and what would remain if you collected the listed rewards. The on-phone tool `plan_snowfall_keepsake` accepts the same `open` list as `plan_daily_tasks`. A shared objective on a Mingle board adds no Archiboos.

Report Starsea encounters and Bond level for one Neighbor. Turn on **Use a dated report** when the counts come from a known earlier time. A report showing two encounters and Bond Level 2 before the season ended can help you check the move-in invitation afterward. The invitation rules work offline. Sprout can check the same eligibility, including known dates from on-device picture chat. [Official Snowfall rules](https://planet.hoyoverse.com/en-us/news/168255)

Use **Export listed player records** to copy saved Snowfall reports for the selected planet. The version 26 player file keeps the report ID, source, exact time when known, and confirmed progress. Import the file into the plan for the matching UID and server, then open a saved report to budget a Keepsake or check an invitation. [Desktop transfer](../DEVELOPMENT.md#export-or-restore-a-player)

Open the guide from your planet to save a report. Confirm the progress you saw, choose **Player report** or **Screenshot**, and enter the observation time if you know it. Tap **Save progress report**. Next time, open **Saved reports** on that Neighbor’s Keepsake or invitation check. **Reports by Neighbor** also opens Keepsake progress when the reward table is unavailable. Update a correction in place, start a new report for a later observation, or forget the opened report. Recheck older balances and pass access in game. An unknown observation time leaves past invitation eligibility unknown.

Ask Sprout to save the confirmed facts or to use one of that planet’s saved reports. The play plan export in Files includes these reports. The desktop transfer preview lists them among the records that stay on the phone.

For an offline example, choose **Frost sail** on the sample planet. With stage 0 complete, 2 left on the first stage and 3 on hand, the shortfall is 7.

## Whose friendship should I raise first?

Tell Sprout “Remember that my Bond with this Neighbor is 4 now,” or open their detail in **Neighbor gift guide** and choose **Record Bond level**. Enter the level you saw in Starcove, when you saw it, and whether it came from you or a screenshot. You can save a reading using the searched name even when the public guide has no match. Open **Saved Bond readings** to correct or forget an individual reading. Record a newer reading to update the plan. If you forget it, the plan can fall back to an older reading.

At Bond 8, look for the [Friendship Flower quest](https://tooltip.gg/petit-planet/tutorials/neighbor-interactions/). Chat or give a gift to help water the flower. Check the flower in game to see how many days it has bloomed. After you record Bond 8, choose **Write about the bloom** on that Neighbor’s page to open the planet’s journal. The prompt names the Neighbor. You decide what to write and whether to save it. A Favor reading alone won’t show this prompt.

Ask “Whose friendship should I raise first?” Sprout compares the last Card roster and Neighbors with saved readings, including dated Snowfall reports. It gives the date of the reading it used. You can also give a level for the current answer. Card favor is a separate observation and may suggest whom to check first when Bond is unknown.

The shortest known route takes the fewest levels to Bond 8 for an outfit or Secret Recipe you haven’t recorded. Ask for a particular reward or for someone you haven’t visited lately. Sprout shows the next listed step and waits for you to ask for later stories. Try “What do I get from Glenn next?” even without a planet. The table has no rows for Glenn, so check his unlocks in game. The phone matches names and discoveries locally against the whole public tables. [Miracle Parade Bond Levels](https://miracleparade.com/data/bond-levels)

## Plan a few days off

Ask Sprout “I have three days off, what’s a nice bigger thing to work towards?” Your biggest saved goal comes first. She also compares your Home Rating, Omnidex counts, learned recipes and Gallery donations with the next reward, then shares the gap between your days. For a bigger house, she names the day to order it.

Tell her what you enjoy and how long you play each day. If she has no count yet, she asks for one number and uses it only for that answer. Say the date when your days off start later.

## Have a friend over

Ask Sprout “My friend is coming over tomorrow, can you help me get my planet ready?” Say a few counts, such as 11 Wildgrass and 3 Violets, or use your saved bag. Sprout lists what you can spare after your goals and learned dishes, and checks the materials for a Friendship Surprise Box. She names one spot to catch together. On-device Sprout can also suggest places to show from the pages you let her read.

Going to their planet? Ask “I’m visiting a friend tonight. What should I bring?” Name their galaxy if you want a spot to catch together. The limits come from community guides, so check them in game. Counts you give for this answer stay in the conversation. [Trading and gifting](https://miracleparade.com/guides/trading-and-gifting)

Want to give one particular thing? A flower is a supported direct gift when you are together. For another held item, use the give interaction only when the game offers that item for that person. Neighbor gift wrap is for in-game Neighbors, not a way to pack a chosen item into the player-to-player Friendship Surprise Box. The box’s contents are random, so you cannot put your own furniture or clothes in it for your friend. A Welcome Gift Stand is on your planet for your own guests; it is not the Gift Table where a visitor leaves a box for the host. If your friend’s Gift Table is missing, ask them to check the Memo task **For a Brand-New Planet Station** and the station’s rebuild. Until their table appears, you can still hand over a flower in person.

The player-to-player distinction and unlock route are described by [GameNavi](https://gamenavi.net/petit-planet/guides/friendship-surprise-box/) and the [illustrated Japanese gift guide](https://petitplanet-guide.com/friend-gifts/). [GameWith’s gift guide](https://gamewith.jp/petitplanet/588147) covers gifts to in-game Neighbors, a different system from giving another player an item.

Try “What’s the most special thing about my planet?” with on-device Sprout. She answers with places you named and your own words. Pages kept private stay out.

## Who moves in next?

Treat moving in as permanent. Check Starcove and a free slot in game before choosing. Open **Neighbor gift guide → Who moves in next?** or ask on-device Sprout “Who should I invite next?” You can start without a planet. Try a favorite or a skill you want. Choose a Neighbor to see their meeting route, perks, Bond Memos and house preparations. A listed purchase is a decoration example. Co-build costs come later. [Invitation guide](https://miracleparade.com/guides/inviting-neighbors)

The last dated Card with a roster shows whose names appeared. **Not seen** means the name was missing from that display. Check Starcove for the current residents. Move-in and gift plans use the newest saved Bond reading for each Neighbor. Use **Record what I saw** to enter a galaxy or an observation of Bond or Starsea encounters. Give the time you saw the counts and leave unknown counts blank.

Say “Remember that I live in Hexia” to on-device Sprout or record your galaxy in this guide. Sprout uses it for catching, earning Dough and checking trees before an islet trip. A galaxy you name for one question comes first. Otherwise Sprout uses your saved choice, then an exact galaxy name from the latest reading. Cloud chats can use your saved choice. They receive readings with the planet and galaxy names removed.

Check Bond 3 for the ordinary invitation. For Snowfall, also check whether you met twice in the Starsea and reached Bond 2 within the season. A report made afterward can still tell you your Bond level today.

Tap **Save move-in goal** or ask Sprout to keep your choice. Reopen the goal in your play plan to check what’s missing against the latest records. The goal and reports travel in the play plan backup you choose to export. The phone reads whole public tables using the game language. Move-in tools stay on the device. Offline, the guide can use dated public tables still in the phone’s cache. When a table is missing, your saved choice and reports remain available.

## Plan a Neighbor visit

If Manna walks past, open **Almanac → Quick gifts** and tap **Manna**. A white flower is easy if you already have one blooming. With two spare fruit, you can make tea in the pot instead. **Switch Neighbor** changes the advice without starting a plan. The first suggestion also appears in **Neighbor gift guide** as soon as the name matches.

In **Ask Sprout**, ask what to give one clearly named Neighbor, such as “What should I give Manna?” or “Was kann ich Manna schenken?” The offline answer shows the first pick, how to get it and the tradeoff, then opens that Neighbor’s **Quick gifts** page for alternatives and your note. Check your supplies and gift availability in game; the suggestion does not inspect your bag or today’s eligibility. On a sample planet, the answer is labeled as sample guidance.

Use **My note** to remember something Manna mentioned and the day you heard it. You can edit or remove it later. The Almanac keeps device notes. For a planet-specific note, open **Quick gifts** under **Cook and give** on that planet. Adding a note leaves your chat, gift and quest records alone.

Preparing a round? Choose the skewers for Manna, Dorjelang and Msafiri. **Review gift prep** shows three servings, six fruit and the oven you unlock at Chef Level 4. It keeps pot recipes separate and leaves your bag and notes alone.

One Wildgrass is already a favorite for Medowlyn. [Wishing Star Wrap](https://petitplanetdex.com/guides/idea-cards/cards/wishing-star-wrap) costs ten Wildgrass and one Broken Wood to craft. You can wrap a gift from your bag for [extra Bond](https://tooltip.gg/petit-planet/tutorials/neighbor-interactions/) if you have the supplies.

Turn on **Lowest favor first** on the first-move screen to suggest an extra visit using the levels on the last card with a roster. Ties follow visit history. Unknown levels come last. Your scheduled goals keep their order. The choice carries into a question about this visit and into **Plan Neighbor visits**. In the full round, the order also decides which planned gift gets a scarce item first. You can ask Sprout for the same order in chat. Your saved goals and counts stay unchanged.

Try it offline on a fresh sample planet. Cove Friend comes first by name. Orchard Friend has a recorded zero and Cove Friend has no reported level. Turn on the switch and Orchard Friend moves to the top. Mark that visit and Cove Friend comes next. Undo it to restore the round.

**Gift clues** shows broad tastes for ten Neighbors, along with two community sources and the date they were compared. Try asking the assistant about Heyu’s favorite colors. A clue can give you an idea to try in game. Only individually listed favorites qualify for automatic bag suggestions. [How the guides are compared](../source-coverage.md#gift-categories)

Type a name in **Neighbor gift guide** and tap **Find Neighbor**. For a clear match, the guide lists the gifts that Neighbor loves above the link to their page. That page opens with the loved gifts too, and includes a source wherever the item’s public entry lists one. The guide still has bundled clues for some Neighbors when individual listings are unavailable or you want to try something unlisted. The phone matches your search words against the public catalogue on the device.

Open the Neighbor and choose **Compare possible gifts**. Search for a public item name, then add the items you want to compare. Their individual reactions and any catalogue traits, such as color, material or ingredients, appear together with the dated gift clues. Remove an item when you are done. An unlisted reaction stays unknown. Comparing does not change your bag or saved visit. On the sample planet, try Wheat and the fictional Sample scarf to see both outcomes offline.

On a saved planet, open **Resident roster** to see who appeared on its most recent card with a Neighbor list. The source and date appear beneath the names.

After you tap **Read this card** (called **Review this card** in earlier builds), check the resident names before saving. The journal matches each displayed portrait with the card’s reported favor level on your device. It discards the portrait address. **Favor 0** means the card reported zero. A name alone means the level was unavailable or the match was uncertain. You can compare changes when both cards report a level for the same name. A level tells you nothing about today’s visits or gift deliveries.

The roster works offline and identifies any entries the card left unnamed. Tap a name to open the gift guide with the search filled in. **Find Neighbor** checks a public list on your device. You can also choose **Which Neighbors were listed?** in **Ask about this planet**. A newer reading with only a resident count leaves the dated list available.

When two dated cards for that planet include rosters, the roster also shows newly listed names, names no longer listed, and how many entries had no name on each card. Ask **Who changed on my resident list?** for the same comparison. In chat, give a date and time zone to compare with the last roster saved by that point. A card without a roster says nothing about who was there.

On your planet or in **What should I do first?**, tap **Mark visited today** beside a suggested Neighbor. You can undo that visit right there, even after the last stop. To correct another visit, open **Plan Neighbor visits** from the roster or the first-move screen. The round suggests a listed Neighbor with no recorded visit first, then the least recently visited. A Neighbor you mark today leaves today’s suggestions. Undoing that mark restores any earlier visit history. Today follows the device calendar. Visit marks stay on this planet in this journal. On-device chat can read the round and record or correct a visit when you ask.

After marking a visit, choose **Add a note to today’s visit** in **Plan Neighbor visits** to keep a few words about it, such as what they asked for. The round shows your latest note under that Neighbor. You can also tell Sprout “I visited Heyu. Note that the blue kettle came up.” Later, ask “What did I note about Heyu?” and Sprout reads your visit notes with `list_neighbor_visits`. Leave a note empty to remove it. Undoing today’s visit removes its note too. Tell Sprout “I visited Tika yesterday” to keep a day with the time unknown. Exact visits and notes travel with the portable player file. Day-only reports travel with the play plan backup.

Open **Neighbor chats** from your planet or **Check daily chats** from the visit round. Choose your game server or enter the next reset shown in game. Use the dated roster or type the names you checked in game. The list shows who has a confirmed conversation since reset and where the timing needs checking. Record a chat when you’ve had it. You can give a time or just a date and choose **Screenshot** for facts you read on a picture. A date which spans the reset leaves that chat’s timing uncertain. Visit marks and gifts are separate from chats. [Daily chats and Bond](https://miracleparade.com/guides/neighbor-gift-guide)

Tap a report under **Chat history** to correct it or forget it. Ask Sprout “Who should I chat with before reset?” to check the same reports. Chat history travels in both the play plan backup and the desktop transfer.

Open **Neighbor requests** from your planet or visit round. Record the objective, status and any title you saw, then open the saved play goal to set a priority and time estimate. From a published Neighbor Memo, **Report my current objective** fills in the reference title and an unambiguous Neighbor. Enter what the game actually asks you to do. The saved report keeps its source and any known observation time. You can reopen a named Memo for its prerequisites, and Sprout can surface the saved objective in your visit. [Published Neighbor requests](https://api.miracleparade.com/v1/datasets/neighbor-requests?langs=eng)

Finishing a play goal checks it off in the companion. To report a change in game, use **Update report** and choose the status you confirmed. If the in-game Bond bar is full, check the open Bond Memo before spending a gift to gain more Bond. The play plan backup preserves request reports and their local goals. The desktop transfer carries the game report. Importing it into a matching planet creates a goal for a new request and preserves an existing goal’s local status and estimates. [Bond and gifting reference](https://miracleparade.com/guides/neighbor-gift-guide)

### Plan gifts for Neighbors

Choose **Plan gifts for the whole round** from the planet’s Neighbor gift guide or its resident visits. Confirm when the gift round started if you know it. Use the saved roster or enter the names you checked in game, then set aside items needed for other plans. The guide uses one bag for every stop and shows swaps, cooking options and gifts you already reported. If only a date is known and it overlaps the round start, check that gift in game before packing.

If a Card is dated ahead of your plan, check its observation time. For a gift round, the guide uses the latest available roster for this planet. You can enter names you confirmed in game even if the only roster is dated ahead. The later Card’s favor levels stay out of the order until its time arrives.

If a later gift may have used a counted stack, the round can suggest a learned dish whose ingredients still fit. For a stop without a ready gift, the guide can specify which favorite to recount. The old count limits how many stops can share those possible gifts. Recount suggestions stay out of the packing list and the cooking budget until you check the bag.

Under **Check whether a gift is still needed**, the guide can suggest what to bring or cook from the bag left after planning the other stops. These are possible gifts. The packing list covers the stops already in the round.

When the catalogue leaves the choices incomplete for a graded gift ingredient, the round shows the recipe and the grade to check in game. Its ingredients stay available for confirmed gifts. A counted item from a complete list of qualifying ingredients can still cover the recipe.

After giving a gift in game, tap **Record a gift I gave** in the Neighbor’s guide or record it from their stop in the round. Choose **I only know the date** when the time is unknown. A gift report leaves the bag counts and visit checkmarks untouched. It can flag a count for recheck. You can also ask Sprout to record, recall, correct or forget a gift. For clothes, open **Clothing gifts, outfits and dyeing** to see how the daily gift differs from suggesting an outfit or changing a color.

Open **Resident birthdays** from **First move** or **Resident roster** and choose the in-game date. A birthday on that date offers a visit stop. Marking or undoing it updates the same device-day report as **Plan Neighbor visits**. A visit leaves any gift goal open until you finish it. The next seven days include that date. The phone matches the dated names locally against the English Miracle Parade calendar. Missing birthdays and uncertain names appear separately. The local assistant can use **plan_resident_birthdays** with the same starting date.

Tap a birthday to choose a gift, then return to **Resident birthdays → Check birthday gifts in my bag**. The week counts one item for each open birthday gift, earliest birthday first. If two friends want Wheat and you have one, the later gift needs another. Marking a visit keeps the gift in this check until you finish the goal. The check leaves counts unchanged. Other recipes and gifts are separate unless you add them in the bag view.

Try it offline on the sample planet. Open **Resident roster → Resident birthdays**, choose **Orchard Friend** on January 5 and save **Wheat**. Go back, check your birthday gifts and record one Wheat. The week now shows that you have counted enough. On your planet you can also ask the assistant “Whose birthday is coming up, and have I counted enough for their gifts?” Give it your in-game date.

### Pack a round

In Sprout chat, try “What can I bring everyone for Gifts for Neighbors? Keep two oats for tomorrow.” Give your game-day or round start and its time zone. Sprout compares the saved roster, gifts you reported giving and one shared bag. It can suggest an individually listed favorite or a dish you’ve marked learned, with ingredients kept for other open goals. A suggestion based on dish type remains a possibility to check in game. If you ask for a different gift, treat it as a swap for one stop, then check the in-game task counter after giving it.

When the only learned dish that fits a stop needs ingredients another stop's dish already uses, Sprout still names it as one you could cook and says which stop it competes with. Your counted bag covers one of the two, so choose which stop gets it. Nothing is set aside for the second one.

Give the game server or the next reset shown in game to check saved **Gifts for Neighbors** counters against that game day. Sprout shows the individual Footprints or Starter Footprints sets you reported open or done. It asks you to recheck older screenshots and those without a capture time. A custom round start only filters gifts.

In **Plan Neighbor visits**, tap **Check gifts for this round** to compare the remaining stops with one bag. If two Neighbors need the same gift and you counted only one, the first stop gets it in the preview. You can update your counts there. Marking a visit takes it out of the round without deducting an item or finishing the gift goal. Undo brings it back.

The round matches a displayed name to one open gift goal, ignoring letter case. If several goals match, it flags the stop and leaves those gifts out of the check. **What should I do first?** keeps gift visits in your timed plan so a skipped visit or one that won’t fit can’t come back as an extra suggestion. If you’ve already reported a visit today, the scheduled gift still appears with a reminder that it’s open.

### Who would like this?

Open **Almanac → Who would like this?** or the same page on a planet or in **Neighbor gift guide**. Choose an item under **From your bag** on a planet, or enter its name and tap **Find Neighbors**. If several items match, choose the one you mean. A saved roster puts your Neighbors first. Check each reason for an exact listing or a trait clue. A missing reaction stays unknown.

The page uses Sprout’s gift comparison. Only whole public tables are requested. Your bag, roster and search stay on the phone. Offline, the page shows the date of the saved reference it used. Try Wheat or Plum Lantern on the sample planet.

Start from the item instead of the Neighbor. Ask Sprout “Who should I give my strawberries to?” and the local tool `find_who_likes_item` lists who loves, likes or dislikes it, and why. The reason is either an exact gift listing or one of the Neighbor's published traits that the item has, such as a red fruit or a dish with fruit in it. The two are shown apart. A Neighbor who likes one thing about it and dislikes another is mixed, and one with no listed reaction is unknown rather than neutral. Shopkeepers are left out.

On a planet, the Neighbors on its saved roster come first with their dated Card favor. Tell Sprout your game server or the next reset to see who you already reported a gift to this game day. Give the item name as it appears in your game. Sprout uses that language for the names in its answer. English names and English plurals work too, and a name that fits several items comes back as a choice. The phone reads the public Neighbor list, the name index and the item's whole table, so Miracle Parade never learns which item, Neighbor or planet you asked about.

### Choose a gift

Open **Neighbor gift guide**, enter a Neighbor’s name and select a match to see their listed birthday and gift reactions. You can also ask on-device chat what to bring them. The app looks up public catalogue entries and resolves the listed gift IDs to names. Conflicting reactions appear together. A gift missing from the catalogue has an unknown reaction. Check your bag before setting out.

Choose **Variety-first** for a stocked favorite that differs from your last gift, or **Surplus-first** when you’d prefer to use the bigger stack. Both choices appear when the saved counts and gift history support them. The guide keeps the supplies already needed by other open gift visits and known recipes in the comparison.

**Explore cooking alternatives** compares published dish types and required ingredient labels with Neighbor category clues. Filter to learned recipes if you want to use your dated recipe book evidence. Category matches keep the individual reaction unknown, and any matching avoidance clues remain visible. Open a dish for its recipe and packing plan.

Ask Sprout what you can cook for one Neighbor. Tell it what to keep for dinner or another visit. If you’ve promised more than you counted, the gift check shows how many are missing. If the count is unknown, it asks you to check the bag. Sprout compares ready gifts and cooking options against the same bag after those reserves and the supplies needed by open gifts and recipes. It checks your saved cookware reports for both listed favorites and category clues. If you reported a locked appliance or your reports disagree, Sprout shows the warning alongside the ingredient counts. A later report can confirm that you have the appliance.

When you open the guide from a planet, the phone compares loved and liked gifts with that planet’s dated counts. It allows one item for each other open gift visit, including visits outside today’s schedule. It suggests a spare loved gift first, then a liked one. Replacing a gift for the same visit only needs one item. The guide also tries each open recipe at its saved batch using known ingredient quantities. With four Plums for a tart that needs two Plums and two of any fruit, keep all four. Count a Berry that can fill a fruit slot and you can give away one Plum. Check grades, missing ingredients and larger batches separately. A stack you may have used for a completed goal needs a recount before it can lead the suggestions. A zero count and a missing count appear separately. You can also ask the local assistant “Which of their favorites have I already counted?” Neither lookup reserves anything.

Tap the suggestion or use **Gift to bring**, then **Save gift visit** to put that visit in the plan you opened. Changing the gift for an open visit preserves its priority and time estimate. Once you finish the visit, you can plan another. **What should I do first?** includes the selected gift when the visit fits. The gift, catalogue reaction, date saved and source remain available offline in the goal. The local assistant can also look up a gift, save the visit when asked, and read it back from this plan.

[Check gifts against your bag](cooking-and-crafting.md#pack-gifts-and-several-recipes).

Tap **Count** or **Update count** beside a favorite to record your whole stack, even before you choose a gift. You can enter a number or review a screenshot. Zero means you checked and have none. **Forget this count** returns the stack to unknown. You can also tell the local assistant how many you have with `record_neighbor_gift_count`. Counts apply to this planet’s bag for gifts, recipes and matching market grades. Counting alone never saves a visit.

To try this offline, open **Explore a sample planet → Resident roster → Plan Neighbor visits → Gift guide for Cove Friend**. Tap **Try a gift for Cove Friend**, choose **Wheat · Liked** and save the visit. Go back to the round, open **Check gifts for this round** and count one Wheat. Return to the guide and try Orchard Friend. Your only Wheat is already planned for Cove Friend. Count one Plum Lantern under **Liked** to see a spare gift you can choose. These preferences are fictional. The practice bag also supplies the sample recipes.

## Memos and unlocks

Open **Memos and unlocks** to browse feature requirements or search by title, Neighbor name or catalogue ID. The phone downloads the English Miracle Parade quest table and filters it locally. A story may span several stages. Check the current objective in the game and edit the suggested note before saving a goal. Opening the guide on a planet saves to that planet’s plan. The main guide uses the device plan.

To try it offline, open **Explore a sample planet → Memos and unlocks** and plan the Orchard ferry. Two sample Memos share the required title. The guide keeps both clues visible so you can choose the relevant step.

## Before the daily reset

Open **Daily tasks → Plan before reset** or start from your **Saved checklist**. Choose the game server or enter the reset time shown in your game. You can add the snowman figures you know and set minimum crop counts to keep before considering a sale. The plan reads the selected planet’s saved checklist and bag, then puts the earliest deadlines first. On a planet with a saved roster, it also names the Neighbors with no gift reported since reset. Check who is there and who can still take a gift. At the same deadline, a confirmed action comes before a check, such as counting free snowman spaces. If a saved bid has expired, open **Home crop bids** to check the display and run the plan again.

The [snowman guide](https://tooltip.gg/petit-planet/guides/snowman/) lists three builds per day and eight snowmen on the planet at once. If you have seven standing and two open snowy spots, there’s room for one more. Cleaning up an old snowman frees a place while today’s used builds stay spent.

If you enter a reset time with an unknown server, the plan can still show your local reset deadline. Enter the date shown in game to see the featured crops and their published times. Choose a server to see which rotation is current and when it changes in your local time.

An imported crop count can enter the sale estimate as soon as the public catalogue identifies its exact market grade. The estimate uses its original date and keeps supplies for selected recipes and gifts. Counts whose grade is unresolved get a check before pricing. They stay in your bag as recorded.

If a count is dated after the plan, check its time before packing gifts or selling. The gift round and both sale checks leave that stack out of the estimate until its observation time arrives. A gift dated ahead stays in your history with a note to check its time. Until then, that Neighbor stays in the round.

If a Footprint offers Archiboos, the planner uses the earlier of reset and the end of Snowfall. Confirmed daily tasks stay in the plan after the season closes, with reset as their deadline. Check any counters from another game day, including those you marked done. Sprout shows the title and set for a supplied counter that needs a fresh check.

Ask Sprout what to do before reset, and give the game server or the time shown in your game. It uses this device’s local time unless you ask for another time zone. On an open planet it reads your saved Footprints, bag counts, dated roster and gift reports. Footprints need a confirmation from the current game day. Sprout keeps supplies for open recipes and gifts and flags stacks that need a recount before pricing the surplus. Tell it which crops to keep, or give your own checklist and the quantities already free to sell. Also share today’s snowman builds and placement space if you want to check snowman rewards. The local tool `plan_before_reset` orders the actions by their deadlines. The saved Starmigo bid, featured-crop rotation and daily reset each have their own clock. Snowman space is separate from today’s used builds. The answer keeps possible Pure Snowflakes separate from Footprints’ Archiboos. [Game clock and market schedules](https://miracleparade.com/guides/daily-reset-time) · [Snowman limits](https://tooltip.gg/petit-planet/guides/snowman/)

## Web check-in rewards

For your account, open **Web check-in rewards → Check my HoYoLAB status**. Use the Planet Card page to sign in, then tap **Review check-in**. Check the time, status and number of rewards claimed. **Save and check next reward** replaces the previous reading on this device and loads the public sequence. The estimate uses the saved count only when the month matches. Around a month boundary, check the event directly. The journal never claims rewards.

If you already [exported readings from a collector](../DEVELOPMENT.md), choose **Web check-in rewards → Import web check-in** and select the full readings JSON. Compare its date, status and claim count with the saved reading. **Cancel import** keeps the existing reading. Saving uses only those three fields, even if the file also contains planets and shops. The journal and offline answers mark the source as an import. Tap **Read this month’s rewards** to estimate what comes next.

Single-planet exports leave out account data. Importing progress or a shop never changes the check-in. Keep the full file private. Forgetting the saved check-in leaves the original file in Files.

On the device plan, ask **Did I check in on HoYoLAB?** for the saved result offline. The answer describes the time of the reading. In personal Sprout chat, ask “Check whether I’ve checked in today.” The live operation reads the currently signed-in HoYoLAB account and can use the returned claim count to estimate a reward. It leaves the last reviewed saved reading available for offline use. Review again to save a new account reading. For a particular item, ask “How many web check-ins until the next tea?” The assistant can use the current count or one you supply. Sample plans, individual planet plans and guide-only chat have no access to the private account reading or live status.

HoYoLAB supplies no planet ID with this status. Before switching accounts, use **Forget saved check-in** or **Options → Clear game website sign-ins**. Earlier chat answers are separate.

Open **Web check-in rewards → Read this month’s rewards** for the public [HoYoLAB web event](https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=e202611201450041&biz=planet). Enter the number of rewards you’ve claimed this month to find the next one in order. With **Explore sample rewards**, enter 1 to see the tea at claim 2. Choose **Sample plum** under **Find a reward** to see how many more check-ins it takes to reach the next plum at claim 4. Clear the count to see the first occurrence. Your selection stays on this screen. The local tool `get_web_check_in_calendar` accepts optional `days_claimed` and `reward` (English name) in chat. The calendar cannot tell whether you’ve checked in today. Use **Open official web check-in** to see your account on HoYoLAB.

[Planet Journal guide](README.md) · [Plan a visit](README.md#plan-the-first-move-on-your-phone)
