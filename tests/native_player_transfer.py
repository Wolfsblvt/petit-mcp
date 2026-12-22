"""Synthetic Python/Swift portable-player round trip used by native qualification."""

import argparse
from datetime import datetime
import json
from pathlib import Path
from uuid import UUID

from petit_mcp import pages
from petit_mcp.ingredients import PlanetRole
from petit_mcp.transfer import export_player, restore_player
from petit_mcp.journal import Journal
from petit_mcp.visits import GiftReports


ROLE = {"uid": "123", "server": "fixture"}
STAMP = "2026-01-02T03:04:05.123456+00:00"
SHARED_ID = UUID("00000000-0000-4000-8000-000000000022")
KEPT_ID = UUID("00000000-0000-4000-8000-000000000023")
PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="


def prepare(directory: Path) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    prior = {"format": "petit-player-v3", "exported_at": STAMP, "observations": [], "markets": {},
             "goals": [], "crop_watches": [], "ingredient_counts": [
                 {**ROLE, "item_id": "forage.10", "quantity": 0, "observed_at": STAMP}]}
    (directory / "prior.json").write_text(json.dumps(prior), encoding="utf-8")
    restore_player(directory / "prior.json", directory / "prior-restored")

    packet = {**prior, "format": "petit-player-v20", "goals": [
        {"id": "fixture-goal", "title": "Unscoped desktop goal", "priority": 3, "minutes": 15, "done": False}],
        "ingredient_counts": [{**ROLE, "item_id": "forage.11", "quantity": 7, "observed_at": STAMP,
                               "source": "screenshot"},
                              {**ROLE, "item_id": "material.99", "quantity": 2, "observed_at": STAMP}],
        "collection_entries": [{**ROLE, "entry_id": "recipe.20", "name": "Tart", "category": "dishes",
                                "state": "discovered", "note": "Remember the oven", "observed_at": STAMP}],
        "neighbor_visits": [{**ROLE, "name": "Sample Friend", "visited_at": STAMP, "gift": None, "note": ""},
                            {**ROLE, "name": "Other Friend", "visited_at": STAMP, "gift": "Pear", "note": "A gift"},
                            {**ROLE, "name": "Gift Friend", "visited_at": "2026-01-02T04:04:05Z", "gift": "material.99", "note": "A later gift"},
                            {**ROLE, "uid": "124", "name": "Foreign Friend", "visited_at": "2026-01-03T04:04:05Z", "gift": "forage.11", "note": ""}],
        "play_preferences": {}, "home_price_history": [], "home_stock_history": [], "journal_pages": [],
        "saved_task_boards": [], "recipe_book_entries": [
            {**ROLE, "recipe_id": "recipe.20", "name": "Tart", "mark": "locked", "observed_at": STAMP},
            {**ROLE, "recipe_id": "recipe.21", "name": "Loaf", "mark": "learned",
             "observed_at": "2099-01-01T00:00:00Z"},
            {**ROLE, "uid": "124", "recipe_id": "recipe.22", "name": "Another planet", "mark": "learned",
             "observed_at": STAMP}]}
    (directory / "seed.json").write_text(json.dumps(packet), encoding="utf-8")
    restore_player(directory / "seed.json", directory / "v20-restored")
    current = {**packet, "format": "petit-player-v21", "museum_donations": [
        {**ROLE, "creature_id": "critter.1", "name": "Sample moth", "mark": "donated",
         "source": "player_report", "observed_at": STAMP}]}
    (directory / "seed-v21.json").write_text(json.dumps(current), encoding="utf-8")
    restore_player(directory / "seed-v21.json", directory / "python-state")
    export_player(directory / "python-state", directory / "python-v21.json")
    source_book = Journal(directory / "python-state" / "companion.sqlite3")
    for planet in (None, PlanetRole(**ROLE), PlanetRole(uid="124", server="fixture")):
        saved = pages.save(source_book, planet, SHARED_ID, "Taken back", "Removed synthetic words", "", None, PNG)
        assert pages.undo_save(source_book, planet, SHARED_ID, UUID(saved["undo_id"]),
                               datetime.fromisoformat(saved["recorded_at"]))["status"] == "removed"
    pages.save(source_book, PlanetRole(**ROLE), KEPT_ID, "Kept garden", "Archive only", "", None, PNG)
    export_player(directory / "python-state", directory / "python.json")


def verify(directory: Path) -> None:
    restore_player(directory / "native.json", directory / "native-restored")
    export_player(directory / "native-restored", directory / "roundtrip.json")
    restored = json.loads((directory / "roundtrip.json").read_text(encoding="utf-8"))
    source = json.loads((directory / "python.json").read_text(encoding="utf-8"))
    prior = json.loads((directory / "prior.json").read_text(encoding="utf-8"))
    assert json.loads((directory / "native.json").read_text(encoding="utf-8"))["format"] == "petit-player-v21"
    assert restored["format"] == "petit-player-v21" and source["format"] == "petit-player-v22"
    assert source["journal_taken_back"] == [{"scope": scope, "id": str(SHARED_ID)}
        for scope in ("fixture/123", "fixture/124", "personal")]
    assert len(source["journal_pages"]) == 1 and source["journal_pages"][0]["id"] == str(KEPT_ID)
    assert not restored["journal_pages"] and "journal_taken_back" not in restored
    assert "Removed synthetic words" not in json.dumps(source)
    restore_player(directory / "python.json", directory / "v22-restored")
    preserved = Journal(directory / "v22-restored" / "companion.sqlite3")
    for planet in (None, PlanetRole(**ROLE), PlanetRole(uid="124", server="fixture")):
        replay = pages.save(preserved, planet, SHARED_ID, "Taken back", "Removed synthetic words", "", None, PNG)
        assert replay["status"] == "taken_back"
    assert pages.open_picture(preserved, PlanetRole(**ROLE), KEPT_ID).to_image_content().data == PNG
    assert source["museum_donations"] and source["museum_donations"] == restored["museum_donations"]
    for field in ("recipe_book_entries", "collection_entries", "neighbor_visits"):
        expected = [row for row in source[field] if row["uid"] == ROLE["uid"] and not row.get("gift")]
        actual = restored[field]
        if field in ("recipe_book_entries", "collection_entries"):
            actual = [row for row in actual if row["name"] not in ("Sample Garden Loaf", "Sample Wheat Crackers", "Unknown Native Dish")]
        assert actual == expected, (field, actual, expected)
    expected_counts = prior["ingredient_counts"] + [row for row in source["ingredient_counts"] if row["item_id"] != "material.99"]
    assert restored["ingredient_counts"] == expected_counts, restored["ingredient_counts"]
    source_book = Journal(directory / "python-state" / "companion.sqlite3")
    reports = GiftReports(source_book.gift_times(**ROLE))
    assert reports.after_count("material.99", None, STAMP)
    assert not reports.after_count("forage.11", None, STAMP)
    evidence = Journal(directory / "native-restored" / "companion.sqlite3").recipe_planning_evidence(**ROLE)
    assert evidence["recipe.900001"]["state"] == "conflicting", evidence
    assert evidence["recipe.900002"]["state"] == "discovered", evidence
    unresolved = next(row for row in restored["collection_entries"] if row["name"] == "Unknown Native Dish")
    assert unresolved["entry_id"].startswith("local.native.") and unresolved["entry_id"] not in evidence
    assert not restored["goals"]
    print("Python restored and re-exported the native selected-planet records without changing their shared fields.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("prepare", "verify"))
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    (prepare if args.operation == "prepare" else verify)(args.directory)
