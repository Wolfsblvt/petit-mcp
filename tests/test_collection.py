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
    def test_find_the_planet_from_a_clue_without_combining_identical_entries(self):
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}):
            start = datetime(2026, 3, 1, tzinfo=UTC)
            roles = [{"uid": "42", "server": "garden"}, {"uid": "42", "server": "hill"},
                     {"uid": "84", "server": "hill"}]
            for role in reversed(roles):
                server.record_collection_entry(**role, entry_id="local.moth", name="Moth", category="creatures",
                    state="wanted", note="Beside the bridge", observed_at=start)
            server.record_collection_entry(**roles[1], entry_id="local.fern", name="Bridge fern", category="plants",
                state="discovered", observed_at=start + timedelta(hours=1))
            first = server.list_collection_entries(query="Bridge", limit=2)
            second = server.list_collection_entries(query="Bridge", limit=2, offset=first["next_offset"])
            self.assertIsNone(first["role"])
            self.assertIsNone(second["next_offset"])
            self.assertEqual([row["role"] for row in first["entries"] + second["entries"]], [roles[1], *roles])
            later = server.list_collection_entries(query="bridge", since=start, state="discovered")
            self.assertEqual(later["entries"], first["entries"][:1])
            found = server.list_collection_entries(query="bridge", category="creatures", state="wanted")
            self.assertEqual([row["role"] for row in found["entries"]], roles)
            selected = server.list_collection_entries(**found["entries"][2]["role"], query="bridge")
            self.assertEqual(selected["role"], roles[2])
            self.assertNotIn("role", selected["entries"][0])
            for invalid in [{}, {"query": " "}, {"uid": "42", "query": "bridge"}, {"server": "hill", "query": "bridge"}]:
                with self.assertRaisesRegex(ValueError, "uid and server"):
                    server.list_collection_entries(**invalid)

    def test_find_clues_before_paging_and_keep_wildcards_literal(self):
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}):
            role = {"uid": "42", "server": "garden"}
            start = datetime(2026, 3, 1, tzinfo=UTC)
            for i, clue in enumerate(["Brücke 20%", "Upstream", "Bei der Brücke", "Downstream"]):
                server.record_collection_entry(**role, entry_id=f"local.{i}", name=f"Flower {i}", note=clue,
                    category="plants", state="wanted", observed_at=start + timedelta(hours=i))
            args = dict(**role, state="wanted", query="BRÜCKE", limit=1)
            first = server.list_collection_entries(**args)
            self.assertEqual((first["query"], first["entries"][0]["name"], first["next_offset"]), ("BRÜCKE", "Flower 2", 1))
            second = server.list_collection_entries(**args, offset=first["next_offset"])
            self.assertEqual(second["entries"][0]["name"], "Flower 0")
            self.assertIsNone(second["next_offset"])
            self.assertEqual(server.list_collection_entries(**role, query="%")["entries"], second["entries"])
            self.assertEqual(server.list_collection_entries(**args, since=start)["entries"], first["entries"])
            self.assertEqual(server.list_collection_entries(**args, category="dishes")["entries"], [])
            self.assertEqual(len(server.list_collection_entries(**role, query="Plants")["entries"]), 4)

    async def test_names_without_ids_keep_clues_and_lead_with_the_first_new_target(self):
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}):
            role = {"uid": "42", "server": "garden"}
            before = datetime(2026, 3, 1, tzinfo=UTC)
            server.record_collection_entry(**role, entry_id="crop.1", name="Mint", state="discovered",
                                           category="plants", note="Beside the gate", observed_at=before)
            saved, = server.list_collection_entries(**role)["entries"]
            names = ["  Ｍint ", "Wolf’s Leaf", "WOLF'S LEAF", "Pear"]
            page = dict(**role, category="plants", names=names, observed_at=before + timedelta(days=1))
            receipt = server.add_collection_names(**page, state="wanted")
            self.assertEqual(list(receipt["added"].values()), ["Wolf’s Leaf", "Pear"])
            self.assertEqual(receipt["existing_names_unchanged"], ["Ｍint"])
            retry = server.add_collection_names(**page, state="discovered")
            self.assertEqual(retry["added"], {})
            self.assertIsNone(retry["observed_at"])
            self.assertEqual(server.list_collection_entries(**role, state="discovered")["entries"], [saved])
            target = (await server.what_should_i_do_next(**role))["recommendations"][0]
            self.assertEqual(receipt["added"][target["entry_id"]], "Wolf’s Leaf")
            for other in ({"category": "dishes"}, {"server": "other"}):
                result = server.add_collection_names(**{**page, **other}, state="discovered")
                self.assertEqual(len(result["added"]), 3)
            with self.assertRaises(ValidationError):
                server.add_collection_names(**role, category="plants", names=["Fig", "Two\nlines"], state="wanted")
            self.assertEqual(len(server.list_collection_entries(**role, category="plants")["entries"]), 3)

    async def test_wanted_target_follows_the_visit_focus_without_reordering_the_journal(self):
        with tempfile.TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}):
            role = {"uid": "42", "server": "garden"}
            server.journal().remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": "2026-03-01T10:00:00Z",
                "facts": {"omnidex": {"categories": [{"type_id": 2, "collected": 4, "total": 5},
                                                     {"type_id": 1, "collected": 2, "total": 30}]}}})
            day = datetime(2026, 3, 1, tzinfo=UTC)
            for index, (category, name) in enumerate([("plants", "Bean"), ("plants", "Mint"), ("creatures", "Koi"),
                                                      ("dishes", "Tart")]):
                server.record_collection_entry(**role, entry_id="local." + name.lower(), name=name, state="wanted",
                                               category=category, note="Find " + name, observed_at=day + timedelta(days=index))
            usual = await server.what_should_i_do_next(**role)
            target = usual["recommendations"][0]
            self.assertEqual((target["entry_id"], target["note"]), ("local.mint", "Find Mint"))
            self.assertIn("wanted entry in plants", target["reason"])
            self.assertEqual(target["source"], "player collection journal")
            other = await server.what_should_i_do_next(**role, collection_focus="least_complete")
            self.assertEqual(other["recommendations"][0]["entry_id"], "local.koi")
            self.assertEqual(server.list_collection_entries(**role)["entries"][0]["name"], "Tart")
            key = other["recommendations"][0]["entry_id"]
            state = server.set_collection_state(**role, entry_id=key, state="discovered", observed_at=day + timedelta(days=4))
            self.assertEqual(state, {"entry_id": key, "status": "recorded"})
            fallback = await server.what_should_i_do_next(**role, collection_focus="least_complete")
            self.assertEqual(fallback["recommendations"][0]["entry_id"], "local.tart")
            self.assertIn("no wanted entries labeled creatures", fallback["recommendations"][0]["reason"])
            again = await server.what_should_i_do_next(**role)
            self.assertEqual(again["recommendations"][0], target)
            for uid, stamp in [("42", day), ("77", day + timedelta(days=5))]:
                result = server.set_collection_state(uid, "garden", key, "wanted", stamp)
                self.assertEqual(result["status"], "missing_or_newer")
            self.assertEqual(server.list_collection_entries("77", "garden")["entries"], [])
            koi, = server.list_collection_entries(**role, state="discovered")["entries"]
            self.assertEqual((koi["name"], koi["category"], koi["note"]), ("Koi", "creatures", "Find Koi"))
            server.set_collection_state(**role, entry_id=key, state="wanted", observed_at=day + timedelta(days=5))
            revised = await server.what_should_i_do_next(**role, collection_focus="least_complete")
            self.assertEqual(revised["recommendations"][0]["note"], "Find Koi")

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
            self.assertEqual(page["role"], {"uid": "42", "server": "one"})
            self.assertEqual((page["category"], page["state"], page["offset"]), ("furniture", None, 0))
            self.assertEqual(page["entries"][0]["entry_id"], "local.chair")
            last = server.list_collection_entries("42", "one", "discovered", "furniture", 1, page["next_offset"])
            self.assertEqual(last["entries"][0]["note"], "Made one")
            self.assertIsNone(last["next_offset"])
            receipt = server.forget_collection_entry("42", "one", "local.lantern")
            self.assertTrue(receipt["removed"])
            self.assertFalse(server.forget_collection_entry("42", "one", "local.lantern")["removed"])
            self.assertEqual(server.list_collection_entries("42", "two")["entries"][0]["name"], "Other lantern")
            undo = (*args[:3], receipt["undo_id"])
            self.assertEqual(server.undo_collection_forget("42", "two", *undo[2:])["status"], "not_undoable")
            self.assertEqual(server.undo_collection_forget(*undo)["status"], "restored")
            self.assertEqual(server.list_collection_entries("42", "one", "discovered", "furniture", 1,
                                                             page["next_offset"]), last)
            receipt = server.forget_collection_entry(*args[:3])
            server.record_collection_entry(*args, "wanted", note="New clue")
            self.assertEqual(server.undo_collection_forget(*args[:3], receipt["undo_id"])["status"], "not_undoable")
            self.assertEqual(server.list_collection_entries("42", "one", "wanted")["entries"][0]["note"], "New clue")

    def test_full_export_keeps_collection_and_reading_ingest_never_copies_it(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            local = root / "player"
            with patch.dict("os.environ", {"PETIT_STATE_DIR": str(local)}):
                server.record_collection_entry("1", "sky", "local.star", "Star", "wanted", note="Private note")
            full = root / "full.json"
            reads = root / "readings.json"
            expected = export_player(local, full)
            self.assertEqual(json.loads(full.read_text())["format"], "petit-player-v21")
            self.assertEqual(restore_player(full, root / "restored"), expected)
            with patch.dict("os.environ", {"PETIT_STATE_DIR": str(root / "restored")}):
                self.assertEqual(server.list_collection_entries("1", "sky")["entries"][0]["note"], "Private note")
            export_player(local, reads, readings_only=True)
            self.assertNotIn("Private note", reads.read_text())
            ingest_readings(full, root / "receiver")
            with patch.dict("os.environ", {"PETIT_STATE_DIR": str(root / "receiver")}):
                self.assertEqual(server.list_collection_entries("1", "sky")["entries"], [])
