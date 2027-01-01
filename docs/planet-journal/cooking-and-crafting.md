# Cooking, crafting and packing

## Meaning

Look for a new dish, check ingredients or set aside supplies before selling any crops. Count an item once, even when several goals need it. Furniture, decorating, outfits and crafts from your bag are under [Make it mine](#make-it-mine).

## Make room in a full bag

Ask Sprout “My bag is full. What can I spare?” Give any fresh counts by name. Sprout checks the whole bag against open goals, learned recipes and anything extra you want to keep. Ask for the next page to see more stacks. The counts you give for this check stay out of the journal.

Spare means left after the listed plans. Check uncertain counts again, especially after a gift. A dish, a gift for a Neighbor on your saved roster and a sale at the normal price are alternatives. A recipe summary can leave quantities or grades open. Check the card and today’s offer before spending anything.

## Discover a dish

Open **Recipe guide for this planet → Discover a dish** to look for a new recipe before counting the bag. Set an optional Chef Level and cookware. The phone matches English recipe names against this planet’s Dishes notes, leaves out reported discoveries and puts wanted dishes first among matching results. Incomplete conditions stay visible after confirmed matches. Unrecorded dishes may already be known in game. When several recipes share a name, check the recipe ID instead of treating a note as proof for all of them.

Expand a dish to add it to wanted, mark it discovered or open its ingredients and save a cooking goal. Marking a dish keeps the existing clue. **Return … to wanted** corrects the latest discovery. The sample planet uses two offline dishes. On a real planet only the public table and index are needed for the list. The local MCP operation `plan_dish_discoveries` accepts optional `chef_level`, `cookware` and `offset` and returns up to eight ideas. Pass a returned slug to `lookup_cooking_recipe` for details.

Both **Discover a dish** and the public menu under **What can I make?** offer an **Ingredient** filter. Try Wheat or Egg. The phone searches Miracle Parade’s public ingredient list locally. A cooking link or exact ingredient label suggests a dish to check. A label can describe a group such as fruit. The bag comparison puts recipes that explicitly list the selected item first on each page. Another ingredient can still cover the same slot. Sprout can pass a game name such as Erdbeeren with `language` set to `deu`, an English name such as strawberries, or an exact crop, forage or creature ID in `ingredient` to `plan_dish_discoveries` or to `find_dishes_from_my_bag` with `browse` enabled.

Ask **“What does the Mixer Memo need?”** or search **Memos and unlocks** for the appliance. Mixer, juicer, blender and the name in your game all lead to **More New Kitchen Appliances**. Sprout can show the title and requirements from the public quest table in your game language when available. Talk to Mobai and check your current stage in game.

Ask “What can I cook that’s sweet?” or “Which dishes use strawberries? Should I cook them or sell them raw?” Both tools accept `dish_type` for Dessert, Drink, Soup and other listed types. Use **Best estimated sale first** or `best_paid_first` to see the higher estimates among similarly ready dishes. Short ingredient lists guide the order across pages. Each card compares one successful cook with selling the same allocated ingredients at normal prices. The catalogue base range is shown separately. A saved proficiency report sets the bonus for that dish. With no report, the comparison shows the possible range when available. Missing ingredient prices leave both values unknown. Check the grade and today’s offer in game.

## What can I make?

On a planet, choose **Recipe guide for this planet → What can I make?** to try each saved dish against the same bag offline, including dishes from completed goals. With three Wheat counted in **Try two recipes together**, the crackers fit and the loaf is one short. Tap a dish to review the dated counts or update a stack.

For new ideas, **Check the menu** compares five public dishes at a time. Enter an optional Chef Level and choose cookware. Missing requirements stay unconfirmed. The phone requests Miracle Parade’s cooking table, recipe index, the selected page of recipe details and applicable crop grades. Bag quantities stay on the phone. On the phone, the `find_dishes_from_my_bag` tool uses saved recipes by default. For the public menu set `browse` to true and optionally pass `chef_level`, `cookware` and the previous page’s next `offset`.

If you’re deciding what to pick up, look below the menu for **One ingredient away**. The first group opens the most dishes in one purchase or pickup. Tap a group, then tap a dish to open its recipe. Dishes above your saved Chef Level are shown separately. You can also ask Sprout “Which recipes am I one ingredient away from?” or “What one thing should I get to open the most dishes?” Both compare the whole public menu with your recorded Bag on the phone and can use previously saved public tables offline. If you haven’t counted any cooking ingredients yet, record one you have in **Bag**. An ingredient you haven’t counted may already fill a gap.

## Plan Chef progress or identify a quest dish

Open **Plan Chef progress** from the planet’s Recipe guide or after saving [cooking progress from a screenshot](README.md#keep-track-of-learned-recipes). Pick a Chef Level and choose which ingredients to keep. Choose your game server or enter the next reset shown in game to use the Cookbook’s capture times. With an unknown server, you can still choose a confirmed saved game day label. The plan compares two ways to use the same bag, one for proficiency and one for discoveries. Check which dishes need the next reset, a cookware unlock, or a fresh count.

If you set aside four Oats and counted three, the Chef and quest guides keep all three and show that you’re one short. If the count is missing or needs a recheck, check the bag before promising the rest.

If a cooking report is dated ahead of the plan, check the capture time. The journal keeps it and the plan uses earlier readings until that time arrives. If that report is the only one mentioning a pot or other appliance, check it in game before cooking.

The same applies to a recipe marked learned ahead of the plan. Check its time in the journal. If you have an earlier independent discovery for that recipe, the guide can still use it.

You can also ask Sprout what the next Chef Levels need without opening a planet. Try “What does Chef Level 5 need?” Sprout reads the published milestones around the level you give (`get_chef_level_requirements`). The level is your report, a level the table skips stays unlisted, and the answer never uses your bag or saved progress. For a plan that does, use **Plan Chef progress**.

For discoveries, the phone checks public cooking links for up to three of your largest unreserved crop or forage stacks before choosing the first page. With Pineapple and Carrot, for example, look for Pinecarrot Blaze and check the Blender. The recipe card and your counts decide whether the dish fits the rotation. The phone matches the public lists locally.

If two readings from the same time disagree about a dish’s daily limit, check that dish in game. Both rotations leave it out and show the report IDs. A newer reading of the limit or a new game day lets you plan again.

**More recipes** checks another group against the same pantry. If your server has reset, the guide starts with the first group for the new game day. If a reset you entered has passed, enter the next one shown in game or choose your game server.

If a reported gift or finished goal may have used an ingredient the plan needs, it names the stack to recheck. Save a fresh count to include that stack in the rotations again.

An imported count dated after the plan stays in the journal. Check its time before using it. The phone leaves it out of ingredient allocations, cooking rotations and quest reward estimates until that time arrives.

The plan uses the newest report that names each appliance. A newly reported unlock can bring a dish back into the rotation. If reports from the same time disagree, check the appliance in game.

In Sprout chat, ask for more recipes after a Chef progress plan. When Sprout continues that plan with the game clock, it can pick up where it left off within the same day or start the new day’s shortlist after reset.

In **Identify a quest dish**, enter the name you heard and any Memo title, ingredient clue, ingredient grade or Dough reward you know. A grade such as Stellar can help order similar dishes. When you enter a name and a grade, the same ingredient slot must match both. Exact dish names and dishes named by the Memo keep their precedence. Sprout can use the same clues in chat. Set aside ingredients already promised elsewhere. Check the recipe ID, cookware, grades and reward estimate before deciding what to cook. Both checks use public catalogue references and the open planet’s saved evidence and leave those records untouched.

You can also enter a feature title. If the feature explicitly requires a Memo, the guide checks that Memo’s title, instruction and story for dish names. Neighbor names and feature titles provide context. If your dish name and the Memo point to different recipes, check the objective in game before spending ingredients.

The cooking table can name a teacher for an exact recipe even when the recipe card only mentions an activity. Check the Neighbor’s event and your own recipe book before cooking. A listed teacher gives you a place to look for the unlock.

## Use what you have already told Sprout

Sprout answers from your own records before it asks you anything. These apply in chat and on the Recipe guide screens, and nothing below saves a new count, name or level.

- **Named stacks.** Counts that arrived only by catalogue ID, such as a desktop transfer, are named from Miracle Parade’s public name list. The phone picks the names locally, so the catalogue never learns which items you hold. Cooking, Chef progress, quest, gift and before-reset answers then read “Oats [item.101]” instead of a bare ID. If the list can’t be read, the answer keeps the ID and says so.
- **Your saved Chef Level.** Without a level in your question, dish menus, discovery ideas, Chef progress and quest answers compare each dish with the Chef Level from your latest saved cooking report and name that report and its date. A saved level only marks a dish as reached or a number of levels above it. Higher dishes stay in the list, because you may have levelled up since. A level you type wins, and it filters the menu.
- **Something to cook for a Neighbor.** A gift-round stop with no packed gift can suggest a learned dish that the rest of the bag covers when the Neighbor’s public profile lists a matching category, such as stews or fruit dishes. Their individual reaction stays unknown, so confirm the gift in game first.
- **A dish for the cooking Footprint.** When a saved checklist has an open “Cook a dish” Footprint, the before-reset plan names a learned dish that your counted bag covers after the stock set aside for gifts, goals and your minimums. If no dish is covered, it says what to check first: a count to redo, a locked appliance, a dish reported at its daily cap or missing recipe-book marks.
- **Which game day it is.** Gift, cooking and before-reset plans say the time now, when the game day began and how long remains until the next reset. A dish reported at its daily cap says to cook it again after the reset that follows that report.
- **Starting from a conversation.** Say “I have 5 potatoes and some wheat” and Sprout compares dishes for the counts that have a number, without saving them. They replace saved counts for the same items in that answer only. A name that matches no item, or two items, is listed so you can say which one you meant. Ask Sprout to record them in your bag when you want to keep them.

## Crafts worth selling

Open **Recipe guide for this planet → Crafts worth selling** after recording some material counts. Compare the listed Dough for a craft with what its materials would sell for. **Worth crafting** puts the biggest total gain from your free stock first. **Check counts or materials** shows promising designs that still need a count or more stock. **Sell the materials instead** shows designs that would pay less. Open a row to check counts, reservations and the Inspo Card.

Each design gets the same bag separately. Open recipes, planned gifts and selected setup supplies hold back materials. Uncounted stacks stay unknown. These are Miracle Parade’s listed prices. The guide downloads whole public tables and compares them on your phone. No public guide confirms that Glenn buys furniture, so try selling one piece before making a batch.

Ask Sprout “What can I craft from my bag that sells best?” for the same comparison. Sprout can also set aside extra quantities for that answer without changing the saved bag.

## Save a recipe or a craft

Already have a goal like “Reading corner by the pond”? Open it and tap **Choose a recipe**, search for the seat you want to make, then tap **Use this recipe** and **Save**. You can also ask chat to attach the recipe to that goal. Your title, notes, bookmark and estimate stay together. The same recipe on two goals counts as two crafts when you pack both.

To make more than one each time, open the goal and set **Batch** under its recipe, then **Save**. Visit packing, sale reservations, gift suggestions and bag checks plan that many crafts until you change it. One craft is the default. You can also ask Sprout “Save my stool goal as three crafts.” A single check can still try another quantity without changing the saved batch.

On a planet, the latest open bookmark and a goal search in **Ask the journal** with one match show what to check for that goal alone. Open the saved goal and tap **Check ingredients in my bag** to update a count or include other plans before selling. To change the recipe on an open goal, tap **Remove recipe from goal**, then choose another one or leave it empty. Save to apply the change. Your counts stay in the bag.

To try this offline, add a goal and a bookmark on the sample planet. Choose **Sample Garden Loaf** and save. Check the bookmark for the four Wheat you need.

Open **Recipe guide** and enter a dish or part of its name in your game language. Whole English words work too. The app searches a public recipe list on your device. Select a match to see the listed ingredients, quantities, ingredient options and cooking station. The app can request the public recipe card by its slug. It works before connecting a planet.

On a planet, tap **Check before saving** on the recipe or in the goal editor. Try a quantity against your recorded counts. Turn on **Also pack for my usual visit** to include one of each other recipe and gift in your usual schedule. To check something outside that schedule, open **Keep ingredients or gifts for later** and choose individual goals. The preview lists everything it includes. Temporary choices on other screens stay there. When you replace a goal’s recipe, its old ingredients stay out of the comparison. If a smaller batch fits, tap the suggestion. **Find gathering stops** looks for missing items. Go back to keep browsing. Neither your goals nor your counts change, and the trial quantity only applies to this preview.

Try asking “Can I make two of these and still bring the gift I planned?” The local assistant can call `lookup_cooking_recipe` with a public `slug` and `crafts` to check the bag. A slug alone returns the instructions. Include other saved recipes in `also_make`, gifts in `gift_goals` and set `find_stops` to true for gathering suggestions. To price the surplus, use a saved recipe goal.

Choose **Add cooking goal** to keep those instructions on the phone. Open the goal in **My play plan** to read it offline, set a priority or estimate the time. To keep the dish on one planet, open that planet and choose **Recipe guide for this planet**. In on-device chat, ask “What ingredients did I save for this goal?” Older cooking goals can pick up the instructions by adding the same dish again under its original goal title. Your existing priority, estimate and completion status carry over. The ingredients describe what the dish calls for. Your planet’s inventory and recipe unlocks are separate records.

For furniture and other crafting recipes, **Crafting materials** shows the quantity of each fixed material. Choose **Add crafting goal** in a planet’s guide to save the list and compare multiple crafts with its recorded bag offline. The phone looks up material names by their public catalogue IDs. When no name is available it keeps the ID so you can still record the matching stack.

Ask “How much is a Sample Bench?” or “How do I make three?” Sprout uses `plan_furniture` with the exact catalogue name or furniture ID. It shows acquisition clues, recipes and the materials for a single recipe with a known yield. Shop prices name their currency. Temporary offers and Giftarium vouchers appear separately. Check the shelf in game. If several pieces share a name, choose by ID.

Ask “I want a cozy cottage room. What should I get?” Sprout uses `plan_decorating` to suggest sets and individual pieces. It explains the colours, materials and names behind each suggestion. Room and garden fit is an estimate from kind and slot. The catalogue gives no style or placement rule.

Open a set by name or choose pieces by name or ID. Tell Sprout which ones you own, the largest footprint that fits and how much you want to spend in Dough, Footprint or Bazaar Jelly. The budget starts with the cheapest missing pieces priced in that currency. Temporary offers stay outside the total. Ask how to raise your Home Rating to see what it counts and the points for each star level. With an open look, it shows the applicable tiers if the fitting pieces stood in one home. The rest of the home can change the result. This question saves nothing.

## Make it mine

Open **Almanac → Make it mine**, or **Make it mine** on a planet, to get these answers without chat. Each page uses the planner Sprout uses and requests public tables. A furniture piece can also request its own public recipe. Your words, counts and wardrobe are compared on the phone. Nothing on these pages is saved.

- **Decorate**. Type how the room or garden should feel, or pick a colour, material, kind of piece or largest footprint. **Suggest pieces** lists sets and single pieces with the reason for each match. Open a set, turn on the pieces you already have and read what the rest costs. A budget covers one currency at a time, cheapest missing pieces first. **Show Home Rating points** adds the tiers the fitting pieces would reach in one home.
- **How do I get this piece?** Type part of a furniture name in your game language or in English and choose the piece. The page shows where the catalogue points, each shop price with its currency, Giftarium vouchers and temporary offers apart from standing ones, and each recipe with its materials for the number of pieces you want. On a planet, **Compare with my bag** checks those materials against your saved counts.
- **Plan an outfit**. Describe a style, colour or season, or name a piece to start from. On a planet, **Use this planet’s saved wardrobe** marks the clothes you already counted. Turn pieces on or off for this check, and add a budget and its currency to price the missing ones.
- **What can my bag craft?** List materials with or without a count, or use the counts saved on a planet. **Covered** shows designs the materials cover. **To check** shows designs with a shortfall or an amount you did not count. Each design gets the whole bag on its own. Check your Inspo Cards in game.

Names follow your game language. Offline, a page uses the tables the phone saved earlier and shows their date. A table the phone never saved needs a connection.

## Find and count ingredients

When a cooking goal fits this visit, **First move**, the planet journal and local chat tell you which ingredient slot to check for one craft. If the recorded quantities cover it, the recommendation gives the oldest count used and the listed cooking station when known. Open **Check ingredients for…** from the planet or first-move screen to correct a count and see the updated advice.

If a recipe or gift still needs items, choose **Find gathering stops**. The phone compares public locations for the unfilled slots after sharing your bag across the selected goals. A place with two ways to fill the same slot gets credit for one slot. Other items can have a picking or growing clue without a listed stop. Check uncounted stacks before travelling. Only public item and place IDs go to Miracle Parade. The sample cooking goal uses a fictional wheat field.

When Miracle Parade lists a single purchase price at Glenn’s Goods, **Gathering stops** and local assistant answers include a Dough estimate. Repeated ingredients share one line. The estimate skips substitutes, incomplete choices and known grade requirements. Re-save recipes kept before grade support to pick up their requirements. A price does not confirm stock.

For a saved recipe, ask chat “Where could I find the ingredients I’m missing?” The local `lookup_cooking_recipe` tool accepts `find_stops: true` alongside the craft counts and gift goals. With that option off, packing a saved recipe still works offline.

In a planet’s play plan, open the saved cooking goal and choose **Check ingredients in my bag**. Enter the number of crafts and tap a named ingredient to record how many you actually have. Zero means you counted none. Forgetting a count returns it to unknown.

When Sprout asks for a count during a recipe check, you can answer with the number you see without saving it. Sprout passes it in `counts_for_this_check` to `lookup_cooking_recipe`. That answer uses your number in place of the saved count, even zero, and labels it “your count for this check, not saved”. Your bag keeps its saved counts. To keep the number, record it in **Check ingredients in my bag**. A crop matched through the public grade table shares its count with this planet’s crop bag. Other ingredients are kept by catalogue ID. Recipe searches and the grade table come from Miracle Parade. Your counts and the comparison stay on your device.

The packing list assigns each recorded unit to one ingredient slot. When the bag covers the dish, **Price the remaining harvest** sets aside the required units before comparing the device’s saved home and board prices. An estimate leaves all counts intact. In on-device chat try “Can I make two of my saved dish, and what harvest could I sell afterward?” For older saved dishes, adding the recipe again fills in the ingredient IDs used for the comparison.

Finishing a gift or recipe releases its reservation. An older count may include items you just used. The packing list and sale estimate flag those counts for a recheck, including possible ingredient alternatives. A reported gift can also trigger a recheck when you know only the date. The recipe uses its listed ingredient name to match the gift even if the imported bag lists only the item ID. The largest batch and smaller suggestions leave that stack out until you recount it. Tap the stack in **Crop bag** or the ingredient list and save what you see now. Until then, the sale estimate assumes the old count still holds. Reopening the goal undoes its completion warning. Older plans without finish times cannot flag earlier completions.

To try it offline, open **Explore a sample planet → Recipe guide for this planet → Try a sample cooking goal**. Count ten Wheat for the Sample Garden Loaf, then tap **Price the remaining harvest**. Four wheat go into the loaf. Selling the remaining six at Sample Garden would earn 126 Dough at the sample reading time.

### Read counts from screenshots

Open an ingredient or crafting material and choose **Read a bag screenshot**. Check that the selected line belongs to that item, correct the amount and capture time, then choose **Use this count** and **Save**. Your packing list shows the source and date. An exact market-grade match also updates the crop bag. An older image leaves newer counts alone. In the sample recipe, confirming the screenshot’s twelve wheat raises the largest batch to three loaves.

When one image covers several ingredients or gifts, open **Review counts from one screenshot** on the packing list. Check the capture time, choose a recognized line or enter a quantity for each visible stack, then use **Save counts**. Blank fields leave saved counts alone. Zero records an empty stack. A conflict with a newer count stops the whole save. Clear that row to save just the others, or correct the capture time.

In planet chat you can also read stacks out by the names the game shows: “I have 4 Glow Moss and no Bark.” Sprout matches each game name with the public catalogue on your device, then records the matched stacks together with the date of your report (`record_named_bag_counts`). For a screenshot, Sprout asks for its capture time. A name that matches several entries, or none, is listed as not recorded and its count stays as it was. Two different counts for one item record nothing for it. A newer count already saved for a stack is kept, and the older reading is reported rather than applied. If a named stack is already kept in another part of the bag, Sprout stops and asks you to review the Backpack screen.

## Pack gifts and several recipes

For a saved gift visit on a planet, open the goal and choose **Check this gift in my bag**. Count the exact item, including zero if you have none. From a recipe, expand **Pack gifts too** to set aside one for each selected Neighbor. A gift and a recipe can share a counted stack even when the catalogue labels differ. The app prices only what remains after both fit. In **First move**, a leading gift or recipe opens the packing list with the other gifts and recipes that fit this visit. Finishing a goal never deducts inventory. Update your counts after playing.

The local assistant can pass open gift goal IDs as `gift_goals` on a saved recipe lookup. To record or forget a gift count with `change_crop_bag`, supply its catalogue item ID and use the saved gift goal ID in `recipe_goal_id`. A crop or forage gift saved without the grade table may need to be saved again online before you can enter its count.

For several recipes, open **Make other recipes too** on a planet’s ingredient screen. Enter a craft count beside each additional open goal you want to include. Even if you start with another activity, **Check ingredients for this visit** starts with each recipe’s saved batch for the recipes that fit the plan. Clear a field to drop it from this comparison. Look beside the first recipe or gift in **First move**, or under **Pack for this visit** on the planet. The phone shares stacks across the selected goals and shows what each recipe needs before pricing any surplus. Your counts stay in the bag. The selection clears when you leave.

If you’re short, look for **Try 1 for Cook Fruit Tart** or a similar suggestion. Each button changes one recipe to the largest quantity your counts cover while keeping all the other recipes and gifts. Edit the quantity to try a different split. You can also ask the journal “Can I make three tarts and keep the plum for my visit? If I’m short, how many can I make?” Name the saved recipe and gift goals so it can check them together.

Choose **Try two recipes together** in the sample guide and count ten Wheat. Add one batch of Sample Wheat Crackers to the loaf. Together they use seven Wheat, leaving three worth 63 Dough at the sample reading time. In local chat, ask “Can I make the loaf and crackers together and sell what’s left?” The tool `lookup_cooking_recipe` takes an additional `also_make` list of saved goal IDs and craft counts for the same planet.

Tap **Use largest counted batch (2)** to plan two loaves from those same ten wheat. Pricing the remaining two wheat now gives 42 Dough. The calculation works offline for saved cooking and crafting goals, shares stacks across eligible slots, and keeps your original count. You can also ask on-device chat how many crafts the saved bag covers.

On a planet, Sprout can also check a crafting list without saving anything. Ask “Can one bag cover two benches and a stool?” The local `plan_crafting_session` tool takes public recipe slugs with craft counts, open saved goals, or both. Each saved goal uses its saved batch. If the recorded counts fall short, Sprout suggests one recipe to make fewer of while keeping the others. Your goals and counts stay unchanged.

[Compare the surplus at home and at other planets](crops-and-bids.md#price-the-surplus-in-your-bag).

## Pass the Bowl

Open **Pass the Bowl** in a recipe guide, or **Make a traveling recipe** from a dish you found. Enter the ingredients and quantities you actually used, name your version and add a sentence if you like. Review the card before sending it.

An assistant connected to a companion server can start a bowl or pass one on. Tell it your ingredients, or give it the recipe file a friend sent and name the one ingredient you change. It shows the card for you to review, then gives you the words to paste or the contents of a file named `Traveling recipe.petitrecipe`. A friend taps that file on their iPhone to open it in the app.

**Share as text** opens the share sheet with a copy a friend can read without the app. **Share recipe file** and **Save card to Files** make a file a friend can open in **Pass the Bowl**. They choose one ingredient to change, give their version a name and share it again. Earlier versions appear in the preview and travel only when included. Phone-to-phone file sharing keeps the selected history; a chat service may impose its own attachment limit. For a smaller file, turn off **Include earlier versions**. To retain the full chain for yourself, keep it in your journal with **Include earlier versions** on before preparing the smaller file. A companion server keeps the complete readable history and names a current-only file as a separate choice when a chat attachment would be too large. The card contains the chosen titles, ingredients and notes. You confirm what you cooked in the game and can check your counted bag separately in the recipe guide.

Open **Picture of the latest version** to preview a shareable image of the current bowl. Use text or the card file when you want to send earlier versions too.

Use **Review this version** to keep an incoming card before making a change. **Keep in this journal** saves the preview as a private page in your personal journal or the planet where you opened the recipe guide. Use **Open traveling recipe** on that page to make another variation later.

[Planet Journal guide](README.md) · [Plan a visit](README.md#plan-the-first-move-on-your-phone)
