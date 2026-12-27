"""A planet is known as soon as the player has told us something about it."""
from datetime import UTC, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import saved_tasks, server
from petit_mcp.daily_tasks import Checklist
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal
from petit_mcp.planning import known_planets

NOW = datetime(2026, 3, 1, 10, tzinfo=UTC)


class KnownPlanets(unittest.IsolatedAsyncioTestCase):
    async def planets(self):
        reply = await server.list_planets()
        return reply["status"], [(row["uid"], row["server"], row.get("source")) for row in reply["roles"]]

    async def test_a_bag_a_checklist_or_a_journal_page_is_enough_to_find_the_planet(self):
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            self.assertEqual(await self.planets(), ("not_connected", []))
            book = Journal(Path(state) / "companion.sqlite3")
            book.record_bag_counts(uid="1", server="garden", counts={"forage.1": 2}, observed_at=NOW)
            saved_tasks.save(book, PlanetRole(uid="2", server="garden"), Checklist(
                observed_at=NOW, tasks=[{"board": "footprints", "title": "Sample", "set_number": 1, "done": False}]), None)
            page, pond = uuid4(), PlanetRole(uid="3", server="garden")
            saved = server.remember_journal_page(page, player_text="Tea by the pond", planet=pond)
            server.remember_journal_page(uuid4(), player_text="No planet")
            status, rows = await self.planets()
            self.assertEqual((status, rows), ("player_records", [(uid, "garden", "player_records") for uid in "123"]))

            server.keep_journal_page_private(page, datetime.fromisoformat(saved["recorded_at"]), "single_player_journal", pond)
            self.assertEqual([uid for uid, *_ in (await self.planets())[1]], ["1", "2"])

    def test_a_reading_keeps_its_date_beside_saved_records(self):
        reading = {"uid": "1", "server": "garden", "last_seen": NOW.isoformat()}
        saved = [{"uid": "1", "server": "garden"}, {"uid": "1", "server": "meadow"}]
        self.assertEqual(known_planets([reading], saved), [
            reading, {"uid": "1", "server": "meadow", "last_seen": None, "source": "player_records"}])
