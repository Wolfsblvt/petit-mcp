# Localizing Dear Little Planet

## Meaning

This document owns the translation workflow for the iOS app, Share extension, widget and Swift packages. English is the source. German resources include the first visit, journal, plan, Market, sign-in, imports, VoiceOver copy and Shortcuts. Planner and assistant prose from the Swift packages has its own localization pass. An Apple build, localization export and device check establish coverage in use.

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

For planning and answers, keep each fact or observation in its existing typed field until rendering. The first-visit draft is player-facing, editable text and uses whole sentences. The separate tool IDs, parameters, selectors, schemas and tool evidence continue to serve their existing machine consumers. Use the same rule for new reply templates. `LocalPlanetSession.firstMoveAdvice` renders selected follow-ups for Today in the package’s language. The default continues to supply the established English tool prose. The save-note Shortcut gives Siri and the snippet a localized receipt while preserving the previous English return value for Shortcuts workflows.

An English instruction asks Sprout to answer in the app language and to address German players as **du**. The on-device route includes it in the measured instructions before allocating room for the question, selected schemas, evidence and answer. Keep tool schemas and the selector instructions in English. Leave player quotes and attached evidence intact. German “Welche Erinnerungen habe ich?” uses the existing local reminder-list path without a model. German reminder scheduling language and broader authored answers still need their own pass. This work adds no translation service or transmission of player text.

Localize at the point of display. Keep stored goal IDs, dates, types, play plans, page text, exported payloads and card files in their existing formats. Widgets read the existing small Home Screen snapshot of the plan. It can contain the player’s own words and catalogue labels from the last app refresh. Notification content is rendered as it is scheduled. A pending notification keeps its scheduled wording after a language change.

The printable journal preview uses the app language for book headings, image labels and the colophon. The shared or saved HTML album uses the established export text. Both editions preserve page text, source attribution and original pictures.

## Check a translation in use

The focused iPhone journey is `testGermanFirstVisitAndJournalSave` in the native workflow. It launches the app in German, starts and finishes a sample step, then saves a journal page. Also run the Swift package suite and the existing English journeys on the candidate. The workflow’s catalogue check can run on Linux, while native strings, App Intents, on-device tokenization and rendered layouts require Apple’s tools or hardware.
