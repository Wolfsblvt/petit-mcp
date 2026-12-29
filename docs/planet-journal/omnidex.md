# Omnidex discoveries and rewards

## Meaning

Choose a collection from the counts on a saved planet. Keep your own list of names to look for. A count alone can’t identify a missing entry.

## Choose a category

Open a saved planet to see a collection activity when a dated reading includes both counts for an unfinished Omnidex category. The journal suggests the one with the fewest discoveries left and shows the source date. In the sample, Dishes has seven of eight discoveries. Open the in-game Omnidex to inspect individual entries.

Choose **View Omnidex progress** to see unfinished categories, completed ones and counts that need checking. **Closest to finishing** ranks by how many discoveries remain. **Least explored** ranks by the fraction already collected. Your choice is saved for this planet and also changes its next-visit recommendation. In chat, you can ask for the other focus for one visit. A newer reading containing only profile information leaves the dated category reading available.

If a card reports an empty category list, the journal shows its date and stops suggesting categories from older counts. An empty list doesn’t tell you whether you finished a collection. You can still open the older reading in **Saved readings** and use your own notes.

When a planet or **First move** suggests Dishes, tap **Discover a dish** to compare ideas with that planet’s journal. For Creatures, tap **Plan a creature outing**. Other recognized categories open **My notes** for that category. Adding an entry there selects the category for you. You’ll find the same shortcuts beside unfinished categories in **View Omnidex progress**. In **Ask about this planet**, try **Which collection should I visit?** or **What should I do next?** Planet chat can also show the shortcut when it uses one of those journal tools. The link follows the focus used in that answer, including a one-visit choice. A count of seven out of eight tells you how close you are. Only your own records identify the dishes you’ve tried.

On **First move**, a different suggestion appears only when the two approaches lead to different categories. Tap **Try least explored** or **Try closest to finishing** to compare them without changing your preference. **Ask about this visit** carries your choice into the draft and **Check original visit**. Tap **Use usual focus** to switch back.

## Keep a wanted list

Forgot the planet? Open **Find goals and clues** on the journal home screen. Type a name, category or part of a clue like “bridge”. The journal looks for that phrase in both wanted and discovered entries. Check the planet, region and source, then tap a result to open the matching notes. Choose **Plan an outing with this clue** to look for wanted creatures on that planet.

To ask about a match, choose **Ask about this clue** under the planet you want. **Check this clue offline** opens the latest matching notes on that planet with your search already filled in. You can change the filters or turn the page without sending a chat message. If on-device chat is available, you can edit the question before sending. Your first message includes up to five current reports matching the original clue on that planet, even if you edit the question.

Remember the spot but forgot the name? Search **My collection notes** for a word like “bridge” or ask “What was I looking for by the bridge?” The local assistant can use `list_collection_entries` with `query` set to “bridge” and `state` set to “wanted”. It checks names, categories and clues for that phrase on this planet. You can combine the search with a category or report date.

Choose **My collection notes** from a planet’s play plan or Omnidex progress. Add a name and category, mark it **Wanted** and keep a clue about where to look. Mark it **Discovered** after finding it. You can reopen or remove an entry. The list travels with that planet’s plan. Restoring a plan replaces its notes, including when a file contains none.

Ask “Forget my Blue fin note under Creatures.” Sprout removes that note on this planet (`forget_collection_entry`) and repeats what it held. Official counts, other entries and recipe book marks stay. While the app is running, “Bring that note back” restores the original note and report time with `undo_collection_forget`. A later save for the same entry takes its place.

The planet overview and **First move** show a wanted entry from the recommended category when possible, then fall back to your most recent other request. Choose **Mark … discovered** to record a find and see the next suggestion. **Return … to wanted** records a correction to the most recent find on this screen. Both keep your clue and leave the dated Omnidex totals unchanged.

If you’re looking for a fish while Dishes is closest to completion, choose **Plan a creature outing** beside your fish or **Discover a dish** for the Omnidex suggestion. A first-move answer in chat also links to both guides. Even without a category reading, the journal offers the guide or notes for your wanted entry. You can still open **My collection notes** from **First move** after finding the last item.

**Filter by report date** starts at midnight on this device. Choose a different date and time to see entries reported strictly after it, or use **Show all dates**. Editing a clue changes the report date, so the list alone cannot establish when you first found an item.

Open **Ask the journal → What am I looking for?** to search offline. Choose **Wanted** or **Discovered**, pick a category or type a clue. You can combine these filters with a report date. Use **Next reports** and **Previous reports** to read five matches at a time. Changing a filter starts again at the first match.

Choose **My collection notes** from a search answer to edit the matches. The list includes every match on this planet across all pages, with the same clue, status, category and date. **Clear filters** shows the rest of the journal. If you filtered only by date, use **Show all dates**. Going back keeps the original search and reads your edits. Planet chat also carries the filters when it uses the collection search tool.

For assistants, the local MCP collection list returns ten matches by default. Keep the same filters and pass the last report number as `offset` to continue. For example, after reports 1–10 of 24, use `offset=10`. Set `limit` to choose a different page size.

Try “I want to find Blue fin in Creatures. Remember to check by the pond.” Later, say “I discovered Blue fin in Creatures.” The assistant can use **What am I looking for?** to check personal records. First-move suggestions favor a wanted entry in the current focus category, then the most recently updated want. These reports never fill gaps in the official totals or count as completed goals.

To copy a name instead, open **My collection notes → Add entry → Read a name from a screenshot**. Choose a line from the image. A stack like “Wheat ×12” suggests “Wheat”. Check the spelling and choose the category and status before saving. New drafts start as **Wanted**. A screenshot cannot establish a discovery or change official totals. Cancel to leave the journal untouched.

### Add several names together

Open **My collection notes → Add several names**. Choose one category and one status for the group. Type or paste one name per line, or tap **Choose names from a screenshot**. Select just the lines that are names. **Review selected names** adds them to your draft, where you can fix spelling or add another image’s names.

Review the new names before saving. Repeated lines count once, and names already saved in that category keep their status, date and clue. If another window adds one of the new names during review, the journal keeps the draft and asks you to review the updated list before adding anything. To change an existing report, open its individual note.

For example, enter Blue fin and Gold beetle on separate lines under **Creatures**, keep **Wanted**, and tap **Save 2 as wanted**. You can now plan an outing for both. The first new name is first among equally relevant wants.

In Planet chat, try “Add Blue fin and Gold beetle to my wanted creatures.” The local MCP tool `add_collection_names` takes one category, one state and a list of names. The result tells you which names it added and which reports it kept. For a discovery you’ve already marked wanted, ask to update that entry individually.

To check names you copied from an Omnidex page against the public catalogue, ask “Which catalogue entries match these names?” Sprout compares each game name with the catalogue index on your device (`match_catalogue_names`), so the names aren’t sent anywhere. Only one exact entry resolves a name. Similar names stay unresolved, with their candidates, until you choose. Matching saves nothing. To read one entry in full, ask Sprout for it after a catalogue search. It shows the entry as Miracle Parade publishes it (`get_catalogue_entry`), or tells you the catalogue lists none.

## Start with a hint

Open **What did I see?** on the journal home screen. Choose a habitat and add any clues you remember, such as a small shadow or the hour in the game. Compare the field clues before tapping **Show possible names**. Changing a clue hides the names again. A missing shadow size or an uncertain changeover hour can leave a possibility open. One entry can lack both details.

You can keep a sighting even on your first visit offline. Open **What did I see?** and choose a habitat. If the phone has no usable directory, it shows your own clues without guessing a match count. Save them to your plan or try **Reload** when you reconnect. In chat, **Check clues** can open the same observation when a lookup fails. Nothing is saved until you choose to save the goal.

To come back later, tap **Keep clue in personal plan** from the home guide or **Keep clue in planet plan** during an outing. The draft keeps your observations in **Where I left it**. Give it a title like “Look near the bridge” and tap **Save**. You can find it again in that play plan by searching for the habitat or your own words. You can leave the minutes blank. Saving a clue leaves your collection unchanged. Public-guide-only chat has no save button.

In a chat with journal access, try “I saw a small shadow in the river at noon. Keep those clues as Bridge without revealing names.” Open the saved goal to check its clues. Correct a detail by saying “For Bridge, save the same small river shadow at 10 pm instead.” The automatic bookmark follows the correction. A bookmark you wrote stays in your own words.

Saw something else on your next trip? Open the same goal, tap **Add a separate sighting**, pick the clues, then tap **Add this sighting → Save**. Or tell Sprout “Add a separate sighting to Bridge. This one was in the river during rain.” Each report shows when you saved it and opens its own clues with possible names hidden. Reports stay searchable and travel with a play-plan export. You can remove one from the goal and save the edit.

Once you’ve marked a creature as discovered in this planet’s collection notes, open the story’s goal and choose **Link a discovery**. Pick the creature and save. You can now find the story by either its nickname or the creature’s name. If the identification turns out to be wrong, choose **Clear identification** and save. Your sightings, notes and collection report stay available.

In **First move**, tap **Check saved clues** before you choose how much time to spend on a sighting. If it’s already in this visit, look for the link beside the scheduled goal. Going back keeps your time estimate.

You can also tap **Check saved clues** under **Where I left it** or open the goal and use the same button. The guide starts with the original habitat, shadow and conditions, with names hidden. Try a different hour or weather without changing the saved observation. You can revise the bookmark and still search for the original clues. **Remove clues from goal** takes out the filters and clears the original automatic bookmark if it’s still unchanged. Tap **Save** to keep that edit or **Cancel** to undo it. Earlier text-only bookmarks remain searchable.

Try **My collection notes → Plan a creature outing → What did I see?** on the sample planet. Choose **Inland river**, a **Small** shadow and **Hexia** at noon. One entry fits and another lacks enough detail. Reveal the names and choose **Use Blue fin in outing**. That fills in your search. Only **Look for Blue fin** adds it to the wanted list.

In chat, ask “I saw a small shadow in the river. Give me a hint first.” The local tool is `narrow_creature_sighting`. It works in public guide chat, too. The **Check clues** link opens the same filters with names hidden. The phone matches clues against the [Miracle Parade directory](https://api.miracleparade.com/v1/critter?langs=eng) or the bundled sample. A match can’t confirm a catch.

If you’re offline or the catalogue asks you to wait, the phone can use public guide responses still in its cache when their policy permits it. **Saved reference** gives the response date. Creature and islet lists can have different dates. If the islet list is unavailable, you can still check creature clues and mainland conditions. Try **Retry islet routes** when you reconnect. Saved goals and your own notes remain available even if neither list is cached.

## What did I find?

Tell Sprout how something looks, such as “I found something dark red on the beach with little arms.” She compares your words with the public descriptions of creatures, gathered things and crops, then names the likeliest ones with where they live, what they sell for and your saved mark. One more detail usually settles it. A match is a possibility. If you’d rather keep the mystery, ask for a hint and she uses the clue search above.

Your words and marks are compared on the phone. The tool is `identify_what_i_found`. Descriptions are English, and some never mention a color.

## What can I catch?

Ask Sprout “What can I fish in winter, and where?” or “Which bugs only come in spring?” The local tool `find_what_to_catch` narrows the public creature list by kind (fish, bugs or shore creatures), season, in-game hour, weather, region or habitat. Each creature comes with the windows the catalogue lists and its catch notes, such as shadow size, islets and exhibit. **listed** means a listed window includes what you asked. **open** means the catalogue lists no limit on it, and **unconfirmed** means the listing could not be compared, including an exact changeover hour. Ask “What can I catch tonight?” for a check at 22:00 in game, or “by day” for noon. Among equally good fits with the same saved status, creatures that match the asked season, time or weather in every listed window come first.

Ask “Which missing fish can I catch together tonight?” Sprout compares the whole table and gives you a habitat, region, time and weather, plus alternatives when other creatures fit. A fish you discovered can still need donating. Sprout counts each needed kind once, tells you which ones leave when the season, weather or hours change, and keeps unmarked creatures separate. If you have no marks, you can still find the spot with the most listed kinds. A changeover hour or an unreadable window goes under **Check only**. Creatures found only on Starsea islets are listed apart, because each islet differs.

Ask “Which fish sell for the most tonight?” to put the highest listed one-star prices first with `best_paid_first`. Unconfirmed windows follow. A star breakdown appears when listed. Check the price for your catch in game.

On a planet, creatures you marked discovered or donated are told apart from ones you want or still need to donate. A creature without a saved mark stays unknown, because Omnidex totals cannot name one. Ask Sprout to skip the ones you have to see only the rest. This question never gives away a sighting mystery: it takes no description of what you saw and shows no catalogue descriptions. For “What was that shadow?”, Sprout uses `narrow_creature_sighting`, which gives a hint before any names. The phone reads Miracle Parade’s whole creature list and, unless you give a season or ask for the whole year, assumes the current season from its calendar. Your marks and the conditions you asked about stay on the phone.

Open **Almanac → What can I catch?**, or **What can I catch?** on a planet. **Now** uses the planet’s server and shows the game hour behind the list. In the Almanac, choose your server once. Pick a different hour or **Any** whenever you want. Choose a season and turn on **Only what leaves after this season** for the catches the next season doesn’t list. Those that need rain or snow come first. Ask Sprout “What can I catch in the sea right now?” for the same clock check. Season and weather stay open until you supply them, and a creature with no listed hours is a possibility to check in game.

On a planet the list comes in three groups. **Still needed on this planet** holds your wanted list, **No mark yet** holds creatures no note or gallery mark names, and **Already on this planet** holds what you marked discovered or donated. **Look for …** adds a creature without a mark to this planet’s wanted list. **Hide what this planet already has** leaves the first two groups. **Highest sell price first** reorders each group.

The page and Sprout use one planner, so both list the same creatures for the same choices. Offline, the page uses a creature list the phone saved earlier and shows its date. **Explore a sample planet → What can I catch?** lists four fictional creatures without a connection.

## Plan a creature outing

Choose **My collection notes → Plan a creature outing** to search English names and add a creature. **Listed here** shows where it can appear. Choose the season, weather and hour you see in the game. Stops with more catches that fit your report appear first. **Check conditions** marks catches with missing rules or an exact changeover hour. These break ties between stops with the same number of matches.

If you remember a clue, search **My collection notes** and tap **Plan an outing with this clue**. The outing uses the phrase across this planet’s wanted creatures, independent of the report date filter. Edit **Wanted creature or clue** to narrow the stops and later times, or tap **Show all wanted creatures** to clear the filter. In chat, try “Which of my wanted creatures did I mark near the bridge, and when should I look for them?” The local tool accepts the phrase as `query`.

**Location** can narrow the outing to Hexia, Taffeh or the Starsea islets. **Any** ranks islets and shows each creature’s clues across locations. A mainland catch window cannot qualify an islet stop. Confirm unlocks and sightings in game.

Open **Plan a creature outing** below a chat answer to try the same clue, location and conditions. When the assistant compares hours, each distinct search has its own link. The guide checks your current wanted list when you open it. In the offline **What am I looking for?** answer, a page with a wanted creature offers the same shortcut using your search text. The outing checks all wanted creatures matching that text, even those on other pages or outside the report dates.

Under **Your targets**, tap **Caught** beside a name to mark it discovered and recalculate the stops. **Undo catch** puts it back on the route. Both keep your clue and leave official counts alone.

On the sample planet, search for **Blue fin** and **Gold beetle**. On a rainy summer night at 22:00, Sample Bend shows Blue fin under **Fits your report** and Gold beetle under **Check conditions**. At noon only the beetle remains possible on that islet. **Later on the islets** suggests checking for the fish at 19:00 if those conditions hold. Choose dry weather and that suggestion disappears. On Hexia at 22:00, check again at 7:00 the next morning for Blue fin. The calculation uses your reported hour, independent of the phone’s time zone.

For a real outing the app reads the public [creatures](https://api.miracleparade.com/v1/critter?langs=eng) and [islets](https://api.miracleparade.com/v1/islet?langs=eng) from Miracle Parade. Your names, notes and filters stay on the phone for matching. The local assistant can call `plan_creature_outing` on a planet with an optional `biome` of `planetoid.hexia`, `planetoid.tafa` or `planetoid.starsea`.

## Check the next reward

Choose **Find my next reward** to compare known counts with the English Miracle Parade milestones. The phone matches Dishes, Furniture and Clothing directly. Enter individual counts for Fish, Insects, Shore-Dwellers, Crops or Flowers when you know them. Leave a field blank for unknown. If several rewards are equally close, choose one to save as a goal. Only the goal and its note persist from this screen. The next Archivist rank uses the latest dated score separately.

Before connecting a planet, open **Omnidex rewards** from the journal home screen or give the counts to chat in **My play plan**. This uses only the counts you enter and saves goals to the device plan. Open a particular planet to include its dated readings.

To put the closest reward first in a visit plan, ask Sprout “What should I do first? I want to finish my closest Omnidex reward.” The answer starts with the category to open and how many new discoveries the reward needs. Give a known count such as “I have 5 flowers” for a better match. Say “Always put my closest reward first” to keep that choice for this planet, and “Not this time” to skip it for one visit.

When Dishes alone is closest, **First move** and Sprout check one dish against your counted bag. Scheduled recipe batches, gifts and supplies held for later come first. Look for missing quantities and recount reminders after a gift or a finished recipe. Confirm the discovery mark and cooking conditions in game. Open **Discover a dish** for more choices.

On the sample planet, enter 0 for Fish to see two equally close sample rewards. In local chat, ask which reward is closest and give any known subgroup counts. The local tool is `plan_omnidex_rewards`. It requests the public table and keeps the selected planet and counts on the phone.

## Luca Arbor

Open **Luca Arbor rewards and costs** on a saved planet to see the next reward from its last dated tree level. You can also use **Luca Arbor guide** before importing a planet and enter a level yourself. Choose a node and enter how much Luca you have to compare its listed milestones. The phone fetches the public English table when you open the guide. It keeps the planet, level and budget on the device. Check which milestone you have unlocked in the game.

[Planet Journal guide](README.md) · [Plan a visit](README.md#plan-the-first-move-on-your-phone)
