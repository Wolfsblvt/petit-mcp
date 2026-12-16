"""Verify the bundled notices and the Event Center deadline."""

from datetime import datetime
import unittest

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
