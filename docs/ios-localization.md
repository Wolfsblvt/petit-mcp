# Localizing Dear Little Planet

## Meaning

This document owns the translation workflow for the iOS app, Share extension, widget and Swift packages. English is the source. German resources include the first visit, journal, plan, Market, sign-in, imports, VoiceOver copy and Shortcuts. Today, the reset guide, Market, recipes, cooking, saved goals, Neighbor rounds and selected Sprout answers also have German wording, with remaining mixed-language details listed below. An Apple build, localization export and device check establish coverage in use.

## Language on the phone

The app and its extensions declare their languages in their bundles. iOS chooses the app language using the phone’s preferences or the per-app language in Settings. `PlayerLanguage` applies that language to formatting while retaining the phone’s regional settings. Dates, numbers, lists and plurals should use system format styles and catalog variants. Leave the game’s clocks, numeric input, and machine-readable date and number formats alone.

**Game language** in the Planet menu is an independent choice. It follows the app language until the player chooses a game language. **Follow app language** clears that choice. Game names come from the corresponding catalogue tables. Where this slice presents a generated goal or market name and the chosen spelling is unverified, it keeps the available name and marks it as unconfirmed. Personal titles, the player’s writing and source quotes keep their original spelling. A German UI can show English game names, and vice versa.

## Add a language or text

1. Add the language in Xcode and translate the keys in the app, Share and widget `Localizable.xcstrings` files. The app and widget share `SharedViews/WidgetPlan.xcstrings`; edit it once. English is the literal source key unless an explicit English variant supplies the source wording. Keep names such as Dear Little Planet and Sprout consistent with [the product voice](BRANDING.md).
2. Add the language’s `.lproj/Localizable.strings` in the same `Resources` directory in `PlanetCore` and `PlanetTools`. The packages use `.strings` so `swift test` and Xcode can both use their resources. Keep one quoted `"key" = "value";` per line and use `bundle: .module` for package copy. Use a `.stringsdict` if a new package message needs plural inflection, and extend the check when that first message lands.
3. Keep a plain SwiftUI literal in a localizable initializer where it fits. Use `String(localized:)` when UIKit, a notification, a dynamic SwiftUI title or other code needs a `String`. Move constructions such as `prefix + name + suffix` to a whole sentence with a name argument. An argument can move using a positional placeholder such as `%2$@`. Keep its type. Put singular and plural variants in the same entry. Keep words that serve as identifiers and enum raw values stable, with presentation at their call site.
4. Put App Shortcut trigger phrases in the app target’s localized `AppShortcuts.strings` so they work on iOS 16. Keep parameter summaries in the app’s ordinary catalog. Both use named tokens such as `${applicationName}` and `${crop}`. Preserve the token when translating the surrounding phrase. Keep existing Shortcut return values stable and use the Siri dialog and snippet for presentation.
5. Run `python3 products/ios/check-localizations.py` from the repository root. It checks resource translations, typed placeholders, named parameters, and German plural variants. The source check recognizes common SwiftUI and App Intent literal calls, formatted interpolation, single-line literal branches and raw concatenation starting with a prose literal. It reports the file and line. Run with `--language <tag>` for another language. The source check compares interpolation templates and slot counts. Type inference, overload selection, indirect and multiline expressions, and words inside dynamic arguments need the fresh Xcode export or the native journey.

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

`AdviceLanguage` selects the native rendering where the screen requests it. `PlanetCore` supplies `language.core(…)` for the package's own resources, and `PlanetTools` uses `language.tools(…)` for tool-adapter copy. Add an English template and a translation to the package's existing `Localizable.strings`. Keep arguments as separate values. These templates accept `%@` arguments, allow positional variants such as `%2$@`, and use `%%` for a literal percent in a formatted message. Pick a singular or plural sentence from the count, then render it. Use the phone's formatting locale for numbers, dates and lists where the surrounding display uses it. Pick the unknown, reported, published or estimated message using the evidence before formatting. Keep a missing count optional through that decision. Preserve source quotes, names entered by the player and buyer codes as arguments.

Today hands language into the visit advice and choice preview. Before Reset hands language into its dedicated native read and presents dates in the chosen zone. Market and Tonight hand language into their local calculation and render the resulting comparison, count, reserve, claim or estimate. Catalogue lookups for the selected game language stay independent. The reset guide matches task names using the original board, title and sets, and marks a fallback when a German name is unavailable. The crop rotation matches exact public crop names before presenting a translated label. The [German task table](https://api.miracleparade.com/v1/datasets/daily-tasks?langs=deu,eng), [German event table](https://api.miracleparade.com/v1/datasets/season-of-snowfall?langs=deu,eng) and [German public name index](https://api.miracleparade.com/v1/search-index?lang=deu) are the sources for the game terms introduced here.

Native chat and Planet Questions opt into display cards for visit plans, harvest comparisons and recipes. The native reply adapter calls the same handler in-process and receives display cards and display text alongside the ordinary tool result. The paper slip, copy and share read the display card. Planet Questions and the chat's evidence disclosure read the display text. Models receive the established textual evidence, and journal saves use the canonical text and cards. Display values have no persistence of their own.

Recipe and cooking displays use dated counts for stock, the public catalogue for published requirements, and separate wording for reported caps, incomplete counts and estimates. The cooking report list renders its saved fields for the reader while the tool still returns the report JSON. Goal summaries keep the player's titles, notes, story entries and bookmarks. Setup comparisons distinguish a confirmed zero from no saved quantity. Goal deletion, undo and cooking-report changes execute once and render their two receipts from the same saved result. Read-only recipe and cooking displays can make a second catalogue read for the chosen game language. If that read fails, the established answer remains available. Unmodified public source excerpts can retain their original wording.

The same native adapter can return written display text separately from the tool's text. Use `Reply.displayText` for a written answer or a visible reading in chat and `Reply.displayCards` for the slips the player sees, copies or shares. Keep using `Reply.text` for tool and model context and `Reply.cards` for journal saves. This bridge also serves public-guide chat. If a localized read cannot be produced, the displayed reading identifies its original wording. The date, count, source and catalogue ID still come from the operation. For example, an absent count stays unknown, a dated zero stays zero, and published reset times retain a separate label from player-reported times.

An English instruction asks Sprout to answer in the app language and to address German players as **du**. The on-device route includes it in the measured instructions before allocating room for the question, selected schemas, evidence and answer. Keep tool schemas and the selector instructions in English. Leave player quotes and attached evidence intact. German “Welche Erinnerungen habe ich?” uses the existing local reminder-list path without a model. German reminder scheduling language and broader authored answers still need their own pass. This work adds no translation service or transmission of player text.

Localize at the point of display. Keep stored goal IDs, dates, types, play plans, page text, exported payloads and card files in their existing formats. Widgets read the existing small Home Screen snapshot of the plan. It can contain the player’s own words and catalogue labels from the last app refresh. Notification content is rendered as it is scheduled. A pending notification keeps its scheduled wording after a language change.

The printable journal preview uses the app language for book headings, image labels and the colophon. The shared or saved HTML album uses the established export text. Both editions preserve page text, source attribution and original pictures.

## Check a translation in use

The focused iPhone journey is `testGermanFirstVisitAndJournalSave` in the native workflow. It launches the app in German, starts and finishes a sample step, then saves a journal page. Also run the Swift package suite and the existing English journeys on the candidate. The workflow’s catalogue check can run on Linux, while native strings, App Intents, on-device tokenization and rendered layouts require Apple’s tools or hardware.

Exercise Today with a time budget, an untimed step and a price target that expires during the visit. Check Before Reset with both an unknown snow count and a reported zero, plus reported and published reset times. In Market, share a comparison with an unpriced stack and an expired or filtered buyer board. On the same app build, compare an English tool reply and a journal save with the German card displayed for the same operation. In Tonight, check the difference between a displayed bid, a published item price and an estimated dish outcome.

For recipes, check two dishes competing for a stack, an uncounted substitute and a confirmed zero. Open a one-ingredient-away group, a quest match and a cooking report with an unreported daily limit. Read a setup goal with a published requirement, then delete and restore a goal with a player-written title. Try German app prose with both German and English game names, and copy and share the recipe card from the same turn whose tool evidence stays in English.

For Neighbor rounds, try a card with an unnamed entry, a saved gift with no bag count, and a conversation reported on the game day without a time. For Sprout, compare a catch list and a shared catch spot, a shop with an unknown balance, a dated zero and a positive Dough estimate, an unmarked gallery entry, and an outfit whose full cost is unknown. Use one answer with a display card to check that the screen, copied text and share sheet use the same presentation. Check the reading passed to a model and the saved card against their canonical versions separately. Repeat with the app in German and game names set to English.

## Next copy passes

The counts below are distinct strings per file with at least three plain English words, after removing simple interpolations, URLs and strings already passed to a localization call. They include tool guidance and canonical English output as well as visible prose, so they show where to look, not how much a player sees in English.

| Pass | Source candidates | First presentation seam |
| --- | ---: | --- |
| Neighbor rounds | 45 across 6 files, baseline 119 | `NeighborRound`, `NeighborGiftRound`, `NeighborChatRound`, `SavedGiftVisit`, `NeighborGiftRoundLookup` and `NeighborChatLookup`. Check nested recipe/packing reports, gift preferences and history receipts, and old roster reports. |
| Other Sprout answers and cards | 230 across 5 files, baseline 245 | `EverydayAnswerCards`, `AnswerCardSources`, `LocalPlanetSession`, `ModelReply` and `OnDeviceChatContext`. Check catch and gallery source details, shelf schedules, suggested outfit/room pairing reasons, and replies outside the localized read routes. The model instructions and provider text stay as supplied. |

Two carryovers affect the recipe and goal journey. Neighbor request and gift details still use the Neighbor renderers. Some catalogue captions inside recipe and Memo details still use the available source wording. The [public cooking table](https://api.miracleparade.com/v1/datasets/cooking?langs=deu,eng) supplies the selected-language milestone names and the published requirements where available.
