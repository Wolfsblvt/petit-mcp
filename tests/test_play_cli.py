"""Use the player's account-free terminal commands against an isolated journal."""

from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import os
import tempfile
import unittest
from unittest.mock import patch

from petit_mcp import play
from petit_mcp.server import record_collection_entry


class TerminalPlan(unittest.TestCase):
    def setUp(self):
        state = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, {"PETIT_STATE_DIR": state}))

    def run_plan(self, *args):
        with redirect_stdout(StringIO()) as output:
            play.main(args)
        return output.getvalue()

    def test_goal_lifecycle(self):
        self.assertIn("goal set", self.run_plan())
        self.run_plan("goal", "set", "garden", "Plan my garden", "--estimate", "10", "--priority", "5")
        for _ in range(2):
            plan = self.run_plan("--minutes", "15")
            self.assertIn("1. Plan my garden", plan)
            self.assertIn("Unallocated: 5 minutes", plan)
            self.run_plan("goal", "set", "garden", "Plan my garden", "--estimate", "10", "--priority", "5")
        self.run_plan("goal", "finish", "garden")
        self.assertEqual(self.run_plan("goal", "list").strip(), "garden | done | priority 5 | 10 minutes | Plan my garden")
        self.assertNotIn("1. Plan my garden", self.run_plan())
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            self.run_plan("goal", "set", "garden", "Invalid replacement", "--estimate", "0")
        self.assertIn("garden | done", self.run_plan("goal", "list"))
        self.run_plan("goal", "set", "garden", "Water seedlings")
        self.assertIn("1. Water seedlings", self.run_plan())

    def test_choose_one_of_two_saved_planets(self):
        for uid, name in (("100", "Amber fish"), ("200", "Blue fish")):
            record_collection_entry(uid, "test", "local.fish", name, "wanted")
        choices = self.run_plan()
        self.assertIn("UID 100 | server test", choices)
        self.assertIn("UID 200 | server test", choices)
        self.assertIn("UID 100 | server test", self.run_plan("--uid", "999"))
        selected = self.run_plan("--uid", "100", "--server", "test")
        self.assertIn("Amber fish", selected)
        self.assertNotIn("Blue fish", selected)
