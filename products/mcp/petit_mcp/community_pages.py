"""Player-scoped, explicitly shared journal pages in the community workspace."""

import asyncio
from datetime import UTC, datetime
from typing import Annotated, Any
from uuid import UUID

from mcp.server.fastmcp import FastMCP, Image
from mcp.types import ToolAnnotations
from pydantic import AwareDatetime, Field

from . import pages
from .attachments import ChatAttachment, read_attachment
from .ingredients import PlanetRole

CREATE_PAGES = """CREATE TABLE IF NOT EXISTS petit_journal_pages (
    issuer text NOT NULL, player text NOT NULL, scope text NOT NULL, entry_id text NOT NULL,
    request_hash text NOT NULL, recorded_at timestamptz NOT NULL, happened_at timestamptz,
    title text NOT NULL, player_text text NOT NULL, agent_note text NOT NULL,
    image bytea, image_format text, image_sha256 text, correction text, corrected_at timestamptz,
    PRIMARY KEY (issuer,player,scope,entry_id))"""

CREATE_PICTURES = """CREATE TABLE IF NOT EXISTS petit_journal_page_pictures (
    issuer text NOT NULL, player text NOT NULL, scope text NOT NULL, entry_id text NOT NULL,
    position integer NOT NULL, image bytea NOT NULL, image_format text NOT NULL, image_sha256 text NOT NULL,
    PRIMARY KEY (issuer,player,scope,entry_id,position),
    FOREIGN KEY (issuer,player,scope,entry_id) REFERENCES petit_journal_pages ON DELETE CASCADE)"""

COLUMNS = """scope,entry_id,recorded_at,happened_at,title,player_text,agent_note,
             image_format,image_sha256,correction,corrected_at,
             COALESCE((SELECT jsonb_agg(jsonb_build_object('number',position,'format',picture.image_format,
                                                          'sha256',picture.image_sha256) ORDER BY position)
                       FROM petit_journal_page_pictures AS picture
                       WHERE (picture.issuer,picture.player,picture.scope,picture.entry_id) =
                             (page.issuer,page.player,page.scope,page.entry_id)), '[]'::jsonb) AS extra_pictures"""


async def records(conn, owner: tuple[str, str], scope: str | None = None, entry_id: UUID | None = None) -> list[dict]:
    """The workspace export contains stable references. Only an explicit picture open reads bytes."""
    query = f"SELECT {COLUMNS} FROM petit_journal_pages AS page WHERE issuer=%s AND player=%s"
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
        row["recall"] = True
        row["pictures"] = pages.picture_references(row["image_format"], row["image_sha256"], row.pop("extra_pictures"))
    return rows


def register(app: FastMCP, journal, player_subject) -> None:
    """Bind the same verified issuer and subject as the workspace's other stored observations."""
    def owner(*, write: bool = False) -> tuple[str, str]:
        return journal.settings.issuer, player_subject(write=write)

    async def save(player: tuple[str, str], entry_id: UUID, title: str, player_text: str, agent_note: str,
                   happened_at: datetime | None, image_base64: str | None, planet: PlanetRole | None,
                   pictures_base64: list[str] | None = None) -> dict:
        originals = pages.original_pictures(image_base64, pictures_base64, bounded=True)
        image, kind, digest = originals[0] if originals else (None, None, None)
        if not (player_text.strip() or agent_note.strip() or image):
            raise ValueError("Include words or an original picture.")
        event = happened_at.isoformat() if happened_at else None
        fingerprint = pages.fingerprint(title, player_text, agent_note, event, digest, [item[2] for item in originals[1:]])
        key = (*player, pages.scope(planet), str(entry_id))
        async with journal.connect() as conn:
            created = await conn.execute("""INSERT INTO petit_journal_pages
                (issuer,player,scope,entry_id,request_hash,recorded_at,happened_at,title,player_text,
                 agent_note,image,image_format,image_sha256)
                VALUES (%s,%s,%s,%s,%s,now(),%s,%s,%s,%s,%s,%s,%s)
                ON CONFLICT DO NOTHING""", (*key, fingerprint, happened_at, title, player_text, agent_note, image, kind, digest))
            result = await conn.execute("""SELECT request_hash,recorded_at FROM petit_journal_pages
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", key)
            row = await result.fetchone()
            if not row or row["request_hash"] != fingerprint:
                raise ValueError("This page ID could not be reused. Check the existing page before retrying.")
            if created.rowcount and len(originals) > 1:
                async with conn.cursor() as cursor:
                    await cursor.executemany("""INSERT INTO petit_journal_page_pictures
                        VALUES (%s,%s,%s,%s,%s,%s,%s,%s)""",
                        [(*key, number, *original) for number, original in enumerate(originals[1:], 2)])
        return {"status": "saved" if created.rowcount else "already_saved", "scope": pages.scope(planet),
                "entry_id": str(entry_id), "recorded_at": row["recorded_at"].isoformat(), "happened_at": event,
                "image_saved": image is not None, "image_sha256": digest,
                "pictures": pages.picture_references(kind, digest, pages.extra_references(originals)),
                "title": title, "recall": True,
                "storage": "hosted_workspace"}

    read = ToolAnnotations(readOnlyHint=True, destructiveHint=False, openWorldHint=False)
    edit = ToolAnnotations(readOnlyHint=False, destructiveHint=True, openWorldHint=False)

    @app.tool(annotations=ToolAnnotations(readOnlyHint=False, destructiveHint=False, idempotentHint=True, openWorldHint=False))
    async def remember_journal_page(entry_id: UUID, title: str = "", player_text: str = "", agent_note: str = "",
                                    happened_at: AwareDatetime | None = None, image_base64: str | None = None,
                                    planet: PlanetRole | None = None, pictures_base64: list[str] | None = None) -> dict[str, Any]:
        """Only on request, save this to the hosted workspace, visible to its authorized readers.
        Tell the player that the page was saved on the workspace server.
        Use a fresh UUID per page, reuse for retries. Separate exact player words from your notes.
        Supply one original with image_base64 or originals in order with pictures_base64 (20 MiB combined).
        Supply actual PNG or JPEG bytes. Use remember_journal_attachment for a ChatGPT file."""
        return await save(owner(write=True), entry_id, title, player_text, agent_note, happened_at, image_base64, planet,
                          pictures_base64)

    @app.tool(meta={"openai/fileParams": ["picture"]},
              annotations=ToolAnnotations(readOnlyHint=False, destructiveHint=False, idempotentHint=True, openWorldHint=True))
    async def remember_journal_attachment(picture: ChatAttachment, entry_id: UUID, title: str = "",
                                          player_text: str = "", agent_note: str = "",
                                          happened_at: AwareDatetime | None = None,
                                          planet: PlanetRole | None = None) -> dict[str, Any]:
        """When asked to save an attached picture to this hosted workspace, keep the original and both voices.
        Tell the player that the picture was saved on the workspace server.
        Authorized workspace readers can open it. Reuse the page UUID on retry. Never substitute a caption."""
        player = owner(write=True)
        encoded = await asyncio.to_thread(read_attachment, picture)
        return await save(player, entry_id, title, player_text, agent_note, happened_at, encoded, planet)

    @app.tool(annotations=read)
    async def search_journal_pages(query: str = "", voice: pages.Voice = "all", entry_id: UUID | None = None,
                                   planet: PlanetRole | None = None, limit: Annotated[int, Field(ge=1, le=50)] = 10,
                                   offset: Annotated[int, Field(ge=0)] = 0, since: AwareDatetime | None = None,
                                   before: AwareDatetime | None = None, pictures_only: bool = False) -> dict[str, Any]:
        """Recall the reasons behind earlier choices in this workspace. Omit planet for personal pages.
        Use since (inclusive) and before (exclusive) with time zones for the event time, falling back to save time.
        Set pictures_only for screenshots. All query terms must appear in the selected voices or page title, in any order.
        Search reads page text. Use open_journal_picture to see text inside a screenshot.
        Use all voices for current advice. Read player corrections first. Open pictures separately."""
        player = owner()
        async with journal.connect() as conn:
            rows = await records(conn, player, pages.scope(planet), entry_id)
        return pages.search_results(rows, planet, query, voice, limit, offset,
                                    since=since, before=before, pictures_only=pictures_only)

    @app.tool(annotations=read, structured_output=False)
    async def open_journal_picture(entry_id: UUID, planet: PlanetRole | None = None,
                                   picture_number: Annotated[int, Field(ge=1)] = 1) -> Image:
        """Open an original picture for a visual question. Use the same planet and a picture_number from the page."""
        key = (*owner(), pages.scope(planet), str(entry_id))
        async with journal.connect() as conn:
            if picture_number == 1:
                result = await conn.execute("""SELECT image,image_format,image_sha256 FROM petit_journal_pages
                    WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", key)
            else:
                result = await conn.execute("""SELECT image,image_format,image_sha256 FROM petit_journal_page_pictures
                    WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s AND position=%s""",
                    (*key, picture_number))
            row = await result.fetchone()
        return pages.verified_picture(row)

    @app.tool(annotations=edit)
    async def correct_journal_page(entry_id: UUID, player_correction: str,
                                   planet: PlanetRole | None = None) -> dict[str, Any]:
        """On request replace the player's current correction while retaining the historical page."""
        key = (*owner(write=True), pages.scope(planet), str(entry_id))
        if not player_correction.strip():
            raise ValueError("Supply the player's correction.")
        async with journal.connect() as conn:
            result = await conn.execute("""UPDATE petit_journal_pages SET correction=%s, corrected_at=now()
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s RETURNING corrected_at""",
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
            result = await conn.execute("""DELETE FROM petit_journal_pages
                WHERE issuer=%s AND player=%s AND scope=%s AND entry_id=%s""", key)
        return {"status": "removed" if result.rowcount else "not_found", "entry_id": str(entry_id), "scope": pages.scope(planet)}
