"""Player and companion memories and ideas in the single-player journal."""

import argparse
import base64
from datetime import UTC, datetime
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import re
import sqlite3
from typing import Annotated, Literal
from uuid import NAMESPACE_URL, UUID, uuid4, uuid5

from mcp.server.fastmcp import Image
from mcp.types import CallToolResult, TextContent
from PIL import Image as OpenedImage
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, model_validator

from .attachments import MAX_ATTACHMENT_BYTES, ChatAttachment, read_attachment
from .ingredients import PlanetRole
from .journal import Journal
from .private_files import write_private

Voice = Literal["all", "player", "agent"]
PageKind = Literal["idea", "idea_done"]
IDEA_COVERAGE = "Ideas describe plans. A done label is the player's status. Treat idea pictures as inspiration, not evidence of the outcome or ownership."
KEPT_PAGE_VIEW = "ui://petit-planet/kept-page-v1.html"
KEPT_PAGE_META = {"ui": {"resourceUri": KEPT_PAGE_VIEW}}
APP_ACTION_META = {"ui": {"visibility": ["app"]}}
MAX_PAGE_PICTURES = 32
PAGE_REMOVED = "I removed the page and its pictures from this journal."

PICTURE_EDIT_FILE_META = {"openai/fileParams": ["replacement_picture"]}
CORRECT_PAGE_DESCRIPTION = (
    "Add, remove or replace a picture on a saved journal page, or record the player's exact correction. "
    "Find the page with search_journal_pages. On request, add with picture_edit.action=add. For add or swap, supply "
    "the actual PNG/JPEG as replacement_picture (attached file) or picture_edit.replacement_base64. "
    "For remove or swap, open the exact picture and pass its number and sha256. Review first. Show or describe it "
    "and name the page by title, place and date. Explain what will change, what copies stay, and that there's no undo. "
    "Only after a clear yes repeat with confirmed=true and reviewed_revision. If the page changed, review again. "
    "Relay the message in the player's language. Use player_correction for words alone."
)
PICTURE_COPIES = ("Other pages, the phone journal, earlier conversations, backups and already saved files keep "
                  "their copies.")
PictureDigest = Annotated[str, Field(pattern=r"^[a-f0-9]{64}$")]
Original = tuple[bytes, str, str]


class PictureEdit(BaseModel):
    """Append an original, or review and confirm an edit to a numbered original."""

    model_config = ConfigDict(extra="forbid", hide_input_in_errors=True)
    action: Literal["add"] | None = None
    picture_number: Annotated[int, Field(ge=1, le=MAX_PAGE_PICTURES, strict=True)] | None = None
    picture_sha256: PictureDigest | None = None
    replacement_base64: str | None = None
    reviewed_revision: PictureDigest | None = None
    confirmed: StrictBool = False

    @model_validator(mode="after")
    def check_selection(self):
        if self.action == "add":
            if self.picture_number is not None or self.picture_sha256 is not None or self.confirmed or self.reviewed_revision:
                raise ValueError("To add a picture, supply only the new picture. To change one, choose it first.")
            return self
        if self.picture_number is None or self.picture_sha256 is None:
            raise ValueError("Choose the exact picture to take off or replace.")
        if self.confirmed != (self.reviewed_revision is not None):
            raise ValueError("Confirm only with the reviewed revision after the player says yes.")
        return self

    def replacement(self, attachment: ChatAttachment | None) -> Original | None:
        if attachment is not None and self.replacement_base64 is not None:
            raise ValueError("Supply the replacement as one attached picture or as base64.")
        encoded = read_attachment(attachment) if attachment is not None else self.replacement_base64
        originals = original_pictures(None, [encoded] if encoded is not None else [], bounded=True)
        if not originals:
            if self.action == "add":
                raise ValueError("Send the original picture you want to add.")
            return None
        # A complete-looking header and footer can still enclose an unreadable picture.
        try:
            with OpenedImage.open(BytesIO(originals[0][0])) as replacement:
                replacement.load()
        except (OSError, ValueError, SyntaxError, OpenedImage.DecompressionBombError):
            message = ("That picture can't be opened. Choose another file." if self.action == "add" else
                       "That picture can't be opened, so the one on the page stays. Choose another file.")
            raise ValueError(message) from None
        return originals[0]


def check_page_edit(player_correction: str | None, picture_edit: PictureEdit | None,
                    replacement_picture: ChatAttachment | None) -> None:
    if (player_correction is None) == (picture_edit is None) or (replacement_picture is not None and picture_edit is None):
        raise ValueError("Choose either the player's correction or one picture edit.")


def prepare_picture_edit(row, extras, identity: tuple[str, ...], edit: PictureEdit,
                         replacement: Original | None) -> tuple[dict, list[Original] | None]:
    """Check the exact page and proposal under the store's writer lock before making any change."""
    scope_name, entry_id = identity[-2:]
    receipt = {"scope": scope_name, "entry_id": entry_id}
    if row is None:
        return receipt | {"status": "not_found", "message": "I couldn't find that page in this journal."}, None
    originals = [(bytes(item["image"]), item["image_format"], item["image_sha256"])
                 for item in (row, *extras) if item["image"] is not None]
    title = row["title"] or "Untitled page"
    if edit.action == "add":
        if replacement is None:
            raise ValueError("Send the original picture you want to add.")
        for number, original in enumerate(originals, 1):
            if replacement[2] == original[2]:
                return receipt | {"status": "already_added", "picture_number": number, "picture_count": len(originals),
                                  "message": f"That picture is already on “{title}”."}, None
        if len(originals) >= MAX_PAGE_PICTURES or sum(len(item[0]) for item in originals) + len(replacement[0]) > MAX_ATTACHMENT_BYTES:
            return receipt | {"status": "page_full",
                              "message": f"There’s no room for this picture on “{title}”. The page has room for up to "
                                         f"{MAX_PAGE_PICTURES} pictures and 20 MiB in total."}, None
        number = len(originals) + 1
        return receipt | {"status": "added", "picture_number": number, "picture_count": number,
                          "message": f"I added the picture to “{title}”."}, [*originals, replacement]

    number = edit.picture_number
    if number > len(originals) or originals[number - 1][2] != edit.picture_sha256:
        return receipt | {"status": "not_current", "message": "Find the page and choose the picture again."}, None
    if replacement and replacement[2] in {item[2] for item in originals}:
        raise ValueError("Choose a different picture that is not already on this page.")
    retained = originals[:number - 1] + ([replacement] if replacement else []) + originals[number:]
    if replacement and sum(len(item[0]) for item in retained) > MAX_ATTACHMENT_BYTES:
        raise ValueError("Choose a replacement that keeps the page's original pictures within 20 MiB.")
    if not retained and not any((row[field] or "").strip() for field in ("player_text", "agent_note", "correction")):
        return receipt | {"status": "would_be_empty",
                          "message": "Keep the picture or replace it. This page would have no words or pictures."}, None

    # picture_revision also invalidates a preview if intervening edits returned the pictures to the same order.
    revision = sha256(json.dumps((identity, dict(row) | {"image": None},
                                  [item[2] for item in originals], number,
                                  replacement[2] if replacement else None),
                                 sort_keys=True, default=str).encode()).hexdigest()
    action = "Replace picture" if replacement else "Remove picture"
    saved_at = datetime.fromisoformat(str(row["recorded_at"])).isoformat()
    receipt |= {"action": action, "title": title, "recorded_at": saved_at,
                "picture": {"number": number, "sha256": edit.picture_sha256, "format": originals[number - 1][1]}}
    if row["happened_at"]:
        receipt["happened_at"] = datetime.fromisoformat(str(row["happened_at"])).isoformat()
    if replacement:
        receipt["replacement"] = {"number": number, "sha256": replacement[2], "format": replacement[1]}
    if not edit.confirmed:
        change = "replace it with the picture you supplied" if replacement else "take it off this page"
        return receipt | {"status": "review_required", "reviewed_revision": revision,
                          "message": f"{action} — picture {number} on “{title}”, {page_details(row, scope_name)}. "
                                     f"I’ll {change}. The page and its words stay. This cannot be undone here. "
                                     + PICTURE_COPIES + " Check that this is the picture you mean, then say yes to confirm this change."}, None
    if edit.reviewed_revision != revision:
        return {"scope": scope_name, "entry_id": entry_id, "status": "not_current",
                "message": "The page or picture choice changed. Review it again before asking for a new yes."}, None
    outcome = "replaced" if replacement else "removed"
    return receipt | {"status": outcome, "picture_count": len(retained),
                      "message": f"Picture {number} was {outcome} on “{title}”. It’s the same page, with its words and "
                                 "save date."}, retained


def page_details(row, scope_name: str) -> str:
    """What tells two pages with the same title apart: when, where, whose journal and how the words begin."""
    saved = datetime.fromisoformat(str(row["recorded_at"]))
    happened = row["happened_at"] and datetime.fromisoformat(str(row["happened_at"]))
    words = " ".join((row["player_text"] or row["agent_note"] or "").split())
    return ", ".join(filter(None, [
        happened and f"about {happened:%Y-%m-%d}", f"saved {saved:%Y-%m-%d %H:%M}", row["place"] and f"at {row['place']}",
        scope_name != "personal" and "in that planet’s journal",
        words and f"beginning “{words[:80]}{'…' if len(words) > 80 else ''}”"]))


def edited_picture_fields(row, originals: list[Original]) -> tuple:
    """Keep the saved content fingerprint consistent with the new originals and with backup validation."""
    image, kind, digest = originals[0] if originals else (None, None, None)
    event = row["happened_at"]
    if isinstance(event, datetime):
        event = event.astimezone(UTC).isoformat()
    request_hash = fingerprint(row["title"], row["player_text"], row["agent_note"], event, digest, row["place"],
                               [item[2] for item in originals[1:]], dict(row).get("page_kind"))
    return image, kind, digest, request_hash, str(uuid4())


def scope(planet: PlanetRole | None) -> str:
    return f"{planet.server}/{planet.uid}" if planet else "personal"


def fingerprint(title: str, player_text: str, agent_note: str, event: str | None, digest: str | None,
                place: str | None = None, extra_digests: list[str] | None = None,
                page_kind: PageKind | None = None) -> str:
    # A page without a place or further pictures keeps the retry identity it had before either existed.
    fields = [title, player_text, agent_note, event, digest] + ([place] if place is not None else [])
    if extra_digests:
        fields.append(extra_digests)
    if page_kind is not None:
        fields.append({"page_kind": page_kind})
    return sha256(json.dumps(fields).encode()).hexdigest()


MAX_PLACE_LENGTH = 120
Place = Annotated[str, Field(max_length=MAX_PLACE_LENGTH, description="A corner of the planet the player named")]
# A Neighbor's words kept in the personal book would be missing when the player plans that planet.
PagePlanet = Annotated[PlanetRole | None, Field(description=(
    "The planet this belongs to. Use the one from list_planets for anything that happened on it, and for what a Neighbor "
    "said, likes or fears, whichever pronoun the player uses for them. Omit it only for the player's personal book."))]


def place_name(place: str | None) -> str | None:
    """A named corner of the planet. Blank means no place."""
    if place is None or not place.strip():
        return None
    name = " ".join(place.split())
    if len(name) > MAX_PLACE_LENGTH:
        raise ValueError(f"Name the place in at most {MAX_PLACE_LENGTH} characters. No page was saved.")
    return name


def taken_back_receipt(scope: str, entry_id: str, storage: str) -> dict:
    """Return the durable decision without replaying or disclosing the deleted content."""
    return {"status": "taken_back", "scope": scope, "entry_id": entry_id,
            "storage": storage, "undo_id": None}


def private_receipt(scope: str, entry_id: str, storage: str) -> dict:
    """A save replay must never disclose a page withheld from recall."""
    owner_access = ("Open your private journal from the workspace Home to read it."
                    if storage == "hosted_workspace" else
                    "Use your connected companion's local journal to read it or allow recall again.")
    return {"status": "private", "scope": scope, "entry_id": entry_id,
            "storage": storage, "recall": False, "undo_id": None,
            "message": "The page stays in your journal. Future assistant recall is off. "
                       "This chat can still contain the words and pictures already shared. " + owner_access}


def opened_page(rows: list[dict], scope_name: str, storage: str,
                expected_saved_at: datetime | None, *, write_allowed: bool = True) -> CallToolResult:
    """Present one recallable page without including any original image bytes."""
    if not rows or (expected_saved_at is not None
                    and datetime.fromisoformat(rows[0]["recorded_at"]) != expected_saved_at):
        raise ValueError("This page is unavailable in this journal.")
    row = rows[0]
    fields = ("entry_id", "title", "recorded_at", "happened_at", "player_text", "agent_note",
              "correction", "page_kind", "image_format", "pictures")
    receipt = {field: row[field] for field in fields if field in row}
    receipt.update(status="opened", recall=True, scope=scope_name, storage=storage, write_allowed=write_allowed,
                   message="If this chat cannot display the card, give the saved title, date and words. "
                           "If there is a picture, say it is saved and suggest a chat that can display the card.")

    def result() -> CallToolResult:
        return CallToolResult(content=[TextContent(type="text", text=json.dumps(
            receipt, ensure_ascii=False, separators=(",", ":")))], structuredContent=receipt)

    answer = result()
    if len(answer.model_dump_json().encode("utf-8")) <= 44_000:
        return answer
    # Older pages have no stored text limit. Keep the receipt and picture controls useful for a long page.
    for field in ("title", "player_text", "agent_note", "correction"):
        if receipt.get(field) and len(receipt[field]) > 640:
            receipt[field] = receipt[field][:640] + "…"
    receipt["text_preview"] = True
    receipt["message"] += (" These words are only the beginning of a long page. Say so. "
                           "The player can read all of it in their journal.")
    return result()


def is_taken_back(db: sqlite3.Connection, key: tuple[str, str]) -> bool:
    return bool(db.execute("SELECT 1 FROM journal_taken_back WHERE scope=? AND id=?", key).fetchone())


def picture(encoded: str | None) -> tuple[bytes | None, str | None, str | None]:
    """Keep the original bytes. Never resolve a supplied path or fetch a URL."""
    if encoded is None:
        return None, None, None
    try:
        data = base64.b64decode(encoded, validate=True)
    except ValueError:
        raise ValueError("Supply the original PNG or JPEG as base64, without a URL or prefix.") from None
    if data.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR") and data.endswith(b"IEND\xaeB\x60\x82"):
        kind = "png"
    elif data.startswith(b"\xff\xd8\xff") and data.endswith(b"\xff\xd9"):
        kind = "jpeg"
    else:
        raise ValueError("Expected a complete PNG or JPEG. No page was saved.")
    return data, kind, sha256(data).hexdigest()


def original_pictures(image_base64: str | None, pictures_base64: list[str] | None, *,
                      bounded: bool = False) -> list[tuple[bytes, str, str]]:
    """Validate all originals before the transaction. Existing single-image clients retain their contract."""
    if image_base64 is not None and pictures_base64 is not None:
        raise ValueError("Supply the single picture or the ordered picture list.")
    if pictures_base64 is not None:
        bounded = True
        encoded = pictures_base64
    else:
        encoded = [image_base64] if image_base64 is not None else []
    if len(encoded) > MAX_PAGE_PICTURES:
        raise ValueError(f"Choose up to {MAX_PAGE_PICTURES} originals for this page.")
    originals = []
    remaining = MAX_ATTACHMENT_BYTES
    for item in encoded:
        if bounded and len(item) > 4 * ((remaining + 2) // 3):
            raise ValueError("Choose original pictures totaling at most 20 MiB.")
        data, kind, digest = picture(item)
        if data is None or kind is None or digest is None:
            raise ValueError("Each picture needs original bytes.")
        remaining -= len(data)
        if bounded and remaining < 0:
            raise ValueError("Choose original pictures totaling at most 20 MiB.")
        originals.append((data, kind, digest))
    if len({item[2] for item in originals}) != len(originals):
        raise ValueError("Choose each original once per page.")
    return originals


def picture_references(image_format: str | None, image_sha256: str | None, extra=()) -> list[dict]:
    """The first original keeps its previous image fields. All originals have numbered references."""
    first = [{"number": 1, "format": image_format, "sha256": image_sha256}] if image_format else []
    return first + list(extra)


def extra_references(originals: list[tuple[bytes, str, str]]) -> list[dict]:
    return [{"number": number, "format": kind, "sha256": digest}
            for number, (_, kind, digest) in enumerate(originals[1:], 2)]


def save(book: Journal, planet: PlanetRole | None, entry_id: UUID, title: str, player_text: str,
         agent_note: str, happened_at: datetime | None, image_base64: str | None, *, recall: bool = True,
         place: str | None = None, pictures_base64: list[str] | None = None, page_kind: PageKind | None = None) -> dict:
    """Commit both voices and all originals together. A retry preserves the order."""
    originals = original_pictures(image_base64, pictures_base64)
    image, kind, digest = originals[0] if originals else (None, None, None)
    place = place_name(place)
    if not (player_text.strip() or agent_note.strip() or image):
        raise ValueError("Include words or an original picture. A title alone is not a page.")
    event = happened_at.isoformat() if happened_at else None
    request_hash = fingerprint(title, player_text, agent_note, event, digest, place,
                               [item[2] for item in originals[1:]], page_kind)
    key = scope(planet), str(entry_id)
    undo_id = str(uuid4()) if recall else None
    with book.open() as db:
        # Serialize this decision with the deletion and its replay record.
        db.execute("BEGIN IMMEDIATE")
        if is_taken_back(db, key):
            return taken_back_receipt(*key, "single_player_journal")
        created = db.execute("""
            INSERT INTO journal_pages(scope,id,request_hash,recorded_at,happened_at,title,
                                      player_text,agent_note,image,image_format,image_sha256,recall,undo_id,place,page_kind)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(scope,id) DO NOTHING
        """, (*key, request_hash, datetime.now(UTC).isoformat(), event, title, player_text, agent_note,
              image, kind, digest, recall, undo_id, place, page_kind)).rowcount
        row = db.execute("""SELECT request_hash,recorded_at,recall,player_text,agent_note,correction
            FROM journal_pages WHERE scope=? AND id=?""", key).fetchone()
        if not row["recall"] and recall:
            return private_receipt(*key, "single_player_journal")
        if row["request_hash"] != request_hash or bool(row["recall"]) != recall:
            raise ValueError("This page ID already holds a different memory. Choose a new ID for a new page.")
        if created:
            insert_extra_pictures(db, key, originals[1:])
    return {"status": "saved" if created else "already_saved", "scope": key[0], "entry_id": key[1],
            "recorded_at": row["recorded_at"], "happened_at": event, "image_sha256": digest,
            "image_saved": image is not None, "pictures": picture_references(kind, digest, extra_references(originals)),
            "title": title, "place": place, "recall": recall, "storage": "single_player_journal",
            **({"page_kind": page_kind} if page_kind is not None else {}),
            "player_text": row["player_text"], "agent_note": row["agent_note"], "correction": row["correction"],
            "undo_id": undo_id if created else None}


def insert_extra_pictures(db: sqlite3.Connection, key: tuple[str, str], originals: list[tuple[bytes, str, str]]) -> None:
    db.executemany("INSERT INTO journal_page_pictures VALUES (?,?,?,?,?,?)",
                   ((*key, number, *original) for number, original in enumerate(originals, 2)))


def set_recall(book: Journal, planet: PlanetRole | None, entry_id: UUID, enabled: bool) -> dict:
    """Only the local player can make a withheld page visible again."""
    with book.open() as db:
        changed = db.execute("""UPDATE journal_pages SET recall=?,
            undo_id=CASE WHEN recall=? THEN undo_id END,
            picture_revision=CASE WHEN recall=? THEN picture_revision ELSE ? END WHERE scope=? AND id=?""",
                             (enabled, enabled, enabled, str(uuid4()), scope(planet), str(entry_id))).rowcount
        if not changed:
            raise ValueError("No such page in this journal.")
    return {"entry_id": str(entry_id), "scope": scope(planet), "recall": enabled}


def withdraw_recall(book: Journal, planet: PlanetRole | None, entry_id: UUID,
                    expected_saved_at: datetime) -> dict:
    """Withdraw only the matching saved page. An assistant cannot turn recall back on."""
    key = scope(planet), str(entry_id)
    with book.open() as db:
        changed = db.execute("""UPDATE journal_pages SET recall=0,undo_id=NULL
            WHERE scope=? AND id=? AND utc_instant(recorded_at)=utc_instant(?)""",
                             (*key, expected_saved_at.isoformat())).rowcount
    if changed:
        return private_receipt(*key, "single_player_journal")
    return {"status": "not_current", "scope": key[0], "entry_id": key[1]}


def other_journals(rows, planet: PlanetRole | None, query: str, voice: Voice, note: str = "Search again with that planet.",
                   **filters) -> dict:
    """Say which other journal of the same player holds matching pages, so an empty one never reads as nothing written."""
    journals: dict[str, list] = {}
    for row in rows:
        if row["scope"] != scope(planet):
            journals.setdefault(row["scope"], []).append(row)
    found = []
    for name, kept in sorted(journals.items()):
        if count := search_results(kept, None, query, voice, 0, 0, **filters)["matching_pages"]:
            server, _, uid = name.rpartition("/")
            found.append({"planet": {"uid": uid, "server": server} if server else None, "matching_pages": count})
    return {"also_in": found, "also_in_note": f"{note} Null means personal pages, so omit planet."} if found else {}


def recallable_everywhere(book: Journal, *, ideas_only: bool = False) -> list[dict]:
    """Recallable memories or ideas, with their journal and no pictures."""
    with book.open() as db:
        return [dict(row) for row in db.execute("""
            SELECT scope,id AS entry_id,title,place,page_kind,recorded_at,happened_at,player_text,agent_note,
                   image_format,image_sha256,correction,corrected_at,recall,'[]' AS extra_pictures
            FROM journal_pages WHERE recall=1 AND (page_kind IS NOT NULL)=?""", (ideas_only,))]


def search(book: Journal, planet: PlanetRole | None, query: str, voice: Voice,
           entry_id: UUID | None, limit: int, offset: int, *, local_player: bool = False,
           since: datetime | None = None, before: datetime | None = None, pictures_only: bool = False,
           oldest_first: bool = False, ideas_only: bool = False, place: str | None = None) -> dict:
    """Search only the visible contributions. A result points to a picture without sending it."""
    with book.open() as db:
        rows = db.execute("""
            SELECT id AS entry_id,title,place,page_kind,recorded_at,happened_at,player_text,agent_note,
                   image_format,image_sha256,correction,corrected_at,recall,
                   (SELECT json_group_array(json_object('number',position,'format',image_format,'sha256',image_sha256))
                    FROM (SELECT position,image_format,image_sha256 FROM journal_page_pictures AS pictures
                          WHERE pictures.scope=journal_pages.scope AND pictures.entry_id=journal_pages.id
                          ORDER BY position)) AS extra_pictures
            FROM journal_pages WHERE scope=? AND (recall=1 OR ?) AND (? IS NULL OR id=?)
                AND ((page_kind IS NOT NULL)=? OR (? AND NOT ?))
            ORDER BY utc_instant(coalesce(happened_at,recorded_at)) DESC,recorded_at DESC,id
        """, (scope(planet), local_player, str(entry_id) if entry_id else None, str(entry_id),
              ideas_only, local_player or entry_id is not None, ideas_only))
        return search_results(rows, planet, query, voice, limit, offset,
                              since=since, before=before, pictures_only=pictures_only, oldest_first=oldest_first,
                              place=place)


def search_results(rows, planet: PlanetRole | None, query: str, voice: Voice, limit: int, offset: int, *,
                   since: datetime | None = None, before: datetime | None = None, pictures_only: bool = False,
                   oldest_first: bool = False, place: str | None = None) -> dict:
    """Apply the same voice, correction, text match and paging rules to both stores."""
    if since and before and since >= before:
        raise ValueError("Choose a since time earlier than before.")
    matches = []
    matching = 0
    terms = query.casefold().split()
    fields = ("title", "place", "player_text", "agent_note", "correction")
    for row in reversed(list(rows)) if oldest_first else rows:
        page = dict(row)
        if place is not None and (page.get("place") or "").casefold() != place.casefold():
            continue
        if page.get("page_kind") is None:
            page.pop("page_kind", None)
        if "pictures" not in page:
            extra = json.loads(page.pop("extra_pictures"))
            page["pictures"] = picture_references(page["image_format"], page["image_sha256"], extra)
        if pictures_only and not page["image_format"]:
            continue
        if since or before:
            moment = datetime.fromisoformat(page["happened_at"] or page["recorded_at"])
            if (since and moment < since) or (before and moment >= before):
                continue
        page["recall"] = bool(page["recall"])
        if voice == "agent":
            if not page["agent_note"].strip():
                continue
            page["has_player_correction"] = bool(page["correction"])
            for field in ("player_text", "correction", "corrected_at"):
                page.pop(field)
        elif voice == "player":
            page.pop("agent_note")
            if not (page["player_text"].strip() or page["correction"] or page["image_format"]):
                continue
        if terms:
            visible_text = [(page.get(field) or "").casefold() for field in fields]
            if not all(any(term in words for words in visible_text) for term in terms):
                continue
        matching += 1
        if offset < matching <= offset + limit:
            matches.append(page)
    return {"scope": scope(planet), "voice": voice, "pages": matches, "matching_pages": matching,
            "has_more": matching > offset + limit,
            "coverage": "Text and picture references only. Use open_journal_picture to inspect an original. "
                        "A player correction supersedes the earlier account. Memories do not verify game state."
                        + (" " + IDEA_COVERAGE if any(page.get("page_kind") for page in matches) else "")}


def recallable(book: Journal, planet: PlanetRole | None) -> list[dict]:
    """Pages an assistant may draw on. A page kept private never shapes a suggestion."""
    with book.open() as db:
        return [dict(row) for row in db.execute("""
            SELECT id AS entry_id,title,place,recorded_at,happened_at,player_text,agent_note,correction,image_format,recall
            FROM journal_pages WHERE scope=? AND recall=1 AND page_kind IS NULL""", (scope(planet),))]


def recallable_ideas(book: Journal, planet: PlanetRole | None) -> list[dict]:
    """Saved ideas available to the assistant, separate from memory timelines and counts."""
    with book.open() as db:
        return [dict(row) for row in db.execute("""
            SELECT id AS entry_id,title,place,page_kind,recorded_at,player_text,agent_note,correction,image_format,recall
            FROM journal_pages WHERE scope=? AND recall=1 AND page_kind IS NOT NULL""", (scope(planet),))]


def naming(rows, planet: PlanetRole, name: str) -> dict:
    """The newest recallable pages that mention a Neighbor, from this planet's journal and the personal one."""
    said = re.escape(name.strip().casefold())
    # Chinese, Japanese and Thai write names without spaces around them.
    word = re.compile(said if re.search(r"[\u0e00-\u0e7f\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]", name) else rf"(?<!\w){said}(?!\w)")
    found = [row for row in rows if row["scope"] in ("personal", scope(planet))
             and any(word.search((row[field] or "").casefold())
                     for field in ("title", "place", "player_text", "agent_note", "correction"))]
    found.sort(key=lambda row: datetime.fromisoformat(str(row["happened_at"] or row["recorded_at"])), reverse=True)

    def brief(row) -> dict:
        voice = next((field for field in ("correction", "player_text", "agent_note") if (row[field] or "").strip()), None)
        text = (row[voice] or "").strip() if voice else ""
        return {"scope": row["scope"], "entry_id": row["entry_id"], "title": row["title"],
                "happened_at": row["happened_at"], "recorded_at": row["recorded_at"],
                **({voice: text if len(text) <= 280 else text[:280].rstrip() + "…"} if voice else {})}
    return {"journal_pages": {"matching_pages": len(found), "newest": [brief(row) for row in found[:3]],
                              **({"action": "Read a whole page with search_journal_pages and its entry_id."} if found else {})}}


def book_rows(book: Journal, planet: PlanetRole | None, *, all_journals: bool = False,
              include_private: bool = False, include_ideas: bool = False) -> list[dict]:
    """Read selected memories and idea candidates with picture metadata, without loading originals."""
    scope_name = None if all_journals else scope(planet)
    with book.open() as db:
        rows = [dict(row) for row in db.execute("""
            SELECT scope,id AS entry_id,title,place,recorded_at,happened_at,player_text,agent_note,correction,
                   length(image) AS image_size,image_format,image_sha256,recall,page_kind,planet.name AS planet_name,
                   (SELECT json_group_array(json_object('position',position,'image_size',image_size,
                            'image_format',image_format,'image_sha256',image_sha256))
                    FROM (SELECT position,length(image) AS image_size,image_format,image_sha256
                          FROM journal_page_pictures AS pictures
                          WHERE pictures.scope=page.scope AND pictures.entry_id=page.id ORDER BY position)) AS extras
            FROM journal_pages AS page LEFT JOIN told_planets AS planet ON scope=planet.server || '/' || planet.uid
            WHERE (? IS NULL OR scope=?) AND (recall=1 OR ?) AND (? OR page_kind IS NULL)""",
            (scope_name, scope_name, include_private, include_ideas))]
    for row in rows:
        row["book_extra_pictures"] = json.loads(row.pop("extras"))
    return rows


def book_picture(db, picture: dict, *, include_private: bool = False) -> bytes | None:
    """Read one original by its full journal coordinates, rechecking recall for assistants."""
    key = picture["scope"], picture["entry_id"]
    if "position" in picture:
        row = db.execute("""SELECT extra.image FROM journal_page_pictures AS extra
            JOIN journal_pages AS page ON page.scope=extra.scope AND page.id=extra.entry_id
            WHERE page.scope=? AND page.id=? AND (page.recall=1 OR ?) AND extra.position=?""",
                         (*key, include_private, picture["position"])).fetchone()
    else:
        row = db.execute("SELECT image FROM journal_pages WHERE scope=? AND id=? AND (recall=1 OR ?)",
                         (*key, include_private)).fetchone()
    return row["image"] if row is not None else None


def open_picture(book: Journal, planet: PlanetRole | None, entry_id: UUID, *, local_player: bool = False,
                 expected_saved_at: datetime | None = None, picture_number: int = 1) -> Image:
    stamp = expected_saved_at.isoformat() if expected_saved_at else None
    key = scope(planet), str(entry_id), local_player, stamp, stamp
    page = """journal_pages AS page WHERE page.scope=? AND page.id=? AND (page.recall=1 OR ?)
        AND (? IS NULL OR utc_instant(page.recorded_at)=utc_instant(?))"""
    with book.open() as db:
        if picture_number == 1:
            row = db.execute(f"SELECT image,image_format,image_sha256 FROM {page}", key).fetchone()
        else:
            row = db.execute(f"""SELECT image,image_format,image_sha256 FROM journal_page_pictures AS picture
                WHERE position=? AND EXISTS (SELECT 1 FROM {page} AND page.scope=picture.scope
                                                              AND page.id=picture.entry_id)""",
                             (picture_number, *key)).fetchone()
    return verified_picture(row)


def verified_picture(row) -> Image:
    """Return original bytes only if they still match the saved reference."""
    if not row or not row["image"]:
        raise ValueError("No picture is available for that page in this journal.")
    if sha256(row["image"]).hexdigest() != row["image_sha256"]:
        raise ValueError("The picture differs from the original saved bytes.")
    return Image(data=row["image"], format=row["image_format"])


def correct(book: Journal, planet: PlanetRole | None, entry_id: UUID, words: str) -> dict:
    """Keep the historical page alongside the player's current correction."""
    if not words.strip():
        raise ValueError("Give the player's correction in their own words.")
    now = datetime.now(UTC).isoformat()
    with book.open() as db:
        changed = db.execute("UPDATE journal_pages SET correction=?, corrected_at=? WHERE scope=? AND id=? AND recall=1",
                             (words, now, scope(planet), str(entry_id))).rowcount
        if not changed:
            raise ValueError("No such page in this journal.")
    return {"status": "corrected", "entry_id": str(entry_id), "scope": scope(planet), "corrected_at": now}


def edit_picture(book: Journal, planet: PlanetRole | None, entry_id: UUID, edit: PictureEdit,
                 replacement: Original | None) -> dict:
    """Keep the original page row and swap the ordered pictures in one SQLite transaction."""
    key = scope(planet), str(entry_id)
    with book.open() as db:
        db.execute("BEGIN IMMEDIATE" if edit.confirmed or edit.action == "add" else "BEGIN")
        row = db.execute("SELECT * FROM journal_pages WHERE scope=? AND id=? AND recall=1", key).fetchone()
        extras = db.execute("""SELECT image,image_format,image_sha256 FROM journal_page_pictures
            WHERE scope=? AND entry_id=? ORDER BY position""", key).fetchall() if row is not None else []
        receipt, originals = prepare_picture_edit(row, extras, ("single_player_journal", str(book.path), *key),
                                                  edit, replacement)
        if originals is not None:
            db.execute("""UPDATE journal_pages SET image=?,image_format=?,image_sha256=?,request_hash=?,
                picture_revision=?,undo_id=NULL WHERE scope=? AND id=?""",
                       (*edited_picture_fields(row, originals), *key))
            db.execute("DELETE FROM journal_page_pictures WHERE scope=? AND entry_id=?", key)
            insert_extra_pictures(db, key, originals[1:])
    return receipt


def forget(book: Journal, planet: PlanetRole | None, entry_id: UUID, *, local_player: bool = False) -> dict:
    key = scope(planet), str(entry_id)
    with book.open() as db:
        db.execute("BEGIN IMMEDIATE")
        changed = db.execute("DELETE FROM journal_pages WHERE scope=? AND id=? AND (recall=1 OR ?) RETURNING recall",
                             (*key, local_player)).fetchone()
        if changed and not changed["recall"]:
            db.execute("INSERT INTO journal_taken_back(scope,id) VALUES (?,?)", key)
    return {"status": "removed" if changed else "not_found", "entry_id": key[1], "scope": key[0],
            "message": PAGE_REMOVED if changed else "I couldn't find that page in this journal."}


def undo_save(book: Journal, planet: PlanetRole | None, entry_id: UUID, undo_id: UUID,
              expected_saved_at: datetime) -> dict:
    """Take back only the original, unchanged save in this journal."""
    key = scope(planet), str(entry_id)
    with book.open() as db:
        changed = db.execute("""DELETE FROM journal_pages WHERE scope=? AND id=? AND recall=1
            AND undo_id=? AND utc_instant(recorded_at)=utc_instant(?) AND corrected_at IS NULL""",
            (*key, str(undo_id), expected_saved_at.isoformat())).rowcount
        if changed:
            db.execute("INSERT INTO journal_taken_back(scope,id) VALUES (?,?)", key)
    return {"status": "removed" if changed else "not_undoable", "entry_id": key[1], "scope": key[0]}


class ArchivedPicture(BaseModel):
    image: str
    image_sha256: str


class ArchivedPage(BaseModel):
    """Full private backups carry original bytes and the retry identity of each page."""
    scope: str
    id: UUID
    recorded_at: AwareDatetime
    happened_at: AwareDatetime | None
    title: str
    player_text: str
    agent_note: str
    correction: str | None
    corrected_at: AwareDatetime | None
    image: str | None
    image_sha256: str | None
    extra_pictures: list[ArchivedPicture] | None = None
    request_hash: str
    recall: StrictBool
    place: str | None = None
    page_kind: PageKind | None = None


def export_pages(db: sqlite3.Connection) -> list[dict]:
    extras = {}
    for row in db.execute("SELECT * FROM journal_page_pictures ORDER BY scope,entry_id,position"):
        extras.setdefault((row["scope"], row["entry_id"]), []).append(
            {"image": base64.b64encode(row["image"]).decode(), "image_sha256": row["image_sha256"]})
    records = []
    for row in db.execute("SELECT * FROM journal_pages ORDER BY scope,id"):
        record = dict(row)
        record.pop("image_format")
        # A portable copy preserves the page without its source journal's pending edit and Undo state.
        record.pop("undo_id")
        record.pop("picture_revision")
        if record["page_kind"] is None:
            record.pop("page_kind")
        record["recall"] = bool(row["recall"])
        if row["image"]:
            record["image"] = base64.b64encode(row["image"]).decode()
        if pictures := extras.get((row["scope"], row["id"])):
            record["extra_pictures"] = pictures
        records.append(record)
    return records


def export_taken_back(db: sqlite3.Connection) -> list[dict]:
    """Preserve the take-back decision in a full backup without the deleted page."""
    return [dict(row) for row in db.execute("SELECT scope,id FROM journal_taken_back ORDER BY scope,id")]


class TakenBackPage(BaseModel):
    scope: str
    id: UUID


def restore_taken_back(db: sqlite3.Connection, records: list[dict]) -> None:
    """Restore only the replay identities from a full backup."""
    for record in records:
        page = TakenBackPage.model_validate(record)
        if page.scope != "personal":
            server, _, uid = page.scope.partition("/")
            PlanetRole(uid=uid, server=server)
        key = page.scope, str(page.id)
        if db.execute("SELECT 1 FROM journal_pages WHERE scope=? AND id=?", key).fetchone():
            raise ValueError("A backup cannot contain a page and its take-back decision.")
        db.execute("INSERT INTO journal_taken_back(scope,id) VALUES (?,?)", key)


def restore_pages(db: sqlite3.Connection, records: list[dict], *, allow_undated_corrections: bool = False) -> None:
    """Check original pictures and page contents before publishing the restored journal."""
    for record in records:
        page = ArchivedPage.model_validate(record)
        if page.scope != "personal":
            server, _, uid = page.scope.partition("/")
            PlanetRole(uid=uid, server=server)
        if page.extra_pictures:
            if page.image is None:
                raise ValueError("A multi-picture page is missing its first original.")
            encoded = [page.image, *(entry.image for entry in page.extra_pictures)]
            originals = original_pictures(None, encoded)
            if [item[2] for item in originals[1:]] != [entry.image_sha256 for entry in page.extra_pictures]:
                raise ValueError("A journal picture has changed since capture.")
        else:
            originals = original_pictures(page.image, None)
        data, kind, digest = originals[0] if originals else (None, None, None)
        event = page.happened_at.isoformat() if page.happened_at else None
        if page.place is not None and place_name(page.place) != page.place:
            raise ValueError("The journal page has an unreadable place name.")
        expected = fingerprint(page.title, page.player_text, page.agent_note, event, digest, page.place,
                               [item[2] for item in originals[1:]], page.page_kind)
        if digest != page.image_sha256 or expected != page.request_hash:
            raise ValueError("The journal page or its picture has changed since capture.")
        if page.correction is None and page.corrected_at is not None:
            raise ValueError("Incomplete journal correction.")
        if page.correction is not None and page.corrected_at is None and not allow_undated_corrections:
            raise ValueError("Incomplete journal correction.")
        db.execute("""
            INSERT INTO journal_pages(scope,id,request_hash,recorded_at,happened_at,title,player_text,
                                      agent_note,image,image_format,image_sha256,correction,corrected_at,recall,place,page_kind)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """, (page.scope, str(page.id), page.request_hash, page.recorded_at.isoformat(), event, page.title,
              page.player_text, page.agent_note, data, kind, digest, page.correction,
              page.corrected_at.isoformat() if page.corrected_at else None, page.recall, page.place, page.page_kind))
        insert_extra_pictures(db, (page.scope, str(page.id)), originals[1:])


def export_phone_pages(book: Journal, planet: PlanetRole | None, entry_ids: list[UUID], destination: Path,
                       *, selected_images: dict[UUID, set[str]] | None = None) -> dict:
    """Copy selected pages into one native restore packet. When importing an album, include only selected originals."""
    def apple_date(stamp: str) -> float:
        # Swift Codable's deferred Date uses seconds since 2001-01-01 UTC.
        return (datetime.fromisoformat(stamp) - datetime(2001, 1, 1, tzinfo=UTC)).total_seconds()

    records = []
    pictures = {}
    omitted = []
    with book.open() as db:
        db.execute("BEGIN")
        for entry_id in dict.fromkeys(entry_ids):
            row = db.execute("SELECT * FROM journal_pages WHERE scope=? AND id=?",
                             (scope(planet), str(entry_id))).fetchone()
            if not row:
                if selected_images is None:
                    raise ValueError("No such page in this journal.")
                omitted.append(str(entry_id))
                continue
            extra = db.execute("""SELECT image,image_format,image_sha256 FROM journal_page_pictures
                                  WHERE scope=? AND entry_id=? ORDER BY position""",
                               (scope(planet), str(entry_id))).fetchall()
            originals = {picture["image_sha256"]: verified_picture(picture).to_image_content().data
                         for picture in [row, *extra] if picture["image"] is not None}
            if selected_images is not None and set(originals) != selected_images[entry_id]:
                omitted.append(str(entry_id))
                continue
            pictures.update(originals)
            records.append({"id": str(entry_id).upper(), "title": row["title"], "playerText": row["player_text"],
                            "agentNote": row["agent_note"], "agentName": "MCP assistant" if row["agent_note"] else None,
                            "correction": row["correction"], "pictures": list(originals), "allowsRecall": bool(row["recall"]),
                            "place": row["place"], **({"idea": row["page_kind"]} if row["page_kind"] else {}),
                            "recordedAt": apple_date(row["recorded_at"]),
                            "happenedAt": apple_date(row["happened_at"]) if row["happened_at"] else None})
    if not records:
        return {"status": "no_pages", "pages": [], "pictures": 0, "omitted": omitted}
    index = json.dumps({"role": planet.model_dump() if planet else None, "pages": records},
                       ensure_ascii=False).encode("utf-8")
    packet = {"format": "petit-journal-v1", "index": base64.b64encode(index).decode("ascii"),
              "indexSHA256": sha256(index).hexdigest(), "pictures": pictures}
    write_private(destination, json.dumps(packet).encode("utf-8"))
    return {"status": "partial" if omitted else "exported", "pictures": len(pictures), "omitted": omitted,
            "pages": [{"entry_id": record["id"].lower(), "recall": record["allowsRecall"],
                       "pictures": len(record["pictures"])} for record in records]}


def export_phone_page(book: Journal, planet: PlanetRole | None, entry_id: UUID, destination: Path) -> dict:
    """Copy one local page without sharing an entire book."""
    result = export_phone_pages(book, planet, [entry_id], destination)
    return {"status": result["status"], **result["pages"][0]}


def album_date(path: Path) -> datetime | None:
    """Game album filenames can suggest a UTC instant. Callers explicitly choose to use it."""
    stem = path.stem
    if len(stem) != 13 or not stem.isascii() or not stem.isdecimal():
        return None
    captured = datetime.fromtimestamp(int(stem) / 1000, tz=UTC)
    return captured if captured <= datetime.now(UTC) else None


def import_moments(book: Journal, planet: PlanetRole | None, selections: list[Path], *,
                   use_album_dates: bool, happened_at: datetime | None = None,
                   title: str = "", player_text: str = "", recall: bool = True) -> dict:
    """Keep one original per page. A retry preserves any page that already has that picture."""
    files = []
    for selected in selections:
        if selected.is_dir():
            files.extend(sorted(path for path in selected.iterdir() if path.is_file() and
                                path.suffix.lower() in {".png", ".jpg", ".jpeg"}))
        else:
            files.append(selected)
    receipts = []
    for path in files:
        try:
            encoded = base64.b64encode(path.read_bytes()).decode("ascii")
            _, _, digest = picture(encoded)
        except (OSError, ValueError):
            receipts.append({"file": path.name, "status": "unreadable"})
            continue
        with book.open() as db:
            existing = db.execute("""SELECT p.id,p.recall FROM journal_pages p WHERE p.scope=? AND
                (p.image_sha256=? OR EXISTS (SELECT 1 FROM journal_page_pictures extra
                    WHERE extra.scope=p.scope AND extra.entry_id=p.id AND extra.image_sha256=?))
                ORDER BY p.recorded_at,p.id LIMIT 1""", (scope(planet), digest, digest)).fetchone()
        if existing:
            receipts.append({"file": path.name, "status": "already_saved", "entry_id": existing["id"],
                             "image_sha256": digest, "recall": bool(existing["recall"])})
            continue
        try:
            captured = album_date(path) if use_album_dates else happened_at
            entry = uuid5(NAMESPACE_URL, f"petit-journal-moment:{scope(planet)}:{digest}")
            saved = save(book, planet, entry, title, player_text, "", captured, encoded, recall=recall)
            receipts.append({"file": path.name, **saved})
        except ValueError:
            receipts.append({"file": path.name, "status": "not_saved"})
    unreadable = sum(row["status"] == "unreadable" for row in receipts)
    not_saved = sum(row["status"] in {"not_saved", "taken_back"} for row in receipts)
    status = "complete"
    if not receipts:
        status = "no_images"
    elif unreadable or not_saved:
        status = "partial"
    return {"status": status, "scope": scope(planet), "files": receipts,
            "saved": sum(row["status"] == "saved" for row in receipts),
            "already_saved": sum(row["status"] == "already_saved" for row in receipts),
            "unreadable": unreadable, "not_saved": not_saved}


def main(argv: list[str] | None = None) -> None:
    """Local player capture for clients without an image attachment transport."""
    parser = argparse.ArgumentParser(description="Save a page for your private companion to recall.")
    parser.add_argument("--state-dir", required=True, type=Path)
    parser.add_argument("--image", type=Path, action="append", help="PNG or JPEG original. Repeat to keep them in order.")
    parser.add_argument("--moments", type=Path, nargs="+", help="Save separate pages from selected PNG or JPEG files or one level of an album folder")
    parser.add_argument("--use-album-dates", action="store_true", help="Confirm timestamp filenames as capture dates for the selected moments")
    parser.add_argument("--phone-packet", type=Path, help="Copy the selected moments to one private Planet Journal restore file")
    parser.add_argument("--text", default="", help="Your own words")
    parser.add_argument("--title", default="")
    parser.add_argument("--happened-at", type=datetime.fromisoformat, help="ISO date and time with offset")
    parser.add_argument("--uid")
    parser.add_argument("--server")
    parser.add_argument("--entry-id", type=UUID, help="Reuse a previous UUID only for an identical retry")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--private", action="store_true", help="Save for local reading only")
    mode.add_argument("--set-recall", choices=["on", "off"], help="Change assistant recall for --entry-id")
    mode.add_argument("--browse", action="store_true", help="Show local entries including private pages")
    mode.add_argument("--copy-picture", type=Path, help="Copy the original for --entry-id into a new file")
    mode.add_argument("--export-page", type=Path, help="Write one private page for the phone's restore preview")
    mode.add_argument("--delete", action="store_true", help="Permanently remove --entry-id and its picture")
    parser.add_argument("--offset", type=int, default=0, help="Skip this many entries when browsing")
    parser.add_argument("--picture-number", type=int, default=1, help="Number of the original to copy, starting at 1")
    args = parser.parse_args(argv)
    if args.offset < 0 or (args.offset and not args.browse):
        parser.error("Use a nonnegative --offset with --browse.")
    if args.picture_number < 1 or (args.picture_number != 1 and not args.copy_picture):
        parser.error("Use a positive --picture-number with --copy-picture.")
    needs_id = args.set_recall or args.copy_picture or args.export_page or args.delete
    if needs_id and not args.entry_id:
        parser.error("Specify the page with --entry-id.")
    if (args.browse or needs_id) and (
        args.text or args.title or args.happened_at or args.image or args.moments
    ):
        parser.error("Save a new page separately.")
    if args.moments and (args.image or args.entry_id):
        parser.error("Import moments separately from a single-page save.")
    if args.use_album_dates and (not args.moments or args.happened_at):
        parser.error("Use album dates only for a batch without a supplied capture time.")
    if args.phone_packet and (not args.moments or args.phone_packet.exists()):
        parser.error("Choose a new phone packet filename with --moments.")
    if args.happened_at and args.happened_at.utcoffset() is None:
        parser.error("Include a timezone offset or leave the event time unknown.")
    if (args.uid is None) != (args.server is None):
        parser.error("Give both --uid and --server, or neither for a personal page.")
    try:
        role = PlanetRole(uid=args.uid, server=args.server) if args.uid is not None else None
        book = Journal(args.state_dir / "companion.sqlite3")
        if args.browse:
            receipt = search(book, role, "", "all", args.entry_id, 20, args.offset, local_player=True)
        elif args.set_recall:
            receipt = set_recall(book, role, args.entry_id, args.set_recall == "on")
        elif args.delete:
            receipt = forget(book, role, args.entry_id, local_player=True)
        elif args.export_page:
            receipt = export_phone_page(book, role, args.entry_id, args.export_page)
        elif args.copy_picture:
            original = open_picture(book, role, args.entry_id, local_player=True,
                                    picture_number=args.picture_number).to_image_content()
            write_private(args.copy_picture, base64.b64decode(original.data))
            receipt = {"status": "copied", "entry_id": str(args.entry_id), "type": original.mimeType}
        elif args.moments:
            receipt = import_moments(book, role, args.moments, use_album_dates=args.use_album_dates,
                                     happened_at=args.happened_at, title=args.title, player_text=args.text,
                                     recall=not args.private)
            if args.phone_packet:
                selected = {}
                for row in receipt["files"]:
                    if row["status"] in {"saved", "already_saved"}:
                        selected.setdefault(UUID(row["entry_id"]), set()).add(row["image_sha256"])
                receipt["phone_packet"] = export_phone_pages(book, role, list(selected), args.phone_packet,
                                                            selected_images=selected)
        else:
            encoded = [base64.b64encode(path.read_bytes()).decode() for path in (args.image or [])]
            image = encoded[0] if len(encoded) == 1 else None
            receipt = save(book, role, args.entry_id or uuid4(), args.title, args.text, "", args.happened_at,
                           image, recall=not args.private, pictures_base64=encoded if len(encoded) > 1 else None)
    except (OSError, sqlite3.Error, ValueError) as error:
        parser.exit(1, f"Journal operation failed ({type(error).__name__}). Check the page ID, planet, file and destination.\n")
    print(json.dumps(receipt))
    if args.moments and (receipt["status"] != "complete" or
                         (args.phone_packet and receipt["phone_packet"]["status"] != "exported")):
        parser.exit(1)


if __name__ == "__main__":
    main()
