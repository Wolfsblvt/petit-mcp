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


async def label_counts(observation: dict, language: str) -> dict:
    """Add public display names to dated counts so a returning player hears names, not IDs. IDs stay if lookup fails."""
    counts = observation.get("counts") or []
    if not counts:
        return observation
    reference = await catalogue.match_names([], language, selected_ids={row["item_id"] for row in counts})
    names = reference.get("selected", {})
    labelled = [{**row, "name": names[row["item_id"]]["name"]} if row["item_id"] in names else row for row in counts]
    return {**observation, "counts": labelled}
