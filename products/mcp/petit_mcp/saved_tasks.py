"""A player-confirmed task board that survives separate assistant conversations."""

from datetime import UTC, datetime
import json
from uuid import UUID, uuid4

from pydantic import AwareDatetime, BaseModel, ConfigDict

from . import daily_tasks, pages
from .ingredients import PlanetRole
from .journal import Journal


class SavedBoard(BaseModel):
    model_config = ConfigDict(extra="forbid")
    planet: PlanetRole | None = None
    revision: UUID
    saved_at: AwareDatetime
    checklist: daily_tasks.Checklist

    def for_plan(self) -> daily_tasks.Checklist:
        # An undated spoken report was made when saved. An undated image may be much older.
        if self.checklist.source == "player_report" and self.checklist.observed_at is None:
            return self.checklist.model_copy(update={"observed_at": self.saved_at})
        return self.checklist

    def payload(self) -> dict:
        return {**self.reference(), "checklist": self.checklist.player_report()}

    def reference(self) -> dict:
        """Identify the exact snapshot a plan used without repeating its counters."""
        return {"planet": self.planet.model_dump() if self.planet else None,
                "revision": str(self.revision), "saved_at": self.saved_at.isoformat()}

    def encoded(self) -> str:
        return json.dumps(self.payload(), ensure_ascii=False)


def _read(db, planet: PlanetRole | None) -> SavedBoard | None:
    row = db.execute("SELECT payload FROM saved_task_boards WHERE scope=?", (pages.scope(planet),)).fetchone()
    return SavedBoard.model_validate_json(row[0]) if row else None


def read(book: Journal, planet: PlanetRole | None) -> SavedBoard | None:
    if not book.path.is_file():
        return None
    with book.open() as db:
        return _read(db, planet)


def receipt(board: SavedBoard | None) -> dict:
    result = {"status": "saved" if board else "missing", "board": board.payload() if board else None,
              "coverage": "Player task reports and confirmation dates, not live game completion."}
    if board:
        report = board.for_plan()
        at = datetime.now(UTC)
        result["recheck_indices"] = [index for index, task in enumerate(report.tasks)
                                     if report.needs_current_board(task, at) or report.completion(task) is None]
    return result


def _write(db, board: SavedBoard) -> None:
    db.execute("INSERT OR REPLACE INTO saved_task_boards VALUES (?,?)", (pages.scope(board.planet), board.encoded()))


def replacement(old: SavedBoard | None, planet: PlanetRole | None, checklist: daily_tasks.Checklist,
                expected_revision: UUID | None) -> SavedBoard:
    """Build a replacement only against the reviewed revision, with identical saves safe to retry."""
    if old and old.checklist.player_report() == checklist.player_report():
        return old
    if (old.revision if old else None) != expected_revision:
        raise ValueError("The saved task board changed. Read it again before replacing it.")
    return SavedBoard(planet=planet, revision=uuid4(), saved_at=datetime.now(UTC), checklist=checklist)


def confirmation(board: SavedBoard | None, revision: UUID, index: int, done: bool,
                 confirmed_at: datetime | None) -> SavedBoard:
    """Update one checked counter without advancing the capture time or other counters."""
    if board is None or board.revision != revision:
        raise ValueError("The saved task board changed. Read it again before choosing the counter.")
    report = board.checklist
    if index < 0 or index >= len(report.tasks):
        raise ValueError("Select a zero-based task index from the saved board.")
    items = list(report.tasks)
    items[index] = items[index].model_copy(update={"done": done, "confirmed_at": confirmed_at or datetime.now(UTC)})
    return board.model_copy(update={"revision": uuid4(), "checklist": report.model_copy(update={"tasks": items})})


def save(book: Journal, planet: PlanetRole | None, checklist: daily_tasks.Checklist,
         expected_revision: UUID | None) -> dict:
    """Replace a known snapshot only when the caller has seen the current revision."""
    with book.open() as db:
        db.execute("BEGIN IMMEDIATE")
        old = _read(db, planet)
        board = replacement(old, planet, checklist, expected_revision)
        if board is not old:
            _write(db, board)
        return receipt(board)


def check(book: Journal, planet: PlanetRole | None, revision: UUID, index: int, done: bool,
          confirmed_at: datetime | None = None) -> dict:
    """Change one counter without renewing the source screenshot or its other rows."""
    with book.open() as db:
        db.execute("BEGIN IMMEDIATE")
        updated = confirmation(_read(db, planet), revision, index, done, confirmed_at)
        _write(db, updated)
        return receipt(updated)


def export_rows(db) -> list[dict]:
    return [SavedBoard.model_validate_json(row[0]).payload()
            for row in db.execute("SELECT payload FROM saved_task_boards ORDER BY scope")]


def restore_rows(db, records: list[dict]) -> None:
    if not isinstance(records, list):
        raise ValueError("Invalid saved task boards.")
    for record in records:
        board = SavedBoard.model_validate(record)
        db.execute("INSERT INTO saved_task_boards VALUES (?,?)", (pages.scope(board.planet), board.encoded()))
