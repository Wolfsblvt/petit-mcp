"""Answer "what can I catch?" from the public creature table, with a player's own marks joined on this host."""

from collections import Counter, defaultdict
from datetime import UTC, datetime, timedelta, timezone
from itertools import product
from typing import Annotated, Any, Literal, get_args

from pydantic import BeforeValidator

from . import before_reset, catalogue, galaxy, gift_finder, hunting, ingredient_groups
from .hunting import (Outing, PUBLIC_ID, REGION_NAMES, Habitat, Hour, Season, Weather, catch_clues,
                      hour_matches, place_name, weather_matches)

Kind = Literal["fish", "bug", "shore"]
SeasonChoice = Literal["spring", "summer", "autumn", "winter", "year"]
Region = Literal["hexia", "tafa", "starsea"]
REGIONS = get_args(Region)
CATEGORY_KIND = {"fish": "fish", "bug": "bug", "critter": "shore"}
KIND_WORDS = {"fish": "fish", "fishes": "fish", "fishing": "fish", "bug": "bug", "bugs": "bug", "insect": "bug",
              "insects": "bug", "shore": "shore", "shoreline": "shore", "shore-dweller": "shore",
              "shore-dwellers": "shore", "shore dweller": "shore", "shore dwellers": "shore", "crab": "shore",
              "crabs": "shore", "shellfish": "shore", "seafood": "shore", "intertidal": "shore"}
HABITAT_WORDS = {name.lower(): name for name in get_args(Habitat)} | {
    "river": "InlandRiver", "rivers": "InlandRiver", "inland river": "InlandRiver", "ocean": "Sea", "sea": "Sea",
    "intertidal": "IntertidalZone", "shore": "IntertidalZone", "high lake": "Highlake", "low lake": "Lowlake",
    "highland lake": "Highlake", "lowland lake": "Lowlake", "mountain lake": "Highlake",
    "waterfall": "Falldown"}
# Every listed window covers either the day, 6 to 18, or the night. One hour inside each stands for the player's word.
HOUR_WORDS = dict.fromkeys(("day", "daytime", "morning", "noon", "midday", "afternoon"), 12) | dict.fromkeys(
    ("night", "tonight", "nighttime", "evening", "midnight"), 22)
CREATURE_CHANGES = (6, 18)
PAGE = 20
DESCRIPTION = (
    "List fish, insects and shore creatures. For who likes a catch use plan_catch_and_give. "
    "Which missing fish share one spot tonight? Welche fehlenden Fische kann ich gleichzeitig am selben Ort fangen? "
    "Set same_spot=true, kind=fish, planet_hour=tonight and give the planet if known. Rank by needed kinds, "
    "keep unknowns apart and name what leaves. Filter by season, hour, weather, region or habitat, e.g. ‘fish in winter’ "
    "or ‘nachts im Fluss angeln’. With weather set, only_in_asked_weather counts matches that require it "
    "across all pages, before hiding discoveries. Other matches can also appear in that weather. "
    "Use planet_hour=now for 'right now', even if it's evening for the player. This uses the planet or game_server clock. "
    "Say that game time and when the list changes. Tonight previews 22:00 and by day means 12:00. Call again for a "
    "different hour. Without an hour, out_now=false means outside the current game window. "
    "Use galaxy for this query only. Otherwise use the saved or latest galaxy and explain galaxy_basis. "
    "Season defaults to the published one. Use year for all seasons. For what disappears or leaves when a season ends, "
    "set gone_next_season=true: only those, weather-bound first. Give planet for saved marks. "
    "Unmarked is unknown. skip_ones_i_have hides discoveries and donations. "
    "For best pay set best_paid_first. Lead with the highest comparable sell_price (normal one-star shop price in Dough) "
    "and where to find it. Mention unknown prices and unconfirmed conditions. "
    "To name a catch from looks use identify_what_i_found. For a hint use narrow_creature_sighting.")
CATCH_AND_GIVE_DESCRIPTION = (
    "What should I catch now or tonight, and who would like it? Was fange ich heute Abend am besten und wem schenke "
    "ich es? In one answer show catch conditions and likely recipients for fish, insects and shore creatures. "
    "Leave kind unset unless the player asks for a particular kind. Pass planet_hour=now for the game server's "
    "current hour (choose a planet or give clock.game_server), or tonight for the 22:00 window. "
    "Use the saved residents first and take gifts reported since reset into account. Without a roster, say these "
    "are public matches and their residence is unknown. Show exact gift listings separately from trait matches. "
    "For an ordinary catch question, use find_what_to_catch.")
# Evidence strength of a creature's listed window, best first. A window that is listed beats one that is merely absent.
FIT_ORDER = {"listed": 0, "open": 1, "unconfirmed": 2}
# The rarer the chance, the earlier a creature is named: weather passes in hours, a season lasts months.
SPECIAL = {"only_in_asked_weather": 4, "only_at_certain_hours": 2, "only_in_asked_season": 1}
STATUS_ORDER = {"new_to_you": 0, "unknown": 1, "discovered": 2, "donated": 3}


async def resolve_season(choice: SeasonChoice | None) -> tuple[str | None, str]:
    """Use one calendar assumption for catching and earnings. A gap leaves the season open for checking."""
    if choice == "year":
        return None, "whole year"
    if choice:
        return choice, "requested"
    season = await catalogue.current_season()
    if season in get_args(Season):
        return season, "assumed from Miracle Parade's current calendar (UTC)"
    return None, "current season unavailable in Miracle Parade's calendar. Check in game or specify a season."


def kind_word(value):
    """Accept the usual words for the three kinds, such as insects for bugs."""
    return KIND_WORDS.get(value.strip().casefold(), value) if isinstance(value, str) else value


def habitat_word(value):
    """Accept river, ocean or high lake as well as the catalogue's own habitat names."""
    return HABITAT_WORDS.get(value.strip().casefold(), value) if isinstance(value, str) else value


def hour_word(value):
    """Accept night or morning as well as a clock hour."""
    if isinstance(value, str) and value.strip().casefold() == "now":
        return "now"
    return HOUR_WORDS.get(value.strip().casefold(), value) if isinstance(value, str) else value


def server_clock(server: str | None, now: datetime | None = None) -> dict | None:
    """The hour on a named game server and until when the creatures listed for it stay, or None for an unknown server.

    Creatures change at 06:00 and 18:00. The public listing does not say which side those two hours belong to."""
    name = next((name for name in before_reset.SERVER_OFFSETS if server and server in (name, before_reset.REGIONS.get(name))), None)
    if name is None:
        return None
    game_now = (now or datetime.now(UTC)).astimezone(timezone(timedelta(hours=before_reset.SERVER_OFFSETS[name])))
    changing = game_now.hour in CREATURE_CHANGES
    until = before_reset.next_wall_time(game_now, tuple(hour + 1 for hour in CREATURE_CHANGES) if changing else CREATURE_CHANGES)
    return {"game_server": name, "planet_hour": game_now.hour, "server_time": game_now.isoformat(timespec="minutes"),
            "holds_until": until.isoformat(timespec="minutes")}


def resolve_now(hour: Hour | Literal["now"] | None, server: str | None) -> tuple[Hour | None, dict, dict | None]:
    """Turn “now” into the server's hour. Returns the hour, what to add to the answer, and a question when no server is known."""
    if hour != "now":
        return hour, {}, None
    clock = server_clock(server)
    if clock is None:
        return None, {}, {"status": "needs_game_server",
                          "action": "The player's game server is unknown, so no hour was assumed. Ask which game server they "
                                    "play on, then call again with it."}
    return clock["planet_hour"], {"server_clock": clock}, None


HourWord = Annotated[Hour | Literal["now"], BeforeValidator(hour_word)]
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


def also_needed(rules: list, region, season, hour, weather) -> list[str]:
    """Name the conditions nobody asked about that every matching window still limits."""
    asked = {"season": season, "hour": hour, "weather": weather}
    fits = [(rule, fit) for rule in rules if isinstance(rule, dict) and (fit := rule_fit(rule, region, season, hour, weather))]
    matching = [rule for rule, fit in fits if fit[0] != "unconfirmed"]
    keys = {"season": "seasons", "hour": "hours", "weather": "weather"}
    return [name for name, value in asked.items() if value is None and matching and all(keys[name] in rule for rule in matching)]


def listed_windows(rules: list) -> list[dict]:
    """Show each window as listed. None means the catalogue lists no limit for that condition."""
    windows = []
    for rule in rules:
        if not isinstance(rule, dict):
            continue
        regions = _biome_ids(rule.get("biomes"))
        hours = rule.get("hours")
        weather = rule.get("weather")
        windows.append({"regions": [REGION_NAMES.get(i.removeprefix("planetoid."), i) for i in regions] if regions else None,
                        "seasons": _season_names(rule.get("seasons")),
                        "hours": hours if isinstance(hours, list) and hours else None,
                        "weather": weather if isinstance(weather, list) and weather else None})
    return windows


def special_to(rules: list, season: Season | None, hour: int | None, weather: Weather | None) -> dict[str, bool]:
    """Name the asked conditions the creature depends on: every listed window asks for them and allows no other."""
    def every(condition) -> bool:
        return bool(rules) and all(isinstance(rule, dict) and condition(rule) for rule in rules)

    # A range that covers the whole clock (apart from an uncertain boundary) is not a fleeting chance.
    def limited_hours(rule):
        ranges = rule.get("hours")
        return (hour_matches(ranges, hour) is True and
                any(hour_matches(ranges, other) is False for other in range(24)))

    return {name: True for name, holds in {
        "only_in_asked_season": season is not None and every(lambda rule: set(_season_names(rule.get("seasons")) or []) == {season}),
        "only_at_certain_hours": hour is not None and every(limited_hours),
        "only_in_asked_weather": weather is not None and every(
            lambda rule: isinstance(rule.get("weather"), list) and
            all(isinstance(s, str) and s.casefold() == weather for s in rule["weather"]) and bool(rule["weather"])),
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
    """The ordinary list describes what the player has already seen."""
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
              "kind": kind, "habitat": place_name(row, language), "rarity": ingredient_groups.creature_rarity(row),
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


def _places(row: dict, asked: dict):
    """Expand each rule separately, so two rules never combine. The catalogue leaves out a condition it does not limit;
    one that is listed but cannot be read gives no place."""
    habitat = row.get("habitat")
    rules = row.get("spawn")
    if habitat not in get_args(Habitat) or not isinstance(rules, list):
        return
    for rule in rules:
        if not isinstance(rule, dict):
            continue
        biomes = [f"planetoid.{r}" for r in REGIONS] if "biomes" not in rule else _biome_ids(rule["biomes"]) or []
        seasons = get_args(Season) if "seasons" not in rule else _season_names(rule["seasons"]) or []
        regions = [r for r in REGIONS if "planetoid." + r in biomes and asked["region"] in (None, r)]
        times = [h for h in range(24) if "hours" not in rule or hour_matches(rule["hours"], h) is True]
        skies = [None] if "weather" not in rule else [
            w for w in get_args(Weather) if asked["weather"] in (None, w) and weather_matches(rule["weather"], w) is True]
        for season in get_args(Season):
            if season in seasons and asked["season"] in (None, season):
                for region, weather, hour in product(regions, skies, times):
                    yield (habitat, region, season), weather, hour


def _runs(hours: dict[int, set[str]], requested: int | None):
    """Consecutive clock hours with identical catches, including across midnight."""
    if len(hours) == 24 and all(ids == hours[0] for ids in hours.values()):
        yield 0, 24, hours[0]
        return
    if requested is not None:
        # A creature that arrives later must not shorten the window for those here now.
        here = hours.get(requested, set())
        hours = {hour: ids & here for hour, ids in hours.items()}
        if len(hours) == 24 and all(ids == here for ids in hours.values()):
            yield 0, 24, here
            return
    for start, ids in sorted(hours.items()):
        if not ids or hours.get((start - 1) % 24) == ids:
            continue
        length = 1
        while length < 24 and hours.get((start + length) % 24) == ids:
            length += 1
        if requested is None or (requested - start) % 24 < length:
            yield start, length, ids


def _spot_status(evidence: list[dict] | None) -> str:
    """A discovery can still need a gallery donation. A donation supersedes that need."""
    kinds = {mark["kind"] for mark in evidence or []}
    if "donated" in kinds:
        return "done"
    if kinds & {"wanted", "not_donated"}:
        return "needed"
    return "done" if "discovered" in kinds else "unknown"


def shared_spots(rows: list[dict], asked: dict, marks: dict, language: str, limit: int, offset: int) -> dict:
    """Compare the whole table before paging names. Each creature counts once at any one place and hour."""
    places = defaultdict(lambda: defaultdict(lambda: defaultdict(set)))
    names, rules, needed, checks, islets_only = {}, {}, set(), set(), set()
    waters = {row.get("habitat"): place_name(row, language) for row in reversed(rows)}
    for row in rows:
        key = row["id"]
        status = _spot_status(marks.get(key))
        if status == "done":
            continue
        if status == "needed":
            needed.add(key)
        names[key] = catalogue.localized(row.get("name"), language) or key
        rules[key] = row["spawn"] if isinstance(row.get("spawn"), list) else []
        found = set()
        for place, weather, hour in _places(row, asked):
            if asked["planet_hour"] in (None, hour):
                found.add(place[1])
            # Starsea is many islets with their own lists, so it is no single spot unless the player asks for it.
            if place[1] != "starsea" or asked["region"] == "starsea":
                places[place][weather][hour].add(key)
        if not found:
            checks.add(key)
        elif found == {"starsea"} and asked["region"] is None:
            islets_only.add(key)

    # A known need always outranks a crowd of unmarked species. If nothing needed fits,
    # show the best public opportunity and say exactly what was counted.
    personal = bool(needed - checks - islets_only)
    pool = needed if personal else names.keys()

    def at(skies: dict, weathers: tuple, only) -> dict[int, set[str]]:
        found = {hour: set().union(*(skies[w][hour] for w in weathers if w in skies and hour in skies[w])) & only
                 for hour in range(24)}
        return {hour: ids for hour, ids in found.items() if ids}

    # The same catches in several regions are one choice for the player.
    choices = defaultdict(list)
    for (habitat, region, season), skies in places.items():
        steady = at(skies, (None, asked["weather"]), pool)
        # Weather is not the player's to choose. Lead with what appears in any weather when something does.
        usable = steady and (asked["planet_hour"] is None or asked["planet_hour"] in steady)
        for weather, hours in ([(asked["weather"], steady)] if usable or asked["weather"] else
                               [(w, at(skies, (w,), pool)) for w in skies if w]):
            for start, length, ids in _runs(hours, asked["planet_hour"]):
                choices[habitat, season, weather, start, length, frozenset(ids)].append(region)

    spots, covered, shown_regions = [], set(), set()
    while choices and len(spots) < 3:
        # With no home selected, reserve a stop for the other galaxy if it adds a catch.
        choice = min(choices, key=lambda c: (not (c[5] - covered and set(choices[c]) - shown_regions),
                                             -len(c[5] - covered), -len(c[5]), -c[4],
                                             min(map(REGIONS.index, choices[c])), c[0], c[1], c[2] or "", c[3]))
        habitat, season, weather, start, length, targets = choice
        if not targets - covered:
            break
        regions = sorted(choices.pop(choice), key=REGIONS.index)
        covered |= targets
        shown_regions.update(regions)
        hour = start if asked["planet_hour"] is None else asked["planet_hour"]
        skies = places[habitat, regions[0], season]
        flags = {key: special_to(rules[key], season, hour, weather) for key in targets}
        # What will not wait comes first.
        ordered = sorted(targets, key=lambda key: (-sum(SPECIAL[flag] for flag in flags[key]), names[key], key))
        page = ordered[offset:offset + min(limit, 20)]
        span = [(start + step) % 24 for step in range(length)]
        others = at(skies, (None, weather), names.keys() - needed)
        spot = {"habitat": waters[habitat], "regions": [REGION_NAMES[r] for r in regions],
                "season": season, "weather": weather or "any", "first_hour": start, "last_hour": span[-1],
                "needed_count": len(targets & needed),
                "unknown_count": len(set.intersection(*(others.get(h, set()) for h in span))),
                "needed" if personal else "unknown": [names[key] for key in page]}
        if leaving := {names[key]: [label for flag, label in zip(SPECIAL, ("weather", "hours", "season")) if flag in flags[key]]
                       for key in page if flags[key]}:
            spot["leaving_when_changed"] = leaving
        if weather is None:
            extra = {w: sorted(names[key] for key in at(skies, (w,), pool).get(hour, set()) - targets)[:5] for w in skies if w}
            if extra := {w: found for w, found in extra.items() if found}:
                spot["also_when"] = extra
        if offset + len(page) < len(ordered):
            spot["next_offset"] = offset + len(page)
        spots.append(spot)

    result = {"ranked_by": "needed" if personal else "unknown", "spots": spots,
              "coverage": "Distinct kinds, not sighting odds. Hours are game clock hours, inclusive. A condition the "
                          "catalogue does not list counts as no limit. Unknown means unmarked. Check access in game."}
    if checks:
        result["check_only"] = {"needed": len(checks & needed), "unknown": len(checks - needed),
                                "names": sorted(names[key] for key in checks)[:5],
                                "reason": "Unreadable windows or an exact changeover hour. Excluded from the counts."}
    if islets_only:
        result["only_on_starsea_islets"] = {
            "needed": len(islets_only & needed), "unknown": len(islets_only - needed),
            "names": sorted(names[key] for key in (islets_only & needed or islets_only))[:5],
            "next": "Islets differ. Use plan_starsea_voyage with want."}
    if asked["region"] == "starsea":
        result["islets"] = "Each islet has its own list. Use plan_starsea_voyage to choose one."
    if not spots:
        result["message"] = "No shared spot fits. Check conditions or use the creature list for individual windows."
    return result


def next_season(season: str) -> str:
    order = get_args(Season)
    return order[(order.index(season) + 1) % len(order)]


def gone_after(rules, season: str) -> bool:
    """Whether every readable window is in named seasons that include this one and never the next.

    A window that names no season is open all year. One that cannot be read never counts as leaving."""
    if not isinstance(rules, list) or not rules or not all(isinstance(rule, dict) for rule in rules):
        return False
    listed = [_season_names(rule.get("seasons")) for rule in rules]
    if not all(listed):
        return False
    seasons = set().union(*listed)
    return season in seasons and next_season(season) not in seasons


async def leaving_with(season: str | None, language: str) -> dict:
    """Name the creatures the public table lists in this season and in no window of the next one."""
    season = "autumn" if (season or "").casefold() == "fall" else (season or "").casefold()
    if season not in get_args(Season):
        return {}
    source = await catalogue.fetch("/critter", langs="eng" if language == "eng" else f"{language},eng")
    if source["status"] != "ok" or not isinstance(source["data"], list):
        return {"creatures_leaving": {"after": season, "meaning": "The creature table could not be read, so what leaves is unknown."}}
    following = next_season(season)
    leaving = defaultdict(list)
    for row in source["data"]:
        if isinstance(row, dict) and gone_after(row.get("spawn"), season) \
                and (name := catalogue.localized(row.get("name"), language)):
            leaving[CATEGORY_KIND.get(row.get("category"), "other")].append(name)
    count = sum(map(len, leaving.values()))
    return {"creatures_leaving": {"after": season, "count": count, **{kind: sorted(names) for kind, names in leaving.items()},
            "meaning": f"Listed for {season} and for no part of {following}. find_what_to_catch with gone_next_season says where and when. "
                       "With the planet and skip_ones_i_have it leaves out the ones already recorded." if count else f"No listed creature leaves when {season} ends."}}


async def catchable(kind: Kind | None, habitat: Habitat | None, region: Region | None, season: SeasonChoice | None,
                    hour: int | None, weather: Weather | None, language: str, *, limit: int = PAGE, offset: int = 0,
                    skip_have: bool = False, best_paid_first: bool = False, collection: list[dict] | None = None,
                    donations: list[dict] | None = None, same_spot: bool = False, home: galaxy.Home = galaxy.Home(),
                    current_hour: int | None = None, gift_context: gift_finder.CatchGiftContext | None = None,
                    gone_next_season: bool = False) -> dict[str, Any]:
    """List catchable creatures for the asked conditions. Pass the player's saved rows to tell what is new to them.

    Ordinary catch questions read the public creature table. Marks never leave this host. Catalogue descriptions and trivia can
    contain the answer to a sighting mystery, so only the catch notes (shadow size, difficulty, islets, exhibit) are
    kept, and this list takes no description of what the player saw. Gift questions compare the matching creatures
    with public Neighbor preferences before paging."""
    langs = "eng" if language == "eng" else f"{language},eng"
    season, basis = await resolve_season(season)
    source = await catalogue.fetch("/critter", langs=langs)
    source["season_basis"] = basis
    home = galaxy.for_region(region, home)
    if region != "starsea":
        source["galaxy_basis"] = home.note()
    region = region or home.region
    asked = {"kind": kind, "habitat": habitat, "region": region, "season": season, "planet_hour": hour, "weather": weather}
    source["asked"] = asked
    if source["status"] != "ok":
        return source
    rows = source.pop("data")
    if not isinstance(rows, list):
        return {**source, "status": "source_schema_changed"}

    result = from_table(rows, source, asked, language, limit=len(rows) if gift_context else limit,
                        offset=0 if gift_context else offset, skip_have=skip_have, best_paid_first=best_paid_first,
                        collection=collection, donations=donations, same_spot=same_spot, home=home, current_hour=current_hour,
                        gone_next_season=gone_next_season)
    if gift_context is not None and not same_spot:
        catches = result["creatures"]
        if catches:
            result["gift_reference"] = await gift_finder.add_catch_recipients(catches, rows, language, gift_context)
            if result["gift_reference"]["status"] == "ok":
                catches.sort(key=gift_finder.catch_gift_order)
        page = catches[offset:offset + limit]
        end = offset + len(page)
        result.update(creatures=page, next_offset=end if end < len(catches) else None)
    return result


async def catch_and_give(kind: Kind | None, habitat: Habitat | None, region: Region | None, season: SeasonChoice | None,
                         planet_hour: Hour | Literal["now"], weather: Weather | None, language: str,
                         *, home: galaxy.Home, server: str | None, gifts: gift_finder.CatchGiftContext,
                         limit: int, offset: int) -> dict:
    """Find gift recipients before paging the matching catches. Use the same windows as an ordinary catch query."""
    hour, clock, ask = resolve_now(planet_hour, server)
    if ask:
        return ask
    result = await catchable(kind, habitat, region, season, hour, weather, language, home=home,
                             gift_context=gifts, limit=limit, offset=offset)
    return {**result, **clock}


def from_table(rows: list, source: dict, asked: dict, language: str, *, limit: int, offset: int = 0,
               skip_have: bool = False, best_paid_first: bool = False, collection: list | None = None,
               donations: list | None = None, same_spot: bool = False, home: galaxy.Home = galaxy.Home(),
               current_hour: int | None = None, gone_next_season: bool = False) -> dict:
    """Apply the same window and mark checks to a whole creature table already read for another plan.

    current_hour marks what is not out at the moment and leaves the list whole."""
    kind, habitat, region = asked.get("kind"), asked.get("habitat"), asked.get("region")
    season, hour, weather = asked.get("season"), asked.get("planet_hour"), asked.get("weather")
    creatures = [row for row in rows if isinstance(row, dict) and row.get("kind") == "critter"
                 and isinstance(row.get("id"), str) and PUBLIC_ID.fullmatch(row["id"])]
    marks = unmatched = None
    if collection is not None or donations is not None:
        marks, unmatched = player_marks(creatures, language, collection or [], donations or [])
    conditions = any(value is not None for value in (region, season, hour, weather))
    found = []
    candidates = []
    away, islets = [], []
    other = galaxy.REGIONS.get(home.other)
    for row in creatures:
        if kind is not None and CATEGORY_KIND.get(row.get("category")) != kind:
            continue
        if habitat is not None and row.get("habitat") != habitat:
            continue
        rules = row["spawn"] if isinstance(row.get("spawn"), list) else []
        if gone_next_season and season and not gone_after(rules, season):
            continue
        fit = creature_fit(rules, region, season, hour, weather) if conditions else None
        if conditions and fit is None:
            evidence = (marks or {}).get(row["id"])
            if skip_have and mark_status(evidence) in ("donated", "discovered"):
                continue
            if same_spot and _spot_status(evidence) == "done":
                continue
            if other and hunting.only_in(rules, "planetoid." + other) and creature_fit(rules, other, season, hour, weather):
                away.append(catalogue.localized(row.get("name"), language) or row["id"])
            elif other and hunting.only_in(rules, "planetoid.starsea") and creature_fit(
                    rules, "starsea", season, hour, weather):
                islets.append(row["id"])
            continue
        if same_spot:
            candidates.append(row)
        else:
            found.append(_row(row, language, fit, rules, special_to(rules, season, hour, weather), marks))
            if (hour is not None or weather) and (needs := also_needed(rules, region, season, hour, weather)):
                found[-1]["also_needs"] = needs
            if hour is None and current_hour is not None and creature_fit(rules, region, season, current_hour, weather) is None:
                found[-1]["out_now"] = False

    if away:
        source["other_galaxy"] = home.elsewhere(away)
    if islets:
        source["islets_only"] = f"{len(islets)} only on Starsea islets. Use plan_starsea_voyage to choose one."
    if gone_next_season:
        source["gone_next_season"] = {"after": season} if season else "Name the season. Nothing was left out."
    if same_spot:
        result = {**source, "asked": asked, "catalogue": "Miracle Parade",
                  **shared_spots(candidates, asked, marks or {}, language, limit, offset)}
        if unmatched:
            result["unmatched_creature_notes"] = unmatched
        return result

    result = {**source, "asked": asked, "matching": len(found),
              "by_kind": dict(Counter(row["kind"] for row in found))}
    if conditions:
        result["by_fit"] = dict(Counter(row["fit"] for row in found))
        if season is not None:
            result["only_in_asked_season"] = sum("only_in_asked_season" in row for row in found)
        if hour is not None:
            result["only_at_certain_hours"] = sum("only_at_certain_hours" in row for row in found)
        if weather is not None:
            result["only_in_asked_weather"] = sum("only_in_asked_weather" in row for row in found)
    if marks is not None:
        result["you_have"] = dict(Counter(row["you"]["status"] for row in found))
        if unmatched:
            result["unmatched_creature_notes"] = unmatched
        if skip_have:
            found = [row for row in found if row["you"]["status"] not in ("donated", "discovered")]
            result["listed_without_ones_you_have"] = len(found)
    elif skip_have:
        result["skip_ones_i_have"] = "Name a planet to hide what the player already has. Nothing was hidden."
    # Weather is the player's rarest chance, then the hour. Both only matter first when the season runs out.
    fleeting = {row["id"]: [all(window[limit] for window in row["windows"]) for limit in ("weather", "hours")]
                for row in found if gone_next_season and season and row.get("windows")}
    # Rank comparable prices before listings with unconfirmed conditions or an unknown price.
    found.sort(key=lambda row: ((row.get("fit") == "unconfirmed", -row.get("sell_price", -1)) if best_paid_first else (),
                                not (not best_paid_first and row.get("fit") != "unconfirmed"
                                     and row.get("you", {}).get("status") == "new_to_you"),
                                FIT_ORDER[row["fit"]] if "fit" in row else 0,
                                STATUS_ORDER[row["you"]["status"]] if "you" in row else 0,
                                [not limited for limited in fleeting.get(row["id"], ())],
                                -sum(weight for name, weight in SPECIAL.items() if name in row), row["name"] or row["id"]))
    page = found[offset:offset + limit]
    end = offset + len(page)
    result.update(creatures=page, next_offset=end if end < len(found) else None)
    if best_paid_first:
        unpriced = [row["name"] or row["id"] for row in found if "sell_price" not in row]
        result.update(ranked_by="normal_shop_price", price_basis="Listed normal shop price in Dough for a one-star catch.",
                      unknown_prices={"count": len(unpriced), "examples": unpriced[:3]})
    result["coverage"] = (
        "Public catalogue listings of where and when each creature can appear. 'listed' means a listed window includes "
        "what you asked, 'open' means the catalogue lists no limit on it, 'unconfirmed' means the listing could not be "
        "compared. Changeover hours stay unconfirmed. Confirm local conditions and access in game. "
        + ("Marks come from this planet's saved discoveries and donation reports; a creature without a mark is unknown, "
           "and Omnidex totals cannot identify one. " if marks is not None else
           "Without a planet nothing is known about what the player already has. ")
        + "This answers what can be caught. To name one from its looks use identify_what_i_found. For a hint before "
          "any names use narrow_creature_sighting.")
    return result


OPEN_HUNT = 5
CHANCES = {"only_in_asked_weather": "come out only in this weather", "only_at_certain_hours": "come out only at certain hours, and this is one of them",
           "only_in_asked_season": "come out only in this season"}


async def open_hunt(suggestions: list[dict], report: Outing, language: str, collection: list[dict], donations: list[dict], home: galaxy.Home = galaxy.Home()) -> dict:
    """Name creatures worth looking for right now when the player wants none in particular.

    A reported rain or hour passes, so an empty wanted list must not end the answer."""
    if all(value is None for value in (report.season, report.weather, report.planet_hour)):
        return {}
    region = (report.biome or "").removeprefix("planetoid.")
    found = await catchable(None, None, region if region in get_args(Region) else None,
                            report.season, report.planet_hour, report.weather, language,
                            limit=OPEN_HUNT, skip_have=True, collection=collection, donations=donations, home=home)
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
    return {"open_hunt": {**{key: found[key] for key in ("asked", "observed_at", "matching", "coverage", "galaxy_basis", "other_galaxy", "islets_only") if key in found},
                          "creatures": creatures, "more": "find_what_to_catch"}}
