# Localizing Dear Little Planet

## Meaning

This document owns the translation workflow for the iOS app, Share extension, widget and Swift packages. English is the source. German resources cover the first visit, journal, plan, Market, sign-in, imports, VoiceOver copy and Shortcuts, along with player-facing advice and receipts in the Swift packages. A shared glossary keeps authored game terms consistent across those resources. An Apple build, localization export and device check establish coverage in use.

## Language on the phone

The app and its extensions declare their languages in their bundles. iOS chooses the app language using the phone’s preferences or the per-app language in Settings. `PlayerLanguage` applies that language to formatting while retaining the phone’s regional settings. Dates, numbers, lists and plurals should use system format styles and catalog variants. Leave the game’s clocks, numeric input, and machine-readable date and number formats alone.

**Game language** in the Planet menu is an independent choice. It follows the app language until the player chooses a game language. **Follow app language** clears that choice. Game names come from the corresponding catalogue tables. Where this slice presents a generated goal or market name and the chosen spelling is unverified, it keeps the available name and marks it as unconfirmed. Personal titles, the player’s writing and source quotes keep their original spelling. A German UI can show English game names, and vice versa.

## Add a language

From the repository root, prepare an unbundled draft. Use an Apple app language tag and list the language’s cardinal plural categories in the order shown here. French is the example. For another language, consult the [Unicode cardinal rules](https://unicode.org/cldr/charts/48/supplemental/language_plural_rules.html) and confirm the forms with [Xcode’s string catalog](https://developer.apple.com/documentation/xcode/localizing-and-varying-text-with-a-string-catalog).

```sh
python3 products/ios/check-localizations.py --prepare fr --plurals one,many,other
python3 products/ios/check-localizations.py --language fr
```

Open `artifacts/ios-localization/fr/`. Paths inside it mirror those in `products/ios/`. Fill the app, Share, widget, shared widget-plan and widget InfoPlist catalogs, the two packages’ `Localizable.strings` and `Localizable.stringsdict` files, and the app’s `AppShortcuts.strings`. Empty values are open. Set each finished catalog unit’s state to `translated`, including each required plural. In a package’s `.stringsdict`, fill each category inside the `count` dictionary. Keep the key and both format metadata fields. The checker names the file, key and category for each missing form and reads the current English sources as you work. If an English key arrives after preparation, add its new entry in the reported draft file. Keep product names such as Dear Little Planet, Dear Planet and Sprout consistent with [the product voice](BRANDING.md).

In the draft’s PlanetCore `<tag>.lproj/Language.json`, keep the cardinal categories and give Sprout any local address instruction. Use `null` for neutral address or for a language that will use the Reminders screen without its own typed phrases. See [Sprout’s wording and reminder phrases](#sprouts-wording-and-reminder-phrases) for the corresponding copy. Add verified game terminology to the glossary when it matters.

The draft’s PlanetCore `game-guide-topics.json` holds the words Ask and the **Game guides** search recognize. Write them from how players talk, since a translated English list misses most questions. The checker names every topic and question that still needs words. A language the game itself doesn’t offer has no such file and falls back to the English words.

- Give each topic a short `title` and the `aliases` people search for. `query` is the guide’s own title in that language. Remove it when the guide is only published in English.
- A rule lists groups of words, and a question needs one word from each group. `word*` matches a beginning, `*word` an ending. `without` rules a question out. Prefer two or three groups over one broad word, because a wrong answer is worse than the choice Ask offers when it is unsure.
- `fillers` are words that may stand anywhere in a phrase, such as “actually”. `nextQuestion` starts a second question in the same sentence. `refusals` open a sentence that says what the player does not want, such as “No fishing.” `plurals` maps the ending of an item’s name to the endings players type.
- Set `unsegmented` to `true` for a language written without spaces.

Then check the words with questions they were not written for. [Words for a question field](player-tests.md#words-for-a-question-field) describes the test.

`project.patch` previews the Xcode region and the iOS 16 App Shortcuts file reference. The draft stays outside every bundle, so the app and iOS continue to offer only their bundled languages.

When the offline report is clear and the wording has been reviewed, enable the draft in the checkout where you will qualify it:

```sh
python3 products/ios/check-localizations.py --enable fr
python3 products/ios/check-localizations.py
```

Enabling rechecks the draft against the current sources and installs the new text and the two project entries together. It uses the current project file when making the edit. Review the diff, run [an Xcode export](#export-from-xcode), and check the language in iOS Settings, the app, Share, widget and Shortcuts before shipping. The default offline command checks all enabled translations. Commit the reviewed resources and project changes. Keep the unbundled draft available while you still need it.

### Privacy and support from About

For a language that will open the English pages, set the draft app catalog's `help-page-language` value to `en` and translate both link labels ending in **(in English)**. About shows those labels before opening the English pages.

To offer translated pages, add `privacy.md` and `support.md` under [the player guide](planet-journal/) in a folder named for the same app language tag, such as [`de`](planet-journal/de/). Set `help-page-language` to that tag. Use the actual localized app labels, link the two translated pages to each other and mark links to English material in the player's language. About discovers the pair from the catalog. Adding it takes only text and catalog edits. The website continues to build the English pages from the root of the player guide.

The localization checker and the ordinary offline tests check each enabled language's route and flag changed English sources. When either English page changes, review the corresponding translations and update them where needed. Then record the English versions you reviewed. From the repository root, for German:

```sh
(cd docs/planet-journal && shasum -a 256 privacy.md support.md > de/source.sha256)
python3 products/ios/check-localizations.py --language de
```

For the App Store, have Wolf read the German wording. On an Apple build, select German for Dear Planet and open both links in **Über Dear Little Planet**. Verify that each page opens in German and its cross-link stays in German. When qualifying an app language with no translated help pair, check that both link labels disclose English before opening the English pages.

## Add or change text

- Keep a plain SwiftUI literal in a localizable initializer where it fits. Use `String(localized:)` when UIKit, a notification, a dynamic SwiftUI title or other code needs a `String`. Move constructions such as `prefix + name + suffix` to a whole sentence with a name argument. An argument can move using a positional placeholder such as `%2$@`. Keep its type. Put plural variants in the same entry. Keep identifiers and enum raw values stable, with presentation at their call site.
- For ordinary package copy, add one quoted `"key" = "value";` per line. For a counted sentence, pass the whole English format and its integer count to `copy.coreCount("%1$lld pages since %2$@", count, date)` in PlanetCore or `copy.toolsCount(…)` in PlanetTools. Put each language’s full sentence forms under the same key in the package’s `Localizable.stringsdict`. Foundation chooses a form using the app language. Write `%1$lld` for the count and `%2$@`, `%3$@` and so on for other arguments. Translators can move those tokens or spell out or omit the count where the sentence permits. Keep the other arguments’ positions and types, and write `%%` for a literal percent sign. Match each language’s categories, including forms that occur outside the English split between one and other. The optional Swift `one:` format preserves an existing singular English tool reply. Player wording comes from the resource, so translating it takes only resource edits. [Apple’s strings dictionary format](https://developer.apple.com/documentation/xcode/localizing-strings-that-contain-plurals)
- Put App Shortcut trigger phrases in localized `AppShortcuts.strings` for iOS 16. Keep parameter summaries in the app catalog. Both use named tokens such as `${applicationName}` and `${crop}`. Keep existing Shortcut return values stable and use the Siri dialog and snippet for presentation.
- Run `python3 products/ios/check-localizations.py`. It also reports plain literals at known screen boundaries, including multiline calls to `searchable`, `LabeledContent` values and app helpers that take a `String`. Use a localized `Text` for a search prompt. Use `// localization-verbatim: reason` for an intentional literal such as a package name shown with its license. The check covers known source spellings. Inspect variable-driven text, overloads and rendered or spoken output during the Apple check.

## Use the glossary for game terms

[The game glossary](../products/ios/game-terms.json) records the English terms, their public sources and the preferred wording by language. The offline checker reviews the checked-in catalogues, including plural forms, both Swift packages, and the App Shortcut phrases. The app does not load the glossary. Keep **Omnidex** for the collection book and **Omni-Galerie** for the museum. **Rucksack** is the companion’s editorial choice for the bag.

- Use the table or an exact bilingual public entry to verify a new term. Record the source beside it. Leave the existing unconfirmed-name fallback available for catalogue entries without verified wording.
- Add the new language tag to a term’s `translations` with its `word`. The checker looks for that word or phrase, ignoring case. Use the optional `match` regular expression to recognize inflection and compounds, such as **Rucksacks**, **Rucksäcken** and **Rucksackbestand**. The `english` regular expression applies to the actual English value when the resource supplies one.
- Use natural sentences and address a German player as **du**. If the English happens to use a term in its ordinary sense, record an exception in the glossary with the `language`, resource `file` relative to `products/ios`, exact English resource `key`, glossary `term`, and a specific `reason`. The exception suppresses that one term for that resource entry. Run the checker with `--language <tag>` for the translation you edited.

## Export from Xcode

For source discovery on a Mac, run from a disposable checkout of the candidate. Keep the export outside the translated source directories.

```sh
xcodebuild -exportLocalizations \
  -project products/ios/PlanetJournal.xcodeproj \
  -localizationPath "$PWD/artifacts/ios-localization" \
  -exportLanguage de SWIFT_EMIT_LOC_STRINGS=YES
```

Pass the language's XLIFF file from `Localized Contents` to `python3 products/ios/check-localizations.py --language de --xliff <path-to-xliff>`. This also checks the units Xcode extracted for missing or unfinished translations. Run it on a fresh export after adding the translations. Inspect accessibility labels, strings passed dynamically and text composed in Swift packages alongside the export. App Intent system metadata may appear in its own extracted table. Verify Siri and Shortcuts both pick up the translated label. Keep checked-in English keys in the ordinary catalogs and keep the export as a temporary translation work product.

## Sentences, saved data and Sprout

For planning and answers, keep each fact or observation in its existing typed field until rendering. The first-visit draft is player-facing, editable text and uses whole sentences. The separate tool IDs, parameters, selectors, schemas and tool evidence continue to serve their existing machine consumers. The save-note Shortcut gives Siri and the snippet a localized receipt while preserving the previous English return value for Shortcuts workflows.

`AdviceLanguage` selects the native rendering where the screen requests it. `PlanetCore` supplies `language.core(…)` for the package's own resources, and `PlanetTools` uses `language.tools(…)` for tool-adapter copy. Add an English template and a translation to the package's existing `Localizable.strings`. Keep arguments as separate values. These templates accept `%@` arguments, allow positional variants such as `%2$@`, and use `%%` for a literal percent in a formatted message. Some older package messages select a one-or-other sentence in Swift, for example the units in a harvest sale. Use wording that works for every count that reaches each template. Those call sites need a locale-aware plural resource if the wording must inflect for additional cardinal categories. Use the phone's formatting locale for numbers, dates and lists where the surrounding display uses it. Pick the unknown, reported, published or estimated message using the evidence before formatting. Keep a missing count optional through that decision. Preserve source quotes, names entered by the player and buyer codes as arguments.

Today hands language into the visit advice and choice preview. Before Reset hands language into its dedicated native read and presents dates in the chosen zone. Market and Tonight hand language into their local calculation and render the resulting comparison, count, reserve, claim or estimate. Catalogue lookups for the selected game language stay independent. The reset guide matches task names using the original board, title and sets, and marks a fallback when a German name is unavailable. The crop rotation matches exact public crop names before presenting a translated label. The [German task table](https://api.miracleparade.com/v1/datasets/daily-tasks?langs=deu,eng), [German event table](https://api.miracleparade.com/v1/datasets/season-of-snowfall?langs=deu,eng) and [German public name index](https://api.miracleparade.com/v1/search-index?lang=deu) are the sources for the game terms introduced here.

Native chat and Planet Questions opt into display cards for visit plans, harvest comparisons and recipes. The native reply adapter calls the same handler in-process and receives display cards and display text alongside the ordinary tool result. The paper slip, copy and share read the display card. Planet Questions and the chat's evidence disclosure read the display text. Models receive the established textual evidence, and journal saves use the canonical text and cards. Display values have no persistence of their own.

Recipe and cooking displays use dated counts for stock, the public catalogue for published requirements, and separate wording for reported caps, incomplete counts and estimates. The cooking report list renders its saved fields for the reader while the tool still returns the report JSON. Goal summaries keep the player's titles, notes, story entries and bookmarks. Setup comparisons distinguish a confirmed zero from no saved quantity. Goal deletion, undo and cooking-report changes execute once and render their two receipts from the same saved result. Read-only recipe and cooking displays can make a second catalogue read for the chosen game language. If that read fails, the established answer remains available. Unmodified public source excerpts can retain their original wording.

The same native adapter can return written display text separately from the tool's text. Use `Reply.displayText` for a written answer or a visible reading in chat and `Reply.displayCards` for the slips the player sees, copies or shares. Keep using `Reply.text` for tool and model context and `Reply.cards` for journal saves. This bridge also serves public-guide chat. If a localized read cannot be produced, the displayed reading identifies its original wording. The date, count, source and catalogue ID still come from the operation. For example, an absent count stays unknown, a dated zero stays zero, and published reset times retain a separate label from player-reported times.

The written display adapter runs for English too. Use complete player instructions there, such as “ask Sprout for earlier comparisons.” Keep operation names, paging arguments and undo identifiers in the canonical receipt the model can act on. Omnidex progress, dated planet readings and comparisons, standalone Neighbor gift hints, Home Rating criteria and visit settings have dedicated display wording. The app keeps the existing English card presentation and the existing saved card representation. The translated response coverage is still partial. Other reports may show the canonical text, and published excerpts can keep the source language. A generated answer follows a player-wording instruction whose effect still needs device verification.

Catalogue searches, crop grades and bid comparisons, daily-task searches and plans, news, redeem codes, furniture and achievements, the weekly checklist, friend visits and bigger projects use `PlayerPassage` for newly authored display prose. Build the passage from the same lookup or calculation that supplies the tool reply. Keep provider excerpts, unresolved names and saved titles as evidence. If a display template is missing, the native reply shows the whole original answer with its existing wording notice.

The native move-in and Bond comparisons, Crown layouts, gift-trait checks, journal excerpts, outings and return-from-break reports also render player text alongside the canonical reply. A continuation tells the player what to ask for in ordinary words. Saved checklist titles and objectives match the selected public table using board, title and set. An offline or ambiguous match keeps the available wording with an unconfirmed label. The widget gets the generated goal title when the app refreshes its plan snapshot. Published excerpts keep their wording under a source label.

### Sprout’s wording and reminder phrases

Sprout’s model instructions ask for prose in the app language. PlanetCore’s localized `Language.json` supplies the optional English `addressInstruction` for the model, for example “Use du.” in German. The on-device route counts this instruction before allocating room for the question, selected schemas, evidence and answer. Keep tool schemas and selector instructions in English. Leave player quotes and attached evidence intact.

The [German language file](../products/ios/Sources/PlanetCore/Resources/de.lproj/Language.json) is a working example of `reminders`. Add localized list and help phrases and optional articles to remove when matching calendar names. Use lowercased phrases. The parser normalizes apostrophes, whitespace and terminal punctuation. Use anchored regular expressions in the syntax shared by Foundation and the offline checker. The full cancel pattern captures `(?<target>…)`. The full schedule and change patterns each capture `target`, `day`, `hour` and `minute` in the language’s word order. The minute capture may be optional. Use noncapturing groups `(?:…)` elsewhere. Use `incomplete` for explicit reminder requests that need help, and keep ordinary journal recall out of that pattern. `days` maps words to offsets from today. The alternate absolute date uses YYYY-MM-DD. Times use a 24-hour clock. To distinguish events with the same name, `datedNameTemplates` can put the title (`%1$@`) and published date (`%2$@`) in either order.

The same file holds `sampleNames`: the made-up Neighbors, dishes and places of the sample planet. Give each a name that sounds at home in the language, not a literal translation. Every language needs all of them, and the checker names the missing ones. `Wheat` is there because the practice stack has no catalogue ID. Use the game's own word for it. Other real crops and items take their names from the game's tables.

For a language with `reminders: null`, write the two reminder help and footer entries in `App/Localizable.xcstrings` to direct players to **Open Reminders**, where they can pick an event and manage its saved reminder on the phone. For a language that has phrases, give examples the parser accepts. In German, try “Erinnere mich morgen um 19 Uhr an Beat Boogie”, “Verschieb die Erinnerung an Beat Boogie auf übermorgen um 18:30 Uhr”, “Welche Erinnerungen habe ich?” and “Lösch die Erinnerung an den Markt”. The existing English commands are available as a fallback. The phone matches new reminders against published events and rewards, matches changes and cancellations against saved reminders, and checks the requested time before changing the schedule.

Localize at the point of display. Keep stored goal IDs, dates, types, play plans, page text, exported payloads and card files in their existing formats. Widgets read the existing small Home Screen snapshot of the plan. It can contain the player’s own words and catalogue labels from the last app refresh. Notification content is rendered as it is scheduled. A pending notification keeps its scheduled wording after a language change.

The printable journal preview and the shared or saved book use the app language for headings, image labels and the last lines. Both preserve page text, source attribution and original pictures.

## Check a translation in use

The focused iPhone journey is `testGermanFirstVisitAndJournalSave` in the native workflow. It launches the app in German, starts and finishes a sample step, then saves a journal page. Also run the Swift package suite and the existing English journeys on the candidate. The workflow’s catalogue check can run on Linux, while native strings, App Intents, on-device tokenization and rendered layouts require Apple’s tools or hardware.

Exercise Today with a time budget, an untimed step and a price target that expires during the visit. Check Before Reset with both an unknown snow count and a reported zero, plus reported and published reset times. In Market, share a comparison with an unpriced stack and an expired or filtered buyer board. On the same app build, compare an English tool reply and a journal save with the German card displayed for the same operation. In Tonight, check the difference between a displayed bid, a published item price and an estimated dish outcome. Open an Omnidex reading, compare two dated readings, and check a known reward track. Read a Crown bed tile aloud with VoiceOver, including its row, column, state and possible action. Open a search field and start checking a journal backup to see the prompt and progress wording in context.

For recipes, check two dishes competing for a stack, an uncounted substitute and a confirmed zero. Open a one-ingredient-away group, a quest match and a cooking report with an unreported daily limit. Read a setup goal with a published requirement, then delete and restore a goal with a player-written title. Try German app prose with both German and English game names, and copy and share the recipe card from the same turn whose tool evidence stays in English.

For Neighbor rounds, try a card with an unnamed entry, a saved gift with no bag count, and a conversation reported on the game day without a time. For Sprout, compare a catch list and a shared catch spot, a shop with an unknown balance, a dated zero and a positive Dough estimate, an unmarked gallery entry, and an outfit whose full cost is unknown. Use one answer with a display card to check that the screen, copied text and share sheet use the same presentation. Check the reading passed to a model and the saved card against their canonical versions separately. Repeat with the app in German and game names set to English.

## Original wording in player answers

Tool schemas, identifiers, canonical tool results, model instructions, saved card files and exports keep their established formats. Text the player entered and quoted provider or community copy keep their original wording. Game names use the selected game-language tables. Keep an unverified spelling visible as such. Shelf terms can use the published translation for the app language. The [public shops table](https://api.miracleparade.com/v1/datasets/shops?langs=deu,eng) supplies both the German and English schedule wording where available.

Published calendar dates and wall times in the native answer pass through `PlayerLanguage.publishedTime`. That keeps the game server's clock and formats it for the player. A value that declares a time zone or comes as free-form source text keeps the published form. Saved observations use their own recorded time. A day-only gift or chat report retains its time-zone label and says that the exact time is unknown.

Gift and chat changes render their stored tool receipt and their German display receipt after the same journal operation. Check a save, a correction and a removal from the German display, then reopen the saved data to verify the result. For catalogue reads, exercise an empty calendar window, a shelf past its refresh time, an unmarked gallery entry and a pairing suggestion with English game names.

Typed validation errors use `PlayerFacingError` for their display wording. Keep the existing error type and the English tool description. Add package error wording to the English and German resource tables. For a screen-specific fallback, use `PlayerError.message` with the action the player was taking and a next step. The checker verifies these source keys and their translations. In a saved change, state the result only when the operation returned evidence for it.

An identified iOS document or Apple Intelligence error can show its own supplied explanation after a localized introduction. Chat providers with a mapped reason use the localized reason, and raw response bodies stay outside the display. Keep diagnostics in an existing support field when that field is useful. A passing resource check establishes catalogue structure and placeholders. Use the German and English iPhone journeys to check validation, file opening, an unavailable provider and an interrupted answer in context. Provider excerpts and other direct tool replies can still require live language qualification.
