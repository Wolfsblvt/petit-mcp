"""Single-player on-device plans and role-scoped Chronicle observations."""

from contextlib import contextmanager
import json
from pathlib import Path
import sqlite3

class Journal:
    def __init__(self, path: Path):
        self.path = path

    @contextmanager
    def open(self):
        self.path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
        db = sqlite3.connect(self.path, timeout=10)
        db.row_factory = sqlite3.Row
        try:
            with db:
                db.executescript("""
                    CREATE TABLE IF NOT EXISTS goals (
                        id TEXT PRIMARY KEY, title TEXT NOT NULL, priority INTEGER NOT NULL,
                        minutes INTEGER, done INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE IF NOT EXISTS observations (
                        uid TEXT NOT NULL, server TEXT NOT NULL, at TEXT NOT NULL, payload TEXT NOT NULL,
                        PRIMARY KEY(uid, server, at)
                    );
                """)
                yield db
        finally:
            db.close()

    def save_goal(self, key: str, title: str, priority: int, minutes: int | None, done: bool):
        with self.open() as db:
            db.execute("""INSERT INTO goals VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET
                title=excluded.title, priority=excluded.priority, minutes=excluded.minutes, done=excluded.done""",
                       (key, title, priority, minutes, done))
        return {"id": key, "status": "saved"}

    def list_goals(self):
        with self.open() as db:
            return [dict(row) for row in db.execute("SELECT * FROM goals ORDER BY done, priority DESC, id")]

    def delete_goal(self, key: str):
        with self.open() as db:
            removed = db.execute("DELETE FROM goals WHERE id=?", (key,)).rowcount
        return {"id": key, "deleted": bool(removed)}

    def remember(self, snap: dict):
        role = snap["role"]
        with self.open() as db:
            db.execute("INSERT OR REPLACE INTO observations VALUES (?, ?, ?, ?)",
                       (role["uid"], role["server"], snap["observed_at"], json.dumps(snap)))

    def changes(self, uid: str, server: str):
        with self.open() as db:
            rows = db.execute("SELECT payload FROM observations WHERE uid=? AND server=? ORDER BY at DESC LIMIT 2",
                              (uid, server)).fetchall()
        observations = [json.loads(row[0]) for row in rows]
        if len(observations) < 2:
            return {"status": "needs_baseline" if not rows else "first_observation",
                    "available_observations": len(rows)}
        latest, earlier = observations
        changes = []
        for section, keys in {"profile": ("level", "tree_level", "active_days"), "omnidex": ("collected", "total", "score")}.items():
            before = earlier["facts"].get(section, {})
            after = latest["facts"].get(section, {})
            for key in keys:
                if key in before and key in after and before[key] != after[key]:
                    changes.append({"field": f"{section}.{key}", "from": before[key], "to": after[key]})
        return {"status": "ok", "since": earlier["observed_at"], "until": latest["observed_at"],
                "changes": changes, "coverage": "Comparable observed totals across the two reads. No intervening event history."}

    def saved_roles(self):
        with self.open() as db:
            return [dict(row) for row in db.execute("SELECT uid, server, MAX(at) AS last_seen FROM observations GROUP BY uid, server ORDER BY uid, server")]

    def latest(self, uid: str, server: str):
        with self.open() as db:
            row = db.execute("SELECT payload FROM observations WHERE uid=? AND server=? ORDER BY at DESC LIMIT 1",
                             (uid, server)).fetchone()
        return json.loads(row[0]) if row else None
