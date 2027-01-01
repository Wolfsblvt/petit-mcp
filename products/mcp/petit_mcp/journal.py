"""Single-player on-device plans and role-scoped Chronicle observations."""

from contextlib import contextmanager
from datetime import UTC, datetime
import json
from pathlib import Path
import sqlite3
from uuid import uuid4

from .progress import ReadingSource, check_comparison_dates, compare_readings, count, progress_timeline, reading_coverage
from .collection import (CollectionAdditions, CollectionEntry, CollectionPage, EntryState,
                         collection_results, collection_search_role)
from .ingredients import BagSource, PlanetRole, bag_receipt
from .goal_edits import GoalEdits, GoalPage, append_story_entry, attach_goal_pages, normalize_goal_edits
from .decorating import DecoratingLook
from .gathering import SavedSetup
from .planning import PlayPreferences
from .recipes import CraftingList
from .visits import DayGift, GiftReports, Visit, compare_rosters, days_begun, gifts_since, later_days, latest_gifts
from . import bag_changes, catch_log, cooking_progress, crop_breeding, museum, neighbor_reports, omnidex_rewards, planet_deletion, recipe_book, wallet


def utc_instant(stamp: str) -> str:
    """Order saved ISO timestamps, including offset spellings retained by earlier full backups."""
    at = datetime.fromisoformat(stamp)
    if at.utcoffset() is None:
        raise ValueError("Include a timezone offset in the observation time.")
    return at.astimezone(UTC).isoformat(timespec="microseconds")


class Journal:
    def __init__(self, path: Path):
        self.path = path

    @contextmanager
    def open(self):
        self.path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
        db = sqlite3.connect(self.path, timeout=10)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys=ON")
        db.create_function("utc_instant", 1, utc_instant, deterministic=True)
        try:
            with db:
                db.executescript("""
                    CREATE TABLE IF NOT EXISTS goals (
                        id TEXT PRIMARY KEY, title TEXT NOT NULL, priority INTEGER NOT NULL,
                        minutes INTEGER, done INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE IF NOT EXISTS goal_pauses (id TEXT PRIMARY KEY);
                    CREATE TRIGGER IF NOT EXISTS clear_deleted_goal_pause AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_pauses WHERE id=OLD.id;
                    END;
                    CREATE TRIGGER IF NOT EXISTS clear_finished_goal_pause AFTER UPDATE OF done ON goals WHEN NEW.done BEGIN
                        DELETE FROM goal_pauses WHERE id=NEW.id;
                    END;
                    CREATE TABLE IF NOT EXISTS goal_notes (id TEXT PRIMARY KEY, note TEXT NOT NULL);
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_goal_note AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_notes WHERE id=OLD.id;
                    END;
                    CREATE TABLE IF NOT EXISTS goal_bookmarks (
                        id TEXT PRIMARY KEY, bookmark TEXT NOT NULL, bookmarked_at TEXT NOT NULL
                    );
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_goal_bookmark AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_bookmarks WHERE id=OLD.id;
                    END;
                    CREATE TABLE IF NOT EXISTS goal_crafts (id TEXT PRIMARY KEY, crafts TEXT NOT NULL);
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_goal_crafts AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_crafts WHERE id=OLD.id;
                    END;
                    CREATE TABLE IF NOT EXISTS goal_setups (id TEXT PRIMARY KEY, setup TEXT NOT NULL);
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_goal_setup AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_setups WHERE id=OLD.id;
                    END;
                    CREATE TABLE IF NOT EXISTS goal_looks (id TEXT PRIMARY KEY, look TEXT NOT NULL);
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_goal_look AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_looks WHERE id=OLD.id;
                    END;
                    CREATE TABLE IF NOT EXISTS goal_finished (id TEXT PRIMARY KEY, finished_at TEXT NOT NULL);
                    CREATE TRIGGER IF NOT EXISTS stamp_finished_goal AFTER UPDATE OF done ON goals WHEN NEW.done AND NOT OLD.done BEGIN
                        INSERT INTO goal_finished VALUES (NEW.id, strftime('%Y-%m-%dT%H:%M:%f000+00:00','now'))
                            ON CONFLICT(id) DO UPDATE SET finished_at=excluded.finished_at;
                    END;
                    CREATE TRIGGER IF NOT EXISTS clear_reopened_goal_finish AFTER UPDATE OF done ON goals WHEN NOT NEW.done AND OLD.done BEGIN
                        DELETE FROM goal_finished WHERE id=NEW.id;
                    END;
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_goal_finish AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_finished WHERE id=OLD.id;
                    END;
                    CREATE TABLE IF NOT EXISTS goal_stories (id TEXT PRIMARY KEY, story_entries TEXT NOT NULL);
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_goal_story AFTER DELETE ON goals BEGIN
                        DELETE FROM goal_stories WHERE id=OLD.id;
                    END;
                    CREATE TABLE IF NOT EXISTS play_preferences (name TEXT PRIMARY KEY, value TEXT NOT NULL);
                    CREATE TABLE IF NOT EXISTS told_planets (
                        uid TEXT NOT NULL, server TEXT NOT NULL, name TEXT, told_at TEXT NOT NULL, galaxy TEXT, PRIMARY KEY(uid,server)
                    );
                    CREATE TABLE IF NOT EXISTS saved_task_boards (scope TEXT PRIMARY KEY, payload TEXT NOT NULL);
                    CREATE TABLE IF NOT EXISTS web_check_in (slot INTEGER PRIMARY KEY CHECK(slot=1),
                        observed_at TEXT NOT NULL, checked_in INTEGER NOT NULL, days_claimed INTEGER NOT NULL);
                    CREATE TABLE IF NOT EXISTS observations (
                        uid TEXT NOT NULL, server TEXT NOT NULL, at TEXT NOT NULL, payload TEXT NOT NULL,
                        PRIMARY KEY(uid, server, at)
                    );
                    CREATE TABLE IF NOT EXISTS market_imports (
                        kind TEXT PRIMARY KEY, at TEXT NOT NULL, payload TEXT NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS collector_refresh (
                        source TEXT PRIMARY KEY, status TEXT NOT NULL, finished_at TEXT NOT NULL,
                        last_success_at TEXT
                    );
                    CREATE TABLE IF NOT EXISTS imported_refresh (
                        source TEXT PRIMARY KEY, status TEXT NOT NULL, finished_at TEXT NOT NULL,
                        last_success_at TEXT
                    );
                    CREATE TABLE IF NOT EXISTS home_price_history (
                        at TEXT PRIMARY KEY, payload TEXT NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS home_stock_history (
                        section TEXT NOT NULL, at TEXT NOT NULL, items TEXT NOT NULL, PRIMARY KEY(section,at)
                    );
                    CREATE TABLE IF NOT EXISTS omnidex_counts (
                        uid TEXT NOT NULL, server TEXT NOT NULL, track TEXT NOT NULL,
                        collected INTEGER NOT NULL, total INTEGER NOT NULL, observed_at TEXT NOT NULL,
                        PRIMARY KEY(uid,server,track)
                    );
                    CREATE TABLE IF NOT EXISTS neighbor_visits (
                        uid TEXT NOT NULL, server TEXT NOT NULL, name_key TEXT NOT NULL, visited_at TEXT NOT NULL,
                        name TEXT NOT NULL, gift TEXT, note TEXT NOT NULL, PRIMARY KEY(uid,server,name_key,visited_at)
                    );
                    CREATE TABLE IF NOT EXISTS neighbor_gift_days (
                        uid TEXT NOT NULL, server TEXT NOT NULL, name_key TEXT NOT NULL, gifted_on TEXT NOT NULL,
                        time_zone TEXT NOT NULL, name TEXT NOT NULL, gift TEXT NOT NULL, source TEXT NOT NULL,
                        note TEXT NOT NULL, PRIMARY KEY(uid,server,name_key,gifted_on,time_zone)
                    );
                    CREATE TABLE IF NOT EXISTS neighbor_reports (
                        uid TEXT NOT NULL, server TEXT NOT NULL, kind TEXT NOT NULL,
                        report_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(uid,server,kind,report_id)
                    );
                    CREATE TABLE IF NOT EXISTS crop_field_reports (
                        uid TEXT NOT NULL, server TEXT NOT NULL, report_id TEXT NOT NULL,
                        payload TEXT NOT NULL, PRIMARY KEY(uid,server,report_id)
                    );
                    CREATE TABLE IF NOT EXISTS crop_watches (
                        crop_key TEXT PRIMARY KEY, crop TEXT NOT NULL, minimum_unit_bid INTEGER NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS watch_deliveries (
                        destination TEXT NOT NULL, crop_key TEXT NOT NULL, minimum_unit_bid INTEGER NOT NULL,
                        period_end INTEGER NOT NULL, crop TEXT NOT NULL, unit_bid INTEGER NOT NULL,
                        observed_at TEXT NOT NULL, attempted_at TEXT NOT NULL, status TEXT NOT NULL, retry_at REAL NOT NULL,
                        PRIMARY KEY(destination,crop_key,minimum_unit_bid,period_end)
                    );
                    CREATE TABLE IF NOT EXISTS dough_history (
                        uid TEXT NOT NULL, server TEXT NOT NULL, observed_at TEXT NOT NULL,
                        quantity INTEGER NOT NULL CHECK(quantity >= 0),
                        source TEXT NOT NULL CHECK(source IN ('player_report','screenshot')),
                        PRIMARY KEY(uid,server,observed_at)
                    );
                    CREATE TABLE IF NOT EXISTS ingredient_counts (
                        uid TEXT NOT NULL, server TEXT NOT NULL, item_id TEXT NOT NULL,
                        quantity INTEGER NOT NULL CHECK(quantity >= 0), observed_at TEXT NOT NULL,
                        PRIMARY KEY(uid, server, item_id)
                    );
                    CREATE TABLE IF NOT EXISTS screenshot_stacks (
                        uid TEXT NOT NULL, server TEXT NOT NULL, item_id TEXT NOT NULL, PRIMARY KEY(uid,server,item_id)
                    );
                    CREATE VIEW IF NOT EXISTS dated_bag_counts AS SELECT c.*,
                        CASE WHEN s.item_id IS NULL THEN 'player_report' ELSE 'screenshot' END AS source
                        FROM ingredient_counts c LEFT JOIN screenshot_stacks s USING(uid,server,item_id);
                    CREATE TRIGGER IF NOT EXISTS reset_bag_source_on_update AFTER UPDATE ON ingredient_counts BEGIN
                        DELETE FROM screenshot_stacks WHERE uid=OLD.uid AND server=OLD.server AND item_id=OLD.item_id;
                    END;
                    CREATE TRIGGER IF NOT EXISTS reset_bag_source_on_delete AFTER DELETE ON ingredient_counts BEGIN
                        DELETE FROM screenshot_stacks WHERE uid=OLD.uid AND server=OLD.server AND item_id=OLD.item_id;
                    END;
                    CREATE TABLE IF NOT EXISTS bag_changes (
                        uid TEXT NOT NULL, server TEXT NOT NULL, change_id TEXT NOT NULL, fingerprint TEXT NOT NULL,
                        status TEXT NOT NULL, saved_at TEXT NOT NULL, receipt TEXT NOT NULL, stacks TEXT NOT NULL,
                        PRIMARY KEY(uid,server,change_id)
                    );
                    CREATE TABLE IF NOT EXISTS collection_entries (
                        uid TEXT NOT NULL, server TEXT NOT NULL, entry_id TEXT NOT NULL,
                        name TEXT NOT NULL, state TEXT NOT NULL, category TEXT, note TEXT NOT NULL,
                        observed_at TEXT NOT NULL, PRIMARY KEY(uid,server,entry_id)
                    );
                    CREATE TABLE IF NOT EXISTS recipe_book_entries (
                        uid TEXT NOT NULL, server TEXT NOT NULL, recipe_id TEXT NOT NULL,
                        name TEXT NOT NULL, mark TEXT NOT NULL, observed_at TEXT NOT NULL,
                        PRIMARY KEY(uid,server,recipe_id)
                    );
                    CREATE TABLE IF NOT EXISTS cooking_reports (
                        uid TEXT NOT NULL, server TEXT NOT NULL, report_id TEXT NOT NULL, payload TEXT NOT NULL,
                        PRIMARY KEY(uid,server,report_id)
                    );
                    CREATE TABLE IF NOT EXISTS museum_donations (
                        uid TEXT NOT NULL, server TEXT NOT NULL, creature_id TEXT NOT NULL,
                        name TEXT NOT NULL, mark TEXT NOT NULL, source TEXT NOT NULL, observed_at TEXT NOT NULL,
                        PRIMARY KEY(uid,server,creature_id)
                    );
                    CREATE TABLE IF NOT EXISTS journal_pages (
                        scope TEXT NOT NULL, id TEXT NOT NULL, request_hash TEXT NOT NULL,
                        recorded_at TEXT NOT NULL, happened_at TEXT, title TEXT NOT NULL,
                        player_text TEXT NOT NULL, agent_note TEXT NOT NULL,
                        image BLOB, image_format TEXT, image_sha256 TEXT,
                        correction TEXT, corrected_at TEXT, recall INTEGER NOT NULL, undo_id TEXT, place TEXT, page_kind TEXT,
                        PRIMARY KEY(scope,id)
                    );
                    CREATE TABLE IF NOT EXISTS journal_taken_back (
                        scope TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(scope,id)
                    );
                    CREATE TABLE IF NOT EXISTS goal_pages (
                        goal_id TEXT NOT NULL REFERENCES goals(id) ON DELETE CASCADE,
                        scope TEXT NOT NULL, entry_id TEXT NOT NULL, position INTEGER NOT NULL,
                        PRIMARY KEY(goal_id,scope,entry_id), UNIQUE(goal_id,position),
                        FOREIGN KEY(scope,entry_id) REFERENCES journal_pages(scope,id) ON DELETE CASCADE
                    );
                    CREATE TABLE IF NOT EXISTS deleted_goals (
                        id TEXT PRIMARY KEY, undo_id TEXT NOT NULL, snapshot TEXT NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS deleted_goal_pages (
                        goal_id TEXT NOT NULL REFERENCES deleted_goals(id) ON DELETE CASCADE,
                        scope TEXT NOT NULL, entry_id TEXT NOT NULL, position INTEGER NOT NULL,
                        PRIMARY KEY(goal_id,position),
                        FOREIGN KEY(scope,entry_id) REFERENCES journal_pages(scope,id) ON DELETE CASCADE
                    );
                    CREATE TABLE IF NOT EXISTS deleted_collection_entries (
                        uid TEXT NOT NULL, server TEXT NOT NULL, entry_id TEXT NOT NULL,
                        undo_id TEXT NOT NULL, snapshot TEXT NOT NULL, PRIMARY KEY(uid,server,entry_id)
                    );
                    CREATE TRIGGER IF NOT EXISTS supersede_deleted_goal AFTER INSERT ON goals BEGIN
                        DELETE FROM deleted_goals WHERE id=NEW.id;
                    END;
                    CREATE TRIGGER IF NOT EXISTS supersede_deleted_entry AFTER INSERT ON collection_entries BEGIN
                        DELETE FROM deleted_collection_entries
                            WHERE uid=NEW.uid AND server=NEW.server AND entry_id=NEW.entry_id;
                    END;
                    CREATE TRIGGER IF NOT EXISTS withdraw_deleted_goal_link AFTER UPDATE OF recall ON journal_pages
                    WHEN NOT NEW.recall BEGIN
                        DELETE FROM deleted_goal_pages WHERE scope=NEW.scope AND entry_id=NEW.id;
                    END;
                    CREATE TABLE IF NOT EXISTS journal_page_pictures (
                        scope TEXT NOT NULL, entry_id TEXT NOT NULL, position INTEGER NOT NULL,
                        image BLOB NOT NULL, image_format TEXT NOT NULL, image_sha256 TEXT NOT NULL,
                        PRIMARY KEY(scope,entry_id,position)
                    );
                    CREATE TRIGGER IF NOT EXISTS remove_journal_page_pictures AFTER DELETE ON journal_pages BEGIN
                        DELETE FROM journal_page_pictures WHERE scope=OLD.scope AND entry_id=OLD.id;
                    END;
                """)
                # Recheck under the write lock in case another connection upgraded the journal first.
                for table, column in (("journal_pages", "undo_id"), ("journal_pages", "place"),
                                      ("journal_pages", "page_kind"), ("journal_pages", "picture_revision"),
                                      ("told_planets", "galaxy")):
                    info = f"PRAGMA table_info({table})"
                    if column not in {row["name"] for row in db.execute(info)}:
                        db.execute("BEGIN IMMEDIATE")
                        if column not in {row["name"] for row in db.execute(info)}:
                            db.execute(f"ALTER TABLE {table} ADD COLUMN {column} TEXT")
                        db.commit()
                yield db
        finally:
            db.close()

    @staticmethod
    def read_preferences(db) -> dict:
        return {r["name"]: json.loads(r["value"]) for r in db.execute("SELECT name,value FROM play_preferences")}

    def play_preferences(self) -> dict:
        if not self.path.is_file():
            return {}
        with self.open() as db:
            return self.read_preferences(db)

    def update_preferences(self, patch: PlayPreferences) -> dict:
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            for name, value in patch.model_dump(exclude_unset=True).items():
                if value is None:
                    db.execute("DELETE FROM play_preferences WHERE name=?", (name,))
                else:
                    db.execute("INSERT OR REPLACE INTO play_preferences VALUES (?,?)", (name, json.dumps(value)))
            return self.read_preferences(db)

    def finish_refresh(self, source: str, status: str):
        """Record a local background attempt or a successful interactive reading."""
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            finished = datetime.now(UTC).isoformat()
            db.execute("""INSERT INTO collector_refresh(source,status,finished_at,last_success_at)
                VALUES(?,?,?,?) ON CONFLICT(source) DO UPDATE SET status=excluded.status,
                finished_at=excluded.finished_at,
                last_success_at=coalesce(excluded.last_success_at,collector_refresh.last_success_at)""",
                       (source, status, finished, finished if status == "refreshed" else None))
            return dict(db.execute("SELECT * FROM collector_refresh WHERE source=?", (source,)).fetchone())

    def refresh_status(self, *, imported: bool | None = False):
        """With imported=None, return the newest attempt per source and its origin."""
        if not self.path.is_file():
            return {}
        with self.open() as db:
            query = "SELECT * FROM imported_refresh" if imported else "SELECT * FROM collector_refresh"
            if imported is None:
                query = """SELECT * FROM (
                    SELECT *, 1 AS imported FROM imported_refresh
                    UNION ALL SELECT *, 0 AS imported FROM collector_refresh
                ) ORDER BY utc_instant(finished_at)"""
            return {r["source"]: dict(r) for r in db.execute(query)}

    def save_goal(self, key: str, title: str, priority: int, minutes: int | None, done: bool,
                  note: str | None = None, bookmark: str | None = None, crafts: CraftingList | None = None,
                  setup: SavedSetup | None = None, look: DecoratingLook | None = None,
                  journal_page: GoalPage | None = None):
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            existed = db.execute("SELECT 1 FROM goals WHERE id=?", (key,)).fetchone()
            db.execute("""INSERT INTO goals VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET
                title=excluded.title, priority=excluded.priority, minutes=excluded.minutes, done=excluded.done""",
                       (key, title, priority, minutes, done))
            if done and not existed:
                # A goal told as already finished is finished now. Finishing an open goal is dated by its trigger.
                db.execute("INSERT OR IGNORE INTO goal_finished VALUES (?, strftime('%Y-%m-%dT%H:%M:%f000+00:00','now'))", (key,))
            if note is not None:
                self._write_goal_note(db, key, note)
            if bookmark is not None:
                self._write_bookmark(db, key, bookmark)
            if crafts is not None:
                self._write_crafts(db, key, crafts)
            if setup is not None:
                self._write_setup(db, key, setup)
            if look is not None:
                self._write_look(db, key, look)
            if journal_page is not None:
                self.write_goal_page(db, key, journal_page, original=True)
        return {"id": key, "status": "saved"}

    @staticmethod
    def write_goal_page(db, key: str, page: GoalPage | None, *, original: bool):
        """Position zero is the source. Replaying a supporting page keeps its place in the story."""
        if original:
            db.execute("DELETE FROM goal_pages WHERE goal_id=? AND position=0", (key,))
        if page is None:
            return
        if not db.execute("SELECT 1 FROM journal_pages WHERE scope=? AND id=? AND recall=1", page.key).fetchone():
            raise ValueError("Choose an available page from search_journal_pages.")
        if original:
            db.execute("DELETE FROM goal_pages WHERE goal_id=? AND scope=? AND entry_id=?", (key, *page.key))
        db.execute("""INSERT INTO goal_pages(goal_id,scope,entry_id,position)
            VALUES (?,?,?,CASE WHEN ? THEN 0 ELSE
                (SELECT COALESCE(MAX(position),0)+1 FROM goal_pages WHERE goal_id=?) END)
            ON CONFLICT(goal_id,scope,entry_id) DO NOTHING""", (key, *page.key, original, key))

    @staticmethod
    def _write_goal_note(db, key: str, note: str | None):
        if note and note.strip():
            db.execute("INSERT INTO goal_notes VALUES (?,?) ON CONFLICT(id) DO UPDATE SET note=excluded.note",
                       (key, note.strip()))
        else:
            db.execute("DELETE FROM goal_notes WHERE id=?", (key,))

    @staticmethod
    def _write_bookmark(db, key: str, bookmark: str | None):
        text = (bookmark or "").strip()
        if text:
            db.execute("""INSERT INTO goal_bookmarks VALUES (?,?,?) ON CONFLICT(id) DO UPDATE SET
                bookmark=excluded.bookmark, bookmarked_at=excluded.bookmarked_at
                WHERE goal_bookmarks.bookmark != excluded.bookmark""",
                       (key, text, datetime.now(UTC).isoformat(timespec="microseconds")))
        else:
            db.execute("DELETE FROM goal_bookmarks WHERE id=?", (key,))

    @staticmethod
    def _write_crafts(db, key: str, crafts: CraftingList | None):
        if crafts is None:
            db.execute("DELETE FROM goal_crafts WHERE id=?", (key,))
        else:
            db.execute("INSERT INTO goal_crafts VALUES (?,?) ON CONFLICT(id) DO UPDATE SET crafts=excluded.crafts",
                       (key, json.dumps(crafts)))

    @staticmethod
    def _write_setup(db, key: str, setup: SavedSetup | None):
        if setup is None:
            db.execute("DELETE FROM goal_setups WHERE id=?", (key,))
        else:
            db.execute("INSERT INTO goal_setups VALUES (?,?) ON CONFLICT(id) DO UPDATE SET setup=excluded.setup",
                       (key, setup.model_dump_json(exclude_none=True)))

    @staticmethod
    def _write_look(db, key: str, look: DecoratingLook | None):
        if look is None:
            db.execute("DELETE FROM goal_looks WHERE id=?", (key,))
        else:
            db.execute("INSERT INTO goal_looks VALUES (?,?) ON CONFLICT(id) DO UPDATE SET look=excluded.look",
                       (key, look.model_dump_json(exclude_none=True)))

    def edit_goal(self, key: str, changes: GoalEdits) -> dict:
        """Apply one player's edits together without replacing other fields or creating a missing goal."""
        if not changes:
            raise ValueError("Choose at least one goal field to change.")
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute("SELECT done FROM goals WHERE id=?", (key,)).fetchone()
            if row is None:
                return {"id": key, "status": "not_found"}
            changes = normalize_goal_edits(changes, completed=bool(row["done"]))
            if "paused" in changes:
                if changes["paused"]:
                    db.execute("INSERT OR IGNORE INTO goal_pauses VALUES (?)", (key,))
                else:
                    db.execute("DELETE FROM goal_pauses WHERE id=?", (key,))
            fields = [name for name in ("title", "priority", "minutes", "done") if name in changes]
            if fields:
                assignments = ", ".join(f"{name}=?" for name in fields)
                db.execute(f"UPDATE goals SET {assignments} WHERE id=?", [*(changes[name] for name in fields), key])
            if "note" in changes:
                self._write_goal_note(db, key, changes["note"])
            if "bookmark" in changes:
                self._write_bookmark(db, key, changes["bookmark"])
            if "crafts" in changes:
                self._write_crafts(db, key, changes["crafts"])
            if "setup" in changes:
                self._write_setup(db, key, changes["setup"])
            if "look" in changes:
                self._write_look(db, key, changes["look"])
            if "journal_page" in changes:
                self.write_goal_page(db, key, changes["journal_page"], original=True)
            if "add_journal_page" in changes:
                self.write_goal_page(db, key, changes["add_journal_page"], original=False)
            if "remove_journal_page" in changes:
                db.execute("DELETE FROM goal_pages WHERE goal_id=? AND scope=? AND entry_id=?",
                           (key, *changes["remove_journal_page"].key))
            if "story_entry" in changes:
                story = db.execute("SELECT story_entries FROM goal_stories WHERE id=?", (key,)).fetchone()
                entries = json.loads(story["story_entries"]) if story else []
                updated = append_story_entry(entries, changes["story_entry"])
                if updated != entries:
                    db.execute("""INSERT INTO goal_stories VALUES (?,?)
                        ON CONFLICT(id) DO UPDATE SET story_entries=excluded.story_entries""", (key, json.dumps(updated)))
        return {"id": key, "status": "updated"}

    @staticmethod
    def _goal_rows(db, key=None):
        """Read stored values before projecting optional fields or decoding JSON."""
        return db.execute("""SELECT goals.*, note, bookmark, bookmarked_at, crafts, setup, look,
                             story_entries, finished_at, goal_pauses.id AS paused FROM goals
                             LEFT JOIN goal_pauses USING (id)
                             LEFT JOIN goal_notes USING (id) LEFT JOIN goal_bookmarks USING (id)
                             LEFT JOIN goal_crafts USING (id) LEFT JOIN goal_stories USING (id) LEFT JOIN goal_setups USING (id)
                             LEFT JOIN goal_looks USING (id) LEFT JOIN goal_finished USING (id)
                             WHERE ? IS NULL OR goals.id=?
                             ORDER BY done, priority DESC, goals.rowid""", (key, key))

    @staticmethod
    def read_goals(db, *, recall: bool = False) -> list[dict]:
        """Read player goals and optional instructions in a single journal snapshot."""
        if not db.in_transaction:
            db.execute("BEGIN")
        goals = [{key: row[key] for key in row.keys() if key != "finished_at" and
                  (key == "minutes" or row[key] is not None)} for row in Journal._goal_rows(db)]
        for goal in goals:
            if "paused" in goal:
                goal["paused"] = True
            if "crafts" in goal:
                goal["crafts"] = json.loads(goal["crafts"])
            if "setup" in goal:
                goal["setup"] = json.loads(goal["setup"])
            if "look" in goal:
                goal["look"] = json.loads(goal["look"])
            if "story_entries" in goal:
                goal["story_entries"] = json.loads(goal["story_entries"])
        links = db.execute("""SELECT link.*,page.title,page.recorded_at,page.happened_at,page.player_text,
                              page.agent_note,page.correction,page.page_kind FROM goal_pages AS link
                              JOIN journal_pages AS page ON page.scope=link.scope AND page.id=link.entry_id
                              WHERE page.recall=1 ORDER BY link.goal_id,link.position""")
        attach_goal_pages(goals, links, recall=recall)
        return goals

    def list_goals(self, *, recall: bool = False):
        with self.open() as db:
            return self.read_goals(db, recall=recall)

    def finish_goal(self, key: str, page: GoalPage | None = None) -> bool:
        """Mark the goal done and add the page about that moment, preserving title, priority and estimate."""
        with self.open() as db:
            found = bool(db.execute("UPDATE goals SET done=1 WHERE id=?", (key,)).rowcount)
            if found and page:
                self.write_goal_page(db, key, page, original=False)
            return found

    def delete_goal(self, key: str):
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            row = self._goal_rows(db, key).fetchone()
            if row is None:
                return {"id": key, "deleted": False}
            undo_id = str(uuid4())
            snapshot = {**row, "links": db.execute(
                "SELECT count(*) FROM goal_pages WHERE goal_id=?", (key,)).fetchone()[0],
                "position": db.execute("SELECT rowid FROM goals WHERE id=?", (key,)).fetchone()[0]}
            db.execute("INSERT INTO deleted_goals VALUES (?,?,?)", (key, undo_id, json.dumps(snapshot)))
            db.execute("""INSERT INTO deleted_goal_pages SELECT link.* FROM goal_pages AS link
                JOIN journal_pages AS page ON page.scope=link.scope AND page.id=link.entry_id
                WHERE link.goal_id=? AND page.recall=1""", (key,))
            db.execute("DELETE FROM goals WHERE id=?", (key,))
        return {"id": key, "deleted": True, "title": row["title"], "undo_id": undo_id}

    def undo_goal_deletion(self, key: str, undo_id: str) -> dict:
        """Restore the stored values verbatim, including dates that a fresh save would change."""
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute("SELECT snapshot FROM deleted_goals WHERE id=? AND undo_id=?",
                             (key, undo_id)).fetchone()
            if row is None:
                return {"id": key, "status": "not_undoable"}
            goal = json.loads(row["snapshot"])
            # The insert consumes the receipt and cascades to its links.
            links = db.execute("SELECT * FROM deleted_goal_pages WHERE goal_id=?", (key,)).fetchall()
            # Equally important goals are planned in the order they were added, so the goal goes back to its own place.
            position = goal.get("position")
            if db.execute("SELECT 1 FROM goals WHERE rowid=?", (position,)).fetchone():
                db.execute("UPDATE goals SET rowid=-rowid-1 WHERE rowid>=?", (position,))
                db.execute("UPDATE goals SET rowid=-rowid WHERE rowid<0")
            db.execute("""INSERT INTO goals (rowid,id,title,priority,minutes,done)
                          VALUES (:position,:id,:title,:priority,:minutes,:done)""", {**goal, "position": position})
            if goal["paused"]:
                db.execute("INSERT INTO goal_pauses VALUES (?)", (key,))
            if goal["bookmark"] is not None:
                db.execute("INSERT INTO goal_bookmarks VALUES (:id,:bookmark,:bookmarked_at)", goal)
            for table, field in (("goal_notes", "note"), ("goal_crafts", "crafts"), ("goal_setups", "setup"),
                                 ("goal_looks", "look"), ("goal_stories", "story_entries"),
                                 ("goal_finished", "finished_at")):
                if goal[field] is not None:
                    db.execute(f"INSERT INTO {table} VALUES (?,?)", (key, goal[field]))
            db.executemany("INSERT INTO goal_pages VALUES (?,?,?,?)", links)
        return {"id": key, "status": "restored", "title": goal["title"], "pages_skipped": goal["links"] - len(links)}

    def watch_crop(self, crop: str, minimum: int):
        crop = crop.strip()
        if not crop:
            raise ValueError("Give the crop a name or its Starmigo item ID.")
        with self.open() as db:
            db.execute("INSERT OR REPLACE INTO crop_watches VALUES (?, ?, ?)", (crop.casefold(), crop, minimum))
        return {"crop": crop, "minimum_unit_bid": minimum, "status": "saved"}

    def crop_watches(self):
        with self.open() as db:
            return [dict(row) for row in db.execute("SELECT crop, minimum_unit_bid FROM crop_watches ORDER BY crop_key")]

    def forget_crop(self, crop: str):
        with self.open() as db:
            removed = db.execute("DELETE FROM crop_watches WHERE crop_key=?", (crop.strip().casefold(),)).rowcount
        return {"crop": crop, "deleted": bool(removed)}

    def alert_history(self, limit: int) -> list[dict]:
        if not self.path.is_file():
            return []
        with self.open() as db:
            return [dict(row) for row in db.execute("""SELECT crop,minimum_unit_bid,unit_bid,observed_at,
                attempted_at,period_end,status FROM watch_deliveries ORDER BY attempted_at DESC LIMIT ?""", (limit,))]

    def record_ingredient(self, uid: str, server: str, item_id: str, quantity: int, observed_at: datetime):
        result = self.record_bag_counts(uid, server, {item_id: quantity}, observed_at)
        return {"status": "recorded" if result["recorded"] else "newer_count_preserved", "item_id": item_id}

    def record_bag_counts(self, uid: str, server: str, counts: dict[str, int], observed_at: datetime,
                          source: BagSource = "player_report") -> dict:
        if observed_at.utcoffset() is None:
            raise ValueError("Include a timezone in the observation time.")
        stamp = observed_at.astimezone(UTC).isoformat(timespec="microseconds")
        recorded = set()
        same_time = set()
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            for item_id, quantity in counts.items():
                key = (uid, server, item_id)
                if item_id == wallet.DOUGH:
                    prior = db.execute("""SELECT quantity,utc_instant(observed_at) AS observed_at,source
                        FROM dated_bag_counts WHERE uid=? AND server=? AND item_id=?""", key).fetchone()
                    if prior and stamp < prior["observed_at"]:
                        changed = self._archive_dough(db, uid, server, stamp, quantity, source)
                        (recorded if changed else same_time).add(item_id)
                        continue
                    if prior and stamp > prior["observed_at"]:
                        self._archive_dough(db, uid, server, prior["observed_at"], prior["quantity"], prior["source"])
                if source == "screenshot":
                    existing = db.execute("""SELECT quantity,source FROM dated_bag_counts
                        WHERE uid=? AND server=? AND item_id=? AND utc_instant(observed_at)=?""", (*key, stamp)).fetchone()
                    if existing:
                        if existing["source"] == "screenshot" and existing["quantity"] == quantity:
                            recorded.add(item_id)
                        else:
                            same_time.add(item_id)
                        continue
                changed = db.execute("""INSERT INTO ingredient_counts VALUES (?,?,?,?,?)
                    ON CONFLICT(uid,server,item_id) DO UPDATE SET quantity=excluded.quantity, observed_at=excluded.observed_at
                    WHERE excluded.observed_at >= utc_instant(ingredient_counts.observed_at)""", (*key, quantity, stamp)).rowcount
                if changed:
                    recorded.add(item_id)
                    if source == "screenshot":
                        db.execute("INSERT INTO screenshot_stacks VALUES (?,?,?)", key)
        return bag_receipt(counts, recorded, stamp, same_time=same_time)

    def ingredient_counts(self, uid: str, server: str):
        with self.open() as db:
            return [dict(row) for row in db.execute("""SELECT item_id,quantity,observed_at,source FROM dated_bag_counts
                WHERE uid=? AND server=? ORDER BY item_id""", (uid, server))]

    @staticmethod
    def _archive_dough(db, uid, server, stamp, quantity, source):
        return db.execute("""INSERT INTO dough_history VALUES (?,?,?,?,?)
            ON CONFLICT(uid,server,observed_at) DO UPDATE SET quantity=excluded.quantity,source=excluded.source
            WHERE excluded.source='player_report' OR
            (dough_history.source='screenshot' AND dough_history.quantity=excluded.quantity)""",
                          (uid, server, stamp, quantity, source)).rowcount

    def dough_counts(self, uid: str, server: str):
        with self.open() as db:
            return [dict(row) for row in db.execute("""SELECT item_id,quantity,utc_instant(observed_at) AS observed_at,source FROM dated_bag_counts
                WHERE uid=? AND server=? AND item_id='currency.200002' UNION ALL
                SELECT 'currency.200002',quantity,observed_at,source FROM dough_history
                WHERE uid=? AND server=? ORDER BY observed_at DESC""", (uid, server, uid, server))]

    def forget_ingredient(self, uid: str, server: str, item_id: str, observed_at: datetime | None = None):
        if observed_at is not None and (item_id != wallet.DOUGH or observed_at.utcoffset() is None):
            raise ValueError("A dated removal needs Dough and a timestamp with timezone.")
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            key = (uid, server, item_id)
            if observed_at is None:
                removed = db.execute("DELETE FROM ingredient_counts WHERE uid=? AND server=? AND item_id=?", key).rowcount
                if item_id == wallet.DOUGH:
                    removed += db.execute("DELETE FROM dough_history WHERE uid=? AND server=?", key[:2]).rowcount
            else:
                stamp = observed_at.astimezone(UTC).isoformat(timespec="microseconds")
                removed = db.execute("DELETE FROM dough_history WHERE uid=? AND server=? AND observed_at=?",
                                     (uid, server, stamp)).rowcount
                latest_removed = db.execute("""DELETE FROM ingredient_counts WHERE uid=? AND server=? AND item_id=?
                    AND utc_instant(observed_at)=?""", (*key, stamp)).rowcount
                removed += latest_removed
                if latest_removed:
                    prior = db.execute("""SELECT * FROM dough_history WHERE uid=? AND server=?
                        ORDER BY observed_at DESC LIMIT 1""", key[:2]).fetchone()
                    if prior:
                        db.execute("INSERT INTO ingredient_counts VALUES (?,?,?,?,?)",
                                   (*key, prior["quantity"], prior["observed_at"]))
                        if prior["source"] == "screenshot":
                            db.execute("INSERT INTO screenshot_stacks VALUES (?,?,?)", key)
                        db.execute("DELETE FROM dough_history WHERE uid=? AND server=? AND observed_at=?",
                                   (uid, server, prior["observed_at"]))
        return {"item_id": item_id, "removed": bool(removed)}

    @staticmethod
    def _stored_bag_change(db, uid, server, change_id) -> dict | None:
        row = db.execute("SELECT * FROM bag_changes WHERE uid=? AND server=? AND change_id=?", (uid, server, str(change_id))).fetchone()
        return None if row is None else {**dict(row), "receipt": json.loads(row["receipt"]), "stacks": json.loads(row["stacks"])}

    def replay_bag_change(self, uid: str, server: str, change_id, request: str) -> dict | None:
        """The earlier answer for a repeated call, read before anything is looked up."""
        if not self.path.is_file():
            return None
        with self.open() as db:
            return bag_changes.replay(self._stored_bag_change(db, uid, server, change_id), request)

    def change_bag(self, uid: str, server: str, change_id, request: str, items: list[dict], unresolved: list[dict]) -> dict:
        """Add and subtract what the player just did, each stack from its own saved count, in one step."""
        reports = self.gift_reports(uid, server)
        now = datetime.now(UTC)
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            if repeated := bag_changes.replay(self._stored_bag_change(db, uid, server, change_id), request):
                return repeated
            rows = [dict(row) for row in db.execute("""SELECT item_id,quantity,observed_at,source FROM dated_bag_counts
                WHERE uid=? AND server=? AND item_id IN (SELECT value FROM json_each(?))""",
                                                     (uid, server, json.dumps([item["item_id"] for item in items])))]
            before = {row["item_id"]: row for row in rows}
            writes, outcomes = bag_changes.settle(rows, items, reports)
            stacks = []
            for outcome in outcomes:
                if outcome["status"] != "saved":
                    continue
                previous = before[outcome["item_id"]]
                written = bag_changes.dated(outcome, previous["observed_at"], now).astimezone(UTC)
                stamp = written.isoformat(timespec="microseconds")
                previous_at = utc_instant(previous["observed_at"])
                archived = outcome["item_id"] == wallet.DOUGH and stamp > previous_at
                if archived:
                    self._archive_dough(db, uid, server, previous_at, previous["quantity"], previous["source"])
                db.execute("UPDATE ingredient_counts SET quantity=?, observed_at=? WHERE uid=? AND server=? AND item_id=?",
                           (writes[outcome["item_id"]], stamp, uid, server, outcome["item_id"]))
                stack = bag_changes.stored_stack(outcome, stamp, previous)
                if archived:
                    stack["archived_dough"] = True
                stacks.append(stack)
            answer = bag_changes.receipt(change_id, now.isoformat(timespec="microseconds"), outcomes, unresolved)
            if stacks:
                db.execute("INSERT INTO bag_changes VALUES (?,?,?,?,?,?,?,?)",
                           (uid, server, str(change_id), request, "applied", answer["saved_at"], json.dumps(answer), json.dumps(stacks)))
        return answer

    def take_back_bag_change(self, uid: str, server: str, change_id) -> dict:
        """Put back each stack the change left alone since, and say plainly which ones were counted again."""
        if not self.path.is_file():
            return {"status": "unknown_change", "change_id": str(change_id)}
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            stored = self._stored_bag_change(db, uid, server, change_id)
            if stored is None:
                return {"status": "unknown_change", "change_id": str(change_id),
                        "action": "No saved change has this ID for this planet. Nothing was changed."}
            if stored["status"] == "taken_back":
                return {"status": "already_taken_back", "change_id": str(change_id)}
            current = {row["item_id"]: dict(row) for row in db.execute(
                """SELECT item_id,quantity,observed_at FROM dated_bag_counts WHERE uid=? AND server=? AND item_id IN (SELECT value FROM json_each(?))""",
                (uid, server, json.dumps([stack["item_id"] for stack in stored["stacks"]])))}
            prior = None
            if any(stack.get("archived_dough") for stack in stored["stacks"]):
                row = db.execute("""SELECT observed_at,quantity,source FROM dough_history WHERE uid=? AND server=?
                    ORDER BY observed_at DESC LIMIT 1""", (uid, server)).fetchone()
                prior = dict(row) if row else None
            restore, kept = bag_changes.restorable(stored["stacks"], current, dough_history=prior)
            for stack in restore:
                db.execute("UPDATE ingredient_counts SET quantity=?, observed_at=? WHERE uid=? AND server=? AND item_id=?",
                           (stack["was"], stack["was_counted_at"], uid, server, stack["item_id"]))
                if stack["was_source"] == "screenshot":
                    db.execute("INSERT OR IGNORE INTO screenshot_stacks VALUES (?,?,?)", (uid, server, stack["item_id"]))
                if stack["item_id"] == wallet.DOUGH:
                    db.execute("DELETE FROM dough_history WHERE uid=? AND server=? AND observed_at=?",
                               (uid, server, utc_instant(stack["was_counted_at"])))
            db.execute("UPDATE bag_changes SET status='taken_back' WHERE uid=? AND server=? AND change_id=?", (uid, server, str(change_id)))
        return bag_changes.take_back_receipt(change_id, restore, kept)

    def record_catch(self, planet: PlanetRole, reference: dict) -> dict:
        """One transaction for matching existing clues and recording only new discoveries."""
        scope = (planet.uid, planet.server)
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            rows = db.execute("""SELECT entry_id,name,state,category,note,observed_at FROM collection_entries
                WHERE uid=? AND server=?""", scope)
            answer = catch_log.prepare(planet, reference, rows)
            if undo := answer.get("undo"):
                stamp = undo["recorded_at"]
                for row in answer["catches"]:
                    if row["status"] != "discovered":
                        continue
                    db.execute("""INSERT INTO collection_entries VALUES (?,?,?,?,'discovered','creatures','',?)
                        ON CONFLICT(uid,server,entry_id) DO UPDATE SET state=excluded.state,observed_at=excluded.observed_at""",
                               (*scope, row["entry_id"], row["name"], stamp))
        return answer

    def take_back_catch(self, undo: catch_log.Undo) -> dict:
        changed = set()
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            for row in undo.changes:
                scope = (undo.planet.uid, undo.planet.server, row.entry_id, utc_instant(undo.recorded_at.isoformat()))
                if row.previous == "new":
                    result = db.execute("""DELETE FROM collection_entries WHERE uid=? AND server=? AND entry_id=?
                        AND state='discovered' AND note='' AND category='creatures' AND observed_at=?""", scope)
                else:
                    result = db.execute("""UPDATE collection_entries SET state='wanted',observed_at=?
                        WHERE uid=? AND server=? AND entry_id=? AND state='discovered' AND observed_at=?""",
                                        (datetime.now(UTC).isoformat(timespec="microseconds"), *scope))
                if result.rowcount:
                    changed.add(row.entry_id)
        return catch_log.undo_result(undo, changed)

    def record_omnidex_count(self, report: omnidex_rewards.CountReport) -> dict:
        with self.open() as db:
            changed = db.execute("""INSERT INTO omnidex_counts VALUES (?,?,?,?,?,?)
                ON CONFLICT(uid,server,track) DO UPDATE SET collected=excluded.collected,
                total=excluded.total, observed_at=excluded.observed_at
                WHERE excluded.observed_at >= omnidex_counts.observed_at""", report.values()).rowcount
        return {"status": "recorded" if changed else "newer_report_kept", "source": "player report"}

    def omnidex_counts(self, uid: str, server: str) -> list[dict]:
        with self.open() as db:
            return [dict(row) for row in db.execute("""SELECT track,collected,total,observed_at
                FROM omnidex_counts WHERE uid=? AND server=? ORDER BY track""", (uid, server))]

    def record_collection(self, entry: CollectionEntry):
        with self.open() as db:
            changed = db.execute("""INSERT INTO collection_entries VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT(uid,server,entry_id) DO UPDATE SET name=excluded.name, state=excluded.state,
                category=excluded.category, note=excluded.note, observed_at=excluded.observed_at
                WHERE excluded.observed_at >= collection_entries.observed_at""", entry.values()).rowcount
        return {"entry_id": entry.entry_id, "status": "recorded" if changed else "newer_entry_preserved"}

    def set_collection_state(self, uid: str, server: str, entry_id: str, state: EntryState, observed_at: datetime) -> dict:
        """Change only the report and its date, even if the player edited the clue since planning."""
        stamp = observed_at.astimezone(UTC).isoformat(timespec="microseconds")
        with self.open() as db:
            changed = db.execute("""UPDATE collection_entries SET state=?, observed_at=?
                WHERE uid=? AND server=? AND entry_id=? AND observed_at<=?""",
                (state, stamp, uid, server, entry_id, stamp)).rowcount
        return {"entry_id": entry_id, "status": "recorded" if changed else "missing_or_newer"}

    def add_collection_names(self, page: CollectionAdditions) -> dict:
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            rows = db.execute("SELECT name FROM collection_entries WHERE uid=? AND server=? AND category=?",
                              (page.uid, page.server, page.category))
            receipt = page.prepare(rows)
            db.executemany("INSERT INTO collection_entries VALUES (?,?,?,?,?,?,'',?)",
                           [(page.uid, page.server, key, name, page.state, page.category, receipt["observed_at"])
                            for key, name in receipt["added"].items()])
        return receipt

    def record_collection_page(self, page: CollectionPage) -> dict:
        recorded = set()
        stamp = page.stamp
        with self.open() as db:
            for entry_id, name in page.entries.items():
                changed = db.execute("""INSERT INTO collection_entries VALUES (?,?,?,?,?,?,'',?)
                    ON CONFLICT(uid,server,entry_id) DO UPDATE SET name=excluded.name, state=excluded.state,
                    category=excluded.category, observed_at=excluded.observed_at
                    WHERE excluded.observed_at >= collection_entries.observed_at""",
                    (page.uid, page.server, entry_id, name, page.state, page.category, stamp)).rowcount
                if changed:
                    recorded.add(entry_id)
        return page.receipt(recorded)

    def collection_entries(self, uid: str | None, server: str | None, state: str | None, category: str | None,
                           limit: int, offset: int, *, creatures_only: bool = False, since: datetime | None = None,
                           prefer_category: str | None = None, query: str | None = None,
                           entry_id: str | None = None) -> dict:
        role = collection_search_role(uid, server, query)
        cutoff = since.astimezone(UTC).isoformat(timespec="microseconds") if since else None
        term = query.lower() if query else None
        with self.open() as db:
            # SQLite's built-in lower() only handles ASCII.
            db.create_function("text_lower", 1, str.lower, deterministic=True)
            rows = db.execute("""SELECT uid,server,entry_id,name,state,category,note,observed_at FROM collection_entries
                WHERE (? OR (uid=? AND server=?)) AND (? IS NULL OR state=?) AND (? IS NULL OR category=?)
                AND (?=0 OR category='creatures' OR entry_id LIKE 'critter.%')
                AND (? IS NULL OR entry_id=?)
                AND (? IS NULL OR observed_at>?)
                AND (? IS NULL OR instr(text_lower(name),?) OR instr(text_lower(note),?) OR instr(category,?))
                ORDER BY CASE WHEN category=? THEN 0 ELSE 1 END,observed_at DESC,entry_id,uid,server LIMIT ? OFFSET ?""",
                (role is None, uid, server, state, state, category, category, creatures_only, entry_id, entry_id,
                 cutoff, cutoff, term, term, term, term, prefer_category, limit + 1, offset)).fetchall()
        return collection_results(rows, role, limit, offset)

    def recipe_collection_states(self, uid: str, server: str) -> dict[str, str]:
        """Read only the recipe IDs and states used when choosing a dish to discover."""
        with self.open() as db:
            return dict(db.execute("""SELECT entry_id,state FROM collection_entries
                WHERE uid=? AND server=? AND entry_id LIKE 'recipe.%'""", (uid, server)).fetchall())

    def record_cooking_report(self, report: cooking_progress.CookingReport, correct: bool = False) -> dict:
        with self.open() as db:
            changed = db.execute("""INSERT INTO cooking_reports VALUES (?,?,?,?)
                ON CONFLICT(uid,server,report_id) DO UPDATE SET payload=excluded.payload
                WHERE cooking_reports.payload=excluded.payload OR ?""", (*report.values(), correct)).rowcount
        return {"report_id": report.report_id, "status": "recorded" if changed else "correction_required"}

    def cooking_reports(self, uid: str, server: str) -> list[dict]:
        with self.open() as db:
            return [json.loads(row[0]) for row in db.execute("SELECT payload FROM cooking_reports WHERE uid=? AND server=? ORDER BY report_id", (uid, server))]

    def forget_cooking_report(self, uid: str, server: str, report_id: str) -> dict:
        with self.open() as db:
            removed = db.execute("DELETE FROM cooking_reports WHERE uid=? AND server=? AND report_id=?", (uid, server, report_id)).rowcount
        return {"report_id": report_id, "removed": bool(removed)}

    def record_recipe_book(self, entries: recipe_book.Entries, confirm_conflicts: bool = False) -> dict:
        recipe_book.validate_batch(entries)
        receipts = []
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            for entry in entries:
                changed = db.execute("""INSERT INTO recipe_book_entries VALUES (?,?,?,?,?,?)
                    ON CONFLICT(uid,server,recipe_id) DO UPDATE SET name=excluded.name,mark=excluded.mark,
                    observed_at=excluded.observed_at WHERE excluded.observed_at > recipe_book_entries.observed_at
                    OR (excluded.observed_at = recipe_book_entries.observed_at
                        AND (excluded.mark = recipe_book_entries.mark OR ?))""",
                    (*entry.values(), confirm_conflicts)).rowcount
                previous = None if changed else db.execute("""SELECT * FROM recipe_book_entries
                    WHERE uid=? AND server=? AND recipe_id=?""", entry.values()[:3]).fetchone()
                receipts.append(recipe_book.receipt(entry, bool(changed), previous))
        return {"entries": receipts}

    def list_recipe_book(self, uid: str, server: str, mark: recipe_book.Mark | None = None) -> dict:
        with self.open() as db:
            rows = db.execute("""SELECT * FROM recipe_book_entries WHERE uid=? AND server=?
                AND (? IS NULL OR mark=?) ORDER BY recipe_id""", (uid, server, mark, mark))
            return {"entries": recipe_book.rows_for_transfer(rows)}

    def forget_recipe_book_entry(self, uid: str, server: str, recipe_id: str) -> dict:
        with self.open() as db:
            deleted = db.execute("DELETE FROM recipe_book_entries WHERE uid=? AND server=? AND recipe_id=?",
                                 (uid, server, recipe_id)).rowcount
        return {"recipe_id": recipe_id, "removed": bool(deleted)}

    def record_museum_donations(self, entries: museum.Entries, confirm_conflicts: bool = False) -> dict:
        museum.validate_batch(entries)
        receipts = []
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            for entry in entries:
                changed = db.execute("""INSERT INTO museum_donations VALUES (?,?,?,?,?,?,?)
                    ON CONFLICT(uid,server,creature_id) DO UPDATE SET name=excluded.name,mark=excluded.mark,source=excluded.source,
                    observed_at=excluded.observed_at WHERE excluded.observed_at > museum_donations.observed_at
                    OR (excluded.observed_at = museum_donations.observed_at
                        AND (excluded.mark = museum_donations.mark OR ?))""",
                    (*entry.values(), confirm_conflicts)).rowcount
                previous = None if changed else db.execute("""SELECT * FROM museum_donations
                    WHERE uid=? AND server=? AND creature_id=?""", entry.values()[:3]).fetchone()
                receipts.append(museum.receipt(entry, bool(changed), previous))
        return {"entries": receipts}

    def list_museum_donations(self, uid: str, server: str, mark: museum.Mark | None = None) -> dict:
        with self.open() as db:
            rows = db.execute("""SELECT * FROM museum_donations WHERE uid=? AND server=?
                AND (? IS NULL OR mark=?) ORDER BY creature_id""", (uid, server, mark, mark))
            return {"entries": museum.rows_for_transfer(rows)}

    def forget_museum_donation(self, uid: str, server: str, creature_id: str) -> dict:
        with self.open() as db:
            deleted = db.execute("DELETE FROM museum_donations WHERE uid=? AND server=? AND creature_id=?",
                                 (uid, server, creature_id)).rowcount
        return {"creature_id": creature_id, "removed": bool(deleted)}

    def reward_discoveries(self, uid: str, server: str) -> list[dict]:
        """Read individual outfits and name-only discoveries without a page cutoff or private notes."""
        with self.open() as db:
            rows = db.execute("""SELECT entry_id,name,category,observed_at FROM collection_entries
                WHERE uid=? AND server=? AND state='discovered' AND
                (entry_id LIKE 'clothing.%' OR (entry_id LIKE 'local.%' AND category IN ('clothing','dishes')))""",
                              (uid, server))
            return [dict(row) for row in rows]

    def recipe_planning_evidence(self, uid: str, server: str) -> dict:
        with self.open() as db:
            rows = db.execute("""SELECT entry_id AS recipe_id,name,state AS mark,observed_at,'collection' AS source
                FROM collection_entries WHERE uid=? AND server=? AND entry_id LIKE 'recipe.%'
                UNION ALL SELECT recipe_id,name,mark,observed_at,'recipe_book' AS source
                FROM recipe_book_entries WHERE uid=? AND server=?""", (uid, server, uid, server))
            return recipe_book.planning_evidence(rows)

    def forget_collection(self, uid: str, server: str, entry_id: str):
        with self.open() as db:
            row = db.execute("""DELETE FROM collection_entries WHERE uid=? AND server=? AND entry_id=?
                RETURNING *""", (uid, server, entry_id)).fetchone()
            if row is None:
                return {"entry_id": entry_id, "removed": False}
            undo_id = str(uuid4())
            db.execute("INSERT INTO deleted_collection_entries VALUES (?,?,?,?,?)",
                       (uid, server, entry_id, undo_id, json.dumps(dict(row))))
        return {"entry_id": entry_id, "removed": True, "name": row["name"], "undo_id": undo_id}

    def undo_collection_forget(self, uid: str, server: str, entry_id: str, undo_id: str) -> dict:
        with self.open() as db:
            row = db.execute("""DELETE FROM deleted_collection_entries WHERE uid=? AND server=? AND entry_id=?
                AND undo_id=? RETURNING snapshot""", (uid, server, entry_id, undo_id)).fetchone()
            if row is None:
                return {"entry_id": entry_id, "status": "not_undoable"}
            entry = json.loads(row["snapshot"])
            db.execute("""INSERT INTO collection_entries VALUES
                (:uid,:server,:entry_id,:name,:state,:category,:note,:observed_at)""", entry)
        return {"entry_id": entry_id, "status": "restored", "name": entry["name"]}

    def record_visit(self, visit: Visit):
        with self.open() as db:
            db.execute("""INSERT INTO neighbor_visits VALUES (?,?,?,?,?,?,?) ON CONFLICT(uid,server,name_key,visited_at)
                DO UPDATE SET name=excluded.name, gift=excluded.gift, note=excluded.note""", visit.values())
        return {"status": "recorded", **visit.model_dump(mode="json")}

    def forget_visit(self, uid, server, name, visited_at):
        with self.open() as db:
            deleted = db.execute("DELETE FROM neighbor_visits WHERE uid=? AND server=? AND name_key=? AND visited_at=?",
                (uid, server, name.strip().casefold(), visited_at.astimezone(UTC).isoformat(timespec="microseconds"))).rowcount
        return {"removed": bool(deleted)}

    def record_day_gift(self, report: DayGift) -> dict:
        with self.open() as db:
            db.execute("""INSERT INTO neighbor_gift_days VALUES (?,?,?,?,?,?,?,?,?)
                ON CONFLICT(uid,server,name_key,gifted_on,time_zone)
                DO UPDATE SET name=excluded.name, gift=excluded.gift, source=excluded.source, note=excluded.note""",
                report.values())
        return {"status": "recorded", **report.model_dump(mode="json"), "precision": "day"}

    def record_neighbor_report(self, entry: neighbor_reports.Entry, replacing: neighbor_reports.Report | None = None) -> dict:
        uid, server, kind, report_id, payload = entry.values()
        with self.open() as db:
            if replacing is None:
                result = db.execute("""INSERT INTO neighbor_reports VALUES (?,?,?,?,?)
                    ON CONFLICT(uid,server,kind,report_id) DO UPDATE SET payload=excluded.payload
                    WHERE neighbor_reports.payload=excluded.payload""", entry.values())
            else:
                result = db.execute("""UPDATE neighbor_reports SET payload=? WHERE uid=? AND server=? AND kind=?
                    AND report_id=? AND payload IN (?,?)""", (payload, uid, server, kind, report_id, entry.replacing(replacing), payload))
        return {"status": "recorded" if result.rowcount else "report_changed", **entry.model_dump(mode="json", exclude_none=True)}

    def list_neighbor_reports(self, uid: str, server: str) -> list[dict]:
        with self.open() as db:
            rows = db.execute("SELECT payload FROM neighbor_reports WHERE uid=? AND server=? ORDER BY kind,report_id", (uid, server))
            return [json.loads(row[0]) for row in rows]

    def forget_neighbor_report(self, uid: str, server: str, kind: neighbor_reports.ReportKind, report_id: str) -> dict:
        with self.open() as db:
            removed = db.execute("DELETE FROM neighbor_reports WHERE uid=? AND server=? AND kind=? AND report_id=?",
                                 (uid, server, kind, report_id)).rowcount
        return {"report_id": report_id, "removed": bool(removed)}

    def save_crop_fields(self, entries: list[crop_breeding.Entry], replacing: crop_breeding.SavedReport | None = None) -> list[dict]:
        """Merge reported beds atomically, accepting an identical retry or an exact correction."""
        results = []
        with self.open() as db:
            db.execute("BEGIN IMMEDIATE")
            for entry in entries:
                *key, payload = entry.values()
                if replacing is not None:
                    changed = db.execute("""UPDATE crop_field_reports SET payload=?
                        WHERE uid=? AND server=? AND report_id=? AND payload IN (?,?)""",
                        (payload, *key, entry.replacing(replacing), payload)).rowcount
                    status = "recorded" if changed else "report_changed"
                else:
                    added = db.execute("INSERT INTO crop_field_reports VALUES (?,?,?,?) ON CONFLICT DO NOTHING", (*key, payload)).rowcount
                    if added:
                        status = "recorded"
                    else:
                        current, = db.execute("SELECT payload FROM crop_field_reports WHERE uid=? AND server=? AND report_id=?", key).fetchone()
                        status = "already_present" if current == payload else "report_changed"
                results.append({"report_id": str(entry.report_id), "status": status})
        return results

    def crop_fields(self, uid: str, server: str, report_id: str | None = None) -> list[dict]:
        with self.open() as db:
            return [json.loads(row[0]) for row in db.execute("""SELECT payload FROM crop_field_reports
                WHERE uid=? AND server=? AND report_id=COALESCE(?,report_id) ORDER BY report_id""", (uid, server, report_id))]

    def forget_crop_field(self, entry: crop_breeding.Entry) -> dict:
        with self.open() as db:
            removed = db.execute("""DELETE FROM crop_field_reports WHERE uid=? AND server=? AND report_id=? AND payload=?""", entry.values())
        return {"report_id": str(entry.report_id), "removed": bool(removed.rowcount)}

    def forget_day_gift(self, uid, server, name, gifted_on, time_zone) -> dict:
        with self.open() as db:
            deleted = db.execute("""DELETE FROM neighbor_gift_days
                WHERE uid=? AND server=? AND name_key=? AND gifted_on=? AND time_zone=?""",
                (uid, server, name.strip().casefold(), gifted_on.isoformat(), time_zone)).rowcount
        return {"removed": bool(deleted)}

    def visits(self, uid, server, name=None, limit=20, offset=0, *, gift_names: tuple[str, ...] = (),
               notes_only: bool = False):
        key = name.strip().casefold() if name else None
        if gift_names:
            where = "name_key IN (" + ",".join("?" for _ in gift_names) + ")"
            names = gift_names
        else:
            where = "(? IS NULL OR name_key=?)"
            names = (key, key)
        row_limit = -1 if limit is None else limit + 1
        filters = (uid, server, *names, row_limit, offset)
        actual_gift = "AND TRIM(gift)<>''" if gift_names else ""
        if notes_only:
            where += " AND TRIM(note)<>''"
        with self.open() as db:
            db.execute("BEGIN")
            rows = db.execute(f"""SELECT name,visited_at,gift,note FROM neighbor_visits WHERE uid=? AND server=?
                AND {where} {actual_gift} ORDER BY visited_at DESC,name_key LIMIT ? OFFSET ?""", filters).fetchall()
            days = db.execute(f"""SELECT name,gifted_on,time_zone,gift,source,note FROM neighbor_gift_days
                WHERE uid=? AND server=? AND {where}
                ORDER BY gifted_on DESC,name_key,time_zone LIMIT ? OFFSET ?""", filters).fetchall()
        result = {"source": "player visit journal", "visits": [dict(row) for row in rows[:limit]],
                  "next_offset": offset + limit if limit is not None and len(rows) > limit else None}
        if days:
            result.update(gift_days=[{**dict(row), "precision": "day"} for row in days[:limit]],
                          next_gift_day_offset=offset + limit if limit is not None and len(days) > limit else None)
        return result

    @staticmethod
    def _gift_times(db, uid, server, at: datetime):
        """A later visit without a gift must not hide an earlier gift report."""
        rows = db.execute("""SELECT gift, MAX(utc_instant(visited_at)) FROM neighbor_visits
            WHERE uid=? AND server=? AND gift IS NOT NULL AND utc_instant(visited_at)<=?
            GROUP BY gift""", (uid, server, utc_instant(at.isoformat())))
        return {gift: datetime.fromisoformat(at) for gift, at in rows}

    @staticmethod
    def _day_gifts(db, uid, server) -> list[DayGift]:
        return [DayGift.model_validate(dict(row)) for row in db.execute("""SELECT uid,server,name,gifted_on,
            time_zone,gift,source,note FROM neighbor_gift_days WHERE uid=? AND server=?""", (uid, server))]

    def gift_reports(self, uid, server, *, at: datetime | None = None) -> GiftReports:
        """Read gifts that may have used the bag. A later-dated gift waits for its time."""
        at = at or datetime.now(UTC)
        with self.open() as db:
            db.execute("BEGIN")
            return GiftReports(self._gift_times(db, uid, server, at), days_begun(self._day_gifts(db, uid, server), at))

    def later_gifts(self, uid, server, at: datetime) -> list[dict]:
        """List gifts dated after this plan so the player can check the recorded time."""
        with self.open() as db:
            db.execute("BEGIN")
            exact = [dict(row) for row in db.execute("""SELECT name,gift,visited_at FROM neighbor_visits
                WHERE uid=? AND server=? AND TRIM(gift)<>'' AND utc_instant(visited_at)>? ORDER BY utc_instant(visited_at)""",
                (uid, server, utc_instant(at.isoformat())))]
            return exact + later_days(self._day_gifts(db, uid, server), at)

    def latest_visits(self, uid, server, *, at: datetime | None = None):
        """Return each Neighbor's last visit up to now. A later-dated record waits for its time."""
        now = utc_instant((at or datetime.now(UTC)).isoformat())
        with self.open() as db:
            return [dict(row) for row in db.execute("""SELECT name,visited_at,gift,note FROM (
                SELECT *,ROW_NUMBER() OVER (PARTITION BY name_key ORDER BY visited_at DESC) AS position
                FROM neighbor_visits WHERE uid=? AND server=? AND utc_instant(visited_at)<=?) WHERE position=1""",
                                                      (uid, server, now))]

    def latest_neighbor_gifts(self, uid, server, *, at: datetime | None = None):
        """Return the last actual gift per Neighbor, even after a later giftless visit."""
        at = at or datetime.now(UTC)
        with self.open() as db:
            db.execute("BEGIN")
            exact = {row["name_key"]: {"name": row["name"], "gift": row["gift"], "visited_at": row["visited_at"]}
                     for row in db.execute("""SELECT name_key,name,gift,visited_at FROM (
                    SELECT *, ROW_NUMBER() OVER (PARTITION BY name_key ORDER BY utc_instant(visited_at) DESC) AS position
                    FROM neighbor_visits WHERE uid=? AND server=? AND TRIM(gift)<>'' AND utc_instant(visited_at)<=?)
                    WHERE position=1""", (uid, server, utc_instant(at.isoformat())))}
            days = self._day_gifts(db, uid, server)
        return latest_gifts(exact, days, at)

    def gifted_neighbors_since(self, uid, server, since: datetime, *, at: datetime | None = None) -> dict[str, str | dict]:
        """Keep a reported gift even when a later visit was just a chat. A later-dated gift waits for its time."""
        at = at or datetime.now(UTC)
        cutoff = utc_instant(since.isoformat())
        with self.open() as db:
            db.execute("BEGIN")
            rows = db.execute("""SELECT name_key,MAX(utc_instant(visited_at)) FROM neighbor_visits
                WHERE uid=? AND server=? AND TRIM(gift)<>'' AND utc_instant(visited_at) BETWEEN ? AND ? GROUP BY name_key""",
                (uid, server, cutoff, utc_instant(at.isoformat())))
            exact = dict(rows.fetchall())
            days = self._day_gifts(db, uid, server)
        return gifts_since(exact, days, since, at)

    def planning_roles(self):
        with self.open() as db:
            return [dict(row) for row in db.execute("""SELECT uid,server FROM observations
                UNION SELECT uid,server FROM omnidex_counts
                UNION SELECT uid,server FROM collection_entries UNION SELECT uid,server FROM neighbor_visits
                UNION SELECT uid,server FROM neighbor_gift_days
                UNION SELECT uid,server FROM recipe_book_entries
                UNION SELECT uid,server FROM cooking_reports
                UNION SELECT uid,server FROM neighbor_reports
                UNION SELECT uid,server FROM crop_field_reports
                UNION SELECT uid,server FROM museum_donations
                UNION SELECT uid,server FROM ingredient_counts
                UNION SELECT substr(scope,instr(scope,'/')+1),substr(scope,1,instr(scope,'/')-1) FROM (
                    SELECT scope FROM saved_task_boards UNION SELECT scope FROM journal_pages WHERE recall=1)
                    WHERE instr(scope,'/')>0
                UNION SELECT json_extract(setup,'$.planet.uid'),json_extract(setup,'$.planet.server') FROM goal_setups
                UNION SELECT uid,server FROM told_planets
                ORDER BY uid,server""")]

    def tell_planet(self, uid: str, server: str, name: str | None, galaxy: str | None = None) -> dict:
        """Remember a planet the player named. Telling it again corrects the name."""
        with self.open() as db:
            existed = db.execute("SELECT 1 FROM told_planets WHERE uid=? AND server=?", (uid, server)).fetchone()
            db.execute("""INSERT INTO told_planets (uid,server,name,told_at,galaxy) VALUES (?,?,?,?,?)
                ON CONFLICT(uid,server) DO UPDATE SET name=coalesce(excluded.name,told_planets.name),
                galaxy=coalesce(excluded.galaxy,told_planets.galaxy), told_at=excluded.told_at""",
                (uid, server, name, datetime.now(UTC).isoformat(), galaxy))
        return {"status": "updated" if existed else "remembered"}

    def told_galaxy(self, uid: str, server: str) -> str | None:
        with self.open() as db:
            row = db.execute("SELECT galaxy FROM told_planets WHERE uid=? AND server=?", (uid, server)).fetchone()
            return row["galaxy"] if row else None

    def told_planets(self) -> list[dict]:
        with self.open() as db:
            return [dict(row) for row in db.execute("SELECT uid,server,name,galaxy FROM told_planets ORDER BY uid,server")]

    def forget_told_planet(self, uid: str, server: str) -> dict:
        """Forget only the player's naming. Counts and readings for the planet stay until removed separately."""
        with self.open() as db:
            removed = db.execute("DELETE FROM told_planets WHERE uid=? AND server=?", (uid, server)).rowcount
        return {"uid": uid, "server": server, "removed": bool(removed)}

    def forget_planet_readings(self, uid: str, server: str) -> dict:
        """Delete the planet's readings. A source that stays signed in can save a new one."""
        with self.open() as db:
            removed = db.execute("DELETE FROM observations WHERE uid=? AND server=?", (uid, server)).rowcount
        return {"uid": uid, "server": server, "removed_readings": removed,
                "next_step": "The next refresh or import saves a new reading. To prevent that, stop refreshing and sign the "
                             "collector out of HoYoLAB."}

    def delete_saved_planet(self, planet: PlanetRole, delete_pages: bool,
                            reviewed_revision: str | None = None) -> tuple[dict, list[tuple[str, str]]]:
        """Review or delete one planet and return the affected page keys for waiting copies."""
        review = planet_deletion.Review(planet, delete_pages, str(self.path.resolve()), hosted=False)
        selections = planet_deletion.selections(planet, delete_pages)
        with self.open() as db:
            db.execute("BEGIN" if reviewed_revision is None else "BEGIN IMMEDIATE")
            for selection in selections:
                review.record(selection, db.execute(selection.select, selection.args))
            for selection in planet_deletion.retained_selections():
                review.retain(selection, db.execute(selection.select, selection.args).fetchone()["total"])
            if reviewed_revision is None:
                return review.receipt("review_required"), review.deleted_pages
            if not review.matches(reviewed_revision):
                return planet_deletion.CHANGED.copy(), []
            if delete_pages:
                db.execute("""INSERT INTO journal_taken_back(scope,id)
                    SELECT scope,id FROM journal_pages WHERE scope=? AND recall=0 ON CONFLICT DO NOTHING""",
                           (f"{planet.server}/{planet.uid}",))
            for selection in selections:
                if selection.remove and not selection.cascades:
                    db.execute(selection.delete, selection.args)
        return review.receipt("deleted"), review.deleted_pages

    def remember(self, snap: dict):
        role = snap["role"]
        with self.open() as db:
            db.execute("INSERT OR REPLACE INTO observations VALUES (?, ?, ?, ?)",
                       (role["uid"], role["server"], snap["observed_at"], json.dumps(snap)))

    def changes(self, uid: str, server: str, since: datetime | None = None, *, neighbor_roster: bool = False,
                source: ReadingSource | None = None, until: datetime | None = None):
        """Use the last matching reading at or before each requested instant."""
        check_comparison_dates(since, until)
        readings = "SELECT at, payload FROM observations WHERE uid=? AND server=?"
        params = (uid, server)
        if until is not None:
            readings += " AND utc_instant(at)<=?"
            params += (utc_instant(until.isoformat()),)
        if source is not None:
            readings += " AND json_extract(payload, '$.source')=?"
            params += (source,)
        if neighbor_roster:
            readings += " AND json_type(payload, '$.facts.neighbors.entries')='array'"
        with self.open() as db:
            db.execute("BEGIN")
            rows = db.execute(readings + " ORDER BY utc_instant(at) DESC LIMIT 2", params).fetchall()
            if not rows:
                if until is not None:
                    return {"status": "no_reading_by_end", "requested_until": until.isoformat()}
                return {"status": "needs_baseline", "available_observations": 0}
            if since is None:
                if len(rows) < 2:
                    return {"status": "first_observation", "available_observations": 1, "last_seen": rows[0]["at"]}
                baseline = rows[1]
            else:
                baseline = db.execute(readings + " AND utc_instant(at)<=? ORDER BY utc_instant(at) DESC LIMIT 1",
                    (*params, utc_instant(since.isoformat()))).fetchone()
                if baseline is None:
                    return {"status": "no_baseline_at_requested_time", "requested_since": since.isoformat()}
                if baseline["at"] == rows[0]["at"]:
                    return {"status": "no_later_observation", "last_seen": baseline["at"]}
        latest, earlier = json.loads(rows[0]["payload"]), json.loads(baseline["payload"])
        return compare_rosters(earlier, latest) if neighbor_roster else compare_readings(earlier, latest)

    def week_records(self, uid: str | None, server: str | None, since: datetime, before: datetime) -> dict:
        """Everything this journal saved for a stretch of time: the planet's records, finished goals and the profile."""
        lower, upper = utc_instant(since.isoformat()), utc_instant(before.isoformat())
        planet = (uid, server)
        with self.open() as db:
            db.execute("BEGIN")
            goals = [dict(row) for row in db.execute("""SELECT goals.id,title,finished_at FROM goals JOIN goal_finished USING(id)
                WHERE done AND utc_instant(finished_at)>=? AND utc_instant(finished_at)<? ORDER BY utc_instant(finished_at)""",
                                                      (lower, upper))]
            undated = db.execute("SELECT COUNT(*) FROM goals WHERE done AND id NOT IN (SELECT id FROM goal_finished)").fetchone()[0]
            records = {"goals": goals, "goals_undated": undated, "visits": [], "day_gifts": [], "cooking_reports": [],
                       "recipe_marks": [], "donations": [], "discoveries": [], "profile": {}}
            if uid is None:
                return records
            records["visits"] = [dict(row) for row in db.execute("""SELECT name,visited_at,gift,note FROM neighbor_visits
                WHERE uid=? AND server=? AND utc_instant(visited_at)>=? AND utc_instant(visited_at)<?""", (*planet, lower, upper))]
            records["day_gifts"] = [dict(row) for row in db.execute("""SELECT name,gifted_on,time_zone,gift,note FROM neighbor_gift_days
                WHERE uid=? AND server=?""", planet)]
            records["cooking_reports"] = [json.loads(row[0]) for row in db.execute(
                "SELECT payload FROM cooking_reports WHERE uid=? AND server=? ORDER BY report_id", planet)]
            for key, query in (("recipe_marks", "SELECT name,observed_at FROM recipe_book_entries WHERE mark='learned'"),
                               ("donations", "SELECT name,observed_at FROM museum_donations WHERE mark='donated'"),
                               ("discoveries", "SELECT name,observed_at FROM collection_entries WHERE state='discovered'")):
                records[key] = [dict(row) for row in db.execute(
                    f"{query} AND uid=? AND server=? AND utc_instant(observed_at)>=? AND utc_instant(observed_at)<?",
                    (*planet, lower, upper))]
        records["profile"] = self.changes(uid, server, since, until=before)
        return records

    def timeline(self, uid: str, server: str, since: datetime | None, limit: int, source: ReadingSource | None = None) -> dict:
        with self.open() as db:
            result = db.execute("""WITH history AS MATERIALIZED (
                SELECT at,utc_instant(at) AS stamp FROM observations WHERE uid=:uid AND server=:server
                AND (:source IS NULL OR json_extract(payload, '$.source')=:source)),
                baseline AS (SELECT at,stamp,0 AS later FROM history WHERE stamp<=:since ORDER BY stamp DESC LIMIT 1),
                subsequent AS (SELECT at,stamp,1 AS later FROM history
                               WHERE :since IS NULL OR stamp>:since ORDER BY stamp LIMIT :count),
                page AS (SELECT * FROM baseline UNION ALL SELECT * FROM subsequent)
                SELECT page.later,o.payload FROM page JOIN observations o ON o.uid=:uid AND o.server=:server AND o.at=page.at
                ORDER BY page.later,page.stamp""",
                {"uid": uid, "server": server, "since": utc_instant(since.isoformat()) if since else None, "count": limit + 1,
                 "source": source}).fetchall()
        baseline = next((json.loads(row["payload"]) for row in result if not row["later"]), None)
        later = [json.loads(row["payload"]) for row in result if row["later"]]
        return {**progress_timeline(baseline, later, since, limit),
                "role": {"uid": uid, "server": server}, "source_filter": source}

    def coverage(self, uid: str, server: str) -> dict:
        """Find the newest evidence for each section, even when the last read was partial."""
        sections = {}
        with self.open() as db:
            rows = db.execute("""SELECT at,payload FROM observations WHERE uid=? AND server=?
                ORDER BY utc_instant(at) DESC""", (uid, server))
            for row in rows:
                card = json.loads(row["payload"])
                facts = card["facts"]
                stamp = {"observed_at": row["at"], "source": card.get("source")}
                profile = facts.get("profile") or {}
                if any(value is not None for key, value in profile.items() if key != "activity"):
                    sections.setdefault("profile", stamp)
                if profile.get("activity"):
                    sections.setdefault("activity", stamp)
                if facts.get("record_card"):
                    sections.setdefault("record_card", stamp)
                omnidex = facts.get("omnidex") or {}
                if any(value is not None for key, value in omnidex.items() if key != "categories"):
                    sections.setdefault("omnidex", stamp)
                if isinstance(categories := omnidex.get("categories"), list):
                    sections.setdefault("categories", {**stamp, "empty": not categories})
                neighbors = facts.get("neighbors") or {}
                if isinstance(entries := neighbors.get("entries"), list):
                    sections.setdefault("neighbors", {**stamp, "empty": not entries and not count(neighbors.get("returned_count"))})
        return reading_coverage(uid, server, sections)

    def saved_roles(self):
        with self.open() as db:
            return [dict(row) for row in db.execute("""SELECT uid, server, at AS last_seen FROM (
                SELECT uid, server, at, ROW_NUMBER() OVER (PARTITION BY uid,server ORDER BY utc_instant(at) DESC) AS position
                FROM observations) WHERE position=1 ORDER BY uid,server""")]

    def imported_market(self, kind: str) -> dict | None:
        if not self.path.is_file():
            return None
        with self.open() as db:
            row = db.execute("SELECT payload FROM market_imports WHERE kind=?", (kind,)).fetchone()
        return json.loads(row["payload"]) if row else None

    def latest(self, uid: str, server: str, *, profile_or_omnidex: bool = False,
               complete_planet_card: bool = False):
        condition = ""
        if complete_planet_card:
            condition = """ AND json_extract(payload, '$.source')='HoYoLAB Planet Card'
                AND coalesce(json_extract(payload, '$.status'), 'observed')!='partial'
                AND json_type(payload, '$.facts.profile')='object'
                AND json_type(payload, '$.facts.omnidex')='object'"""
        elif profile_or_omnidex:
            condition = """ AND (json_type(payload, '$.facts.profile')='object'
                          OR json_type(payload, '$.facts.omnidex')='object')"""
        with self.open() as db:
            row = db.execute("SELECT payload FROM observations WHERE uid=? AND server=?" + condition +
                             " ORDER BY utc_instant(at) DESC LIMIT 1",
                             (uid, server)).fetchone()
        return json.loads(row[0]) if row else None

    def last_planet_card_at(self, uid: str, server: str) -> str | None:
        """A newer Battle Chronicle cannot clear a failed browser refresh."""
        with self.open() as db:
            row = db.execute("""SELECT at FROM observations WHERE uid=? AND server=?
                              AND json_extract(payload, '$.source')='HoYoLAB Planet Card'
                              ORDER BY utc_instant(at) DESC LIMIT 1""", (uid, server)).fetchone()
        return row["at"] if row else None

    def achievement_readings(self, uid: str, server: str) -> list:
        """Read the dated observations that contain a counter used by an achievement."""
        with self.open() as db:
            rows = db.execute("""SELECT payload FROM observations WHERE uid=? AND server=?
                AND (json_extract(payload,'$.facts.record_card.home_rating') IS NOT NULL
                     OR json_extract(payload,'$.facts.omnidex.collected') IS NOT NULL)
                ORDER BY utc_instant(at) DESC""", (uid, server))
            return [json.loads(row[0]) for row in rows]

    def tree_level(self, uid: str, server: str) -> dict:
        """Find the most recent valid tree level, including older observations with string counters."""
        with self.open() as db:
            readings = db.execute("""SELECT at, json_extract(payload,'$.source') AS source,
                json_extract(payload,'$.facts.profile.tree_level') AS level FROM observations
                WHERE uid=? AND server=? AND json_type(payload,'$.facts.profile.tree_level') IN ('integer','text')
                ORDER BY utc_instant(at) DESC""", (uid, server))
            for row in readings:
                if level := count(row["level"]):
                    return {"level": level, "source": row["source"], "observed_at": row["at"]}
        return {"status": "level_unknown"}

    def collection_card(self, latest: dict) -> dict:
        """Use the last observed category list when a newer card only reports other fields."""
        if not latest or isinstance((latest["facts"].get("omnidex") or {}).get("categories"), list):
            return latest
        role = latest["role"]
        with self.open() as db:
            row = db.execute("""SELECT payload FROM observations WHERE uid=? AND server=? AND utc_instant(at)<=?
                AND json_type(payload, '$.facts.omnidex.categories')='array' ORDER BY utc_instant(at) DESC LIMIT 1""",
                (role["uid"], role["server"], utc_instant(latest["observed_at"]))).fetchone()
        return {**json.loads(row[0]), "latest_card_at": latest["observed_at"]} if row else latest

    def observed_neighbors(self, uid: str, server: str, *, at: datetime | None = None) -> dict:
        """Find the last roster for this role, optionally limited to a plan's observation time."""
        query = """SELECT at, payload FROM observations WHERE uid=? AND server=?
            AND json_type(payload, '$.facts.neighbors.entries')='array'"""
        latest_first = " ORDER BY utc_instant(at) DESC LIMIT 1"
        pending = {}
        with self.open() as db:
            latest_row = db.execute("SELECT at FROM observations WHERE uid=? AND server=? ORDER BY utc_instant(at) DESC LIMIT 1",
                                    (uid, server)).fetchone()
            latest = latest_row["at"] if latest_row else None
            row = db.execute(query + latest_first, (uid, server)).fetchone()
            if row and at is not None and datetime.fromisoformat(row["at"]) > at:
                pending = {"pending_roster_at": row["at"]}
                row = db.execute(query + " AND utc_instant(at)<=?" + latest_first,
                                 (uid, server, utc_instant(at.isoformat()))).fetchone()
        if row is None:
            if pending:
                return {"status": "roster_observation_pending", "latest_card_at": latest, **pending,
                        "action": "Check the roster observation time or supply the names confirmed in game."}
            return {"status": "no_neighbor_observation", "latest_card_at": latest,
                    "action": "Collect another Planet Card reading. This role has no saved Neighbor section yet."}
        card = json.loads(row["payload"])
        neighbors = card["facts"]["neighbors"]
        return {"status": "observed", "source": card["source"], "observed_at": card["observed_at"], **pending,
                "latest_card_at": latest, "role": card["role"], "entries": neighbors["entries"],
                "returned_count": neighbors.get("returned_count", len(neighbors["entries"])),
                "coverage": "Planet Card favor_level is reported only when matched. Missing levels, daily gifts, "
                            "encounters and full roster coverage are unknown."}
