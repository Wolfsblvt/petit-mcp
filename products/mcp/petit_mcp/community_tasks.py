"""Persist saved task boards in an authenticated player's PostgreSQL workspace."""

from datetime import UTC, datetime
from uuid import UUID, uuid4

from . import daily_tasks, pages
from .ingredients import PlanetRole
from .saved_tasks import SavedBoard, receipt


CREATE_BOARDS = """CREATE TABLE IF NOT EXISTS petit_saved_task_boards (
    issuer text NOT NULL, player text NOT NULL, scope text NOT NULL, payload jsonb NOT NULL,
    PRIMARY KEY (issuer,player,scope))"""


async def read(conn, owner: tuple[str, str], planet: PlanetRole | None, *, lock: bool = False) -> SavedBoard | None:
    query = "SELECT payload FROM petit_saved_task_boards WHERE issuer=%s AND player=%s AND scope=%s"
    if lock:
        query += " FOR UPDATE"
    cursor = await conn.execute(query, (*owner, pages.scope(planet)))
    row = await cursor.fetchone()
    return SavedBoard.model_validate(row["payload"]) if row else None


async def _write(conn, owner: tuple[str, str], board: SavedBoard, *, new: bool) -> None:
    from psycopg.types.json import Jsonb

    key = (*owner, pages.scope(board.planet))
    payload = Jsonb(board.payload())
    if new:
        result = await conn.execute("""INSERT INTO petit_saved_task_boards VALUES (%s,%s,%s,%s)
            ON CONFLICT(issuer,player,scope) DO NOTHING""", (*key, payload))
        if not result.rowcount:
            raise ValueError("The saved task board changed. Read it again before replacing it.")
    else:
        await conn.execute("UPDATE petit_saved_task_boards SET payload=%s WHERE issuer=%s AND player=%s AND scope=%s",
                           (payload, *key))


async def save(conn, owner: tuple[str, str], planet: PlanetRole | None, checklist: daily_tasks.Checklist,
               expected_revision: UUID | None) -> dict:
    old = await read(conn, owner, planet, lock=True)
    if old and old.checklist.player_report() == checklist.player_report():
        return receipt(old)
    if (old.revision if old else None) != expected_revision:
        raise ValueError("The saved task board changed. Read it again before replacing it.")
    board = SavedBoard(planet=planet, revision=uuid4(), saved_at=datetime.now(UTC), checklist=checklist)
    await _write(conn, owner, board, new=old is None)
    return receipt(board)


async def check(conn, owner: tuple[str, str], planet: PlanetRole | None, revision: UUID, index: int, done: bool,
                confirmed_at: datetime | None) -> dict:
    board = await read(conn, owner, planet, lock=True)
    if board is None:
        raise ValueError("The saved task board changed. Read it again before choosing the counter.")
    updated = board.rechecking(revision, index, done, confirmed_at)
    await _write(conn, owner, updated, new=False)
    return receipt(updated)


async def records(conn, owner: tuple[str, str]) -> list[dict]:
    cursor = await conn.execute("SELECT payload FROM petit_saved_task_boards WHERE issuer=%s AND player=%s ORDER BY scope", owner)
    return [SavedBoard.model_validate(row["payload"]).payload() for row in await cursor.fetchall()]
