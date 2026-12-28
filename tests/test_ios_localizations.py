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
