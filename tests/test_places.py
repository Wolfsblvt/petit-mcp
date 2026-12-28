"""Revisiting a named corner of the planet, using synthetic journals only."""

import json
from datetime import UTC, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import pages, server
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal

PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="


class RememberedPlaces(unittest.TestCase):
    def setUp(self):
        self.state = TemporaryDirectory()
        self.addCleanup(self.state.cleanup)
        environment = patch.dict("os.environ", {"PETIT_STATE_DIR": self.state.name})
        environment.start()
        self.addCleanup(environment.stop)
        self.book = Journal(Path(self.state.name) / "companion.sqlite3")
        self.planet = PlanetRole(uid="100", server="fixture")

    def keep(self, title, words, month, *, place="River bench", image=PNG, planet=True):
        return pages.save(self.book, self.planet if planet else None, uuid4(), title, words, "",
                          datetime(2026, month, 1, 18, tzinfo=UTC), image, place=place)["entry_id"]

    def test_a_place_tells_its_story_in_order_and_pairs_its_first_and_latest_picture(self):
        autumn = self.keep("Red trees", "Leaves everywhere.", 10, place="river BENCH")
        spring = self.keep("First sunset", "I moved the bench for the view.", 3)
        self.keep("A thought", "Maybe lanterns?", 6, image=None)
        found = server.revisit_journal_place("river bench", self.planet)
        self.assertEqual([page["title"] for page in found["memories"]], ["First sunset", "A thought", "Red trees"])
        self.assertEqual((found["pages"], found["pictures"]), (3, 2))
        self.assertEqual((found["then_and_now"]["then"]["entry_id"], found["then_and_now"]["now"]["entry_id"]), (spring, autumn))
        self.assertEqual(found["latest"]["date_is"], "when it happened")

    def test_private_pages_and_other_journals_never_show_through(self):
        self.keep("First sunset", "I moved the bench.", 3)
        hidden = self.keep("Secret", "Only mine.", 4, place="Hidden hollow")
        with self.book.open() as db:
            db.execute("UPDATE journal_pages SET recall=0 WHERE id=?", (hidden,))
        self.keep("Elsewhere", "Another book.", 5, place="Personal nook", planet=False)
        listed = server.revisit_journal_place(planet=self.planet)
        self.assertEqual([row["place"] for row in listed["places"]], ["River bench"])
        missing = server.revisit_journal_place("Hidden hollow", self.planet)
        self.assertEqual(missing["status"], "place_not_found")
        self.assertNotIn("Only mine", json.dumps(missing))
        self.assertEqual(server.revisit_journal_place()["places"][0]["place"], "Personal nook")

    def test_a_correction_replaces_the_first_words_and_an_open_idea_is_listed(self):
        page = self.keep("First sunset", "I moved the bench for the view.", 3)
        pages.correct(self.book, self.planet, page, "It was the shade, not the view.")
        server.save_goal(id="lanterns", title="Lanterns at the river bench")
        server.save_goal(id="roof", title="Fix the roof")
        found = server.revisit_journal_place("bench", self.planet)
        self.assertEqual(found["place"], "River bench")
        self.assertEqual(found["memories"][0]["player_words"], "It was the shade, not the view.")
        self.assertNotIn("for the view", json.dumps(found))
        self.assertNotIn("then_and_now", found)
        self.assertEqual([goal["goal_id"] for goal in found["open_goals_here"]], ["lanterns"])

    def test_a_vague_name_asks_which_place(self):
        self.keep("One", "a", 3, place="North bridge")
        self.keep("Two", "b", 4, place="South bridge")
        self.assertEqual(server.revisit_journal_place("bridge", self.planet)["status"], "choose_place")
        self.assertEqual(server.revisit_journal_place()["status"], "no_named_places")


if __name__ == "__main__":
    unittest.main()
