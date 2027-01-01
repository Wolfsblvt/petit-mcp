"""A little book to keep: choose pages, keep voices apart, never run page text and hand the file to its owner."""

import asyncio
import base64
from contextlib import redirect_stderr, redirect_stdout
from datetime import UTC, datetime, timedelta
from html.parser import HTMLParser
from io import BytesIO, StringIO
import json
import os
from pathlib import Path
from random import Random
import re
import sys
from tempfile import TemporaryDirectory
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from uuid import UUID, uuid4

from anyio import CancelScope
from cryptography.hazmat.primitives.asymmetric import rsa
import httpx
import jwt
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from mcp.client.streamable_http import streamable_http_client
from PIL import Image
from PIL.PngImagePlugin import PngInfo

from petit_mcp import book, pages, server
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal
from test_journal_pages import GREEN_PNG, PNG

HOSTILE = '</p><script>alert("page")</script><img src=x onerror="alert(1)">'
ROLE = PlanetRole(uid="42", server="fixture")


class Tags(HTMLParser):
    """Collect every element and attribute a browser would build from the file."""

    def __init__(self):
        super().__init__()
        self.tags, self.attributes = [], []

    def handle_starttag(self, tag, attrs):
        self.tags.append(tag)
        self.attributes.extend(name for name, _ in attrs)


def handle(result) -> tuple[dict, str]:
    """What a made file's tool answer tells the assistant, and the handle only the card receives."""
    return result.structuredContent, result.meta["book_id"]


def private_book(*args, **kwargs):
    return asyncio.run(server.make_journal_book(*args, **kwargs))


def detailed_photo() -> bytes:
    """A small, colorful PNG with a synthetic capture note and a much smaller JPEG copy."""
    data = BytesIO()
    metadata = PngInfo()
    metadata.add_text("capture-place", "Private fixture")
    Image.frombytes("RGB", (64, 64), Random(42).randbytes(64 * 64 * 3)).save(data, "PNG", pnginfo=metadata)
    return data.getvalue()


def parsed(html: str) -> Tags:
    tags = Tags()
    tags.feed(html)
    return tags


def originals(journal: Journal, chosen: list[dict]) -> dict[str, bytes]:
    with journal.open() as db:
        return {book.picture_key(picture): pages.book_picture(db, picture)
                for page in chosen for picture in book.book_pictures(page)}


def journal_with_pages(root: Path) -> tuple[Journal, dict[str, str]]:
    journal = Journal(root / "companion.sqlite3")
    saved = {}
    for key, (title, words, note, when, picture, recall) in {
        "bench": ("First sunset", "I moved the bench for the view.", "The bench now faces west.",
                  datetime(2026, 9, 3, 19, 30, tzinfo=UTC), PNG, True),
        "hostile": (HOSTILE, HOSTILE, HOSTILE, datetime(2026, 9, 10, tzinfo=UTC), None, True),
        "agent_only": ("", "", "A quiet note from the assistant.", datetime(2026, 9, 12, tzinfo=UTC), None, True),
        "secret": ("Hidden hollow", "A private landmark.", "", datetime(2026, 9, 15, tzinfo=UTC), GREEN_PNG, False),
        "late": ("Winter lantern", "First snow.", "", datetime(2027, 1, 2, tzinfo=UTC), GREEN_PNG, True),
    }.items():
        entry = uuid4()
        pages.save(journal, ROLE, entry, title, words, note, when, picture, recall=recall,
                   place="River bench" if key == "bench" else None)
        saved[key] = str(entry)
    return journal, saved


class BookRendering(unittest.TestCase):
    def test_postcard_pictures_stay_small_enough_for_a_chat_answer(self):
        busy = BytesIO()
        Image.effect_noise((1200, 900), 60).convert("RGB").save(busy, "JPEG", quality=88)
        self.assertGreater(len(busy.getvalue()), book.CARD_PICTURE_BYTES)
        for count in (1, 2):
            copies = book.card_copies([busy.getvalue()] * count)
            self.assertLessEqual(sum(map(len, copies)), book.CARD_PICTURE_BYTES)
            with Image.open(BytesIO(copies[0])) as picture:
                self.assertGreaterEqual(picture.width, 600)
        self.assertEqual(book.card_copies([b"small"]), [b"small"])

    def test_all_journals_make_one_dated_book_with_scoped_pages_and_every_picture(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
            journal, ids = journal_with_pages(Path(state))
            entry = UUID(ids["bench"])
            pages.save(journal, None, entry, "Kitchen", "A personal page.", "",
                       datetime(2026, 9, 1, tzinfo=UTC), None, pictures_base64=[GREEN_PNG, PNG])
            pages.save(journal, PlanetRole(uid="43", server="fixture"), entry, "Second planet", "A new coast.", "",
                       datetime(2026, 9, 5, tzinfo=UTC), GREEN_PNG)
            journal.tell_planet("42", "fixture", "My island")
            made, book_id = handle(private_book("Mein Herbst", all_journals=True, language="de",
                                                opening_words="Für Mama",
                                                before=datetime(2026, 9, 7, tzinfo=UTC)))
            self.assertEqual([page["scope"] for page in made["pages"]], ["personal", "fixture/42", "fixture/43"])
            self.assertEqual(made["picture_count"], 4)
            html = server.books.file("local", book_id)["text"]
            self.assertEqual(html.count("Für Mama"), 1)
            self.assertIn('<html lang="de">', html)
            for label in ("Persönliches Tagebuch", "My island · Planet 1", "Planet 2"):
                self.assertIn(label, html)
            self.assertNotIn("fixture/42", html)
            self.assertEqual(parsed(html).tags.count("img"), 4)
            self.assertNotIn("Hidden hollow", html)
            self.assertNotIn("also_in", made)
            self.assertEqual([page["title"] for page in handle(private_book("Personal"))[0]["pages"]], ["Kitchen"])
            with self.assertRaisesRegex(book.BookProblem, "more than one journal"):
                private_book("Ambiguous", all_journals=True, pages_in_order=[entry])

    def test_only_exactly_selected_ideas_join_a_book_and_keep_their_status_and_credit(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
            journal, ids = journal_with_pages(Path(state))
            sketch = uuid4()
            pages.save(journal, None, sketch, "Lamp sketch", "Sketch by River. Try a lamp by the bench.", "",
                       datetime(2025, 9, 3, tzinfo=UTC), GREEN_PNG, page_kind="idea")
            pages.save(journal, None, uuid4(), "Garden memory", "The flowers opened by the bench.", "",
                       datetime(2025, 9, 8, tzinfo=UTC), PNG)
            finished = uuid4()
            pages.save(journal, None, finished, "Garden bench", "Build the bench beside the garden.", "",
                       datetime(2025, 9, 4, tzinfo=UTC), None, page_kind="idea_done")
            order = [f"personal:{sketch}", f"fixture/42:{ids['bench']}"]
            made, book_id = handle(private_book("A year by the river", all_journals=True, pages_in_order=order))
            self.assertEqual(made["not_included"], [])
            self.assertEqual([page["reference"] for page in made["pages"]], order)
            self.assertEqual(made["pages"][0]["idea"], "idea")
            self.assertEqual(made["picture_count"], 2)
            html = server.books.file("local", book_id)["text"]
            self.assertIn("First sunset", html)
            self.assertIn("Lamp sketch", html)
            self.assertIn("Sketch by River.", html)
            self.assertIn("<p class=\"when\">Idea</p>", html)
            self.assertIn('<p class="who">Me</p>', html)
            self.assertIn(GREEN_PNG, html)
            self.assertNotIn("Garden bench", html)
            self.assertNotIn("Hidden hollow", html)

            all_pages = private_book("All memories", all_journals=True).structuredContent
            self.assertNotIn("Garden bench", json.dumps(all_pages))
            self.assertNotIn("Lamp sketch", json.dumps(all_pages))
            date_span = private_book("Autumn memories", all_journals=True,
                                     since=datetime(2025, 9, 1, tzinfo=UTC),
                                     before=datetime(2025, 10, 1, tzinfo=UTC)).structuredContent
            self.assertIn("Garden memory", json.dumps(date_span))
            self.assertNotIn("Garden bench", json.dumps(date_span))
            self.assertNotIn("Lamp sketch", json.dumps(date_span))
            with self.assertRaisesRegex(book.BookProblem, "No pages fit"):
                private_book("Empty selection", pages_in_order=[])

            completed, completed_id = handle(private_book("Finished idea", pages_in_order=[finished]))
            self.assertEqual(completed["pages"][0]["idea"], "idea_done")
            self.assertIn("<p class=\"when\">Idea · finished</p>", server.books.file("local", completed_id)["text"])
            german, german_id = handle(private_book("Fertige Idee", pages_in_order=[finished], language="de"))
            self.assertEqual(german["left_out_note"], book.left_out_note("de"))
            self.assertIn("<p class=\"when\">Idee · abgeschlossen</p>", server.books.file("local", german_id)["text"])

    def test_combined_volumes_keep_the_exact_requested_pages_and_check_withdrawal(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
                patch.object(book, "MAX_BOOK_PAGES", 2):
            journal, ids = journal_with_pages(Path(state))
            same = UUID(ids["bench"])
            pages.save(journal, None, same, "Kitchen", "A personal page.", "",
                       datetime(2026, 9, 1, tzinfo=UTC), None)
            plan = private_book("All pages", all_journals=True).structuredContent
            self.assertEqual(plan["status"], "needs_volumes")
            self.assertEqual(sum(volume["page_count"] for volume in plan["volumes"]), plan["page_count"])
            chosen = plan["volumes"][0]["pages_in_order"]
            self.assertEqual(chosen, [f"personal:{same}", f"fixture/42:{same}"])
            pages.save(journal, None, uuid4(), "Newly written old page", "A later addition.", "",
                       datetime(2026, 9, 2, tzinfo=UTC), None)
            made, book_id = handle(private_book("All pages", all_journals=True, pages_in_order=chosen))
            self.assertEqual([page["reference"] for page in made["pages"]], chosen)
            self.assertEqual(server.forget_journal_page(same, ROLE)["status"], "removed")
            with self.assertRaises(book.BookProblem):
                server.books.file("local", book_id)

    def test_phone_and_server_use_the_same_screen_and_print_rules(self):
        source = Path(__file__).resolve().parents[1] / "products/ios/Sources/PlanetCore/JournalAlbum.swift"
        style = source.read_text(encoding="utf-8").split('private static let style = """', 1)[1].split('"""', 1)[0]
        self.assertEqual([line.strip() for line in style.strip().splitlines()],
                         [line.strip() for line in book.STYLE.strip().splitlines()])

    def test_page_text_and_titles_never_become_markup(self):
        with TemporaryDirectory() as state:
            journal, ids = journal_with_pages(Path(state))
            rows = pages.book_rows(journal, ROLE)
            chosen, _ = book.choose(rows, "all")
            html = book.render(HOSTILE, chosen, "all", opening_words=HOSTILE, assistant_words=HOSTILE,
                               assistant_name=HOSTILE, pictures=originals(journal, chosen))
        tags = parsed(html)
        self.assertNotIn("script", tags.tags)
        self.assertFalse([name for name in tags.attributes if name.startswith("on")])
        self.assertEqual(tags.tags.count("img"), 2)
        self.assertIn('content="default-src \'none\'; img-src data:; style-src \'unsafe-inline\'"', html)
        self.assertIn("&lt;script&gt;alert(&quot;page&quot;)&lt;/script&gt;", html)
        sources = [value for line in html.split('src="')[1:] for value in [line.split('"', 1)[0]]]
        self.assertTrue(all(value.startswith("data:image/") for value in sources))

    def test_season_keeps_voices_marked_and_private_pages_out(self):
        with TemporaryDirectory() as state:
            journal, ids = journal_with_pages(Path(state))
            rows = pages.book_rows(journal, ROLE)
            autumn = (datetime(2026, 9, 1, tzinfo=UTC), datetime(2026, 12, 1, tzinfo=UTC))
            chosen, skipped = book.choose(rows, "all", since=autumn[0], before=autumn[1])
            self.assertEqual([page["entry_id"] for page in chosen], [ids["bench"], ids["hostile"], ids["agent_only"]])
            self.assertEqual(skipped, [])
            html = book.render("Our first autumn", chosen, "all", opening_words="For the slow evenings.",
                               assistant_words="I gathered these from your pages.", assistant_name="Claude",
                               pictures=originals(journal, chosen))
            self.assertNotIn("Hidden hollow", html)
            self.assertNotIn("A private landmark", html)
            self.assertIn("Words marked as an assistant’s were written by an AI assistant.", html)
            self.assertIn("Claude · written for this book", html)
            self.assertIn('class="voice assistant"><p class="who">Assistant’s note</p>', html)
            self.assertIn('<p class="who">Me</p><p class="words">I moved the bench for the view.</p>', html)
            self.assertIn('<p class="opening">For the slow evenings.</p>', html)
            self.assertIn("3–12 September 2026", html)
            self.assertIn("River bench", html)

            mine, skipped = book.choose(rows, "player", since=autumn[0], before=autumn[1])
            self.assertEqual(skipped, [ids["agent_only"]])
            self.assertNotIn("The bench now faces west",
                             book.render("Mine", mine, "player", pictures=originals(journal, mine)))

            ordered, skipped = book.choose(rows, "all", order=[
                ids["late"], ids["secret"], ids["bench"], ids["late"]], leave_out=[ids["bench"]])
            self.assertEqual([page["entry_id"] for page in ordered], [ids["late"]])
            self.assertEqual(skipped, [ids["secret"], ids["bench"]])
            with self.assertRaises(book.BookProblem):
                book.choose(rows, "all", since=datetime(2030, 1, 1, tzinfo=UTC))

    def test_last_words_fit_whoever_receives_the_book(self):
        with TemporaryDirectory() as state:
            journal, ids = journal_with_pages(Path(state))
            rows = pages.book_rows(journal, ROLE)
            noted, _ = book.choose(rows, "all", order=[ids["bench"], ids["agent_only"]])
            own = [page | {"agent_note": ""} for page in noted[:1]]
            for language, marked, print_hint in (("en", "written by an AI assistant", "tap Share, then Print"),
                                                 ("de", "hat ein KI-Assistent geschrieben", "am Handy auf „Teilen“")):
                def ending(chosen, voice="all", **options):
                    html = book.render("Winter", chosen, voice, language=language, pictures=originals(journal, chosen), **options)
                    return html[html.index('<footer class="colophon">'):]

                self.assertIn(marked, ending(noted))
                self.assertIn(marked, ending(own, assistant_words="Gathered for you."))
                for last in (ending(own), ending(own, "player"), ending(noted[:1], "player")):
                    self.assertNotIn(marked, last)
                    self.assertIn(print_hint, last)
                    self.assertNotRegex(last, r"\b(your|yours|dir|deine[mnrs]?)\b")

    def test_dates_follow_the_players_time_zone(self):
        with TemporaryDirectory() as state:
            journal = Journal(Path(state) / "companion.sqlite3")
            pages.save(journal, None, uuid4(), "Midnight swim", "Late.", "", datetime(2026, 9, 3, 23, 30, tzinfo=UTC), None)
            rows = pages.book_rows(journal, None)
        chosen, _ = book.choose(rows, "all")
        self.assertIn("3 September 2026", book.render("Swim", chosen, "all"))
        self.assertIn("4 September 2026", book.render("Swim", chosen, "all", zone=book.time_zone("Europe/Berlin")))
        with self.assertRaises(book.BookProblem):
            book.time_zone("Mars/Olympus")

    def test_postcard_carries_pictures_and_caption_only(self):
        with TemporaryDirectory() as state:
            journal, ids = journal_with_pages(Path(state))
            rows = pages.book_rows(journal, ROLE)
            shelf = book.Shelf()
            selection = book.select_postcard(rows, [UUID(ids["bench"]), UUID(ids["late"])])
            made = book.make_postcard(selection, originals(journal, selection.pages), shelf, "local",
                                      caption="Wish you were here " + HOSTILE, reply_caption="Write back soon",
                                      language="de")
            html = shelf.file("local", made["book_id"])["text"]
            answer = shelf.result("local", made)
            self.assertEqual(answer.structuredContent["file_name"], "Postkarte.html")
            self.assertEqual(answer.structuredContent["language"], "de")
            self.assertNotIn("postcard_preview", answer.structuredContent)
            preview = answer.meta["postcard_preview"]
            self.assertEqual(preview["caption"], "Wish you were here " + HOSTILE)
            self.assertEqual(preview["pictures"], re.findall(r'src="data:image/jpeg;base64,([^"]+)"', html))
            self.assertIn("Write back soon", html)
            self.assertNotIn("Write back soon", json.dumps(preview))
            self.assertEqual(parsed(html).tags.count("img"), 2)
            self.assertNotIn("script", parsed(html).tags)
            for detail in ("River bench", "bench for the view", "faces west", "2026"):
                self.assertNotIn(detail, html)
            for wrong in ([ids["hostile"]], [ids["secret"]], [ids["bench"], ids["late"], ids["bench"], ids["agent_only"]]):
                with self.assertRaises(book.BookProblem):
                    book.select_postcard(rows, [UUID(entry_id) for entry_id in wrong])

    def test_a_greeting_card_needs_words_but_no_picture(self):
        shelf = book.Shelf()
        chosen = book.select_postcard([], [])
        made = book.make_postcard(chosen, {}, shelf, "local", caption="Happy birthday, Mia! " + HOSTILE)
        page = parsed(shelf.file("local", made["book_id"])["text"])
        self.assertEqual((made["picture_count"], page.tags.count("img"), page.tags.count("script")), (0, 0, 0))
        with self.assertRaises(book.BookProblem):
            book.make_postcard(chosen, {}, shelf, "local", caption="  ")

    def test_a_postcard_picture_is_a_new_upright_copy_without_where_and_when(self):
        sideways = Image.new("RGB", (40, 20), "#4f6f57")
        details = Image.Exif()
        details[0x0112] = 6  # shown rotated a quarter turn
        details[0x0132] = "2026:09:03 19:30:00"
        details[0x8825] = {1: "N", 2: (52.0, 31.0, 12.0), 3: "E", 4: (13.0, 24.0, 5.0)}
        photo = BytesIO()
        sideways.save(photo, "JPEG", exif=details, comment=b"taken at the secret hollow")
        graphic = Image.new("RGB", (30, 30), "white")
        meta = PngInfo()
        meta.add_text("Comment", "taken at the secret hollow")
        flat = BytesIO()
        graphic.save(flat, "PNG", pnginfo=meta)
        self.assertIn(b"secret hollow", flat.getvalue())
        self.assertIn(b"secret hollow", photo.getvalue())
        with TemporaryDirectory() as state:
            journal = Journal(Path(state) / "companion.sqlite3")
            first, second = uuid4(), uuid4()
            for entry, data in ((first, photo.getvalue()), (second, flat.getvalue())):
                pages.save(journal, ROLE, entry, "Picture", "", "", None, base64.b64encode(data).decode())
            shelf = book.Shelf()
            selection = book.select_postcard(pages.book_rows(journal, ROLE), [first, second])
            made = book.make_postcard(selection, originals(journal, selection.pages), shelf, "local", caption="Hi")
            html = shelf.file("local", made["book_id"])["text"]
            sent = [base64.b64decode(url.split(",", 1)[1]) for url in re.findall(r'src="(data:image/jpeg;base64,[^"]+)"', html)]
            self.assertEqual(len(sent), 2)
            for data in sent:
                self.assertNotIn(b"Exif", data)
                self.assertNotIn(b"secret hollow", data)
                self.assertNotIn(b"2026:09", data)
            with Image.open(BytesIO(sent[0])) as upright:
                self.assertEqual(upright.size, (20, 40))
                self.assertFalse(upright.getexif())
            # The player's own book keeps the original bytes, details and all.
            selection = book.select_book(pages.book_rows(journal, ROLE), "all")
            kept = book.make_book(selection, originals(journal, selection.pages), shelf, "local", title="Mine")
            self.assertIn(base64.b64encode(photo.getvalue()).decode(), shelf.file("local", kept["book_id"])["text"])

    def test_a_large_picture_is_made_smaller_for_a_postcard(self):
        big = BytesIO()
        Image.new("RGB", (3000, 2000), "#b5543a").save(big, "JPEG")
        with Image.open(BytesIO(book.prepared_copy(big.getvalue()))) as copy:
            self.assertEqual(copy.size, (1200, 800))
        with self.assertRaises(book.BookProblem):
            book.prepared_copy(b"not a picture")
        with patch.object(book, "MAX_POSTCARD_SOURCE_PIXELS", 100), self.assertRaises(book.BookProblem):
            book.prepared_copy(big.getvalue())

    def test_pages_and_stored_sizes_come_before_any_picture(self):
        with TemporaryDirectory() as state:
            journal, ids = journal_with_pages(Path(state))
            rows = pages.book_rows(journal, ROLE)
            self.assertTrue(all("image" not in row for row in rows))
            self.assertEqual({row["entry_id"]: row["image_size"] for row in rows if row["image_size"]},
                             {ids["bench"]: len(base64.b64decode(PNG)), ids["late"]: len(base64.b64decode(GREEN_PNG))})
            heavy = [{**row, "image_size": 30 * 1024 * 1024 if row["image_size"] else 0} for row in rows]
            selection = book.select_book(heavy, "all")
            self.assertEqual(book.BookDraft(selection, "Autumn", "all", "", "", "").picture_mode(), "copies")
            # Only the chosen pages' pictures are loaded: the one in the span, not the one outside it.
            with patch.object(pages, "book_picture", wraps=pages.book_picture) as loaded, \
                    patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
                private_book("Autumn", planet=ROLE, since=datetime(2026, 9, 1, tzinfo=UTC),
                             before=datetime(2026, 12, 1, tzinfo=UTC))
            self.assertEqual([call.args[1]["entry_id"] for call in loaded.call_args_list], [ids["bench"]])

    def test_a_large_book_uses_print_copies_and_marks_a_bad_picture(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
            journal = Journal(Path(state) / "companion.sqlite3")
            photo = detailed_photo()
            corrupt = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" + b"\x00" * 100 + b"IEND\xaeB\x60\x82"
            for day, (image, recall) in enumerate(((photo, True), (corrupt, True), (photo, False)), 1):
                pages.save(journal, None, uuid4(), f"Picture {day}", "A memory", "",
                           datetime(2026, 9, day, tzinfo=UTC), base64.b64encode(image).decode(), recall=recall)
            original, original_id = handle(private_book("Autumn"))
            self.assertEqual(original["picture_mode"], "originals")
            self.assertIn(base64.b64encode(photo).decode(), server.books.file("local", original_id)["text"])
            with patch.object(book, "MAX_BOOK_BYTES", 16 * 1024):
                made, book_id = handle(private_book("Autumn"))
            self.assertEqual((made["page_count"], made["picture_count"], made["pictures_unavailable"]), (2, 1, 1))
            self.assertEqual(made["picture_mode"], "print_copies")
            self.assertIn(book.BOOK_COPIES_NOTE, made["handover"])
            html = server.books.file("local", book_id)["text"]
            self.assertIn("The pictures are print copies.", html)
            self.assertIn(book.PICTURE_UNAVAILABLE, html)
            self.assertNotIn("Picture 3", html)
            [encoded] = re.findall(r'data:image/jpeg;base64,([^"]+)', html)
            with Image.open(BytesIO(base64.b64decode(encoded))) as picture:
                self.assertEqual(picture.size, (64, 64))
                self.assertNotIn("capture-place", picture.info)

    def test_each_suggested_volume_can_be_made_without_changing_the_selection(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
            journal = Journal(Path(state) / "companion.sqlite3")
            # Cover overlapping calendar dates and an explicit order, where guessing a date range would repeat pages.
            entries = [uuid4() for _ in range(3)]
            for number, entry in enumerate(entries):
                pages.save(journal, None, entry, f"Memory {number}", "é" * 2000, "",
                           datetime(2026, 9, 1, 12, number, tzinfo=UTC), None)
            idea = uuid4()
            pages.save(journal, None, idea, "Garden sketch", "Keep this idea in order.", "",
                       datetime(2026, 9, 1, 12, 4, tzinfo=UTC), None, page_kind="idea")
            selected = [entries[2], idea, entries[1], entries[0]]
            with patch.object(book, "MAX_BOOK_BYTES", 12 * 1024):
                plan = private_book("Full year", pages_in_order=selected).structuredContent
                self.assertEqual(plan["status"], "needs_volumes")
                all_pages = []
                for volume in plan["volumes"]:
                    self.assertEqual(volume["dates"], "1 September 2026")
                    made, _ = handle(private_book("Full year", pages_in_order=selected,
                                                  first_page=UUID(volume["first_page"]), last_page=UUID(volume["last_page"])))
                    self.assertEqual(made["page_count"], volume["page_count"])
                    self.assertLessEqual(made["bytes"], book.MAX_BOOK_BYTES)
                    all_pages.extend(page["entry_id"] for page in made["pages"])
                self.assertEqual(all_pages, list(map(str, selected)))
                self.assertEqual(all_pages.count(str(idea)), 1)
                with self.assertRaises(book.BookProblem) as refused:
                    private_book("Full year", first_page=uuid4())
                self.assertEqual(str(refused.exception), book.VOLUME_CHANGED)

    def test_local_book_writes_all_numbered_volumes_in_one_command(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            _, ids = journal_with_pages(root)
            output = root / "First year.html"
            arguments = ["--state-dir", state, "--uid", "42", "--server", "fixture", "--title", "First year",
                         "--out", str(output), "--include-private"]
            with patch.object(book, "MAX_BOOK_PAGES", 2), redirect_stdout(StringIO()) as printed:
                book.main(arguments)
            receipt = json.loads(printed.getvalue())
            self.assertEqual(receipt["page_count"], 5)
            self.assertEqual([volume["page_count"] for volume in receipt["volumes"]], [2, 2, 1])
            targets = [Path(volume["file"]) for volume in receipt["volumes"]]
            self.assertEqual(targets, [root / "First year 1.html", root / "First year 2.html", root / "First year 3.html"])
            contents = [target.read_text(encoding="utf-8") for target in targets]
            self.assertEqual(sum(content.count('<article id="page-') for content in contents), 5)
            self.assertIn("Hidden hollow", "".join(contents))
            with patch.object(book, "MAX_BOOK_PAGES", 2), redirect_stdout(StringIO()), redirect_stderr(StringIO()), \
                    self.assertRaises(SystemExit):
                book.main(arguments)

    def test_local_book_can_select_one_idea_by_exact_page_id(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            journal, _ = journal_with_pages(root)
            idea = uuid4()
            pages.save(journal, None, idea, "Garden sketch", "Try a bench by the flowers.", "",
                       datetime(2026, 9, 4, tzinfo=UTC), GREEN_PNG, page_kind="idea")
            output = root / "Garden.html"
            with redirect_stdout(StringIO()):
                book.main(["--state-dir", state, "--title", "Garden", "--out", str(output), "--page", str(idea)])
            html = output.read_text(encoding="utf-8")
            self.assertIn("Garden sketch", html)
            self.assertIn("<p class=\"when\">Idea</p>", html)
            self.assertNotIn("First sunset", html)

    def test_local_book_uses_server_print_copies_when_originals_do_not_fit(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            journal_with_pages(root)
            output = root / "First year.html"
            arguments = ["--state-dir", state, "--uid", "42", "--server", "fixture", "--title", "First year",
                         "--out", str(output), "--include-private"]
            original_rows = pages.book_rows

            def large_stored_pictures(journal, planet, *, include_private=False, include_ideas=False):
                rows = original_rows(journal, planet, include_private=include_private, include_ideas=include_ideas)
                return [{**row, "image_size": 20 * 1024} if row.get("image_size") else row for row in rows]

            with patch.object(book, "MAX_BOOK_BYTES", 24 * 1024), \
                    patch.object(pages, "book_rows", side_effect=large_stored_pictures), \
                    redirect_stdout(StringIO()) as printed:
                book.main(arguments)
            receipt = json.loads(printed.getvalue())
            self.assertEqual(receipt["volume_count"], 1)
            self.assertEqual(receipt["volumes"][0]["picture_mode"], "print_copies")
            html = output.read_text(encoding="utf-8")
            self.assertIn("The pictures are print copies.", html)
            self.assertNotIn(PNG, html)

    def test_local_volume_publication_removes_earlier_outputs_when_a_later_name_exists(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            _, _ = journal_with_pages(root)
            second = root / "First year 2.html"
            second.write_text("keep this", encoding="utf-8")
            output = root / "First year.html"
            arguments = ["--state-dir", state, "--uid", "42", "--server", "fixture", "--title", "First year",
                         "--out", str(output)]
            with patch.object(book, "MAX_BOOK_PAGES", 2), redirect_stdout(StringIO()), redirect_stderr(StringIO()), \
                    self.assertRaises(SystemExit):
                book.main(arguments)
            self.assertFalse((root / "First year 1.html").exists())
            self.assertEqual(second.read_text(encoding="utf-8"), "keep this")
            self.assertEqual({path.name for path in root.iterdir()}, {"companion.sqlite3", "First year 2.html"})

    def test_a_small_book_gives_each_print_copy_more_room_than_a_full_one(self):
        def budget(count):
            rows = [{"entry_id": str(uuid4()), "title": "Dusk", "place": None, "player_text": "A memory", "agent_note": "",
                     "correction": "", "happened_at": None, "recorded_at": "2026-09-01T00:00:00+00:00", "recall": True,
                     "image_size": 2 * 1024 * 1024, "image_format": "png"} for _ in range(count)]
            draft = book.BookDraft(book.Selection(rows, []), "Year", "all", "", "", "")
            self.assertEqual(draft.picture_mode(), "copies")
            return draft.copy_budget

        self.assertGreater(budget(30), 900 * 1024)
        self.assertGreaterEqual(budget(book.MAX_BOOK_PAGES), book.BOOK_COPY_BYTES)

    def test_a_long_book_lists_a_few_pages_for_the_assistant_and_all_for_the_card(self):
        listed = [{"entry_id": str(number)} for number in range(book.PAGES_LISTED + 5)]
        result = book.Shelf().result("local", {"book_id": "handle", "page_count": len(listed), "pages": list(listed)})
        self.assertEqual(result.structuredContent["pages"], listed[:book.PAGES_LISTED])
        self.assertEqual(result.structuredContent["pages_not_listed"], 5)
        self.assertEqual(result.meta["pages"], listed)

    def test_a_book_says_which_other_journal_holds_pages_it_leaves_out(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
            journal, ids = journal_with_pages(Path(state))
            pages.save(journal, None, uuid4(), "Kitchen", "A personal page.", "", datetime(2026, 9, 5, tzinfo=UTC), None)
            made = private_book("Everything").structuredContent
            self.assertEqual(made["page_count"], 1)
            # The page kept just for the player is neither counted nor mentioned.
            self.assertEqual(made["also_in"], [{"planet": ROLE.model_dump(), "matching_pages": 4}])
            self.assertNotIn("also_in", private_book("One", planet=ROLE, pages_in_order=[ids["bench"]]).structuredContent)

    def test_a_waiting_file_belongs_to_its_owner_and_a_link_opens_once(self):
        shelf = book.Shelf()
        made = shelf.put(("issuer", "alice"), "Our autumn.html", "<p>book</p>")
        with self.assertRaises(book.BookProblem):
            shelf.file(("issuer", "bob"), made["book_id"])
        with self.assertRaises(book.BookProblem):
            shelf.link(("issuer", "bob"), made["book_id"])
        self.assertEqual(shelf.link(("issuer", "alice"), made["book_id"])["status"], "no_link")
        shelf.public_base = "https://community.example.test/books/"
        link = shelf.link(("issuer", "alice"), made["book_id"])
        ticket = link["url"].rsplit("/", 1)[1]
        # A link check, preview or download manager may ask with HEAD first. That must not spend the player's one fetch.
        checked = book.download_response(shelf, ticket, head=True)
        self.assertEqual((checked.status_code, checked.body, checked.headers["content-length"]), (200, b"", "11"))
        self.assertIn("attachment;", checked.headers["content-disposition"])
        self.assertEqual(book.download_response(shelf, "guess", head=True).status_code, 404)
        first = book.download_response(shelf, ticket)
        self.assertEqual(first.status_code, 200)
        self.assertEqual(first.body, b"<p>book</p>")
        self.assertIn("attachment;", first.headers["content-disposition"])
        self.assertIn("filename*=UTF-8''Our%20autumn.html", first.headers["content-disposition"])
        self.assertEqual(first.headers["cache-control"], "no-store")
        self.assertEqual(book.download_response(shelf, ticket).status_code, 404)
        self.assertEqual(book.download_response(shelf, ticket, head=True).status_code, 404)
        self.assertEqual(book.download_response(shelf, "guess").status_code, 404)
        expiring = book.Shelf(keep_for=-1)
        gone = expiring.put("local", "x.html", "x")
        with self.assertRaises(book.BookProblem):
            expiring.file("local", gone["book_id"])

    def test_a_file_made_while_a_page_was_taken_back_is_never_kept(self):
        alice, bob = ("issuer", "alice"), ("issuer", "bob")
        shelf = book.Shelf()
        entry = str(uuid4())
        page = (pages.scope(ROLE), entry)
        other = ("personal", entry)
        began = shelf.begin()
        shelf.drop(bob, [page])
        shelf.drop(alice, [other])
        self.assertIn("book_id", shelf.put(alice, "fine.html", "<p>fine</p>", [page], since=began))
        shelf.drop(alice, [(page[0], entry.upper())])
        with self.assertRaises(book.BookProblem) as refused:
            shelf.put(alice, "taken.html", "<p>taken</p>", [page], since=began)
        self.assertEqual(refused.exception.args[0], book.CHANGED)
        # Clearing everything also refuses a file in the making, whatever pages it holds.
        later = shelf.begin()
        shelf.drop(alice)
        with self.assertRaises(book.BookProblem):
            shelf.put(alice, "cleared.html", "<p>x</p>", [other], since=later)
        # A file begun after the withdrawal is unaffected.
        self.assertIn("book_id", shelf.put(alice, "new.html", "<p>new</p>", [page], since=shelf.begin()))

    def test_the_assistant_is_told_plainly_how_the_player_gets_the_file(self):
        made = {"book_id": "handle", "file_name": "x.html", "title": "x"}
        hosted = book.Shelf()
        hosted.public_base = "https://community.example.test/books/"
        saying = hosted.result(("issuer", "alice"), dict(made))
        about = saying.structuredContent["handover"]
        self.assertEqual(saying.meta, {"book_id": "handle"})
        self.assertNotIn("download_link", saying.structuredContent)
        self.assertNotIn("handle", json.dumps(saying.structuredContent))
        self.assertIn("only through the card", about)
        self.assertIn("no card", about.lower())
        self.assertEqual(hosted.links, {})
        self.assertEqual(json.loads(saying.content[0].text), saying.structuredContent)
        local = book.Shelf().result("local", {**made, "saved_to": "/home/me/books/x.html"})
        self.assertIn("/home/me/books/x.html", local.structuredContent["handover"])

    def test_each_player_has_their_own_share_of_the_waiting_space(self):
        alice, bob = ("issuer", "alice"), ("issuer", "bob")
        shelf = book.Shelf(max_bytes=100, max_bytes_each=40)
        bobs = shelf.put(bob, "bob.html", "b" * 30)
        first = shelf.put(alice, "one.html", "a" * 30)
        second = shelf.put(alice, "two.html", "a" * 30)
        with self.assertRaises(book.BookProblem):
            shelf.file(alice, first["book_id"])
        self.assertEqual(shelf.file(alice, second["book_id"])["bytes"], 30)
        self.assertEqual(shelf.file(bob, bobs["book_id"])["bytes"], 30)
        # A full shelf asks the newcomer to wait. It never discards someone else's file.
        crowded = book.Shelf(max_bytes=60, max_bytes_each=40)
        crowded.put(alice, "a.html", "a" * 30)
        crowded.put(bob, "b.html", "b" * 30)
        with self.assertRaises(book.BookProblem) as full:
            crowded.put(("issuer", "carol"), "c.html", "c" * 30)
        self.assertIn("Try again", str(full.exception))
        self.assertEqual(len(crowded.books), 2)
        with self.assertRaises(book.BookProblem):
            book.Shelf(max_bytes_each=10).put(alice, "big.html", "x" * 11)

    def test_a_page_taken_back_takes_back_the_files_and_links_that_hold_it(self):
        shelf = book.Shelf()
        shelf.public_base = "https://community.example.test/books/"
        alice, bob = ("issuer", "alice"), ("issuer", "bob")
        entry = str(uuid4()).upper()
        page = (pages.scope(ROLE), entry)
        holding = shelf.put(alice, "has.html", "x", [page])
        other = shelf.put(alice, "other.html", "y", [("personal", entry)])
        bobs = shelf.put(bob, "bobs.html", "z", [page])
        ticket = shelf.link(alice, holding["book_id"])["url"].rsplit("/", 1)[1]
        shelf.drop(alice, [(page[0], entry.lower())])
        self.assertEqual(book.download_response(shelf, ticket).status_code, 404)
        for owner, made in ((alice, holding),):
            with self.assertRaises(book.BookProblem):
                shelf.file(owner, made["book_id"])
        self.assertEqual(shelf.file(alice, other["book_id"])["status"], "ready")
        self.assertEqual(shelf.file(bob, bobs["book_id"])["status"], "ready")
        shelf.drop(alice)
        with self.assertRaises(book.BookProblem):
            shelf.file(alice, other["book_id"])
        self.assertEqual(shelf.file(bob, bobs["book_id"])["status"], "ready")

    def test_both_introductions_lead_to_the_book_in_the_part_assistants_receive(self):
        from petit_mcp import community

        self.assertIs(community.PLAYER_QUESTIONS, server.PLAYER_QUESTIONS)
        for tool in ("make_journal_book", "make_journal_postcard"):
            self.assertIn(tool, server.instructions[:3500])
        self.assertIn("something I could keep", server.instructions[:3500])

    def test_file_names_travel_safely(self):
        self.assertEqual(book.file_name("Our first season"), "Our first season.html")
        self.assertEqual(book.file_name('../../etc/"passwd"'), "etc passwd.html")
        self.assertEqual(book.file_name("///"), "Planet journal.html")
        self.assertEqual(book.file_name("Été à la mer"), "Été à la mer.html")
        self.assertIn('filename="Ete a la mer.html"', book.content_disposition("Été à la mer.html"))

    def test_local_player_can_include_their_own_private_pages(self):
        with TemporaryDirectory() as state:
            root = Path(state)
            _, ids = journal_with_pages(root)
            out = root / "book.html"
            args = ["--state-dir", state, "--uid", "42", "--server", "fixture", "--title", "Everything", "--out", str(out)]
            with redirect_stdout(StringIO()) as output:
                book.main([*args, "--include-private", "--leave-out", ids["hostile"]])
            receipt = json.loads(output.getvalue())
            html = out.read_text(encoding="utf-8")
            self.assertEqual(receipt["page_count"], 4)
            self.assertIn("Hidden hollow", html)
            self.assertIn("Just for me", html)
            self.assertEqual(oct(out.stat().st_mode & 0o777), "0o600")
            with redirect_stdout(StringIO()), redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                book.main(args)


class MakingBound(unittest.IsolatedAsyncioTestCase):
    async def test_only_so_many_files_are_made_at_once_and_the_rest_wait_their_turn(self):
        self.assertIn(book.MAKING_AT_ONCE, (1, 2))
        making = book.Making()
        running = peak = finished = 0

        async def make():
            nonlocal running, peak, finished
            async with making.turn():
                running += 1
                peak = max(peak, running)
                await asyncio.sleep(0.01)
                running -= 1
                finished += 1

        await asyncio.gather(*(make() for _ in range(6)))
        self.assertEqual((peak, finished), (book.MAKING_AT_ONCE, 6))
        # A failed turn gives its place back.
        with self.assertRaises(RuntimeError):
            async with making.turn():
                raise RuntimeError("one file failed")
        await asyncio.wait_for(make(), 1)

    async def test_cancelled_turn_holds_its_slot_until_the_running_thread_stops(self):
        making = book.Making()
        started = asyncio.Event()
        release = threading.Event()
        loop = asyncio.get_running_loop()
        next_turn = asyncio.Event()
        scope = CancelScope()

        def decoding():
            loop.call_soon_threadsafe(started.set)
            release.wait(5)

        async def make():
            with scope:
                async with making.turn():
                    await making.run(decoding)

        async def wait_for_turn():
            async with making.turn():
                next_turn.set()

        task = asyncio.create_task(make())
        await asyncio.wait_for(started.wait(), 1)
        scope.cancel()
        waiting = asyncio.create_task(wait_for_turn())
        try:
            await asyncio.sleep(0)
            self.assertFalse(next_turn.is_set())
        finally:
            release.set()
        await task
        self.assertTrue(scope.cancelled_caught)
        await asyncio.wait_for(waiting, 1)


class PrivateServerBook(unittest.IsolatedAsyncioTestCase):
    async def test_explicit_idea_book_export_works_in_a_fresh_stdio_process(self):
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.stdio"],
                                           env={"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""})
            entry_id = str(uuid4())
            memory_id = str(uuid4())
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                saved = await client.call_tool("remember_journal_page", {
                    "entry_id": entry_id, "title": "Garden sketch", "place": "Beside the garden",
                    "happened_at": "2025-09-03T10:00:00Z", "player_text": "Try a little bench here.",
                    "page_kind": "idea", "image_base64": GREEN_PNG})
                self.assertFalse(saved.isError, saved.content)
                memory = await client.call_tool("remember_journal_page", {
                    "entry_id": memory_id, "title": "Garden memory", "place": "Beside the garden",
                    "happened_at": "2025-09-10T10:00:00Z", "player_text": "The first flowers opened."})
                self.assertFalse(memory.isError, memory.content)

            # The next server process must recover the exact idea from the journal on disk.
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                empty = await client.call_tool("make_journal_book", {"title": "Empty selection", "pages_in_order": []})
                self.assertTrue(empty.isError)
                year = await client.call_tool("make_journal_book", {
                    "title": "The garden year", "since": "2025-01-01T00:00:00Z", "before": "2026-01-01T00:00:00Z"})
                self.assertFalse(year.isError, year.content)
                self.assertEqual([page["entry_id"] for page in year.structuredContent["pages"]], [memory_id])
                year_file = await client.call_tool("get_journal_book_file", {"book_id": year.meta["book_id"]})
                self.assertNotIn("Garden sketch", year_file.structuredContent["text"])

                search = await client.call_tool("search_journal_pages", {"query": "garden sketch", "ideas_only": True})
                self.assertFalse(search.isError, search.content)
                matches = search.structuredContent["pages"]
                self.assertEqual([page["entry_id"] for page in matches], [entry_id])
                made = await client.call_tool("make_journal_book", {
                    "title": "Beside the garden", "pages_in_order": [matches[0]["entry_id"]]})
                self.assertFalse(made.isError, made.content)
                result = made.structuredContent
                self.assertEqual(result["pages"][0]["idea"], "idea")
                fetched = await client.call_tool("get_journal_book_file", {"book_id": made.meta["book_id"]})
                self.assertFalse(fetched.isError, fetched.content)
                html = fetched.structuredContent["text"]
                self.assertIn("Garden sketch", html)
                self.assertIn("<p class=\"when\">Idea</p>", html)
                self.assertIn('<p class="who">Me</p>', html)
                self.assertIn(GREEN_PNG, html)

    async def test_book_reaches_the_admitted_player_through_card_or_access_protected_link(self):
        from petit_mcp.remote import Settings, application

        settings = Settings("fixture-team", "fixture-app", "player@example.test", "https://planet.example.test/mcp")
        signing = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=signing.public_key()))
        # The private origin shares one FastMCP instance, whose session manager runs once per process.
        # A fresh manager keeps this test independent of test_remote's run.
        fresh = patch.object(server.mcp, "_session_manager", None)
        fresh.start()
        self.addCleanup(fresh.stop)
        app = application(settings, keys)
        claims = {"iss": settings.issuer, "sub": "fixture", "aud": settings.audience,
                  "exp": datetime.now(UTC) + timedelta(minutes=5), "email": settings.email}
        admitted = {"Cf-Access-Jwt-Assertion": jwt.encode(claims, signing, algorithm="RS256")}
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state, "PETIT_HOYOLAB_SESSION": ""}):
            journal, ids = journal_with_pages(Path(state))
            personal = uuid4()
            pages.save(journal, None, personal, "Kitchen", "A personal page.", "",
                       datetime(2026, 9, 1, tzinfo=UTC), None)
            async with app.app.router.lifespan_context(app.app), httpx.AsyncClient(
                    transport=httpx.ASGITransport(app=app), base_url="https://planet.example.test",
                    headers={"Accept": "application/json, text/event-stream", **admitted}) as client:
                async with streamable_http_client(settings.public_url, http_client=client) as (read, write, _), \
                        ClientSession(read, write) as session:
                    await session.initialize()
                    tools = {tool.name: tool for tool in (await session.list_tools()).tools}
                    maker = tools["make_journal_book"]
                    self.assertEqual(tools["get_journal_book_file"].meta, pages.APP_ACTION_META)
                    card, = (await session.read_resource(maker.meta["ui"]["resourceUri"])).contents
                    self.assertIn('"ui/download-file"', card.text)
                    self.assertIn('id="book-save"', card.text)
                    combined = await session.call_tool("make_journal_book", {
                        "title": "Together", "all_journals": True,
                        "pages_in_order": [f"personal:{personal}", f"fixture/42:{ids['bench']}"]})
                    self.assertFalse(combined.isError, combined.content)
                    self.assertEqual([page["title"] for page in combined.structuredContent["pages"]],
                                     ["Kitchen", "First sunset"])
                    self.assertTrue(combined.structuredContent["download_link"].startswith(
                        "https://planet.example.test/mcp/books/"))
                    made = await session.call_tool("make_journal_book", {
                        "title": "Our first autumn", "planet": ROLE.model_dump(), "since": "2026-09-01T00:00:00+00:00",
                        "before": "2026-12-01T00:00:00+00:00", "opening_words": "For the slow evenings."})
                    self.assertFalse(made.isError, made.content)
                    result, book_id = handle(made)
                    self.assertEqual((result["page_count"], result["picture_count"]), (3, 1))
                    self.assertNotIn("saved_to", result)
                    self.assertNotIn("<html", json.dumps(result))
                    self.assertNotIn("Hidden hollow", json.dumps(result))
                    # The handle belongs to the card. The assistant's answer, in either form, carries no way to mint a link.
                    self.assertNotIn(book_id, json.dumps(result) + json.dumps([block.model_dump() for block in made.content]))
                    self.assertNotIn("book_id", result)
                    # A player whose client shows no card gets the Access-guarded link in the assistant's own answer.
                    handed = result["download_link"]
                    self.assertTrue(handed.startswith("https://planet.example.test/mcp/books/"))
                    self.assertIn("handover", result)
                    collected = (await session.call_tool("get_journal_book_file", {"book_id": book_id})).structuredContent
                    self.assertEqual(collected["sha256"], result["sha256"])
                    # The file travels once, in the structured answer the card reads, not again as text.
                    answer = await session.call_tool("get_journal_book_file", {"book_id": book_id})
                    self.assertNotIn("slow evenings", "".join(block.text for block in answer.content))
                    self.assertLess(len(json.dumps([block.model_dump() for block in answer.content])), 400)
                    self.assertIn("For the slow evenings.", collected["text"])
                    link = (await session.call_tool("get_journal_book_link", {"book_id": book_id})).structuredContent
                    self.assertTrue(link["url"].startswith("https://planet.example.test/mcp/books/"))
                    postcard = await session.call_tool("make_journal_postcard", {
                        "picture_pages": [ids["late"]], "caption": "Snow!", "planet": ROLE.model_dump()})
                    self.assertEqual(postcard.structuredContent["kind"], "postcard")
                    self.assertNotIn(postcard.meta["book_id"], json.dumps(postcard.structuredContent))
                    hidden = await session.call_tool("make_journal_postcard", {
                        "picture_pages": [ids["secret"]], "caption": "Hi", "planet": ROLE.model_dump()})
                    self.assertTrue(hidden.isError)
                path = link["url"].removeprefix("https://planet.example.test")
                stranger = await client.get(path, headers={"Cf-Access-Jwt-Assertion": ""})
                self.assertEqual(stranger.status_code, 401)
                # A link check does not spend it.
                self.assertEqual((await client.head(path)).status_code, 200)
                fetched = await client.get(path)
                self.assertEqual(fetched.status_code, 200)
                self.assertEqual(fetched.text, collected["text"])
                self.assertIn('filename="Our first autumn.html"', fetched.headers["content-disposition"])
                self.assertEqual((await client.get(path)).status_code, 404)
                # The link in the assistant's answer is a different ticket for the same file.
                without_card = await client.get(handed.removeprefix("https://planet.example.test"))
                self.assertEqual((without_card.status_code, without_card.text), (200, collected["text"]))

    def test_withdrawing_or_removing_a_page_takes_back_the_file_made_from_it(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
            journal, ids = journal_with_pages(Path(state))
            saved = pages.save(journal, ROLE, uuid4(), "Fresh", "Just saved.", "", datetime(2026, 9, 20, tzinfo=UTC), None)

            def waiting(*page_ids):
                return handle(private_book("Autumn", planet=ROLE, pages_in_order=list(page_ids)))[1]

            def collectable(book_id):
                try:
                    server.get_journal_book_file(book_id)
                except book.BookProblem:
                    return False
                return True

            kept, removed, undone, untouched = (waiting(ids["bench"]), waiting(ids["hostile"]),
                                                waiting(UUID(saved["entry_id"])), waiting(ids["late"]))
            receipt = server.keep_journal_page_private(ids["bench"], datetime.fromisoformat(next(
                row["recorded_at"] for row in pages.book_rows(journal, ROLE) if row["entry_id"] == ids["bench"])),
                                                       "single_player_journal", ROLE)
            self.assertEqual(receipt["status"], "private")
            self.assertFalse(collectable(kept))
            self.assertEqual(server.forget_journal_page(ids["hostile"], ROLE)["status"], "removed")
            self.assertFalse(collectable(removed))
            self.assertEqual(server.undo_journal_save(
                UUID(saved["entry_id"]), UUID(saved["undo_id"]), datetime.fromisoformat(saved["recorded_at"]), ROLE)["status"], "removed")
            self.assertFalse(collectable(undone))
            self.assertTrue(collectable(untouched))

    def test_stdio_companion_also_writes_the_book_beside_the_journal(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
                patch.object(server, "book_folder", Path(state) / "books"):
            _, ids = journal_with_pages(Path(state))
            made = private_book("Winter", planet=ROLE, pages_in_order=[ids["late"]]).structuredContent
            saved = Path(made["saved_to"])
            self.assertEqual(saved.parent, Path(state) / "books")
            self.assertTrue(saved.name.startswith("Winter "))
            self.assertIn("First snow.", saved.read_text(encoding="utf-8"))
            self.assertIn(made["saved_to"], made["handover"])
            self.assertNotIn("download_link", made)

    def test_a_page_withdrawn_while_the_book_is_made_is_not_kept_in_it(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}):
            journal, ids = journal_with_pages(Path(state))
            saved_at = datetime.fromisoformat(next(
                row["recorded_at"] for row in pages.book_rows(journal, ROLE) if row["entry_id"] == ids["bench"]))
            real = book.make_book

            def withdrawing(*args, **kwargs):
                receipt = server.keep_journal_page_private(ids["bench"], saved_at, "single_player_journal", ROLE)
                self.assertEqual(receipt["status"], "private")
                return real(*args, **kwargs)

            waiting = len(server.books.books)
            with patch.object(book, "make_book", withdrawing), self.assertRaises(book.BookProblem) as refused:
                private_book("Autumn", planet=ROLE, pages_in_order=[ids["bench"], ids["late"]])
            self.assertEqual(refused.exception.args[0], book.CHANGED)
            self.assertEqual(len(server.books.books), waiting)
            # Asking again, now without the page that was taken back, works.
            again = private_book("Autumn", planet=ROLE, pages_in_order=[ids["late"]])
            self.assertEqual(again.structuredContent["page_count"], 1)


@unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
class HostedBook(unittest.IsolatedAsyncioTestCase):
    async def test_only_the_owner_collects_a_hosted_book_and_private_pages_stay_out(self):
        from petit_mcp.community import READ, WRITE, CommunityJournal, CommunitySettings, application
        from petit_mcp.owner_journal import OwnerOAuth

        settings = CommunitySettings("https://id.example.test/", "https://id.example.test/keys",
                                     "https://community.example.test/mcp", os.environ["PETIT_TEST_DATABASE_URL"],
                                     private_journal_client_id="owner-client",
                                     owner_oauth=OwnerOAuth("https://id.example.test/authorize", "https://id.example.test/token",
                                                            "https://id.example.test/introspect", "fixture-secret"))
        signing = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=signing.public_key()))
        app = application(settings, keys)
        await CommunityJournal(settings).prepare()

        def token(player):
            claims = {"iss": settings.issuer, "sub": player, "aud": settings.resource, "scope": f"{READ} {WRITE}",
                      "iat": datetime.now(UTC), "jti": str(uuid4()), "client_id": "test-client",
                      "exp": datetime.now(UTC) + timedelta(minutes=5)}
            return jwt.encode(claims, signing, algorithm="RS256", headers={"typ": "at+jwt"})

        alice, bob = token(str(uuid4())), token(str(uuid4()))
        planet = ROLE.model_dump()
        async with app.router.lifespan_context(app), httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="https://community.example.test",
                headers={"Accept": "application/json, text/event-stream"}) as client:
            async def call(access, name, arguments):
                response = await client.post("/mcp", headers={"Authorization": "Bearer " + access}, json={
                    "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}})
                response.raise_for_status()
                return response.json()["result"]

            photo = base64.b64encode(detailed_photo()).decode()
            bench = (await call(alice, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "First sunset", "player_text": "I moved the bench.", "image_base64": photo,
                "happened_at": "2026-09-03T19:30:00+02:00"}))["structuredContent"]
            hidden = (await call(alice, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "Hidden hollow", "player_text": "A private landmark."}))["structuredContent"]
            await call(alice, "keep_journal_page_private", {"entry_id": hidden["entry_id"], "planet": planet,
                "expected_saved_at": hidden["recorded_at"], "expected_storage": "hosted_workspace"})
            await call(bob, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "Bob's garden", "player_text": "Not Alice's."})

            made = await call(alice, "make_journal_book", {"title": "Alice's autumn", "planet": planet,
                                                           "time_zone": "Europe/Berlin"})
            self.assertFalse(made["isError"], made)
            result, handle = made["structuredContent"], made["_meta"]["book_id"]
            self.assertEqual([page["entry_id"] for page in result["pages"]], [bench["entry_id"]])
            self.assertEqual(result["dates"], "3 September 2026")
            # The link is the only credential here, so neither the handle nor a link ever reaches the assistant.
            self.assertNotIn(handle, json.dumps(made["structuredContent"]) + json.dumps(made["content"]))
            self.assertNotIn("download_link", result)
            self.assertIn("only through the card", result["handover"])
            self.assertNotIn("also_in", result)
            await call(alice, "remember_journal_page", {"entry_id": str(uuid4()), "title": "Kitchen",
                                                        "player_text": "A personal page."})
            personal = (await call(alice, "make_journal_book", {"title": "Everything"}))["structuredContent"]
            # Neither the hidden page nor Bob's page is counted.
            self.assertEqual(personal["also_in"], [{"planet": planet, "matching_pages": 1}])
            combined = await call(alice, "make_journal_book", {"title": "One book", "all_journals": True})
            self.assertFalse(combined["isError"], combined)
            combined_id = combined["_meta"]["book_id"]
            self.assertEqual({page["title"] for page in combined["structuredContent"]["pages"]}, {"Kitchen", "First sunset"})
            self.assertNotIn("also_in", combined["structuredContent"])
            self.assertTrue((await call(bob, "get_journal_book_file", {"book_id": combined_id}))["isError"])
            combined_html = (await call(alice, "get_journal_book_file", {"book_id": combined_id}))["structuredContent"]["text"]
            self.assertIn("Personal journal", combined_html)
            self.assertNotIn("Bob's garden", combined_html)
            self.assertNotIn("Hidden hollow", combined_html)
            other = await call(bob, "get_journal_book_file", {"book_id": handle})
            self.assertTrue(other["isError"])
            self.assertTrue((await call(bob, "get_journal_book_link", {"book_id": handle}))["isError"])
            mine = (await call(alice, "get_journal_book_file", {"book_id": handle}))["structuredContent"]
            for absent in ("Hidden hollow", "Bob's garden"):
                self.assertNotIn(absent, mine["text"])
            self.assertIn("tap Share, then Print", mine["text"])
            link = (await call(alice, "get_journal_book_link", {"book_id": handle}))["structuredContent"]
            path = link["url"].removeprefix("https://community.example.test")
            self.assertTrue(path.startswith("/books/"))
            self.assertEqual((await client.head(path)).status_code, 200)
            self.assertEqual((await client.get(path)).text, mine["text"])
            self.assertEqual((await client.get(path)).status_code, 404)

            with patch.object(book, "MAX_BOOK_BYTES", 16 * 1024):
                compact = await call(alice, "make_journal_book", {"title": "Alice's autumn", "planet": planet})
            self.assertFalse(compact["isError"], compact)
            self.assertEqual(compact["structuredContent"]["picture_mode"], "print_copies")
            copied = await call(alice, "get_journal_book_file", {"book_id": compact["_meta"]["book_id"]})
            self.assertIn("The pictures are print copies.", copied["structuredContent"]["text"])
            self.assertNotIn("Hidden hollow", copied["structuredContent"]["text"])

            async def waiting(player, entry):
                made = await call(player, "make_journal_book", {"title": "Mine", "planet": planet,
                                                                "pages_in_order": [entry]})
                return made["_meta"]["book_id"]

            async def collectable(player, book_id):
                return not (await call(player, "get_journal_book_file", {"book_id": book_id}))["isError"]

            garden = (await call(alice, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "Garden", "player_text": "Beans.", "image_base64": GREEN_PNG}))["structuredContent"]
            forgotten, untouched = await waiting(alice, garden["entry_id"]), await waiting(alice, bench["entry_id"])
            bobs_page = (await call(bob, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "Pond", "player_text": "Frogs."}))["structuredContent"]
            bobs_book = await waiting(bob, bobs_page["entry_id"])
            await call(alice, "forget_journal_page", {"entry_id": garden["entry_id"], "planet": planet})
            self.assertFalse(await collectable(alice, forgotten))
            self.assertTrue(await collectable(alice, untouched))
            await call(alice, "keep_journal_page_private", {"entry_id": bench["entry_id"], "planet": planet,
                "expected_saved_at": bench["recorded_at"], "expected_storage": "hosted_workspace"})
            self.assertFalse(await collectable(alice, untouched))
            self.assertTrue(await collectable(bob, bobs_book))
            spare = (await call(alice, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "Spare", "player_text": "Soon cleared."}))["structuredContent"]
            cleared = await waiting(alice, spare["entry_id"])
            summary = await call(alice, "get_workspace", {"include_data_summary": True})
            reviewed = summary.get("structuredContent") or json.loads(summary["content"][0]["text"])
            await call(alice, "clear_workspace_data", {"expected_workspace": reviewed["workspace_id"],
                                                      "reviewed_revision": reviewed["revision"]})
            self.assertFalse(await collectable(alice, cleared))
            self.assertTrue(await collectable(bob, bobs_book))

            # Several players asking at once never make more files together than the server allows.
            running = peak = 0
            guard, real = threading.Lock(), book.make_book

            def slowly(*args, **kwargs):
                nonlocal running, peak
                with guard:
                    running += 1
                    peak = max(peak, running)
                time.sleep(0.05)
                try:
                    return real(*args, **kwargs)
                finally:
                    with guard:
                        running -= 1

            with patch.object(book, "make_book", slowly):
                together = await asyncio.gather(*(call(bob, "make_journal_book", {
                    "title": f"Together {number}", "planet": planet}) for number in range(6)))
            self.assertEqual(peak, book.MAKING_AT_ONCE)
            self.assertEqual([bool(one.get("isError")) for one in together].count(False), 6)

            # A page taken back while a file is being made keeps that file from being shelved.
            held = (await call(alice, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "Pond", "player_text": "Frogs.", "image_base64": photo}))["structuredContent"]

            def withdrawing(*args, **kwargs):
                asyncio.run_coroutine_threadsafe(call(alice, "forget_journal_page", {
                    "entry_id": held["entry_id"], "planet": planet}), loop).result(10)
                return copy(*args, **kwargs)

            loop = asyncio.get_running_loop()
            copy = book.prepared_copy
            with patch.object(book, "MAX_BOOK_BYTES", 16 * 1024), patch.object(book, "prepared_copy", withdrawing):
                refused = await call(alice, "make_journal_book", {"title": "Pond", "planet": planet,
                                                                  "pages_in_order": [held["entry_id"]]})
            self.assertTrue(refused["isError"])


if __name__ == "__main__":
    unittest.main()
