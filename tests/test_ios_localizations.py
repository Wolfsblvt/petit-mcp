"""Regression cases for the offline iOS localization check."""

import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch


CHECKER = Path(__file__).resolve().parents[1] / "products/ios/check-localizations.py"
spec = importlib.util.spec_from_file_location("ios_localizations", CHECKER)
localizations = importlib.util.module_from_spec(spec)
spec.loader.exec_module(localizations)


class IOSLocalizations(unittest.TestCase):
    def test_plain_string_arguments_that_bypass_catalogue_lookup(self):
        source = r'''
freshness(
    label: reading.source == "HoYoLAB Planet Card" ? "Card" : "Reading",
    source: reading.source
)
.searchable(text: $query,
            prompt: "Crop name or ID")
LabeledContent(name, value: "\(quantity) units")
Text(modelID + (enabled ? " · Journal included" : " · Public guides only"))
// freshness(label: "Commented out", source: source)
let debug = #"freshness(label: "Example log", source: "Test")"#
'''
        errors = localizations.check_plain_screen_copy(Path("App/Example.swift"), source)
        self.assertEqual(len(errors), 6)
        for error, label in zip(errors, (
            "Card", "Reading", "Crop name or ID", "{argument} units",
            " · Journal included", " · Public guides only",
        ), strict=True):
            self.assertIn(repr(label), error)
            self.assertIn("App/Example.swift:", error)

    def test_localized_copy_and_reasoned_verbatim_label_at_display_boundary(self):
        source = r'''
freshness(label: String(localized: "Card"), source: reading.source)
.searchable(text: $query, prompt: Text("Crop name or ID"))
LabeledContent(name, value: String(localized: "\(quantity) units", locale: PlayerLanguage.locale))
Text("Picture \(index + 1)")
Text(verbatim: "Swift MCP SDK") // localization-verbatim: Upstream project name.
'''
        self.assertEqual(localizations.check_plain_screen_copy(Path("App/Example.swift"), source), [])

    def test_composed_labels_and_parameterized_summary(self):
        source = r'''
Text("Review \(items.filter { $0.title != "" }.count) pictures")
Text(ready ? "Saved" : "Still in review")
.accessibilityLabel("Open " + item.name)
Summary("Save \(\.$note) in my journal")
'''
        keys = (
            "Review %lld pictures", "Saved", "Still in review", "Open %@",
            "Save ${note} in my journal",
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in localizations.CATALOGUES:
                table = root / name
                table.parent.mkdir(exist_ok=True)
                table.write_text(json.dumps({"strings": {key: {} for key in keys[:2]}}))
            for name in ("JournalQuickAction.swift", "HomeScreenPlanCard.swift"):
                (root / "SharedViews" / name).touch()
            swift = root / "App/Example.swift"
            swift.write_text(source)
            with patch.object(localizations, "IOS", root):
                _, errors = localizations.check_static_copy()
                self.assertEqual(len(errors), 3)
                self.assertIn("Still in review", errors[0])
                self.assertIn("whole localizable template", errors[1])
                self.assertIn("Save ${note} in my journal", errors[2])
                (root / "App/Localizable.xcstrings").write_text(
                    json.dumps({"strings": {key: {} for key in keys}})
                )
                swift.write_text(source.replace('"Open " + item.name', r'"Open \(item.name)"'))
                self.assertEqual(localizations.check_static_copy(), (5, []))

    def test_named_shortcut_parameters_must_survive(self):
        source = "What ${kind} can I catch in ${applicationName}"
        self.assertIsNone(localizations.compatible(source, "In ${applicationName}: Welche ${kind}?"))
        self.assertIn("keep all named parameters", localizations.compatible(source, "Was kann ich fangen?"))

    def test_prepared_package_plurals_require_every_category_and_keep_argument_types(self):
        project = (localizations.IOS / localizations.PROJECT).read_text(encoding="utf-8")
        categories = ("one", "few", "many", "other")
        with tempfile.TemporaryDirectory() as directory:
            draft = Path(directory) / "pl"
            localizations.prepare_language("pl", list(categories), project, draft)
            for package in localizations.PACKAGES:
                table = localizations.package_plurals(package, "pl")
                path = draft / table
                entries = plistlib.loads(path.read_bytes())
                for entry in entries.values():
                    forms = entry["count"]
                    self.assertEqual(tuple(forms)[2:], categories)
                    self.assertTrue(all(forms[category] == "" for category in categories))

            relative = localizations.package_plurals("PlanetCore", "pl")
            english = localizations.IOS / localizations.package_plurals("PlanetCore", "en")
            entries = plistlib.loads((draft / relative).read_bytes())
            source = plistlib.loads(english.read_bytes())
            for key, entry in entries.items():
                for category in categories:
                    entry["count"][category] = source[key]["count"].get(category, source[key]["count"]["other"])
            key = "%1$lld pages since %2$@"
            entries[key]["count"].update(one="Jedna strona od %2$@", few="%2$@ – %1$lld strony",
                                         many="", other="%1$@ strony od %2$@")
            target = draft / relative
            target.write_bytes(plistlib.dumps(entries))
            terms = localizations.GameTerms(localizations.IOS / "game-terms.json", "pl")
            _, errors = localizations.check_package_plurals(
                localizations.IOS / relative, "pl", terms, categories, target
            )
            self.assertEqual(errors, [
                f"{key!r}: add the pl 'many' plural.",
                f"{key!r} (other): keep argument indexes and types, using %1$lld for the count.",
            ])

    def test_game_terms_check_each_plural_and_allow_a_scoped_exception(self):
        relative = "App/Localizable.xcstrings"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            table = root / relative
            table.parent.mkdir()
            glossary = root / "game-terms.json"
            glossary.write_text(json.dumps({
                "terms": {
                    "Bag": {
                        "english": r"\bbags?\b",
                        "translations": {
                            "de": {"word": "Rucksack", "match": r"\bRucks(?:ack|äck)\w*\b"},
                            "fr": {"word": "sac"},
                        },
                    },
                },
                "exceptions": [{
                    "language": "de", "file": relative, "key": "Accessory label", "term": "Bag",
                    "reason": "A wearable fashion accessory, separate from the inventory.",
                }],
            }))
            one = {"stringUnit": {"state": "translated", "value": "In %lld Rucksackfach"}}
            other = {"stringUnit": {"state": "translated", "value": "In %lld Beuteln"}}
            table.write_text(json.dumps({
                "sourceLanguage": "en",
                "strings": {
                    "Count label": {"localizations": {
                        "en": {"stringUnit": {"state": "translated", "value": "In %lld bags"}},
                        "de": {"variations": {"plural": {"one": one, "other": other}}},
                    }},
                    "Accessory label": {"localizations": {
                        "en": {"stringUnit": {"state": "translated", "value": "Bag"}},
                        "de": {"stringUnit": {"state": "translated", "value": "Umhängetasche"}},
                    }},
                },
            }))
            with patch.object(localizations, "IOS", root):
                german = localizations.GameTerms(glossary, "de")
                _, errors = localizations.check_catalogue(table, "de", german, ("one", "other"), None)
                self.assertEqual(len(errors), 1)
                self.assertIn("'Count label': use 'Rucksack'", errors[0])
                self.assertIn("(other)", errors[0])
                self.assertEqual(german.check(table, "Other label", "bags", "In den Rucksäcken"), [])
                self.assertTrue(german.check(root / "Widget/Localizable.xcstrings", "Accessory label", "Bag", "Tasche"))
                self.assertEqual(german.check(table, "Badge", "Badge", "Abzeichen"), [])
                french = localizations.GameTerms(glossary, "fr")
                self.assertEqual(french.check(table, "Other label", "Bag", "Dans le sac"), [])
                self.assertTrue(french.check(table, "Accessory label", "Bag", "Pochette"))
