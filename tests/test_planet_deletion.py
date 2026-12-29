"""Delete this planet through the private MCP tools against an isolated journal."""

from datetime import UTC, datetime
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import book, pages, planet_deletion, server
from petit_mcp.gathering import SavedSetup
from petit_mcp.goal_edits import GoalPage
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal

PLANET = PlanetRole(uid="42", server="garden")
OTHER = PlanetRole(uid="42", server="forest")
AT = datetime(2026, 12, 1, tzinfo=UTC).isoformat()
PICTURE = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="


class PrivatePlanetDeletion(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.enterContext(patch.object(server.account, "connected_client", return_value=None))
        self.book = Journal(Path(state) / "companion.sqlite3")

    async def call(self, tool, args):
        _, result = await server.mcp.call_tool(tool, args)
        return result

    def seed(self):
        for planet in (PLANET, OTHER):
            role = planet.model_dump()
            self.book.tell_planet(**role, name=planet.server)
            self.book.remember({"role": role, "observed_at": AT, "source": "HoYoLAB Planet Card", "facts": {}})
        entry = uuid4()
        pages.save(self.book, PLANET, entry, "Bench", "I moved it for the sunset.", "", None, PICTURE)
        pages.save(self.book, PLANET, uuid4(), "Solo page", "Only for me.", "", None, None, recall=False)
        pages.save(self.book, OTHER, entry, "Other bench", "Across the forest.", "", None, PICTURE)
        pages.save(self.book, None, entry, "Personal", "My favorite view.", "", None, None)
        setup = SavedSetup(planet=PLANET, requirements=[{"name": "Wheat", "quantity": 3}])
        link = GoalPage(scope=pages.scope(PLANET), entry_id=entry)
        self.book.save_goal("garden", "Garden goal", 3, 10, False, note="Grow wheat", setup=setup, journal_page=link)
        self.book.save_goal("undo", "Old garden goal", 3, 10, False, setup=setup, journal_page=link)
        self.book.save_goal("personal", "General goal", 3, 10, False, journal_page=link)
        undo = self.book.delete_goal("undo")
        with self.book.open() as db:
            for role in (PLANET, OTHER):
                db.execute("INSERT INTO ingredient_counts VALUES (?,?,?,?,?)", (role.uid, role.server, "forage.1", 3, AT))
                db.execute("INSERT INTO screenshot_stacks VALUES (?,?,?)", (role.uid, role.server, "forage.1"))
                db.execute("INSERT INTO recipe_book_entries VALUES (?,?,?,?,?,?)",
                           (role.uid, role.server, "recipe.1", "Tart", "learned", AT))
                db.execute("INSERT INTO cooking_reports VALUES (?,?,?,?)",
                           (role.uid, role.server, "chef", "{}"))
                db.execute("INSERT INTO saved_task_boards VALUES (?,?)", (pages.scope(role), "{}"))
            db.execute("INSERT INTO saved_task_boards VALUES ('personal','{}')")
            db.execute("INSERT INTO play_preferences VALUES ('usual_minutes','20')")
            db.execute("INSERT INTO deleted_collection_entries VALUES ('42','garden','fish.1','receipt','{}')")
            db.execute("INSERT INTO bag_changes VALUES ('42','garden','receipt','fingerprint','applied',?,'{}','{}')", (AT,))
            db.execute("INSERT INTO neighbor_gift_days VALUES ('42','garden','vale','2026-12-01','UTC',"
                       "'Vale','Wheat','player_report','')")
        return entry, undo

    async def test_preview_confirmation_deletes_records_and_undo_but_keeps_pages(self):
        entry, undo = self.seed()
        role = PLANET.model_dump()
        review = await self.call("preview_forget_planet", role)
        self.assertEqual(review["planet"], {**role, "name": "garden"})
        self.assertEqual(review["will_delete"]["Goals for this planet"], 1)
        self.assertEqual(review["will_delete"]["Goal undo copies"], 1)
        self.assertEqual(review["will_delete"]["Saved task boards"], 1)
        self.assertEqual(review["stays"]["Journal pages kept just for you"], 1)
        self.assertEqual(review["stays"]["Original pictures on journal pages"], 1)
        self.assertEqual(review["stays"]["General play preferences"], 1)
        args = {**role, "reviewed_revision": review["reviewed_revision"], "confirmed": False}
        self.assertEqual((await self.call("forget_planet", args))["status"], "confirmation_required")
        args["confirmed"] = True
        self.assertEqual((await self.call("forget_planet", {**args, **OTHER.model_dump()}))["status"], "planet_data_changed")
        self.assertEqual((await self.call("forget_planet", {**args, "delete_pages": True}))["status"], "planet_data_changed")
        with self.book.open() as db:
            db.execute("UPDATE ingredient_counts SET quantity=7 WHERE uid=? AND server=?", (PLANET.uid, PLANET.server))
            db.execute("INSERT INTO screenshot_stacks VALUES (?,?,?)", (PLANET.uid, PLANET.server, "forage.1"))
        self.assertEqual((await self.call("forget_planet", args))["status"], "planet_data_changed")
        review = await self.call("preview_forget_planet", role)
        args["reviewed_revision"] = review["reviewed_revision"]
        result = await self.call("forget_planet", args)
        self.assertEqual(result["deleted"], review["will_delete"])
        self.assertIn("through the journal pages", result["message"])
        listed = await server.list_planets()
        self.assertEqual(next(row for row in listed["roles"] if row["server"] == PLANET.server)["source"], "player_records")
        self.assertEqual(self.book.undo_goal_deletion("undo", undo["undo_id"])["status"], "not_undoable")
        with self.book.open() as db:
            self.assertEqual(db.execute("SELECT id FROM goals").fetchone()["id"], "personal")
            self.assertEqual(db.execute("SELECT count(*) FROM goal_notes").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT count(*) FROM deleted_goal_pages").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT count(*) FROM deleted_collection_entries").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT count(*) FROM bag_changes").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT server FROM ingredient_counts").fetchone()["server"], OTHER.server)
            self.assertEqual(db.execute("SELECT server FROM recipe_book_entries").fetchone()["server"], OTHER.server)
            self.assertEqual(db.execute("SELECT server FROM cooking_reports").fetchone()["server"], OTHER.server)
            self.assertEqual(db.execute("SELECT count(*) FROM saved_task_boards").fetchone()[0], 2)
            self.assertEqual(db.execute("SELECT count(*) FROM neighbor_gift_days").fetchone()[0], 0)
            self.assertIsNotNone(db.execute("SELECT image FROM journal_pages WHERE scope=? AND id=?",
                                            (pages.scope(PLANET), str(entry))).fetchone()["image"])
        self.assertEqual((await self.call("forget_planet", args))["status"], "planet_data_changed")

    async def test_optional_pages_and_pictures_are_deleted_only_after_an_atomic_commit(self):
        entry, _ = self.seed()
        private_id = next(row["entry_id"] for row in pages.book_rows(self.book, PLANET, include_private=True)
                          if not row["recall"])
        undone_id = uuid4()
        saved = pages.save(self.book, PLANET, undone_id, "Tea", "A cup by the river.", "", None, None)
        undo = await self.call("undo_journal_save", {
            "planet": PLANET.model_dump(), "entry_id": str(undone_id), "undo_id": saved["undo_id"],
            "expected_saved_at": saved["recorded_at"],
        })
        self.assertEqual(undo["status"], "removed")
        shelf = self.enterContext(patch.object(server, "books", book.Shelf()))
        shelf.public_base = "https://planet.example.test/mcp/books/"
        self.enterContext(patch.object(server, "book_folder", self.book.path.parent / "books"))
        combined = await server.make_journal_book("All journals", all_journals=True)
        postcard = await server.make_journal_postcard([entry], "Greetings", planet=PLANET)
        elsewhere = await server.make_journal_book("Other planet", planet=OTHER)
        handle = combined.meta["book_id"]
        ticket = shelf.link("local", handle)["url"].rsplit("/", 1)[1]
        saved_file = Path(combined.structuredContent["saved_to"])
        saved_bytes = saved_file.read_bytes()
        with self.book.open() as db:
            db.execute("""INSERT INTO journal_page_pictures
                SELECT scope,id,2,image,image_format,image_sha256 FROM journal_pages WHERE scope=? AND id=?""",
                (pages.scope(PLANET), str(entry)))
        args = {**PLANET.model_dump(), "delete_pages": True}
        review = await self.call("preview_forget_planet", args)
        self.assertEqual(review["will_delete"]["Additional journal pictures"], 1)
        self.assertEqual(review["will_delete"]["Journal pages kept just for you"], 1)
        self.assertEqual(review["will_delete"]["Goal links to journal pages"], 3)
        self.assertEqual(review["stays"]["Page take-back markers"], 2)
        self.assertNotIn("Page take-back markers", review["will_delete"])
        self.assertIn("no words or pictures", review["page_marker_note"])
        self.assertIn("already saved", review["other_copies"])
        with self.book.open() as db:
            db.execute("""CREATE TRIGGER refuse_planet_delete BEFORE DELETE ON journal_pages
                BEGIN SELECT RAISE(ABORT, 'fixture failure'); END""")
        with self.assertRaisesRegex(sqlite3.IntegrityError, "fixture failure"):
            self.book.delete_saved_planet(PLANET, True, review["reviewed_revision"])
        self.assertEqual(await self.call("preview_forget_planet", args), review)
        self.assertEqual(book.download_response(shelf, ticket, head=True).status_code, 200)
        self.assertEqual(shelf.file("local", postcard.meta["book_id"])["status"], "ready")
        with self.book.open() as db:
            self.assertEqual(pages.export_taken_back(db), [{"scope": pages.scope(PLANET), "id": str(undone_id)}])
            db.execute("DROP TRIGGER refuse_planet_delete")
        result = await self.call("forget_planet", {**args, "confirmed": True, "reviewed_revision": review["reviewed_revision"]})
        self.assertEqual(result["deleted"], review["will_delete"])
        self.assertEqual(result["stays"]["Page take-back markers"], 2)
        for made in (combined, postcard):
            with self.assertRaises(book.BookProblem):
                shelf.file("local", made.meta["book_id"])
        self.assertEqual(book.download_response(shelf, ticket).status_code, 404)
        self.assertEqual(shelf.file("local", elsewhere.meta["book_id"])["status"], "ready")
        self.assertEqual(saved_file.read_bytes(), saved_bytes)
        for entry_id in (str(undone_id), private_id):
            retry = await self.call("remember_journal_page", {
                "planet": PLANET.model_dump(), "entry_id": entry_id, "player_text": "An earlier save."
            })
            self.assertEqual(retry["status"], "taken_back")
        listed = await server.list_planets()
        self.assertEqual([row["server"] for row in listed["roles"]], [OTHER.server])
        with self.book.open() as db:
            self.assertEqual({row["scope"] for row in db.execute("SELECT scope FROM journal_pages")},
                             {"personal", pages.scope(OTHER)})
            self.assertEqual(db.execute("SELECT count(*) FROM journal_page_pictures").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT count(*) FROM goal_pages").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT id FROM goals").fetchone()["id"], "personal")
        self.book.remember({"role": PLANET.model_dump(), "observed_at": AT, "facts": {}})
        self.assertEqual(len((await server.list_planets())["roles"]), 2)

    def test_every_private_journal_table_has_a_deletion_or_retention_rule(self):
        with self.book.open() as db:
            tables = {row["name"] for row in db.execute("SELECT name FROM sqlite_schema WHERE type='table'")}
        rules = planet_deletion.selections(PLANET, True) + planet_deletion.retained_selections()
        self.assertEqual(tables, {rule.table for rule in rules})
