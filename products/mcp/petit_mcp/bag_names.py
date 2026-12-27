"""Name a player's stacks from whole public tables on this host, and match transcribed stack labels."""

import asyncio
from collections import defaultdict
from typing import Annotated

from pydantic import BaseModel, Field

from . import catalogue
from .collection import Name
from .ingredients import ItemCount


class StackReading(BaseModel):
    """One clearly identified label and its absolute count."""

    name: Name
    quantity: ItemCount


Readings = Annotated[list[StackReading], Field(min_length=1, max_length=500)]


async def resolve(readings: Readings, language: str) -> dict:
    """Fetch only a public language index. Match names and check alias conflicts locally."""
    reference = await catalogue.match_names([reading.name for reading in readings], language, inventory_only=True)
    if reference["status"] != "ok":
        return reference
    matched = reference.pop("matched")
    by_item = defaultdict(list)
    for reading in readings:
        if reading.name in matched:
            by_item[matched[reading.name]["id"]].append(reading)

    counts = {}
    for item_id, group in by_item.items():
        if all(reading.quantity == group[0].quantity for reading in group):
            counts[item_id] = group[0].quantity
        else:
            reference["unresolved"].append({"item_id": item_id, "reason": "conflicting_quantities",
                                            "readings": [reading.model_dump() for reading in group]})
    return {**reference, "counts": counts}


# Whole public tables that hold cookable stacks. The same four are read for every
# player, so the request never reveals which items a bag contains.
INGREDIENT_TABLES = ("crop", "forage", "item", "critter")
INGREDIENT_TABLE_PATHS = tuple(f"/{kind}" for kind in INGREDIENT_TABLES)


async def ingredient_reference(language: str) -> dict:
    """Name every public ingredient and list the recipe classes it counts as, such as Fruit."""
    langs = language if language == "eng" else f"{language},eng"
    replies = await asyncio.gather(*(catalogue.fetch(f"/{kind}", langs=langs) for kind in INGREDIENT_TABLES))
    items, failed = {}, []
    for kind, reply in zip(INGREDIENT_TABLES, replies):
        rows = reply.get("data")
        if reply.get("status") != "ok" or not isinstance(rows, list):
            failed.append({"table": kind, "status": reply.get("status") if reply.get("status") != "ok" else "source_schema_changed"})
            continue
        for row in rows:
            if not isinstance(row, dict) or not isinstance(row.get("id"), str):
                continue
            name = catalogue.localized(row.get("name"), language)
            classes = [entry["key"] for entry in row.get("countsAs") or [] if isinstance(entry, dict) and isinstance(entry.get("key"), str)]
            # Creatures carry one class key instead of a countsAs list.
            if isinstance(row.get("classKey"), str):
                classes.append(row["classKey"])
            items[row["id"]] = {"name": name if isinstance(name, str) and name.strip() else None,
                                "counts_as": list(dict.fromkeys(classes))}
    status = "ok" if not failed else "partial" if items else failed[0]["status"]
    return {"status": status, "source": catalogue.SOURCE, "items": items, **({"unavailable_tables": failed} if failed else {})}


def label_records(records: list[dict], reference: dict) -> list[dict]:
    """Add public names and ingredient classes to dated counts. An unknown stack keeps only its ID."""
    items = reference.get("items", {})
    labelled = []
    for row in records:
        public = items.get(row["item_id"])
        if public is None:
            labelled.append(row)
            continue
        labelled.append({**row, **({"name": public["name"]} if public["name"] and not row.get("name") else {}),
                         **({"counts_as": public["counts_as"]} if public["counts_as"] else {})})
    return labelled


async def labelled(records: list[dict], language: str) -> tuple[list[dict], dict | None]:
    """Name a planet's stacks locally. When the tables are down, plans continue with IDs and say so."""
    from . import sample  # The practice journal imports the planners, so read its flag lazily.
    if not records or sample.sample_active.get():
        return records, None
    reference = await ingredient_reference(language)
    names = None
    if reference["status"] != "ok":
        names = {"status": reference["status"], "source": catalogue.SOURCE,
                 **({"unavailable_tables": reference["unavailable_tables"]} if "unavailable_tables" in reference else {}),
                 "coverage": "Some public ingredient tables could not be read. Stacks without a name keep their catalogue ID, "
                             "and they only match recipe slots that list them directly."}
    return label_records(records, reference), names
