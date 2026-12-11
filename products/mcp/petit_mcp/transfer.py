"""Export one local player's data and restore it into a fresh private directory."""

import argparse
import json
import os
from pathlib import Path
import sqlite3
import tempfile

from .account import now
from .connect import save
from .journal import Journal

MARKETS = ("shop", "crop_list", "seed_list")


def export_player(directory: Path, destination: Path) -> dict:
    goals, observations, markets = [], [], {}
    database = directory / "companion.sqlite3"
    if database.is_file():
        with Journal(database).open() as db:
            db.execute("BEGIN")
            goals = [dict(row) for row in db.execute("SELECT id,title,priority,minutes,done FROM goals ORDER BY id")]
            observations = [json.loads(row[0]) for row in db.execute("SELECT payload FROM observations ORDER BY at,uid,server")]
    for kind in MARKETS:
        path = directory / (kind + ".json")
        if path.is_file():
            markets[kind] = json.loads(path.read_text(encoding="utf-8"))
    if not directory.is_dir() or not (database.is_file() or markets):
        raise ValueError("No journal or market observations were found at this location.")
    backup = {"format": "petit-player-v1", "exported_at": now(), "goals": goals,
              "observations": observations, "markets": markets}
    # Create the private file exclusively. A previous export remains usable on a failed retry.
    content = json.dumps(backup, ensure_ascii=False, indent=2).encode("utf-8")
    fd = os.open(destination, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        destination.unlink(missing_ok=True)
        raise
    return {"goals": len(goals), "observations": len(observations), "markets": len(markets)}


def restore_player(source: Path, directory: Path) -> dict:
    if directory.exists():
        raise ValueError("Choose a fresh destination directory. Existing player data must be preserved.")
    backup = json.loads(source.read_text(encoding="utf-8"))
    if not isinstance(backup, dict) or backup.get("format") != "petit-player-v1":
        raise ValueError("Unknown player export format.")
    goals, observations, markets = (backup[k] for k in ("goals", "observations", "markets"))
    if not isinstance(goals, list) or not isinstance(observations, list) or not isinstance(markets, dict):
        raise ValueError("Incomplete player export.")
    with tempfile.TemporaryDirectory(dir=directory.parent) as temp:
        stage = Path(temp) / "player"
        stage.mkdir(mode=0o700)
        book = Journal(stage / "companion.sqlite3")
        with book.open() as db:
            for goal in goals:
                db.execute("INSERT INTO goals VALUES (?, ?, ?, ?, ?)",
                           tuple(goal[k] for k in ("id", "title", "priority", "minutes", "done")))
            for snap in observations:
                role = snap["role"]
                if not isinstance(snap["facts"], dict):
                    raise ValueError("Invalid snapshot.")
                db.execute("INSERT INTO observations VALUES (?, ?, ?, ?)",
                           (role["uid"], role["server"], snap["observed_at"], json.dumps(snap)))
        for kind, record in markets.items():
            if kind not in MARKETS or record.get("source") != "Starmigo" or record.get("kind") != kind:
                raise ValueError("Invalid market observation.")
            save(stage / (kind + ".json"), record)
        if directory.exists():
            raise ValueError("Restore destination was created by another process.")
        stage.rename(directory)
    return {"goals": len(goals), "observations": len(observations), "markets": len(markets)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("export", "restore"))
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--file", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.operation == "export":
            result = export_player(args.state_dir, args.file)
        else:
            result = restore_player(args.file, args.state_dir)
    except (OSError, ValueError, KeyError, TypeError, sqlite3.Error) as error:
        parser.exit(1, f"Could not {args.operation} player data ({type(error).__name__}). Check the file format, permissions, and fresh destination.\n")
    print(json.dumps(result))
