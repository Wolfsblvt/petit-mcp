from pathlib import Path
import tempfile
import unittest

from petit_mcp.journal import Journal
from petit_mcp.transfer import export_player, restore_player


class PlayerTransfer(unittest.TestCase):
    def test_move_player_context_without_browser_session(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            before = root / "before"
            book = Journal(before / "companion.sqlite3")
            book.save_goal("garden", "Plan garden", 4, 10, False)
            snap = {"role": {"uid": "1", "server": "fixture"}, "observed_at": "2026-12-10T00:00:00+00:00",
                    "source": "HoYoLAB Planet Card", "facts": {"profile": {"level": 4}}}
            book.remember(snap)
            (before / "browser").mkdir()
            (before / "browser" / "session").write_text("do-not-export")
            export = root / "player.json"
            expected = {"goals": 1, "observations": 1, "markets": 0}
            self.assertEqual(export_player(before, export), expected)
            self.assertNotIn("do-not-export", export.read_text())
            with self.assertRaises(FileExistsError):
                export_player(before, export)
            after = root / "after"
            self.assertEqual(restore_player(export, after), expected)
            restored = Journal(after / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), book.list_goals())
            self.assertEqual(restored.latest("1", "fixture"), snap)
            self.assertFalse((after / "browser").exists())
            with self.assertRaises(ValueError):
                restore_player(export, after)
