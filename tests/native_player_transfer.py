"""Synthetic Python/Swift portable-player round trip used by native qualification."""

import argparse
from datetime import date, datetime
import json
from pathlib import Path
from uuid import UUID

from petit_mcp import crop_breeding, pages
from petit_mcp.cooking_progress import CookingReport
from petit_mcp.decorating import DecoratingLook
from petit_mcp.goal_edits import GoalPage
from petit_mcp.ingredients import PlanetRole
from petit_mcp.transfer import export_player, restore_player
from petit_mcp.journal import Journal
from petit_mcp.neighbor_reports import Chat, Entry, Request, Snowfall
from petit_mcp.visits import DayGift


ROLE = {"uid": "123", "server": "fixture"}
STAMP = "2026-01-02T03:04:05.123456+00:00"
GIFT_DAY = "2026-03-08"
GIFT_COUNT = "2026-03-08T06:00:00+00:00"
GIFT_ITEM = "forage.77"
SHARED_ID = UUID("00000000-0000-4000-8000-000000000022")
KEPT_ID = UUID("00000000-0000-4000-8000-000000000023")
CHAT_ID = UUID("00000000-0000-4000-8000-000000000025")
REQUEST_ID = UUID("00000000-0000-4000-8000-000000000026")
SNOWFALL_ID = UUID("00000000-0000-4000-8000-000000000027")
UNDATED_SNOWFALL_ID = UUID("00000000-0000-4000-8000-000000000028")
SNOWFALL_TIME = "2026-12-11T09:00:00.123456789+08:00"
CROWN_ID = UUID("00000000-0000-4000-8000-000000000029")
UNDATED_CROWN_ID = UUID("00000000-0000-4000-8000-000000000030")
CROWN_TIME = "2026-03-08T06:00:05.123456789-04:00"
PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
GREEN_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQz0gEAAGSAOmbvPJvAAAAAElFTkSuQmCC"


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
    source_book.record_day_gift(DayGift(**ROLE, name="Cove", gift=GIFT_ITEM, gifted_on=date.fromisoformat(GIFT_DAY),
                                        time_zone="America/New_York", source="screenshot", note="From gift history"))
    source_book.record_day_gift(DayGift(**{**ROLE, "uid": "124"}, name="Other Cove", gift=GIFT_ITEM,
                                        gifted_on=date.fromisoformat(GIFT_DAY), time_zone="America/New_York"))
    source_book.record_ingredient(**ROLE, item_id=GIFT_ITEM, quantity=3, observed_at=datetime.fromisoformat(GIFT_COUNT))
    source_book.record_cooking_report(CookingReport(**ROLE, report_id="portable-cooking-fixture",
                                                     chef_level=6, observed_at=datetime.fromisoformat(GIFT_COUNT)))
    export_player(directory / "python-state", directory / "python-v24.json")
    source_book.record_neighbor_report(Entry(**ROLE, report_id=CHAT_ID,
        report=Chat(type="chat", name="Cove", chatted_on=GIFT_DAY, time_zone="America/New_York", source="screenshot")))
    source_book.record_neighbor_report(Entry(**ROLE, report_id=REQUEST_ID,
        report=Request(type="request", neighbor="Cove", title="Orchard Pier", objective="Bring one brass bell",
                       kind="bond_memo", status="open", source="player_report", observed_at=STAMP)))
    source_book.record_neighbor_report(Entry(**{**ROLE, "uid": "124"}, report_id=CHAT_ID,
        report=Chat(type="chat", name="Other Cove", chatted_at=STAMP, source="player_report")))
    export_player(directory / "python-state", directory / "python-v25.json")
    snow = Snowfall(type="snowfall", neighbor="Heyu", source="screenshot", observed_at=SNOWFALL_TIME,
                    completed_stage=0, remaining_for_next_stage=4, available_archiboos=3, has_travel_pass=False,
                    starsea_encounters=2, bond_level=2)
    source_book.record_neighbor_report(Entry(**ROLE, report_id=SNOWFALL_ID, report=snow))
    undated = Snowfall(type="snowfall", neighbor="Rebella", source="player_report", bond_level=0)
    source_book.record_neighbor_report(Entry(**ROLE, report_id=UNDATED_SNOWFALL_ID, report=undated))
    source_book.record_neighbor_report(Entry(**{**ROLE, "uid": "124"}, report_id=SNOWFALL_ID, report=undated))
    export_player(directory / "python-state", directory / "python-v26.json")
    bed = crop_breeding.SavedReport.model_validate(
        {"report_id": CROWN_ID, "name": "Lower orchard", "crop": "Wheat", "target_grade": "dreamcrown",
         "field": {"source": "screenshot", "observed_at": CROWN_TIME, "seeds_on_hand": 0,
                   "dug_up_plants": {"strange": 1}, "harvested_produce": {"plump": 2},
                   "tiles": [{"row": -1, "column": 0, "state": "empty"},
                             {"row": -1, "column": 1, "state": "unknown"}]}})
    unknown_bed = crop_breeding.SavedReport.model_validate(
        {"report_id": UNDATED_CROWN_ID, "name": "River path", "crop": "Rice", "target_grade": "radiant_crown",
         "field": {"source": "player_report", "tiles": [{"row": 0, "column": 0, "state": "empty"}]}})
    source_book.save_crop_fields([bed.for_planet(PlanetRole(**ROLE)), unknown_bed.for_planet(PlanetRole(**ROLE)),
                                  bed.for_planet(PlanetRole(uid="124", server="fixture"))])
    export_player(directory / "python-state", directory / "python-v27.json")
    look = DecoratingLook(feel="quiet after rain", place="garden", set="River lights",
                          pieces=["furniture.1", "furniture.2"], have=["furniture.1"],
                          budget={"amount": 200, "currency": "Dough"}, reference_read_at=STAMP)
    source_book.save_goal("river-seat", "Move the seat", 4, 20, True, look=look, note="Leave room for the lamp")
    source_book.save_goal("orchard", "Plant the orchard", 3, None, True)
    source_book.save_goal("porch", "Light the porch", 2, None, False, look=DecoratingLook(pieces=["furniture.3"]))
    with source_book.open() as db:
        db.execute("UPDATE goal_finished SET finished_at=? WHERE id='river-seat'", (STAMP,))
    export_player(directory / "python-state", directory / "python-v29.json")
    planet = PlanetRole(**ROLE)
    original = GoalPage(scope=pages.scope(planet), entry_id=KEPT_ID)
    later = GoalPage(scope=original.scope, entry_id=UUID("00000000-0000-4000-8000-000000000031"))
    pages.save(source_book, planet, later.entry_id, "Grüne Bank 🌳", "Try the path / under the trees",
               "After rain", datetime.fromisoformat(STAMP), None, pictures_base64=[PNG, GREEN_PNG])
    pages.correct(source_book, planet, later.entry_id, "By the pond")
    source_book.save_goal("pond", "Find a seat", 3, None, False, journal_page=original)
    source_book.edit_goal("pond", {"add_journal_page": later})
    pages.save(source_book, planet, UUID("00000000-0000-4000-8000-000000000032"),
               "A private page", "My own words", "", None, None, recall=False)
    export_player(directory / "python-state", directory / "python-v31.json")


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
        expected = [row for row in source[field] if row["uid"] == ROLE["uid"]]
        actual = restored[field]
        if field in ("recipe_book_entries", "collection_entries"):
            actual = [row for row in actual if row["name"] not in ("Sample Garden Loaf", "Sample Wheat Crackers", "Unknown Native Dish")]
        assert actual == expected, (field, actual, expected)
    expected_counts = prior["ingredient_counts"] + [row for row in source["ingredient_counts"] if row["item_id"] != "material.99"]
    assert restored["ingredient_counts"] == expected_counts, restored["ingredient_counts"]
    source_book = Journal(directory / "python-state" / "companion.sqlite3")
    reports = source_book.gift_reports(**ROLE)
    assert reports.after_count("material.99", None, STAMP)
    assert not reports.after_count("forage.11", None, STAMP)
    evidence = Journal(directory / "native-restored" / "companion.sqlite3").recipe_planning_evidence(**ROLE)
    assert evidence["recipe.900001"]["state"] == "conflicting", evidence
    assert evidence["recipe.900002"]["state"] == "discovered", evidence
    unresolved = next(row for row in restored["collection_entries"] if row["name"] == "Unknown Native Dish")
    assert unresolved["entry_id"].startswith("local.native.") and unresolved["entry_id"] not in evidence
    assert not restored["goals"]
    print("Python restored and re-exported the native selected-planet records without changing their shared fields.")

    verify_gift_days(directory)
    verify_neighbor_reports(directory)
    verify_snowfall_reports(directory)
    verify_crop_fields(directory)
    verify_goals(directory)
    verify_goal_pages(directory)


def verify_goal_pages(directory: Path) -> None:
    source = json.loads((directory / "python-v31.json").read_text(encoding="utf-8"))
    native = directory / "native-v31.json"
    restore_player(native, directory / "native-v31-restored")
    export_player(directory / "native-v31-restored", directory / "roundtrip-v31.json")
    restored = json.loads((directory / "roundtrip-v31.json").read_text(encoding="utf-8"))
    assert restored["format"] == "petit-player-v31"
    goal = next(row for row in source["goals"] if row["id"] == "pond")
    assert next(row for row in restored["goals"] if row["id"] == "pond") == goal
    expected = {page["id"]: page for page in source["journal_pages"] if page["recall"]}
    returned = {page["id"]: page for page in restored["journal_pages"]}
    assert returned.keys() == expected.keys(), (returned.keys(), expected.keys())
    for page_id, page in expected.items():
        recorded, came_back = (datetime.fromisoformat(row.pop("recorded_at")) for row in (page, returned[page_id]))
        assert abs((recorded - came_back).total_seconds()) < 0.001, (recorded, came_back)
        assert returned[page_id] == page
    print("Python reopened the original and supporting page, correction and ordered pictures after the native transfer.")


def verify_gift_days(directory: Path) -> None:
    """Restore the native date-only export through the same command path as an ordinary player."""
    source = json.loads((directory / "python-v24.json").read_text(encoding="utf-8"))
    native = json.loads((directory / "native-v24.json").read_text(encoding="utf-8"))
    assert source["format"] == native["format"] == "petit-player-v24"
    assert [row["report_id"] for row in source["cooking_reports"]] == ["portable-cooking-fixture"]
    assert native["cooking_reports"] == source["cooking_reports"]
    assert native["journal_taken_back"] == native["journal_pages"] == []
    restore_player(directory / "native-v24.json", directory / "native-v24-restored")
    export_player(directory / "native-v24-restored", directory / "roundtrip-v24.json")
    restored = json.loads((directory / "roundtrip-v24.json").read_text(encoding="utf-8"))
    assert restored["format"] == "petit-player-v24"
    for field in ("neighbor_gift_days", "neighbor_visits", "cooking_reports"):
        expected = [row for row in source[field] if (row["uid"], row["server"]) == (ROLE["uid"], ROLE["server"])]
        assert restored[field] == expected, (field, restored[field], expected)
    assert all(row["item_id"] != GIFT_ITEM for row in restored["ingredient_counts"])
    journal = Journal(directory / "native-v24-restored" / "companion.sqlite3")
    report = journal.gift_reports(**ROLE).after_count(GIFT_ITEM, None, GIFT_COUNT)
    assert report == {"gifted_on": GIFT_DAY, "time_zone": "America/New_York", "precision": "day", "order_uncertain": True}
    print("Python restored the native date-only gift with the original date, timezone and provenance.")


def verify_neighbor_reports(directory: Path) -> None:
    source = json.loads((directory / "python-v25.json").read_text(encoding="utf-8"))
    native = json.loads((directory / "native-v25.json").read_text(encoding="utf-8"))
    assert source["format"] == native["format"] == "petit-player-v25"
    restore_player(directory / "native-v25.json", directory / "native-v25-restored")
    export_player(directory / "native-v25-restored", directory / "roundtrip-v25.json")
    restored = json.loads((directory / "roundtrip-v25.json").read_text(encoding="utf-8"))
    expected = [row for row in source["neighbor_reports"] if (row["uid"], row["server"]) == (ROLE["uid"], ROLE["server"])]
    assert restored["neighbor_reports"] == native["neighbor_reports"] == expected
    assert not restored["goals"]
    print("Python restored and re-exported the selected planet’s chat and request evidence from the native v25 packet.")


def verify_snowfall_reports(directory: Path) -> None:
    source = json.loads((directory / "python-v26.json").read_text(encoding="utf-8"))
    native = json.loads((directory / "native-v26.json").read_text(encoding="utf-8"))
    assert source["format"] == native["format"] == "petit-player-v26"
    restore_player(directory / "native-v26.json", directory / "native-v26-restored")
    export_player(directory / "native-v26-restored", directory / "roundtrip-v26.json")
    restored = json.loads((directory / "roundtrip-v26.json").read_text(encoding="utf-8"))
    expected = [row for row in source["neighbor_reports"] if (row["uid"], row["server"]) == (ROLE["uid"], ROLE["server"])]
    assert restored["neighbor_reports"] == native["neighbor_reports"] == expected
    print("Python restored and re-exported the selected planet’s dated and undated Snowfall reports from native v26.")


def verify_goals(directory: Path) -> None:
    source = json.loads((directory / "python-v29.json").read_text(encoding="utf-8"))
    native = json.loads((directory / "native-v29.json").read_text(encoding="utf-8"))
    assert source["format"] == native["format"] == "petit-player-v29"
    restore_player(directory / "native-v29.json", directory / "native-v29-restored")
    export_player(directory / "native-v29-restored", directory / "roundtrip-v29.json")
    restored = json.loads((directory / "roundtrip-v29.json").read_text(encoding="utf-8"))
    expected = [goal for goal in source["goals"] if "look" in goal or "finished_at" in goal]
    assert restored["goals"] == native["goals"] == expected
    print("Python restored the same goals, decorating looks and finish dates after the native v29 transfer.")


def verify_crop_fields(directory: Path) -> None:
    source = json.loads((directory / "python-v27.json").read_text(encoding="utf-8"))
    native = json.loads((directory / "native-v27.json").read_text(encoding="utf-8"))
    assert source["format"] == native["format"] == "petit-player-v27"
    restore_player(directory / "native-v27.json", directory / "native-v27-restored")
    export_player(directory / "native-v27-restored", directory / "roundtrip-v27.json")
    restored = json.loads((directory / "roundtrip-v27.json").read_text(encoding="utf-8"))
    expected = [row for row in source["crop_field_reports"] if (row["uid"], row["server"]) == (ROLE["uid"], ROLE["server"])]
    assert restored["crop_field_reports"] == native["crop_field_reports"] == expected
    print("Python restored and re-exported the selected planet’s two Crown bed reports from native v27.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("prepare", "verify"))
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    (prepare if args.operation == "prepare" else verify)(args.directory)
