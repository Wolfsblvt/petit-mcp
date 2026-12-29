"""Export one local player's data and restore it into a fresh private directory."""

import argparse
from contextlib import closing
from datetime import UTC, datetime
import json
from pathlib import Path
import sqlite3
import sys
import tempfile

from pydantic import TypeAdapter

from .account import now
from . import (checkin, cooking_progress, crop_breeding, museum, neighbor_reports, omnidex_rewards, pages, price_history, recipe_book, saved_tasks,
               shop_stock, starting, wallet)
from .connect import save
from .journal import Journal, utc_instant
from .private_files import write_private
from .collection import CollectionEntry, Note
from .decorating import DecoratingLook
from .goal_edits import GoalPage, SavedGoalStoryEntry
from .gathering import SavedSetup
from .ingredients import PlanetRole, RecordedIngredient
from .market import latest_market, newer_market
from .planning import PlayPreferences
from .recipes import CraftingList
from .visits import DayGift, Visit

MARKETS = ("shop", "crop_list", "seed_list")
PLAYER_FORMATS = tuple(f"petit-player-v{version}" for version in range(1, 35))
READING_FORMATS = ("petit-readings-v1", "petit-readings-v2", "petit-readings-v3", "petit-readings-v4")


def neighbor_report_format(reports: list[dict]) -> str:
    if any(row["report"]["type"] == "bond" for row in reports):
        return "petit-player-v33"
    return "petit-player-v26" if any(row["report"]["type"] == "snowfall" for row in reports) else "petit-player-v25"


def portable_neighbor_reports(backup: dict) -> list[neighbor_reports.Entry]:
    entries = TypeAdapter(list[neighbor_reports.Entry]).validate_python(backup["neighbor_reports"])
    if backup["format"] == "petit-player-v25" and any(entry.report.type == "snowfall" for entry in entries):
        raise ValueError("Snowfall reports require a version 26 player backup.")
    if backup["format"] not in PLAYER_FORMATS[32:] and any(entry.report.type == "bond" for entry in entries):
        raise ValueError("Bond reports require a version 33 player backup.")
    return entries


def neighbor_report_packet(reports: list[dict]) -> dict:
    """Export only the selected planet's Neighbor reports in the normal player format."""
    empty = ("goals", "observations", "crop_watches", "ingredient_counts", "collection_entries", "home_price_history",
             "home_stock_history", "neighbor_visits", "journal_pages", "saved_task_boards", "recipe_book_entries",
             "museum_donations", "journal_taken_back", "cooking_reports", "neighbor_gift_days")
    packet = {"format": neighbor_report_format(reports), "exported_at": now(), "markets": {}, "play_preferences": {},
              **{name: [] for name in empty}, "neighbor_reports": reports}
    if packet["format"] == "petit-player-v33":
        packet.update(crop_field_reports=[], told_planets=[], omnidex_counts=[])
    return packet


def crop_field_packet(reports: list[dict]) -> dict:
    """Export a planet's confirmed field reports using the portable player envelope."""
    return {**neighbor_report_packet([]), "format": "petit-player-v27", "crop_field_reports": reports}


def dough_packet(current: list[dict], history: list[dict]) -> dict:
    """Make the hosted wallet movable with the same file the phone and private server already open."""
    return {**neighbor_report_packet([]), "format": "petit-player-v34",
            "ingredient_counts": [row for row in current if row["item_id"] == wallet.DOUGH],
            "dough_history": history, "crop_field_reports": [], "told_planets": [], "omnidex_counts": []}


def portable_crop_fields(backup: dict) -> list[crop_breeding.Entry]:
    reports = TypeAdapter(list[crop_breeding.Entry]).validate_python(backup["crop_field_reports"])
    crop_breeding.validate_entries(reports)
    return reports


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
    dough_history = []
    collection = []
    omnidex_counts = []
    book_entries = []
    cooking_reports = []
    donations = []
    visits = []
    gift_days = []
    interactions = []
    crop_fields = []
    told_planets = []
    memories = []
    taken_back = []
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
                taken_back = pages.export_taken_back(db)
                task_boards = saved_tasks.export_rows(db)
                book_entries = recipe_book.rows_for_transfer(db.execute("SELECT * FROM recipe_book_entries ORDER BY uid,server,recipe_id"))
                cooking_reports = [json.loads(row[0]) for row in db.execute("SELECT payload FROM cooking_reports ORDER BY uid,server,report_id")]
                donations = museum.rows_for_transfer(db.execute("SELECT * FROM museum_donations ORDER BY uid,server,creature_id"))
                preferences = Journal.read_preferences(db)
                omnidex_counts = [dict(row) for row in db.execute("SELECT * FROM omnidex_counts ORDER BY uid,server,track")]
                # Restoring adds them one by one, so the file keeps the order they were added in, not today's ranking.
                added = {row["id"]: row["rowid"] for row in db.execute("SELECT rowid AS rowid, id FROM goals")}
                goals = sorted(Journal.read_goals(db), key=lambda goal: added[goal["id"]])
                finished = dict(db.execute("SELECT id, finished_at FROM goal_finished"))
                for goal in goals:
                    if goal["done"] and goal["id"] in finished:
                        goal["finished_at"] = finished[goal["id"]]
                watches = [dict(row) for row in db.execute("SELECT crop, minimum_unit_bid FROM crop_watches ORDER BY crop_key")]
                for row in db.execute("SELECT * FROM dated_bag_counts ORDER BY uid,server,item_id"):
                    entry = dict(row)
                    if entry["source"] == "player_report":
                        del entry["source"]
                    ingredients.append(entry)
                dough_history = [dict(row) for row in db.execute("""SELECT uid,server,'currency.200002' AS item_id,
                    quantity,observed_at,source FROM dough_history ORDER BY uid,server,observed_at""")]
                collection = [dict(row) for row in db.execute("SELECT * FROM collection_entries ORDER BY uid,server,entry_id")]
                visits = [dict(row) for row in db.execute("""SELECT uid,server,name,visited_at,gift,note FROM neighbor_visits
                    ORDER BY uid,server,name_key,visited_at""")]
                gift_days = [dict(row) for row in db.execute("""SELECT uid,server,name,gifted_on,time_zone,gift,source,note
                    FROM neighbor_gift_days ORDER BY uid,server,name_key,gifted_on,time_zone""")]
                interactions = [json.loads(row[0]) for row in db.execute("SELECT payload FROM neighbor_reports ORDER BY uid,server,kind,report_id")]
                crop_fields = [json.loads(row[0]) for row in db.execute("SELECT payload FROM crop_field_reports ORDER BY uid,server,report_id")]
                told_planets = [dict(row) for row in db.execute("SELECT uid,server,name,told_at,galaxy FROM told_planets ORDER BY uid,server")]
            observations = [json.loads(row[0]) for row in db.execute("SELECT payload FROM observations ORDER BY at,uid,server")]
            imported = {row["kind"]: json.loads(row["payload"]) for row in db.execute("SELECT kind,payload FROM market_imports")}
            history = price_history.saved(db)
            stock = shop_stock.saved(db)
    local = {kind: latest_market(directory, kind, None) for kind in MARKETS}
    for kind in MARKETS:
        record = newer_market(local[kind], imported.get(kind))
        if record:
            markets[kind] = record
    for row in told_planets:
        if row["galaxy"] is None:
            del row["galaxy"]
    if not directory.is_dir() or not (database.is_file() or markets):
        raise ValueError("No journal or market observations were found at this location.")
    history = price_history.combine(history, imported.get("shop"), local["shop"])
    stock = shop_stock.combine(stock, imported.get("shop"), local["shop"])
    backup = {"format": "petit-readings-v1" if readings_only else "petit-player-v1", "exported_at": now(),
              "observations": observations, "markets": markets}
    if not readings_only:
        backup.update(format="petit-player-v21", goals=goals, crop_watches=watches,
                      ingredient_counts=ingredients, collection_entries=collection, play_preferences=preferences,
                      home_price_history=history, home_stock_history=stock, neighbor_visits=visits,
                      journal_pages=memories, saved_task_boards=task_boards, recipe_book_entries=book_entries,
                      museum_donations=donations)
        if taken_back:
            backup.update(format="petit-player-v22", journal_taken_back=taken_back)
        if cooking_reports:
            backup.update(format="petit-player-v23", journal_taken_back=taken_back, cooking_reports=cooking_reports)
        if gift_days:
            backup.update(format="petit-player-v24", journal_taken_back=taken_back, cooking_reports=cooking_reports,
                          neighbor_gift_days=gift_days)
        if interactions:
            backup.update(format=neighbor_report_format(interactions), journal_taken_back=taken_back, cooking_reports=cooking_reports,
                          neighbor_gift_days=gift_days, neighbor_reports=interactions)
        if crop_fields:
            backup.update(format="petit-player-v27", journal_taken_back=taken_back, cooking_reports=cooking_reports,
                          neighbor_gift_days=gift_days, neighbor_reports=interactions, crop_field_reports=crop_fields)
        if told_planets:
            backup.update(format="petit-player-v28", journal_taken_back=taken_back, cooking_reports=cooking_reports,
                          neighbor_gift_days=gift_days, neighbor_reports=interactions, crop_field_reports=crop_fields,
                          told_planets=told_planets)
        if any("look" in goal or "finished_at" in goal for goal in goals):
            backup.update(format="petit-player-v29", journal_taken_back=taken_back, cooking_reports=cooking_reports,
                          neighbor_gift_days=gift_days, neighbor_reports=interactions, crop_field_reports=crop_fields,
                          told_planets=told_planets)
        linked = any("journal_page" in goal or "supporting_journal_pages" in goal for goal in goals)
        undated = any(page["correction"] is not None and page["corrected_at"] is None for page in memories)
        if linked or undated or any(page.get("extra_pictures") for page in memories):
            backup.update(format="petit-player-v31" if linked or undated else "petit-player-v30",
                          journal_taken_back=taken_back, cooking_reports=cooking_reports,
                          neighbor_gift_days=gift_days, neighbor_reports=interactions, crop_field_reports=crop_fields,
                          told_planets=told_planets)
        if omnidex_counts:
            backup.update(format="petit-player-v32", journal_taken_back=taken_back, cooking_reports=cooking_reports,
                          neighbor_gift_days=gift_days, neighbor_reports=interactions, crop_field_reports=crop_fields,
                          told_planets=told_planets, omnidex_counts=omnidex_counts)
        if neighbor_report_format(interactions) == "petit-player-v33":
            backup.update(format="petit-player-v33", crop_field_reports=crop_fields,
                          told_planets=told_planets, omnidex_counts=omnidex_counts)
        if dough_history:
            backup.update(format="petit-player-v34", dough_history=dough_history, journal_taken_back=taken_back,
                          cooking_reports=cooking_reports, neighbor_gift_days=gift_days, neighbor_reports=interactions,
                          crop_field_reports=crop_fields, told_planets=told_planets, omnidex_counts=omnidex_counts)
    else:
        if history and history != [price_history.reading(markets.get("shop"))]:
            backup.update(format="petit-readings-v2", home_price_history=history)
        if web_status:
            backup.update(format="petit-readings-v3", home_price_history=history)
        if stock != shop_stock.combine([], markets.get("shop")):
            backup.update(format="petit-readings-v4", home_price_history=history, home_stock_history=stock)
    if web_status:
        backup["web_check_in"] = web_status
    result = {"goals": len(goals), "crop_watches": len(watches), "observations": len(observations), "markets": len(markets)}
    if omnidex_counts:
        result["omnidex_counts"] = len(omnidex_counts)
    if ingredients:
        result["ingredient_counts"] = len(ingredients)
    if dough_history:
        result["dough_history"] = len(dough_history)
    if collection:
        result["collection_entries"] = len(collection)
    if preferences:
        result["play_preferences"] = len(preferences)
    if "home_price_history" in backup and (history or readings_only):
        result["home_price_readings"] = len(history)
    if web_status:
        result["web_check_in"] = 1
    if "home_stock_history" in backup and (stock or readings_only):
        result["home_stock_readings"] = len(stock)
    if visits:
        result["neighbor_visits"] = len(visits)
    if gift_days:
        result["neighbor_gift_days"] = len(gift_days)
    if interactions:
        result["neighbor_reports"] = len(interactions)
    if crop_fields:
        result["crop_field_reports"] = len(crop_fields)
    if told_planets:
        result["told_planets"] = len(told_planets)
    if memories:
        result["journal_pages"] = len(memories)
    if task_boards:
        result["saved_task_boards"] = len(task_boards)
    if book_entries:
        result["recipe_book_entries"] = len(book_entries)
    if cooking_reports:
        result["cooking_reports"] = len(cooking_reports)
    if donations:
        result["museum_donations"] = len(donations)
    return backup, result


def backup_journal(directory: Path, destination: Path) -> dict:
    """Keep the complete SQLite journal except undo. Rebuild before writing to omit freed bytes too."""
    source = directory / "companion.sqlite3"
    if not source.is_file():
        raise ValueError("No saved journal at this location.")
    with closing(sqlite3.connect(":memory:")) as copy:
        with Journal(source).open() as db:
            db.backup(copy)
        copy.execute("PRAGMA foreign_keys=ON")
        with copy:
            copy.execute("DELETE FROM deleted_goals")
            copy.execute("DELETE FROM deleted_collection_entries")
        copy.execute("VACUUM")
        write_private(destination, copy.serialize())
    return {"status": "backed_up"}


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
    if version < 34 and "dough_history" in backup:
        raise ValueError("Earlier Dough counts require a version 34 player backup.")
    dough_history = TypeAdapter(list[RecordedIngredient]).validate_python(backup["dough_history"]) if version >= 34 else []
    if version < 32 and "omnidex_counts" in backup:
        raise ValueError("Omnidex reports require a version 32 player backup.")
    if version < 25 and "neighbor_reports" in backup:
        raise ValueError("Neighbor reports require a version 25 player backup.")
    if version < 27 and "crop_field_reports" in backup:
        raise ValueError("Crown bed reports require a version 27 player backup.")
    if version < 28 and "told_planets" in backup:
        raise ValueError("Planets named by the player require a version 28 player backup.")
    goals, observations, markets = (backup[k] for k in ("goals", "observations", "markets"))
    watches = backup["crop_watches"] if version >= 2 else []
    ingredients = backup["ingredient_counts"] if version >= 3 else []
    collection = backup["collection_entries"] if version >= 5 else []
    visits = backup["neighbor_visits"] if version >= 9 else []
    counts = TypeAdapter(list[omnidex_rewards.CountReport]).validate_python(backup["omnidex_counts"]) if version >= 32 else []
    gift_days = backup["neighbor_gift_days"] if version >= 24 else []
    if not isinstance(gift_days, list):
        raise ValueError("Invalid date-only gift reports.")
    interactions = portable_neighbor_reports(backup) if version >= 25 else []
    crop_fields = portable_crop_fields(backup) if version >= 27 else []
    told_planets = TypeAdapter(list[starting.SavedPlanetName]).validate_python(backup["told_planets"]) if version >= 28 else []
    memories = backup["journal_pages"] if version >= 16 else []
    taken_back = backup["journal_taken_back"] if version >= 22 else []
    task_boards = backup["saved_task_boards"] if version >= 18 else []
    book_entries = backup["recipe_book_entries"] if version >= 20 else []
    cooking_reports = backup["cooking_reports"] if version >= 23 else []
    if not isinstance(cooking_reports, list):
        raise ValueError("Invalid cooking reports.")
    donations = backup["museum_donations"] if version >= 21 else []
    if not isinstance(donations, list):
        raise ValueError("Invalid museum donation entries.")
    if not isinstance(book_entries, list):
        raise ValueError("Invalid recipe-book entries.")
    if not isinstance(memories, list):
        raise ValueError("Invalid journal pages.")
    if not isinstance(taken_back, list):
        raise ValueError("Invalid journal take-back decisions.")
    if version < 30 and any(isinstance(page, dict) and page.get("extra_pictures") for page in memories):
        raise ValueError("Ordered journal pictures require a version 30 player backup.")
    preferences = PlayPreferences.model_validate(backup["play_preferences"]).model_dump(exclude_none=True) if version >= 6 else {}
    if not all(isinstance(rows, list) for rows in (goals, observations, watches, ingredients, collection, visits)) or not isinstance(markets, dict):
        raise ValueError("Incomplete player export.")
    with tempfile.TemporaryDirectory(dir=directory.parent) as temp:
        stage = Path(temp) / "player"
        stage.mkdir(mode=0o700)
        book = Journal(stage / "companion.sqlite3")
        with book.open() as db:
            pages.restore_pages(db, memories, allow_undated_corrections=version >= 31)
            pages.restore_taken_back(db, taken_back)
            saved_tasks.restore_rows(db, task_boards)
            db.executemany("INSERT INTO recipe_book_entries VALUES (?,?,?,?,?,?)",
                           [recipe_book.RecipeBookEntry.model_validate(row).values() for row in book_entries])
            db.executemany("INSERT INTO cooking_reports VALUES (?,?,?,?)",
                           [cooking_progress.CookingReport.model_validate(row).values() for row in cooking_reports])
            db.executemany("INSERT INTO museum_donations VALUES (?,?,?,?,?,?,?)",
                           [museum.MuseumDonation.model_validate(row).values() for row in donations])
            history_count = restore_price_history(db, backup)
            stock_count = restore_stock_history(db, backup)
            db.executemany("INSERT INTO omnidex_counts VALUES (?,?,?,?,?,?)", [report.values() for report in counts])
            db.executemany("INSERT INTO neighbor_visits VALUES (?,?,?,?,?,?,?)", [Visit.model_validate(v).values() for v in visits])
            db.executemany("INSERT INTO neighbor_gift_days VALUES (?,?,?,?,?,?,?,?,?)",
                           [DayGift.model_validate(report).values() for report in gift_days])
            db.executemany("INSERT INTO neighbor_reports VALUES (?,?,?,?,?)", [report.values() for report in interactions])
            db.executemany("INSERT INTO crop_field_reports VALUES (?,?,?,?)", [report.values() for report in crop_fields])
            db.executemany("INSERT INTO told_planets (uid,server,name,told_at,galaxy) VALUES (?,?,?,?,?)", [planet.values() for planet in told_planets])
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
            for row in dough_history:
                stamp = row.observed_at.astimezone(UTC).isoformat(timespec="microseconds")
                latest = db.execute("SELECT observed_at FROM ingredient_counts WHERE uid=? AND server=? AND item_id=?",
                                    (row.uid, row.server, wallet.DOUGH)).fetchone()
                if row.item_id != wallet.DOUGH or not latest or stamp >= latest["observed_at"]:
                    raise ValueError("Each earlier Dough count must precede the latest count for its planet.")
                db.execute("INSERT INTO dough_history VALUES (?,?,?,?,?)",
                           (row.uid, row.server, stamp, row.quantity, row.source))
            for watch in watches:
                crop, minimum = watch["crop"], watch["minimum_unit_bid"]
                if not isinstance(crop, str) or not crop.strip() or type(minimum) is not int or minimum <= 0:
                    raise ValueError("Invalid crop watch.")
                db.execute("INSERT INTO crop_watches VALUES (?, ?, ?)", (crop.strip().casefold(), crop.strip(), minimum))
            for goal in goals:
                db.execute("INSERT INTO goals VALUES (?, ?, ?, ?, ?)",
                           tuple(goal[k] for k in ("id", "title", "priority", "minutes", "done")))
                if "journal_page" in goal or "supporting_journal_pages" in goal:
                    if version < 31:
                        raise ValueError("Goal page links require a version 31 player backup.")
                    original = GoalPage.model_validate(goal["journal_page"]) if "journal_page" in goal else None
                    supporting = TypeAdapter(list[GoalPage]).validate_python(goal.get("supporting_journal_pages", []))
                    keys = [page.key for page in supporting]
                    if len(set(keys)) != len(keys) or (original and original.key in keys):
                        raise ValueError("A page can appear only once in a goal's story.")
                    if original:
                        Journal.write_goal_page(db, goal["id"], original, original=True)
                    for page in supporting:
                        Journal.write_goal_page(db, goal["id"], page, original=False)
                if "finished_at" in goal:
                    stamp = goal["finished_at"]
                    if version < 29 or type(goal["done"]) not in (bool, int) or goal["done"] != 1 or not isinstance(stamp, str):
                        raise ValueError("A finish date requires a completed goal in a v29 backup.")
                    utc_instant(stamp)
                    db.execute("INSERT INTO goal_finished VALUES (?,?)", (goal["id"], stamp))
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
                if "look" in goal:
                    if version < 29:
                        raise ValueError("Decorating looks require a v29 backup.")
                    Journal._write_look(db, goal["id"], DecoratingLook.model_validate(goal["look"]))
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
    if dough_history:
        result["dough_history"] = len(dough_history)
    if "home_price_history" in backup and (version < 20 or history_count):
        result["home_price_readings"] = history_count
    if version == 7 or (version >= 8 and "web_check_in" in backup):
        result["web_check_in"] = 1
    if "home_stock_history" in backup and (version < 20 or stock_count):
        result["home_stock_readings"] = stock_count
    if visits:
        result["neighbor_visits"] = len(visits)
    if gift_days:
        result["neighbor_gift_days"] = len(gift_days)
    if interactions:
        result["neighbor_reports"] = len(interactions)
    if crop_fields:
        result["crop_field_reports"] = len(crop_fields)
    if told_planets:
        result["told_planets"] = len(told_planets)
    if memories:
        result["journal_pages"] = len(memories)
    if task_boards:
        result["saved_task_boards"] = len(task_boards)
    if book_entries:
        result["recipe_book_entries"] = len(book_entries)
    if cooking_reports:
        result["cooking_reports"] = len(cooking_reports)
    if donations:
        result["museum_donations"] = len(donations)
    if collection:
        result["collection_entries"] = len(collection)
    if counts:
        result["omnidex_counts"] = len(counts)
    if preferences:
        result["play_preferences"] = len(preferences)
    return result


def import_neighbor_reports(source: Path, directory: Path, role: tuple[str, str]) -> dict:
    """Merge the selected planet's reports into an existing journal without replacing a saved report."""
    planet = PlanetRole(uid=role[0], server=role[1])
    backup = json.loads(source.read_text(encoding="utf-8"))
    if not isinstance(backup, dict) or backup.get("format") not in PLAYER_FORMATS[24:]:
        raise ValueError("Choose a version 25 or newer player backup with Neighbor reports.")
    entries = portable_neighbor_reports(backup)
    selected = [entry for entry in entries if (entry.uid, entry.server) == (planet.uid, planet.server)]
    if len({entry.key() for entry in selected}) != len(selected):
        raise ValueError("The backup contains repeated Neighbor report IDs for this planet.")
    added, present = 0, 0
    conflicts = []
    with Journal(directory / "companion.sqlite3").open() as db:
        db.execute("BEGIN IMMEDIATE")
        for entry in selected:
            *key, payload = entry.values()
            saved = db.execute("SELECT payload FROM neighbor_reports WHERE uid=? AND server=? AND kind=? AND report_id=?",
                               key).fetchone()
            if saved is None:
                db.execute("INSERT INTO neighbor_reports VALUES (?,?,?,?,?)", (*key, payload))
                added += 1
            elif saved[0] == payload:
                present += 1
            else:
                conflicts.append({"type": entry.report.type, "report_id": str(entry.report_id)})
    return {"added": added, "already_present": present, "conflicts": conflicts, "other_planet_reports": len(entries) - len(selected)}


def import_crop_field_reports(source: Path, directory: Path, role: tuple[str, str]) -> dict:
    """Copy the selected planet's field reports without replacing any conflicting saved evidence."""
    planet = PlanetRole(uid=role[0], server=role[1])
    backup = json.loads(source.read_text(encoding="utf-8"))
    if not isinstance(backup, dict) or backup.get("format") not in PLAYER_FORMATS[26:]:
        raise ValueError("Choose a version 27 or newer player backup with Crown bed reports.")
    reports = portable_crop_fields(backup)
    selected = [entry for entry in reports if (entry.uid, entry.server) == (planet.uid, planet.server)]
    results = Journal(directory / "companion.sqlite3").save_crop_fields(selected)
    return {"added": sum(row["status"] == "recorded" for row in results),
            "already_present": sum(row["status"] == "already_present" for row in results),
            "conflicts": [row["report_id"] for row in results if row["status"] == "report_changed"],
            "other_planet_reports": len(reports) - len(selected)}


def main(argv: list[str] | None = None):
    parser = argparse.ArgumentParser(description=__doc__)
    imports = {"import-neighbor-reports": import_neighbor_reports, "import-crop-field-reports": import_crop_field_reports}
    parser.add_argument("operation", choices=("export", "restore", "backup-journal", "export-readings", "ingest-readings", *imports))
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--uid", help="Select a planet to export readings or import reports")
    parser.add_argument("--server", help="The exact region/server recorded alongside --uid")
    transport = parser.add_mutually_exclusive_group(required=True)
    transport.add_argument("--file", type=Path, help="Private file to create or read")
    transport.add_argument("--stdout", action="store_true", help="Pipe an export-readings packet to a trusted receiver")
    transport.add_argument("--stdin", action="store_true", help="Ingest a readings packet supplied through a pipe")
    args = parser.parse_args(argv)
    role = None
    if args.uid is not None or args.server is not None:
        role = ((args.uid or "").strip(), (args.server or "").strip())
        if args.operation not in {"export-readings", *imports} or not all(role):
            parser.error("Use --uid UID and --server SERVER together with export-readings or a report import.")
    if args.operation in imports and role is None:
        parser.error("Choose a planet with --uid UID and --server SERVER before importing reports.")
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
        elif args.operation == "backup-journal":
            result = backup_journal(args.state_dir, args.file)
        elif args.operation in {"export", "export-readings"}:
            result = export_player(args.state_dir, args.file, readings_only=args.operation == "export-readings", role=role)
        elif args.operation == "ingest-readings":
            result = ingest_readings(args.file, args.state_dir)
        elif args.operation in imports:
            result = imports[args.operation](args.file, args.state_dir, role)
        else:
            result = restore_player(args.file, args.state_dir)
    except (OSError, ValueError, KeyError, TypeError, sqlite3.Error) as error:
        if args.operation in imports:
            parser.exit(1, f"Could not import reports ({type(error).__name__}). Check the backup format, planet, and local journal.\n")
        hint = " Check that this journal has readings for the selected UID and server." if role else ""
        parser.exit(1, f"Could not {args.operation} player data ({type(error).__name__}). Check the file format, permissions, and fresh destination.{hint}\n")
    print(json.dumps(result))
