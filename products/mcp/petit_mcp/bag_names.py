"""Name a player's stacks from whole public tables on this host, and match transcribed stack labels."""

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


class SaidStack(BaseModel):
    """An assistant that hears "my wheat" and must send an amount invents one, which hides the saved stack."""

    name: Name
    quantity: ItemCount | None = Field(default=None, description="Only an amount the player gave. Leave it out for “my wheat”: "
                                                                 "the saved count is used. 0 means they said none is left.")


SaidCounts = Annotated[list[SaidStack], Field(max_length=500, description="Items the player named in this chat, with the amounts they gave.")]


async def resolve(readings: Readings, language: str) -> dict:
    """Fetch only a public language index. Match names and check alias conflicts locally."""
    reference = await catalogue.match_names([reading.name for reading in readings], language, inventory_only=True, close=5)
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


async def labelled(records: list[dict], language: str) -> tuple[list[dict], dict | None]:
    """Name a planet's stacks from the whole public index, so a player hears names and the bag stays on this host.

    When the index is down, plans continue with IDs and the second value says so."""
    from . import sample  # The practice journal imports the planners, so read its flag lazily.
    unnamed = {row["item_id"] for row in records if not row.get("name")}
    if not unnamed or sample.sample_active.get():
        return records, None
    reference = await catalogue.match_names([], language, selected_ids=unnamed)
    if reference["status"] != "ok":
        return records, {"status": reference["status"], "source": catalogue.SOURCE,
                         "coverage": "The public name list could not be read. Stacks without a name keep their catalogue ID."}
    names = reference["selected"]
    return [{**row, "name": names[row["item_id"]]["name"]} if row["item_id"] in unnamed & names.keys() else row
            for row in records], None


async def label_counts(observation: dict, language: str) -> dict:
    """Add public display names to a bag reading. IDs stay if the lookup fails."""
    if not (counts := observation.get("counts")):
        return observation
    counts, names = await labelled(counts, language)
    return {**observation, "counts": counts, **({"bag_names": names} if names else {})}
