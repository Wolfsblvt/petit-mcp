import json
import tempfile
import unittest
from datetime import UTC, datetime, timedelta
from pathlib import Path
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.transfer import export_player, ingest_readings, restore_player


class PlayerCollection(unittest.TestCase):
    def test_remember_find_correct_and_forget_on_one_planet(self):
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}):
            before = datetime(2026, 12, 1, tzinfo=UTC)
            after = before + timedelta(days=1)
            args = ("42", "one", "local.lantern", "Blue lantern")
            server.record_collection_entry(*args, "wanted", "furniture", "Ask about the recipe", before)
            server.record_collection_entry("42", "two", "local.lantern", "Other lantern", "discovered")
            self.assertFalse(any("entry_id" in row for row in server.what_should_i_do_next()["recommendations"]))
            target, = server.what_should_i_do_next(uid="42", server="one")["recommendations"]
            self.assertEqual((target["entry_id"], target["note"]), ("local.lantern", "Ask about the recipe"))
            server.record_collection_entry(*args, "discovered", "furniture", "Made one", after)
            stale = server.record_collection_entry(*args, "wanted", observed_at=before)
            self.assertEqual(stale["status"], "newer_entry_preserved")
            self.assertEqual(server.list_collection_entries("42", "one", "wanted")["entries"], [])
            server.record_collection_entry("42", "one", "local.chair", "Chair", "discovered", "furniture", observed_at=after)
            page = server.list_collection_entries("42", "one", category="furniture", limit=1)
            self.assertEqual(page["entries"][0]["entry_id"], "local.chair")
            last = server.list_collection_entries("42", "one", "discovered", "furniture", 1, page["next_offset"])
            self.assertEqual(last["entries"][0]["note"], "Made one")
            self.assertIsNone(last["next_offset"])
            self.assertTrue(server.forget_collection_entry("42", "one", "local.lantern")["removed"])
            self.assertFalse(server.forget_collection_entry("42", "one", "local.lantern")["removed"])
            self.assertEqual(server.list_collection_entries("42", "two")["entries"][0]["name"], "Other lantern")

    def test_full_export_keeps_collection_and_reading_ingest_never_copies_it(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            local = root / "player"
            with patch.dict("os.environ", {"PETIT_STATE_DIR": str(local)}):
                server.record_collection_entry("1", "sky", "local.star", "Star", "wanted", note="Private note")
            full = root / "full.json"
            reads = root / "readings.json"
            expected = export_player(local, full)
            self.assertEqual(json.loads(full.read_text())["format"], "petit-player-v5")
            self.assertEqual(restore_player(full, root / "restored"), expected)
            with patch.dict("os.environ", {"PETIT_STATE_DIR": str(root / "restored")}):
                self.assertEqual(server.list_collection_entries("1", "sky")["entries"][0]["note"], "Private note")
            export_player(local, reads, readings_only=True)
            self.assertNotIn("Private note", reads.read_text())
            ingest_readings(full, root / "receiver")
            with patch.dict("os.environ", {"PETIT_STATE_DIR": str(root / "receiver")}):
                self.assertEqual(server.list_collection_entries("1", "sky")["entries"], [])
