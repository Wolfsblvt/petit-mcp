"""Compare a player's wanted creatures with the catalogue's listed spawn conditions."""

import re
from typing import Annotated, Literal

from pydantic import Field

from . import catalogue

Season = Literal["spring", "summer", "autumn", "winter"]
Hour = Annotated[int, Field(ge=0, le=23, strict=True)]
PUBLIC_ID = re.compile(r"critter\.[0-9]{1,20}")


def hour_matches(ranges, hour: int) -> bool | None:
    """Compare clock-hour ranges, retaining uncertainty at an unspecified transition."""
    if not isinstance(ranges, list) or not ranges:
        return None
    uncertain = False
    for pair in ranges:
        if (not isinstance(pair, list) or len(pair) != 2 or
                any(type(n) is not int or not 0 <= n <= 24 for n in pair)):
            uncertain = True
            continue
        start, end = pair
        if start == end or hour in {start % 24, end % 24}:
            uncertain = True
        elif start < hour < end or (start > end and (hour > start or hour < end)):
            return True
    return None if uncertain else False


def listed_window(rule: dict, biome: str | None, season: Season | None, hour: int | None):
    results = []
    raw_biomes = rule.get("biomes")
    biomes = [row.get("id") if isinstance(row, dict) else None for row in raw_biomes] if isinstance(raw_biomes, list) else []
    raw_seasons = rule.get("seasons")
    seasons = [s for s in raw_seasons if isinstance(s, str)] if isinstance(raw_seasons, list) else []
    if biome is not None:
        if biome in biomes:
            results.append(True)
        else:
            results.append(False if biomes and all(isinstance(item, str) for item in biomes) else None)
    if season is not None:
        labels = ["autumn" if s.casefold() == "fall" else s.casefold() for s in seasons]
        if season in labels:
            results.append(True)
        else:
            results.append(False if labels and len(labels) == len(raw_seasons) else None)
    if hour is not None:
        results.append(hour_matches(rule.get("hours"), hour))
    if False in results:
        return "outside"
    if None in results or not results:
        return "unconfirmed"
    return "matches"


async def outing(page: dict, biome: str | None, season: Season | None, hour: int | None, language: str) -> dict:
    entries = page["entries"]
    ids = [row["entry_id"] for row in entries if PUBLIC_ID.fullmatch(row["entry_id"])]
    refs = {}
    source = {"status": "no_catalogue_ids", "source": catalogue.SOURCE}
    if ids:
        source = await catalogue.fetch("/entities", ids=",".join(ids), langs=language)
        if source["status"] == "ok":
            data = source.pop("data")
            if isinstance(data, list):
                refs = {row["id"]: row for row in data if isinstance(row, dict) and row.get("kind") == "critter"
                        and row.get("id") in ids}
            else:
                source["status"] = "source_schema_changed"

    targets = []
    for entry in entries:
        ref = refs.get(entry["entry_id"]) or {}
        raw = ref.get("spawn")
        rules = raw if isinstance(raw, list) else []
        matches = [listed_window(rule, biome, season, hour) if isinstance(rule, dict) else "unconfirmed" for rule in rules]
        fit = "unconfirmed"
        if "matches" in matches:
            fit = "matches"
        elif matches and all(m == "outside" for m in matches):
            fit = "outside"
        targets.append({"entry_id": entry["entry_id"], "name": entry["name"], "player_note": entry["note"],
                        "player_recorded_at": entry["observed_at"], "catalogue_slug": ref.get("slug"),
                        "habitat": catalogue.localized(ref.get("habitat"), language), "spawn": rules, "fit": fit})
    rank = {"matches": 0, "unconfirmed": 1, "outside": 2}
    return {"targets": sorted(targets, key=lambda row: rank[row["fit"]]), "catalogue": source,
            "conditions": {"biome": biome, "season": season, "planet_hour": hour}, "next_offset": page["next_offset"],
            "coverage": "Matches apply to supplied conditions within one listed spawn rule. Missing rules and exact clock boundaries need checking. A match does not establish a sighting."}
