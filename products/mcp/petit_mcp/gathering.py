"""Compare a gathering list with the player's last bag count and published item locations."""

from typing import Annotated

from pydantic import Field

from . import catalogue

Target = Annotated[int, Field(gt=0, le=2**63 - 1, strict=True)]
Targets = Annotated[dict[str, Target], Field(min_length=1, max_length=50)]


async def plan(targets: dict[str, int], records: list[dict], language: str) -> dict:
    """Group outstanding targets by listed location while keeping unchecked stacks uncertain."""
    if any(not catalogue.PUBLIC_ITEM.fullmatch(key) for key in targets):
        raise ValueError("Choose public catalogue item IDs for the gathering list.")
    counts = {row["item_id"]: row for row in records}
    items = {}
    outstanding = []
    for key, target in targets.items():
        count = counts.get(key)
        missing = max(0, target - count["quantity"]) if count else None
        items[key] = {"item_id": key, "target": target, "recorded": count["quantity"] if count else None,
                      "observed_at": count["observed_at"] if count else None, "needed": missing}
        if count and count.get("source") == "screenshot":
            items[key]["count_source"] = count["source"]
        if missing != 0:
            outstanding.append(key)
    if not outstanding:
        return {"status": "covered_by_recorded_counts", "items": list(items.values()), "places": []}

    reference = await catalogue.fetch("/entities", ids=",".join(sorted(outstanding)), langs=language)
    raw = reference.pop("data", None)
    if not isinstance(raw, list):
        if reference["status"] == "ok":
            reference["status"] = "source_schema_changed"
        raw = []
    entries = {row["id"]: row for row in raw if isinstance(row, dict) and row.get("id") in outstanding}
    places = {}
    for key in outstanding:
        item = items[key]
        entry = entries.get(key, {})
        item["name"] = catalogue.localized(entry.get("name"), language)
        item["catalogue_details"] = [
            {"label": catalogue.localized(row.get("label"), language), "value": catalogue.localized(row.get("value"), language)}
            for row in entry.get("extra") or [] if isinstance(row, dict)]
        item["location_ids"] = []
        for location in entry.get("locations") or []:
            if not isinstance(location, dict) or not isinstance(location.get("id"), str):
                continue
            location_id = location["id"]
            if location_id in item["location_ids"]:
                continue
            item["location_ids"].append(location_id)
            place = places.setdefault(location_id, {"ref": location, "needed_items": [], "check_bag_first": []})
            place["check_bag_first" if item["needed"] is None else "needed_items"].append(key)
    names = await catalogue.describe_items([place["ref"] for place in places.values()], language)
    stops = [{**names[key], "needed_items": place["needed_items"], "check_bag_first": place["check_bag_first"]}
             for key, place in places.items()]
    stops.sort(key=lambda stop: (-len(stop["needed_items"]), -len(stop["check_bag_first"]), stop["id"]))
    return {"status": "planned" if reference["status"] == "ok" else "locations_unavailable",
            "items": list(items.values()), "places": stops, "catalogue": reference,
            "coverage": "Locations are published possibilities. A missing location is unknown. Check uncounted stacks "
                        "before travelling, and confirm planet access and availability in game."}
