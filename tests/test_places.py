"""Revisiting a named corner of the planet, using synthetic journals only."""

import json
from datetime import UTC, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import pages, places, server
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

    def keep_idea(self, title, words, *, place="River bench", recall=True):
        return pages.save(self.book, self.planet, uuid4(), title, words, "", None, None,
                          recall=recall, place=place, page_kind="idea")["entry_id"]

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

    def test_places_are_sorted_by_instant_across_time_zones(self):
        pages.save(self.book, self.planet, uuid4(), "Early light", "I moved a pot.", "",
                   datetime.fromisoformat("2026-01-02T00:00:00+14:00"), None, place="East bank")
        pages.save(self.book, self.planet, uuid4(), "Late walk", "The path was quiet.", "",
                   datetime.fromisoformat("2026-01-01T23:00:00-05:00"), None, place="West bank")
        with patch.object(pages, "datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromisoformat("2026-01-01T18:00:00+00:00")
            self.keep_idea("Sketch", "Try lanterns.", place="Old bridge")

        listed = server.revisit_journal_place(planet=self.planet)

        self.assertEqual([row["place"] for row in listed["places"]], ["West bank", "Old bridge", "East bank"])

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

    def test_place_recall_keeps_saved_ideas_separate_from_memory_timeline(self):
        memory = self.keep("First sunset", "I moved the bench for the view.", 3)
        idea = self.keep_idea("Winter lanterns", "Try a lantern path beside the river.")
        private_idea = self.keep_idea("Secret surprise", "Keep this to myself.", place="River bench", recall=False)

        found = server.revisit_journal_place("River bench", self.planet)

        self.assertEqual(found["status"], "remembered")
        self.assertEqual(found["pages"], 1)
        self.assertEqual([page["entry_id"] for page in found["memories"]], [memory])
        self.assertEqual([saved["entry_id"] for saved in found["ideas"]], [idea])
        self.assertEqual(found["ideas"][0]["player_words"], "Try a lantern path beside the river.")
        self.assertNotIn(private_idea, json.dumps(found))

    def test_a_recallable_idea_can_be_the_only_saved_content_at_a_place(self):
        idea = self.keep_idea("Winter lanterns", "Try a lantern path beside the river.", place="Old bridge")

        found = server.revisit_journal_place("Old bridge", self.planet)
        listed = server.revisit_journal_place(planet=self.planet)

        self.assertEqual(found["status"], "ideas")
        self.assertNotIn("pages", found)
        self.assertNotIn("memories", found)
        self.assertEqual([saved["entry_id"] for saved in found["ideas"]], [idea])
        bridge, = [item for item in listed["places"] if item["place"] == "Old bridge"]
        self.assertNotIn("pages", bridge)
        self.assertEqual(bridge["ideas"][0]["title"], "Winter lanterns")

    def test_an_open_goal_can_name_a_place_before_any_memory_exists(self):
        goal = {"id": "lanterns", "title": "Try lanterns at Old bridge", "done": False}

        found = places.revisit([], [goal], "Old bridge", planet=self.planet, journal_scope="fixture")

        self.assertEqual(found["status"], "ideas")
        self.assertNotIn("memories", found)
        self.assertEqual(found["open_goals_here"], [{"goal_id": "lanterns", "title": goal["title"]}])

    def test_long_idea_lists_keep_the_existing_page_limit_and_offset(self):
        idea_ids = []
        for index in range(places.PAGES_SHOWN + 1):
            idea_ids.append(self.keep_idea(f"Idea {index}", "A saved plan.", place="Old bridge"))

        listed = server.revisit_journal_place(planet=self.planet)
        first = server.revisit_journal_place("Old bridge", self.planet)
        second = server.revisit_journal_place("Old bridge", self.planet, offset=places.PAGES_SHOWN)

        bridge, = [item for item in listed["places"] if item["place"] == "Old bridge"]
        self.assertEqual(len(bridge["ideas"]), places.PAGES_SHOWN)
        self.assertTrue(bridge["ideas_have_more"])
        self.assertEqual(len(first["ideas"]), places.PAGES_SHOWN)
        self.assertTrue(first["ideas_have_more"])
        self.assertEqual([idea["entry_id"] for idea in second["ideas"]], [idea_ids[-1]])
        self.assertFalse(second["has_more"])


if __name__ == "__main__":
    unittest.main()
