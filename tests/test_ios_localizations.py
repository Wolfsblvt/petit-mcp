"""Regression cases for the offline iOS localization check."""

import importlib.util
import json
from pathlib import Path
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
