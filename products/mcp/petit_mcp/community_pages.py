"""Player-scoped, explicitly shared journal pages in the community workspace."""

import asyncio
import base64
from datetime import UTC, datetime
from hashlib import sha256
import json
from typing import Annotated, Any, Literal
from uuid import UUID, uuid4

from anyio import CancelScope
from mcp.server.fastmcp import FastMCP, Image
from mcp.types import CallToolResult, ToolAnnotations
from pydantic import AwareDatetime, Field, StrictBool

from . import book, pages
from .attachments import ChatAttachment, read_attachment
from .ingredients import PlanetRole

CREATE_PAGES = """CREATE TABLE IF NOT EXISTS petit_journal_pages (
    issuer text NOT NULL, player text NOT NULL, scope text NOT NULL, entry_id text NOT NULL,
    request_hash text NOT NULL, recorded_at timestamptz NOT NULL, happened_at timestamptz,
    title text NOT NULL, player_text text NOT NULL, agent_note text NOT NULL,
    image bytea, image_format text, image_sha256 text, correction text, corrected_at timestamptz, undo_id text,
    recall boolean NOT NULL DEFAULT true, place text,
    PRIMARY KEY (issuer,player,scope,entry_id))"""

CREATE_TAKEN_BACK = """CREATE TABLE IF NOT EXISTS petit_journal_taken_back (
    issuer text NOT NULL, player text NOT NULL, scope text NOT NULL, entry_id text NOT NULL,
    PRIMARY KEY (issuer,player,scope,entry_id))"""


async def lock_journal(conn, owner: tuple[str, str], *, for_clear: bool = False):
    """Serialize journal writes with workspace clear, including absent page identities."""
    key = json.dumps(["journal_workspace", *owner])
    if for_clear:
        # Clear needs its repeatable-read snapshot after waiting for any writer.
        # Its dedicated connection holds the session lock until it closes, even on failure.
        await conn.execute("SELECT pg_advisory_lock(hashtextextended(%s, 0))", (key,))
        await conn.commit()
    else:
        await conn.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))", (key,))


async def is_taken_back(conn, key) -> bool:
    result = await conn.execute("""SELECT 1 FROM petit_journal_taken_back
        WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", key)
    return bool(await result.fetchone())


async def edit_picture(conn, key: tuple[str, str, str, str], edit: pages.PictureEdit,
                       replacement: pages.Original | None) -> dict:
    """Read and, if confirmed, rewrite the pictures under the caller's workspace lock."""
    row = await (await conn.execute("""SELECT * FROM petit_journal_pages
        WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s AND recall""", key)).fetchone()
    extras = await (await conn.execute("""SELECT image,image_format,image_sha256 FROM petit_journal_page_pictures
        WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s ORDER BY position""", key)).fetchall() if row else []
    receipt, originals = pages.prepare_picture_edit(row, extras, ("hosted_workspace", *key), edit, replacement)
    if originals is not None:
        await conn.execute("""UPDATE petit_journal_pages SET image=%s,image_format=%s,image_sha256=%s,request_hash=%s,
            picture_revision=%s,undo_id=NULL WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""",
                           (*pages.edited_picture_fields(row, originals), *key))
        await conn.execute("""DELETE FROM petit_journal_page_pictures
            WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", key)
        await insert_extra_pictures(conn, key, originals[1:])
    return receipt


async def insert_extra_pictures(conn, key: tuple[str, str, str, str], originals: list[pages.Original]) -> None:
    if originals:
        async with conn.cursor() as cursor:
            await cursor.executemany("INSERT INTO petit_journal_page_pictures VALUES (%s,%s,%s,%s,%s,%s,%s,%s)",
                                     [(*key, number, *original) for number, original in enumerate(originals, 2)])


CREATE_PICTURES = """CREATE TABLE IF NOT EXISTS petit_journal_page_pictures (
    issuer text NOT NULL, player text NOT NULL, scope text NOT NULL, entry_id text NOT NULL,
    position integer NOT NULL, image bytea NOT NULL, image_format text NOT NULL, image_sha256 text NOT NULL,
    PRIMARY KEY (issuer,player,scope,entry_id,position),
    FOREIGN KEY (issuer,player,scope,entry_id) REFERENCES petit_journal_pages ON DELETE CASCADE)"""

COLUMNS = """scope,entry_id,recorded_at,happened_at,title,place,player_text,agent_note,
             image_format,image_sha256,correction,corrected_at,recall,
             COALESCE((SELECT jsonb_agg(jsonb_build_object('number',position,'format',picture.image_format,
                                                           'sha256',picture.image_sha256) ORDER BY position)
                       FROM petit_journal_page_pictures AS picture
                       WHERE (picture.issuer,picture.player,picture.scope,picture.entry_id) =
                             (page.issuer,page.player,page.scope,page.entry_id)), '[]'::jsonb) AS extra_pictures"""


async def records(conn, owner: tuple[str, str], scope: str | None = None, entry_id: UUID | None = None) -> list[dict]:
    """The workspace export contains stable references. Only an explicit picture open reads bytes."""
    query = f"SELECT {COLUMNS} FROM petit_journal_pages AS page WHERE issuer=%s AND player=%s AND recall"
    params = list(owner)
    if scope is not None:
        query += " AND scope=%s"
        params.append(scope)
    if entry_id is not None:
        query += " AND entry_id=%s"
        params.append(str(entry_id))
    query += " ORDER BY scope,coalesce(happened_at,recorded_at) DESC,recorded_at DESC,entry_id"
    rows = await (await conn.execute(query, params)).fetchall()
    for row in rows:
        for field in ("recorded_at", "happened_at", "corrected_at"):
            if row[field]:
                row[field] = row[field].astimezone(UTC).isoformat()
        row["pictures"] = pages.picture_references(row["image_format"], row["image_sha256"], row.pop("extra_pictures"))
    return rows


async def book_rows(conn, owner: tuple[str, str], scope: str) -> list[dict]:
    """Recallable pages for a keepsake, with each picture's stored size but no picture."""
    result = await conn.execute(f"""SELECT {COLUMNS},octet_length(image) AS image_size FROM petit_journal_pages AS page
        WHERE issuer=%s AND player=%s AND scope=%s AND recall""", (*owner, scope))
    rows = await result.fetchall()
    for row in rows:
        row["recall"] = bool(row["recall"])
        for field in ("recorded_at", "happened_at", "corrected_at"):
            if row[field]:
                row[field] = row[field].astimezone(UTC).isoformat()
    return rows


async def book_pictures(conn, owner: tuple[str, str], scope: str, entry_ids: list[str]) -> dict[str, bytes]:
    """The originals of the chosen pages only, keyed by lower-case page ID."""
    result = await conn.execute("""SELECT entry_id,image FROM petit_journal_pages
        WHERE issuer=%s AND player=%s AND scope=%s AND recall AND image IS NOT NULL AND entry_id = ANY(%s)""",
        (*owner, scope, list(entry_ids)))
    return {row["entry_id"].lower(): bytes(row["image"]) for row in await result.fetchall()}


async def combined_book_rows(conn, owner: tuple[str, str]) -> list[dict]:
    """Read only this authenticated player's recallable pages and picture sizes across journals."""
    result = await conn.execute("""
        SELECT scope,entry_id,recorded_at,happened_at,title,place,player_text,agent_note,correction,recall,
               image_format,image_sha256,octet_length(image) AS image_size,planet.name AS planet_name,
               COALESCE((SELECT jsonb_agg(jsonb_build_object('position',position,'image_format',extra.image_format,
                   'image_sha256',extra.image_sha256,'image_size',octet_length(extra.image)) ORDER BY position)
                   FROM petit_journal_page_pictures AS extra
                   WHERE (extra.issuer,extra.player,extra.scope,extra.entry_id) =
                         (page.issuer,page.player,page.scope,page.entry_id)), '[]'::jsonb) AS book_extra_pictures
        FROM petit_journal_pages AS page LEFT JOIN petit_told_planets AS planet
          ON (planet.issuer,planet.player)=(page.issuer,page.player) AND page.scope=planet.server || '/' || planet.uid
        WHERE page.issuer=%s AND page.player=%s AND page.recall""", owner)
    rows = await result.fetchall()
    for row in rows:
        for field in ("recorded_at", "happened_at"):
            if row[field]:
                row[field] = row[field].astimezone(UTC).isoformat()
    return rows


async def combined_book_picture(conn, owner: tuple[str, str], picture: dict) -> bytes | None:
    """Recheck recall with the issuer, player, journal and page on every original read."""
    key = (*owner, picture["scope"], picture["entry_id"])
    if "position" in picture:
        result = await conn.execute("""SELECT extra.image FROM petit_journal_page_pictures AS extra
            JOIN petit_journal_pages AS page USING (issuer,player,scope,entry_id)
            WHERE page.issuer=%s AND page.player=%s AND page.scope=%s AND page.entry_id=%s AND page.recall
            AND extra.position=%s""", (*key, picture["position"]))
    else:
        result = await conn.execute("""SELECT image FROM petit_journal_pages
            WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s AND recall""", key)
    row = await result.fetchone()
    return bytes(row["image"]) if row and row["image"] is not None else None


PRIVATE_PAGE_LIMIT = 20


def verified_base64(image: bytes | None, digest: str | None) -> str | None:
    """Encode an original for its owner only if it still matches the saved reference."""
    if not image and not digest:
        return None
    if not image or sha256(image).hexdigest() != digest:
        raise ValueError("A saved original failed its integrity check.")
    return base64.b64encode(image).decode("ascii")


async def private_records(conn, owner: tuple[str, str], scope: str | None, entry_id: UUID | None,
                          offset: int) -> dict:
    """Owner recovery only. Discover withheld pages or retrieve one scoped original."""
    if entry_id is not None and scope is None:
        raise ValueError("An original requires its exact journal scope.")
    columns = COLUMNS + (",image" if entry_id else "")
    query = f"SELECT {columns} FROM petit_journal_pages AS page WHERE issuer=%s AND player=%s AND NOT recall"
    params = list(owner)
    if scope is not None:
        query += " AND scope=%s"
        params.append(scope)
    if entry_id is not None:
        query += " AND entry_id=%s"
        params.append(str(entry_id))
    query += " ORDER BY recorded_at DESC,scope,entry_id LIMIT %s OFFSET %s"
    result = await conn.execute(query, (*params, PRIVATE_PAGE_LIMIT + 1, offset))
    rows = await result.fetchall()
    next_offset = offset + PRIVATE_PAGE_LIMIT if len(rows) > PRIVATE_PAGE_LIMIT else None
    rows = rows[:PRIVATE_PAGE_LIMIT]
    for row in rows:
        for field in ("recorded_at", "happened_at", "corrected_at"):
            if row[field]:
                row[field] = row[field].astimezone(UTC).isoformat()
        row["pictures"] = pages.picture_references(row["image_format"], row["image_sha256"], row.pop("extra_pictures"))
        if entry_id:
            row["image_base64"] = verified_base64(row.pop("image"), row["image_sha256"])
            extra = await conn.execute("""SELECT position,image FROM petit_journal_page_pictures
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", (*owner, row["scope"], row["entry_id"]))
            originals = {picture["position"]: picture["image"] for picture in await extra.fetchall()}
            for reference in row["pictures"][1:]:
                reference["image_base64"] = verified_base64(originals.get(reference["number"]), reference["sha256"])
    return {"scope": scope, "pages": rows, "next_offset": next_offset}


async def is_private(conn, key) -> bool:
    result = await conn.execute("""SELECT 1 FROM petit_journal_pages
        WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s AND NOT recall""", key)
    return bool(await result.fetchone())


def register(app: FastMCP, journal, player_subject, write_allowed) -> book.Shelf:
    """Bind the same verified issuer and subject as the workspace's other stored observations."""
    def owner(*, write: bool = False) -> tuple[str, str]:
        return journal.settings.issuer, player_subject(write=write)

    # Made files wait here for their owner. A page taken back or withdrawn also takes back every waiting file holding it.
    shelf = book.Shelf()
    making = book.Making()

    def private_unavailable(planet: PlanetRole | None, entry_id: UUID) -> dict | None:
        if journal.settings.private_journal_client_id and journal.settings.owner_oauth:
            return None
        return {"status": "owner_recovery_unavailable", "scope": pages.scope(planet), "entry_id": str(entry_id),
                "message": "Nothing changed. This workspace has no separate owner journal access. "
                           "Keep the page just for yourself in your local journal on your device instead."}

    async def save(player: tuple[str, str], entry_id: UUID, title: str, player_text: str, agent_note: str,
                   happened_at: datetime | None, image_base64: str | None, planet: PlanetRole | None,
                   place: str | None = None, pictures_base64: list[str] | None = None, *,
                   keep_private: bool = False) -> dict:
        if keep_private and (unavailable := private_unavailable(planet, entry_id)):
            return unavailable
        originals = pages.original_pictures(image_base64, pictures_base64, bounded=True)
        image, kind, digest = originals[0] if originals else (None, None, None)
        place = pages.place_name(place)
        if not (player_text.strip() or agent_note.strip() or image):
            raise ValueError("Include words or an original picture.")
        event = happened_at.isoformat() if happened_at else None
        fingerprint = pages.fingerprint(title, player_text, agent_note, event, digest, place,
                                        [item[2] for item in originals[1:]])
        key = (*player, pages.scope(planet), str(entry_id))
        undo_id = None if keep_private else str(uuid4())
        async with journal.connect() as conn:
            await lock_journal(conn, player)
            if await is_taken_back(conn, key):
                return pages.taken_back_receipt(key[2], key[3], "hosted_workspace")
            if await is_private(conn, key):
                return pages.private_receipt(key[2], key[3], "hosted_workspace")
            created = await conn.execute("""INSERT INTO petit_journal_pages
                (issuer,player,scope,entry_id,request_hash,recorded_at,happened_at,title,player_text,
                 agent_note,image,image_format,image_sha256,undo_id,place,recall)
                VALUES (%s,%s,%s,%s,%s,now(),%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
                ON CONFLICT DO NOTHING""", (*key, fingerprint, happened_at, title, player_text, agent_note, image, kind, digest,
                                            undo_id, place, not keep_private))
            result = await conn.execute("""SELECT request_hash,recorded_at,player_text,agent_note,correction,recall FROM petit_journal_pages
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", key)
            row = await result.fetchone()
            if not row or row["request_hash"] != fingerprint or row["recall"] == keep_private:
                raise ValueError("This page ID could not be reused. Check the existing page before retrying.")
            if created.rowcount:
                await insert_extra_pictures(conn, key, originals[1:])
        if keep_private:
            return pages.private_receipt(key[2], key[3], "hosted_workspace")
        return {"status": "saved" if created.rowcount else "already_saved", "scope": pages.scope(planet),
                "entry_id": str(entry_id), "recorded_at": row["recorded_at"].astimezone(UTC).isoformat(), "happened_at": event,
                "image_saved": image is not None, "image_sha256": digest,
                "pictures": pages.picture_references(kind, digest, pages.extra_references(originals)),
                "title": title, "place": place, "recall": True,
                "storage": "hosted_workspace", "player_text": row["player_text"], "agent_note": row["agent_note"],
                "correction": row["correction"], "undo_id": undo_id if created.rowcount else None}

    read = ToolAnnotations(readOnlyHint=True, destructiveHint=False, openWorldHint=False)
    edit = ToolAnnotations(readOnlyHint=False, destructiveHint=True, openWorldHint=False)

    @app.tool(meta=pages.KEPT_PAGE_META,
              annotations=ToolAnnotations(readOnlyHint=False, destructiveHint=False, idempotentHint=True, openWorldHint=False))
    async def remember_journal_page(entry_id: UUID, title: str = "", player_text: str = "", agent_note: str = "",
                                    happened_at: AwareDatetime | None = None, image_base64: str | None = None,
                                    planet: pages.PagePlanet = None, pictures_base64: list[str] | None = None,
                                    place: pages.Place | None = None, keep_private: StrictBool = False) -> dict[str, Any]:
        """Only on request, save this to the hosted workspace.
        Tell the player that the page was saved on the workspace server.
        Use a fresh UUID per page, reuse for retries. Separate exact player words from your notes.
        A taken_back result honors Undo. A private result honors withdrawn recall; never bypass it by resaving.
        Use a fresh UUID only on a new explicit keep request.
        Supply one original with image_base64 or originals in order with pictures_base64 (20 MiB combined).
        Supply only actual PNG or JPEG bytes. Use remember_journal_attachment for a ChatGPT file.
        Use place for their named corner. For "just for me" or "not even you," pass keep_private=true on the first save.
        If owner recovery is unavailable, explain before saving anything and suggest the local journal on their device.
        Never retry as a recallable save. A private page stays in their journal; this chat keeps earlier words and pictures."""
        return await save(owner(write=True), entry_id, title, player_text, agent_note, happened_at, image_base64, planet,
                          place, pictures_base64, keep_private=keep_private)

    @app.tool(meta={**pages.KEPT_PAGE_META, "openai/fileParams": ["picture"]},
              annotations=ToolAnnotations(readOnlyHint=False, destructiveHint=False, idempotentHint=True, openWorldHint=True))
    async def remember_journal_attachment(picture: ChatAttachment, entry_id: UUID, title: str = "",
                                          player_text: str = "", agent_note: str = "",
                                          happened_at: AwareDatetime | None = None,
                                          planet: pages.PagePlanet = None,
                                          place: pages.Place | None = None,
                                          keep_private: StrictBool = False) -> dict[str, Any]:
        """When asked to save an attached picture to this hosted workspace, keep the original and both voices.
        Tell the player that the picture was saved on the workspace server.
        Authorized workspace readers can open recallable pages. Reuse the page UUID on retry.
        A taken_back result honors Undo; a private result honors withdrawn recall.
        Use a fresh UUID only on a new explicit keep request. Never substitute a caption.
        For "just for me," pass keep_private=true. If owner recovery is unavailable, explain before saving
        and suggest the local journal on their device. Never retry as a recallable save. This chat keeps earlier copies."""
        player = owner(write=True)
        if keep_private and (unavailable := private_unavailable(planet, entry_id)):
            return unavailable
        key = (*player, pages.scope(planet), str(entry_id))
        async with journal.connect() as conn:
            await lock_journal(conn, player)
            if await is_taken_back(conn, key):
                return pages.taken_back_receipt(key[2], key[3], "hosted_workspace")
            if await is_private(conn, key):
                return pages.private_receipt(key[2], key[3], "hosted_workspace")
        encoded = await asyncio.to_thread(read_attachment, picture)
        return await save(player, entry_id, title, player_text, agent_note, happened_at, encoded, planet, place,
                          keep_private=keep_private)

    @app.tool(annotations=read)
    async def search_journal_pages(query: str = "", voice: pages.Voice = "all", entry_id: UUID | None = None,
                                   planet: PlanetRole | None = None, limit: Annotated[int, Field(ge=1, le=50)] = 10,
                                   offset: Annotated[int, Field(ge=0)] = 0, since: AwareDatetime | None = None,
                                   before: AwareDatetime | None = None, pictures_only: bool = False,
                                   oldest_first: bool = False) -> dict[str, Any]:
        """Recall the reasons behind earlier choices in this workspace. Omit planet for personal pages.
        Use since (inclusive) and before (exclusive) with time zones for the event time, falling back to save time.
        Set pictures_only for screenshots. Set oldest_first to find when something was first written down.
        matching_pages counts every match. All query terms must appear in the selected voices or page title, in any order.
        Search reads page text. Use show_journal_page to show the player one page with its picture.
        Use all voices for current advice. Read player corrections first. Open pictures separately."""
        player = owner()
        async with journal.connect() as conn:
            rows = await records(conn, player, None if entry_id is None else pages.scope(planet), entry_id)
        filters = {"since": since, "before": before, "pictures_only": pictures_only}
        here = [row for row in rows if row["scope"] == pages.scope(planet)]
        answer = pages.search_results(here, planet, query, voice, limit, offset, oldest_first=oldest_first, **filters)
        if entry_id is None and not offset:
            answer |= pages.other_journals(rows, planet, query, voice, **filters)
        return answer

    @app.tool(meta=pages.KEPT_PAGE_META, annotations=read, structured_output=False)
    async def show_journal_page(entry_id: UUID, planet: PlanetRole | None = None,
                                expected_saved_at: AwareDatetime | None = None) -> CallToolResult:
        """Show the player one saved page with its picture in chat. Find it with search_journal_pages first.
        Use its planet and recorded_at as expected_saved_at. Without a card give the saved words and date, and say
        that a chat with cards can show the picture."""
        player = owner()
        scope_name = pages.scope(planet)
        async with journal.connect() as conn:
            rows = await records(conn, player, scope_name, entry_id)
        return pages.opened_page(rows, scope_name, "hosted_workspace", expected_saved_at,
                                 write_allowed=write_allowed())

    @app.tool(annotations=read, structured_output=False)
    async def open_journal_picture(entry_id: UUID, planet: PlanetRole | None = None,
                                   expected_saved_at: AwareDatetime | None = None,
                                   picture_number: Annotated[int, Field(ge=1)] = 1) -> Image:
        """Open an original picture to look at yourself. Use show_journal_page to show it to the player.
        Use the same planet and a picture_number from the page."""
        key = (*owner(), pages.scope(planet), str(entry_id), expected_saved_at, expected_saved_at)
        # Every original follows its page's current recall choice and save time.
        page = """petit_journal_pages AS page WHERE page.issuer=%s AND page.player=%s AND page.scope=%s
            AND page.entry_id=%s AND page.recall AND (%s::timestamptz IS NULL OR page.recorded_at=%s)"""
        async with journal.connect() as conn:
            if picture_number == 1:
                result = await conn.execute(f"SELECT image,image_format,image_sha256 FROM {page}", key)
            else:
                result = await conn.execute(f"""SELECT picture.image,picture.image_format,picture.image_sha256
                    FROM petit_journal_page_pictures AS picture WHERE picture.position=%s AND EXISTS (
                        SELECT 1 FROM {page} AND (page.issuer,page.player,page.scope,page.entry_id) =
                                                 (picture.issuer,picture.player,picture.scope,picture.entry_id))""",
                    (picture_number, *key))
            row = await result.fetchone()
        return pages.verified_picture(row)

    @app.tool(meta=pages.KEPT_PAGE_META,
              annotations=ToolAnnotations(readOnlyHint=False, destructiveHint=False, idempotentHint=True, openWorldHint=False))
    async def keep_journal_page_private(entry_id: UUID, expected_saved_at: AwareDatetime,
                                        expected_storage: Literal["hosted_workspace"],
                                        planet: PlanetRole | None = None) -> dict[str, Any]:
        """On explicit request to hide an existing page from yourself, find the exact page with search_journal_pages.
        Pass its planet, recorded_at as expected_saved_at and expected_storage=hosted_workspace.
        Confirm only on status private. The page stays in their journal,
        this chat retains earlier words and pictures, and owner journal access stays separate from the assistant.
        If owner recovery is unavailable, explain nothing changed and suggest their local journal instead."""
        key = (*owner(write=True), pages.scope(planet), str(entry_id))
        if unavailable := private_unavailable(planet, entry_id):
            return unavailable
        async with journal.connect() as conn:
            await lock_journal(conn, key[:2])
            result = await conn.execute("""UPDATE petit_journal_pages SET recall=false,undo_id=NULL
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s AND recorded_at=%s""",
                (*key, expected_saved_at))
            if result.rowcount:
                await conn.execute("""DELETE FROM petit_deleted_goal_pages
                    WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", key)
        if result.rowcount:
            shelf.drop(key[:2], [key[2:]])
            return pages.private_receipt(key[2], key[3], "hosted_workspace")
        return {"status": "not_current", "scope": key[2], "entry_id": key[3]}

    @app.tool(description=pages.CORRECT_PAGE_DESCRIPTION, meta=pages.PICTURE_EDIT_FILE_META,
              annotations=ToolAnnotations(readOnlyHint=False, destructiveHint=True, openWorldHint=True))
    async def correct_journal_page(entry_id: UUID, player_correction: str | None = None,
                                   planet: PlanetRole | None = None, *, picture_edit: pages.PictureEdit | None = None,
                                   replacement_picture: ChatAttachment | None = None) -> dict[str, Any]:
        key = (*owner(write=True), pages.scope(planet), str(entry_id))
        pages.check_page_edit(player_correction, picture_edit, replacement_picture)
        if picture_edit is not None:
            replacement = await asyncio.to_thread(picture_edit.replacement, replacement_picture)
            # A cancelled MCP request must not strand waiting copies after a successful commit.
            with CancelScope(shield=picture_edit.confirmed):
                async with journal.connect() as conn:
                    await lock_journal(conn, key[:2])
                    receipt = await edit_picture(conn, key, picture_edit, replacement)
                    if receipt["status"] in {"removed", "replaced"}:
                        await conn.commit()
                        shelf.drop(key[:2], [key[2:]])
            return receipt
        if not player_correction.strip():
            raise ValueError("Supply the player's correction.")
        async with journal.connect() as conn:
            await lock_journal(conn, key[:2])
            result = await conn.execute("""UPDATE petit_journal_pages SET correction=%s, corrected_at=now()
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s AND recall RETURNING corrected_at""",
                (player_correction, *key))
            row = await result.fetchone()
            if not row:
                raise ValueError("No such page in this journal.")
        return {"status": "corrected", "entry_id": str(entry_id), "scope": pages.scope(planet),
                "corrected_at": row["corrected_at"].isoformat()}

    @app.tool(annotations=edit)
    async def forget_journal_page(entry_id: UUID, planet: PlanetRole | None = None) -> dict[str, Any]:
        """On explicit request remove one page and all its pictures from this workspace. Other copies remain separate."""
        key = (*owner(write=True), pages.scope(planet), str(entry_id))
        async with journal.connect() as conn:
            await lock_journal(conn, key[:2])
            result = await conn.execute("""DELETE FROM petit_journal_pages
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s AND recall""", key)
        if result.rowcount:
            shelf.drop(key[:2], [key[2:]])
        return {"status": "removed" if result.rowcount else "not_found", "entry_id": str(entry_id), "scope": pages.scope(planet)}

    @app.tool(annotations=edit)
    async def undo_journal_save(entry_id: UUID, undo_id: UUID, expected_saved_at: AwareDatetime,
                                planet: PlanetRole | None = None) -> dict[str, Any]:
        """On request undo a newly saved page using its original workspace save receipt and planet.
        Never substitute forget_journal_page if this refuses an old, changed or copied page."""
        key = (*owner(write=True), pages.scope(planet), str(entry_id))
        async with journal.connect() as conn:
            await lock_journal(conn, key[:2])
            result = await conn.execute("""DELETE FROM petit_journal_pages
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s
                  AND recall AND undo_id=%s AND recorded_at=%s AND corrected_at IS NULL""",
                (*key, str(undo_id), expected_saved_at))
            if result.rowcount:
                await conn.execute("""INSERT INTO petit_journal_taken_back(issuer,player,scope,entry_id)
                    VALUES (%s,%s,%s,%s)""", key)
        if result.rowcount:
            shelf.drop(key[:2], [key[2:]])
        return {"status": "removed" if result.rowcount else "not_undoable", "entry_id": str(entry_id), "scope": pages.scope(planet)}

    view = {"ui": {"resourceUri": "ui://petit-planet/journal-book-v1.html"}}
    made = ToolAnnotations(readOnlyHint=True, destructiveHint=False, idempotentHint=False, openWorldHint=False)

    @app.tool(title="Make a little book to keep", meta=view, annotations=made, description=book.BOOK_DESCRIPTION)
    async def make_journal_book(title: book.Title, planet: PlanetRole | None = None, since: AwareDatetime | None = None,
                                before: AwareDatetime | None = None, voice: pages.Voice = "all",
                                pages_in_order: Annotated[list[book.PageReference], Field(max_length=book.MAX_BOOK_PAGES)] | None = None,
                                leave_out: Annotated[list[book.PageReference], Field(max_length=book.MAX_BOOK_PAGES)] | None = None,
                                first_page: book.PageReference | None = None, last_page: book.PageReference | None = None,
                                opening_words: book.Words = "", assistant_words: book.Words = "",
                                assistant_name: book.AssistantName = "",
                                time_zone: book.TimeZone | None = None, all_journals: bool = False,
                                language: book.BookLanguage = "en") -> CallToolResult:
        player, scope = owner(), pages.scope(planet)
        book.validate_scope(all_journals, planet, opening_words, assistant_words)
        async with making.turn():
            began = shelf.begin()
            async with journal.connect() as conn:
                rows = (book.combined_rows(await combined_book_rows(conn, player), language) if all_journals
                        else await book_rows(conn, player, scope))
                selection = book.select_book(rows, voice, since=since, before=before,
                                             order=pages_in_order, leave_out=leave_out,
                                             first_page=first_page, last_page=last_page, time_zone_name=time_zone)
                also_in = {} if all_journals or pages_in_order else pages.other_journals(
                    await records(conn, player), planet, "", voice, book.OTHER_JOURNALS_NOTE, since=since, before=before)
                draft = book.BookDraft(selection, title, voice, opening_words, assistant_words, assistant_name, also_in,
                                       language=language)
                mode = await making.run(draft.picture_mode)
                if mode == "volumes":
                    return await making.run(draft.volumes, shelf, player, began)
                if all_journals:
                    pictures = {}
                    for picture in selection.pictures():
                        data = await combined_book_picture(conn, player, picture)
                        if mode == "originals":
                            pictures[book.picture_key(picture)] = await making.run(book.original, picture, data)
                        elif not await making.run(draft.add_copy, picture, data):
                            return await making.run(draft.volumes, shelf, player, began)
                        del data
                    if mode == "copies":
                        pictures = draft.copies
                elif mode == "originals":
                    pictures = await book_pictures(conn, player, scope, selection.picture_ids)
                else:
                    for page in selection.pages:
                        if page.get("image_size"):
                            entry = page["entry_id"]
                            original = await book_pictures(conn, player, scope, [entry])
                            if not await making.run(draft.add_copy, page, original.get(entry.lower())):
                                return await making.run(draft.volumes, shelf, player, began)
                            del original
                    pictures = draft.copies
            made = await making.run(book.make_book, selection, pictures, shelf, player, title=title, voice=voice,
                                    since=began, print_copies=mode == "copies", **draft.render_options)
        return shelf.result(player, made | also_in)

    @app.tool(title="Make a postcard or greeting card", meta=view, annotations=made, description=book.POSTCARD_DESCRIPTION)
    async def make_journal_postcard(picture_pages: Annotated[list[UUID], Field(max_length=2)] | None = None,
                                    caption: book.Caption = "", reply_caption: book.Caption = "",
                                    planet: PlanetRole | None = None, language: book.BookLanguage = "en") -> CallToolResult:
        player, scope = owner(), pages.scope(planet)
        async with making.turn():
            began = shelf.begin()
            async with journal.connect() as conn:
                selection = book.select_postcard(await book_rows(conn, player, scope), picture_pages or [])
                originals = await book_pictures(conn, player, scope, selection.picture_ids)
            made = await making.run(book.make_postcard, selection, originals, shelf, player, caption=caption,
                                    reply_caption=reply_caption, since=began, language=language)
        return shelf.result(player, made)

    @app.tool(meta=pages.APP_ACTION_META, annotations=read, description=book.FILE_TOOL_DOC)
    async def get_journal_book_file(book_id: Annotated[str, Field(max_length=64)]) -> CallToolResult:
        return book.file_result(shelf.file(owner(), book_id))

    @app.tool(meta=pages.APP_ACTION_META, annotations=read, description=book.LINK_TOOL_DOC)
    async def get_journal_book_link(book_id: Annotated[str, Field(max_length=64)]) -> dict[str, Any]:
        return shelf.link(owner(), book_id)

    return shelf
