"""Synthetic Python/Swift portable-player round trip used by native qualification."""

import argparse
import json
from pathlib import Path

from petit_mcp.transfer import export_player, restore_player


ROLE = {"uid": "123", "server": "fixture"}
STAMP = "2026-01-02T03:04:05.123456+00:00"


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
                               "source": "screenshot"}],
        "collection_entries": [{**ROLE, "entry_id": "recipe.20", "name": "Tart", "category": "dishes",
                                "state": "discovered", "note": "Remember the oven", "observed_at": STAMP}],
        "neighbor_visits": [{**ROLE, "name": "Sample Friend", "visited_at": STAMP, "gift": None, "note": ""},
                            {**ROLE, "name": "Other Friend", "visited_at": STAMP, "gift": "Pear", "note": "A gift"}],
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
    export_player(directory / "python-state", directory / "python.json")


def verify(directory: Path) -> None:
    restore_player(directory / "native.json", directory / "native-restored")
    export_player(directory / "native-restored", directory / "roundtrip.json")
    restored = json.loads((directory / "roundtrip.json").read_text(encoding="utf-8"))
    source = json.loads((directory / "python.json").read_text(encoding="utf-8"))
    prior = json.loads((directory / "prior.json").read_text(encoding="utf-8"))
    assert json.loads((directory / "native.json").read_text(encoding="utf-8"))["format"] == "petit-player-v20"
    assert restored["format"] == source["format"] == "petit-player-v21"
    assert source["museum_donations"] and not restored["museum_donations"]
    for field in ("recipe_book_entries", "collection_entries", "neighbor_visits"):
        expected = [row for row in source[field] if row["uid"] == ROLE["uid"] and not row.get("gift")]
        assert restored[field] == expected, (field, restored[field], expected)
    expected_counts = prior["ingredient_counts"] + source["ingredient_counts"]
    assert restored["ingredient_counts"] == expected_counts, restored["ingredient_counts"]
    assert not restored["goals"]
    print("Python restored and re-exported the native selected-planet records without changing their shared fields.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("prepare", "verify"))
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    (prepare if args.operation == "prepare" else verify)(args.directory)
