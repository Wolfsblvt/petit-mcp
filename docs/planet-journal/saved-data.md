# Planet Cards and saved data

## Meaning

A saved Planet Card and an import from Files can describe the same planet. The journal keeps their readings and plans separate. Check the source, UID and server when choosing a plan.

## Connect a planet or import readings

On the opening screen, choose **Find my planet**. If the game page asks you to sign in, do that there, then open the planet you want to keep. Tap **Read this card**, check the name, region and reading date, then choose **Keep on this iPhone** or **Keep on this device**. Older development builds call these buttons **Open HoYoLAB Planet Card**, **Review this card**, and **Save to this device**.

The saved Card is available offline. It records the planet you opened. Account ownership and other roles are still unverified. If the game page fails to load the Card, check the sign-in and use **Reopen card**. The first-party data read has worked in a signed-in desktop browser. Physical iPhone sign-in and live reads still need verification.

To update a previously saved HoYoLAB card, open its planet and tap **Saved readings → Refresh Planet Card**. Open the saved planet on the HoYoLAB page, review the new reading, and save it to return to the same timeline. The app checks both UID and region before reading and saving. To add a different planet, use **Open HoYoLAB Planet Card** on the home screen.

For a newly connected HoYoLAB planet, the app checks for a newer Card when the reading is at least 15 minutes old and Dear Planet is active. The kept Card receipt and **Reading status** link to **Reading refresh settings**. There you can turn **Keep Planet Card current while using Dear Planet** off or on. An earlier opening-only preference is preserved, and the settings explain how to enable checks throughout the app or pause them all. This uses the single connected Card or the last selected connected planet. Open Card, First Move and Sprout views can adopt a newer reading for their exact saved planet. Your current time, order and packing choices stay in place. If HoYoLAB needs you to sign in or choose a planet, use **Planet Card for this visit → Refresh Planet Card**. The same button lets you check sooner. Plans based on a file use their imported readings. iOS can suspend checks when the app leaves the foreground.

**Clear game website sign-ins** stops these automatic Card checks. Saving a reviewed Card again reconnects with your previous foreground choice. Background checks must be enabled separately in settings if you want them. Check **Observed** in the visit to see the last successful reading.

**Planet chat** uses the same automatic check while the chat is open on screen. For an immediate check, choose **Refresh Planet Card** at the bottom, then review and save the matching card. The next on-device answer uses the latest saved readings. Earlier messages and the unsent draft stay in the conversation. To check the date and source directly, choose **Ask the journal → What’s in my latest planet reading?**

**Import progress readings** reads the Planet Card and Chronicle observations from a `petit-data export-readings` JSON file through Files. When a Chronicle reading supplies the separate record card's Omnidex progress label, the journal keeps it with that observation, including in personal reading exports and Sprout's reading lookup.

Your journal shows planet and galaxy names when the latest reading supplies them. The UID and region keep the history together through a rename. To see the name at a particular date, open that entry under **Saved readings**. In the sample planet, ask **What’s in my latest planet reading?** and open the reading to see Mooncake in Little Dipper. The earlier Planet Card says Pebble.

Personal readings exports include these names. Keep the file private. The on-device assistant can read the names. The app removes those two profile fields from the readings available to API chat and Apple Private Cloud Compute. Names you type in questions, notes or goals can still be shared with a provider when you choose to use it.

When the provider supplies them, **Profile activity** shows the registration date, last login and whether the profile was online at the time of the reading. Review these fields before saving a card or open a date under **Saved readings**. The app shows dates in your device time zone. **What’s in my latest planet reading?** reports times in UTC for the latest reading only. A past status cannot tell you who is online now or how long a session lasted.

### If sign-in stops

The game pages in Dear Little Planet use the app’s own sign-in session. Signing in on another device or in your browser leaves the app’s session separate. During use, Card checks and live web check-in reuse the open in-app Card when possible, and Starmigo retains its own page. Each successful check asks the game for new readings and verifies the selected Card’s planet and region. If a page stops working, the next check can reopen it. The game provider can still end a session or change the selected planet. **Reopen card** and **Reopen shop** let you check the game’s page yourself. If the app says a sign-in link leaves HoYoLAB or HoYoverse, return to the game page and choose a sign-in method it offers for the same account. If you have a readings file, use **Import progress readings** to keep working from that dated copy. A failed check leaves the last saved observation and its date available.

Starmigo uses its own game page in the app. Check **Observed** before selling from a saved display, and refresh the shop when its price period closes. [Read crop bids](crops-and-bids.md#compare-prices-and-plan-a-sale)

For optional checks while away from the app, open **Options → Reading refresh settings** and enable **Allow background reading checks**. With more than one saved connected Card, choose which one to use. Market checks also need the live price-check permission enabled in Market. iOS chooses whether and when it gives the app a background opportunity. A date in this setting means the app received an opportunity. Check the actual saved reading date to see whether new information arrived. Clearing game website sign-ins disables background checks too. This development feature still needs real background scheduling and provider verification on a signed iPhone.

## Follow progress over several visits

Open **Ask about this planet → How did my progress change over time?** This works offline. If a counter went from 10 to 13 and back to 10, both changes appear. Each page shows up to five consecutive comparisons in time order, starting with the most recent page. Use **Older comparisons** and **Newer comparisons** to move between pages, or **Open this comparison** to check both readings.

Choose **Reading source** to compare only readings from one source. **Compare from a date** includes the last matching reading at or before your chosen time as the starting point. When there is no such reading, the timeline starts with the first saved one and tells you about the gap. A shared timestamp cannot establish which reading came first.

## Compare two readings

The planet page shows the three newest readings. With two or more readings, choose **Browse all readings** for the full list. **Filter by day** starts on the day of the latest matching reading. Choose a day in your local time zone or tap **Show all dates**. When several sources are available, **Reading source** narrows the list.

Open a reading and choose **Compare with another reading**. Pick a second one from any date, even if both are older than your latest visit. The comparison puts the earlier reading first. If the timestamps match, the two readings can show different values without telling you which came first.

On the sample planet, open the oldest **Sample Planet Card**. Compare it with the latest reading to see the warning about mixed sources. Go back and choose **Compare with latest from Sample Planet Card**. Dishes rose from six to seven. Expand **Unfinished collections with the same count** to see Plants at three of eight on both cards.

From a journal answer or a chat that used your saved readings, choose **Open this reading** or **Open this comparison**. A comparison keeps the source and date selection used for that answer. Tap **From** or **To** to inspect either reading. If only one reading matches, choose another source or save a later reading before comparing.

To catch up after a break, open an older entry under **Saved readings** and choose **Compare with latest reading**. Both sources and dates appear above the changed counters. Expand either list of counters seen in just one reading to check coverage. The local assistant can also compare from a timestamp, using this planet’s last saved reading at or before that time.

Ask Sprout “I’m back after two weeks. What did I miss?” The phone checks the latest 20 announcements, events that ended while you were away, upcoming deadlines and codes to try. It suggests one first check even on a new planet. Give today’s game date if you know it. Your own changes appear separately. The phone filters the public lists locally and keeps your visit dates out of those requests.

If a different source supplied the latest reading, you can also compare with the newest later reading from the original source when one exists. Expand **Unfinished collections with the same count** to see matching counts and totals, least complete first. The local journal answer includes these too. Neither comparison infers how you spent the time between readings.

## Switch accounts or remove local data

**Switching accounts on the same phone?** Clear the website sign-ins. When **Website data cleared** appears, tap **Review home crop bids** before saving a new shop display. Starmigo supplies no planet ID. Keeping both accounts’ displays in one history can make the journal compare prices and stock across accounts. Anyone using the app on this device can still open saved readings after sign-out.

| What you want to do | Where to go | What changes |
| --- | --- | --- |
| Sign in again | **Options → Clear game website sign-ins → Clear sign-in** | Clears the app’s website data for both HoYoLAB and Starmigo and removes the saved web check-in. Planet readings, plans and shop history stay. |
| Forget a previous account’s shop history | **Home crop bids → Clear shop history → Forget all displays and visit codes** | Removes the displays, shelves, buyer list and seed board and cancels the shop reminder. Price targets and bag counts stay. |
| Remove one price target | **Home crop bids → Price watches → Stop watching** | Removes only the selected grade’s target. You can still review and remove targets without a shop display, including after restoring a plan. |
| Remove one saved planet | **Options → Manage saved data → Planet Cards** or **Imported planets** | Check the source, UID, server and counts before choosing **Delete this planet**. It removes the readings, rosters and plan for that planet in that journal. A copy under the other source stays. |
| Reset the device plan | **Options → Manage saved data → My device plan → Clear device plan** | Clears device goals, the device checklist, preferences, price watches and event, season and birthday reminders. Planet plans, shop history and the shop reminder stay. |

These controls leave exported files in Files. If you shared or copied a file elsewhere, manage those copies separately. To keep a planet before deleting it, [export its plan and readings](#move-a-planet-or-play-plan) and [back up its journal pages](README.md#take-your-pages-to-another-device). There is no undo. If only the plan was cleared, the app tells you and you can review the remaining readings again.

## Move a planet or play plan

To move a saved plan to another installation, open **My play plan → Transfer play plan** for device goals, or **Plan this planet visit → Transfer play plan** on the planet you want to move. Choose **Export this plan to Files** and a private location accessible from the other installation. The JSON file contains that plan’s goals (including completed ones), notes, dated bookmarks, saved sighting clues, recipe and gift details, bag counts, visits, time budget and collection focus. A planet plan also includes its UID and server.

The private plan file carries any dated notes you saved under **Quick gifts** for that plan, including the calendar day you chose. Device notes appear under **Almanac → Quick gifts**. Planet notes appear when you open **Quick gifts** under that planet’s **Cook and give** section. Save the two plans separately if you use both routes.

For a planet, **Save both files in the journal folder** saves a copy of the readings and the play plan in the app’s folder in **Files → On My iPhone** or **On My iPad**. Look for Dear Planet or Planet Journal in earlier builds. The two files share a timestamp. Check that the app shows both names. If only the readings could be written, keep that file and export the plan separately. These files contain your planet ID and personal progress. Before deleting the app or erasing the old device, copy both files out of the app’s folder to the new device or another private location you can still access. [How iOS handles app deletion](https://support.apple.com/en-us/108429)

In the newer source preview, tap the `.petitreadings` file to review its planets, then choose **Import these readings**. Once the planet is saved, tap its `.petitplan` file, pick the matching plan and compare it with the saved version before restoring. For a device plan, pick **My device plan**. The in-app import buttons below also work with the original JSON files. [Open a card or backup from another app](README.md#take-your-pages-to-another-device)

To choose another location for the readings, use **Export this planet’s readings to Files** on the same screen. This second file holds the selected planet’s saved dates, sources, progress counters, observed resident names and favor levels and any profile activity, including login times. You can keep these exports in the app’s folder and share them from Files, or save them to another private location. On the new installation, choose **Import progress readings** from the journal home screen. In Files, use **Browse** to open the folder where you saved or received the readings file. Select it to add the planet under **Imported planets**.

Open the matching planet’s plan or **My play plan** for device goals. Choose **Import a plan from Files**, select the play-plan file, review the two summaries and tap **Restore this plan** to replace the selected plan. The file includes any saved checklist and checkmarks. Restoring a file without one clears the current checklist. Export the current version first if you want to keep both. Other planets keep their own plans. Market observations and website sign-ins live separately.

In **Review import**, open **Dated Neighbor notes in this file** to see the notes and their dates before restoring. If the file supplies notes, the preview lists the current notes it will replace or remove. Keep a private backup of the current plan first if you want both versions. Backups without a note set keep the notes already in the selected plan. Plan format version 12 carries the note set, even after you remove its last note. Review which notes an empty set would remove before restoring. Transfer those notes with the private plan file. The desktop companion transfer carries its own set of records.

Development builds that support personal steps include those steps and their checkmarks in the play-plan file. Look for **Your steps in this file** before restoring. An older file without the steps replaces the current plan with an empty list of personal steps.

### Find your exported files

When exporting separately, check the destination before saving each file. Files can reopen **On My iPhone** even if you saved the first file in the app’s folder. Open the same private folder for both files so you can find them together.

If you copy an export into the app’s folder in Files, its name appears directly in the app when you import. Tap the readings file on the home screen and the plan file in the corresponding play plan. Use **Browse other locations…** to pick a file from iCloud or another provider.

### Transfer to the desktop companion

In a planet’s **Transfer play plan** screen, **Desktop companion transfer** previews the portable player records this build can move between the phone and the Python companion. It supports player-reported Omnidex counts, dated recipe book and museum donation marks, catalogue ingredient counts, Dough history, categorized collection notes, visit marks, reported gifts, cooking progress, Neighbor chats and requests, Bond levels, Snowfall and Crown-bed reports. See [remembering a gift](tasks-and-neighbors.md#plan-a-neighbor-visit) for how a gift differs from a visit mark. Import a `petit-player-v1` through `petit-player-v34` file, review the new records and skipped rows, then confirm. Conflicting records stay on the device and rows from other planets stay in the source file. Day-only visits stay in the phone’s plan backup because a portable visit requires an exact time.

A plan with earlier Dough counts uses `petit-play-plan-v11` in the phone’s plan backup and `petit-player-v34` for desktop transfer. On portable import, Dough counts on other dates join the planet’s history. The device keeps its amount when the file disagrees at the same time.

A saved Bond reading travels with its level, observation time, source and report ID. Portable exports with Bond readings use version 33. Native play-plan backups with Bond readings use version 10. Files without these readings keep the format their other records require.

Version 31 carries goals with the original and later pages from the selected planet’s journal. The pages travel with their words, corrections and original pictures. Open the goal to see its pages again. Other books, private pages and unlinked pages stay in their own backups. If a local page differs from the incoming one, the phone keeps the local copy and skips the linked goal. If the plan changes while the phone is saving pages, review the file again to finish importing the goals.

Version 29 carries goals with a decorating look, a finish date or both. Choose the planet plan where you want these shared desktop goals. The phone keeps the look with the goal for the next export. The preview names details that stay in the original file, such as a crafting list. Reopening a goal clears its finish date.

Use a matching Python restore version with `petit-data restore` and a fresh player directory. Keep the original file and the phone’s backups of your plan, progress readings and journal. The preview identifies journal take-back decisions by scope and page ID. The original archive retains those decisions, journal pages with pictures and visit-only notes. Use the existing backups for other goals, preferences, market and reading history, and task boards.

The portable file uses the latest dated count for each confirmed catalogue item, including crops in the market bag with an unambiguous catalogue link. Market-grade details and crops without that link stay in the phone’s plan backup. When you import, the preview shows both dated counts if the file conflicts with a saved ingredient count or with an equally recent or newer linked market count. Counts that may need checking after a later gift or completed recipe remain with their original evidence. The preview names the count and why it needs a recount. A named gift may need an available public catalogue name to identify the affected stack. When the catalogue is unavailable, the preview explains the uncertainty and leaves potentially affected counts in the source. A legacy Dishes note can carry a canonical recipe association when the public dish guide identifies one exact recipe. Unresolved notes retain their own identity, and the preview explains that their exact recipe planning association stays unresolved. These catalogue requests use public lists and keep the player's notes and bag contents local.

[Dear Little Planet guide](README.md) · [Plan a visit](README.md#plan-the-first-move-on-your-phone)
