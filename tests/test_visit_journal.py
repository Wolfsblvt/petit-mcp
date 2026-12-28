import json
from datetime import UTC, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.journal import Journal
from petit_mcp.transfer import export_player, ingest_readings, restore_player


class NeighborJournal(unittest.TestCase):
    def test_round_uses_reported_visits_and_selected_planet(self):
        role = {"uid": "1", "server": "test"}
        first = datetime.fromisoformat("2026-03-01T10:00:00+00:00")
        recent = datetime.fromisoformat("2026-03-02T10:00:00+00:00")
        with TemporaryDirectory() as temp, patch("petit_mcp.server.private_dir", return_value=Path(temp)):
            card = {"role": role, "source": "card", "observed_at": first.isoformat(), "facts": {
                "neighbors": {"entries": [{"npc_name": "Aster"}, {"name": "Vale"}, {"name": "Rue"}]}}}
            book = Journal(Path(temp) / "companion.sqlite3")
            book.remember(card)
            for name, when in (("Aster", recent), ("Vale", first), ("ASTER", recent)):
                server.record_neighbor_visit(**role, name=name, visited_at=when, gift="Apple")
            server.record_neighbor_visit("1", "other", "Rue", recent)
            server.record_neighbor_visit(**role, name="Aster", visited_at=first, note="Older note")
            plan = server.plan_neighbor_round(**role, since=recent)
            self.assertEqual([r["name"] for r in plan["suggestions"]], ["Rue", "Vale"])
            self.assertEqual(plan["already_visited_since"][0]["last_reported_visit"]["gift"], "Apple")
            self.assertIsNone(plan["suggestions"][0]["last_reported_visit"])
            self.assertEqual(plan["roster_observed_at"], first.isoformat())
            self.assertEqual(server.plan_neighbor_round(**role, candidates=[])["status"], "no_named_candidates")
            page = server.list_neighbor_visits(**role, name="Aster", limit=1)
            self.assertEqual(page["next_offset"], 1)
            self.assertEqual(server.list_neighbor_visits(**role, name="aster", offset=1)["visits"][0]["note"], "Older note")
            self.assertTrue(server.forget_neighbor_visit(**role, name="aSter", visited_at=recent)["removed"])
            self.assertFalse(server.forget_neighbor_visit(**role, name="aSter", visited_at=recent)["removed"])
            card.update(observed_at=recent.isoformat(), facts={"neighbors": {"entries": []}})
            book.remember(card)
            self.assertEqual(server.plan_neighbor_round(**role)["suggestions"], [])

    def test_a_gift_given_just_now_needs_no_exact_time(self):
        role = {"uid": "1", "server": "test"}
        with TemporaryDirectory() as temp, patch("petit_mcp.server.private_dir", return_value=Path(temp)):
            before = datetime.now(UTC)
            server.record_neighbor_visit(**role, name="Vale", gift="Apple")
            visit, = server.list_neighbor_visits(**role)["visits"]
            self.assertTrue(before <= datetime.fromisoformat(visit["visited_at"]) <= datetime.now(UTC))
            with self.assertRaisesRegex(ValueError, "gifted_on"):
                server.record_neighbor_visit(**role, name="Vale", gift="Apple", gift_source="screenshot")

    def test_full_restore_preserves_private_gifts_and_readings_import_omits_them(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            source, restored, receiver = (root / n for n in ("source", "restored", "receiver"))
            full, readings = root / "player.json", root / "readings.json"
            with patch("petit_mcp.server.private_dir", return_value=source):
                server.record_neighbor_visit("1", "test", "Vale", datetime.fromisoformat("2026-03-01T10:00:00Z"),
                                             "Private gift", "Private visit note")
            summary = export_player(source, full)
            self.assertEqual(restore_player(full, restored), summary)
            with patch("petit_mcp.server.private_dir", return_value=restored):
                self.assertEqual(server.plan_neighbor_round("1", "test")["suggestions"][0]["last_reported_visit"]["note"],
                                 "Private visit note")
            export_player(source, readings, readings_only=True)
            self.assertNotIn("neighbor_visits", json.loads(readings.read_text()))
            self.assertNotIn("Private gift", readings.read_text())
            ingest_readings(full, receiver)
            with patch("petit_mcp.server.private_dir", return_value=receiver):
                self.assertEqual(server.list_neighbor_visits("1", "test")["visits"], [])
