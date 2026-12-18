"""Export one local player's data and restore it into a fresh private directory."""

import argparse
from datetime import UTC, datetime
import json
from pathlib import Path
import sqlite3
import sys
import tempfile

from pydantic import TypeAdapter

from .account import now
from . import checkin, pages, price_history, saved_tasks, shop_stock
from .connect import save
from .journal import Journal, utc_instant
from .private_files import write_private
from .collection import CollectionEntry, Note
from .goal_edits import SavedGoalStoryEntry
from .gathering import SavedSetup
from .ingredients import RecordedIngredient
from .market import latest_market, newer_market
from .planning import PlayPreferences
from .recipes import CraftingList
from .visits import Visit

MARKETS = ("shop", "crop_list", "seed_list")
PLAYER_FORMATS = tuple(f"petit-player-v{version}" for version in range(1, 21))
READING_FORMATS = ("petit-readings-v1", "petit-readings-v2", "petit-readings-v3", "petit-readings-v4")


def player_packet(directory: Path, *, readings_only: bool, role: tuple[str, str] | None = None) -> tuple[dict, dict]:
    """Build the portable packet and the non-personal counts for its transfer receipt."""
    database = directory / "companion.sqlite3"
    if role is not None:
        if not readings_only:
            raise ValueError("A full player backup cannot be narrowed to one planet.")
        if not database.is_file():
            raise ValueError("No saved planet journal at this location.")
        with Journal(database).open() as db:
            rows = db.execute("SELECT payload FROM observations WHERE uid=? AND server=? ORDER BY utc_instant(at)", role)
            observations = [json.loads(row[0]) for row in rows]
        if not observations:
            raise ValueError("No readings for this UID and server.")
        # The market and daily check-in carry no reliable role binding.
        return ({"format": "petit-readings-v1", "exported_at": now(), "observations": observations, "markets": {}},
                {"goals": 0, "crop_watches": 0, "observations": len(observations), "markets": 0})

    goals, observations, markets = [], [], {}
    watches = []
    ingredients = []
    collection = []
    visits = []
    memories = []
    task_boards = []
    preferences = {}
    web_status = None
    imported = {}
    history = []
    stock = []
    if database.is_file():
        with Journal(database).open() as db:
            db.execute("BEGIN")
            web_status = checkin.saved(db)
            if not readings_only:
                memories = pages.export_pages(db)
                task_boards = saved_tasks.export_rows(db)
                preferences = Journal.read_preferences(db)
                goals = sorted(Journal.read_goals(db), key=lambda goal: goal["id"])
                watches = [dict(row) for row in db.execute("SELECT crop, minimum_unit_bid FROM crop_watches ORDER BY crop_key")]
                for row in db.execute("SELECT * FROM dated_bag_counts ORDER BY uid,server,item_id"):
                    entry = dict(row)
                    if entry["source"] == "player_report":
                        del entry["source"]
                    ingredients.append(entry)
                collection = [dict(row) for row in db.execute("SELECT * FROM collection_entries ORDER BY uid,server,entry_id")]
                visits = [dict(row) for row in db.execute("""SELECT uid,server,name,visited_at,gift,note FROM neighbor_visits
                    ORDER BY uid,server,name_key,visited_at""")]
            observations = [json.loads(row[0]) for row in db.execute("SELECT payload FROM observations ORDER BY at,uid,server")]
            imported = {row["kind"]: json.loads(row["payload"]) for row in db.execute("SELECT kind,payload FROM market_imports")}
            history = price_history.saved(db)
            stock = shop_stock.saved(db)
    local = {kind: latest_market(directory, kind, None) for kind in MARKETS}
    for kind in MARKETS:
        record = newer_market(local[kind], imported.get(kind))
        if record:
            markets[kind] = record
    if not directory.is_dir() or not (database.is_file() or markets):
        raise ValueError("No journal or market observations were found at this location.")
    history = price_history.combine(history, imported.get("shop"), local["shop"])
    stock = shop_stock.combine(stock, imported.get("shop"), local["shop"])
    backup = {"format": "petit-readings-v1" if readings_only else "petit-player-v1", "exported_at": now(),
              "observations": observations, "markets": markets}
    if not readings_only:
        backup["goals"] = goals
        if watches:
            backup.update(format="petit-player-v2", crop_watches=watches)
        if ingredients:
            backup.update(format="petit-player-v3", crop_watches=watches, ingredient_counts=ingredients)
    if history and history != [price_history.reading(markets.get("shop"))]:
        backup.update(format="petit-readings-v2" if readings_only else "petit-player-v4", home_price_history=history)
        if not readings_only:
            backup.update(crop_watches=watches, ingredient_counts=ingredients)
    if collection:
        backup.update(format="petit-player-v5", crop_watches=watches, ingredient_counts=ingredients,
                      home_price_history=history, collection_entries=collection)
    if preferences:
        backup.update(format="petit-player-v6", crop_watches=watches, ingredient_counts=ingredients,
                      home_price_history=history, collection_entries=collection, play_preferences=preferences)
    if web_status:
        backup.update(format="petit-readings-v3" if readings_only else "petit-player-v7",
                      home_price_history=history, web_check_in=web_status)
        if not readings_only:
            backup.update(crop_watches=watches, ingredient_counts=ingredients, collection_entries=collection, play_preferences=preferences)
    if stock != shop_stock.combine([], markets.get("shop")):
        backup.update(format="petit-readings-v4" if readings_only else "petit-player-v8",
                      home_price_history=history, home_stock_history=stock)
        if not readings_only:
            backup.update(crop_watches=watches, ingredient_counts=ingredients, collection_entries=collection,
                          play_preferences=preferences)
    has_screenshots = any(row.get("source") == "screenshot" for row in ingredients)
    has_goal_notes = any("note" in goal for goal in goals)
    has_bookmarks = any("bookmark" in goal for goal in goals)
    has_crafts = any("crafts" in goal for goal in goals)
    has_pauses = any(goal.get("paused") for goal in goals)
    has_stories = any("story_entries" in goal for goal in goals)
    has_setups = any("setup" in goal for goal in goals)
    if (memories or visits or "prioritize_reward" in preferences or has_screenshots or has_goal_notes
            or has_bookmarks or has_crafts or has_pauses or has_stories or task_boards or has_setups):
        backup.update(format="petit-player-v10" if "prioritize_reward" in preferences else "petit-player-v9",
                      crop_watches=watches, ingredient_counts=ingredients,
                      collection_entries=collection, play_preferences=preferences, home_price_history=history,
                      home_stock_history=stock, neighbor_visits=visits)
        if has_screenshots:
            backup["format"] = "petit-player-v11"
        if has_goal_notes:
            backup["format"] = "petit-player-v12"
        if has_bookmarks:
            backup["format"] = "petit-player-v13"
        if has_crafts:
            backup["format"] = "petit-player-v14"
        if has_pauses:
            backup["format"] = "petit-player-v15"
        if memories:
            backup.update(format="petit-player-v16", journal_pages=memories)
        if has_stories:
            backup.update(format="petit-player-v17", journal_pages=memories)
        if task_boards:
            backup.update(format="petit-player-v18", journal_pages=memories, saved_task_boards=task_boards)
        if has_setups:
            backup.update(format="petit-player-v19", journal_pages=memories, saved_task_boards=task_boards)
        if any(page.get("extra_pictures") for page in memories):
            backup.update(format="petit-player-v20", journal_pages=memories, saved_task_boards=task_boards)
    result = {"goals": len(goals), "crop_watches": len(watches), "observations": len(observations), "markets": len(markets)}
    if ingredients:
        result["ingredient_counts"] = len(ingredients)
    if collection:
        result["collection_entries"] = len(collection)
    if preferences:
        result["play_preferences"] = len(preferences)
    if "home_price_history" in backup:
        result["home_price_readings"] = len(history)
    if web_status:
        result["web_check_in"] = 1
    if "home_stock_history" in backup:
        result["home_stock_readings"] = len(stock)
    if visits:
        result["neighbor_visits"] = len(visits)
    if memories:
        result["journal_pages"] = len(memories)
    if task_boards:
        result["saved_task_boards"] = len(task_boards)
    return backup, result


def export_player(directory: Path, destination: Path, *, readings_only: bool = False,
                  role: tuple[str, str] | None = None) -> dict:
    """Create the private file exclusively so a failed retry preserves an earlier export."""
    backup, result = player_packet(directory, readings_only=readings_only, role=role)
    content = json.dumps(backup, ensure_ascii=False, indent=2).encode("utf-8")
    write_private(destination, content)
    return result


def utc_stamp(record: dict) -> str:
    stamp = datetime.fromisoformat(record["observed_at"])
    if stamp.utcoffset() is None:
        raise ValueError("An observation needs a timezone.")
    return stamp.astimezone(UTC).isoformat()


def restore_price_history(db, packet: dict) -> int:
    if packet["format"] not in (*PLAYER_FORMATS[3:], *READING_FORMATS[1:]):
        return 0
    records = packet["home_price_history"]
    if not isinstance(records, list):
        raise ValueError("Invalid home price history.")
    return sum(price_history.remember(db, record, require_crops=True) for record in records)


def ingest_readings(source: Path, directory: Path) -> dict:
    """Add trusted same-player readings in one transaction. Local plans are outside this operation."""
    return ingest_packet(json.loads(source.read_text(encoding="utf-8")), directory)


def import_refresh_attempts(db, attempts: dict) -> None:
    """Keep the last attempt per upstream source, separate from this device's own attempts."""
    for source in ("planet_card", "market", "web_check_in"):
        row = attempts.get(source)
        if not isinstance(row, dict):
            continue
        status = row.get("status")
        if not isinstance(status, str) or not status.isascii() or not status.replace("_", "").isalpha():
            raise ValueError("Invalid collector result.")
        finished = utc_instant(row["finished_at"])
        success = utc_instant(row["last_success_at"]) if row.get("last_success_at") else None
        db.execute("""INSERT INTO imported_refresh VALUES(?,?,?,?)
            ON CONFLICT(source) DO UPDATE SET status=excluded.status, finished_at=excluded.finished_at,
            last_success_at=excluded.last_success_at WHERE excluded.finished_at > imported_refresh.finished_at""",
                   (source, status, finished, success))


def ingest_packet(packet: dict, directory: Path, *, from_pipe: bool = False) -> dict:
    """Merge a trusted same-player packet, preserving local plans and newer observations."""
    if not isinstance(packet, dict) or packet.get("format") not in (*PLAYER_FORMATS, *READING_FORMATS):
        raise ValueError("Unknown observation format.")
    snapshots, markets = packet["observations"], packet["markets"]
    if not isinstance(snapshots, list) or not isinstance(markets, dict):
        raise ValueError("Invalid observations.")
    added = updated = 0
    with Journal(directory / "companion.sqlite3").open() as db:
        db.execute("BEGIN IMMEDIATE")
        if from_pipe and isinstance(packet.get("collector_refresh"), dict):
            import_refresh_attempts(db, packet["collector_refresh"])
        history_added = restore_price_history(db, packet)
        stock_added = restore_stock_history(db, packet)
        web_updated = None
        if packet["format"] in ("petit-player-v7", "petit-readings-v3") or (
                packet["format"] in (*PLAYER_FORMATS[7:], "petit-readings-v4") and "web_check_in" in packet):
            web_updated = checkin.remember(db, packet["web_check_in"])
        for snap in snapshots:
            role = snap["role"]
            if not isinstance(snap["facts"], dict) or not all(isinstance(role.get(k), str) and role[k] for k in ("uid", "server")):
                raise ValueError("Invalid role observation.")
            at = utc_stamp(snap)
            snap["observed_at"] = at
            key = (role["uid"], role["server"], at)
            old = db.execute("SELECT payload FROM observations WHERE uid=? AND server=? AND at=?", key).fetchone()
            if old:
                previous = json.loads(old[0])
                previous_facts = previous["facts"]
                if any(previous_facts[k] != snap["facts"][k] for k in previous_facts.keys() & snap["facts"].keys()):
                    raise ValueError("Conflicting facts for the same observation.")
                if snap["facts"].keys() <= previous_facts.keys():
                    continue
                snap["facts"] = {**previous_facts, **snap["facts"]}
                if {"profile", "omnidex"}.issubset(snap["facts"]):
                    snap["status"] = "ok"
            db.execute("INSERT OR REPLACE INTO observations VALUES (?, ?, ?, ?)", (*key, json.dumps(snap)))
            added += 1
        for kind, record in markets.items():
            if kind not in MARKETS or record.get("kind") != kind or record.get("source") != "Starmigo" or not isinstance(record.get("facts"), dict):
                raise ValueError("Invalid market observation.")
            at = utc_stamp(record)
            record["observed_at"] = at
            if kind == "shop":
                previous = db.execute("SELECT payload FROM market_imports WHERE kind='shop'").fetchone()
                if previous:
                    old_shop = json.loads(previous[0])
                    history_added += price_history.remember(db, old_shop)
                    stock_added += shop_stock.remember(db, shop_stock.from_shop(old_shop))
                history_added += price_history.remember(db, record)
                stock_added += shop_stock.remember(db, shop_stock.from_shop(record))
            updated += db.execute("""INSERT INTO market_imports VALUES (?, ?, ?) ON CONFLICT(kind) DO UPDATE SET
                at=excluded.at, payload=excluded.payload WHERE excluded.at > market_imports.at""",
                (kind, at, json.dumps(record))).rowcount
    result = {"observations_added_or_extended": added, "market_imports_updated": updated}
    if history_added or "home_price_history" in packet:
        result["historical_readings_added"] = history_added
    if web_updated is not None:
        result["web_check_in_updated"] = web_updated
    if stock_added or "home_stock_history" in packet:
        result["stock_readings_added"] = stock_added
    return result


def restore_stock_history(db, packet: dict) -> int:
    if packet["format"] not in (*PLAYER_FORMATS[7:], "petit-readings-v4"):
        return 0
    records = packet["home_stock_history"]
    if not isinstance(records, list):
        raise ValueError("Invalid shop stock history.")
    return shop_stock.remember(db, records)


def restore_player(source: Path, directory: Path) -> dict:
    if directory.exists():
        raise ValueError("Choose a fresh destination directory. Existing player data must be preserved.")
    backup = json.loads(source.read_text(encoding="utf-8"))
    if not isinstance(backup, dict) or backup.get("format") not in PLAYER_FORMATS:
        raise ValueError("Unknown player export format.")
    version = PLAYER_FORMATS.index(backup["format"]) + 1
    goals, observations, markets = (backup[k] for k in ("goals", "observations", "markets"))
    watches = backup["crop_watches"] if version >= 2 else []
    ingredients = backup["ingredient_counts"] if version >= 3 else []
    collection = backup["collection_entries"] if version >= 5 else []
    visits = backup["neighbor_visits"] if version >= 9 else []
    memories = backup["journal_pages"] if version >= 16 else []
    task_boards = backup["saved_task_boards"] if version >= 18 else []
    if not isinstance(memories, list):
        raise ValueError("Invalid journal pages.")
    if version < 20 and any(isinstance(page, dict) and page.get("extra_pictures") for page in memories):
        raise ValueError("Ordered journal pictures require a v20 backup.")
    preferences = PlayPreferences.model_validate(backup["play_preferences"]).model_dump(exclude_none=True) if version >= 6 else {}
    if not all(isinstance(rows, list) for rows in (goals, observations, watches, ingredients, collection, visits)) or not isinstance(markets, dict):
        raise ValueError("Incomplete player export.")
    with tempfile.TemporaryDirectory(dir=directory.parent) as temp:
        stage = Path(temp) / "player"
        stage.mkdir(mode=0o700)
        book = Journal(stage / "companion.sqlite3")
        with book.open() as db:
            pages.restore_pages(db, memories)
            saved_tasks.restore_rows(db, task_boards)
            history_count = restore_price_history(db, backup)
            stock_count = restore_stock_history(db, backup)
            db.executemany("INSERT INTO neighbor_visits VALUES (?,?,?,?,?,?,?)", [Visit.model_validate(v).values() for v in visits])
            if version == 7 or (version >= 8 and "web_check_in" in backup):
                checkin.remember(db, backup["web_check_in"])
            db.executemany("INSERT INTO play_preferences VALUES (?,?)",
                           [(name, json.dumps(value)) for name, value in preferences.items()])
            for record in collection:
                entry = CollectionEntry.model_validate(record)
                db.execute("INSERT INTO collection_entries VALUES (?,?,?,?,?,?,?,?)", entry.values())
            for record in ingredients:
                row = RecordedIngredient.model_validate(record)
                db.execute("INSERT INTO ingredient_counts VALUES (?,?,?,?,?)", (row.uid, row.server, row.item_id,
                    row.quantity, row.observed_at.astimezone(UTC).isoformat(timespec="microseconds")))
                if row.source == "screenshot":
                    db.execute("INSERT INTO screenshot_stacks VALUES (?,?,?)", (row.uid, row.server, row.item_id))
            for watch in watches:
                crop, minimum = watch["crop"], watch["minimum_unit_bid"]
                if not isinstance(crop, str) or not crop.strip() or type(minimum) is not int or minimum <= 0:
                    raise ValueError("Invalid crop watch.")
                db.execute("INSERT INTO crop_watches VALUES (?, ?, ?)", (crop.strip().casefold(), crop.strip(), minimum))
            for goal in goals:
                db.execute("INSERT INTO goals VALUES (?, ?, ?, ?, ?)",
                           tuple(goal[k] for k in ("id", "title", "priority", "minutes", "done")))
                if "paused" in goal:
                    if version < 15 or goal["paused"] is not True or goal["done"]:
                        raise ValueError("Only unfinished goals can be put away in a v15 backup.")
                    db.execute("INSERT INTO goal_pauses VALUES (?)", (goal["id"],))
                if version >= 12 and "note" in goal:
                    note = TypeAdapter(Note).validate_python(goal["note"])
                    if note:
                        db.execute("INSERT INTO goal_notes VALUES (?,?)", (goal["id"], note))
                if version >= 13 and ("bookmark" in goal or "bookmarked_at" in goal):
                    text = TypeAdapter(Note).validate_python(goal.get("bookmark"))
                    stamp = goal.get("bookmarked_at")
                    if not text or not isinstance(stamp, str):
                        raise ValueError("A goal bookmark needs text and a date.")
                    db.execute("INSERT INTO goal_bookmarks VALUES (?,?,?)", (goal["id"], text, utc_instant(stamp)))
                if version >= 14 and "crafts" in goal:
                    crafts = TypeAdapter(CraftingList).validate_python(goal["crafts"])
                    db.execute("INSERT INTO goal_crafts VALUES (?,?)", (goal["id"], json.dumps(crafts)))
                if "setup" in goal:
                    if version < 19:
                        raise ValueError("Saved setups require a v19 backup.")
                    Journal._write_setup(db, goal["id"], SavedSetup.model_validate(goal["setup"]))
                if "story_entries" in goal:
                    if version < 17:
                        raise ValueError("Goal stories require a v17 backup.")
                    entries = TypeAdapter(list[SavedGoalStoryEntry]).validate_python(goal["story_entries"])
                    for entry in entries:
                        entry["saved_at"] = utc_instant(entry["saved_at"])
                    if entries:
                        db.execute("INSERT INTO goal_stories VALUES (?,?)", (goal["id"], json.dumps(entries)))
            for snap in observations:
                role = snap["role"]
                if not isinstance(snap["facts"], dict):
                    raise ValueError("Invalid snapshot.")
                # Check that the restored journal can order the capture while retaining its original timestamp.
                utc_stamp(snap)
                db.execute("INSERT INTO observations VALUES (?, ?, ?, ?)",
                           (role["uid"], role["server"], snap["observed_at"], json.dumps(snap)))
        for kind, record in markets.items():
            if kind not in MARKETS or record.get("source") != "Starmigo" or record.get("kind") != kind:
                raise ValueError("Invalid market observation.")
            if kind == "shop":
                with book.open() as db:
                    price_history.remember(db, record)
                    shop_stock.remember(db, shop_stock.from_shop(record))
            save(stage / (kind + ".json"), record)
        if directory.exists():
            raise ValueError("Restore destination was created by another process.")
        stage.rename(directory)
    result = {"goals": len(goals), "crop_watches": len(watches), "observations": len(observations), "markets": len(markets)}
    if ingredients:
        result["ingredient_counts"] = len(ingredients)
    if "home_price_history" in backup:
        result["home_price_readings"] = history_count
    if version == 7 or (version >= 8 and "web_check_in" in backup):
        result["web_check_in"] = 1
    if "home_stock_history" in backup:
        result["home_stock_readings"] = stock_count
    if visits:
        result["neighbor_visits"] = len(visits)
    if memories:
        result["journal_pages"] = len(memories)
    if task_boards:
        result["saved_task_boards"] = len(task_boards)
    if collection:
        result["collection_entries"] = len(collection)
    if preferences:
        result["play_preferences"] = len(preferences)
    return result


def main(argv: list[str] | None = None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("export", "restore", "export-readings", "ingest-readings"))
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--uid", help="Export progress readings only for this planet UID and --server")
    parser.add_argument("--server", help="The exact region/server recorded alongside --uid")
    transport = parser.add_mutually_exclusive_group(required=True)
    transport.add_argument("--file", type=Path, help="Private JSON file to create or read")
    transport.add_argument("--stdout", action="store_true", help="Pipe an export-readings packet to a trusted receiver")
    transport.add_argument("--stdin", action="store_true", help="Ingest a readings packet supplied through a pipe")
    args = parser.parse_args(argv)
    role = None
    if args.uid is not None or args.server is not None:
        role = ((args.uid or "").strip(), (args.server or "").strip())
        if args.operation != "export-readings" or not all(role):
            parser.error("Use --uid UID and --server SERVER together with export-readings.")
    if args.stdout and (args.operation != "export-readings" or sys.stdout.isatty()):
        parser.error("--stdout requires export-readings and a redirected output for the private packet.")
    if args.stdin and (args.operation != "ingest-readings" or sys.stdin.isatty()):
        parser.error("--stdin requires ingest-readings and a redirected input containing the private packet.")
    try:
        if args.stdout:
            packet, _ = player_packet(args.state_dir, readings_only=True, role=role)
            if not role:
                packet["collector_refresh"] = Journal(args.state_dir / "companion.sqlite3").refresh_status()
            # ASCII JSON escapes preserve non-English names even in a text-mode shell pipeline.
            json.dump(packet, sys.stdout, ensure_ascii=True, separators=(",", ":"))
            sys.stdout.flush()
            return
        if args.stdin:
            result = ingest_packet(json.load(sys.stdin.buffer), args.state_dir, from_pipe=True)
        elif args.operation in {"export", "export-readings"}:
            result = export_player(args.state_dir, args.file, readings_only=args.operation == "export-readings", role=role)
        elif args.operation == "ingest-readings":
            result = ingest_readings(args.file, args.state_dir)
        else:
            result = restore_player(args.file, args.state_dir)
    except (OSError, ValueError, KeyError, TypeError, sqlite3.Error) as error:
        hint = " Check that this journal has readings for the selected UID and server." if role else ""
        parser.exit(1, f"Could not {args.operation} player data ({type(error).__name__}). Check the file format, permissions, and fresh destination.{hint}\n")
    print(json.dumps(result))
