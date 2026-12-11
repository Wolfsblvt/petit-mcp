import json
import tempfile
import unittest
from datetime import UTC, datetime, timedelta
from pathlib import Path
from unittest.mock import patch

from pydantic import ValidationError

from petit_mcp import server
from petit_mcp.transfer import export_player, ingest_readings, restore_player


class PlayerCollection(unittest.IsolatedAsyncioTestCase):
    async def test_transcribed_names_lead_to_a_specific_wanted_entry_without_sending_the_page(self):
        rows = [{"kind": "critter", "id": "critter.1", "name": "Falter", "alt": "Moth"},
                {"kind": "furniture", "id": "furniture.2", "name": "Falter", "alt": "Moth"},
                {"kind": "critter", "id": "critter.3", "name": "Käfer", "alt": "Beetle"}]
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}), \
                patch.object(server.catalogue, "fetch", side_effect=lambda *a, **k: {"status": "ok", "data": rows}) as fetch:
            page = await server.match_catalogue_names(["Moth", "Käfer", "Beetle", "Unreadable"], "deu")
            fetch.assert_awaited_once_with("/search-index", lang="deu")
            self.assertEqual(page["entries"], {"critter.3": "Käfer"})
            self.assertEqual([x["reason"] for x in page["unresolved"]], ["ambiguous", "no_exact_match"])
            self.assertEqual(server.list_collection_entries("1", "test")["entries"], [])
            known = await server.match_catalogue_names(["Falter"], "deu", "critter")
            self.assertEqual(known["entries"], {"critter.1": "Falter"})
            server.record_collection_page("1", "test", "creatures", "wanted", known["entries"])
            move, = (await server.what_should_i_do_next())["recommendations"]
            self.assertEqual((move["action"], move["entry_id"]), ("Look for Falter.", "critter.1"))
            self.assertEqual(server.list_collection_entries("1", "test", state="discovered")["entries"], [])

    def test_collection_page_updates_only_reported_entries_and_preserves_private_notes(self):
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}):
            stamp = datetime(2026, 3, 10, tzinfo=UTC)
            for entry_id, offset in (("local.lantern", -1), ("local.chair", 1), ("local.pond", -1)):
                server.record_collection_entry("42", "one", entry_id, entry_id, "wanted", "furniture", "Find oak",
                                               stamp + timedelta(days=offset))
            names = {"local.lantern": "Lantern", "local.chair": "Chair", "local.shelf": "Shelf"}
            args = ("42", "one", "furniture", "discovered")
            receipt = server.record_collection_page(*args, names, stamp)
            self.assertEqual(receipt["recorded"], ["local.lantern", "local.shelf"])
            self.assertEqual(receipt["newer_entries_preserved"], ["local.chair"])
            self.assertEqual(server.record_collection_page(*args, names, stamp), receipt)
            with self.assertRaises(ValidationError):
                server.record_collection_page(*args, {"local.unwritten": "New", "local.bad": "  "}, stamp)
            all_rows = server.list_collection_entries("42", "one")["entries"]
            rows = {r["entry_id"]: r for r in all_rows}
            self.assertEqual(set(rows), {*names, "local.pond"})
            self.assertEqual((rows["local.lantern"]["state"], rows["local.lantern"]["note"]), ("discovered", "Find oak"))
            self.assertEqual((rows["local.chair"]["state"], rows["local.pond"]["state"]), ("wanted", "wanted"))
            self.assertEqual(rows["local.shelf"]["observed_at"], rows["local.lantern"]["observed_at"])
            self.assertEqual(server.list_collection_entries("42", "two")["entries"], [])

    async def test_remember_find_correct_and_forget_on_one_planet(self):
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}):
            before = datetime(2026, 12, 1, tzinfo=UTC)
            after = before + timedelta(days=1)
            args = ("42", "one", "local.lantern", "Blue lantern")
            server.record_collection_entry(*args, "wanted", "furniture", "Ask about the recipe", before)
            server.record_collection_entry("42", "two", "local.lantern", "Other lantern", "discovered")
            self.assertFalse(any("entry_id" in row for row in (await server.what_should_i_do_next())["recommendations"]))
            target, = (await server.what_should_i_do_next(uid="42", server="one"))["recommendations"]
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
