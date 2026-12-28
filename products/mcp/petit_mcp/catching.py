"""Answer "what can I catch?" from the public creature table, with a player's own marks joined on this host."""

from collections import Counter
from typing import Annotated, Any, Literal, get_args

from pydantic import BeforeValidator

from . import catalogue, ingredient_groups
from .hunting import HABITAT_NAMES, Outing, PUBLIC_ID, Habitat, Hour, Season, Weather, catch_clues, hour_matches, weather_matches

Kind = Literal["fish", "bug", "shore"]
Region = Literal["hexia", "tafa", "starsea"]
CATEGORY_KIND = {"fish": "fish", "bug": "bug", "critter": "shore"}
KIND_WORDS = {"fish": "fish", "fishes": "fish", "fishing": "fish", "bug": "bug", "bugs": "bug", "insect": "bug",
              "insects": "bug", "shore": "shore", "shoreline": "shore", "shore-dweller": "shore",
              "shore-dwellers": "shore", "shore dweller": "shore", "shore dwellers": "shore", "crab": "shore",
              "crabs": "shore", "shellfish": "shore", "seafood": "shore", "intertidal": "shore"}
HABITAT_WORDS = {name.lower(): name for name in get_args(Habitat)} | {
    "river": "InlandRiver", "rivers": "InlandRiver", "inland river": "InlandRiver", "ocean": "Sea", "sea": "Sea",
    "intertidal": "IntertidalZone", "shore": "IntertidalZone", "high lake": "Highlake", "low lake": "Lowlake",
    "waterfall": "Falldown"}
# Every listed window covers either the day, 6 to 18, or the night. One hour inside each stands for the player's word.
HOUR_WORDS = dict.fromkeys(("day", "daytime", "morning", "noon", "midday", "afternoon"), 12) | dict.fromkeys(
    ("night", "tonight", "nighttime", "evening", "midnight"), 22)
PAGE = 20
DESCRIPTION = (
    "List what the player can catch: fish, bugs or shore creatures, by season, in-game hour, weather, region "
    "(hexia, tafa, starsea) or habitat (river, sea, lake...). For planet_hour, “tonight” is 22 and “by day” is 12. "
    "Use it for “What can I fish in winter, and where?”, "
    "“Was kann ich nachts im Fluss angeln?” or “which bugs only come in spring”. Leave out what the player did not say. "
    "Each creature has its name, where it lives, its listed windows and catch notes; only_in_asked_season, only_at_asked_time "
    "and only_in_asked_weather mark the ones that appear at no other. Name those first. Give planet to tell what they already discovered or donated from what is new to them; "
    "a creature with no saved mark stays unknown, and Omnidex totals cannot identify one. Set skip_ones_i_have to hide the rest. "
    "For “Which fish sell for the most?” set best_paid_first; sell_price is the listed price of a one-star catch. "
    "Not for a creature the player saw and wants to identify: use narrow_creature_sighting, which gives hints before names.")
# Evidence strength of a creature's listed window, best first. A window that is listed beats one that is merely absent.
FIT_ORDER = {"listed": 0, "open": 1, "unconfirmed": 2}
# The rarer the chance, the earlier a creature is named: weather passes in hours, a season lasts months.
SPECIAL = {"only_in_asked_weather": 4, "only_at_asked_time": 2, "only_in_asked_season": 1}
STATUS_ORDER = {"new_to_you": 0, "unknown": 1, "discovered": 2, "donated": 3}


def kind_word(value):
    """Accept the usual words for the three kinds, such as insects for bugs."""
    return KIND_WORDS.get(value.strip().casefold(), value) if isinstance(value, str) else value


def habitat_word(value):
    """Accept river, ocean or high lake as well as the catalogue's own habitat names."""
    return HABITAT_WORDS.get(value.strip().casefold(), value) if isinstance(value, str) else value


def hour_word(value):
    """Accept night or morning as well as a clock hour."""
    return HOUR_WORDS.get(value.strip().casefold(), value) if isinstance(value, str) else value


HourWord = Annotated[Hour, BeforeValidator(hour_word)]
KindWord = Annotated[Kind, BeforeValidator(kind_word)]
HabitatWord = Annotated[Habitat, BeforeValidator(habitat_word)]


def _season_names(raw) -> list[str] | None:
    """Return the season words a rule lists, or None when it lists none or cannot be read."""
    if not isinstance(raw, list) or not raw or not all(isinstance(s, str) for s in raw):
        return None
    return ["autumn" if s.casefold() == "fall" else s.casefold() for s in raw]


def _biome_ids(raw) -> list[str] | None:
    if not isinstance(raw, list) or not raw:
        return None
    ids = [row.get("id") if isinstance(row, dict) else None for row in raw]
    return ids if all(isinstance(i, str) for i in ids) else None


def _dimension(rule: dict, key: str, asked, matches) -> str:
    """One asked condition against one listed window: yes, no, open (nothing listed) or unclear (not readable)."""
    if asked is None:
        return "skip"
    if key not in rule:
        return "open"
    result = matches(rule[key], asked)
    return {True: "yes", False: "no", None: "unclear"}[result]


def _in_list(names_of):
    """A listed set of names that either contains the asked one, excludes it, or cannot be understood."""
    def matches(raw, asked):
        names = names_of(raw)
        if names is None:
            return None
        return asked in names
    return matches


def rule_fit(rule: dict, region: str | None, season: str | None, hour: int | None, weather: str | None):
    """Compare one listed window with the asked conditions. Returns (fit, unclear conditions), or None when it rules the creature out."""
    checks = {"region": _dimension(rule, "biomes", region and "planetoid." + region, _in_list(_biome_ids)),
              "season": _dimension(rule, "seasons", season, _in_list(_season_names)),
              "hour": _dimension(rule, "hours", hour, hour_matches),
              "weather": _dimension(rule, "weather", weather, weather_matches)}
    verdicts = set(checks.values())
    if "no" in verdicts:
        return None
    unclear = [name for name, verdict in checks.items() if verdict == "unclear"]
    if unclear:
        return "unconfirmed", unclear
    return ("listed" if "yes" in verdicts else "open"), []


def creature_fit(rules: list, region, season, hour, weather):
    """The best fit across a creature's listed windows, or None when every window excludes it."""
    best = None
    for rule in rules:
        fit = rule_fit(rule, region, season, hour, weather) if isinstance(rule, dict) else ("unconfirmed", ["spawn_conditions"])
        if fit and (best is None or FIT_ORDER[fit[0]] < FIT_ORDER[best[0]]):
            best = fit
    return best if rules else ("unconfirmed", ["spawn_conditions"])


def listed_windows(rules: list) -> list[dict]:
    """Show each window as listed. None means the catalogue lists no limit for that condition."""
    windows = []
    for rule in rules:
        if not isinstance(rule, dict):
            continue
        regions = _biome_ids(rule.get("biomes"))
        hours = rule.get("hours")
        weather = rule.get("weather")
        windows.append({"regions": [i.removeprefix("planetoid.") for i in regions] if regions else None,
                        "seasons": _season_names(rule.get("seasons")),
                        "hours": hours if isinstance(hours, list) and hours else None,
                        "weather": weather if isinstance(weather, list) and weather else None})
    return windows


def special_to(rules: list, season: Season | None, hour: int | None, weather: Weather | None) -> dict[str, bool]:
    """Name the asked conditions the creature depends on: every listed window asks for them and allows no other."""
    def every(condition) -> bool:
        return bool(rules) and all(isinstance(rule, dict) and condition(rule) for rule in rules)

    return {name: True for name, holds in {
        "only_in_asked_season": season is not None and every(lambda rule: _season_names(rule.get("seasons")) == [season]),
        "only_at_asked_time": hour is not None and every(lambda rule: hour_matches(rule.get("hours"), hour) is True),
        "only_in_asked_weather": weather is not None and every(lambda rule: weather_matches(rule.get("weather"), weather) is True),
    }.items() if holds}


def player_marks(rows: list[dict], language: str, collection: list[dict], donations: list[dict]) -> tuple[dict, int]:
    """Join a player's saved collection entries and donation marks to catalogue creatures, locally.

    A note without a catalogue ID is matched by its exact name, and only when one creature has that name.
    Returns evidence by creature ID and the number of creature notes that could not be matched."""
    ids = {row["id"] for row in rows}
    by_name: dict[str, set[str]] = {}
    for row in rows:
        for key in catalogue.title_keys(row.get("name"), language):
            by_name.setdefault(key, set()).add(row["id"])
    evidence: dict[str, list[dict]] = {}
    unmatched = 0
    for entry in collection:
        if entry.get("category") != "creatures" and not str(entry.get("entry_id", "")).startswith("critter."):
            continue
        key = entry["entry_id"]
        if key not in ids:
            options = by_name.get(catalogue.name_key(entry.get("name")), set())
            key = next(iter(options)) if len(options) == 1 else None
        if key is None:
            unmatched += 1
            continue
        evidence.setdefault(key, []).append({"kind": entry["state"], "observed_at": entry.get("observed_at")})
    for mark in donations:
        if mark["creature_id"] in ids:
            evidence.setdefault(mark["creature_id"], []).append(
                {"kind": mark["mark"], "observed_at": mark.get("observed_at"), "source": mark.get("source")})
    return evidence, unmatched


def mark_status(evidence: list[dict] | None) -> str:
    """Donated outranks discovered, and either outranks a mark that only says it is still missing. No mark is unknown."""
    kinds = {row["kind"] for row in evidence or []}
    for kind, status in (("donated", "donated"), ("discovered", "discovered"),
                         ("not_donated", "new_to_you"), ("wanted", "new_to_you")):
        if kind in kinds:
            return status
    return "unknown"


def _row(row: dict, language: str, fit, rules, special: dict[str, bool], marks) -> dict:
    clues = catch_clues(row, language)
    kind = CATEGORY_KIND.get(row.get("category"))
    answer = {"id": row["id"], "name": catalogue.localized(row.get("name"), language), "slug": row.get("slug"),
              "kind": kind, "habitat": HABITAT_NAMES.get(row.get("habitat"), row.get("habitat")),
              "windows": listed_windows(rules), "clues": clues}
    if (price := ingredient_groups.listed_price(row.get("sellPrice"))) is not None:
        answer["sell_price"] = price
        if stars := ingredient_groups.recipe_fact(row, "Sell price by stars", language):
            answer["sell_price_by_stars"] = stars
    if fit is not None:
        answer["fit"] = fit[0]
        if fit[1]:
            answer["unconfirmed_conditions"] = fit[1]
    answer.update(special)
    if marks is not None:
        evidence = marks.get(row["id"])
        answer["you"] = {"status": mark_status(evidence), **({"evidence": evidence} if evidence else {})}
    return answer


async def catchable(kind: Kind | None, habitat: Habitat | None, region: Region | None, season: Season | None,
                    hour: int | None, weather: Weather | None, language: str, *, limit: int = PAGE, offset: int = 0,
                    skip_have: bool = False, best_paid_first: bool = False, collection: list[dict] | None = None,
                    donations: list[dict] | None = None) -> dict[str, Any]:
    """List catchable creatures for the asked conditions. Pass the player's saved rows to tell what is new to them.

    Only the public creature table is requested. Marks never leave this host. Catalogue descriptions and trivia can
    contain the answer to a sighting mystery, so only the catch notes (shadow size, difficulty, islets, exhibit) are
    kept, and this list takes no description of what the player saw."""
    langs = "eng" if language == "eng" else f"{language},eng"
    source = await catalogue.fetch("/critter", langs=langs)
    asked = {"kind": kind, "habitat": habitat, "region": region, "season": season, "planet_hour": hour, "weather": weather}
    source["asked"] = asked
    if source["status"] != "ok":
        return source
    rows = source.pop("data")
    if not isinstance(rows, list):
        return {**source, "status": "source_schema_changed"}

    return from_table(rows, source, asked, language, limit=limit, offset=offset, skip_have=skip_have,
                      best_paid_first=best_paid_first, collection=collection, donations=donations)


def from_table(rows: list, source: dict, asked: dict, language: str, *, limit: int, offset: int = 0,
               skip_have: bool = False, best_paid_first: bool = False, collection: list | None = None,
               donations: list | None = None) -> dict:
    """Apply the same window and mark checks to a whole creature table already read for another plan."""
    kind, habitat, region = asked.get("kind"), asked.get("habitat"), asked.get("region")
    season, hour, weather = asked.get("season"), asked.get("planet_hour"), asked.get("weather")
    creatures = [row for row in rows if isinstance(row, dict) and row.get("kind") == "critter"
                 and isinstance(row.get("id"), str) and PUBLIC_ID.fullmatch(row["id"])]
    marks = unmatched = None
    if collection is not None or donations is not None:
        marks, unmatched = player_marks(creatures, language, collection or [], donations or [])
    conditions = any(value is not None for value in (region, season, hour, weather))
    found = []
    for row in creatures:
        if kind is not None and CATEGORY_KIND.get(row.get("category")) != kind:
            continue
        if habitat is not None and row.get("habitat") != habitat:
            continue
        rules = row["spawn"] if isinstance(row.get("spawn"), list) else []
        fit = creature_fit(rules, region, season, hour, weather) if conditions else None
        if conditions and fit is None:
            continue
        found.append(_row(row, language, fit, rules, special_to(rules, season, hour, weather), marks))

    result = {**source, "asked": asked, "matching": len(found),
              "by_kind": dict(Counter(row["kind"] for row in found))}
    if conditions:
        result["by_fit"] = dict(Counter(row["fit"] for row in found))
        if season is not None:
            result["only_in_asked_season"] = sum("only_in_asked_season" in row for row in found)
        if hour is not None:
            result["only_at_asked_time"] = sum("only_at_asked_time" in row for row in found)
    if marks is not None:
        result["you_have"] = dict(Counter(row["you"]["status"] for row in found))
        if unmatched:
            result["unmatched_creature_notes"] = unmatched
        if skip_have:
            found = [row for row in found if row["you"]["status"] not in ("donated", "discovered")]
            result["listed_without_ones_you_have"] = len(found)
    elif skip_have:
        result["skip_ones_i_have"] = "Name a planet to hide what the player already has. Nothing was hidden."
    # A price order sets aside only creatures whose listing could not be compared.
    found.sort(key=lambda row: ((row.get("fit") == "unconfirmed", -row.get("sell_price", -1)) if best_paid_first else (),
                                FIT_ORDER[row["fit"]] if "fit" in row else 0,
                                STATUS_ORDER[row["you"]["status"]] if "you" in row else 0,
                                -sum(weight for name, weight in SPECIAL.items() if name in row), row["name"] or row["id"]))
    page = found[offset:offset + limit]
    end = offset + len(page)
    result.update(creatures=page, next_offset=end if end < len(found) else None)
    result["coverage"] = (
        "Public catalogue listings of where and when each creature can appear. 'listed' means a listed window includes "
        "what you asked, 'open' means the catalogue lists no limit on it, 'unconfirmed' means the listing could not be "
        "compared. Changeover hours stay unconfirmed. Confirm local conditions and access in game. "
        + ("Marks come from this planet's saved discoveries and donation reports; a creature without a mark is unknown, "
           "and Omnidex totals cannot identify one. " if marks is not None else
           "Without a planet nothing is known about what the player already has. ")
        + "This answers what can be caught. To identify a creature the player saw and wants a hint about, use "
          "narrow_creature_sighting, which gives hints before any names.")
    return result


OPEN_HUNT = 5
CHANCES = {"only_in_asked_weather": "come out only in this weather", "only_at_asked_time": "come out only at this time",
           "only_in_asked_season": "come out only in this season"}


async def open_hunt(suggestions: list[dict], report: Outing, language: str, collection: list[dict], donations: list[dict]) -> dict:
    """Name creatures worth looking for right now when the player wants none in particular.

    A reported rain or hour passes, so an empty wanted list must not end the answer."""
    if all(value is None for value in (report.season, report.weather, report.planet_hour)):
        return {}
    region = (report.biome or "").removeprefix("planetoid.")
    found = await catchable(None, None, region if region in get_args(Region) else None,
                            report.season or await catalogue.current_season(), report.planet_hour, report.weather, language,
                            limit=OPEN_HUNT, skip_have=True, collection=collection, donations=donations)
    creatures = found.get("creatures")
    if not creatures:
        return {}
    best = next((name for name in SPECIAL if name in creatures[0]), None)
    chosen = [row for row in creatures if best is None or best in row]
    move = {"action": f"Look for {', '.join(row['name'] or row['id'] for row in chosen)}.",
            "reason": (f"They {CHANCES[best]}. " if best else "They can appear now. ")
                      + "You have no wanted creatures here, so these are ideas. Confirm the conditions in game.",
            "source": "Miracle Parade", "creature_outing": True}
    index = next((i for i, row in enumerate(suggestions) if row.get("creature_outing")), len(suggestions))
    suggestions[index:index + 1] = []
    suggestions.insert(0 if best else index, move)
    return {"open_hunt": {**{key: found[key] for key in ("asked", "observed_at", "matching", "coverage") if key in found},
                          "creatures": creatures, "more": "find_what_to_catch"}}
