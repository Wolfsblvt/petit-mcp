"""Compare a player's wanted creatures with the catalogue's listed spawn conditions."""

import re
from collections import Counter
from datetime import datetime
from typing import Annotated, Literal, get_args

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, ValidationError

from . import catalogue, galaxy, museum, vignettes
from .galaxy import Galaxy
from .collection import Name
from .ingredients import ItemId, PlanetRole
from .visits import GiftReports

Season = Literal["spring", "summer", "autumn", "winter"]
Weather = Literal["rain", "snow", "dry"]
Habitat = Literal["InlandRiver", "Sea", "IntertidalZone", "Highlake", "Lowlake", "Falldown",
                  "Air", "Trees", "Meadow", "Flowers", "Bushland", "Ore", "Crop", "Cliff"]
Shadow = Literal["Small", "Medium", "Large"]
Biome = Literal["planetoid.hexia", "planetoid.tafa", "planetoid.starsea"]
Hour = Annotated[int, Field(ge=0, le=23, strict=True)]
DonationReports = Annotated[dict[Name, Literal["donated", "not_donated"]], Field(min_length=1, max_length=500)]
DonationSource = museum.DonationSource
PUBLIC_ID = re.compile(r"critter\.[0-9]{1,20}")
STARSEA_ISLETS = "planetoid.starsea"
# The game writes Taffeh where the catalogue says tafa.
REGION_NAMES = {"hexia": "Hexia", "tafa": "Taffeh", "starsea": "Starsea"}
HABITAT_NAMES = {"InlandRiver": "Inland river", "IntertidalZone": "Intertidal zone",
                 "Highlake": "Highland lake", "Lowlake": "Lowland lake", "Falldown": "Waterfall"}
CATCH_FIELDS = {"Distribution": "distribution", "Islets": "islets", "Shadow size": "shadow_size",
                "Catch difficulty": "catch_difficulty", "Exhibit": "exhibit"}


class MuseumReport(BaseModel):
    """One view or player report, with its observation time when known."""

    reports: DonationReports
    source: DonationSource = "player_report"
    observed_at: AwareDatetime | None = None


MuseumReports = Annotated[list[MuseumReport], Field(min_length=1, max_length=12)]


class MuseumOuting(BaseModel):
    """Optional in-game conditions for finding undonated creatures on Starsea islets."""

    model_config = ConfigDict(extra="forbid")
    season: Season | None = None
    planet_hour: Hour | None = None
    weather: Weather | None = None


class Outing(BaseModel):
    """Conditions the player reports for one visit, in the game's local time."""

    model_config = ConfigDict(extra="forbid")
    season: Season | None = None
    weather: Weather | None = None
    planet_hour: Hour | None = None
    biome: ItemId | None = None
    galaxy: Galaxy | None = None
    query: Name | None = None
    offset: Annotated[int, Field(ge=0, strict=True)] = 0


def outing_conditions(words: list[str], phrase: str | None = None) -> Outing:
    """Parse visit conditions, optionally limiting a wanted outing to a journal clue."""
    fields = {}
    for word in words:
        if word in get_args(Weather):
            key, value = "weather", word
        elif word in ("starsea", "tafa", "taffeh", "hexia"):
            key, value = "biome", "planetoid." + word.replace("taffeh", "tafa")
        elif word.isdecimal() and len(word) <= 2:
            key, value = "planet_hour", int(word)
        else:
            key, value = "season", word
        if key in fields:
            raise ValueError("Give just one value per condition.")
        fields[key] = value
    try:
        return Outing(**fields, query=phrase)
    except ValidationError as error:
        raise ValueError("Use rain, snow or dry, hour 0 to 23, spring, summer, autumn or winter, and starsea, taffeh or hexia.") from error


def sighting_filters(query: str) -> dict:
    """Parse a clue into public conditions only. Free text never becomes a lookup argument."""
    words = query.split()
    habitats = {key.lower(): key for key in get_args(Habitat)}
    habitats.update(river="InlandRiver", intertidal="IntertidalZone")
    if not words or words[0] not in habitats:
        raise ValueError("Try 'hint river small rain 22'. Choose a habitat first: " + ", ".join(habitats))
    habitat = habitats[words.pop(0)]
    sizes = [word for word in words if word.title() in get_args(Shadow)]
    if len(sizes) > 1:
        raise ValueError("Give just one shadow size: small, medium or large.")
    conditions = outing_conditions([word for word in words if word not in sizes])
    size = sizes[0].title() if sizes else None
    lookup = conditions.model_dump(include={"season", "weather", "biome", "planet_hour"}, exclude_none=True)
    lookup["habitat"] = habitat
    if size:
        lookup["shadow_size"] = size
    return lookup


def sighting_label(clues: dict) -> str:
    """Use the same words for a saved observation in a card and a journal search."""
    habitat = clues["habitat"]
    parts = [HABITAT_NAMES.get(habitat, habitat)]
    if biome := clues.get("biome"):
        parts.append("Starsea islets" if biome == STARSEA_ISLETS else REGION_NAMES[biome.removeprefix("planetoid.")])
    if size := clues.get("shadow_size"):
        parts.append(f"{size} shadow")
    parts.extend(clues[key] for key in ("season", "weather") if key in clues)
    if "planet_hour" in clues:
        parts.append(f"{clues['planet_hour']:02d}:00")
    return " · ".join(parts)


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
    """A season, hour or weather the rule leaves out has no limit. One it lists but we can't read stays uncertain."""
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
    if season is not None and "seasons" in rule:
        labels = ["autumn" if s.casefold() == "fall" else s.casefold() for s in seasons]
        if season in labels:
            results.append(True)
        else:
            results.append(False if labels and len(labels) == len(raw_seasons) else None)
    if hour is not None and "hours" in rule:
        results.append(hour_matches(rule["hours"], hour))
    if weather is not None and "weather" in rule:
        results.append(weather_matches(rule["weather"], weather))
    if False in results:
        return "outside"
    asked = any(value is not None for value in (biome, season, hour, weather))
    return "matches" if asked and None not in results else "unconfirmed"


def only_in(rules: list, biome: str) -> bool:
    """Every window must explicitly restrict the creature to this one biome."""
    return bool(rules) and all(
        isinstance(rule, dict) and isinstance(rule.get("biomes"), list) and rule["biomes"]
        and all(isinstance(place, dict) and place.get("id") == biome for place in rule["biomes"])
        for rule in rules)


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
    """Keep the catalogue's localized notes for finding a catch and locating its exhibit."""
    clues = {}
    for row in ref.get("extra") or []:
        if not isinstance(row, dict):
            continue
        key = CATCH_FIELDS.get(catalogue.localized(row.get("label"), "eng"))
        value = catalogue.localized(row.get("value"), language)
        if key and isinstance(value, str) and value.strip():
            clues[key] = value
    return clues


def place_name(row: dict, language: str = "eng") -> str | None:
    """Where a creature lives in the game's own words. A guessed translation can send a player to the wrong water."""
    line = next((entry for entry in row.get("extra") or [] if isinstance(entry, dict)
                 and catalogue.localized(entry.get("label"), "eng") == "Habitat"), None)
    named = line and language != "eng" and catalogue.localized(line.get("value"), language)
    return named or HABITAT_NAMES.get(row.get("habitat"), row.get("habitat"))


async def sighting(habitat: Habitat, shadow_size: Shadow | None, biome: Biome | None, season: Season | None,
                   hour: int | None, weather: Weather | None, language: str, reveal_names: bool, offset: int) -> dict:
    """Narrow a sighting locally. Only an explicit reveal includes any creature names or identifiers."""
    location = {"InlandRiver": "river", "IntertidalZone": "intertidal"}.get(habitat, habitat.lower())
    clues = (location, shadow_size, weather, hour, season, biome and biome.removeprefix("planetoid."))
    bookmark = "hint " + " ".join(str(value).lower() for value in clues if value is not None)
    report = {"planet_hour": hour, "weather": weather, "season": season, "biome": biome,
              "shadow_size": shadow_size, "reveal_names": reveal_names, "offset": offset, "language": language}
    source = await catalogue.fetch("/critter", langs="eng" if language == "eng" else f"{language},eng")
    # The player's observation is worth keeping even if the directory can't answer today.
    source.update(habitat=habitat, report=report, bookmark=bookmark)
    if source["status"] != "ok":
        return source
    rows = source.pop("data")
    if not isinstance(rows, list):
        return {**source, "status": "source_schema_changed"}

    # Someone describing a sighting means the season they are in, unless they name another.
    assumed = None if season else await catalogue.current_season()
    in_season = season or (assumed if assumed in get_args(Season) else None)
    check_window = any(value is not None for value in (biome, in_season, hour, weather))
    candidates = []
    uncertain = Counter()
    sizes, difficulty, regions = Counter(), Counter(), Counter()
    for row in rows:
        if not isinstance(row, dict) or row.get("kind") != "critter" or row.get("habitat") != habitat:
            continue
        key = row.get("id")
        if not isinstance(key, str) or not PUBLIC_ID.fullmatch(key):
            continue
        rules = row["spawn"] if isinstance(row.get("spawn"), list) else []
        unknown = []
        if check_window:
            fit = condition_fit(rules, biome, in_season, hour, weather)
            if fit == "outside":
                continue
            if fit == "unconfirmed":
                unknown.append("spawn_conditions")
        clues = catch_clues(row, "eng")
        size = clues.get("shadow_size")
        if shadow_size is not None:
            if row.get("category") == "bug":  # Only what swims shows a shadow.
                continue
            if size not in get_args(Shadow):
                unknown.append("shadow_size")
            elif size != shadow_size:
                continue
        # Limit the hint to observable traits. Catalogue descriptions can contain the answer.
        if size in get_args(Shadow):
            sizes[size] += 1
        level = clues.get("catch_difficulty")
        if level in ("Easy", "Normal", "Hard"):
            difficulty[level] += 1
        if biome is None:
            for region in get_args(Biome):
                if condition_fit(rules, region, None, None, None) == "matches":
                    regions[region] += 1
        candidates.append((unknown, row))
        uncertain.update(unknown)

    matching = sum(not unknown for unknown, _ in candidates)
    result = {**source, **({"season_assumed": in_season} if in_season and not season else {}), "matching": matching, "unconfirmed": len(candidates) - matching,
              "unconfirmed_clues": dict(uncertain),
              "shadow_sizes": dict(sizes), "catch_difficulties": dict(difficulty),
              "listed_regions": dict(regions),
              "coverage": "Possible catalogue entries, not an identification. Trait counts include uncertain entries "
                          "and omit missing traits. Regions and unconfirmed clues can overlap. Regions are shown before filtering by biome. "
                          "A season, hour or weather that a creature does not list has no limit. Changeover hours stay unconfirmed."}
    if reveal_names:
        # A visible shadow is stronger evidence than a missing size when neither window is certain.
        candidates.sort(key=lambda pair: (len(pair[0]), "shadow_size" in pair[0], pair[1]["id"]))
        page = candidates[offset:offset + 10]
        result["candidates"] = [
            {"id": row["id"], "name": catalogue.localized(row.get("name"), language), "slug": row.get("slug"),
             "fit": "unconfirmed" if unknown else "matches", "unconfirmed_clues": unknown,
             "clues": catch_clues(row, language)}
            for unknown, row in page
        ]
        end = offset + len(page)
        result["next_offset"] = end if end < len(candidates) else None
    return result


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
    journal_ids = {}
    for row in targets:
        key = row["entry_id"]
        public_id = row.get("catalogue_id", key)
        if not PUBLIC_ID.fullmatch(public_id):
            continue
        journal_ids[public_id] = key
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
    result = {**source, "stops": rank_stops(rows, eligible, journal_ids, language)}
    if later:
        shared = windows.get((later["next_day"], later["planet_hour"]), {})
        upcoming = {key: shared[key] for key in later["targets"] if key in shared}
        if upcoming:
            result["next_stops"] = rank_stops(rows, upcoming, journal_ids, language)
    for (next_day, when), candidates in sorted(windows.items()):
        stops = rank_stops(rows, candidates, journal_ids, language)
        if stops:
            if not result.get("next_stops") or stops[0] != result["next_stops"][0]:
                result["next_check"] = {"planet_hour": when, "next_day": next_day, "stops": stops}
            break
    return result


def rank_stops(rows: list, eligible: dict, journal_ids: dict, language: str) -> list[dict]:
    """Rank one clock window using the shared directory, keeping possible catches separate."""
    if not eligible:
        return []
    stops = []
    for row in rows:
        if not isinstance(row, dict) or row.get("kind") != "islet" or not isinstance(row.get("id"), str):
            continue
        linked = {journal_ids.get(ref["id"]) for ref in row.get("creatures") or []
                  if isinstance(ref, dict) and isinstance(ref.get("id"), str)}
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


async def creature_references(entries: list[dict], language: str, *, directory_only: bool = False) -> tuple[dict, dict, dict]:
    """Resolve names locally, with selection-independent lookup for personal museum reports."""
    ids = [row["entry_id"] for row in entries if PUBLIC_ID.fullmatch(row["entry_id"])]
    names = {catalogue.name_key(row["name"]): set() for row in entries
             if row.get("category") == "creatures" and row["entry_id"] not in ids}
    if not ids and not names and not directory_only:
        return {"status": "no_catalogue_ids", "source": catalogue.SOURCE}, {}, {}
    langs = "eng" if language == "eng" else f"{language},eng"

    async def read(path, **params):
        source = await catalogue.fetch(path, langs=langs, **params)
        rows = source.pop("data", None)
        if source["status"] == "ok" and not isinstance(rows, list):
            source["status"] = "source_schema_changed"
        if source["status"] != "ok":
            return source, {}
        return source, {row["id"]: row for row in rows if isinstance(row, dict) and row.get("kind") == "critter"
                        and isinstance(row.get("id"), str) and PUBLIC_ID.fullmatch(row["id"])}

    # A full museum report can include every catalogue ID. Keep the requested URL bounded.
    if directory_only or names or len(ids) > 50:
        source, refs = await read("/critter")
        if source["status"] == "ok":
            for key, ref in refs.items():
                for label in catalogue.title_keys(ref.get("name"), language) & names.keys():
                    names[label].add(key)
            return source, refs, names
        if directory_only or not ids or len(ids) > 50:
            return source, {}, {}
    # A missing directory must not break lookups for explicitly selected creatures.
    direct, refs = await read("/entities", ids=",".join(ids))
    if names:
        direct["name_lookup"] = source
    return direct, refs, {}


def gallery_progress(refs: dict, matched: dict, exhibits: dict, language: str, name_unmarked: bool) -> dict:
    """How far each published exhibit's marks go. Creatures without a mark are unknown, not missing."""
    marks = {row["catalogue_id"]: row["donation_status"] for rows in exhibits.values() for row in rows}
    galleries = {}
    for key, ref in refs.items():
        if exhibit := catch_clues(ref, language).get("exhibit"):
            row = galleries.setdefault(exhibit, {"exhibit": exhibit, "published": 0, "donated": 0, "not_donated": 0,
                                                 "unmarked": 0, "names": []})
            row["published"] += 1
            if key in marks:
                row[marks[key]] += 1
            elif key in matched:
                row["conflicting"] = row.get("conflicting", 0) + 1
            else:
                row["unmarked"] += 1
                row["names"].append(catalogue.localized(ref.get("name"), language) or key)
    for row in galleries.values():
        names = sorted(row.pop("names"), key=str.casefold)
        if name_unmarked and names:
            row["unmarked_names"] = names
    halls = {}
    for row in galleries.values():
        # "Aquarium · Coral Zone" belongs to the Aquarium.
        hall = row["exhibit"].split(" · ")[0]
        total = halls.setdefault(hall, {"hall": hall})
        for key, count in row.items():
            if isinstance(count, int):
                total[key] = total.get(key, 0) + count
    return {"halls": [halls[name] for name in sorted(halls)], "exhibits": [galleries[name] for name in sorted(galleries)]}


async def museum_donations(reports: list[MuseumReport], language: str, *,
                           saved: list[dict] | None = None, name_unmarked: bool = False) -> dict:
    """Group explicit donation observations by exhibit using resolved creature IDs."""
    labels = dict.fromkeys(label for report in reports for label in report.reports)
    if saved is not None:
        labels.update(dict.fromkeys(row["creature_id"] for row in saved))
    entries = [{"entry_id": label, "name": label, "category": "creatures"} for label in labels]
    # An explicit report can be a recalled private journal page. Neither report nor saved IDs
    # should select upstream catalogue requests, even when the directory is incomplete or unavailable.
    reference, refs, names = await creature_references(entries, language, directory_only=True)
    saved_by_id = {row["creature_id"]: row for row in saved or []}
    matched = {}
    unresolved = []
    for key, row in saved_by_id.items():
        observation = {"label": row["name"], "donation_status": row["mark"], "source": row["source"],
                       "observed_at": datetime.fromisoformat(row["observed_at"]), "saved": True}
        matched.setdefault(key, []).append(observation)
    for report in reports:
        for label, state in report.reports.items():
            observation = {"label": label, "donation_status": state, "source": report.source,
                           "observed_at": report.observed_at}
            if PUBLIC_ID.fullmatch(label):
                options = {label} if label in refs or label in saved_by_id else set()
                observation["reported_id"] = label
            else:
                options = names.get(catalogue.name_key(label), set())
            if len(options) == 1:
                key, = options
                matched.setdefault(key, []).append(observation)
            else:
                reason = "ambiguous_name" if options else "unmatched" if reference["status"] == "ok" else "catalogue_unavailable"
                unresolved.append({**observation, "reason": reason, "candidate_ids": sorted(options)})

    exhibits = {}
    for key, observations in matched.items():
        latest = max((row["observed_at"] for row in observations if row["observed_at"] is not None), default=None)
        current = [row for row in observations if row["observed_at"] in (latest, None)]
        states = {report["donation_status"] for report in current}
        ref = refs.get(key, {})
        if len(states) != 1:
            unresolved.append({"catalogue_id": key, "reason": "conflicting_status", "reports": current})
            continue
        state, = states
        clues = catch_clues(ref, language)
        exhibit = clues.pop("exhibit", None)
        name = catalogue.localized(ref.get("name"), language)
        if not isinstance(name, str) or not name:
            name = saved_by_id[key]["name"] if key in saved_by_id else key
        entry = {"catalogue_id": key, "name": name,
                 "donation_status": state, "catalogue_slug": ref.get("slug"),
                 "observed_at": latest, "sources": sorted({row["source"] for row in current if row["observed_at"] == latest})}
        if key not in refs:
            entry["reference_status"] = "not_in_directory" if reference["status"] == "ok" else "catalogue_unavailable"
        if saved is not None:
            entry["observations"] = observations
        if state == "not_donated":
            entry.update(habitat=catalogue.localized(ref.get("habitat"), language), catch_clues=clues,
                         spawn=ref.get("spawn") if isinstance(ref.get("spawn"), list) else [])
        exhibits.setdefault(exhibit, []).append(entry)

    for entries in exhibits.values():
        entries.sort(key=lambda entry: (entry["donation_status"] != "not_donated", entry["name"].casefold()))
    by_exhibit = sorted(exhibits, key=lambda name: (name is None, name or ""))
    return {"catalogue": reference, "exhibits": [{"exhibit": name, "creatures": exhibits[name]} for name in by_exhibit],
            "unresolved": unresolved,
            **({"saved_donations": saved, "gallery_progress": gallery_progress(refs, matched, exhibits, language, name_unmarked)}
               if saved is not None and refs else {"saved_donations": saved} if saved is not None else {}),
            "coverage": "Only supplied and saved donation observations are shown. Omitted creatures have unknown donation status. "
                        "Saved marks remain available when reference clues are missing. Unmatched report labels and IDs need confirmation. "
                        "Catch clues describe the public catalogue and do not establish which creatures are currently in your bag."}


def museum_saveable(plan: dict, planet: PlanetRole) -> list[dict]:
    """Offer confirmed, dated report rows for an explicit later save."""
    return [museum.MuseumDonation(**planet.model_dump(), creature_id=row["catalogue_id"], name=row["name"],
                                 mark=row["donation_status"], source=row["sources"][0],
                                 observed_at=row["observed_at"]).model_dump(mode="json")
            for group in plan["exhibits"] for row in group["creatures"] if row["observed_at"] is not None]


def museum_report_result(plan: dict, source: DonationSource, observed_at: datetime | None) -> dict:
    """Preserve the report as a journal-page draft as well as a structured comparison."""
    captured = observed_at.isoformat() if observed_at else None
    result = {**plan, "report_source": source, "report_observed_at": captured}
    if plan["exhibits"]:
        heading = "Screenshot transcription" if source == "screenshot" else "Player-reported donations"
        lines = [f"- {row['name']} [{row['catalogue_id']}] — {row['donation_status'].replace('_', ' ')}"
                 for group in plan["exhibits"] for row in group["creatures"]]
        timing = f"Observed {captured}." if captured else "Observation time unknown."
        result["journal_draft"] = {"title": "Omni-Gallery donation report", "happened_at": captured,
                                   "agent_note": "\n".join([heading, timing, "", *lines, "",
                                                             "Other creatures have unknown donation status."])}
    return result


async def include_museum_vignettes(plan: dict, language: str) -> None:
    """Find public attraction leads for undonated creatures still worth catching."""
    have = set(plan.get("bag", {}).get("bring_from_saved_bag", []))
    targets = {row["catalogue_id"] for group in plan["exhibits"] for row in group["creatures"]
               if row["donation_status"] == "not_donated" and row["catalogue_id"] not in have}
    plan["vignette_attractions"] = await vignettes.attractions(targets, language) if targets else {"status": "no_matched_creatures"}


async def include_museum_outing(plan: dict, conditions: MuseumOuting, language: str) -> None:
    """Keep creatures already in the dated bag on the donation list and out of the suggested hunt."""
    bring = plan.get("bag", {}).get("bring_from_saved_bag", [])
    have = set(bring)
    remaining = [row for group in plan["exhibits"] for row in group["creatures"]
                 if row["donation_status"] == "not_donated" and row["catalogue_id"] not in have]
    targets = [{"entry_id": row["catalogue_id"], "spawn": row["spawn"]} for row in remaining]
    stops = await islet_stops(targets, STARSEA_ISLETS, conditions.season, conditions.planet_hour, language, conditions.weather)
    outing = {**stops, "conditions": conditions.model_dump(), "targets_checked": len(targets),
              "coverage": "Only creatures reported as not donated are included. Confirm bag contents, islet access "
                          "and catch conditions in game."}
    if not any(row["donation_status"] == "not_donated" for group in plan["exhibits"] for row in group["creatures"]):
        outing["ask_instead"] = ("Nothing here is marked not donated, so this trip has no targets yet. Call find_what_to_catch with the same "
                                 "conditions to name what is out now, and ask which of those the gallery still lacks.")
    if "bag" in plan:
        outing["bring_first_from_saved_bag"] = bring
        outing["check_bag_before_hunting"] = [
            row["catalogue_id"] for row in remaining if row["bag"]["status"] != "counted_zero"]
    plan["islet_outing"] = outing


def museum_bag(plan: dict, planet: PlanetRole, records: list[dict], gifts: GiftReports) -> dict:
    """Compare only resolved undonated creatures with exact, dated bag stacks."""
    counts = {row["item_id"]: row for row in records}
    bring = []
    for group in plan["exhibits"]:
        for creature in group["creatures"]:
            if creature["donation_status"] != "not_donated":
                continue
            key = creature["catalogue_id"]
            if (count := counts.get(key)) is None:
                creature["bag"] = {"status": "unrecorded"}
                continue
            evidence = {field: count[field] for field in ("quantity", "observed_at", "source")}
            if not count["quantity"]:
                creature["bag"] = {"status": "counted_zero", **evidence}
                continue
            if gift := gifts.after_count(key, creature["name"], count["observed_at"]):
                creature["bag"] = {"status": "check_after_gift", **gift, **evidence}
                continue
            creature["bag"] = {"status": "in_saved_bag", **evidence}
            bring.append(key)
    return {"role": planet.model_dump(), "bring_from_saved_bag": bring,
            "coverage": "Saved bag counts and donation reports are dated. Check what is still in the bag before donating."}


async def outing(page: dict, biome: str | None, season: Season | None, hour: int | None,
                 language: str, weather: Weather | None = None, *, include_vignettes: bool = False,
                 home: galaxy.Home = galaxy.Home()) -> dict:
    entries = page["entries"]
    source, refs, names = await creature_references(entries, language)
    # Keep every note visible, but count a catch only once per page. Prefer its explicit ID.
    primary = {row["entry_id"]: row["entry_id"] for row in entries if PUBLIC_ID.fullmatch(row["entry_id"])}

    targets = []
    local = biome or ("planetoid." + home.region if home.region else None)
    for entry in entries:
        key = entry["entry_id"]
        match = {}
        if key not in primary and entry.get("category") == "creatures":
            options = names.get(catalogue.name_key(entry["name"]))
            if options is None:
                match["name_match"] = "unavailable"
            elif len(options) == 1:
                key, = options
                match = {"name_match": "exact", "catalogue_id": key}
                if primary.setdefault(key, entry["entry_id"]) != entry["entry_id"]:
                    match["duplicate_of"] = primary[key]
            else:
                match["name_match"] = "ambiguous" if options else "no_match"
        ref = refs.get(key) or {}
        raw = ref.get("spawn")
        rules = raw if isinstance(raw, list) else []
        fit = condition_fit(rules, local, season, hour, weather)
        later = next_check(rules, local, season, hour, weather) if rules and hour is not None and fit != "matches" else None
        targets.append({**match, "entry_id": entry["entry_id"], "name": entry["name"], "player_note": entry["note"],
                        "player_recorded_at": entry["observed_at"], "catalogue_slug": ref.get("slug"),
                        "habitat": catalogue.localized(ref.get("habitat"), language), "catch_clues": catch_clues(ref, language),
                        "spawn": rules, "fit": fit, **({"next_check": later} if later else {})})
    distinct = [row for row in targets if "duplicate_of" not in row]
    later = earliest_check(distinct)
    rank = {"matches": 0, "unconfirmed": 1, "outside": 2}
    trip = {"targets": sorted(targets, key=lambda row: rank[row["fit"]]), "catalogue": source,
            "islet_stops": await islet_stops(distinct, biome, season, hour, language, weather, later),
            **({"next_check": later} if later else {}),
            "conditions": {"biome": biome, "season": season, "planet_hour": hour, "weather": weather},
            "has_window_filters": season is not None or hour is not None or weather is not None,
            "next_offset": page["next_offset"],
            "coverage": "Islets list possible catches on this page of wanted targets. Condition matches apply to a creature's "
                        "published spawn rules. A next check is an in-game hour inside a listed window if the other "
                        "reported conditions hold. Confirm access, local conditions and sightings in game."}
    if not biome:
        trip["galaxy_basis"] = home.note()
        if home.other:
            other = "planetoid." + galaxy.REGIONS[home.other]
            away = [row["name"] for row in distinct if only_in(row["spawn"], other)]
            if away:
                trip["other_galaxy"] = home.elsewhere(away)
    if include_vignettes:
        ids = {row.get("catalogue_id", row["entry_id"]) for row in distinct}
        ids = {item_id for item_id in ids if PUBLIC_ID.fullmatch(item_id)}
        trip["vignette_attractions"] = await vignettes.attractions(ids, language) if ids else {"status": "no_matched_creatures"}
    return trip


def field_note(target: dict) -> str | None:
    """Keep recognition clues next to the catch they describe, including on a shared stop."""
    parts = [target["name"]]
    habitat = target["habitat"]
    if isinstance(habitat, str) and habitat:
        parts.append(HABITAT_NAMES.get(habitat, habitat))
    for key, label in (("shadow_size", "Shadow size"), ("catch_difficulty", "Catch difficulty")):
        if value := target["catch_clues"].get(key):
            parts.append(f"{label} {value}")
    return " · ".join(parts) if len(parts) > 1 else None


def wants_nothing(page: dict, report: Outing) -> bool:
    """The player has no wanted creature on this planet, rather than an empty search or a later page."""
    return not page["entries"] and not report.query and not report.offset


async def include(suggestions: list[dict], page: dict, report: Outing, language: str, home: galaxy.Home = galaxy.Home()) -> dict:
    """Pick a conditional first stop without blending mainland and islet rules."""
    trip = await outing(page, report.biome, report.season, report.planet_hour, language, report.weather, home=home)
    targets = {row["entry_id"]: row for row in trip["targets"] if "duplicate_of" not in row}
    stops = trip["islet_stops"]["stops"]
    best = stops[0] if stops else None
    has_conditions = any(value is not None for value in trip["conditions"].values())
    confirmed_stop = best["matching_conditions"] if best and has_conditions else []
    matched = [row for row in targets.values() if row["fit"] == "matches"]
    possible = [row for row in targets.values() if row["fit"] == "unconfirmed"]
    details = {**{key: trip[key] for key in ("galaxy_basis", "other_galaxy") if key in trip},
               "report": report.model_dump(exclude_none=True), "next_offset": trip["next_offset"],
               "islet_count": len(stops),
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
    focus = []
    if best and (confirmed_stop or not matched):
        ids = confirmed_stop or best["targets"]
        focus = [targets[key] for key in ids]
        names = ", ".join(row["name"] for row in focus)
        place = best["name"] or best["id"]
        action = f"Check {place} for {names}."
        reason = ("The listed islet rules fit your report. Confirm access and sightings in game."
                  if confirmed_stop and trip["has_window_filters"] else
                  "These catches are listed here. Check the conditions and access in game.")
        details["stop"] = {"name": place, "unlock": best["listed_unlock"],
                           "possible": [targets[key]["name"] for key in best["targets"] if key not in ids]}
    elif matched or possible:
        target = (matched or possible)[0]
        focus = [target]
        action = f"Look for {target['name']}." if matched else f"Check the conditions for {target['name']}."
        reason = ("The listed rules fit your report. Confirm the catch in game." if matched else
                  "Your wanted list names this creature. The catalogue could not confirm a matching window.")
        if matched and not trip["has_window_filters"]:
            reason = "This creature is listed here. Check the conditions in game."
        if target.get("name_match") == "ambiguous":
            reason = "Several creatures share this name. Choose a catalogue entry to check its conditions."
        elif target.get("name_match") == "no_match":
            reason = "No exact catalogue match. Check the full name in your game or use the English name."
        elif target.get("name_match") == "unavailable":
            reason = "The creature list is unavailable. Try checking this name again later."
    elif targets:
        action = advice or "Try another time or change the outing conditions."
        if later:
            focus = [targets[key] for key in later["targets"]]
        reason = "The listed rules exclude every wanted creature on this page."
    elif report.query and not report.offset:
        action = "Try another name or clue, or check all wanted creatures."
        reason = "No wanted creatures matched your search on this planet."
    else:
        action = "Choose a creature to add to your wanted list." if not report.offset else "Return to the first outing page."
        reason = "There are no wanted creatures on this page."
    if notes := [note for row in focus if (note := field_note(row))]:
        details["field_notes"] = notes
    # Keep the original journal IDs for follow-up reports. An alias can have its own clue
    # even though we only rank the creature once.
    focused = {row["entry_id"] for row in focus}
    aliases = [row for row in trip["targets"] if row.get("duplicate_of") in focused]
    details["journal_entries"] = [
        {"entry_id": row["entry_id"], "name": row["name"], "note": row["player_note"],
         **({"duplicate_of": row["duplicate_of"]} if "duplicate_of" in row else {})}
        for row in focus + aliases
    ]
    if advice and (matched or possible):
        reason += " " + advice
    reason += route
    move = {"action": action, "reason": reason, "source": source, "creature_outing": True}
    if trip["has_window_filters"] and (matched or confirmed_stop):
        suggestions.insert(0, move)
    else:
        suggestions.append(move)
    return details
