"""Match a player's transcribed stack labels against the public catalogue on this host."""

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
    reference = await catalogue.fetch("/search-index", lang=language)
    if reference["status"] != "ok":
        return reference
    rows = reference.pop("data")
    if not isinstance(rows, list) or not rows:
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}

    matches = {catalogue.name_key(reading.name): {} for reading in readings}
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str):
            return {"status": "source_schema_changed", "source": catalogue.SOURCE}
        item_id = row["id"]
        if not catalogue.PUBLIC_ITEM.fullmatch(item_id):
            continue
        if not isinstance(row.get("name"), str) or not row["name"].strip():
            return {"status": "source_schema_changed", "source": catalogue.SOURCE}
        for label in (row["name"], row.get("alt")):
            if isinstance(label, str) and (key := catalogue.name_key(label)) in matches:
                matches[key][item_id] = {field: row[field] for field in ("id", "name", "kind", "slug", "catalogNo")
                                         if field in row}

    by_item = defaultdict(list)
    unresolved = []
    for reading in readings:
        options = matches[catalogue.name_key(reading.name)]
        if len(options) == 1:
            by_item[next(iter(options))].append(reading)
        else:
            unresolved.append({"name": reading.name, "reason": "ambiguous" if options else "no_exact_match",
                               "candidates": list(options.values())})

    counts = {}
    for item_id, group in by_item.items():
        if all(reading.quantity == group[0].quantity for reading in group):
            counts[item_id] = group[0].quantity
        else:
            unresolved.append({"item_id": item_id, "reason": "conflicting_quantities",
                               "readings": [reading.model_dump() for reading in group]})
    return {**reference, "counts": counts, "unresolved": unresolved}
