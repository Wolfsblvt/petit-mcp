# Private ChatGPT connection

## Meaning

The private HTTP origin is a single-player MCP server for an operator who controls both the host and a Cloudflare Access application. This is a development deployment contract. The community service will need its own account linking, user isolation and support.

## Check connection and freshness

Ask “Are my planet and market readings current?” The **Reading status** card shows the last saved date for the complete Planet Card, Starmigo home shop and HoYoLAB web check-in. Open **Reading details** for partial snapshots, per-section dates, market shelves and visiting boards, and the most recent recorded attempt for each source.

When the collector offers a refresh action, choose the source you need. The card checks saved reading dates afterward and reports whether new readings were actually confirmed. **Check saved readings** checks the dates without requesting another refresh. If sign-in is required, follow the collector's reconnect instructions and check again after signing in.

If the journal has a newer reading than the last failed attempt, the card shows **Newer reading saved** for that source. You can still see the earlier attempt in its details.

## Remember an attached screenshot

If your private connection exposes `remember_journal_attachment`, attach one PNG or JPEG and ask “Remember this picture. I moved the bench to face the sunset.” Give the planet if the memory belongs there. Otherwise the assistant can use the personal journal. The save receipt identifies the connected server's single-player journal and the saved page ID. In a fresh conversation with the same connection, ask why you moved the bench and request the original picture.

The private HTTP server advertises `remember_journal_attachment` with the [ChatGPT file input contract](https://developers.openai.com/plugins/reference#file-apis). It reads the temporary HTTPS link directly from `files.oaiusercontent.com`, with no redirects. The server bounds each download to 20 MiB in memory. It keeps the original bytes, including any embedded metadata, with the selected words. It discards the temporary link and file ID. Use a cropped or redacted copy if needed.

The HTTP test saves against a simulated file service, closes the session and opens the original again through a new session. A live client may supply a different host, omit the file or be unable to display the returned MCP image. If a save reply is interrupted, look up the exact page ID in the same journal before reattaching. If the page is absent and the link expired, attach the picture again with the same page ID. If the route is unsupported, use [local capture](DEVELOPMENT.md#recall-a-picture-in-a-fresh-conversation) on the machine with the journal. A caption alone cannot recover the original.

Ask “Show me my old bench page with its picture.” In a compatible MCP App, the card shows the title, date, your words and the original. Use **Next picture** to browse the rest. In a text-only chat, the assistant can share the page's words and date and point you to the journal for the picture.

Ask “Save this just for me” to save with assistant recall off from the start, or “Hide that page from yourself” for a page you already kept. **Keep just for me** on the card also turns recall off. Your page stays on the connected private server. This chat may still contain words and pictures it already received. Read the page, copy its original or allow recall again through the [local journal commands](DEVELOPMENT.md#recall-a-picture-in-a-fresh-conversation) on the server's state directory. A native journal kept on the phone stays on that device unless you separately share it. The inline card has been exercised in a compatible-client fixture. Actual ChatGPT rendering, permission prompts and picture delivery still need a live client test.

### Add a picture to a page

Attach a PNG or JPEG and say “Add this picture to my River bench page.” The picture goes after any already there. Your words, the date and any goals linked to the page stay with it. If the page is full, the assistant tells you. Opening the page or making a new book shows the new picture. You can also choose it by number for a postcard.

### Take a picture off one page

Ask “Take the second picture off my River bench page” or attach a PNG or JPEG and say “Use this instead of the second picture on my River bench page.” Check the page and the picture the assistant names, then say yes to that exact change. If the page changed while you were deciding, review it again.

Both voices, any correction, and the save date stay on the same page. Other pictures stay in order. If removing the picture would leave an empty page, keep it or supply a replacement. Pages kept just for you stay out of reach from chat.

You can't undo this from the companion. If books or postcards that used the page are still waiting, the assistant names the files and any download links it withdraws. Make another book or postcard to get the current pictures. Copies in other pages, earlier conversations, on your phone, in backups or in files you already saved stay where they are.

## Remember why you made a goal

Ask “Save a goal to move the bench from that page about the pond.” Your assistant finds the page with `search_journal_pages` and passes its `scope` and `entry_id` as `journal_page` to `save_goal`. Give the goal its own title. The reason stays on the page.

Later, ask “Add today’s page to my bench goal.” Use `edit_goal` with `add_journal_page` to keep it in the story. When the goal is done, say “I finished the bench, keep this moment in my journal.” `finish_goal` takes the new page as `journal_page`, so the story ends with it. Asking “Why did I want this again?” brings back the original and later pages through `list_goals`, including corrections. Use `remove_journal_page` to take one out of the story while keeping it in the journal. Private, withdrawn and forgotten pages disappear from the goal’s answer, including their titles.

## Take back a deletion

“No, bring that goal back” uses `undo_goal_deletion` with the goal’s `id` and the `undo_id` from `delete_goal`. The original note, bookmark, finish date, look and other saved details return. The journal reconnects available pages in order and reports how many links it skipped. A withdrawn or forgotten page stays out.

For a forgotten collection entry, use `undo_collection_forget` with the original planet’s `uid` and `server`, the `entry_id` and the `undo_id` from `forget_collection_entry`. The original observation time and note return with it.

Each receipt works once in the same journal. Saving a new record under that identity retires the receipt. A stale or missing receipt returns `not_undoable` and leaves the journal alone. Player exports and journal backups omit the deleted records and their receipts.

## Forget my planet

Ask “Forget my planet and keep my journal pages.” The assistant uses `preview_forget_planet` to show the UID, server and counts for **Delete this planet**. Read what will go and what will stay, then say yes to that list. The assistant passes the reviewed revision to `forget_planet`. If the selected records changed, review a fresh preview. There is no undo.

This removes saved readings and rosters, the planet name and galaxy, bag counts and Dough history, collection and recipe records, cooking and donation marks, Neighbor and crop reports, the planet’s task board, goals with a setup for this planet, and their saved undo copies. General goals and preferences, personal pages and tasks, shop and price records, and other planets stay. Pages and their original pictures stay unless you specifically ask to include them. If you include pages, links to those pages disappear even when the goal itself stays. The receipt counts the small markers that stay so an old save cannot bring back pages you took back or kept just for you. The markers store page identities without words or pictures.

The planet disappears from the saved list once its recallable pages are gone. A signed-in game account can still show the live planet. A new HoYoLAB or collector refresh, an import or a backup restore can save readings again. Stop the collector and sign out of HoYoLAB to prevent new automatic readings. The companion withdraws waiting books, postcards and links that contain a deleted page, including books made from several journals. Files you already saved, backups, the phone journal and earlier conversations keep their own copies.

For just the saved Planet Card and Battle Chronicle readings, use `forget_planet_readings`. For one bag count, use `forget_ingredient_count`. To remove only a name or galaxy you told the companion, use `forget_told_planet`.

## Take me somewhere

Ask “Take me somewhere. I have fifteen minutes and want to unwind.” `suggest_journal_outing` returns a hint first. Ask to see the outing for the idea, the page or open saved clue behind it and why it came up. `next_reroll` tries another idea with the same mood and time. “Somewhere I haven’t thought about in a while” starts with the place your pages have been quiet about longest, or an old page when none names a place, and says when you last wrote about it. The suggestion reads only recallable pages for the chosen planet or the personal journal, plus open goals with a `hint` clue. It never reads prices or bag counts, so “No farming tonight” holds even when prices are excellent. An empty journal still works.

Starting an outing saves nothing. To keep a memory afterwards, the assistant passes the outing’s place to `remember_journal_page`. Pages on this server can carry a `place`, which search matches, full backups preserve and phone packets carry into the journal on the phone.

To keep a decorating plan or sketch, ask the assistant to save it as an idea. A private companion built from this source accepts `page_kind: "idea"` on `remember_journal_page`. When the phone copies a finished idea, it carries `"idea_done"`. Ask what you wanted to try at a place to search with `ideas_only: true` and the saved `place`. The history and outing tools use memories. For a book, find the sketch by its title, place or words with `search_journal_pages` and `ideas_only: true`, then pass the matching `entry_id` in `pages_in_order` in the order you want. An idea appears only when named in that exact selection. Private pages remain outside assistant recall.

## Revisit a place

Ask “How has my river bench changed?” or “What did I want to try there?” `revisit_journal_place` lists named places and returns their memory timeline, saved ideas, and open goals as separate evidence. A place with only a saved idea can still be found. Ideas stay out of memory counts and event timelines; their saved date says when the plan was written, not when it happened. Picture comparisons use memories only. With pictures on two memory pages it names the first and latest, so the assistant can open both and compare what is visible. A correction replaces the words it corrects. Private pages stay out of recall and counts.

## What can I catch, and who would like this?

Ask “What can I fish in winter, and where?” `find_what_to_catch` lists the creatures by kind, season, in-game hour, weather, region or habitat, with where each can be found and its catch notes. Ask “What disappears when winter ends?” and `gone_next_season` keeps only what no part of the next season lists, with catches that need rain or snow first. With your planet it separates what you have discovered or donated from what is new to you. A creature you never marked stays unknown. The answer never includes catalogue descriptions, and a creature you saw and want a hint about goes to `narrow_creature_sighting` instead.

Ask “What can I catch right now?” with `planet_hour: "now"`. The hour comes from the planet's game server, from the only saved planet, or from `game_server` (`america`, `europe`, `asia`, `tw_hk_mo` or `heart_of_luca`). `server_clock` gives that hour and when the creatures change. If the server is unknown, the answer asks for it and assumes no hour. Without an hour the whole list comes back, and `out_now: false` marks what isn't out at the moment. The 06:00 and 18:00 hours stay unconfirmed. `plan_earn_dough`, `plan_friend_visit`, `plan_creature_outing` and `plan_starsea_voyage` take “now” too.

Ask “Which fish am I missing that I can catch together tonight?” Use `same_spot: true` with `kind: "fish"`, `planet_hour: "tonight"` and the planet if known. The best spot comes first. The tool counts distinct wanted or undonated creatures with a shared published window. With no matching needs it ranks unmarked creatures separately.

Ask “Who should I give my strawberries to?” `find_who_likes_item` shows who loves, likes or dislikes the item and why. Your planet's Neighbors come first with their dated Favor, and a game server or reset time adds the gifts already reported today. Your bag, roster and marks stay on this server.

## Help me decorate

Ask “I want to decorate my house in a cozy cottage style, what should I get?” `plan_decorating` reads how the player wants a room, the house or the garden to feel, in their words, and suggests a few furniture sets and pieces. Each suggestion says why it fits, such as “10 of 12 pieces are wood” or a set name that matches. That reason is the companion's reading and is shown apart from what the catalogue lists. “Something with cats” finds pieces with a cat in their name. Add a place, kinds of pieces, a size such as `2x2` or a budget in Dough, Footprints or Bazaar Jelly when the player names one.

Open a set with `set_name`, or name pieces, to see each piece with how the catalogue says to get it, its colours and materials, and its shop prices with their currency. A piece without a shop listing has no price, and a buy value without a currency is not shown. Pass `have` with the pieces the player owns and the list shrinks to what is missing. An unclear name returns choices. Set `home_rating` without a style to get everything the rating counts and the points for each star level. With a look, it shows where the look would stand on the public Home Rating criteria; style is never counted because the catalogue lists none for any piece.

To keep the look, pass `look_draft` as `look` to `save_goal`. Later, `plan_decorating` with `goal_id` opens the same pieces again and adds anything else the player now has; save the new draft with `edit_goal`. The tables are read whole, so the player's words and owned pieces never reach the public reference. Full backups use `petit-player-v29` when a goal has a saved look or a recorded finish date. Restoring the backup keeps the date for your weekly recap.

## Keep up with what I just did

Say “My friend gave me 3 strawberries, add that to my stuff” or “I picked 12 wheat and used two eggs.” `change_bag_by_name` takes every item in the sentence by the names players use, changes each saved count and says what each stack is now, so the assistant never does the sum. A plural such as “pumpkins” is read as “Pumpkin”. Any other name must match one item exactly; otherwise it comes back as a question and nothing is saved for it.

A stack with no saved count stays unknown, because there is nothing to add to. The answer says a count is needed, and the assistant asks how many the player has. A use larger than the saved count is not saved, and the answer says what the count is. If a Neighbor gift was reported after that count, the answer flags the stack for a recount. Adding more keeps the earlier count's date, so later plans still ask for that recount until the gift is taken out or the stack is counted. Each change carries the assistant's `change_id`: repeating the same call returns the first answer and leaves the bag alone, and a reused ID with different items is refused.

`undo_bag_change` takes a mistaken change back once. Each stack returns to its earlier count and date, including a screenshot reading. A stack counted or changed since is left as it is and listed in `left_alone`. The same `change_id` never applies again. Change records only exist so repeats and take-backs are safe. They stay on this server and are not part of full backups.

## Tell me my week

Ask “What did I do on my planet last week?” `what_did_i_do` answers for any stretch the player names, from `since` up to but not including `before`. When no dates are named, it covers the last seven days. The answer includes journal pages and the places they name, gifts and Neighbor visits, cooking reports and learned recipes, museum donations, discoveries, goals marked finished, and how the profile moved between the last saved readings at each end of the stretch. It uses the planet's journal and the personal one, and the player's only planet when none is named. For a busy season, the answer shows a few entries from its first day to its last and counts the rest by month. Ask for everything from one month to hear it in full.

Each entry says whether its date is **when it happened** (the player said so) or **only when it was written down**: a saved mark or reading says the state was seen then, not when the thing took place. What was never saved appears under `nothing_saved` in plain words, and the assistant is told not to fill it in. Private pages are left out and not counted. Goals carry a finish date from the moment this version first saw them finish; earlier finished goals are counted as undated and are never placed in a stretch. A busy stretch shows the first entries of each section with `see_more`. Call again with that `section` and `offset` to read the rest.

## Share an invitation

`make_traveling_invitation` and `open_traveling_invitation` use the phone’s invitation file format, so a card made on either side opens on the other. A ChatGPT attachment opens through `open_traveling_invitation_attachment`. It accepts the `.json` file from the same file service as pictures, bounded to 256 KiB, and keeps neither the link nor the file. The assistant presents received text as the sender’s words. None of these tools reads or changes the journal.

`make_traveling_recipe` starts a **Pass the Bowl** card, and `pass_traveling_recipe` opens one a friend sent and can change a single ingredient. Both use the phone's recipe file, so either side can continue the chain. Every version must differ from the one before it by exactly one ingredient. `open_traveling_recipe_attachment` opens the file from ChatGPT under the same 256 KiB attachment limit as an invitation. That limit belongs to the chat attachment route; the phone can share larger full-history recipe files directly to another phone. The cards hold only the words chosen for the exchange. They never touch the saved bag, recipe book or journal.

## A little book to keep

Ask “Make me a book of my first year, something I could keep.” `make_journal_book` makes an editable HTML file from the chosen pages, with their dates, places and pictures. It opens offline in any browser, starts each memory on a fresh page when printed and needs no app, model or service later. Choose the planet or the personal journal, a time span with `since` and `before`, and whose words to include. To set the order, pass the exact page IDs in `pages_in_order`. Use `leave_out` to drop pages. The title and `opening_words` are the player’s own. Words the assistant writes for the book go in `assistant_words` and are marked as an assistant’s. So are the assistant notes saved on each page. `time_zone` prints dates in the player’s zone. The saved journal stays unchanged.

Ask for one book from **all my journals** to mix personal and planet memories in date order. The assistant passes `all_journals: true` without `planet`. Each page names its journal and carries all its pictures. Use `language: "de"` for German book and card labels. For a combined selection, a page reference is its journal `scope` and UUID joined with a colon, such as `personal:<UUID>`. The tool returns the exact page references for each volume. Ask for the volume you want by its dates or number.

A book keeps the saved originals when they fit. An original photo can carry where and when it was taken. If the file needs smaller pictures, the book uses upright print copies without those capture details. The book and the answer tell you which you received. The originals stay in the journal. If a copy can’t be made, the book keeps that memory and marks the missing picture. When the selection needs more than one file, the assistant can offer volumes by date and page count. Pick one and the assistant makes it. Together the volumes hold every page once, even if you write new pages in between.

To include a decorating idea or sketch, first find it by description with `search_journal_pages` and `ideas_only: true`. Pass the exact matching `entry_id` in `pages_in_order`, in the place it belongs in the book. For **all my journals**, use the matching scope-qualified reference. Date-span and all-page selections leave ideas out, and an empty `pages_in_order` selects nothing. The book labels a selected page **Idea**, or **Idea · finished** when you marked it done. This is your saved status, not proof that the plan happened; the original page and its player credit stay intact.

Pages kept just for the player never go into a book an assistant makes. The book says so in one plain line and never describes them. At your own computer, `petit-book --state-dir … --title "My year" --since 2026-01-01T00:00:00+01:00 --before 2027-01-01T00:00:00+01:00 --out "My year.html" --include-private` makes a complete book for the chosen span, including private pages marked **Just for me**. Repeat `--page UUID` for an exact ordered selection; ideas are available only in that selection, and ordinary date-span or all-page books leave them out. If the year needs several files, the command writes numbered files such as `My year 1.html` and `My year 2.html` beside the chosen name, then prints each volume's dates and page count. It uses the same page and picture sizing choices as the server book. Existing files are kept; if a later volume cannot be written, the command removes the earlier files from that attempt.

`make_journal_postcard` puts the player’s words and up to two journal pictures into a postcard. In a chat that shows the card, check the finished picture, then choose **Save picture** to get that exact PNG and share it from your messenger. Use **Save web postcard** or its download link for a browser file that can also include an invitation to reply. That version is available if the chat cannot save pictures or the message is too long to fit on one image. Words alone make a greeting card. Use `language: "de"` for German labels.

No dates, places, notes or other journal details go with either version. The photos are made from upright copies of the original pixels, with the original capture details left behind. Check for names or account details that are visible in the picture itself.

Before sharing a book that keeps originals, consider making a postcard of the pictures you want to send. The book card shows which kind of pictures the file contains.

The file reaches you in one of three ways. The book card collects it over the same authenticated connection and saves it through the host where the host supports MCP Apps file downloads. In hosts that can only open links, the card makes a link that works once and expires after ten minutes. It sits under the Access-protected `/mcp/books/` path, so your own Access sign-in guards it as well. A link check or preview that only asks for the headers does not use it up. Assistants never receive the file’s handle, which goes to the card alone, so they cannot make a link themselves. In an app that shows no card, the assistant’s answer carries one such link to give you. It opens once, only after your own sign-in, and the assistant can’t open it. Started from a stdio client such as a desktop app, the companion also writes the file into `books` in its state directory. A made file waits in memory for 30 minutes. A restart forgets it, and you can ask for the book again. Files are made one at a time, so a second request waits its turn. Taking back a page, keeping it private or removing it also drops any waiting file that holds it, and its link. If you take a page back while a file that holds it is being made, that file is not kept, and you are asked to try again. A copy the companion already wrote into `books` on your computer is yours to delete. The assistant cannot reach it.

## Find a web reward

Ask “How many web check-ins until I get more Stone?” The **Web check-in** card uses this month’s HoYoLAB sequence. It starts with the count in your question, then a live account count if available. Otherwise it can estimate from a saved browser count for the same month. Check the date beside the count. The estimate describes the sequence at that reading and leaves today’s status unknown. Ask for a web check-in refresh when you need current status.

Enter **Claims this month** and choose **Find a reward**. If the reward appears several times, the card finds the next occurrence after that count. Clear the count to see the first occurrence. Trying another number stays in the card and leaves your account status unchanged. Check HoYoLAB for availability today.

Choose **Refresh check-in** when your private collector is available. If it is still working, choose **Check for new readings** to look for a newer saved reading without starting another refresh. Your typed count and reward choice stay in the card. Opening the HoYoLAB page lets you claim there.

## Compare gifts

Ask “Compare these possible gifts for Heyu” and name the items. The assistant can open **Compare gifts for a Neighbor** with those catalogue choices. Each tile shows the individual published reaction and available item traits. The dated gift clues remain visible beside them. **Find item** lets you add another public catalogue item and **Remove** narrows the comparison. In a compatible host the updated selection is available to your assistant. An unlisted gift remains unknown, even when one of its traits matches a general clue. This comparison leaves the saved bag and visit records alone. Ask for a bag-based gift plan separately when you want to use the counts you recorded.

### Plan today's Neighbor round

Ask “I have Gifts for Neighbors open in Footprints. Check who I’ve already gifted since this morning and what I can pack for the others.” Give the planet and the start time with its time zone. The assistant counts gifts recorded at or after that start. If you say “I gave Heyu a cherry yesterday,” it can save the local date and time zone with the gift. When that date overlaps the start of the round, check the gift in game before packing for that Neighbor. For **Neighborly Chat**, ask for a visit round and confirm chat progress on the board.

When your play plan offers **Plan gift round**, choose your game server or enter the next reset shown in game. The card shows the start it used. Choose **Check gifts for this round** to compare the remaining stops with your recorded bag. **Pack gifts and price surplus** holds both ready gifts and the ingredients for planned cooked gifts before pricing the rest. If a screenshot shows the task title but its completion mark is unclear, the play plan points you back to that counter for confirmation.

To keep the round useful in the next conversation, ask the assistant to record whom you visited, when, and what you gave. Confirm the task and reward in the game. Web check-in is a separate activity on [HoYoLAB](#find-a-web-reward).

If you're working toward a secret recipe, ask “I’m at Bond Level 2 with this Neighbor. Which Memo should I check next?” Use the level on the in-game Bond screen. The companion can name the published requirement for the next level. Check the active Memo stage in the game before you set out.

## Plan a Vignette

Ask “Which official Vignette should I try first using my bag?” The `discover_vignettes` tool compares the published directory with your selected planet’s recorded counts. Ask for a named creature or reward to see setups that list it. Tell the assistant which setups you have already observed as completed if you want to exclude them from this search. It returns five ranked options by default, with more available through `next_offset`. Each option shows dated available quantities, recorded shortages and requirements to check. Choose one and ask for the detailed plan, including crafting materials.

Ask “What do I need to build Omni Garden?” The Vignette card shows the published area and reward, exact required items, dated bag comparisons and gathering clues. Flexible categories stay open until you confirm suitable items in game. **Add to my play plan** sends a save request to your assistant in a compatible host. Check the actual setup screen for current requirements, which can differ from the community reference.

## Check event deadlines

Ask “Which events end soon?” and give the date in your game. The calendar card shows listed closing dates first, then ongoing and upcoming events with their published timing notes and reward descriptions. Change the date to check another day. In a compatible host, **Read announcement** opens the index’s supplied link when you choose it. A date-only ending does not specify an exact cutoff; personal reward eligibility and claims need an in-game check.

## Choose a dish


Ask “What new dish could I try with Egg on this planet?” In a client that supports MCP Apps, the **Discover a dish** card lets you change the ingredient, Chef Level and cookware. Choose **Compare with my bag** to include dishes you already know and check each one against the same recorded stacks. **Show discovery ideas** works even with an empty bag.

Ask “What can I cook for Power Spread?” or enter **Power Spread** under **Dish filters → Meal effect**. Open a dish for its listed trigger, chance and duration. If you’re cooking for a Neighbor, ask “Which dish can I cook for this Neighbor that gives me Strength back when gifted?” The gift planner can look for **Spreading Joy** among their listed favorites and check your recorded ingredients. An unchecked or empty bag count can still change what you can cook. [Cooking data and coverage](source-coverage.md#cooking-and-crafting)

Choose **Browse dish ideas** on a Dishes suggestion to check recipes without leaving the visit. If you have saved recipes and the plan suggests other activities, the same menu appears under **Recipes on open goals**. A reward suggestion can also offer one dish to check directly. The menu uses the whole counted bag for each individual estimate. To make several dishes, enter the number of crafts for each and choose **Add to cooking list**. The list stays with you as you page through the menu. Adding the same dish again replaces its quantity. **Check one bag for all** shares the stacks across the whole list. Choose **Find gathering stops** there to see which dishes each stop helps with. The list lasts only for this card. In a play plan, **Keep these before selling** sends the recipe quantities to your assistant and recalculates the sale from your bag. These crafts add to existing batches and scheduled cooking goals. Use **Restore original crafts** to undo the extra batches. An explicitly entered harvest stays separate. Repeated ingredients have a slot number so you can match each gap to its gathering clues.

To keep a picnic in mind as you browse, choose **Include saved goals** in the cooking list on either the dish guide or the play plan. Pick the picnic and tap **Check one bag for all**. The list adds to the saved quantities. With two tarts saved and two on the list, the card checks four. You can try fewer extras without changing the picnic. [Check, pack or undo the combined list](community-origin.md#check-a-cooking-list-with-saved-goals).

Open a dish, enter how many times you want to make it and choose **Check my bag**. A recipe that names fruit might allow several substitutes. The result shows the stacks used in this estimate, their dates and any unfilled quantities. An uncounted stack could still cover a gap. Choose **Find gathering stops** to see where substitutes might be available. If two places offer fruit for the same tart, you only need to fill that gap once. The comparison leaves your counts and discoveries alone.

For a recipe you haven’t learned, attach its cooking book page and ask “Read the visible locked dishes and group the next unlock steps by cookware and Neighbor.” Tell the assistant what the locked marker looks like if the screenshot is unclear. The comparison can show a listed Chef Level, a named secret recipe teacher, or the Memo for getting the Oven or Blender. A single recipe card shows the appliance Memo when it is available. The [recipe source guide](source-coverage.md#cooking-and-crafting) explains what the comparison can establish.

## Read a play plan

See the first suggested move and the remaining route at a glance. Tap an upcoming move to open its details without asking the assistant to rebuild the plan. Known time estimates appear beside each move. When a saved offer expires, the route changes locally and keeps the remaining actions available.

Ask “I saw a small shadow in the river at 10 pm in the rain. Give me a hint.” To keep the observation, say “Save those clues as Look near the bridge.” In **What did I see?** you can also choose **Keep these clues**, enter a title and choose **Save as a goal**. Saving requires write access and creates a goal across your planets. To find it again, open **Find saved goals** in the play plan, type “bridge” and choose **Show goals**. Choose **Check saved clues** to see how many creatures could fit. You can also do this in the visit preview in **What changed?**. The check needs tool access and leaves your journal alone. Choose **Show possible names** when you want them.

In **Find saved goals** on the play card or the visit preview in **What changed?**, choose **Ask about this goal**. Edit the draft, then choose **Send to chat** if your assistant offers it. Otherwise copy the question into chat. The draft includes the goal ID so the assistant can use `list_goals(goal_id="garden")` with the selected ID to read its current notes and bookmark. The question leaves your visit order alone.

With write access, open **Keep an idea** on either card. A title alone creates an open goal across your planets. Use **My note** for what matters to you (“warm light for reading”) and **Where I left it** for the next step (“choose a lamp”). Choose **Save idea**. When the card offers to resume the goal, you’ll see both together.

For the first scheduled goal, choose **Note or bookmark** beside its title. The card checks that exact goal in your journal before opening the editor. You can keep typing if a price watch moves ahead of the goal. To edit another idea, search for “lamp” in **Find saved goals** and choose **Edit note and bookmark**. Only changed fields are saved. Clear a field and choose **Save changes** to remove its text. For saved creature clues, choose **Edit note**. The clues stay in the bookmark.

Choose **Finish goal** on either card and check the title. For a timed visit, adjust the suggested minutes left or enter zero to end the visit. **Mark finished** updates your journal and shows what fits next if you have time. **Undo finish** on the confirmation reopens the goal and restores the previous visit settings. Your saved estimate, note and bookmark stay intact.

With write access, open **Find saved goals**, choose **Add to the story** under the goal and write what happened. Choose **Save attempt** for what you tried or **Save guess** for what you think might be happening. The dated entry appears under **Story so far**. You can also ask in chat, “Add to the bridge mystery that I waited through dusk and saw nothing.” The assistant can record it with `edit_goal` and `story_entry`. Find it again by searching for `dusk`. Finishing or reopening the goal keeps the story.

On the play card, batches linked to the finished goal move to extra crafts for this visit. Check your counts and adjust those batches if you used ingredients. Finishing alone leaves the bag counts unchanged. After replanning, the play card can share the goal ID, completion state and updated visit choices with your assistant. The preview in **What changed?** keeps its visit choices inside the card.

Want a break from an idea? In **Find saved goals**, choose **Put away for later** and review the title. **Put goal away** removes it from this visit and future plans. It costs no minutes. To leave it out just once, use **Skip goal for now** instead.

On the play card, check the batches listed before confirming. Putting a goal away removes its link for this visit, even if you were keeping those ingredients for later. Other recipes, gifts and minimums can still use them. **Review updated bag** shows the new plan. When the same dated count is available before and after, the confirmation shows how much you’re keeping if that amount changed. **Undo put away** restores the goal and your previous visit choices, including its packing link.

Coming back later? In **Find saved goals**, choose **Return to plan** for an idea you put away or **Reopen goal** for a finished one. With write access, this puts it back among your open goals and checks what fits in the current visit. Your saved time, notes and clues stay with it. **Undo reopening** on the confirmation returns it to its previous state.

With one planet selected, open **Find saved goals** on either card and search for a word like “picnic”. Choose **Check ingredients** for one open recipe goal, or check the matching recipe goals together. If two orders need the same wheat, the combined check uses each counted unit once. It compares the saved batches with this planet’s full recorded bag, including stacks you might have reserved elsewhere. It leaves the visit, reservations and counts alone. Recipe lookups use the public Miracle Parade catalogue.

Wondering why you kept that wheat? With open recipe goals, pick the counted item under **Minimum to keep** on the play card and choose **Find recipe goals**. This checks the exact item ID, so Wheat won’t match Plump Wheat. Choose **Back to your bag** to finish editing your minimum. Looking up a recipe leaves your counts and packing choices alone.

On the play card, choose **Keep these batches before selling** after checking the saved quantities. The card adds those goals to your packing list for this visit, even if they’re skipped or don’t fit. Other reservations and extra crafts still count. Check any shortages or choose **See sale comparison** for a current estimate. **Undo packing change** restores your previous packing choices. The card shares the updated choices with the assistant when the host supports it. If you previewed fewer batches, choose **Check original quantities** first. If this visit already uses different amounts for a goal, review **Recipes on open goals** before changing them.

Open **Goals outside this plan** to estimate an untimed goal or try a shorter step. For example, with three minutes left, select a four-minute watering goal, enter `3` and choose **Try estimate**. The card sends your estimate to the assistant and replans the visit. When everything fits, the section is called **Goal times**. You can try new times under **Goal times** even without a visit budget. When you have several temporary estimates, choose **Use saved time** beside one goal to restore just that one. **Restore all saved times** clears them together. With a single change, choose **Use saved estimates**. Your journal keeps its original times. In chat, ask to try a time for this visit only. The planner accepts `visit_estimates` in minutes by open goal ID.

If the first goal can wait, choose **Skip goal for now**. The card tries the other open goals against the same time budget. **Bring back** puts a skipped goal back in contention. For example, skipping a twelve-minute planting goal can make room for a four-minute watering goal. Your assistant receives the skipped IDs for this visit. A fresh plan includes the goals again unless you ask to skip them. This leaves your journal unchanged.

For a longer break, ask “Put my reading corner away until I bring it back.” With write access, the assistant can use `edit_goal` with `paused` set to `true`. It stays searchable by title, notes and bookmark. Its supplies can appear as surplus to sell. Ask to bring it back to set `paused` to `false`. Replan with the updated journal before using an earlier sale comparison.

To keep a fifteen-minute limit, open **Choose a first goal** and pick watering. The preview shows which goals would move out and how much time you’d have left. Changing the selection stays on the card. **Try this goal first** asks the assistant to replan for this visit, keeping your skips and temporary estimates. **Use usual goal order** restores the order based on your saved priorities.

If your first choice takes too long or has no estimate, the card keeps its note and bookmark in view. Have five minutes for a twelve-minute project? Enter the minutes you can spend on one step and choose **Use for this visit**. Your saved time and priorities stay the same.

Ask “Can I afford the seeds if I sell some wheat?” Give the seed quantities and either the stacks you want to sell or the amounts to keep in your bag. The play card can suggest a smaller sale that covers the gap or a smaller seed order that fits without selling. Picking a smaller order keeps your cooking plans and visit length. The assistant receives the new quantities. Check the bids, stock and limits before you trade. Saved counts stay unchanged.

To check what you can sell after cooking, tell your assistant which dishes depend on each goal. For example, “I’ll make two batches of buns only if my baking goal fits. What can I sell?” With an open goal called `bake` and recipe slug `buns`, the planner can pass `"crafts_by_goal": {"bake": {"buns": 2}}`. Skipping that goal or shortening the visit can free up the ingredients. Choose **Keep ingredients for later** beside a skipped or postponed goal, or pass `"reserve_goal_ids": ["bake"]`. The planner sets aside those two batches without changing the schedule. Bringing the goal back still counts just two. **Keep only when scheduled** restores the original behavior. Use `crafts_before_sale` for additional batches you want to keep either way. These links last for the current plan. If a goal has since closed, check the list before trying again.

When a connected assistant supports MCP Apps, asking “What should I do first in fifteen minutes?” can open a play-plan card. It shows the first suggested action, its reason and source, and any note about that move. Expand **More in this plan** for the remaining suggestions. The budget counts estimated goals. **Goals outside this plan** lists the goals that need more time or an estimate. Travel, market visits and collection suggestions can use the unallocated minutes. The card reads the tool result from the assistant and uses no external fonts, scripts or data services. Clients can also use the structured plan directly. [ChatGPT UI integration](https://developers.openai.com/plugins/build/chatgpt-ui)

Forgot which planet you were on? Ask “Where was that moth I wanted to find by the bridge?” The assistant can use `list_collection_entries` with `query="bridge"` and `state="wanted"`, omitting both `uid` and `server`. Check the planet ID and region beside each match. These are your collection notes, independent of the Planet Card totals.

In the play plan, open **Browse collection notes** even before choosing a planet. Enter `bridge` under **Name or clue** and choose **Search all planets**. You can narrow the results by category. If a wanted creature matches, **Plan outing** opens that planet’s outing form with your clue. Add the conditions you know and choose **Check wanted creatures**.

On a single planet, choose **Show wanted** or **Show discovered** instead to search just that planet. When a move suggests a collection, choose **My notes** beside the category. It searches the whole list before showing five matches at a time. Page through your dated clues without changing the recommendation. These are your reports. The Planet Card gives category totals only. Opening notes calls `list_collection_entries` through the assistant and leaves the plan and journal unchanged.

Try “Add Calico Koi and Pond Fish to my wanted creatures on this planet. Leave existing notes alone.” The assistant can use `add_collection_names` with the names you supplied. It adds each new name once, keeps earlier states and clues, and reports what it skipped. You can then ask for an outing. If a wanted creature appears in a clue search, choose **Plan an outing with this clue**. The card copies the phrase into **Wanted creature or clue**. Check the conditions and choose **Check wanted creatures**. The outing checks all matching wanted creatures on this planet, 25 at a time. Names that cannot be matched to a unique catalogue entry remain personal notes.

If the planned recipes need more than the counted bag covers, open **What to check before selling → Find gathering stops**. The card groups the missing ingredients by possible location. If two ingredients can fill the same slot, choose between them. **Skip gathering stops** removes this lookup from the plan. Neither action updates the bag.

If you reported a gift after counting a crop with the same name or ID, the card asks you to check that stack before selling. When the recount comes first, expand **Check the sale and next steps** below it for the estimate based on the earlier count. A gift report leaves the recorded quantity unchanged.

When a longer visit would change the first scheduled goal, **Try … minutes** offers the shortest such visit. For example, with five minutes you might fit watering. If a higher-priority baking goal takes eight minutes, you can try eight and see the whole plan again. Urgent suggestions such as expiring prices can still come before scheduled goals.

Want to keep watering too? Look for **keep all scheduled goals**. In the same example, **Try 13 minutes** keeps watering and adds baking. The planner checks the order again because a higher-priority goal can take the extra time. It keeps skips and temporary estimates in effect. Travel and unestimated activities still need their own time.

Want a different goal? Open **Fit another goal** when more choices are available. Each button tries the shortest visit that includes that goal and keeps all the scheduled ones. Other higher-priority goals may fit too. The totals cover up to 1,440 minutes and leave your saved budget alone.

<img src="images/assistant-play-plan.png" width="320" alt="Watering the orchard takes ten of fifteen minutes. Baking needs eight minutes and five remain. A pond-fish suggestion includes the player’s note about where to look.">

Browser preview of the MCP card using a synthetic journal. The two lists are expanded.

Ask “How much Dough for three Wheat Seeds and two Rice Seeds?” The **Seed shopping** card shows reference costs, budget and dated sightings. **Where to check first** starts with the home shelf and picks the visit covering the most remaining names at each step. Open **All listed visits** for backups if a shop has sold out. Sightings do not confirm quantities.

If one smaller quantity would bring the list within your budget and the listed limits, choose that option to recalculate the total and route. Other quantities stay the same. A **Skip** option removes that crop from the trip. The card needs every price and a budget to offer these choices. Choose **Adjust quantities or budget** to try another list size. A blank budget uses the selected planet’s recorded Dough when available. Zero means you have no Dough for this trip. Your assistant receives the new quantities and budget. Nothing is purchased or saved.

For a [Snowfall Keepsake](source-coverage.md#season-of-snowfall-keepsakes), ask for a Neighbor or reward, then use **Browse rewards** to switch among matches. In an interactive card, **Update your estimate** lets you enter the last completed stage, amount left on the next stage, Archiboos on hand and Travel Pass status. Leave unknown amounts blank. Choose **Recalculate** to use those values for this Neighbor. Open Footprints count as possible earnings until you collect them.

A move-in question uses separate evidence. Give your Starsea encounter count and Bond level to see the next step beside the reported progress and season cutoff.

<img src="images/assistant-snowfall.png" width="320" alt="The sample Frost lantern requires a pass and three more Archiboos. The open Garden task offers two.">

Browser preview with synthetic rewards and progress. One Archiboo would still be missing after collecting the listed rewards.

During the season, open **Find open Footprints** to search by task, objective or set. Select the tasks you see in game and choose **Compare with this reward**. The card sends your selection and the numbers in **Update your estimate** to your assistant. Under **Open Footprints**, **Remove** takes an entry out of the estimate. Neither action credits your balance or changes the game.

If several planets match, choose one first. Tell the assistant which tasks are open or expand **Find tasks for this visit**. When the planner has no open goals, checklist or other suggestions, it opens the search box for you. The guide loads when you search.

Choose **Find shared objectives** to look for one activity on multiple boards. Try entering “wheel” first to narrow the results. Tick only the counters you see in the game and choose **Add to plan**. If the same task appears in multiple sets, pick the ones on your board. The search result includes `set_choices` for the individual counters. Assistants can use `search_daily_tasks` with `shared_only: true` and an optional query and board.

Use **Add a task by name** to enter a board, title and optional set number directly. Choose **Add this task** to share it with your assistant for this visit. Check **Skip task guide when planning this visit** to use just your entries. If a guide lookup fails, you can also choose **Skip task guide this visit** on the checklist. You can mark, reopen or remove tasks without waiting on the guide. **Use task guide** restores matching and listed rewards with your checkmarks intact. Explicit searches still use the public guide.

Expand **Your task boards** to see which counters share an objective. Search for a specific set such as “set 3” to keep that number on the task. If a title could duplicate a numbered task, its reward stays out of the estimate until you choose its set. Choose the matching set for a repeated title, then use **Mark done**, **Reopen** or **Remove** to replan. Check each board separately. If the Bazaar credited a task, enter the new completed count and press **Update total** to see the next milestone. The card never increments that total on its own.

These edits affect this visit only. Switching to another planet clears the report. The game and your journal stay unchanged. For a reward-focused plan, **Next Omnidex rewards** shows the recorded counts, their sources and the rewards listed for each nearest threshold. Confirm progress and claims in game.

Try “I’ve discovered nine flowers. What should I do first in fifteen minutes?” You can give counts before connecting a planet. Changing the time keeps those counts for the current plan. Switching to another planet clears them and looks for rewards on that planet instead.

On one planet, choose **Who’s left today?** beside a suggested visit or under **Plan a Neighbor round**. This skips visits recorded since midnight on your device. For a different start, enter the local date and time and choose **Skip recorded visits**. The assistant receives the start time. The plan skips Neighbors with visits recorded since then, including birthday stops. **Include everyone** clears the filter and leaves your journal unchanged.

The card opens the round and shows how many named stops are left and how many have a report. It lists the names in visit order, with birthdays first when you’ve checked them. The `neighbor_round` result leaves past gifts and notes in your journal. A resident without a name on the roster stays outside the count.

For a birthday visit, open **Plan birthday visits** and enter the date shown in game. **Check birthdays** shows what to bring and flags residents whose birthdays could not be confirmed. Changing the date drops that filter. **Skip birthdays** releases the birthday gifts for this plan. Switching planets clears the date and round filter.

Choose **Preview seven days** to look ahead from that date. The preview compares the named residents with one recorded bag in birthday order, including people you already visited in this round. Check the count dates and any recount warnings. This preview leaves the current round, recipe reservations and sale estimate alone. To plan one day, enter that date and choose **Check birthdays**.

On an interactive card, open **Compare Omnidex rewards**. If several planets match, choose one first. Fill in the discovery counts you know and choose **Compare counts**. Clear every field to compare just the card readings. **Skip rewards** returns to the other activities. These buttons send the revised choices through your assistant to the planner. They leave your saved preferences alone.

<img src="images/assistant-rewards.png" width="320" alt="With eight flowers discovered and zero fish, two more flower discoveries would earn three sample ribbons.">

Browser preview with synthetic counts and rewards. Blank fields leave the other categories unknown.

If you have less time than expected, change **Minutes for this visit** and choose **Replan**. The card asks the planner for a fresh answer with the new time and your other selections. It leaves the saved budget alone. This control needs a host that can supply the original question arguments and call the planner again.

With several matching planets, choose a UID and server under **Plan for a planet** to rerun the same question. The budget, recipe quantities and other choices carry forward. You can switch planets again to compare the answers. Hosts that provide tool calls and the original question arguments can display the buttons. Other hosts list the UIDs and servers for you to give your assistant.

Ask “How often could I have sold this grade of wheat for at least 20 Dough each?” In **Home price history**, choose the grade, enter `20` as the minimum bid and choose **Compare prices**. This compares the confirmed home price periods on this page, including the newest one. Repeated checks of one period count once. You’ll see the last matching observation and bid if there was one. Zero matches and no confirmed periods are different results. A trial leaves your watches unchanged. The assistant passes `minimum_unit_bid` to `get_crop_price_history` and reads `price_periods.target`.

For the same grade and minimum, choose **Check buyers too**. This checks the latest saved display and any paired buyers, independently of the dates in the history. You can copy a matching visit code without saving a watch. The assistant passes `crop` and `minimum_unit_bid` together to `list_crop_watches` and reads `preview`.

Ask “How does my latest wheat price compare with my earlier bids?” `get_crop_price_history` compares the newest home bid on the page with earlier confirmed bids for one exact grade. It shows the observed low and high and counts lower, equal and higher earlier bids. The default page covers up to 14 displays. A missing or conflicting newest bid leaves the comparison open. A confirmed zero counts.

Ask “How many earlier price periods had a better bid?” The `price_periods` comparison groups readings by their reported period end so repeated checks count once. It uses only displays saved before their reported deadline. The newest period and each compared earlier period need a consistent, known price throughout the observations on this page. Earlier periods must have ended by the latest observation. A period can appear on more than one page.

For a harvest recommendation, expand **What to sell where**. Each stack shows the quantity to take, the home bid or listed buyer, and the expected Dough. A partial estimate identifies crops with no confirmed price. If a buyer is recommended, the visit code appears alongside the action so you can check the bid in game.

Open **What to keep before selling** to see cooking ingredients, birthday gifts and counted quantities. Choose a bag item, enter a **Minimum to keep** and select **Update estimate**. A minimum of three includes any gifts or ingredients already set aside. If those need five, the plan keeps five. Switching planets restores the quantities from the original question. This comparison never updates your counts. If the recorded bag cannot cover a recipe, **What to check before selling** lists the missing or unconfirmed ingredients. Under **Crafts before selling**, choose a recipe from your question and try a smaller batch with **Recheck ingredients**. Zero skips that recipe. You can put it back by entering a positive count.

If the count itself is wrong, open **What to keep before selling** on the play card for one planet. With write access, pick the exact stack under **Stack to correct**. Enter the full amount you see in the game under **Current bag count**, including what you plan to keep. Enter 0 for an empty stack. **Save count and replan** records just that stack. If the plan fails to reload, **Recheck plan** reads it again without saving twice. You can check dated counts even when prices have expired. The card waits for fresh prices before suggesting a buyer.

When you ask whether a recorded stack can cover a recipe or gift, the assistant can check just those catalogue IDs with `list_ingredient_counts`. It gets your last count, its source, and the items that still need counting. A later gift recorded with the same item ID flags the stack for a recount without changing the saved quantity.

## Catch up after a break

Ask “What changed since I last played?” for the last two readings of each kind. Give a date, time and time zone to compare with the last reading at or before that point. The **What changed?** card shows when each comparison starts and ends.

Choose a start date and a planet on **What changed?** to see your collection reports since then. The summary shows which items have notes and leaves the text out. Choose **Read my note** to fetch that item’s note through your assistant. **Hide note** removes it from the card. If the report has changed, refresh the summary. In chat, the assistant can use `list_collection_entries` with the report’s `uid`, `server` and `entry_id`.

Open **Change start date** and choose **Today**, **Yesterday** or a calendar day and **Use date**. Each section compares its latest reading with the last one at or before local midnight on that day. Collection reports start on the first page again. Your visit preview stays open for the same planet and shop. Choose **Latest two readings** to remove the start date.

Under **Planet progress**, choose **How fresh are my readings?** to see the last saved date for each section of this planet. A new profile can arrive without a Neighbor list. The list keeps its own date. This check uses all saved sources and leaves your comparison dates and filters alone. To ask in chat, use `get_reading_coverage` with the UID and server.

Under **Planet progress**, choose **Show progress history** to see each step. For example, a count of 8 on Monday and Wednesday can hide a Tuesday reading of 11. The history starts with your first saved reading unless you gave a starting time. It follows the selected planet and source. **Later readings** and **Earlier readings** move five readings at a time without closing your plan preview. A lower total can reflect a correction. A missing counter tells you only that the reading left it out.

Open **Compare two readings** and choose the start and end of a visit. If the dates are on separate pages, choose one before changing pages. **Compare selected readings** shows the net change while keeping the individual steps below. In chat, try “Compare my planet on Monday evening with Wednesday at noon.” Give the time zone. `get_observed_changes` uses the last matching reading on or before each time, so check the dates in the answer.

Choose a planet and open **What should I do first?** Enter the minutes you have and choose **Find first move**. Choose **Skip goal for now** to see a different idea. You can try a different length and **Bring back** a skipped goal without closing price history or losing your place in the reports. Open **Goals outside this plan** or **Goal times** to try a shorter step. Select a goal, enter its minutes and choose **Try estimate**. The preview remembers the trial time if you skip that goal and bring it back. **Use saved estimates** returns to the recorded times. These choices stay in the preview. The suggestion uses open goals and the latest saved readings. The comparison date and source filter apply only to the history. Ask for the full play plan to see more suggestions and edit the visit.

Under **Crop bids**, open **Home price history**, choose the grade and tap **Compare prices**. This checks up to 14 recent home displays independently of the date you chose for planet progress. Each quote has a date. A missing bid stays unknown. Check the current shop in game before selling.

Choose **Check my price watches** to see how your saved targets compare with the latest saved prices. A buyer’s offer can meet a target even when your home bid falls short. For a matched buyer, compare the home price with your target. If another buyer meets it and beats any confirmed home bid, you can copy that backup code too. The card hides the offers and both codes when the period ends. If a watched bid could expire while you work on a goal, the play card tells you which goal to check it before. This warning updates even when you reopen a saved answer. It assumes you’re starting now. A bid that would expire during your visit can move ahead of routine goals. You can still see the first scheduled goal. When the bid expires, the card brings forward the next live suggestion without calling the assistant or marking any goals complete. Replan if you’ve already finished a goal or have a newer shop reading. If the matching grade appears in the history picker, try that target at home to compare past home prices without changing the watch.

If the Planet Card and Battle Chronicle disagree, pick one under **Planet counters only**. The card finds both readings from that source and keeps your chosen time, Neighbor list and shop comparison. **All sources** returns to the combined history. A lower total across different sources alone cannot establish that you lost a discovery.

<img src="images/assistant-changes.png" width="320" alt="The Hill planet gained two levels. Its Neighbor list ends a day earlier. Wheat rose from 11 to 13 Dough, but that price period has ended.">

Browser preview with synthetic readings. When several planets match, the planet buttons keep your chosen date. The home shop has no planet ID and stays separate. If the assistant cannot display the card or switch planets, ask it to compare a particular UID and server.

## Start the origin

Install from source with `uv sync --locked`. Configure the following values outside the repository.

| Setting | Meaning |
| --- | --- |
| `PETIT_ACCESS_TEAM` | Cloudflare Access team slug |
| `PETIT_ACCESS_AUDIENCE` | Audience of this origin's Access application |
| `PETIT_ACCESS_EMAIL` | Exact verified email of the one admitted player |
| `PETIT_PUBLIC_URL` | Public HTTPS URL ending in `/mcp` |
| `PETIT_STATE_DIR` | Private directory for the admitted player's journal and observations |
| `PETIT_PORT` | Optional loopback listener port, default 8186 |

Run `uv run --locked petit-private-http`. The process binds IPv4 loopback. Publish it through an Access-protected tunnel with Managed OAuth enabled for the selected client. The edge owns OAuth discovery, client registration, consent and the signed assertion. The origin verifies the signature against the configured team's keys, issuer, audience, expiration and player email on each request. Preserve the advertised resource URL and configure the permitted ChatGPT callback for the application. [Cloudflare Managed OAuth](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/managed-oauth/) · [OpenAI authentication](https://developers.openai.com/apps-sdk/build/auth)

## Verify from the player's client

You can exercise the origin before opening the tunnel. From the source checkout, run `uv run --locked python -m unittest discover -s tests -p test_remote.py`. A synthetic player connects through the MCP SDK's HTTP transport and starts with an empty journal. The test imports a Planet Card from a separate collector, checks its observation time, then saves a ten-minute goal. In a second session the player gets a fifteen-minute plan, marks the goal complete, and checks that its estimate and priority remain in the journal. This uses temporary data and a local signing fixture.

### Connect your assistant

**Codex on desktop.** In **Settings → MCP servers**, add a **Streamable HTTP** server to connect to a private HTTPS endpoint ending in `/mcp`. Save, restart when prompted and use **Authenticate** if the server requires OAuth. Check the composer’s `/mcp` list in a fresh Codex chat. For the local journal on your computer, add the [stdio command](../README.md#connect-an-assistant). These settings apply to the current Codex host. [OpenAI’s MCP client setup](https://learn.chatgpt.com/docs/extend/mcp#configure-in-the-chatgpt-desktop-app)

**ChatGPT web.** In a workspace with custom MCP access, open **Plugins → Add custom MCP server**, enter the HTTPS resource URL ending in `/mcp`, select OAuth, then create and install the plugin. Open a fresh chat and choose it with **@**. If the add option is absent, check the selected workspace and role. A direct Codex connection has its own setup. [Workspace availability and permissions](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt)

If a new tool or option is missing, open the companion’s details in **ChatGPT → Plugins** and select **Refresh** where available. Start a fresh chat, select the companion, and retry the request. For example, ask it to plan **Gifts for Neighbors** since the start of your day and skip gifts you reported. The newer planner accepts `gifted_since` to distinguish reported gifts from ordinary visits. [OpenAI’s refresh instructions](https://developers.openai.com/plugins/deploy/connect-chatgpt#refresh-metadata)

With **Use dynamic tools**, discovery happens for each connection. On a managed workspace using a shared snapshot, an owner or admin may need to refresh and publish its tool actions. For newer planet or market readings, use [Refresh during play](#refresh-during-play). [OpenAI’s workspace guidance](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt#do-mcp-server-changes-auto-update-in-my-workspace)

OpenAI documents custom MCP connection setup as web-only. The mobile app has a plugin directory, and capabilities vary by plugin, account and device. After connecting on web, open Plugins on the phone using the same account and workspace. If the companion is offered there, invoke it in a fresh chat and ask it to read the saved goal or planet. Seeing a plugin tile or an earlier chat answer does not establish a fresh tool call. Direct use of this private companion from ChatGPT mobile remains unverified. [Custom MCP connections](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) · [Plugins on mobile](https://help.openai.com/en/articles/20001256-plugins-in-chatgpt)

ChatGPT Sites can also publish an MCP server as a plugin, with separate permissions for the site, plugin and connected service. This repository does not ship a Sites deployment. A test of that route would first need a successful call from ChatGPT mobile against synthetic readings, then a separate verification of access to the private collector and journal. [Hosting a plugin with ChatGPT Sites](https://help.openai.com/en/articles/20001547-hosting-a-plugin-with-chatgpt-sites)

### Verify the connection and the readings

> Call `get_connection_status`. Tell me when my complete Planet Card, the Starmigo shop, and each board were last read. Flag any missing or expired readings.

| What the chat returns | What to check |
| --- | --- |
| The tool is missing or the server rejects the request | Check the MCP entry in this client and the OAuth account allowed by the installation. Use a fresh chat after reconnecting the assistant. |
| `no_saved_observations` | Tool access worked. Check whether a collector has written to this installation’s journal. |
| A collector result says `sign_in_required` | The assistant reached the MCP. Reconnect the affected source through the collector’s configured sign-in route, then check that a newer reading appears. A separate collector’s receipt identifies the affected source. Its operator can confirm which browser session it uses. [Reconnect a dedicated collector](DEVELOPMENT.md#sign-in-or-reconnect-the-collector) |
| Dates for only some sources, or dates outside the current price period | Check collector status and use a [targeted refresh](#refresh-during-play). The shop and each board report their own timestamps. |
| Recent readings for the intended planet and shop | Try “I have fifteen minutes. What should I do first?” |

An anonymous request to the protected endpoint should receive an OAuth challenge. A dated result in a fresh chat checks actual access to this installation. To exercise writes afterwards, save a short goal, mark it complete in a second connected chat and ask for your completed goals.

### Ask what to do with a harvest

Start with a read-only question in the connected chat:

> I have fifteen minutes. Which planet are you using, when were its shop and board last read, and what should I do first?

If you see several planets, choose the one you are playing. If the prices have expired, refresh the shop and board before travelling. A connected journal can contain goals even when it has no recent market reading.

When you want the assistant to remember a stack, give its full in-game name and the number you actually counted. For example, a player holding ten Stunted Wheat could ask:

> Record ten Stunted Wheat in this planet’s bag. I want to keep four for cooking. Where could I sell the rest in one trip, and how much would that earn?

Check the returned grade, the six units available to sell, the buyer and the observation time. An unpriced stack should remain visible. A sale estimate leaves the saved count intact. After selling, tell the assistant how many are left. In your next connected chat, ask “What counts do you have for this planet, and when did I report them?”

If the buyer board is out of sync but the home bids are still current, a plan using recorded surplus can estimate how many crops to sell at home to cover a seed order. The estimate keeps your reserved crops and uses the home bid deadline. Refresh the market to compare buyers.

A direct crop quote or first-move request can also show the current home price when the away board is unavailable. The quote uses the home shop’s own deadline. Check the crop grade before using it, and refresh the market before choosing a trip.

For a quick comparison, ask “What would I earn selling three Wheat at home or away?” In the crop price card, use **Sell one fewer** or **Sell one more** to recalculate without writing a bag count. The card removes an expired visit code and falls back to the home bid while its separate period is open.

The comparison ends when either display refreshes. If the home price expires first, recheck both displays before choosing a buyer. If the board is dated ahead of the plan, check its capture time. A current home price can still support a home sale.

If the buyer board expires while your home bids are still current, the play card can offer **Stay home this time** for a typed harvest or recorded surplus. Choose it to price the same crops at home. If you want to travel after refreshing, choose **Compare all buyers** to include the new board. Your bag counts and reservations remain available for both comparisons.

If you know the recipe, ask “I want to make four Gingerbread Cookies. Which ingredients should I set aside, and where could I sell the rest of my harvest?” The assistant can look up the recipe and compare it with your dated bag. When a required ingredient is missing from those counts, it can tell you what to check before selling.

## Refresh during play

Ask “Refresh market prices now, then compare selling 16 Wheat here and away.” The private MCP tool **Refresh now** (`refresh_player_data`) accepts one source. Use `market` for current bids, `planet_card` after progress or a resident change, and `web_check_in` to check the web reward status. A check never claims the reward. Use saved readings for follow-up questions.

On a play card that supports tool calls, **Refresh market** appears beside the reading status when bids are missing, expired or unverified. If the home crop prices expire while the card is open, the same control appears as soon as the card checks the deadline. The refresh keeps your visit choices and reports if the collector needs you to sign in again.

Use **Refresh Planet Card** on the play card after a story milestone or a Neighbor change. The card keeps your current planet and visit choices. If the collector updates another planet, the card says so and keeps the selected planet’s reading dated.

Tap **Check for new readings** while the collector is working or when it has finished and the card is still waiting for the new reading. If a separate collector asks you to sign in again, use the same button after reconnecting. The card reports the most recent attempt and recalculates your plan when a newer reading arrives. These checks only read saved results and leave the collector timer alone.

The refresh can return `readings_to_open` with the tool and arguments for each newly verified reading. A Planet Card receipt opens the latest complete Planet Card for the updated role, even if a different source has a newer saved reading. When a board is missing or belongs to an earlier market visit, the list leaves it out. Check each reading’s validity before using prices or visit codes.

Concurrent requests for the same source share a pass with either the local browser or a [separate collector](DEVELOPMENT.md#refresh-on-demand). The pass can finish if one chat disconnects. The result lists which readings actually advanced. Check the returned role and date before using the Planet Card. For sales check that the price period is open and both lists belong to the same visit as the shop. A partial result can have a new shop and an older list. If the result is unconfirmed, check the dates with `get_connection_status` before retrying. A `finished_at` timestamp confirms when the collector finished. Check the saved reading timestamps to see whether its results reached your chat.

In `get_connection_status`, each planet's `snapshot_observed_at` dates the newest saved snapshot and the source and sections shown beside it. `complete_planet_card_at` dates the last complete Planet Card. A newer Battle Chronicle reading can update the snapshot without updating the complete Card.

Under `market_views`, use `shop.crops.period_ends_unix` for the home crop deadline and `crop_list.period_ends_unix` for the buyer board deadline when available. Check both for a sale trip. A missing deadline leaves that price period unverified.

## State and recovery

The single-player journal contains personal observations and player goals. The shop and board files contain the last observations, which can include a published visit code. Keep them private. For a database backup, use `petit-data backup-journal --state-dir PATH --file NEW-COPY.sqlite3`. It takes a consistent SQLite snapshot, removes undo records and rebuilds the copy before writing it. A raw file copy includes undo data. Use a separate data directory for each installation. The dedicated browser profile lives with the player or collector and holds that device's upstream sign-in. A database restore alone cannot restore the first-party sign-in. Reconnect in the official page when the session expires.

## Optional OpenAI private tunnel

An operator with a single-player ChatGPT workspace can also consider OpenAI's outbound Secure MCP Tunnel. The stdio companion opens one private journal and gives every caller access to that player's tools. Use this route only when everyone who can invoke the tunnel and plugin is authorized for the same journal, including edits and exports. A shared installation needs per-player authorization. [OpenAI tunnel permissions and workspace association](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels)

Set `PETIT_STATE_DIR` for the process that launches the companion. Use the official client's `sample_mcp_stdio_local` profile with the operator's assigned tunnel ID and the installed interpreter and module as the MCP command. For example, on Windows the command string can be `"D:/Petit Planet/.venv/Scripts/python.exe" -m petit_mcp.server`. Use forward slashes inside this string because the tunnel client parses backslashes as escapes. Supply the tunnel runtime key through the operator's secret store. The runtime key and the player's game login serve different purposes. [Official client and current downloads](https://github.com/openai/tunnel-client/releases/latest)

Client 0.0.22 generated a local profile pointing to this project's stdio command and passed `doctor --explain` with synthetic settings. The doctor skips MCP network probing for stdio. To verify a real deployment, keep the tunnel client running, select the associated tunnel in ChatGPT web, and ask for a dated reading from the intended journal. Successful setup and calls from a real ChatGPT account remain unverified for this route.
