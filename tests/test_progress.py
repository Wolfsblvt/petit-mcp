"""Verify dated and role-scoped comparisons of uneven Chronicle readings."""

from datetime import datetime
from pathlib import Path
import tempfile
import unittest

from petit_mcp.journal import Journal


class ProgressHistory(unittest.TestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.book = Journal(Path(state.name) / "player.sqlite3")

    def observe(self, day, value, server="home", **fields):
        self.book.remember({"role": {"uid": "1", "server": server},
            "observed_at": f"2026-01-{day:02d}T12:00:00+00:00",
            "facts": {"omnidex": {"collected": value, **fields}}})

    def test_timezone_boundary_and_partial_observations(self):
        self.observe(1, "10", total=90, categories=[{"type_id": "2", "collected": "3"}])
        self.observe(2, 20)
        self.observe(3, 25, categories=[{"type": "plants", "collected": 5}])
        self.observe(4, 99, server="elsewhere")
        result = self.book.changes("1", "home", datetime.fromisoformat("2026-01-02T00:00:00+08:00"))
        self.assertEqual({row["field"]: row["delta"] for row in result["changes"]},
                         {"omnidex.collected": 15, "omnidex.categories.plants.collected": 2})
        self.assertEqual(result["incomparable_fields"], ["omnidex.total"])
        self.assertEqual(self.book.changes("1", "home")["changes"][0]["delta"], 5)

    def test_counter_type_changes_and_missing_baselines(self):
        self.observe(2, "0")
        self.observe(3, 0)
        self.assertEqual(self.book.changes("1", "home")["changes"], [])
        before = datetime.fromisoformat("2026-01-01T00:00:00+00:00")
        after = datetime.fromisoformat("2026-01-04T00:00:00+00:00")
        self.assertEqual(self.book.changes("1", "home", before)["status"], "no_baseline_at_requested_time")
        self.assertEqual(self.book.changes("1", "home", after)["status"], "no_later_observation")
