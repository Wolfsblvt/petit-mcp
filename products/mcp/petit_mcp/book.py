"""A little book to keep: one offline, printable HTML file made from chosen journal pages.

The file carries its pictures inline and runs no script. Every word from a page or the player is escaped,
so nothing in a title or note can become markup. The phone's printable album has the same shape.
"""

import argparse
import asyncio
import base64
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from hashlib import sha256
from html import escape
from io import BytesIO
import json
from pathlib import Path
import re
import secrets
import threading
import time
import unicodedata
from typing import Annotated, Callable, Iterable, Literal
from urllib.parse import quote
from uuid import UUID
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from anyio import CancelScope
from mcp.types import CallToolResult, TextContent
from PIL import Image, ImageCms, ImageOps, UnidentifiedImageError
from pydantic import BaseModel, Field

Voice = Literal["all", "player", "agent"]
Title = Annotated[str, Field(min_length=1, max_length=120)]
Words = Annotated[str, Field(max_length=4000)]
Caption = Annotated[str, Field(max_length=600)]
AssistantName = Annotated[str, Field(max_length=40)]
TimeZone = Annotated[str, Field(max_length=64, description="IANA time zone for printed dates, such as Europe/Berlin")]
ScopedPage = Annotated[str, Field(max_length=142, pattern=r"^(personal|[a-zA-Z0-9_-]{1,80}/[0-9]{1,24}):[0-9a-fA-F-]{36}$")]
PageReference = UUID | ScopedPage
PageKey = tuple[str, str]
BookLanguage = Literal["en", "de"]
MAX_BOOK_PAGES = 400
MAX_BOOK_BYTES = 40 * 1024 * 1024
# Every volume a player is offered leaves at least this much for each picture's copy. A smaller book gives each one more.
BOOK_COPY_BYTES = 72 * 1024
# A year's page list would crowd out the conversation. The card always gets the whole list.
PAGES_LISTED = 60
DOCUMENT_END = "</body></html>\n"
POSTCARD_PIXELS = 1200
CARD_PICTURE_BYTES = 240_000
POSTCARD_QUALITY = 88
# Decoding a picture near this limit can take hundreds of megabytes. Keep that work inside Making.
MAX_POSTCARD_SOURCE_PIXELS = 64_000_000
MAKING_AT_ONCE = 1
# A page taken back is remembered this long, so a file that was being made at that moment is not kept.
WITHDRAWAL_MEMORY = 10 * 60
TOO_LARGE = "This would be too large to hand over in one file. Choose fewer pages or a shorter span."
CHANGED = "A page changed while the file was being made. Nothing was made. Ask again."
VOLUME_CHANGED = ("The first or last page of this volume isn't in the selection. Use the same choices as before, or ask for "
                  "the whole book again to see its volumes.")
MIME_TYPE = "text/html"
CONTENT_SECURITY = "default-src 'none'; img-src data:; style-src 'unsafe-inline'"
OTHER_JOURNALS_NOTE = "These pages are not in this book. Tell the player, and offer another book with that planet."
BOOK_COPIES_NOTE = ("This book holds print copies without the photos’ original capture details. "
                    "The originals are still in your journal.")
BOOK_ORIGINALS_NOTE = "The book keeps your originals, which can carry where and when they were taken."
PICTURE_UNAVAILABLE = "A print copy couldn’t be made for this picture. Check the original in your journal."
LEFT_OUT_NOTES = {
    "en": ("Books collect memories. Ideas stay out unless you select their exact page IDs. Pages kept just for you "
           "always stay out. A skipped ID can also mean a page was unavailable, left out or had nothing in the chosen voices."),
    "de": ("Bücher sammeln Erinnerungen. Ideen bleiben draußen, wenn du nicht ihre genauen Seiten-IDs auswählst. "
           "Seiten, die nur für dich sind, bleiben immer draußen. Eine ausgelassene ID kann auch bedeuten, dass eine "
           "Seite nicht verfügbar war, ausgeschlossen wurde oder keine Wörter in den ausgewählten Stimmen enthält."),
}


class BookProblem(ValueError):
    pass


def page_reference(page: dict) -> str:
    return page.get("book_reference", page["entry_id"].lower())


def book_pictures(page: dict) -> Iterable[dict]:
    """Keep the original storage coordinates and integrity metadata for each picture."""
    if page.get("image_size"):
        yield page
    for extra in page.get("book_extra_pictures", ()):
        yield page | extra


def picture_key(picture: dict) -> str:
    ref = page_reference(picture)
    return ref if "position" not in picture else f"{ref}/{picture['position']}"


def combined_rows(rows: Iterable[dict], language: BookLanguage) -> list[dict]:
    """Qualify page IDs for selection. Export labels use saved names and numbers, keeping account IDs out of the file."""
    rows = list(rows)
    planets = sorted({row["scope"] for row in rows if row["scope"] != "personal"})
    numbers = {scope: number for number, scope in enumerate(planets, 1)}
    personal = "Persönliches Tagebuch" if language == "de" else "Personal journal"
    labels = {"personal": personal}
    for row in rows:
        scope = row["scope"]
        if scope in labels:
            continue
        label = f"Planet {numbers[scope]}"
        labels[scope] = f"{row['planet_name']} · {label}" if row.get("planet_name") else label
    return [row | {"book_reference": f"{row['scope']}:{row['entry_id'].lower()}",
                   "journal_label": labels[row["scope"]]} for row in rows]


def validate_scope(all_journals: bool, planet, opening_words: str, assistant_words: str) -> None:
    if all_journals and planet is not None:
        raise BookProblem("Choose all journals or one planet.")
    if all_journals and opening_words.strip() and assistant_words.strip():
        raise BookProblem("Give the combined book one opening note, from the player or the assistant.")


def left_out_note(language: BookLanguage) -> str:
    """Explain explicit idea selection without implying that all ideas are excluded."""
    return LEFT_OUT_NOTES[language]


def picture_note(copies: bool, language: BookLanguage) -> str:
    if language == "en":
        return BOOK_COPIES_NOTE if copies else BOOK_ORIGINALS_NOTE
    return ("Das Buch enthält Druckkopien ohne Aufnahmedaten. Die Originale bleiben im Tagebuch."
            if copies else "Das Buch enthält deine Originalbilder. Sie können Aufnahmeort und -zeit enthalten.")


def moment(page: dict, zone: ZoneInfo | None = None) -> datetime:
    stamp = datetime.fromisoformat(page["happened_at"] or page["recorded_at"])
    return stamp.astimezone(zone) if zone else stamp


def time_zone(name: str | None) -> ZoneInfo | None:
    if not name:
        return None
    try:
        return ZoneInfo(name)
    except (ZoneInfoNotFoundError, ValueError):
        raise BookProblem("Use an IANA time zone such as Europe/Berlin, or leave it out.") from None


def has_words(page: dict, voice: Voice) -> bool:
    """A page belongs in the book when the chosen voices or its picture have something to show."""
    if page.get("image_size"):
        return True
    mine = bool(page["player_text"].strip() or (page.get("correction") or "").strip())
    theirs = bool(page["agent_note"].strip())
    return {"all": mine or theirs, "player": mine, "agent": theirs}[voice]


def choose(rows: Iterable[dict], voice: Voice, *, since: datetime | None = None, before: datetime | None = None,
           order: list[PageReference] | None = None, leave_out: list[PageReference] | None = None,
           first_page: PageReference | None = None, last_page: PageReference | None = None) -> tuple[list[dict], list[str]]:
    """Pick the book's pages. An explicit order wins over the time span. Unknown IDs are reported, never explained.
    A volume is the stretch between two of the chosen pages, so a page written later never shifts it."""
    if since and before and since >= before:
        raise BookProblem("Choose a start earlier than the end of the span.")
    available = {page_reference(page): page for page in rows}
    aliases: dict[str, list[str]] = {}
    for ref, page in available.items():
        aliases.setdefault(page["entry_id"].lower(), []).append(ref)

    def resolve(value: PageReference) -> str:
        scope, separator, entry = str(value).rpartition(":")
        key = scope + separator + entry.lower()
        matches = aliases.get(key, [])
        if len(matches) > 1:
            raise BookProblem("That page ID occurs in more than one journal. Use its journal-qualified reference.")
        return matches[0] if matches else key

    skipped = []
    if order is not None:
        chosen = []
        for entry in dict.fromkeys(resolve(entry_id) for entry_id in order):
            page = available.get(entry)
            if page is None or not has_words(page, voice):
                skipped.append(entry)
            else:
                chosen.append(page)
    else:
        chosen = [page for page in available.values()
                  if (not since or moment(page) >= since) and (not before or moment(page) < before)]
        chosen.sort(key=lambda page: (moment(page).astimezone(UTC), datetime.fromisoformat(page["recorded_at"]),
                                      page_reference(page)))
        skipped = [page_reference(page) for page in chosen if not has_words(page, voice)]
        chosen = [page for page in chosen if has_words(page, voice)]
    left = {resolve(entry_id) for entry_id in leave_out or []}
    skipped += [page_reference(page) for page in chosen if page_reference(page) in left]
    chosen = [page for page in chosen if page_reference(page) not in left]
    if chosen and (first_page or last_page):
        places = {page_reference(page): number for number, page in enumerate(chosen)}
        first = places.get(resolve(first_page)) if first_page else 0
        last = places.get(resolve(last_page)) if last_page else len(chosen) - 1
        if first is None or last is None or first > last:
            raise BookProblem(VOLUME_CHANGED)
        chosen = chosen[first:last + 1]
    if not chosen:
        raise BookProblem("No pages fit this book. Try a wider span, another voice or the planet the pages were kept under.")
    return chosen, skipped


@dataclass(frozen=True)
class Selection:
    """The pages a file will hold, decided from the saved records alone. No picture has been read yet."""
    pages: list[dict]
    skipped: list[str]
    zone: ZoneInfo | None = None

    @property
    def page_keys(self) -> list[PageKey]:
        return [(page["scope"], page["entry_id"]) for page in self.pages]

    def pictures(self) -> Iterable[dict]:
        for page in self.pages:
            yield from book_pictures(page)


def base64_size(count: int) -> int:
    return 4 * ((count + 2) // 3)


def smallest_book(pages: list[dict]) -> int:
    """What the file cannot be smaller than: the style, the words as written and every picture as it travels."""
    words = sum(len(page[field].encode()) for page in pages for field in ("title", "place", "player_text", "agent_note", "correction")
                if page.get(field))
    return len(STYLE) + words + sum(base64_size(page["image_size"]) for page in pages if page.get("image_size"))


def select_book(rows: Iterable[dict], voice: Voice, *, since: datetime | None = None, before: datetime | None = None,
                order: list[PageReference] | None = None, leave_out: list[PageReference] | None = None,
                first_page: PageReference | None = None, last_page: PageReference | None = None,
                time_zone_name: str | None = None) -> Selection:
    """Choose the pages before any picture is read."""
    zone = time_zone(time_zone_name)
    chosen, skipped = choose(rows, voice, since=since, before=before, order=order, leave_out=leave_out,
                             first_page=first_page, last_page=last_page)
    return Selection(chosen, skipped, zone)


def long_date(stamp: datetime, language: BookLanguage = "en") -> str:
    if language == "de":
        months = ("Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August",
                  "September", "Oktober", "November", "Dezember")
        return f"{stamp.day}. {months[stamp.month - 1]} {stamp.year}"
    return f"{stamp.day} {stamp:%B %Y}"


def span(pages: list[dict], zone: ZoneInfo | None = None, language: BookLanguage = "en") -> str:
    first, last = (min(moment(page, zone) for page in pages), max(moment(page, zone) for page in pages))
    if first.date() == last.date():
        return long_date(first, language)
    if language == "de":
        return f"{long_date(first, language)} – {long_date(last, language)}"
    if (first.year, first.month) == (last.year, last.month):
        return f"{first.day}–{last.day} {last:%B %Y}"
    if first.year == last.year:
        return f"{first.day} {first:%B} – {long_date(last)}"
    return f"{long_date(first)} – {long_date(last)}"


def file_name(title: str) -> str:
    """A readable name that is safe on every system the file may travel to."""
    name = re.sub(r"[^\w .,'()-]+", " ", title, flags=re.UNICODE)
    name = " ".join(name.split()).strip(" .")[:80].strip(" .")
    return (name or "Planet journal") + ".html"


def content_disposition(name: str) -> str:
    fallback = unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode()
    fallback = " ".join(fallback.split()) if fallback.removesuffix(".html").strip() else "Planet journal.html"
    fallback = fallback.replace('"', "'").replace("\\", " ")
    return f'attachment; filename="{fallback}"; filename*=UTF-8\'\'{quote(name)}'


STYLE = """
:root { --paper: #fbf7ec; --ink: #27231d; --soft: #6c6558; --rule: #d8cfbb; --leaf: #4f6f57; --ember: #b5543a;
  --agent: #efe8d6; }
* { box-sizing: border-box; }
html { background: #ece5d3; }
body { margin: 0 auto; max-width: 44rem; padding: clamp(1rem, 4vw, 2.5rem); color: var(--ink); background: var(--paper);
  font: 1.08rem/1.6 Georgia, "Iowan Old Style", "Palatino Linotype", serif; min-height: 100vh;
  box-shadow: 0 0 0 1px var(--rule), 0 1.5rem 3rem -2rem rgb(60 45 20 / .35); }
h1, h2, h3 { font-weight: normal; overflow-wrap: anywhere; line-height: 1.15; }
p { overflow-wrap: anywhere; }
.cover { min-height: min(88vh, 46rem); display: flex; flex-direction: column; justify-content: center;
  padding: 3rem 0; text-align: center; }
.planet { width: 4.5rem; height: 4.5rem; margin: 0 auto 2rem; border-radius: 50%; position: relative;
  background: radial-gradient(circle at 35% 30%, #f3dfa2, #c9a25a 55%, #8d6b38); }
.planet::after { content: ""; position: absolute; inset: 42% -38%; border: 2px solid var(--leaf); border-radius: 50%;
  transform: rotate(-14deg); }
.cover h1 { font-size: clamp(2.4rem, 9vw, 4.25rem); margin: 0 0 .75rem; letter-spacing: -.01em; }
.cover .dates { color: var(--soft); letter-spacing: .08em; text-transform: uppercase; font-size: .85rem; margin: 0; }
.opening { margin: 2.5rem auto 0; max-width: 32rem; font-size: 1.15rem; font-style: italic; white-space: pre-wrap; }
.from-assistant { margin: 2rem auto 0; max-width: 32rem; text-align: start; }
.contents { border-top: 1px solid var(--rule); padding: 1.5rem 0; }
.contents h2 { font-size: .85rem; letter-spacing: .1em; text-transform: uppercase; color: var(--soft); margin: 0 0 .75rem; }
.contents ol { margin: 0; padding: 0; list-style: none; }
.contents li { display: flex; gap: 1rem; justify-content: space-between; padding: .2rem 0; border-bottom: 1px dotted var(--rule); }
.contents a { color: inherit; text-decoration: none; }
.contents time { color: var(--soft); white-space: nowrap; font-size: .9rem; }
article { border-top: 1px solid var(--rule); padding: 2.25rem 0 1.5rem; }
article header { margin-bottom: 1rem; }
.when { color: var(--soft); font-size: .85rem; letter-spacing: .06em; text-transform: uppercase; margin: 0; }
.place { color: var(--leaf); margin: .15rem 0 0; font-style: italic; }
article h2 { font-size: 1.7rem; margin: .4rem 0 0; }
.just-for-me { display: inline-block; margin-top: .4rem; font-size: .8rem; color: var(--ember); }
figure { margin: 1.25rem 0; }
img { display: block; max-width: 100%; max-height: 36rem; margin: 0 auto; object-fit: contain; border-radius: .2rem;
  box-shadow: 0 .6rem 1.4rem -1rem rgb(40 30 10 / .6); }
.voice { margin: 1.1rem 0; }
.voice .who { margin: 0 0 .2rem; font-size: .78rem; letter-spacing: .1em; text-transform: uppercase; color: var(--soft); }
.voice .words { margin: 0; white-space: pre-wrap; }
.voice.assistant { background: var(--agent); border-inline-start: 3px solid var(--leaf); padding: .7rem 1rem;
  border-radius: 0 .4rem .4rem 0; }
.voice.assistant .words { font-family: system-ui, -apple-system, "Segoe UI", sans-serif; font-size: .95rem; }
.voice.correction { border-inline-start: 3px solid var(--ember); padding-inline-start: 1rem; }
.colophon { border-top: 1px solid var(--rule); margin-top: 2rem; padding-top: 1.25rem; color: var(--soft); font-size: .85rem; }
.colophon p { margin: .3rem 0; }
@media print {
  @page { margin: 18mm 16mm; }
  html, body { background: white; box-shadow: none; }
  body { max-width: none; padding: 0; color: black; }
  .cover { min-height: 0; padding: 30vh 0 0; break-after: page; }
  .contents { break-after: page; }
  article { break-before: page; border-top: 0; padding-top: 0; }
  article header, figure, .voice { break-inside: avoid; }
  img { max-height: 150mm; box-shadow: none; }
  .voice.assistant { background: none; border-inline-start-width: 2px; }
  .colophon { break-before: page; }
  .on-screen { display: none; }
}
"""

# The planet from the book's cover, for a card without a picture.
LITTLE_PLANET = STYLE[STYLE.index(".planet {"):STYLE.index(".cover h1")].replace("var(--leaf)", "#4f6f57")

POSTCARD_STYLE = """
* { box-sizing: border-box; }
html { background: #e9e2cf; }
body { margin: 0; min-height: 100vh; display: grid; place-items: center; padding: clamp(1rem, 4vw, 3rem);
  font: 1.15rem/1.55 Georgia, "Iowan Old Style", serif; color: #2a251e; }
.postcard { width: min(100%, 40rem); background: #fdf9ef; padding: clamp(1rem, 4vw, 2rem); border-radius: .4rem;
  box-shadow: 0 0 0 1px #d8cfbb, 0 2rem 3rem -2rem rgb(60 45 20 / .5); }
.pictures { display: grid; gap: .75rem; }
.pictures.two { grid-template-columns: repeat(auto-fit, minmax(14rem, 1fr)); }
img { display: block; width: 100%; height: auto; border-radius: .2rem; }
.caption { margin: 1.25rem .25rem .5rem; white-space: pre-wrap; overflow-wrap: anywhere; }
.reply { margin: .75rem .25rem; white-space: pre-wrap; overflow-wrap: anywhere; color: #4f6f57; }
.words { text-align: center; padding: clamp(1.5rem, 8vw, 4rem) clamp(.5rem, 6vw, 3rem) clamp(1rem, 5vw, 2.5rem); }
.words .caption { margin: 0; font-size: clamp(1.3rem, 4.5vw, 1.7rem); line-height: 1.45; text-wrap: balance; }
.words .reply { margin: 1.5rem 0 0; }
.stamp { margin: 1.25rem .25rem 0; padding-top: .75rem; border-top: 1px dashed #d8cfbb; color: #6c6558; font-size: .8rem; }
@media print { html { background: white; } body { display: block; padding: 0; } .postcard { box-shadow: none; margin: 0 auto; } }
"""


def text(value: str) -> str:
    """Escape every supplied word for both element content and attribute values."""
    return escape(value, quote=True)


def original(page: dict, data: bytes | None) -> bytes:
    """The saved original for a page, checked against the digest it was saved with."""
    if data is None:
        raise BookProblem(CHANGED)
    if sha256(data).hexdigest() != page["image_sha256"]:
        raise BookProblem("A saved picture differs from its original bytes. Nothing was made.")
    return data


def picture_tag(mime: str, data: bytes, alt: str) -> str:
    return f'<img alt="{text(alt)}" src="data:{mime};base64,{base64.b64encode(data).decode("ascii")}">'


def prepared_copy(data: bytes, *, byte_budget: int | None = None) -> bytes:
    """A new upright JPEG made from the pixels alone, at the phone's postcard size.

    Nothing else from the original is copied, so the place and time a photo was taken cannot travel with it.
    Colours are converted to sRGB first, so a wide-gamut photo still looks right without its profile.
    """
    try:
        with Image.open(BytesIO(data)) as source:
            if source.width * source.height > MAX_POSTCARD_SOURCE_PIXELS:
                raise BookProblem("A picture is too large to put on a postcard. Choose a smaller one. Nothing was made.")
            source.draft("RGB", (POSTCARD_PIXELS, POSTCARD_PIXELS))
            profile = source.info.get("icc_profile")
            ImageOps.exif_transpose(source, in_place=True)
            source.thumbnail((POSTCARD_PIXELS, POSTCARD_PIXELS))
            picture = source.copy()
        if picture.mode in ("RGBA", "LA", "PA", "P"):
            flat = Image.new("RGBA", picture.size, "white")
            picture = Image.alpha_composite(flat, picture.convert("RGBA")).convert("RGB")
        else:
            picture = picture.convert("RGB")
        if profile:
            try:
                picture = ImageCms.profileToProfile(picture, ImageCms.ImageCmsProfile(BytesIO(profile)),
                                                    ImageCms.createProfile("sRGB"), outputMode="RGB")
            except ImageCms.PyCMSError:
                pass
        # Pillow writes a JPEG's comment back out of info, so the copy would carry the original's note along.
        picture.info.clear()
        if byte_budget is None:
            return jpeg(picture, POSTCARD_QUALITY)
        # Try full resolution first. Exceptionally dense pictures trade some size for a clean print copy.
        for pixels, quality in ((1200, 88), (1200, 78), (1200, 68), (1000, 68), (850, 65), (700, 55), (600, 35), (450, 30)):
            picture.thumbnail((pixels, pixels))
            encoded = jpeg(picture, quality)
            if len(encoded) <= byte_budget:
                return encoded
        raise BookProblem("A picture could not fit in the book as a print copy.")
    except (UnidentifiedImageError, OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        raise BookProblem("A picture could not be prepared for a postcard. Nothing was made.") from None


def jpeg(picture: Image.Image, quality: int) -> bytes:
    out = BytesIO()
    picture.save(out, "JPEG", quality=quality)
    return out.getvalue()


def voice_block(label: str, words: str, kind: str = "") -> str:
    if not words.strip():
        return ""
    return (f'<section class="voice {kind}"><p class="who">{text(label)}</p>'
            f'<p class="words">{text(words.strip())}</p></section>')


def document_start(title: str, style: str, lang: str = "en") -> str:
    return (f'<!doctype html>\n<html lang="{lang}"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            f'<meta http-equiv="Content-Security-Policy" content="{CONTENT_SECURITY}">'
            '<meta name="referrer" content="no-referrer">'
            f"<title>{text(title)}</title><style>{style}</style></head><body>")


def document(title: str, style: str, body: str, *, lang: str = "en") -> str:
    return document_start(title, style, lang) + body + DOCUMENT_END


def book_html(title: str, pages: list[dict], voice: Voice, *, opening_words: str = "", assistant_words: str = "",
              assistant_name: str = "", made_at: datetime | None = None,
              zone: ZoneInfo | None = None, pictures: dict[str, bytes] | None = None,
              picture_figure: Callable[[dict, str], str] | None = None, print_copies: bool = False,
              language: BookLanguage = "en") -> Iterable[str]:
    """Lay out the cover, contents, pages and colophon. The player's words lead; an assistant's are marked."""
    made_at = made_at or datetime.now(UTC)
    if zone:
        made_at = made_at.astimezone(zone)
    german = language == "de"
    helper = assistant_name.strip() or ("Assistent" if german else "Assistant")
    yield document_start(title.strip(), STYLE, language)
    yield '<main><header class="cover"><div class="planet" aria-hidden="true"></div>'
    yield f"<h1>{text(title.strip())}</h1>"
    yield f'<p class="dates">{text(span(pages, zone, language))}</p>'
    if opening_words.strip():
        yield f'<p class="opening">{text(opening_words.strip())}</p>'
    if assistant_words.strip():
        byline = " · für dieses Buch geschrieben" if german else " · written for this book"
        yield f'<div class="from-assistant">{voice_block(helper + byline, assistant_words, "assistant")}</div>'
    yield "</header>"
    if len(pages) > 3:
        contents = "Inhalt" if german else "Contents"
        yield f'<nav class="contents" aria-label="{contents}"><h2>{contents}</h2><ol>'
        for number, page in enumerate(pages, 1):
            label = page["title"].strip() or page.get("place") or ("Eine Seite" if german else "A page")
            yield (f'<li><a href="#page-{number}">{text(label)}</a>'
                   f'<time datetime="{text(moment(page).isoformat())}">{text(long_date(moment(page, zone), language))}</time></li>')
        yield "</ol></nav>"
    for number, page in enumerate(pages, 1):
        when = moment(page, zone)
        saved_only = "" if page["happened_at"] else ("Gespeichert am " if german else "Saved ")
        yield (f'<article id="page-{number}"><header>'
               f'<p class="when"><time datetime="{text(when.isoformat())}">{saved_only}{text(long_date(when, language))}</time></p>')
        if label := page.get("journal_label"):
            yield f'<p class="when">{text(label)}</p>'
        if page.get("place"):
            yield f'<p class="place">{text(page["place"])}</p>'
        if page["title"].strip():
            yield f"<h2>{text(page['title'].strip())}</h2>"
        if page.get("page_kind"):
            idea = ("Idee" if german else "Idea")
            status = " · abgeschlossen" if german else " · finished"
            yield f'<p class="when">{idea}{status if page["page_kind"] == "idea_done" else ""}</p>'
        if not page["recall"]:
            yield '<span class="just-for-me">Nur für mich</span>' if german else '<span class="just-for-me">Just for me</span>'
        yield "</header>"
        for picture in book_pictures(page):
            alt = ("Bild von " if german else "Picture from ") + (page["title"].strip() or long_date(when, language))
            if picture_figure is None:
                mime = {"png": "image/png", "jpeg": "image/jpeg"}[picture["image_format"]]
                data = original(picture, (pictures or {}).get(picture_key(picture)))
                yield f"<figure>{picture_tag(mime, data, alt)}</figure>"
            else:
                yield picture_figure(picture, alt)
        if voice != "agent":
            yield voice_block("Ich" if german else "Me", page["player_text"])
        if voice != "player":
            # A page's note may come from an earlier assistant, so it never borrows this book's assistant name.
            yield voice_block("Notiz des Assistenten" if german else "Assistant’s note", page["agent_note"], "assistant")
        if voice != "agent" and page.get("correction"):
            yield voice_block("Meine Korrektur" if german else "My correction", page["correction"], "correction")
        yield "</article>"
    # A book is often a gift, so its last words speak to whoever opens it. They only mention what is in this book.
    count = len(pages)
    noted = assistant_words.strip() or voice != "player" and any(page["agent_note"].strip() for page in pages)
    yield '<footer class="colophon">'
    if german:
        yield (f"<p>{count} {'Seite' if count == 1 else 'Seiten'} aus einem Dear-Little-Planet-Tagebuch zum Spiel Petit Planet. "
               f"Erstellt am {long_date(made_at, language)}.</p>")
        if noted:
            yield ("<p>Was als Text eines Assistenten gekennzeichnet ist, hat ein KI-Assistent geschrieben. "
                   "Alles andere stammt von der Person, die das Tagebuch führt.</p>")
        if print_copies:
            yield "<p>Die Bilder sind Druckkopien. Wann und wo sie aufgenommen wurden, steht nicht darin.</p>"
        yield ("<p>Diese Datei öffnet sich in jedem Browser, ohne App, Konto oder Internet.</p>"
               '<p class="on-screen">Drucken: am Handy auf „Teilen“ und dann „Drucken“, am Computer über das Menü des Browsers.</p>')
    else:
        yield (f"<p>{count} {'page' if count == 1 else 'pages'} from a Dear Little Planet journal about the game Petit Planet. "
               f"Made {text(long_date(made_at))}.</p>")
        if noted:
            yield ("<p>Words marked as an assistant’s were written by an AI assistant. "
                   "Everything else is by the person who keeps the journal.</p>")
        if print_copies:
            yield "<p>The pictures are print copies. They don’t carry when and where they were taken.</p>"
        yield ("<p>This file opens in any browser, without an app, an account or the internet.</p>"
               '<p class="on-screen">To print it on a phone, tap Share, then Print. On a computer, use the browser’s menu.</p>')
    yield "</footer></main>"
    yield DOCUMENT_END


def render(title: str, pages: list[dict], voice: Voice, **options) -> str:
    """Render a book as text for local use."""
    return "".join(book_html(title, pages, voice, **options))


def postcard(copies: list[bytes], caption: str, reply_caption: str = "", *, language: BookLanguage = "en") -> str:
    """Up to two prepared pictures and the player's words, for a friend without the app. Words alone make a card too.
    No journal details travel with it."""
    if len(copies) > 2:
        raise BookProblem("A postcard holds at most two pictures. Nothing was made.")
    if not copies and not caption.strip():
        raise BookProblem("A postcard without a picture needs words. Give the player's message as caption. Nothing was made.")
    picture = "Bild" if language == "de" else "Picture"
    pictures = "".join(picture_tag("image/jpeg", copy, f"{picture} {number}") for number, copy in enumerate(copies, 1))
    words = f'<p class="caption" dir="auto">{text(caption)}</p>' if caption else ""
    if reply_caption.strip():
        words += f'<p class="reply" dir="auto">{text(reply_caption.strip())}</p>'
    if copies:
        body = f'<main class="postcard"><div class="pictures{" two" if len(copies) == 2 else ""}">{pictures}</div>{words}'
    else:
        body = f'<main class="postcard"><div class="words"><div class="planet" aria-hidden="true"></div>{words}</div>'
    stamp = ("Von einem kleinen Planeten. Diese Postkarte öffnet sich ohne App in jedem Browser."
             if language == "de" else "Sent from a little planet. This postcard opens in any browser, without an app.")
    body += f'<p class="stamp">{stamp}</p></main>'
    return document(postcard_title(language), POSTCARD_STYLE + LITTLE_PLANET, body, lang=language)


def postcard_title(language: BookLanguage) -> str:
    return "Postkarte" if language == "de" else "Postcard"


def summary(kind: str, title: str, html: str | bytes, pages: list[dict], skipped: list[str], voice: Voice | None,
            zone: ZoneInfo | None = None, language: BookLanguage = "en") -> dict:
    """What the assistant needs to describe the file. The file itself travels separately."""
    data = html.encode("utf-8") if isinstance(html, str) else html
    if len(data) > MAX_BOOK_BYTES:
        raise BookProblem(TOO_LARGE)
    result = {"status": "made", "kind": kind, "title": title, "file_name": file_name(title), "mime_type": MIME_TYPE,
              "bytes": len(data), "sha256": sha256(data).hexdigest(), "page_count": len(pages),
              "picture_count": sum(1 for page in pages for _ in book_pictures(page)),
              "pages": [{"entry_id": page["entry_id"], "title": page["title"], "place": page.get("place"),
                         "date": moment(page).isoformat(), "picture": bool(page.get("image_size")),
                         **({"idea": page["page_kind"]} if page.get("page_kind") else {}),
                         **({"scope": page["scope"], "reference": page_reference(page), "journal": page["journal_label"]}
                             if "book_reference" in page else {})} for page in pages],
              "not_included": skipped}
    if voice:
        result["voice"] = voice
        result["dates"] = span(pages, zone, language)
        result["left_out_note"] = left_out_note(language)
        if language != "en":
            result["language"] = language
    return result


def copy_figure(data: bytes | None, alt: str, language: BookLanguage = "en") -> str:
    if data is None:
        note = ("Für dieses Bild war keine Druckkopie möglich. Das Original findest du im Tagebuch."
                if language == "de" else PICTURE_UNAVAILABLE)
        return f"<figure><figcaption>{note}</figcaption></figure>"
    return f'<figure>{picture_tag("image/jpeg", data, alt)}</figure>'


class BookDraft:
    """Budget one file before reading originals, then retain only the copies that fit."""

    def __init__(self, selection: Selection, title: str, voice: Voice, opening_words: str,
                 assistant_words: str, assistant_name: str, also_in: dict | None = None, *, language: BookLanguage = "en"):
        self.selection, self.title, self.voice = selection, title, voice
        self.render_options = dict(opening_words=opening_words, assistant_words=assistant_words, assistant_name=assistant_name,
                          made_at=datetime.now(UTC), language=language)
        self.also_in = also_in or {}
        self.copies: dict[str, bytes] = {}
        self.copy_bytes_left = 0
        self.copy_budget = BOOK_COPY_BYTES

    def layout_size(self, pages: list[dict], *, print_copies: bool = False) -> int:
        """Count the real UTF-8 markup with empty image payloads."""
        def empty_picture(page, alt):
            mime = "image/png" if not print_copies and page["image_format"] == "png" else "image/jpeg"
            return f"<figure>{picture_tag(mime, b'', alt)}</figure>"

        parts = book_html(self.title, pages, self.voice, zone=self.selection.zone, picture_figure=empty_picture,
                          print_copies=print_copies, **self.render_options)
        return sum(len(part.encode("utf-8")) for part in parts)

    def picture_mode(self) -> Literal["originals", "copies", "volumes"]:
        pages = self.selection.pages
        if len(pages) > MAX_BOOK_PAGES:
            return "volumes"
        sizes = [base64_size(picture["image_size"]) for picture in self.selection.pictures()]
        original_bytes = sum(sizes)
        if self.layout_size(pages) + original_bytes <= MAX_BOOK_BYTES:
            return "originals"
        self.copy_bytes_left = MAX_BOOK_BYTES - self.layout_size(pages, print_copies=True)
        self.copy_budget = max(BOOK_COPY_BYTES, self.copy_bytes_left // (len(sizes) or len(pages)) * 3 // 4 - 3)
        return "copies" if self.copy_bytes_left >= 0 else "volumes"

    def add_copy(self, page: dict, data: bytes | None) -> bool:
        """Prepare one original. Missing records still signal withdrawal or change."""
        entry = picture_key(page)
        if data is None:
            raise BookProblem(CHANGED)
        try:
            copied = prepared_copy(original(page, data), byte_budget=self.copy_budget)
        except BookProblem:
            # Charge the whole fallback figure so it fits even with a very short image label.
            self.copy_bytes_left -= len(copy_figure(None, "", self.render_options["language"]).encode("utf-8"))
        else:
            self.copy_bytes_left -= base64_size(len(copied))
            if self.copy_bytes_left >= 0:
                self.copies[entry] = copied
        return self.copy_bytes_left >= 0

    def volumes(self, shelf: "Shelf", owner, since: float) -> CallToolResult:
        """Give exact selections, including when dates overlap or the player specified an order."""
        volumes = self.volume_pages()
        shelf.check_withdrawals(owner, self.selection.page_keys, since)
        language = self.render_options["language"]
        combined = "book_reference" in self.selection.pages[0]
        handover = ("Offer these volumes by date and page count. To make one, repeat the request with its exact "
                    "pages_in_order and the same title, scope, voice and opening words." if combined else
                    "Offer these volumes by date and page count. To make one, repeat this request with every choice "
                    "unchanged and add the volume's first_page and last_page.")
        result = {"status": "needs_volumes", "page_count": len(self.selection.pages), "volumes": [
            {"volume": number, "dates": span(volume, self.selection.zone, language), "page_count": len(volume),
             "first_page": page_reference(volume[0]), "last_page": page_reference(volume[-1]),
             **({"pages_in_order": [page_reference(page) for page in volume]} if combined else {})}
            for number, volume in enumerate(volumes, 1)], **self.also_in,
            "handover": handover, "language": language, "left_out_note": left_out_note(language),
            "not_included": self.selection.skipped}
        return CallToolResult(content=[TextContent(type="text", text=json.dumps(result, ensure_ascii=False))],
                              structuredContent=result)

    def volume_pages(self) -> list[list[dict]]:
        """Split the exact selection into pages that fit the shared print-copy book budget."""
        def fit(pages: list[dict]) -> Iterable[list[dict]]:
            pictures = sum(1 for page in pages for _ in book_pictures(page))
            limit = self.layout_size(pages, print_copies=True) + pictures * base64_size(BOOK_COPY_BYTES)
            if limit <= MAX_BOOK_BYTES:
                yield pages
            elif len(pages) == 1:
                raise BookProblem(TOO_LARGE)
            else:
                middle = len(pages) // 2
                yield from fit(pages[:middle])
                yield from fit(pages[middle:])

        pages = self.selection.pages
        count = (len(pages) + MAX_BOOK_PAGES - 1) // MAX_BOOK_PAGES
        batch = (len(pages) + count - 1) // count
        return [volume for start in range(0, len(pages), batch) for volume in fit(pages[start:start + batch])]


def make_book(selection: Selection, originals: dict[str, bytes], shelf: "Shelf", owner, *, title: str,
              voice: Voice = "all", opening_words: str = "", assistant_words: str = "", assistant_name: str = "",
              folder: Path | None = None, since: float | None = None, print_copies: bool = False,
              made_at: datetime | None = None, language: BookLanguage = "en") -> dict:
    """Render the chosen pages once and hold the file for its owner. Both servers share this path.
    `since` is Shelf.begin() from before the pages were read: a page taken back after it keeps the file from being kept."""
    def figure(page, alt):
        return copy_figure(originals.get(picture_key(page)), alt, language)

    parts = book_html(title, selection.pages, voice, opening_words=opening_words, assistant_words=assistant_words,
                      assistant_name=assistant_name, zone=selection.zone, pictures=originals,
                      print_copies=print_copies, made_at=made_at, picture_figure=figure if print_copies else None,
                      language=language)
    with BytesIO() as file:
        for part in parts:
            data = part.encode("utf-8")
            if file.tell() + len(data) > MAX_BOOK_BYTES:
                raise BookProblem(TOO_LARGE)
            file.write(data)
        html = file.getvalue()
    result = summary("book", title.strip(), html, selection.pages, selection.skipped, voice, selection.zone, language)
    result["picture_note"] = picture_note(print_copies, language)
    result["picture_mode"] = "print_copies" if print_copies else "originals"
    if print_copies:
        missing = 0
        for page, source in zip(result["pages"], selection.pages):
            keys = [picture_key(picture) for picture in book_pictures(source)]
            made = sum(key in originals for key in keys)
            page["picture"] = made > 0
            missing += len(keys) - made
        result["picture_count"] -= missing
        result["pictures_unavailable"] = missing
    return deliver(shelf, owner, result, html, folder, page_keys=selection.page_keys, since=since)


class PostcardPicture(BaseModel):
    """Choose one numbered picture from a page for a postcard."""

    entry_id: UUID
    picture_number: Annotated[int, Field(ge=1, strict=True)] = 1


def select_postcard(rows: Iterable[dict], choices: list[UUID | PostcardPicture]) -> Selection:
    """Resolve the chosen pictures without loading any originals."""
    available = {row["entry_id"].lower(): row for row in rows}
    references = [(choice, 1) if isinstance(choice, UUID) else (choice.entry_id, choice.picture_number)
                  for choice in choices]
    chosen = []
    for entry_id, number in dict.fromkeys(references):
        page = available.get(str(entry_id), {})
        picture = next((item for item in book_pictures(page) if item.get("position", 1) == number), None)
        if picture is None or len(chosen) == 2:
            raise BookProblem("Choose up to two available pictures from this journal. Nothing was made.")
        chosen.append({key: value for key, value in picture.items() if key != "book_extra_pictures"})
    return Selection(chosen, [])


def make_postcard(selection: Selection, originals: dict[str, bytes], shelf: "Shelf", owner, *, caption: str,
                  reply_caption: str = "", folder: Path | None = None, since: float | None = None,
                  language: BookLanguage = "en") -> dict:
    """Make new copies of the pictures, so the original photos' capture details stay behind."""
    copies = [prepared_copy(original(picture, originals.get(picture_key(picture)))) for picture in selection.pages]
    caption = caption.strip()
    html = postcard(copies, caption, reply_caption, language=language)
    chosen_pages = {page_reference(picture): picture for picture in selection.pages}
    result = summary("postcard", postcard_title(language), html, list(chosen_pages.values()), [], None)
    result["picture_count"] = len(copies)
    if language != "en":
        result["language"] = language
    result = deliver(shelf, owner, result, html, folder, page_keys=selection.page_keys, since=since)
    result["postcard_preview"] = {"caption": caption,
                                  "pictures": [base64.b64encode(copy).decode("ascii") for copy in card_copies(copies)]}
    return result


def card_copies(copies: list[bytes]) -> list[bytes]:
    """The same pictures, small enough to travel with the answer. A chat may refuse an answer of several megabytes."""
    budget = CARD_PICTURE_BYTES // max(1, len(copies))
    return [copy if len(copy) <= budget else prepared_copy(copy, byte_budget=budget) for copy in copies]


def deliver(shelf: "Shelf", owner, result: dict, html: str | bytes, folder: Path | None, *,
            page_keys: Iterable[PageKey], since: float | None = None) -> dict:
    """Hold the file for the card. A local stdio companion also writes it beside the player's journal."""
    from .private_files import write_private

    data = html.encode("utf-8") if isinstance(html, str) else html
    result.update(shelf.put(owner, result["file_name"], data, page_keys, since=since, kind=result["kind"]))
    if folder is not None:
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        stem = result["file_name"].removesuffix(".html")
        target = folder / f"{stem} {datetime.now().strftime('%Y-%m-%d %H%M%S-%f')}.html"
        write_private(target, data)
        result["saved_to"] = str(target)
    return result


class Making:
    """Only MAKING_AT_ONCE files are made together. A picture or a long book can take hundreds of megabytes while it is
    made, and one player could otherwise ask for many at once on a host that other players share. The rest wait their
    turn without holding a thread."""

    def __init__(self, at_once: int = MAKING_AT_ONCE):
        self.slots = asyncio.Semaphore(at_once)

    @asynccontextmanager
    async def turn(self):
        async with self.slots:
            yield

    async def run(self, function, *args, **kwargs):
        """Keep the caller's turn until a running thread exits, even if its request is cancelled."""
        work = asyncio.create_task(asyncio.to_thread(function, *args, **kwargs))
        try:
            return await asyncio.shield(work)
        except asyncio.CancelledError:
            # MCP cancels the enclosing AnyIO scope, which would otherwise cancel the join too.
            with CancelScope(shield=True):
                await asyncio.gather(work, return_exceptions=True)
            raise


@dataclass
class Shelved:
    owner: object
    file_name: str
    data: bytes
    until: float
    pages: frozenset[PageKey]
    kind: str = "book"


def describe_withdrawal(receipt: dict, files: list[dict], *, preview: bool = False) -> dict:
    """Name the waiting copies and give link counts without handing out their links."""
    if not files:
        return receipt
    names = []
    for file in files:
        links = file["links"]
        link_note = f" ({links} download {'link' if links == 1 else 'links'})" if links else ""
        names.append(f'{file["kind"]} “{file["name"]}”{link_note}')
    lead = "This will withdraw the waiting " if preview else "I withdrew the waiting "
    return receipt | {"message": f'{receipt["message"]} {lead}{", ".join(names)}.'}


class Shelf:
    """Made files wait briefly in memory for their owner's own session to collect them. Nothing is written to the journal.

    Each player has their own share of the waiting space: a new file only ever pushes out that player's oldest ones.
    When the whole shelf is full, the newcomer waits rather than someone else's file disappearing."""

    def __init__(self, *, keep_for: float = 30 * 60, link_for: float = 10 * 60, max_bytes: int = 256 * 1024 * 1024,
                 max_bytes_each: int = 64 * 1024 * 1024):
        self.keep_for, self.link_for, self.max_bytes, self.max_bytes_each = keep_for, link_for, max_bytes, max_bytes_each
        self.books: dict[str, Shelved] = {}
        self.links: dict[str, tuple[str, float]] = {}
        self.public_base: str | None = None
        # True when an access check stands in front of every link, so a link in the assistant's hands opens nothing for it.
        self.access_guarded = False
        self.withdrawn: list[tuple[float, object, frozenset[PageKey] | None]] = []
        self.lock = threading.Lock()

    def _expire(self, now: float) -> None:
        for key in [key for key, item in self.books.items() if item.until <= now]:
            del self.books[key]
        for key in [key for key, (book, until) in self.links.items() if until <= now or book not in self.books]:
            del self.links[key]
        self.withdrawn = [entry for entry in self.withdrawn if entry[0] > now - WITHDRAWAL_MEMORY]

    def begin(self) -> float:
        """Mark the moment before the pages for a new file are read."""
        return time.monotonic()

    def _held(self, owner=None) -> int:
        return sum(len(item.data) for item in self.books.values() if owner is None or item.owner == owner)

    def _check_withdrawals(self, owner, pages: frozenset[PageKey], since: float | None, now: float) -> None:
        if since is None:
            return
        if now - since >= WITHDRAWAL_MEMORY or any(
                when >= since and who == owner and (gone is None or gone & pages)
                for when, who, gone in self.withdrawn):
            raise BookProblem(CHANGED)

    def check_withdrawals(self, owner, pages: Iterable[PageKey], since: float) -> None:
        """Apply the same privacy boundary to a returned volume plan as to a shelved file."""
        with self.lock:
            self._check_withdrawals(owner, frozenset((scope, entry_id.lower()) for scope, entry_id in pages),
                                    since, time.monotonic())

    def put(self, owner, name: str, html: str | bytes, pages: Iterable[PageKey] = (), *,
            since: float | None = None, kind: str = "book") -> dict:
        """Hold a file for its owner. `pages` names the journal pages it contains, so taking one back can drop it.
        With `since` from begin(), a file whose page was taken back while it was being made is refused instead."""
        data = html.encode("utf-8") if isinstance(html, str) else html
        mine = frozenset((scope, entry_id.lower()) for scope, entry_id in pages)
        with self.lock:
            now = time.monotonic()
            self._expire(now)
            self._check_withdrawals(owner, mine, since, now)
            if len(data) > self.max_bytes_each:
                raise BookProblem(TOO_LARGE)
            for key in [key for key, item in self.books.items() if item.owner == owner]:
                if self._held(owner) + len(data) <= self.max_bytes_each:
                    break
                del self.books[key]
            if self._held() + len(data) > self.max_bytes:
                raise BookProblem("Too many files are waiting right now. Try again in a few minutes.")
            book_id = secrets.token_urlsafe(18)
            self.books[book_id] = Shelved(owner, name, data, now + self.keep_for, mine, kind)
        expires = datetime.now(UTC) + timedelta(seconds=self.keep_for)
        return {"book_id": book_id, "collect_before": expires.isoformat(timespec="seconds")}

    def _affected(self, owner, pages: Iterable[PageKey] | None, *, withdraw: bool) -> list[dict]:
        targets = None if pages is None else frozenset((scope, entry_id.lower()) for scope, entry_id in pages)
        with self.lock:
            now = time.monotonic()
            self._expire(now)
            files = {key: item for key, item in self.books.items()
                     if item.owner == owner and (targets is None or item.pages & targets)}
            links = {key: 0 for key in files}
            for file_key, _ in self.links.values():
                if file_key in links:
                    links[file_key] += 1
            if withdraw:
                for key in files:
                    del self.books[key]
                self.withdrawn.append((now, owner, targets))
                self._expire(now)
            return [{"kind": item.kind, "name": item.file_name, "links": links[key]} for key, item in files.items()]

    def waiting(self, owner, pages: Iterable[PageKey]) -> list[dict]:
        """Describe only the live files and links that would be withdrawn for these pages."""
        return self._affected(owner, pages, withdraw=False)

    def drop(self, owner, pages: Iterable[PageKey] | None = None) -> list[dict]:
        """Withdraw live files and links and report what was actually withdrawn."""
        return self._affected(owner, pages, withdraw=True)

    def get(self, owner, book_id: str) -> Shelved:
        with self.lock:
            self._expire(time.monotonic())
            item = self.books.get(book_id)
        if item is None or item.owner != owner:
            raise BookProblem("This file is no longer waiting. Ask your assistant to make it again.")
        return item

    def file(self, owner, book_id: str) -> dict:
        item = self.get(owner, book_id)
        return {"status": "ready", "file_name": item.file_name, "mime_type": MIME_TYPE, "bytes": len(item.data),
                "sha256": sha256(item.data).hexdigest(), "text": item.data.decode("utf-8")}

    def link(self, owner, book_id: str) -> dict:
        """A single-use address for hosts that can open a link but cannot save a file."""
        with self.lock:
            now = time.monotonic()
            self._expire(now)
            item = self.books.get(book_id)
            if item is None or item.owner != owner:
                raise BookProblem("This file is no longer waiting. Ask your assistant to make it again.")
            if not self.public_base:
                return {"status": "no_link", "file_name": item.file_name}
            ticket = secrets.token_urlsafe(32)
            self.links[ticket] = (book_id, now + self.link_for)
        expires = datetime.now(UTC) + timedelta(seconds=self.link_for)
        return {"status": "ready", "url": self.public_base + ticket, "file_name": item.file_name, "single_use": True,
                "expires_at": expires.isoformat(timespec="seconds")}

    def redeem(self, ticket: str, *, spend: bool = True) -> Shelved | None:
        """The file a link opens. Spending the link is what makes it single-use; a mere look leaves it usable."""
        with self.lock:
            self._expire(time.monotonic())
            book_id, _ = (self.links.pop if spend else self.links.get)(ticket, (None, 0))
            return self.books.get(book_id) if book_id else None

    def result(self, owner, made: dict) -> CallToolResult:
        """What the tool answers. The assistant reads the summary and how the player gets the file. The file's handle
        goes to the card alone, in _meta, so no assistant can mint a link from it."""
        handle = made.pop("book_id")
        if "saved_to" in made:
            made["handover"] = (f"A copy was saved on the player's own computer at {made['saved_to']}. Tell them that path. "
                                "A card, where this app shows one, can save it somewhere else. Never paste the file.")
        elif self.public_base and self.access_guarded:
            made["download_link"] = self.link(owner, handle)["url"]
            made["handover"] = ("Give the player download_link, so they can get the file even if this app shows no card. "
                                "It opens once, for ten minutes, and only after their own sign-in. If it has expired, make "
                                "the file again. Never paste the file.")
        else:
            made["handover"] = ("This server hands the file over only through the card under this answer, in an app that "
                                "shows cards. If no card appears, tell the player plainly that they cannot collect it here, "
                                "and suggest trying in an app that shows cards. Never paste the file or invent a link.")
        meta = {"book_id": handle}
        if "postcard_preview" in made:
            meta["postcard_preview"] = made.pop("postcard_preview")
            made["handover"] += " Where supported, the card can also save a picture for the player to send."
        if len(made.get("pages", [])) > PAGES_LISTED:
            meta["pages"] = made["pages"]
            made["pages"] = made["pages"][:PAGES_LISTED]
            made["pages_not_listed"] = made["page_count"] - PAGES_LISTED
        if made.get("picture_note"):
            made["handover"] += " " + made["picture_note"]
        if missing := made.get("pictures_unavailable"):
            made["handover"] += f" Tell the player {missing} of their pictures could not be copied."
        return CallToolResult(content=[TextContent(type="text", text=json.dumps(made, ensure_ascii=False))],
                              structuredContent=made, _meta=meta)


def download_response(shelf: Shelf, ticket: str, *, head: bool = False):
    """Serve a waiting file once, as a download, with the same no-script policy as the file itself.
    A HEAD request, as a link check or preview sends, gets the headers and leaves the link unspent."""
    from starlette.responses import HTMLResponse, Response

    private = {"Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff",
               "Content-Security-Policy": CONTENT_SECURITY}
    item = shelf.redeem(ticket, spend=not head) if len(ticket) < 100 else None
    if item is None:
        page = document("Link already used", "body{font:1.1rem/1.5 Georgia,serif;max-width:32rem;margin:3rem auto;padding:0 1rem}",
                        "<h1>This link has been used or has expired</h1><p>Each link opens once, for ten minutes. "
                        "Ask your assistant to make the book or postcard again.</p>")
        return HTMLResponse(page, status_code=404, headers=private)
    headers = {**private, "Content-Disposition": content_disposition(item.file_name)}
    if head:
        return Response(b"", media_type="text/html; charset=utf-8", headers={**headers, "Content-Length": str(len(item.data))})
    return Response(item.data, media_type="text/html; charset=utf-8", headers=headers)


def file_result(file: dict) -> CallToolResult:
    """The card reads the structured answer, so a large file travels there once and not again as indented text."""
    return CallToolResult(content=[TextContent(type="text", text="The file is ready for the card to save.")],
                          structuredContent=file)


FILE_TOOL_DOC = """Card-only: collect a made book or postcard over this authenticated session."""
LINK_TOOL_DOC = """Card-only: make a single-use, ten-minute download link for a made book or postcard."""
BOOK_DESCRIPTION = """Make one offline, printable HTML book. For all their pages, or a book of a month or year
without a requested journal, pass all_journals=true and omit planet. Specify planet for one planet's journal,
or omit planet and all_journals for the personal journal alone. Use language=de for a German book.
Use since (inclusive) and before (exclusive) with time zones for a season or year, or pass pages_in_order as the exact
page IDs in the player's order. Add leave_out for pages the player removes. Choose voice all, player or agent.
For all journals, qualify exact page IDs as personal:UUID or server/uid:UUID (use the scope from journal search).
title and opening_words are the player's own words, exactly. If they gave no title, make the book with a plain one now
and say they can change it. For a combined book use one opening note: opening_words or assistant_words.
Put anything you wrote yourself in assistant_words, which
the book marks as an assistant's, with assistant_name if you have one. Saved pages stay unchanged.
For a sketch or idea, first find it by description with search_journal_pages and ideas_only=true. Put the exact matching
page ID into pages_in_order in the place it belongs; for all journals use the scope-qualified reference from search.
Date-span and all-page selections leave ideas out. An empty pages_in_order is an empty selection, never an automatic
book. A selected idea is labeled as an idea (and as finished when the player marked it done); that label records the
player's status and does not prove the plan happened. Pages kept just for the player are never included or described.
Check not_included before saying every requested page made it. An ID alone does not say why it was skipped.
Follow handover and tell the player whether the pictures are originals or print copies. For needs_volumes, offer the
returned dates and page counts, explain the pages are spread over those files, then use the exact returned
pages_in_order for a combined volume (or first_page and last_page for a single-journal volume).
Repeat the other choices. Never paste the file or invent a link."""
POSTCARD_DESCRIPTION = """On request, make a postcard or greeting card a friend can open without the app: the
player's own words as caption, with up to two pictures from journal pages. Pass entry_id and picture_number for each
chosen picture (a bare page ID selects its first picture) and the same planet. Omit picture_pages for words alone. When the player asks you to write the
words, show them and let the player agree before making the card. reply_caption is an optional line on the web page only. No dates, places, notes or other
journal details travel with it. The pictures are new copies without the original photos' capture details, such as
where and when they were taken. The card previews the picture and lets the player save it where supported. The answer's handover says how the
player gets it. Tell them that, and never paste the file or invent a link."""


def main(argv: list[str] | None = None) -> None:
    """Make a book from the local private journal, at the player's own computer."""
    from .ingredients import PlanetRole
    from .journal import Journal
    from .pages import book_picture, book_rows
    from .private_files import write_private_many

    parser = argparse.ArgumentParser(prog="petit-book", description="Make an offline, printable book from your journal.")
    parser.add_argument("--state-dir", required=True, type=Path)
    parser.add_argument("--title", required=True)
    parser.add_argument("--out", required=True, type=Path, help="New HTML file to write")
    parser.add_argument("--uid")
    parser.add_argument("--server")
    parser.add_argument("--since", type=datetime.fromisoformat, help="ISO date and time with offset, included")
    parser.add_argument("--before", type=datetime.fromisoformat, help="ISO date and time with offset, excluded")
    parser.add_argument("--voice", choices=["all", "player", "agent"], default="all")
    parser.add_argument("--page", type=UUID, action="append", help="Exact page ID in book order; repeat")
    parser.add_argument("--leave-out", type=UUID, action="append")
    parser.add_argument("--opening", default="", help="Your opening words")
    parser.add_argument("--include-private", action="store_true", help="Include pages kept just for you")
    args = parser.parse_args(argv)
    if (args.uid is None) != (args.server is None):
        parser.error("Give both --uid and --server, or neither for the personal journal.")
    for stamp in (args.since, args.before):
        if stamp and stamp.utcoffset() is None:
            parser.error("Include a timezone offset in --since and --before.")
    if args.out.exists():
        parser.error("Choose a new --out filename.")
    try:
        role = PlanetRole(uid=args.uid, server=args.server) if args.uid is not None else None
        journal = Journal(args.state_dir / "companion.sqlite3")
        rows = book_rows(journal, role, include_private=args.include_private, include_ideas=args.page is not None)
        selection = select_book(rows, args.voice, since=args.since, before=args.before, order=args.page,
                                leave_out=args.leave_out)
        plan = BookDraft(selection, args.title, args.voice, args.opening, "", "")
        volumes = plan.volume_pages() if plan.picture_mode() == "volumes" else [selection.pages]
        shelf = Shelf(max_bytes=max(MAX_BOOK_BYTES * len(volumes), MAX_BOOK_BYTES),
                      max_bytes_each=MAX_BOOK_BYTES * len(volumes))
        rendered = []
        for volume in volumes:
            part = Selection(volume, selection.skipped, selection.zone)
            draft = BookDraft(part, args.title, args.voice, args.opening, "", "")
            mode = draft.picture_mode()
            if mode == "volumes":
                raise BookProblem(TOO_LARGE)
            pictures = {}
            with journal.open() as db:
                for picture in part.pictures():
                    data = book_picture(db, picture, include_private=args.include_private)
                    if mode == "originals":
                        pictures[picture_key(picture)] = original(picture, data)
                    elif not draft.add_copy(picture, data):
                        raise BookProblem(TOO_LARGE)
                    del data
            if mode == "copies":
                pictures = draft.copies
            made = make_book(part, pictures, shelf, "local", title=args.title, voice=args.voice,
                             print_copies=mode == "copies",
                             made_at=datetime.now(UTC))
            html = shelf.file("local", made["book_id"])["text"]
            receipt = summary("book", args.title, html, part.pages, part.skipped, args.voice, part.zone)
            receipt["picture_mode"] = "print_copies" if mode == "copies" else "originals"
            rendered.append((receipt, html.encode("utf-8")))
        targets = ([args.out] if len(rendered) == 1 else
                   [args.out.with_name(f"{args.out.stem} {number}{args.out.suffix}")
                    for number in range(1, len(rendered) + 1)])
        outputs = [(target, content) for target, (_, content) in zip(targets, rendered)]
        write_private_many(outputs)
    except BookProblem as problem:
        parser.exit(1, f"{problem}\n")
    except FileExistsError:
        parser.exit(1, "A book output already exists. Nothing was written; choose a new --out filename.\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"The book was not written ({type(error).__name__}). Check the journal, planet and file.\n")
    volumes_receipt = [{"file": str(target), "dates": span(volume, selection.zone), "page_count": len(volume),
                        "picture_count": receipt["picture_count"], "picture_mode": receipt["picture_mode"],
                        "bytes": receipt["bytes"]}
                       for target, (receipt, _), volume in zip(targets, rendered, volumes)]
    print(json.dumps({"status": "ready", "page_count": len(selection.pages), "volume_count": len(volumes_receipt),
                      "volumes": volumes_receipt, "include_private": args.include_private,
                      "not_included": selection.skipped}))


if __name__ == "__main__":
    main()
