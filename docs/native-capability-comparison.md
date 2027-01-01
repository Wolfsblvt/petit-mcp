# Native capability comparison

## Meaning

This page compares what a player can do through the Python MCP servers with what the same player can do in Dear Little Planet on iPhone and iPad. It compares abilities, not tool names: the two products often name one ability differently, and one server tool can correspond to several phone tools or to an app screen. Each row says whether Sprout can reach the ability from chat, whether only the app screens offer it, whether the phone still lacks it, or whether it has no meaning on the phone. It exists so that a missing Swift operation stays visible instead of becoming an unrecorded product decision. Server tools live in `products/mcp/petit_mcp`, phone tools in `products/ios/Sources/PlanetTools`, and Sprout reaches phone tools through the local MCP session described in [Native companion](ios-companion.md).

Standing terms used below:

- **Same**: the phone offers the ability through Sprout with matching results for the same evidence.
- **Differs**: the phone offers the ability through Sprout, with a named difference.
- **App**: the phone offers the ability on an app screen, and Sprout cannot carry it from chat.
- **Gap**: the phone does not offer the ability yet.
- **No phone meaning**: the ability exists because of the hosted or desktop deployment and has nothing to stand for on a phone that reads and stores its own data.

The phone keeps everything on the device. Where the servers distinguish a private single-player server from the hosted community server, the phone behaves like the private one.

## Planner parity added with Sprout's planners

The phone offers `plan_furniture`, `plan_decorating`, `plan_crafting_session`, `get_play_preferences` and `update_play_preferences`. The [native fixtures](../products/ios/Tests/PlanetCoreTests/NativeToolParityTests.swift) exercise shop currencies, temporary offers, owned pieces, Home Rating tiers and shared crafting counts. `plan_goal_shopping`, one list for all open goals, is on both servers only for now.

- **Furniture**. The phone matches exact names and IDs against the whole public furniture table. A shared name asks the player to choose. It uses currency-bearing shop rows and keeps temporary offers apart. The server in this checkout also returns a bare catalogue value.
- **Decorating**. Sprout suggests sets and pieces from the player’s words and explains each match. Open a set or name pieces, tell Sprout what you have and ask for a budget in one currency or Home Rating. The Home Rating rules come with the houses they open and what each house costs. Sprout accepts game names and keeps this answer in the conversation.
- **Crafting session**: same fit and the same smaller-batch or extra-craft suggestion. A saved recipe goal uses its saved batch size on both sides: `save_goal` crafts on the server, `change_play_goal` crafts or the goal editor’s Batch stepper on the phone. With one recipe, the phone says the largest batch the recorded counts cover where the server suggests trying that batch.
- **Play preferences**: the server keeps one default visit length, collection focus and reward priority per player. The phone keeps them per play plan, because each planet already owns its usual visit length, collection focus and Omnidex rewards, and the personal plan has a visit length only. Omitting a field keeps it and null forgets it, as on the server. Every change reports the previous values and the exact call that restores them.

## Shopping, selling weeks and cooking

- **Shop prices**. Ask Sprout what Loomix sells, open a shelf by ID or ask what fits 500 Footprints or 80 Omni-Vouchers. `browse_shops` gives the cheapest priced listing per currency on each shelf. For Glenn’s Goods it also counts what each higher shop level adds, for “Is it worth upgrading my stall?” Ask for a kind such as Lighting to see every listed lamp and lantern. If no shop lists an item, Sprout says whether the catalogue knows it and offers close names. A budget checks one offer at a time. With `affordable` and a currency it uses the open planet’s dated count. Check stock in game. The phone matches game names and reads the whole shops, Giftarium and currency tables on device.
- **Spending questions in guides**. Ask “What should I spend my Omni-Vouchers on?” A spending question about one supported currency adds up to 20 prices for a single shelf or the cheapest listing on each matching shelf. The phone asks the public guide for a fixed topic for that currency and compares the published offers locally. Use `browse_shops` with an amount to compare individual offers.
- **Selling**. `get_greenmarket_weeks` finds the current and next featured weeks for a crop across the whole calendar. Use `include_weeks` on a harvest or bag sale to add the dates to a saved price comparison. The phone uses the game server when known and labels the UTC fallback. Compare bids for the grade before selling.
- **Earning Dough**. Ask what sells best now. Sprout checks the spare bag, prices, catch windows and gathering clues, then compares one cook with selling its ingredients. The phone keeps player words and counts local. [Earning Dough tonight](planet-journal/crops-and-bids.md#earn-dough-tonight)
- **Eating before an activity**. Ask what to eat before fishing. `find_dishes_from_my_bag` accepts an activity in `meal_effect`, reads the game language and English, and checks Chef Level and the bag. When the wording differs, Sprout can match the activity to a listed eating effect and check again. A gift effect has its own trigger and chance.
- **Gifts without a roster**. `plan_neighbor_gift_round` checks spare counts after reserves, open recipes and other gifts. It names possible recipients and asks who lives here. The phone can use cached public tables and saved visit choices offline. Check eligibility and recount spent stacks in game.
- **Cooking**. `plan_memo` links the oven and blender to Mobai’s Memos. A later gift report can put a recipe count in doubt. The bag check names the stack, its count and the gift. Give Sprout an updated count for this check or save a fresh count to reuse it.
- **Rain**. Ask what comes out in the rain without a wanted list. `find_what_to_catch` names creatures and habitats using the conditions you give. With an empty list, `plan_creature_outing` can also answer a question about those conditions.

## Everyday answers

Five abilities players meet most were closed or corrected together. The offline parity tests also cover the saved batch and one-off counts.

- **Saved batch size**: same evidence, same fit. A recipe goal saved with 3 crafts reserves three crafts in visit packing, bag checks, `plan_crafting_session` and `lookup_cooking_recipe` unless that check names its own crafts. One craft is stored as absent, so older goals and backups open unchanged.
- **Counts for this check only**: same evidence, same result. `lookup_cooking_recipe` takes `counts_for_this_check` by catalogue item ID, as `plan_recipe_from_journal` does on the server. A given count replaces the saved count for that answer, including zero, is labelled as not saved and never triggers a recount reminder. Nothing is written to the journal. Personal labels and `price_surplus` cannot use one-off counts.
- **Visit notes**. Tell Sprout “I visited Tika yesterday” or give a date or exact time. `set_neighbor_visited` keeps a day-only report in the device’s time zone with the time unknown. `list_neighbor_visits` recalls it and the player’s note. **Plan Neighbor visits** still offers today’s mark and note. Exact visits travel in the portable player file. Day-only visits stay in the native plan.
- **Pages about a Neighbor**. On-device Sprout can also count the pages that name the Neighbor in the open planet’s journal and the personal journal. The answer previews the newest three, uses a correction when one exists, and links to the whole pages. Pages set to “Just for you” stay out of recall. The phone keeps separate gift reports in its gift history.
- **Reward priority**. Choose **Omnidex reward first** in **First move** or ask Sprout for `plan_play_session` with `prioritize_reward`. The choice applies to this visit. A saved preference supplies the starting choice. One-visit `subgroup_counts` imply priority. When Dishes alone is closest, Sprout checks the recipe book, Chef Level and cookware, then compares one dish with the bag after the visit’s reservations. The answer names shortages, uncounted ingredients and stacks to check again. Confirm the discovery mark in game.
- **Private pages**: this was never a gap. Since the page editors gained “Just for you”, a private page has stayed out of Sprout’s recall, outings, landmarks, Sprout’s picture access and shared albums unless the player includes private pages. It stays readable in the journal and can be opened to Sprout again from the same switch. An earlier version of this page listed it as missing.

## Questions Sprout can now answer

`plan_seed_planting`, `compare_crop_bids`, `get_chef_level_requirements`, `get_catalogue_entry`, `match_catalogue_names` and `record_named_bag_counts` give Sprout the same answers the servers give for the same evidence, and `delete_play_goal`, `forget_collection_entry`, `remember_journal_page`, `correct_journal_page`, `forget_journal_page` and `undo_journal_save` let Sprout carry out those changes when the player asks. `tests/test_native_remaining_parity.py` and `products/ios/Tests/PlanetCoreTests/RemainingQuestionsTests.swift` feed the same synthetic evidence to each runtime.

- **Reading answers** stay reading answers. Names the player typed or transcribed are matched against the downloaded catalogue index on the device, and only fixed public tables or entries are requested.
- **A change names the exact thing.** Deleting or forgetting needs the goal’s ID and title, or the note’s category and name. A wrong or missing match changes nothing and says so.
- **Take back a deletion.** Both servers and Sprout use the reply’s `undo_id` once. The phone keeps these copies while the app runs. A new save retires the old receipt. A journal page saved in this conversation can be taken back while it is unchanged, as the chat’s own Undo does.
- **Withdrawn pages stay out of reach.** A journal page the player kept away from assistant recall cannot be found, corrected or forgotten from chat.
- **Evidence stays separate.** Catalogue entries and reference prices are reference data. A planting estimate prices only shortages the player counted. A name that matches several entries stays unresolved rather than guessed.

## What to catch, who would like this, and varied gifts

`find_what_to_catch` and `find_who_likes_item` exist on the phone with the servers' names and meaning. `products/ios/Tests/PlanetCoreTests/CatchAndGiveTests.swift` feeds the phone the same synthetic catalogue as `tests/test_catch_and_give.py` and checks the same answers.

- **Homes for creatures**. Ask Sprout or either server about keeping a fish, a named creature or pets. On the phone, open **Creature outing → Homes for creatures**, or **Where could it live?** under a creature in the search results or wanted targets. The guide shows furniture dimensions, acquisition, listed recipes and dated bag comparisons, catch clues, and Vignette attractions. Species fit, capacity and taking creatures out are unconfirmed. Saved discoveries describe past finds. Whole public tables supply the reference data, and the bag and catches join locally.

- **What can I catch**: the phone accepts “tonight” and “by day” and ranks time and weather matches alongside seasonal ones. Both take `gone_next_season` for what disappears when the season ends, and `best_paid_first` for listed one-star sell prices, with unconfirmed windows last. The time filter change is in [#330](https://github.com/Wolfsblvt/petit-mcp/pull/330). “Listed”, “open” and “unconfirmed” keep their server meaning, and a creature with no saved mark stays unknown. The question takes no description of a sighting and returns no descriptions, so a hint-first mystery stays unspoiled. The open planet's collection notes and gallery marks join on the device; there is no planet argument. Creature names follow the selected game language.
- **Who would like this**: same reactions and reasons for the same evidence. An exact gift listing and a liked or disliked trait stay labelled apart, a Neighbor with both is mixed, a Neighbor with no listed reaction is unknown, and shopkeepers are left out. The open planet's roster comes first with Card favor, and `clock` checks the gifts reported this game day. Item names match in the game language or English. English plurals work and close names come back as choices. The phone reads the whole Neighbor list, name index and item table, so no item, Neighbor or roster name reaches the source.
- **What should I catch tonight, and who would love it?** Sprout and **Planet questions** use the same local answer. It compares all matching catches with public gift preferences before choosing the first page. It names saved residents first within each catch, accounts for gifts recorded since reset and labels exact listings and likely matches separately. When the gift table is unavailable, catch windows are still useful.
- **Varied gift dishes**: the phone's gift round already reserved each suggested dish's ingredients for the stops after it, so it never suggested one dish to everyone. It now also names a dish that only fits if an earlier stop's dish is dropped, as one the player could cook, with the stop it competes for ingredients with and nothing set aside for it.
- **Cook a Dish Footprint**: this was never a gap. A task on the phone's board always carries its objective from the English public task table, so recognising an open “Cook a Dish” task never depends on a display language. Fish or seafood cooking tasks still get no dish.

## Answers without a chat

A phone without a language model reaches these answers from the Almanac and from a planet: **What can I catch?**, **Where do I buy it?** and **Make it mine**, which holds **Decorate**, **How do I get this piece?**, **Plan an outfit** and **What can my bag craft?**. Each page calls the planner Sprout calls. `CatchGuide.answer`, `shopAnswer`, `DecoratingGuide.answer`, `RecipeGuide.furniture`, `OutfitGuide.answer` and `CraftGuide.answer` return rows, and Sprout’s reply is the text of those rows, so a page and a chat reply cannot name different pieces, prices or creatures for the same evidence. The [native fixtures](../products/ios/Tests/PlanetCoreTests/NativeToolParityTests.swift) check the rows beside the text.

- **Offline**. Each page requests fixed whole public tables and falls back to a copy the phone saved earlier. The furniture page also requests a piece’s recipe by its public slug when the recipe list omits the materials. A saved copy shows its date and what to check in game. A game language without a saved copy uses the saved English copy.
- **Private records**. A bag, wardrobe, wanted list or typed count is compared on the device. No request carries it.
- **Differences from chat**. The furniture page finds a piece by typing part of its name and then asks by furniture ID. Sprout still needs the exact name or ID. The pages save nothing except **Look for …** on the catch page, which adds a wanted creature to the open planet.
- **Planting and gifts**. **What should I plant?** and **Who would like this?** open from the Almanac or a planet. The crop page uses `plantingComparison` and passes a selected crop to seed shopping. The gift page uses `GiftFinder.lookup` for a bag item or name. Sprout reads the same rows. The [gift fixtures](../products/ios/Tests/PlanetCoreTests/CatchAndGiveTests.swift) check reasons, roster order and the requests made.
- **Tonight**. The Almanac and each planet open **Plan a Starsea voyage**, **Earn Dough tonight**, **Whose friendship first?**, **Close achievements** and **Visit a friend**. Sprout and the pages share `VoyageGuide.tonight`, `CatalogueReader.doughPlan`, `NeighborBonds.compare`, `AchievementGuide.shortlist` and `CatalogueReader.friendVisit`. The page puts the suggested Neighbor first and shows all holds and recounts. Sprout keeps catalogue order and its shorter list of bag checks.
- **Sample planet**. The catch, planting, gift and Tonight pages have practice rows. The shop and Make it mine pages need a public table.

## Comparison by ability

### Goals, plans and what to do next

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Save, edit, finish or reopen a goal | `save_goal`, `edit_goal`, `finish_goal` | `change_play_goal` | Same for saved batch sizes |
| Keep a finished goal’s moment | `finish_goal` with `journal_page` | **Keep this moment** in the app, or `change_play_goal` then `remember_journal_page` with `goal_id` | The phone can finish the goal even if the page save fails. A linked page and goal can be opened from each other |
| Delete a goal | `delete_goal` | `delete_play_goal`, Play plan screen | Sprout requires the goal’s ID and matching title. Pausing with `change_play_goal` keeps it |
| Bring back a deleted goal | `undo_goal_deletion` | Same name in Sprout | Restores the goal and available page links. The servers also require the goal ID |
| Find goals and bookmarks | `list_goals` | `list_play_goals` | Same |
| Remember why a goal mattered | `save_goal` with `journal_page`, `edit_goal` with `add_journal_page`, `list_goals` | Goal editor, `search_journal_pages` with `goal_id` | Both follow the original and later pages. The phone transfers links from the selected planet in v31 |
| Which goals use this ingredient | `find_goals_by_ingredient` | `list_play_goals` with ingredient words or an exact item ID | Same ability |
| Choose a first move for the time available | `what_should_i_do_next` | `plan_play_session`, First move screen | Both check the counted bag for one reward dish after reservations. The phone uses scheduled recipe batches, gifts and goals held for later |
| Remember play preferences | `get_play_preferences`, `update_play_preferences` | Same names | Differs: per plan; `prioritize_reward` on planet plans only |
| Before the next reset | `plan_before_reset` | Same name | Same |
| Setup or blueprint checklist | `plan_setup_requirements`, `plan_saved_setup_goal` | Screenshot importer saves the checklist on a goal; `list_play_goals` with a goal ID compares it with the bag | App for capture, Sprout for the comparison |
| Saved daily task board | `get_saved_task_checklist`, `save_task_checklist`, `set_saved_task_done` | `list_saved_tasks`, `save_daily_tasks`, `add_saved_task`, `set_saved_task_done` | Same |
| Find daily tasks | `search_daily_tasks` | Same name, plus `plan_daily_tasks` for open tasks | Same |

### Recipes, cooking and crafting

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Plan one recipe against the bag | `plan_recipe`, `plan_recipe_from_journal` | `lookup_cooking_recipe` | Same for `counts_for_this_check`; a saved goal also uses its saved batch |
| Plan several crafts from one bag | `plan_crafting_session` | Same name | Same; see above |
| Plan a furniture piece | `plan_furniture` | Same name, **How do I get this piece?** page | Both offer pieces when only part of a name fits, and say whether they can be dyed and how. Phone prices come from currency-bearing shop rows |
| Decorate a room or garden | Server change in [#326](https://github.com/Wolfsblvt/petit-mcp/pull/326) | `plan_decorating`, **Decorate** page | Read-only look with game names for pieces and sets |
| Suggest or price a player outfit | `plan_outfit` | Same name, **Plan an outfit** page | Both use published sets, named pieces and dated clothing counts. The phone uses `use_saved` for the open planet. Incomplete suggestions name the open slots and quote a subtotal for the listed pieces |
| Find crafts from my materials | `find_crafts_from_my_bag` | Same name, **What can my bag craft?** page | Each design gets the same bag. The phone uses `use_saved` for the open planet and `said_counts` for this check only. An open amount leaves its shortfall and batch limit unknown |
| Find crafts worth selling | `find_crafts_from_my_bag` with `for_dough` | Same tool, or **Recipe guide for this planet → Crafts worth selling** | Both compare listed furniture and material prices, rank gains from free stock, show losses and keep extra `keep_in_bag` quantities. The phone also uses its saved gift plans. Test the buyer with one piece before making a batch |
| Earn Dough tonight | `plan_earn_dough` | Same name | Both protect goals, gifts and collection needs, then compare per-item prices and dish alternatives. The private server and phone can use a saved Starmigo display. On the hosted server give a shared shop label. |
| Get ready for a friend’s visit | `plan_friend_visit` | Same name | Both cover hosting and visiting with spare stacks, the gift materials, flowers and one place to catch together. A cloud chat on the phone gets no journal pages, so it asks what to show |
| Something bigger over several days | `plan_bigger_project` | Same name | Both split one gap over the days and put a saved goal first. The hosted service needs a Home Rating said in chat |
| A checklist for this week | `plan_my_week` with 2 to 14 `days`, ticks through `finish_goal` | Same name for seven days, ticks through `change_play_goal` | Both list event deadlines, birthdays and open goals. The servers match a tick by item ID, the phone by the kept title |
| Name something from its looks | `identify_what_i_found` | Same name | Both compare look words with the public descriptions and keep saved marks beside each possibility |
| Make room in a full bag | `review_bag_space` | Same name | Both reserve open plans and learned recipes before showing spare units. The phone pages through 12 stacks at a time after checking the whole bag. Spoken counts apply only to this answer |
| What can I cook from my bag | `find_dishes_from_my_bag` | Same name | Both MCP servers accept everyday ingredient kinds such as mushrooms in `said_counts`. The phone uses `browse` for the public menu and `ingredient` for a game name or ID. Both support `dish_type`, `best_paid_first` and `one_ingredient_away`. Estimated sale comparisons use reported dish proficiency or show a possible range. The phone also shows the one-away groups in **What can I make?**. |
| Undiscovered dishes | `plan_dish_discoveries` | Same name | Both filter by dish type and can rank by listed minimum price. The phone matches ingredients in the game language or English |
| Chef Level plan from saved progress | `plan_cooking_progress` | Same name | Same |
| Published Chef Level milestones without a planet | `get_chef_level_requirements` | Same name | Same: the level is the player’s report, and a level the table skips stays unlisted |
| Quest dishes by title, Memo or ingredients | `resolve_quest_dish` | Same name | Sprout accepts one ingredient or a list in any catalogue language. Each needs its own slot. The recipe screen still takes one ingredient |
| Cooking screen reports | `record_cooking_report`, `list_cooking_reports`, `forget_cooking_report` | Same names | Same |
| Recipe book marks | `compare_recipe_book`, `record_recipe_book`, `list_recipe_book`, `forget_recipe_book_entry` | Same names | Same |
| Uses of one item | `find_item_uses` | Same name | Same |

### Bag, gathering and Vignettes

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Read dated bag counts | `list_ingredient_counts` | `get_crop_bag` | Same ability |
| Find what’s rarest or worth most in the counted bag | `review_bag_space` | Same name | Both use listed creature rarity and normal Dough per item. Prices can still be known when a count needs checking |
| Record or forget counts | `record_bag_counts`, `record_ingredient_count`, `forget_ingredient_count` | `change_crop_bag`, Backpack screen | Same ability |
| Keep the bag up to date after gaining or using items | `change_bag_by_name`, `undo_bag_change` | Same names | Both use one change ID for the whole report. Uncounted stacks stay unknown. A gain preserves a pending gift recount. Undo leaves later edits alone. Receipts stay local to the journal and are omitted from exports |
| Record counts by displayed name | `record_named_bag_counts` | Same name, plus the Backpack screenshot importer | A count the player reports is recorded as of now, so a screenshot needs its capture time. A newer count already on the planet is kept and reported instead of failing the whole batch |
| Gathering trip | `plan_gathering_trip` | Same name | Same |
| Vignettes | `discover_vignettes`, `plan_vignette` | Same names, plus `save_vignette_goal` | The phone can keep the checklist as a goal. Player wording follows the app language, and bag comparisons run on the device |
| Wallet | `get_recorded_wallet` | Same name | Same |

### Market, shop and crops

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Read a dated Starmigo display | `get_market_observation` | `get_home_crop_bids` | Same ability; the phone’s display belongs to the device, not a planet |
| Fresh Starmigo reading | `refresh_player_data` | `refresh_market` | Same ability |
| Sell a harvest | `plan_harvest_sale`, `find_crop_buyers` | `get_home_crop_bids` with a harvest | Same ability |
| Sell recorded surplus | `plan_recorded_harvest_sale` | `plan_bag_sale` | Same ability |
| Compare two bids the player supplies | `compare_crop_bids` | Same name | Same: it only multiplies the two supplied bids |
| Assess home bids and price history | `assess_home_crop_bids`, `get_crop_price_history` | Same names | Same |
| Shop shelf changes | `get_shop_stock_changes` | Same name | Same |
| Find a seed or good | `find_shop_stock` | Same name, plus `find_seed_listings` for the saved seed board | Same |
| Price watches | `watch_crop_price`, `list_crop_watches`, `forget_crop_watch` | `change_price_watch`, `check_price_watches` | The phone can notify once per watch and price period after a qualifying check. Turn it on in Market. Sprout can read the setting. |
| Price alert delivery history | `get_crop_alert_history` | None | The phone remembers the last alerted period to avoid repeats. Tap the notification for the crop, price and observation time. |
| Browse shops, shelves and what an amount buys | `browse_shops` | Same name, **Where do I buy it?** page | Same shelves, offers and one-currency budget. The open planet’s dated count stands for `affordable` |
| Seed shopping | `plan_seed_shopping` | Same name, **Plan seed shopping** from Crop care or **Where do I buy it?** | Same |
| Decide what to plant | `compare_crops_to_plant` | Same name, **What should I plant?** | Both compare seed costs, seedling stages, regular and Dreamcrown prices, Greenmarket ranges and featured weeks. The phone can also show the seeds you counted and crops you already planted alongside the comparison. Neither source gives growing hours |
| Seed purchases for planting targets | `plan_seed_planting` | Same name | Both price counted shortages. The phone shows the dated saved home shelf and seed board, checks home first and suggests visit codes covering the most remaining names. Expired and unconfirmed periods give no stop. Without a trip budget it uses the planet’s last recorded Dough |
| Crop grades, care and breeding | `plan_crop_care`, `plan_crop_breeding` | Same names, plus `lookup_crop_grade` | Same |
| Hair dye from flowers | `plan_hair_dye` | Same name | Both show the family, random shade, flower pairs and gaps. Sprout checks the open planet. Spoken counts apply to one answer |
| Flower breeding and seed choices | `plan_flower_breeding` | Same name | Both show color choices and ordered crosses. Whole plants reported in the garden determine which pairs are possible. The open planet supplies dated evidence about picked flowers. Seed steps show published offers or describe other ways to get a parent |
| Crown bed reports | `record_crop_field_report`, `list_crop_field_reports`, `forget_crop_field_report` | Same names | Same |
| Seasons and featured crops | `get_game_calendar` | Same name | Same |
| Interactive season calendar view | `show_game_calendar` | Calendar views in the app | App; the server view is an MCP App surface |

### Planet readings and progress

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Latest saved planet or Planet Card | `get_saved_planet` | `latest_planet_reading` | Same ability |
| Fresh Planet Card | `refresh_player_data` | `refresh_planet_card` | Same ability |
| Battle Chronicle profile through the SDK | `get_planet_snapshot` | Planet Card and account readers | No phone meaning: the phone reads its own sources and does not ship the Python SDK |
| Compare readings | `get_observed_changes` | `compare_planet_readings` | Same ability |
| Progress timeline, coverage, returning brief | `get_progress_timeline`, `get_reading_coverage`, `get_returning_player_brief` | Same names | When no reading covers the requested start, both can preview up to four recallable pages from the selected planet and personal journal, with up to two picture references and a count of the older pages. The phone opens the original pages from progress history. Both add a separate game recap with `away_days` or `include_game`. The phone uses `offset` for more collection reports |
| Sources and refresh options | `get_connection_status` | `get_reading_coverage` and the account screen | Same ability |
| Residents and favor | `get_observed_neighbors` | `get_resident_roster`, `compare_neighbor_rosters` | Same ability |
| Achievement tiers | `plan_achievements` | Same name | Both use the dated Omnidex count and saved recipe and donation marks. Home Rating is available from a local record card or a count you give the assistant. The hosted card omits Home Rating |
| Omnidex progress and rewards | `get_collection_progress`, `plan_omnidex_rewards` | Same names, plus `next_collection_visit` | Both give a valid official reading priority for the same track, then a one-visit count, then the saved player report. A combined Creatures total leaves fish unknown |
| Remember “62 of 120 fish” | `record_omnidex_count`, `list_omnidex_counts` | Same names | Both keep the latest dated player report per track and planet. The servers take a report with UID, server and observation time. The phone uses the open planet and defaults to now. Counts identify no individual entries |
| Luca Arbor | `plan_luca_arbor` | Same name | Both list each node's Luca prices before one is chosen and tell Luca apart from Luca Fruits |
| Web check-in | `get_web_check_in`, `get_web_check_in_calendar` | `check_web_check_in_now`, `get_saved_web_check_in`, `get_web_check_in_calendar` | Same ability |

### Collections and the Omni-Gallery

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Find and record collection entries | `list_collection_entries`, `record_collection_entry`, `add_collection_names` | Same names | Same |
| Mark a saved entry discovered or wanted | `set_collection_state` | `record_collection_entry` with a state | Same ability |
| Record a page of named entries with catalogue IDs | `record_collection_page` | Same name, with names and game language or matched IDs | Both preserve earlier clues. The phone resolves exact matches locally and asks about ambiguous names. `add_collection_names` still accepts personal labels |
| Tick off caught creatures | `record_catch`, `take_back_catch` | Same names | Sprout matches the game language and English, counts known named discoveries by kind with `list_omnidex_counts` and uses IDs for catch suggestions. Undo uses an in-app receipt and skips later edits |
| Forget a collection entry | `forget_collection_entry` | Same name, Collection notes screen | The phone uses category and exact name. The servers use planet and entry ID |
| Bring back a forgotten entry | `undo_collection_forget` | Same name in Sprout | Restores the original report time and note. The servers also require the planet and entry ID |
| Match transcribed Omnidex names to the catalogue | `match_catalogue_names` | Same name; `compare_recipe_book` matches recipe labels | Matching runs on the device and saves nothing, as on the server |
| Omni-Gallery marks and plans | `record_museum_donations`, `list_museum_donations`, `forget_museum_donation`, `plan_museum_donations`, `plan_saved_museum_donations` | Same names | Same |
| Combine gallery observations and check progress | `compare_museum_reports`, `plan_saved_museum_donations` | `plan_saved_museum_donations` | Both count published creatures by hall and exhibit. Conflicting marks are separate. Unmarked creatures stay unknown and appear by name only on request |
| Creature outings and sightings | `plan_creature_outing`, `narrow_creature_sighting` | Same names | Same |
| What can I catch by season, hour, weather, region or habitat | `find_what_to_catch` | Same name, **What can I catch?** page | The open planet stands for the `planet` argument |

### Neighbors

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Chats, requests and Snowfall reports | `record_neighbor_report`, `list_neighbor_reports`, `forget_neighbor_report` | `record_neighbor_chat`, `list_neighbor_chats`, `forget_neighbor_chat`, `record_neighbor_request`, `list_neighbor_requests`, `record_snowfall_report`, `list_snowfall_reports`, `forget_snowfall_report` | Same ability, split by kind |
| Visits and actual gifts | `record_neighbor_visit`, `list_neighbor_visits`, `forget_neighbor_visit` | `record_neighbor_gift`, `list_neighbor_gifts`, `forget_neighbor_gift`, `set_neighbor_visited`, `list_neighbor_visits` | Both keep dated visits and notes. The phone also accepts a day with unknown time. The servers use exact times for visits |
| One Neighbor’s guide | `plan_neighbor_visit` | `lookup_neighbor_gifts` | Both combine the resident’s pastimes and listed gifts with the selected planet’s dated bag counts and recent gift reports. A reaction from the conversation can inform the answer and be saved on request |
| Gift plans and rounds | `plan_neighbor_gift_from_journal`, `plan_neighbor_gift_round`, `plan_neighbor_round`, `plan_neighbor_chats`, `plan_resident_birthdays` | Same names, plus `plan_neighbor_gift` and `record_neighbor_gift_count` | Same, including a varied dish per stop and the Neighbor a competing dish is shared with |
| Who would like an item | `find_who_likes_item` | Same name, **Who would like this?** | The open planet stands for the `planet` argument |
| Interactive gift comparison | `show_neighbor_gift_comparison` | Neighbor guide screen | App; the server view is an MCP App surface |
| Wardrobe guide | `get_neighbor_wardrobe_guide` | Same name | Same |
| Friendship and BFF gifts | `plan_neighbor_bonds` | Same name | Both compare a dated roster with reported Bond, visit history and recorded gifts, and name what the next favor level unlocks. Sprout also reads the phone’s saved move-in reports. [Friendship guide](planet-journal/tasks-and-neighbors.md#whose-friendship-should-i-raise-first) |
| Move-in choices | `plan_neighbor_invitation` | Same name, plus `record_move_in_progress` and `save_move_in_goal` | On-device comparison, dated reports and a local goal. The open plan supplies the planet. [Move-in guide](planet-journal/tasks-and-neighbors.md#who-moves-in-next) |
| Snowfall invitations and keepsakes | `plan_snowfall_invitation`, `plan_snowfall_keepsake` | Same names | Same |
| Memos and Starsea | `plan_memo`, `plan_starsea_voyage` | Same names | Same |
| Portable chat, request and Snowfall backup | `export_neighbor_reports`, `import_neighbor_reports` | Transfer play plan | App; the phone exports the whole plan |

### Journal pages

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Save a page | `remember_journal_page` | Same name, Journal screen, screenshot importer, write-along | The player can add pictures from the save receipt in on-device chat or OpenAI and Claude API chat with **Include this journal**. The picker saves originals locally and keeps the page’s privacy setting |
| Correct, forget or undo a saved page | `correct_journal_page`, `forget_journal_page`, `undo_journal_save` | Same names, Journal screen revise and forget | Differs: undo takes back only an unchanged page saved earlier in the same conversation, and a page taken back stays taken back if a retry reuses its ID. A page the player withdrew from assistant recall cannot be corrected or forgotten from chat |
| Keep a page out of assistant recall | `keep_journal_page_private`, or `keep_private` on the first save | “Just for you” switch in the page editors | App: the player decides on the page |
| Recall pages and suggest an outing | `search_journal_pages` | Same name, plus `suggest_journal_outing` | Same |
| What is special about my planet | `find_what_is_special` | Same name | Both read only pages the player allows. The servers also include the personal journal. The phone reads the open one and offers this on the device |
| Recap a stretch of play | `what_did_i_do` | Same name, plus local calendar periods | The phone reads the open journal only. Pages require on-device recall. Both distinguish event dates from written records, omit private pages and flag undated finished goals |
| Show a saved page with its picture | `show_journal_page` | Open the page in the journal | Same page. The assistant sees only pages the player allows |
| Show an original picture | `open_journal_picture` | Same name in Sprout’s chat | Same |
| Make a printable journal book | `make_journal_book` | Same name in on-device Sprout, **Make a keepsake** in the journal | Differs. Sprout opens a review. The player makes the HTML file and chooses where to send it. Only the journal editor can include private pages |
| Save an attached picture to the hosted workspace | `remember_journal_attachment` | None | No phone meaning |

### Catalogue and public reference

| Ability | Servers | Phone | Standing |
| --- | --- | --- | --- |
| Search the catalogue | `search_catalogue` | Same name | The phone searches the whole public index locally, with exact matches first. Both name a house the player can order, with its cost and Home Rating |
| Read one full catalogue entry | `get_catalogue_entry` | Same name | Same: the entry as the catalogue publishes it, or a note that it lists none |
| Game tables, guides, news, events, codes, launch rules | `lookup_game_reference`, `search_game_guides`, `get_game_news`, `get_event_calendar`, `list_redeem_codes`, `get_launch_reward_rules` | Same names | Phone chat sends only the plain game words in a question. The Game guides screen sends the search text as typed |

### Hosted workspace and sharing

These exist because the community server stores shared readings for authenticated players. The phone reads the planet, shop and boards itself and keeps them on the device, so they have no phone meaning: `get_workspace`, `get_connected_profile`, `list_planets` (the account screen picks the connected role), `share_planet_observation`, `remove_shared_planet`, `share_home_shop`, `get_shared_shop`, `list_shared_shops`, `remove_shared_shop`, `share_crop_board`, `list_crop_boards`, `remove_crop_board`, `share_seed_board`, `list_seed_boards`, `remove_seed_board`, `share_neighbor_roster`, `list_shared_neighbor_rosters`, `remove_shared_neighbor_roster` and `report_collector_failure`.

Workspace-wide export, import and deletion (`export_workspace_data`, `export_crop_field_reports`, `import_crop_field_reports`, `clear_workspace_data`) correspond to the app’s Transfer play plan and Saved data screens. They stay in the app.

## Phone-only abilities

The phone offers some abilities with no server counterpart: saving a chosen catalogue gift for a Neighbor visit (`plan_neighbor_gift`), counting a stack of a loved gift (`record_neighbor_gift_count`), comparing two dated rosters (`compare_neighbor_rosters`), suggesting the next Omnidex category from the plan’s collection focus (`next_collection_visit`), a journal outing for the player’s mood (`suggest_journal_outing`) and a live web check-in read through the app’s signed-in page (`check_web_check_in_now`).

## Game names

For game names, Sprout can pass the optional `language` field to the tools above. Use `eng`, `deu`, `fra`, `spa`, `por`, `ita`, `rus`, `tur`, `vie`, `tha`, `jpn`, `kor`, `chs` or `cht`. The phone defaults to the **Game language** choice in the **Planet** menu. Sprout compares the requested names and English aliases by catalogue ID on the phone. A shared name needs a choice. Missing translations fall back to English. Saved notes retain the player’s words. The phone keeps the public display index for offline plans and reports. A saved recipe can show its original text offline. The English task board supplies the objective for daily tasks.

The phone recognises appliance questions in all fourteen game languages. `plan_memo`, `search_catalogue` and `search_game_guides` use the public quests table to show the matching Memo and its listed clues, next to any other results. `plan_memo` and `search_catalogue` match the question on the device. `search_game_guides` sends it to the public guide search.

## Pictures on a page Sprout saved

Choose **Add pictures to this page** below the answer, select pictures in order and review them before tapping **Save pictures**. The model receives the text save receipt. Adding pictures sends nothing to the model. The page keeps its date, both voices and **Just for you** setting. Adding a picture changes the page, so chat can no longer undo the original save.
