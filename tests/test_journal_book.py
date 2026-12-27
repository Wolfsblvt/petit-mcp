"""A little book to keep: choose pages, keep voices apart, never run page text and hand the file to its owner."""

import base64
from contextlib import redirect_stderr, redirect_stdout
from datetime import UTC, datetime, timedelta
from html.parser import HTMLParser
from io import StringIO
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from uuid import uuid4

from cryptography.hazmat.primitives.asymmetric import rsa
import httpx
import jwt
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client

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


def parsed(html: str) -> Tags:
    tags = Tags()
    tags.feed(html)
    return tags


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
    def test_page_text_and_titles_never_become_markup(self):
        with TemporaryDirectory() as state:
            journal, ids = journal_with_pages(Path(state))
            rows = pages.book_rows(journal, ROLE)
            chosen, _ = book.choose(rows, "all")
            html = book.render(HOSTILE, chosen, "all", opening_words=HOSTILE, assistant_words=HOSTILE,
                               assistant_name=HOSTILE)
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
                               assistant_words="I gathered these from your pages.", assistant_name="Claude")
            self.assertNotIn("Hidden hollow", html)
            self.assertNotIn("A private landmark", html)
            self.assertIn(book.PRIVATE_NOTE, html)
            self.assertIn("Claude · written for this book", html)
            self.assertIn('class="voice assistant"><p class="who">Assistant’s note</p>', html)
            self.assertIn('<p class="who">Me</p><p class="words">I moved the bench for the view.</p>', html)
            self.assertIn('<p class="opening">For the slow evenings.</p>', html)
            self.assertIn("3–12 September 2026", html)
            self.assertIn("River bench", html)

            mine, skipped = book.choose(rows, "player", since=autumn[0], before=autumn[1])
            self.assertEqual(skipped, [ids["agent_only"]])
            self.assertNotIn("The bench now faces west", book.render("Mine", mine, "player"))

            ordered, skipped = book.choose(rows, "all", order=[
                ids["late"], ids["secret"], ids["bench"], ids["late"]], leave_out=[ids["bench"]])
            self.assertEqual([page["entry_id"] for page in ordered], [ids["late"]])
            self.assertEqual(skipped, [ids["secret"], ids["bench"]])
            with self.assertRaises(book.BookProblem):
                book.choose(rows, "all", since=datetime(2030, 1, 1, tzinfo=UTC))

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
            made = book.make_postcard(rows, shelf, "local", pages=[ids["bench"], ids["late"]],
                                      caption="Wish you were here " + HOSTILE)
            html = shelf.file("local", made["book_id"])["text"]
            self.assertEqual(parsed(html).tags.count("img"), 2)
            self.assertNotIn("script", parsed(html).tags)
            for detail in ("River bench", "bench for the view", "faces west", "2026"):
                self.assertNotIn(detail, html)
            for wrong in ([ids["hostile"]], [ids["secret"]], [ids["bench"], ids["late"], ids["bench"], ids["agent_only"]]):
                with self.assertRaises(book.BookProblem):
                    book.make_postcard(rows, shelf, "local", pages=wrong, caption="Hi")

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
        first = book.download_response(shelf, ticket)
        self.assertEqual(first.status_code, 200)
        self.assertEqual(first.body, b"<p>book</p>")
        self.assertIn("attachment;", first.headers["content-disposition"])
        self.assertIn("filename*=UTF-8''Our%20autumn.html", first.headers["content-disposition"])
        self.assertEqual(first.headers["cache-control"], "no-store")
        self.assertEqual(book.download_response(shelf, ticket).status_code, 404)
        self.assertEqual(book.download_response(shelf, "guess").status_code, 404)
        expiring = book.Shelf(keep_for=-1)
        gone = expiring.put("local", "x.html", "x")
        with self.assertRaises(book.BookProblem):
            expiring.file("local", gone["book_id"])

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
            self.assertNotIn(book.PRIVATE_NOTE, html)
            self.assertEqual(oct(out.stat().st_mode & 0o777), "0o600")
            with redirect_stdout(StringIO()), redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                book.main(args)


class PrivateServerBook(unittest.IsolatedAsyncioTestCase):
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
            _, ids = journal_with_pages(Path(state))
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
                    made = await session.call_tool("make_journal_book", {
                        "title": "Our first autumn", "planet": ROLE.model_dump(), "since": "2026-09-01T00:00:00+00:00",
                        "before": "2026-12-01T00:00:00+00:00", "opening_words": "For the slow evenings."})
                    self.assertFalse(made.isError, made.content)
                    result = made.structuredContent
                    self.assertEqual((result["page_count"], result["picture_count"]), (3, 1))
                    self.assertNotIn("saved_to", result)
                    self.assertNotIn("<html", json.dumps(result))
                    self.assertNotIn("Hidden hollow", json.dumps(result))
                    collected = (await session.call_tool("get_journal_book_file", {"book_id": result["book_id"]})).structuredContent
                    self.assertEqual(collected["sha256"], result["sha256"])
                    self.assertIn("For the slow evenings.", collected["text"])
                    link = (await session.call_tool("get_journal_book_link", {"book_id": result["book_id"]})).structuredContent
                    self.assertTrue(link["url"].startswith("https://planet.example.test/mcp/books/"))
                    postcard = await session.call_tool("make_journal_postcard", {
                        "picture_pages": [ids["late"]], "caption": "Snow!", "planet": ROLE.model_dump()})
                    self.assertEqual(postcard.structuredContent["kind"], "postcard")
                    hidden = await session.call_tool("make_journal_postcard", {
                        "picture_pages": [ids["secret"]], "caption": "Hi", "planet": ROLE.model_dump()})
                    self.assertTrue(hidden.isError)
                path = link["url"].removeprefix("https://planet.example.test")
                stranger = await client.get(path, headers={"Cf-Access-Jwt-Assertion": ""})
                self.assertEqual(stranger.status_code, 401)
                fetched = await client.get(path)
                self.assertEqual(fetched.status_code, 200)
                self.assertEqual(fetched.text, collected["text"])
                self.assertIn('filename="Our first autumn.html"', fetched.headers["content-disposition"])
                self.assertEqual((await client.get(path)).status_code, 404)

    def test_stdio_companion_also_writes_the_book_beside_the_journal(self):
        with TemporaryDirectory() as state, patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
                patch.object(server, "book_folder", Path(state) / "books"):
            _, ids = journal_with_pages(Path(state))
            made = server.make_journal_book("Winter", planet=ROLE, pages_in_order=[ids["late"]])
            saved = Path(made["saved_to"])
            self.assertEqual(saved.parent, Path(state) / "books")
            self.assertTrue(saved.name.startswith("Winter "))
            self.assertIn("First snow.", saved.read_text(encoding="utf-8"))


@unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
class HostedBook(unittest.IsolatedAsyncioTestCase):
    async def test_only_the_owner_collects_a_hosted_book_and_private_pages_stay_out(self):
        from petit_mcp.community import READ, WRITE, CommunityJournal, CommunitySettings, application

        settings = CommunitySettings("https://id.example.test/", "https://id.example.test/keys",
                                     "https://community.example.test/mcp", os.environ["PETIT_TEST_DATABASE_URL"],
                                     private_journal_client_id="owner-client")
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

            bench = (await call(alice, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "First sunset", "player_text": "I moved the bench.", "image_base64": PNG,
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
            result = made["structuredContent"]
            self.assertEqual([page["entry_id"] for page in result["pages"]], [bench["entry_id"]])
            self.assertEqual(result["dates"], "3 September 2026")
            other = await call(bob, "get_journal_book_file", {"book_id": result["book_id"]})
            self.assertTrue(other["isError"])
            self.assertTrue((await call(bob, "get_journal_book_link", {"book_id": result["book_id"]}))["isError"])
            mine = (await call(alice, "get_journal_book_file", {"book_id": result["book_id"]}))["structuredContent"]
            for absent in ("Hidden hollow", "Bob's garden"):
                self.assertNotIn(absent, mine["text"])
            self.assertIn(book.PRIVATE_NOTE, mine["text"])
            link = (await call(alice, "get_journal_book_link", {"book_id": result["book_id"]}))["structuredContent"]
            path = link["url"].removeprefix("https://community.example.test")
            self.assertTrue(path.startswith("/books/"))
            self.assertEqual((await client.get(path)).text, mine["text"])
            self.assertEqual((await client.get(path)).status_code, 404)


if __name__ == "__main__":
    unittest.main()
