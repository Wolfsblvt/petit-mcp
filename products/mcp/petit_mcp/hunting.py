"""Compare a player's wanted creatures with the catalogue's listed spawn conditions."""

import re
from typing import Annotated, Literal, get_args

from pydantic import BaseModel, ConfigDict, Field

from . import catalogue
from .ingredients import ItemId

Season = Literal["spring", "summer", "autumn", "winter"]
Weather = Literal["rain", "snow", "dry"]
Hour = Annotated[int, Field(ge=0, le=23, strict=True)]
PUBLIC_ID = re.compile(r"critter\.[0-9]{1,20}")
STARSEA_ISLETS = "planetoid.starsea"
CATCH_FIELDS = {"Distribution": "distribution", "Islets": "islets", "Shadow size": "shadow_size",
                "Catch difficulty": "catch_difficulty"}


class Outing(BaseModel):
    """Conditions the player reports for one visit, in the game's local time."""

    model_config = ConfigDict(extra="forbid")
    season: Season | None = None
    weather: Weather | None = None
    planet_hour: Hour | None = None
    biome: ItemId | None = None
    offset: Annotated[int, Field(ge=0, strict=True)] = 0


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


def weather_matches(listed: object, weather: Weather) -> bool | None:
    """Only rule out a catch when the entire weather list is understood."""
    if not isinstance(listed, list) or not listed:
        return None
    labels = [label.casefold() for label in listed if isinstance(label, str)]
    if weather in labels:
        return True
    if len(labels) != len(listed) or any(label not in get_args(Weather) for label in labels):
        return None
    return False


def listed_window(rule: dict, biome: str | None, season: Season | None, hour: int | None, weather: Weather | None):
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
    if weather is not None:
        results.append(weather_matches(rule.get("weather"), weather))
    if False in results:
        return "outside"
    if None in results or not results:
        return "unconfirmed"
    return "matches"


def condition_fit(rules, biome, season, hour, weather):
    results = [listed_window(rule, biome, season, hour, weather) if isinstance(rule, dict) else "unconfirmed"
               for rule in rules]
    if "matches" in results:
        return "matches"
    if results and all(result == "outside" for result in results):
        return "outside"
    return "unconfirmed"


def next_check(rules: list, biome: str | None, season: Season | None, hour: int, weather: Weather | None) -> dict | None:
    """Find a clock hour strictly inside a matching rule, holding the player's other conditions fixed."""
    for candidate in range(hour + 1, hour + 24):
        if condition_fit(rules, biome, season, candidate % 24, weather) == "matches":
            return {"planet_hour": candidate % 24, "next_day": candidate >= 24}
    return None


def catch_clues(ref: dict, language: str) -> dict:
    """Keep the catalogue's localized field notes that help a player find or recognize the catch."""
    clues = {}
    for row in ref.get("extra") or []:
        if not isinstance(row, dict):
            continue
        key = CATCH_FIELDS.get(catalogue.localized(row.get("label"), "eng"))
        value = catalogue.localized(row.get("value"), language)
        if key and isinstance(value, str) and value.strip():
            clues[key] = value
    return clues


def earliest_check(targets: list[dict]) -> dict | None:
    """Group only the targets that share the next suggested in-game hour."""
    later = [row for row in targets if "next_check" in row]
    if not later:
        return None
    soonest = min((row["next_check"] for row in later), key=lambda t: (t["next_day"], t["planet_hour"]))
    return {**soonest, "targets": [row["entry_id"] for row in later if row["next_check"] == soonest]}


async def islet_stops(targets: list[dict], biome: str | None, season: Season | None, hour: int | None,
                      language: str, weather: Weather | None = None, later: dict | None = None) -> dict:
    """Join the shared islet directory to eligible creature IDs locally and rank possible stops."""
    if biome is not None and biome != STARSEA_ISLETS:
        return {"status": "other_biome_selected", "stops": []}
    eligible = {}
    windows = {}
    for row in targets:
        key = row["entry_id"]
        if not PUBLIC_ID.fullmatch(key):
            continue
        fit = condition_fit(row["spawn"], STARSEA_ISLETS, season, hour, weather)
        if fit != "outside":
            eligible[key] = fit
        # A creature may already be available on the mainland but only visit an islet at night.
        if hour is not None and fit != "matches" and row["spawn"]:
            check = next_check(row["spawn"], STARSEA_ISLETS, season, hour, weather)
            if check:
                windows.setdefault((check["next_day"], check["planet_hour"]), {})[key] = "matches"
    if not eligible and not windows:
        return {"status": "no_eligible_catalogue_targets", "stops": []}
    source = await catalogue.fetch("/islet", langs=language)
    if source["status"] != "ok":
        return {**source, "stops": []}
    rows = source.pop("data")
    if not isinstance(rows, list):
        return {"status": "source_schema_changed", "source": catalogue.SOURCE, "stops": []}
    result = {**source, "stops": rank_stops(rows, eligible, language)}
    if later:
        shared = windows.get((later["next_day"], later["planet_hour"]), {})
        upcoming = {key: shared[key] for key in later["targets"] if key in shared}
        if upcoming:
            result["next_stops"] = rank_stops(rows, upcoming, language)
    for (next_day, when), candidates in sorted(windows.items()):
        stops = rank_stops(rows, candidates, language)
        if stops:
            if not result.get("next_stops") or stops[0] != result["next_stops"][0]:
                result["next_check"] = {"planet_hour": when, "next_day": next_day, "stops": stops}
            break
    return result


def rank_stops(rows: list, eligible: dict, language: str) -> list[dict]:
    """Rank one clock window using the shared directory, keeping possible catches separate."""
    if not eligible:
        return []
    stops = []
    for row in rows:
        if not isinstance(row, dict) or row.get("kind") != "islet" or not isinstance(row.get("id"), str):
            continue
        linked = {ref.get("id") for ref in row.get("creatures") or [] if isinstance(ref, dict)}
        ids = sorted(eligible.keys() & linked)
        if ids:
            unlock = row["unlock"] if isinstance(row.get("unlock"), dict) else {}
            zone = row["zone"] if isinstance(row.get("zone"), dict) else {}
            stops.append({"id": row["id"], "name": catalogue.localized(row.get("name"), language),
                          "zone": zone.get("section"),
                          "listed_unlock": catalogue.localized(unlock.get("game") or unlock.get("value"), language),
                          "targets": ids, "matching_conditions": [key for key in ids if eligible[key] == "matches"]})
    stops.sort(key=lambda stop: (-len(stop["matching_conditions"]), -len(stop["targets"]), stop["id"]))
    return stops


async def outing(page: dict, biome: str | None, season: Season | None, hour: int | None,
                 language: str, weather: Weather | None = None) -> dict:
    entries = page["entries"]
    ids = [row["entry_id"] for row in entries if PUBLIC_ID.fullmatch(row["entry_id"])]
    refs = {}
    source = {"status": "no_catalogue_ids", "source": catalogue.SOURCE}
    if ids:
        source = await catalogue.fetch("/entities", ids=",".join(ids), langs="eng" if language == "eng" else f"{language},eng")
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
        fit = condition_fit(rules, biome, season, hour, weather)
        later = next_check(rules, biome, season, hour, weather) if rules and hour is not None and fit != "matches" else None
        targets.append({"entry_id": entry["entry_id"], "name": entry["name"], "player_note": entry["note"],
                        "player_recorded_at": entry["observed_at"], "catalogue_slug": ref.get("slug"),
                        "habitat": catalogue.localized(ref.get("habitat"), language), "catch_clues": catch_clues(ref, language),
                        "spawn": rules, "fit": fit, **({"next_check": later} if later else {})})
    later = earliest_check(targets)
    rank = {"matches": 0, "unconfirmed": 1, "outside": 2}
    return {"targets": sorted(targets, key=lambda row: rank[row["fit"]]), "catalogue": source,
            "islet_stops": await islet_stops(targets, biome, season, hour, language, weather, later),
            **({"next_check": later} if later else {}),
            "conditions": {"biome": biome, "season": season, "planet_hour": hour, "weather": weather},
            "next_offset": page["next_offset"],
            "coverage": "Islets list possible catches on this page of wanted targets. Condition matches apply to a creature's "
                        "published spawn rules. A next check is an in-game hour inside a listed window if the other "
                        "reported conditions hold. Confirm access, local conditions and sightings in game."}


async def include(suggestions: list[dict], page: dict, report: Outing, language: str) -> dict:
    """Pick a conditional first stop without blending mainland and islet rules."""
    trip = await outing(page, report.biome, report.season, report.planet_hour, language, report.weather)
    targets = {row["entry_id"]: row for row in trip["targets"]}
    stops = trip["islet_stops"]["stops"]
    best = stops[0] if stops else None
    has_conditions = any(value is not None for value in trip["conditions"].values())
    confirmed_stop = best["matching_conditions"] if best and has_conditions else []
    matched = [row for row in targets.values() if row["fit"] == "matches"]
    possible = [row for row in targets.values() if row["fit"] == "unconfirmed"]
    details = {"report": report.model_dump(exclude_none=True), "next_offset": trip["next_offset"],
               "catalogue_status": trip["catalogue"]["status"], "islet_status": trip["islet_stops"]["status"],
               "outside": [row["name"] for row in targets.values() if row["fit"] == "outside"]}
    advice = None
    route = ""

    def describe_stop(stop):
        return {"name": stop["name"] or stop["id"], "targets": [targets[key]["name"] for key in stop["targets"]],
                "unlock": stop["listed_unlock"]}

    if later := trip.get("next_check"):
        names = [targets[key]["name"] for key in later["targets"]]
        day = "tomorrow" if later["next_day"] else "today"
        details["next_check"] = {"planet_hour": later["planet_hour"], "next_day": later["next_day"], "names": names}
        advice = (f"Try {', '.join(names)} at {later['planet_hour']:02}:00 {day} in game "
                  "if the other conditions hold.")
        if next_stops := trip["islet_stops"].get("next_stops"):
            stop = describe_stop(next_stops[0])
            details["next_check"]["stop"] = stop
            route = f" Check {stop['name']} for {', '.join(stop['targets'])}."
            if stop["unlock"]:
                route += " Access: " + stop["unlock"]
    if island := trip["islet_stops"].get("next_check"):
        stop = describe_stop(island["stops"][0])
        day = "tomorrow" if island["next_day"] else "today"
        details["next_islet_check"] = {"planet_hour": island["planet_hour"], "next_day": island["next_day"], "stop": stop}
        route += (f" Try {stop['name']} for {', '.join(stop['targets'])} at {island['planet_hour']:02}:00 {day} in game "
                  "if the other conditions hold.")
        if stop["unlock"]:
            route += " Access: " + stop["unlock"]
    source = "player collection journal"
    if trip["catalogue"]["status"] == "ok" or trip["islet_stops"]["status"] == "ok":
        source += " and Miracle Parade"
    if best and (confirmed_stop or not matched):
        ids = confirmed_stop or best["targets"]
        names = ", ".join(targets[key]["name"] for key in ids)
        place = best["name"] or best["id"]
        action = f"Check {place} for {names}."
        reason = ("The listed islet rules fit your report. Confirm access and sightings in game."
                  if confirmed_stop else "These catches are listed here. Check the conditions and access in game.")
        details["stop"] = {"name": place, "unlock": best["listed_unlock"],
                           "possible": [targets[key]["name"] for key in best["targets"] if key not in ids]}
    elif matched or possible:
        target = (matched or possible)[0]
        action = f"Look for {target['name']}." if matched else f"Check the conditions for {target['name']}."
        reason = ("The listed rules fit your report. Confirm the catch in game." if matched else
                  "Your wanted list names this creature. The catalogue could not confirm a matching window.")
        if target["habitat"]:
            reason += " Habitat: " + target["habitat"]
    elif targets:
        action = advice or "Try another time or change the outing conditions."
        reason = "The listed rules exclude every wanted creature on this page."
    else:
        action = "Choose a creature to add to your wanted list." if not report.offset else "Return to the first outing page."
        reason = "There are no wanted creatures on this page."
    if advice and (matched or possible):
        reason += " " + advice
    reason += route
    move = {"action": action, "reason": reason, "source": source, "creature_outing": True}
    if matched or confirmed_stop:
        suggestions.insert(0, move)
    else:
        suggestions.append(move)
    return details
