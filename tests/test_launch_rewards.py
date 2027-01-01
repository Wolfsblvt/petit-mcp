"""Verify the bundled notices and the Event Center deadline."""

from datetime import datetime
from pathlib import Path
import re
import tomllib
import unittest

from petit_mcp import shared_files
from petit_mcp.launch_rewards import guide
from petit_mcp.server import get_launch_reward_rules


class LaunchRewards(unittest.TestCase):
    def test_letter_changes_where_to_check_at_the_official_deadline(self):
        before = guide(datetime.fromisoformat("2027-01-02T21:59:59Z"))
        after = guide(datetime.fromisoformat("2027-01-02T22:00:00Z"))
        self.assertIn("Event Center", before["events"][0]["check_now"])
        self.assertIn("PuffPost Box", after["events"][0]["check_now"])
        self.assertEqual(after["events"][0]["ends_exclusive"], "2027-01-02T22:00:00Z")
        self.assertIn("Event Center", after["events"][1]["check_now"])

    def test_tool_returns_public_sources_and_leaves_claims_unknown(self):
        report = get_launch_reward_rules()
        self.assertEqual(report["unlock_memo"], "Miracle Parade Station")
        self.assertEqual([row["source"].rsplit("/", 1)[-1] for row in report["events"]],
                         ["167634", "167612", "167611"])
        self.assertIn("claims are unknown", report["coverage"])
        self.assertIn("HoYoLAB web check-in is a separate activity", report["coverage"])

    def test_every_shared_file_is_in_the_package_and_the_container(self):
        root = Path(__file__).resolve().parents[1]
        asked = {name for source in (root / "products/mcp/petit_mcp").glob("*.py")
                 for name in re.findall(r'shared_files\.read\("([^"]+)"\)', source.read_text(encoding="utf-8"))}
        self.assertIn("launch-rewards.json", asked)
        # Local guide filenames come from the question vocabulary, not literal read calls.
        vocabulary = shared_files.read("game-guide-topics.json")
        asked.update(f"{topic['localGuide']}-guide.json" for language in vocabulary.values()
                     for topic in language["topics"] if topic.get("localGuide"))
        project = tomllib.loads((root / "pyproject.toml").read_text(encoding="utf-8"))
        packed = project["tool"]["hatch"]["build"]["targets"]["wheel"]["force-include"]
        self.assertEqual({target.removeprefix("petit_mcp/") for target in packed.values()}, asked)
        for source in packed:
            self.assertTrue((root / source).is_file(), source)
            for listing in ("Dockerfile", ".dockerignore"):
                self.assertIn(source, (root / listing).read_text(encoding="utf-8"), listing)

