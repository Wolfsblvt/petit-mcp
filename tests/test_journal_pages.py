"""Reopen a saved picture in a new assistant process, using synthetic data only."""

import base64
import asyncio
from contextlib import redirect_stdout
from datetime import UTC, datetime
from hashlib import sha256
from io import BytesIO, StringIO
import json
import sqlite3
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import UUID, uuid4

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from PIL import Image

from petit_mcp import book as journal_book, daily_tasks, pages, saved_tasks, transfer
from petit_mcp.gathering import SavedSetup
from petit_mcp.journal import Journal
from petit_mcp.ingredients import PlanetRole


PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
GREEN_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQz0gEAAGSAOmbvPJvAAAAAElFTkSuQmCC"


class JournalPages(unittest.IsolatedAsyncioTestCase):
    def test_a_long_old_page_is_called_an_excerpt(self):
        row = {"entry_id": str(uuid4()), "title": "Rain", "recorded_at": "2026-12-20T10:00:00+00:00"}
        short = pages.opened_page([{**row, "player_text": "Rain all day"}], "personal", "single_player_journal", None)
        self.assertNotIn("text_preview", short.structuredContent)
        self.assertNotIn("only the beginning", short.structuredContent["message"])
        long = pages.opened_page([{**row, "player_text": "Rain all day. " * 4000}], "personal", "single_player_journal", None)
        self.assertTrue(long.structuredContent["text_preview"])
        self.assertTrue(long.structuredContent["player_text"].endswith("…"))
        self.assertIn("only the beginning", long.structuredContent["message"])

    async def test_remove_picture_keeps_the_same_page_links_and_only_the_other_originals(self):
        red = BytesIO()
        Image.new("RGB", (1, 1), "red").save(red, format="PNG")
        third = base64.b64encode(red.getvalue()).decode()
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state})
            key = {"entry_id": str(uuid4()), "planet": {"uid": "42", "server": "fixture"}}
            page = {**key, "title": "River bench", "place": "River", "happened_at": "2026-03-01T10:00:00Z",
                    "player_text": "The bench faces west.", "agent_note": "Try lanterns.",
                    "pictures_base64": [PNG, GREEN_PNG, third]}
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()

                async def call(name, **args):
                    result = await client.call_tool(name, args)
                    self.assertFalse(result.isError, result.content)
                    return result.structuredContent

                saved = await call("remember_journal_page", **page)
                await call("save_goal", id="bench", title="Move the bench",
                           journal_page={"scope": saved["scope"], "entry_id": saved["entry_id"]})
                previous = await call("search_journal_pages", **key)
                selection = {"picture_number": 1, "picture_sha256": saved["pictures"][0]["sha256"]}
                review = await call("correct_journal_page", **key, picture_edit=selection)
                self.assertEqual((review["status"], review["action"], review["title"]),
                                 ("review_required", "Remove picture", "River bench"))
                self.assertIn("cannot be undone", review["message"])
                self.assertIn("backups", review["message"])
                self.assertNotIn("waiting", review["message"])
                self.assertEqual(await call("search_journal_pages", **key), previous)
                confirmed = selection | {"confirmed": True, "reviewed_revision": review["reviewed_revision"]}
                await call("correct_journal_page", **key, player_correction="The bench faces east.")
                self.assertEqual((await call("correct_journal_page", **key, picture_edit=confirmed))["status"], "not_current")
                before, = (await call("search_journal_pages", **key))["pages"]
                review = await call("correct_journal_page", **key, picture_edit=selection)
                confirmed["reviewed_revision"] = review["reviewed_revision"]

                book = await client.call_tool("make_journal_book", {"title": "The river", "planet": key["planet"]})
                postcard = await client.call_tool("make_journal_postcard",
                                                  {"picture_pages": [key["entry_id"]], "planet": key["planet"]})
                for made in (book, postcard):
                    self.assertFalse(made.isError, made.content)
                waiting = await call("correct_journal_page", **key, picture_edit=selection)
                self.assertEqual(waiting["reviewed_revision"], confirmed["reviewed_revision"])
                self.assertIn("book “The river.html”", waiting["message"])
                self.assertIn("postcard “", waiting["message"])
                result = await call("correct_journal_page", **key, picture_edit=confirmed)
                self.assertEqual((result["status"], result["picture_count"]), ("removed", 2))
                self.assertIn("book “The river.html”", result["message"])
                self.assertIn("postcard “", result["message"])
                self.assertNotIn("download link", result["message"])
                for made in (book, postcard):
                    self.assertTrue((await client.call_tool("get_journal_book_file",
                                                            {"book_id": made.meta["book_id"]})).isError)
                self.assertIn(PNG, Path(book.structuredContent["saved_to"]).read_text())
                remaining, = (await call("search_journal_pages", **key))["pages"]
                self.assertEqual(remaining["pictures"], [pic | {"number": number}
                    for number, pic in enumerate(before["pictures"][1:], 1)])
                for field in ("entry_id", "title", "place", "recorded_at", "happened_at", "player_text", "agent_note",
                              "correction", "corrected_at"):
                    self.assertEqual(remaining[field], before[field], field)
                goals = await call("list_goals", goal_id="bench")
                self.assertIn(key["entry_id"], json.dumps(goals))
                picture = await client.call_tool("open_journal_picture", key)
                self.assertEqual(picture.content[0].data, GREEN_PNG)
                new_book = await client.call_tool("make_journal_book",
                                                  {"title": "The river after the edit", "all_journals": True})
                self.assertFalse(new_book.isError, new_book.content)
                fresh = await call("get_journal_book_file", book_id=new_book.meta["book_id"])
                self.assertIn(GREEN_PNG, fresh["text"])
                self.assertNotIn(PNG, fresh["text"])
                self.assertEqual((await call("correct_journal_page", **key, picture_edit=confirmed))["status"], "not_current")
                self.assertEqual((await call("undo_journal_save", **key, undo_id=saved["undo_id"],
                                             expected_saved_at=saved["recorded_at"]))["status"], "not_undoable")

                other = {"entry_id": str(uuid4()), "planet": key["planet"]}
                only = await call("remember_journal_page", **other, place="Orchard",
                                  player_text="The greenhouse moved here.", image_base64=PNG)
                remove = {"picture_number": 1, "picture_sha256": only["pictures"][0]["sha256"]}
                review = await call("correct_journal_page", **other, picture_edit=remove)
                await call("correct_journal_page", **other, picture_edit={
                    **remove, "confirmed": True, "reviewed_revision": review["reviewed_revision"]})
                self.assertEqual((await call("search_journal_pages", **other, pictures_only=True))["pages"], [])
                place = await call("revisit_journal_place", planet=other["planet"], place="Orchard")
                memory, = place["memories"]
                self.assertEqual(memory["player_words"], "The greenhouse moved here.")
                self.assertFalse(memory["has_picture"])
                self.assertNotIn("waiting", (await call("forget_journal_page", **other))["message"])

                edit = {"action": "add", "replacement_base64": PNG}
                added = await call("correct_journal_page", **key, picture_edit=edit)
                self.assertEqual((added["status"], added["picture_number"]), ("added", 3))
                retry = await call("correct_journal_page", **key, picture_edit=edit)
                self.assertEqual((retry["status"], retry["picture_count"]), ("already_added", 3))
                shown = await call("show_journal_page", **key, expected_saved_at=saved["recorded_at"])
                self.assertEqual(shown["pictures"][:2], remaining["pictures"])
                self.assertEqual(shown["pictures"][2]["sha256"], saved["pictures"][0]["sha256"])
                self.assertEqual(shown["player_text"], remaining["player_text"])
                self.assertIn(key["entry_id"], json.dumps(await call("list_goals", goal_id="bench")))
                scoped = await client.call_tool("make_journal_book", {"title": "River pages", "planet": key["planet"]})
                self.assertFalse(scoped.isError, scoped.content)
                self.assertEqual(scoped.structuredContent["picture_count"], 3)
                self.assertIn(PNG, Path(scoped.structuredContent["saved_to"]).read_text())
                postcard = await client.call_tool("make_journal_postcard", {"planet": key["planet"], "picture_pages": [
                    {"entry_id": key["entry_id"], "picture_number": 3}]})
                self.assertFalse(postcard.isError, postcard.content)
                expected_copy = journal_book.prepared_copy(base64.b64decode(PNG))
                self.assertEqual(postcard.meta["postcard_preview"]["pictures"], [base64.b64encode(expected_copy).decode()])

            packet = Path(state) / "player.json"
            transfer.export_player(Path(state), packet)
            restored = Path(state) / "restored"
            transfer.restore_player(packet, restored)
            copy = Journal(restored / "companion.sqlite3")
            self.assertEqual(pages.open_picture(copy, PlanetRole(**key["planet"]), UUID(key["entry_id"])).data,
                             base64.b64decode(GREEN_PNG))
            self.assertEqual(pages.open_picture(copy, PlanetRole(**key["planet"]), UUID(key["entry_id"]),
                                                picture_number=3).data, base64.b64decode(PNG))

    def test_append_is_safe_for_empty_full_and_private_pages(self):
        with TemporaryDirectory() as state:
            journal = Journal(Path(state) / "companion.sqlite3")
            entry = uuid4()
            saved = pages.save(journal, None, entry, "River", "Bench", "", None, None)
            add = pages.PictureEdit(action="add", replacement_base64=PNG)
            original = add.replacement(None)
            self.assertEqual(pages.edit_picture(journal, None, entry, add, original)["picture_number"], 1)
            self.assertEqual(pages.open_picture(journal, None, entry).data, base64.b64decode(PNG))
            before = pages.search(journal, None, "", "all", entry, 1, 0)
            second = pages.PictureEdit(action="add", replacement_base64=GREEN_PNG)
            new_original = second.replacement(None)
            for limit, value in (("MAX_PAGE_PICTURES", 1), ("MAX_ATTACHMENT_BYTES", len(original[0]))):
                with patch.object(pages, limit, value):
                    self.assertEqual(pages.edit_picture(journal, None, entry, second, new_original)["status"], "page_full")
                    self.assertEqual(pages.edit_picture(journal, None, entry, add, original)["status"], "already_added")
            self.assertEqual(pages.search(journal, None, "", "all", entry, 1, 0), before)
            self.assertEqual(before["pages"][0]["recorded_at"], saved["recorded_at"])
            pages.set_recall(journal, None, entry, False)
            private = pages.edit_picture(journal, None, entry, second, new_original)
            missing = pages.edit_picture(journal, None, uuid4(), second, new_original)
            self.assertEqual((private["status"], private["message"]), (missing["status"], missing["message"]))

    def test_picture_edit_refuses_private_and_empty_pages_and_rolls_back_a_failed_write(self):
        with TemporaryDirectory() as state:
            book = Journal(Path(state) / "companion.sqlite3")
            entry = uuid4()
            saved = pages.save(book, None, entry, "River", "", "", None, PNG)
            selection = {"picture_number": 1, "picture_sha256": saved["pictures"][0]["sha256"]}
            edit = pages.PictureEdit(**selection)
            self.assertEqual(pages.edit_picture(book, None, entry, edit, None)["status"], "would_be_empty")
            replacement = pages.original_pictures(GREEN_PNG, None)[0]
            review = pages.edit_picture(book, None, entry, edit, replacement)
            confirmed = pages.PictureEdit(**selection, confirmed=True, reviewed_revision=review["reviewed_revision"])
            pages.set_recall(book, None, entry, False)
            self.assertEqual(pages.edit_picture(book, None, entry, confirmed, replacement)["status"], "not_found")
            pages.set_recall(book, None, entry, True)
            self.assertEqual(pages.edit_picture(book, None, entry, confirmed, replacement)["status"], "not_current")
            review = pages.edit_picture(book, None, entry, edit, replacement)
            confirmed = pages.PictureEdit(**selection, confirmed=True, reviewed_revision=review["reviewed_revision"])
            self.assertEqual(pages.edit_picture(book, None, entry, confirmed, replacement)["status"], "replaced")
            self.assertEqual(pages.open_picture(book, None, entry).data, base64.b64decode(GREEN_PNG))

            # Its start and end look right, but nobody could open it. The picture it would replace has to stay.
            green = base64.b64decode(GREEN_PNG)
            broken = base64.b64encode(green[:40] + green[-12:]).decode()
            with self.assertRaisesRegex(ValueError, "the one on the page stays"):
                pages.PictureEdit(**selection, replacement_base64=broken).replacement(None)

            planet = PlanetRole(uid="42", server="fixture")
            asked = []
            for place, words in (("Orchard", "Lanterns between the trees."), ("River", "The bench by the water.")):
                twin = uuid4()
                kept = pages.save(book, planet, twin, "Evening", words, "", None, PNG, place=place)
                asked.append(pages.edit_picture(book, planet, twin, pages.PictureEdit(
                    picture_number=1, picture_sha256=kept["pictures"][0]["sha256"]), None)["message"])
            self.assertIn("at River, in that planet’s journal, beginning “The bench by the water.”", asked[1])
            self.assertNotIn("fixture/42", asked[1])
            self.assertIn("at Orchard", asked[0])

            second = uuid4()
            saved = pages.save(book, None, second, "Evening", "The river.", "", None, None,
                               pictures_base64=[PNG, GREEN_PNG])
            selection["picture_sha256"] = saved["pictures"][0]["sha256"]
            original = pages.search(book, None, "", "all", second, 1, 0)
            other_png = BytesIO()
            Image.new("RGB", (1, 1), "red").save(other_png, format="PNG")
            replacement = pages.original_pictures(base64.b64encode(other_png.getvalue()).decode(), None)[0]
            with patch.object(pages, "MAX_ATTACHMENT_BYTES", len(replacement[0])):
                with self.assertRaisesRegex(ValueError, "original pictures within 20 MiB"):
                    pages.edit_picture(book, None, second, pages.PictureEdit(**selection), replacement)
            review = pages.edit_picture(book, None, second, pages.PictureEdit(**selection), replacement)
            confirmed = pages.PictureEdit(**selection, confirmed=True, reviewed_revision=review["reviewed_revision"])
            with book.open() as db:
                db.execute("""CREATE TRIGGER reject_fixture_picture BEFORE INSERT ON journal_page_pictures
                    BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END""")
            with self.assertRaisesRegex(sqlite3.IntegrityError, "fixture write failure"):
                pages.edit_picture(book, None, second, confirmed, replacement)
            self.assertEqual(pages.search(book, None, "", "all", second, 1, 0), original)

    def test_asking_about_a_neighbor_finds_the_pages_that_mention_them(self):
        from petit_mcp import server
        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)):
            book, home, other = Journal(Path(state) / "companion.sqlite3"), PlanetRole(uid="42", server="garden"), PlanetRole(uid="7", server="garden")
            def keep(planet, title, player="", agent="", day=1, **kept):
                entry = uuid4()
                pages.save(book, planet, entry, title, player, agent, datetime(2026, 3, day, tzinfo=UTC), None, **kept)
                return str(entry)
            keep(home, "Tea by the river", "Vale laughed at my hat. " + "It was windy. " * 40, day=2)
            newest = keep(None, "A birthday plan", agent="Vale likes pears", day=3)
            keep(home, "Valentine flowers", "Nothing to do with a neighbor", day=4)
            keep(other, "Another planet", "Vale lives here too", day=5)
            keep(home, "Secret", "Vale must not see this", day=6, recall=False)
            found = server.list_neighbor_visits(uid="42", server="garden", name="vale")["journal_pages"]
            self.assertEqual((found["matching_pages"], found["newest"][0]["entry_id"]), (2, newest))
            self.assertEqual(found["newest"][0]["agent_note"], "Vale likes pears")
            self.assertTrue(found["newest"][1]["player_text"].endswith("…"))
            pages.correct(book, home, UUID(found["newest"][1]["entry_id"]), "It was Orchard, and Vale only watched")
            corrected = server.list_neighbor_visits(uid="42", server="garden", name="Vale")["journal_pages"]["newest"][1]
            self.assertIn("only watched", corrected["correction"])
            self.assertNotIn("player_text", corrected)
            self.assertEqual(server.list_neighbor_visits(uid="42", server="garden", name="Orla")["journal_pages"],
                             {"matching_pages": 0, "newest": []})
            self.assertNotIn("journal_pages", server.list_neighbor_visits(uid="42", server="garden"))

    async def test_private_companion_keeps_ideas_out_of_memories_and_restores_their_kind(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state})
            idea = {"entry_id": str(uuid4()), "title": "Willow lanterns", "player_text": "Try amber lights.",
                    "place": "River bench", "image_base64": PNG, "page_kind": "idea_done"}
            memory = {"entry_id": str(uuid4()), "title": "Dusk", "player_text": "The water was quiet.",
                      "place": "River bench", "image_base64": PNG}
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()

                async def call(name, arguments):
                    result = await client.call_tool(name, arguments)
                    self.assertFalse(result.isError, result.content)
                    return result.structuredContent

                receipt = await call("remember_journal_page", idea)
                self.assertEqual(receipt["page_kind"], "idea_done")
                self.assertEqual((await call("remember_journal_page", idea))["status"], "already_saved")
                changed = await client.call_tool("remember_journal_page", {**idea, "page_kind": None})
                self.assertTrue(changed.isError)
                await call("remember_journal_page", memory)

                found = await call("search_journal_pages", {"place": "river bench", "ideas_only": True})
                self.assertEqual([(page["entry_id"], page["page_kind"]) for page in found["pages"]],
                                 [(idea["entry_id"], "idea_done")])
                self.assertIn("describe plans", found["coverage"])
                plain = await call("search_journal_pages", {"query": "lanterns"})
                self.assertEqual(plain["pages"], [])
                self.assertIn("ideas_only", plain["ideas_also_match"])
                self.assertNotIn("ideas_also_match", await call("search_journal_pages", {"query": "nothing like it"}))
                past = await call("search_journal_pages", {"place": "River bench", "pictures_only": True})
                self.assertEqual([page["entry_id"] for page in past["pages"]], [memory["entry_id"]])

            book = Journal(root / "companion.sqlite3")
            self.assertEqual([page["entry_id"] for page in pages.recallable(book, None)], [memory["entry_id"]])
            self.assertEqual([page["entry_id"] for page in pages.book_rows(book, None)], [memory["entry_id"]])
            entry = UUID(idea["entry_id"])
            pages.set_recall(book, None, entry, False)
            self.assertEqual(pages.search(book, None, "", "all", None, 10, 0, ideas_only=True)["pages"], [])

            packet = root / "player.json"
            transfer.export_player(root, packet)
            restored = root / "restored"
            transfer.restore_player(packet, restored)
            copied = Journal(restored / "companion.sqlite3")
            phone = root / "idea.json"
            pages.export_phone_page(copied, None, entry, phone)
            file = json.loads(phone.read_bytes())
            restored_page, = json.loads(base64.b64decode(file["index"]))["pages"]
            self.assertEqual(restored_page["idea"], "idea_done")
            self.assertFalse(restored_page["allowsRecall"])
            self.assertEqual(restored_page["place"], "River bench")
            self.assertEqual(list(file["pictures"].values()), [PNG])

    def test_v31_preserves_an_older_phone_correction_without_inventing_a_date(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            book = Journal(root / "companion.sqlite3")
            entry = uuid4()
            pages.save(book, None, entry, "River", "West", "", None, None, pictures_base64=[PNG, GREEN_PNG])
            pages.correct(book, None, entry, "East")
            packet = root / "player.json"
            transfer.export_player(root, packet)
            data = json.loads(packet.read_text())
            data["journal_pages"][0]["corrected_at"] = None
            self.assertEqual(data["format"], "petit-player-v30")
            packet.write_text(json.dumps(data))
            with self.assertRaisesRegex(ValueError, "Incomplete journal correction"):
                transfer.restore_player(packet, root / "old")
            data["format"] = "petit-player-v31"
            packet.write_text(json.dumps(data))
            transfer.restore_player(packet, root / "restored")
            transfer.export_player(root / "restored", root / "copy.json")
            restored = json.loads((root / "copy.json").read_text())
            self.assertEqual(restored["format"], "petit-player-v31")
            self.assertEqual(restored["journal_pages"], data["journal_pages"])

    async def test_goal_follows_the_exact_page_and_its_later_story(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state})
            planet = {"uid": "42", "server": "fixture"}
            entry = str(uuid4())
            source = {"scope": "fixture/42", "entry_id": entry}
            later = {"scope": "personal", "entry_id": entry}
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()

                async def call(name, **args):
                    result = await client.call_tool(name, args)
                    self.assertFalse(result.isError, result)
                    return result.structuredContent

                async def goal():
                    return (await call("list_goals", goal_id="pond"))["goals"][0]

                await call("remember_journal_page", entry_id=entry, planet=planet, title="River",
                           player_text="The bench faces west", pictures_base64=[PNG, GREEN_PNG])
                await call("remember_journal_page", entry_id=entry, title="Dusk", player_text="Try a lantern")
                await call("save_goal", id="pond", title="Move the bench", journal_page=source)
                await call("edit_goal", id="pond", changes={"add_journal_page": later})
                await call("edit_goal", id="pond", changes={"add_journal_page": later})
                await call("correct_journal_page", entry_id=entry, planet=planet, player_correction="Faces east")
                moment = {"scope": "personal", "entry_id": str(uuid4())}
                await call("remember_journal_page", entry_id=moment["entry_id"], title="Done", player_text="It fits")
                lost = await client.call_tool("finish_goal", {"id": "pond", "journal_page": {**moment, "scope": "fixture/43"}})
                self.assertTrue(lost.isError)
                self.assertFalse((await goal())["done"])
                for _ in range(2):
                    await call("finish_goal", id="pond", journal_page=moment)
                saved = await goal()
                self.assertTrue(saved["done"])
                self.assertEqual(saved["journal_page"]["correction"], "Faces east")
                self.assertEqual([page["title"] for page in saved["supporting_journal_pages"]], ["Dusk", "Done"])
                bad = {"scope": "fixture/43", "entry_id": entry}
                self.assertTrue((await client.call_tool("edit_goal", {"id": "pond", "changes": {
                    "title": "Wrong", "journal_page": bad}})).isError)
                self.assertEqual(await goal(), saved)
                deleted = await call("delete_goal", id="pond")
                undo = {"id": "pond", "undo_id": deleted["undo_id"]}
                self.assertEqual((await call("list_goals"))["goals"], [])
                self.assertEqual((await call("undo_goal_deletion", **undo))["pages_skipped"], 0)
                self.assertEqual(await goal(), saved)
                packet = root / "player.json"
                transfer.export_player(root, packet)
                data = json.loads(packet.read_text())
                self.assertEqual(data["format"], "petit-player-v31")
                self.assertEqual(data["goals"][0]["journal_page"], source)
                self.assertEqual(data["goals"][0]["supporting_journal_pages"], [later, moment])
                transfer.restore_player(packet, root / "restored")
                restored = Journal(root / "restored" / "companion.sqlite3")
                self.assertEqual(restored.list_goals(recall=True)[0]["journal_page"], saved["journal_page"])
                data["format"] = "petit-player-v30"
                packet.write_text(json.dumps(data))
                with self.assertRaises(ValueError):
                    transfer.restore_player(packet, root / "old")
                data["format"] = "petit-player-v31"
                data["goals"][0]["journal_page"] = bad
                packet.write_text(json.dumps(data))
                with self.assertRaises(ValueError):
                    transfer.restore_player(packet, root / "wrong")
                self.assertFalse((root / "wrong").exists())

                deleted = await call("delete_goal", id="pond")
                self.assertEqual((await call("undo_goal_deletion", **undo))["status"], "not_undoable")
                await call("keep_journal_page_private", entry_id=entry, planet=planet,
                           expected_saved_at=saved["journal_page"]["recorded_at"], expected_storage="single_player_journal")
                self.assertTrue((await client.call_tool("save_goal", {"id": "other", "title": "Other",
                                                                     "journal_page": source})).isError)
                await call("forget_journal_page", entry_id=entry)
                await call("remember_journal_page", entry_id=entry, title="Another day", player_text="New page")
                result = await call("undo_goal_deletion", id="pond", undo_id=deleted["undo_id"])
                self.assertEqual(result["pages_skipped"], 2)
                self.assertNotIn("journal_page", await goal())
                self.assertEqual([page["title"] for page in (await goal())["supporting_journal_pages"]], ["Done"])
                self.assertEqual(len((await call("list_goals"))["goals"]), 1)

    def test_ordered_originals_survive_backup_and_phone_export(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            book = Journal(root / "companion.sqlite3")
            entry = uuid4()
            pictures = [PNG, GREEN_PNG]
            save = (book, None, entry, "River", "Bench", "", None, None)
            expected_digests = [sha256(base64.b64decode(image)).hexdigest() for image in pictures]
            self.assertEqual(pages.save(*save, pictures_base64=pictures)["status"], "saved")
            self.assertEqual(pages.save(*save, pictures_base64=pictures)["status"], "already_saved")
            with self.assertRaises(ValueError):
                pages.save(*save, pictures_base64=pictures[::-1])
            with self.assertRaises(ValueError):
                pages.save(book, None, uuid4(), "Invalid picture", "", "", None, None,
                           pictures_base64=[PNG, "bad"])
            found = pages.search(book, None, "", "all", None, 10, 0)
            self.assertEqual(len(found["pages"]), 1)
            self.assertEqual([item["sha256"] for item in found["pages"][0]["pictures"]], expected_digests)
            self.assertNotIn(GREEN_PNG, json.dumps(found))
            self.assertEqual(pages.open_picture(book, None, entry, picture_number=2).to_image_content().data, GREEN_PNG)
            pages.set_recall(book, None, entry, False)
            with self.assertRaises(ValueError):
                pages.open_picture(book, None, entry, picture_number=2)
            existing_file = root / "another.png"
            existing_file.write_bytes(base64.b64decode(GREEN_PNG))
            repeated = pages.import_moments(book, None, [existing_file], use_album_dates=False)
            self.assertEqual(repeated["already_saved"], 1)
            self.assertEqual(repeated["files"][0]["entry_id"], str(entry))
            self.assertFalse(repeated["files"][0]["recall"])
            incomplete_phone = root / "incomplete.json"
            omitted = pages.export_phone_pages(book, None, [entry], incomplete_phone,
                                               selected_images={entry: {expected_digests[1]}})
            self.assertEqual(omitted["status"], "no_pages")
            self.assertEqual(omitted["omitted"], [str(entry)])
            self.assertFalse(incomplete_phone.exists())
            selected_phone = root / "selected.json"
            result = pages.export_phone_pages(book, None, [entry], selected_phone,
                                              selected_images={entry: set(expected_digests)})
            self.assertEqual(result["status"], "exported")
            phone = root / "phone.json"
            pages.export_phone_page(book, None, entry, phone)
            phone_packet = json.loads(phone.read_text())
            self.assertEqual(phone_packet["pictures"][expected_digests[1]], GREEN_PNG)
            index = json.loads(base64.b64decode(phone_packet["index"]))
            self.assertEqual(index["pages"][0]["pictures"], expected_digests)
            self.assertFalse(index["pages"][0]["allowsRecall"])
            planet = PlanetRole(uid="42", server="fixture")
            setup = SavedSetup(planet=planet, requirements=[{"name": "Bench", "quantity": 2}])
            book.save_goal("river-park", "Build the park", 3, 10, False, setup=setup)
            checklist = daily_tasks.Checklist(tasks=[daily_tasks.VisibleTask(board="footprints", title="Wheel")])
            board = saved_tasks.save(book, planet, checklist, None)["board"]
            packet = root / "private.json"
            transfer.export_player(root, packet)
            self.assertEqual(json.loads(packet.read_text())["format"], "petit-player-v30")
            restored = root / "restored"
            transfer.restore_player(packet, restored)
            restored_book = Journal(restored / "companion.sqlite3")
            self.assertEqual(restored_book.list_goals(), book.list_goals())
            self.assertEqual(saved_tasks.read(restored_book, planet).payload(), board)
            self.assertEqual(pages.open_picture(restored_book, None, entry, picture_number=2,
                                               local_player=True).to_image_content().data, GREEN_PNG)
            pages.forget(restored_book, None, entry, local_player=True)
            with restored_book.open() as db:
                self.assertEqual(db.execute("SELECT COUNT(*) FROM journal_page_pictures").fetchone()[0], 0)

    def test_album_moments_are_individually_dated_and_safe_to_retry(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            source = root / "album"
            source.mkdir()
            first = source / "1797163200000.png"
            second = source / "1797249600000.png"
            first.write_bytes(base64.b64decode(PNG))
            second.write_bytes(base64.b64decode(GREEN_PNG))
            (source / "bad.png").write_bytes(b"not a picture")
            (source / "notes.txt").write_text("not selected")
            (source / "nested").mkdir()
            (source / "nested" / "other.png").write_bytes(base64.b64decode(PNG))
            directory = root / "journal"
            args = ["--state-dir", str(directory), "--moments", str(source), "--use-album-dates", "--private"]
            phone = root / "phone.json"
            with redirect_stdout(StringIO()) as output, self.assertRaises(SystemExit) as partial:
                pages.main([*args, "--phone-packet", str(phone)])
            self.assertEqual(partial.exception.code, 1)
            result = json.loads(output.getvalue())
            self.assertEqual((result["status"], result["saved"], result["unreadable"]), ("partial", 2, 1))
            self.assertEqual(result["phone_packet"]["status"], "exported")
            packet = json.loads(phone.read_bytes())
            index = base64.b64decode(packet["index"])
            self.assertEqual(sha256(index).hexdigest(), packet["indexSHA256"])
            phone_pages = json.loads(index)["pages"]
            self.assertEqual(len(phone_pages), 2)
            self.assertTrue(all(not page["allowsRecall"] for page in phone_pages))
            self.assertEqual(set(packet["pictures"].values()), {PNG, GREEN_PNG})
            self.assertEqual(phone_pages[1]["happenedAt"] - phone_pages[0]["happenedAt"], 86400)
            book = Journal(directory / "companion.sqlite3")
            local = pages.search(book, None, "", "all", None, 10, 0, local_player=True)["pages"]
            self.assertEqual([page["happened_at"] for page in local], [pages.album_date(second).isoformat(), pages.album_date(first).isoformat()])
            self.assertFalse(pages.search(book, None, "", "all", None, 10, 0)["pages"])
            self.assertEqual(pages.open_picture(book, None, UUID(local[0]["entry_id"]),
                                                local_player=True).to_image_content().data, GREEN_PNG)
            retry_phone = root / "retry.json"
            with redirect_stdout(StringIO()) as output, self.assertRaises(SystemExit):
                pages.main([*[arg for arg in args if arg != "--private"], "--phone-packet", str(retry_phone)])
            retry = json.loads(output.getvalue())
            self.assertEqual((retry["saved"], retry["already_saved"]), (0, 2))
            self.assertEqual(json.loads(retry_phone.read_bytes()), packet)
            self.assertFalse(pages.search(book, None, "", "all", None, 10, 0)["pages"])
            planet = PlanetRole(uid="42", server="fixture")
            with redirect_stdout(StringIO()) as output:
                pages.main(["--state-dir", str(directory), "--moments", str(first), "--uid", "42", "--server", "fixture"])
            self.assertEqual(json.loads(output.getvalue())["saved"], 1)
            selected, = pages.search(book, planet, "", "all", None, 10, 0)["pages"]
            self.assertIsNone(selected["happened_at"])
            self.assertEqual(pages.open_picture(book, planet, UUID(selected["entry_id"])).to_image_content().data, PNG)

    def test_search_combines_terms_across_visible_fields(self):
        with TemporaryDirectory() as state:
            book = Journal(Path(state) / "companion.sqlite3")
            bench = uuid4()
            pages.save(book, None, bench, "River bench", "I moved it to face the sunset.", "Watched the swans.",
                       None, None)
            pages.save(book, None, uuid4(), "Other bench", "The sunset was lovely.", "", None, None, recall=False)
            for query in ("bench sunset", "SUNSET  bench", "bench swans"):
                with self.subTest(query=query):
                    result = pages.search(book, None, query, "all", None, 10, 0)
                    self.assertEqual([page["entry_id"] for page in result["pages"]], [str(bench)])
            for query, voice in (("bench swans", "player"), ("bench sunset", "agent"), ("bench pear", "all")):
                with self.subTest(query=query, voice=voice):
                    self.assertEqual(pages.search(book, None, query, voice, None, 10, 0)["pages"], [])

    def test_picture_window_filters_before_pagination(self):
        with TemporaryDirectory() as state:
            book = Journal(Path(state) / "companion.sqlite3")
            start = datetime.fromisoformat("2026-03-29T00:00:00+01:00")
            end = datetime.fromisoformat("2026-03-30T00:00:00+02:00")
            first, second = uuid4(), uuid4()
            pages.save(book, None, first, "", "", "", start, PNG)
            noon = datetime.fromisoformat("2026-03-29T10:00:00Z")
            pages.save(book, None, second, "", "", "", noon, PNG)
            pages.save(book, None, uuid4(), "", "Noon", "", noon, None)
            pages.save(book, None, uuid4(), "", "", "", noon, PNG, recall=False)
            pages.save(book, None, uuid4(), "", "", "", end, PNG)
            for offset, expected in enumerate((second, first)):
                result = pages.search(book, None, "", "player", None, 1, offset,
                                      pictures_only=True, since=start, before=end)
                self.assertEqual([p["entry_id"] for p in result["pages"]], [str(expected)])
                self.assertEqual(result["has_more"], offset == 0)

    def test_the_first_page_about_a_place_and_how_many_there_are(self):
        with TemporaryDirectory() as state:
            book = Journal(Path(state) / "companion.sqlite3")
            for day in range(1, 8):
                pages.save(book, None, uuid4(), f"Bridge {day}", "Moved the lamp.", "", datetime(2026, 4, day, 12, tzinfo=UTC), None)
            pages.save(book, None, uuid4(), "Pond", "Moved the lamp.", "", datetime(2026, 3, 1, tzinfo=UTC), None)
            pages.save(book, None, uuid4(), "Bridge, kept private", "Moved the lamp.", "", datetime(2026, 2, 1, tzinfo=UTC), None, recall=False)

            def found(limit, offset, **order):
                result = pages.search(book, None, "bridge", "all", None, limit, offset, **order)
                return [page["title"][-1] for page in result["pages"]], result["matching_pages"], result["has_more"]
            self.assertEqual(found(2, 0, oldest_first=True), (["1", "2"], 7, True))
            self.assertEqual(found(2, 6, oldest_first=True), (["7"], 7, False))
            self.assertEqual(found(2, 0), (["7", "6"], 7, True))

    def test_export_one_selected_page_for_the_phone(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            book = Journal(root / "companion.sqlite3")
            role = PlanetRole(uid="42", server="fixture")
            entry = uuid4()
            event = datetime.fromisoformat("2001-01-01T01:01:00+01:00")
            pages.save(book, role, entry, "Lumière", "The bench", "A lamp", event, PNG)
            pages.correct(book, role, entry, "A lantern")
            pages.set_recall(book, role, entry, False)
            pages.save(book, None, entry, "Other", "Other book", "", None, None)
            pages.save(book, role, uuid4(), "Other", "Other page", "", None, None)
            destination = root / "one.json"
            with redirect_stdout(StringIO()):
                pages.main(["--state-dir", state, "--entry-id", str(entry), "--uid", role.uid,
                            "--server", role.server, "--export-page", str(destination)])
            packet = json.loads(destination.read_bytes())
            self.assertEqual(packet["format"], "petit-journal-v1")
            index = base64.b64decode(packet["index"])
            self.assertEqual(sha256(index).hexdigest(), packet["indexSHA256"])
            parsed = json.loads(index)
            self.assertEqual(parsed["role"], role.model_dump())
            page, = parsed["pages"]
            self.assertEqual(page["happenedAt"], 60)
            self.assertEqual(page["id"], str(entry).upper())
            self.assertEqual((page["title"], page["playerText"], page["agentNote"], page["correction"]),
                             ("Lumière", "The bench", "A lamp", "A lantern"))
            self.assertFalse(page["allowsRecall"])
            digest, = page["pictures"]
            self.assertEqual(packet["pictures"], {digest: PNG})
            with self.assertRaises(FileExistsError):
                pages.export_phone_page(book, None, entry, destination)
            self.assertEqual(json.loads(destination.read_bytes()), packet)

    def test_only_local_player_can_reopen_excluded_page_after_restore(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            entry = uuid4()
            source = root / "bench.png"
            source.write_bytes(base64.b64decode(PNG))
            key = ["--entry-id", str(entry)]
            with redirect_stdout(StringIO()):
                pages.main(["--state-dir", state, *key, "--image", str(source), "--private"])
            packet = root / "backup.json"
            transfer.export_player(root, packet)
            restored = root / "restored"
            transfer.restore_player(packet, restored)
            book = Journal(restored / "companion.sqlite3")
            self.assertEqual(pages.search(book, None, "", "all", None, 10, 0)["pages"], [])
            with self.assertRaises(ValueError):
                pages.open_picture(book, None, entry)
            with self.assertRaises(ValueError):
                pages.correct(book, None, entry, "Don't change this.")
            replay = pages.save(book, None, entry, "", "", "", None, PNG)
            self.assertEqual(replay["status"], "private")
            self.assertNotIn("image_sha256", replay)
            self.assertEqual(pages.forget(book, None, entry)["status"], "not_found")
            args = ["--state-dir", str(restored), *key]
            with redirect_stdout(StringIO()) as output:
                pages.main([*args, "--browse"])
            self.assertFalse(json.loads(output.getvalue())["pages"][0]["recall"])
            copy = root / "copy.png"
            with redirect_stdout(StringIO()):
                pages.main([*args, "--copy-picture", str(copy)])
                pages.main([*args, "--set-recall", "on"])
                self.assertEqual(pages.open_picture(book, None, entry).to_image_content().data, PNG)
                pages.main([*args, "--set-recall", "off"])
                with self.assertRaises(ValueError):
                    pages.open_picture(book, None, entry)
                pages.main([*args, "--delete"])
            self.assertEqual(copy.read_bytes(), source.read_bytes())
            self.assertEqual(pages.search(book, None, "", "all", entry, 1, 0, local_player=True)["pages"], [])
            self.assertEqual(pages.save(book, None, entry, "", "", "", None, PNG)["status"], "taken_back")

    async def test_private_card_choice_survives_replay_and_new_session(self):
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state})
            key = {"entry_id": str(uuid4()), "planet": {"uid": "42", "server": "fixture"}}
            page = {**key, "title": "Orchard", "player_text": "First snow", "agent_note": "Footprints", "image_base64": PNG}
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                receipt = (await client.call_tool("remember_journal_page", page)).structuredContent
                view = {**key, "expected_saved_at": receipt["recorded_at"]}
                opened = await client.call_tool("show_journal_page", view)
                self.assertEqual(opened.structuredContent["status"], "opened")
                self.assertEqual(opened.structuredContent["player_text"], "First snow")
                self.assertEqual(opened.structuredContent["pictures"], receipt["pictures"])
                self.assertEqual(json.loads(opened.content[0].text)["player_text"], "First snow")
                self.assertNotIn(PNG, opened.model_dump_json())
                self.assertTrue((await client.call_tool("open_journal_picture",
                    {**view, "expected_saved_at": "2020-01-01T00:00:00Z"})).isError)
                request = {**key, "expected_saved_at": receipt["recorded_at"], "expected_storage": receipt["storage"]}
                wrong = await client.call_tool("keep_journal_page_private", {**request, "planet": None})
                self.assertEqual(wrong.structuredContent["status"], "not_current")
                self.assertTrue((await client.call_tool("keep_journal_page_private", {**request, "expected_storage": "hosted_workspace"})).isError)
                for _ in range(2):
                    result = await client.call_tool("keep_journal_page_private", request)
                    self.assertEqual(result.structuredContent["status"], "private")
                    self.assertFalse(result.structuredContent["recall"])
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                replay = await client.call_tool("remember_journal_page", page)
                self.assertEqual(replay.structuredContent["status"], "private")
                for secret in ("First snow", "Footprints", PNG, "Orchard"):
                    self.assertNotIn(secret, str(replay))
                self.assertEqual((await client.call_tool("search_journal_pages", key)).structuredContent["pages"], [])
                self.assertTrue((await client.call_tool("open_journal_picture", key)).isError)
                self.assertTrue((await client.call_tool("show_journal_page", view)).isError)
                self.assertEqual((await client.call_tool("undo_journal_save", {**key, "undo_id": receipt["undo_id"],
                    "expected_saved_at": receipt["recorded_at"]})).structuredContent["status"], "not_undoable")
            book = Journal(Path(state) / "companion.sqlite3")
            planet = PlanetRole(**key["planet"])
            entry = UUID(key["entry_id"])
            local, = pages.search(book, planet, "", "all", entry, 1, 0, local_player=True)["pages"]
            self.assertEqual((local["player_text"], local["agent_note"]), ("First snow", "Footprints"))
            self.assertEqual(pages.open_picture(book, planet, entry, local_player=True).to_image_content().data, PNG)

    async def test_chat_private_save_never_enters_recall(self):
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state})
            key = {"entry_id": str(uuid4())}
            page = {**key, "title": "Secret sketch", "player_text": "My hidden words", "image_base64": PNG}
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                tools = {tool.name: tool for tool in (await client.list_tools()).tools}
                self.assertNotEqual(tools["keep_journal_page_private"].meta["ui"].get("visibility"), ["app"])
                self.assertEqual(tools["show_journal_page"].meta, tools["remember_journal_page"].meta)
                # Looking at a picture must not draw an empty card in the player's chat.
                self.assertIsNone(tools["open_journal_picture"].meta)
                for private in (True, True, False):
                    result = await client.call_tool("remember_journal_page", {**page, "keep_private": private})
                    self.assertEqual(result.structuredContent["status"], "private")
                    for secret in (page["title"], page["player_text"], PNG):
                        self.assertNotIn(secret, result.model_dump_json())
                self.assertEqual((await client.call_tool("search_journal_pages", key)).structuredContent["pages"], [])
                for name in ("open_journal_picture", "show_journal_page"):
                    self.assertTrue((await client.call_tool(name, key)).isError)
            book = Journal(Path(state) / "companion.sqlite3")
            entry = UUID(key["entry_id"])
            local, = pages.search(book, None, "", "all", entry, 1, 0, local_player=True)["pages"]
            self.assertFalse(local["recall"])
            self.assertEqual(local["player_text"], page["player_text"])
            self.assertEqual(pages.open_picture(book, None, entry, local_player=True).to_image_content().data, PNG)

    def test_only_a_full_backup_restores_pictures_and_corrections(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            book = Journal(root / "companion.sqlite3")
            entry = uuid4()
            pages.save(book, None, entry, "River", "Bench", "", None, PNG)
            pages.correct(book, None, entry, "Evening light")
            readings, _ = transfer.player_packet(root, readings_only=True)
            self.assertNotIn("journal_pages", readings)
            self.assertNotIn(PNG, json.dumps(readings))
            packet = root / "player.json"
            transfer.export_player(root, packet)
            restored = root / "restored"
            self.assertEqual(transfer.restore_player(packet, restored)["journal_pages"], 1)
            copy = Journal(restored / "companion.sqlite3")
            self.assertEqual(pages.open_picture(copy, None, entry).to_image_content().data, PNG)
            self.assertEqual(pages.search(copy, None, "light", "all", entry, 1, 0)["pages"][0]["correction"], "Evening light")
            self.assertEqual(pages.save(copy, None, entry, "River", "Bench", "", None, PNG)["status"], "already_saved")
            packet.write_text(packet.read_text().replace(PNG, PNG.replace("CAQ", "CBQ")))
            with self.assertRaises(ValueError):
                transfer.restore_player(packet, root / "broken")
            self.assertFalse((root / "broken").exists())

    def test_local_capture_keeps_a_copy_when_the_original_moves(self):
        with TemporaryDirectory() as state:
            path = Path(state) / "sample.png"
            path.write_bytes(base64.b64decode(PNG))
            entry = uuid4()
            with redirect_stdout(StringIO()):
                pages.main(["--state-dir", state, "--image", str(path), "--text", "View across the river",
                            "--entry-id", str(entry)])
            path.unlink()
            book = Journal(Path(state) / "companion.sqlite3")
            self.assertEqual(pages.open_picture(book, None, entry).to_image_content().data, PNG)
            self.assertEqual(pages.search(book, None, "river", "player", None, 1, 0)["pages"][0]["entry_id"], str(entry))

    async def test_return_to_the_bench(self):
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""})
            planet = {"uid": "42", "server": "garden"}
            key = {"entry_id": str(uuid4()), "planet": planet}
            page = {**key, "title": "River bench", "player_text": "I want to face the sunset.",
                    "agent_note": "Perhaps try again in winter.", "pictures_base64": [PNG, GREEN_PNG],
                    "happened_at": "2026-03-10T18:44:00+01:00"}
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                receipt = await client.call_tool("remember_journal_page", page)
                self.assertFalse(receipt.isError, receipt.content)
                self.assertTrue(receipt.structuredContent["image_saved"])
                tool = next(tool for tool in (await client.list_tools()).tools if tool.name == "remember_journal_page")
                card, = (await client.read_resource(tool.meta["ui"]["resourceUri"])).contents
                self.assertIn('id="kept-page"', card.text)
                self.assertNotIn(page["player_text"], card.text)
                undo_key = {"entry_id": str(uuid4()), "planet": planet}
                undo_page = await client.call_tool("remember_journal_page", {**page, **undo_key})
                undo = {**undo_key, "expected_saved_at": undo_page.structuredContent["recorded_at"],
                        "undo_id": undo_page.structuredContent["undo_id"]}
                # Two clients may have outstanding requests for the same save.
                async with stdio_client(params) as (retry_rx, retry_tx), ClientSession(retry_rx, retry_tx) as retry_client:
                    await retry_client.initialize()
                    undone, overlapping = await asyncio.gather(client.call_tool("undo_journal_save", undo),
                        retry_client.call_tool("remember_journal_page", {**page, **undo_key}))
                self.assertIn(overlapping.structuredContent["status"], {"already_saved", "taken_back"})
                self.assertEqual(undone.structuredContent["status"], "removed")
                self.assertTrue((await client.call_tool("open_journal_picture", undo_key)).isError)
                replay = await client.call_tool("remember_journal_page", {**page, **undo_key})
                self.assertEqual(replay.structuredContent["status"], "taken_back")
                self.assertIsNone(replay.structuredContent["undo_id"])
                self.assertNotIn("player_text", replay.structuredContent)
                self.assertEqual((await client.call_tool("search_journal_pages", undo_key)).structuredContent["pages"], [])
                replacement_key = {**undo_key, "entry_id": str(uuid4())}
                replacement = await client.call_tool("remember_journal_page", {**page, **replacement_key})
                self.assertEqual(replacement.structuredContent["status"], "saved")
                self.assertEqual((await client.call_tool("undo_journal_save", undo)).structuredContent["status"], "not_undoable")
                self.assertTrue((await client.call_tool("search_journal_pages", replacement_key)).structuredContent["pages"])
                self.assertEqual((await client.call_tool("undo_journal_save", {**replacement_key,
                    "expected_saved_at": replacement.structuredContent["recorded_at"],
                    "undo_id": replacement.structuredContent["undo_id"]})).structuredContent["status"], "removed")
                self.assertEqual(len(receipt.structuredContent["pictures"]), 2)
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                self.assertEqual((await client.call_tool("remember_journal_page", {**page, **undo_key})).structuredContent["status"], "taken_back")
                retry = await client.call_tool("remember_journal_page", page)
                self.assertEqual(retry.structuredContent["status"], "already_saved")
                self.assertIsNone(retry.structuredContent["undo_id"])
                self.assertTrue((await client.call_tool("remember_journal_page", {**page, "title": "Other"})).isError)
                for other in (None, {**planet, "server": "hill"}, {**planet, "uid": "43"}):
                    query = {"planet": other}
                    answer = await client.call_tool("search_journal_pages", query)
                    self.assertEqual(answer.structuredContent["pages"], [])
                    self.assertEqual(answer.structuredContent["also_in"], [{"planet": planet, "matching_pages": 1}])
                    self.assertTrue((await client.call_tool("open_journal_picture", {**key, **query})).isError)
                for elsewhere in ({"query": "volcano"}, {"entry_id": key["entry_id"]}, {"planet": planet}):
                    answer = await client.call_tool("search_journal_pages", elsewhere)
                    self.assertNotIn("also_in", answer.structuredContent)
                window = {"planet": planet, "pictures_only": True, "since": "2026-03-10T17:44:00Z"}
                photo = await client.call_tool("search_journal_pages", window)
                self.assertEqual(photo.structuredContent["pages"][0]["entry_id"], key["entry_id"])
                for bad in ({"since": "2026-03-10T18:44:00"}, {"before": page["happened_at"]}):
                    self.assertTrue((await client.call_tool("search_journal_pages", {**window, **bad})).isError)
                player = await client.call_tool("search_journal_pages", {"planet": planet, "query": "SUNSET", "voice": "player"})
                item, = player.structuredContent["pages"]
                self.assertEqual(item["player_text"], page["player_text"])
                self.assertEqual(item["happened_at"], page["happened_at"])
                self.assertNotIn("agent_note", item)
                self.assertNotIn(PNG, str(player.content))
                agent = await client.call_tool("search_journal_pages", {**key, "voice": "agent"})
                note, = agent.structuredContent["pages"]
                self.assertNotIn("player_text", note)
                self.assertEqual(note["agent_note"], page["agent_note"])
                picture = await client.call_tool("open_journal_picture", key)
                image, = picture.content
                self.assertEqual((image.type, image.mimeType, image.data), ("image", "image/png", PNG))
                picture = await client.call_tool("open_journal_picture", {**key, "picture_number": 2})
                self.assertEqual(picture.content[0].data, GREEN_PNG)
                corrected = await client.call_tool("correct_journal_page", {**key, "player_correction": "It was the glare."})
                self.assertFalse(corrected.isError)
                recalled = await client.call_tool("search_journal_pages", {"query": "glare", "planet": planet})
                entry, = recalled.structuredContent["pages"]
                self.assertEqual(entry["player_text"], page["player_text"])
                self.assertEqual(entry["correction"], "It was the glare.")
                stale = await client.call_tool("undo_journal_save", {
                    **key, "expected_saved_at": receipt.structuredContent["recorded_at"],
                    "undo_id": receipt.structuredContent["undo_id"]})
                self.assertEqual(stale.structuredContent["status"], "not_undoable")
                deleted = await client.call_tool("forget_journal_page", key)
                self.assertEqual(deleted.structuredContent["status"], "removed")
                self.assertTrue((await client.call_tool("open_journal_picture", key)).isError)
                self.assertEqual((await client.call_tool("search_journal_pages", key)).structuredContent["pages"], [])

    def test_undo_receipt_cannot_delete_a_restored_copy_or_another_planet(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            book = Journal(root / "companion.sqlite3")
            planet = PlanetRole(uid="42", server="fixture")
            entry = uuid4()
            save = pages.save(book, planet, entry, "River", "Bench", "Winter", None, PNG)
            stamp = datetime.fromisoformat(save["recorded_at"])
            undo_id = UUID(save["undo_id"])
            pages.save(book, None, entry, "Other book", "Bench", "", None, PNG)
            self.assertEqual(pages.undo_save(book, None, entry, undo_id, stamp)["status"], "not_undoable")
            packet = root / "player.json"
            transfer.export_player(root, packet)
            restored = root / "restored"
            transfer.restore_player(packet, restored)
            copy = Journal(restored / "companion.sqlite3")
            self.assertEqual(pages.undo_save(copy, planet, entry, undo_id, stamp)["status"], "not_undoable")
            self.assertEqual(pages.open_picture(copy, planet, entry).to_image_content().data, PNG)
            pages.set_recall(book, planet, entry, False)
            pages.set_recall(book, planet, entry, True)
            self.assertEqual(pages.undo_save(book, planet, entry, undo_id, stamp)["status"], "not_undoable")
            self.assertEqual(pages.open_picture(book, planet, entry).to_image_content().data, PNG)

    def test_existing_journal_pages_gain_no_undo_receipt(self):
        with TemporaryDirectory() as state:
            book = Journal(Path(state) / "companion.sqlite3")
            entry = uuid4()
            original = pages.save(book, None, entry, "River", "Bench", "", None, PNG)
            with book.open() as db:
                db.execute("ALTER TABLE journal_pages DROP COLUMN undo_id")
            self.assertEqual(pages.open_picture(book, None, entry).to_image_content().data, PNG)
            retry = pages.save(book, None, entry, "River", "Bench", "", None, PNG)
            self.assertEqual(retry["status"], "already_saved")
            self.assertIsNone(retry["undo_id"])
            self.assertEqual(pages.undo_save(book, None, entry, UUID(original["undo_id"]),
                datetime.fromisoformat(original["recorded_at"]))["status"], "not_undoable")
            self.assertEqual(pages.forget(book, None, entry)["status"], "removed")

    def test_full_backup_retains_take_back_decision_and_older_archive_can_restore_page(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            book = Journal(root / "companion.sqlite3")
            entry = uuid4()
            saved = pages.save(book, None, entry, "River", "Removed words", "Removed note", None, PNG)
            prior = root / "prior.json"
            transfer.export_player(root, prior)
            self.assertEqual(pages.undo_save(book, None, entry, UUID(saved["undo_id"]),
                datetime.fromisoformat(saved["recorded_at"]))["status"], "removed")
            after = root / "after.json"
            transfer.export_player(root, after)
            packet = json.loads(after.read_text(encoding="utf-8"))
            self.assertEqual(packet["format"], "petit-player-v22")
            self.assertEqual(packet["journal_pages"], [])
            self.assertEqual(packet["journal_taken_back"], [{"scope": "personal", "id": str(entry)}])
            self.assertNotIn("Removed words", json.dumps(packet))
            self.assertNotIn("Removed note", json.dumps(packet))
            self.assertNotIn(PNG, json.dumps(packet))
            restored = root / "restored"
            transfer.restore_player(after, restored)
            replay = pages.save(Journal(restored / "companion.sqlite3"), None, entry, "River", "Removed words", "Removed note", None, PNG)
            self.assertEqual(replay["status"], "taken_back")
            archived = root / "archived"
            transfer.restore_player(prior, archived)
            self.assertEqual(pages.open_picture(Journal(archived / "companion.sqlite3"), None, entry).to_image_content().data, PNG)

    def test_picture_only_and_text_only_are_distinct_memories(self):
        with TemporaryDirectory() as state:
            book = Journal(Path(state) / "companion.sqlite3")
            for bad in ["/local/path", "https://example.test/picture", PNG[:24], base64.b64encode(b"hello").decode()]:
                with self.assertRaises(ValueError):
                    pages.save(book, None, uuid4(), "", "Don't lose this.", "", None, bad)
            for _ in range(2):
                pages.save(book, None, uuid4(), "", "", "", None, PNG)
            text = pages.save(book, None, uuid4(), "", "", "Bring tea.", None, None)
            self.assertFalse(text["image_saved"])
            self.assertEqual(len(pages.search(book, None, "", "all", None, 10, 0)["pages"]), 3)
            self.assertEqual(len(pages.search(book, None, "", "player", None, 10, 0)["pages"]), 2)
            self.assertEqual(pages.search(book, None, "tea", "player", None, 10, 0)["pages"], [])
