"""Recipe-book observations survive restarts and preserve dated player evidence."""

from datetime import UTC, datetime, timedelta
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import recipe_book, server
from petit_mcp.journal import Journal
from petit_mcp.recipe_book import RecipeBookEntry
from petit_mcp.transfer import export_player, ingest_readings, restore_player


ROLE = {"uid": "42", "server": "test"}
ENTRY = {**ROLE, "recipe_id": "recipe.1", "name": "Sample Pie", "mark": "learned",
         "observed_at": "2026-03-02T10:00:00+02:00"}


class RecipeBookJournal(unittest.IsolatedAsyncioTestCase):
    def test_future_recipe_observation_preserves_independent_earlier_evidence(self):
        now = datetime.now(UTC)
        later = now + timedelta(seconds=90)
        rows = [
            {**ENTRY, "source": "collection", "mark": "discovered"},
            {**ENTRY, "source": "recipe_book", "mark": "locked", "observed_at": later},
            {**ENTRY, "source": "collection", "recipe_id": "recipe.2", "mark": "discovered", "observed_at": later},
        ]
        with patch.object(recipe_book, "datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = now
            before = recipe_book.planning_evidence(rows)
            planner_time.now.return_value = later
            after = recipe_book.planning_evidence(rows)
        self.assertEqual(before["recipe.1"]["state"], "discovered")
        self.assertEqual(before["recipe.2"]["state"], "pending")
        self.assertEqual(after["recipe.1"]["state"], "locked")
        self.assertEqual(after["recipe.2"]["state"], "discovered")

    def test_future_recipe_book_batch_cannot_lock_out_a_current_observation(self):
        now = datetime.now(UTC)
        learned = RecipeBookEntry.model_validate({**ENTRY, "observed_at": now.isoformat()})
        future_lock = RecipeBookEntry.model_validate({**ENTRY, "mark": "locked",
            "observed_at": (now + timedelta(days=365)).isoformat()})
        other = RecipeBookEntry.model_validate({**ENTRY, "recipe_id": "recipe.2"})
        with TemporaryDirectory() as temp:
            book = Journal(Path(temp) / "companion.sqlite3")
            with self.assertRaisesRegex(ValueError, "two minutes in the future"):
                book.record_recipe_book([other, future_lock])
            self.assertEqual(book.list_recipe_book(**ROLE)["entries"], [])
            self.assertEqual(book.record_recipe_book([learned])["entries"][0]["status"], "recorded")
            self.assertEqual(book.list_recipe_book(**ROLE)["entries"][0]["mark"], "learned")
            near = learned.model_copy(update={"observed_at": now + timedelta(minutes=1)})
            self.assertEqual(book.record_recipe_book([near])["entries"][0]["status"], "recorded")

    async def test_a_recipe_learned_just_now_needs_no_time(self):
        told = {key: value for key, value in ENTRY.items() if key != "observed_at"}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            before = datetime.now(UTC)
            await server.mcp.call_tool("record_recipe_book", {"entries": [told]})
            _, saved = await server.mcp.call_tool("list_recipe_book", ROLE)
            self.assertGreaterEqual(datetime.fromisoformat(saved["entries"][0]["observed_at"]), before)
        with self.assertRaises(ValueError):
            RecipeBookEntry.model_validate(told)

    async def test_recipes_are_current_per_planet_and_corrections_are_explicit(self):
        async def call(name, arguments):
            _, result = await server.mcp.call_tool(name, arguments)
            return result

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            async def record(entry, **kwargs):
                result = await call("record_recipe_book", {"entries": [entry], **kwargs})
                return result["entries"][0]["status"]

            self.assertEqual(await record(ENTRY), "recorded")
            self.assertEqual(await record({**ENTRY, "mark": "locked", "observed_at": "2026-03-01T08:00:00Z"}),
                             "newer_entry_preserved")
            conflict = {**ENTRY, "mark": "locked", "observed_at": "2026-03-02T08:00:00Z"}
            self.assertEqual(await record(conflict), "confirmation_required")
            self.assertEqual(len((await call("list_recipe_book", {**ROLE, "mark": "learned"}))["entries"]), 1)
            self.assertEqual(await record(conflict, confirm_conflicts=True), "recorded")
            self.assertEqual(await record({**ENTRY, "server": "other"}), "recorded")
            self.assertEqual((await call("list_recipe_book", {**ROLE, "mark": "learned"}))["entries"], [])
            self.assertEqual(len((await call("list_recipe_book", {**ROLE, "mark": "locked"}))["entries"]), 1)
            await call("record_collection_entry", {**ROLE, "entry_id": "recipe.1", "state": "discovered",
                       "name": "Sample Pie", "note": "Remember this", "observed_at": "2026-03-03T08:00:00Z"})
            restarted = Journal(Path(state) / "companion.sqlite3")
            self.assertEqual(restarted.planning_roles(), [{**ROLE, "server": "other"}, ROLE])
            evidence = restarted.recipe_planning_evidence(**ROLE)["recipe.1"]
            self.assertEqual(evidence["state"], "discovered")
            self.assertEqual(evidence["recipe_book"]["mark"], "locked")
            self.assertEqual(await record({**ENTRY, "mark": "locked", "observed_at": "2026-03-03T08:00:00Z"}), "recorded")
            self.assertEqual(restarted.recipe_planning_evidence(**ROLE)["recipe.1"]["state"], "conflicting")
            self.assertTrue((await call("forget_recipe_book_entry", {**ROLE, "recipe_id": "recipe.1"}))["removed"])
            self.assertEqual((await call("list_recipe_book", ROLE))["entries"], [])
            saved = (await call("list_collection_entries", ROLE))["entries"]
            self.assertEqual(saved[0]["note"], "Remember this")
            self.assertEqual(len((await call("list_recipe_book", {**ROLE, "server": "other"}))["entries"]), 1)

    def test_full_transfer_has_all_v19_fields_and_never_ingests_book_as_readings(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / "source"
            book = Journal(source / "companion.sqlite3")
            book.record_recipe_book([RecipeBookEntry.model_validate(ENTRY)])
            full, readings = root / "full.json", root / "readings.json"
            receipt = export_player(source, full)
            packet = json.loads(full.read_text(encoding="utf-8"))
            self.assertEqual(packet["format"], "petit-player-v21")
            self.assertEqual(set(packet), {"format", "exported_at", "goals", "crop_watches", "ingredient_counts",
                "observations", "markets", "home_price_history", "home_stock_history", "collection_entries",
                "play_preferences", "neighbor_visits", "journal_pages", "saved_task_boards", "recipe_book_entries", "museum_donations"})
            self.assertEqual(packet["recipe_book_entries"], book.list_recipe_book(**ROLE)["entries"])
            self.assertEqual(restore_player(full, root / "restored"), receipt)
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_recipe_book(**ROLE), book.list_recipe_book(**ROLE))
            export_player(source, readings, readings_only=True)
            self.assertNotIn("recipe_book_entries", json.loads(readings.read_text(encoding="utf-8")))
            ingest_readings(full, root / "receiver")
            self.assertEqual(Journal(root / "receiver" / "companion.sqlite3").list_recipe_book(**ROLE)["entries"], [])

            packet["format"] = "petit-player-v19"
            del packet["recipe_book_entries"]
            del packet["museum_donations"]
            legacy = root / "legacy.json"
            legacy.write_text(json.dumps(packet), encoding="utf-8")
            restore_player(legacy, root / "legacy")
            self.assertEqual(Journal(root / "legacy" / "companion.sqlite3").list_recipe_book(**ROLE)["entries"], [])

            future = (datetime.now(UTC) + timedelta(days=365)).isoformat()
            packet.update(format="petit-player-v20", recipe_book_entries=[{**ENTRY, "observed_at": future}])
            full.write_text(json.dumps(packet), encoding="utf-8")
            restore_player(full, root / "future-packet")
            preserved = Journal(root / "future-packet" / "companion.sqlite3").list_recipe_book(**ROLE)["entries"]
            self.assertEqual(datetime.fromisoformat(preserved[0]["observed_at"]), datetime.fromisoformat(future))

            packet.update(format="petit-player-v20", recipe_book_entries=[{**ENTRY, "observed_at": "2026-03-02T10:00:00"}])
            full.write_text(json.dumps(packet), encoding="utf-8")
            with self.assertRaises(ValueError):
                restore_player(full, root / "invalid")
            self.assertFalse((root / "invalid").exists())
