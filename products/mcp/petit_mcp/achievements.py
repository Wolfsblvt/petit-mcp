"""Compare individual achievement ladders with dated counts or a one-call report."""

from collections import defaultdict
from datetime import UTC, datetime

from . import catalogue, catching, progress, recipe_book

PATH = "/datasets/achievements"
COVERAGE = "HoYoLAB and the companion cannot see completed achievements. Check the game for earned tiers."
OMNIDEX, HOME = "Omnidex collection reaches", "Reach a Home Rating of"
COUNTERS = {HOME: "record_card.home_rating", OMNIDEX: "omnidex.collected"}
DONATIONS = {"fish": "Donate Fish", "bug": "Donate Insects", "shore": "Donate Shore-Dwellers"}
RECIPES = "Discover more recipes"
DESCRIPTION = ("Which achievements am I close to? Find easy tiers for tonight, or ask by name or goal "
               "(Bug Wrangler, Dye furniture). Give count for this call only. Omit query for a shortlist. Check unknowns in game.")


def ladders(table: dict) -> dict:
    """Keep distinct names on the same goal. English labels join translated rows to local counters."""
    groups = defaultdict(list)
    for section in table["sections"]:
        for row in section["rows"]:
            name, goal = row["name"]["eng"], row["goal"]["eng"]
            if not all(isinstance(s, str) and s.strip() for s in (name, goal)):
                raise ValueError("Missing achievement label")
            if not all(type(row[key]) is int and row[key] > 0 for key in ("count", "tier", "points")):
                raise ValueError("Invalid achievement tier")
            groups[name, goal].append(row)
    for rows in groups.values():
        rows.sort(key=lambda row: row["count"])
    return groups


def matches(groups: dict, query: str | None, language: str) -> dict:
    if query is None:
        return groups
    key = catalogue.name_key(query)
    exact, partial = {}, {}
    for pair, rows in groups.items():
        labels = {catalogue.name_key(row[field].get(lang)) for row in rows
                  for field in ("name", "goal") for lang in ("eng", language)}
        if key in labels:
            exact[pair] = rows
        elif any(key in label for label in labels):
            partial[pair] = rows
    return exact or partial


def observed_counts(readings: list[dict], recipes: dict) -> dict:
    counts = {}
    now = datetime.now(UTC)
    for reading in readings:
        if recipe_book.instant(reading["observed_at"]) > now:
            continue
        values = progress.counters(reading["facts"])
        for goal, field in COUNTERS.items():
            if field in values and goal not in counts:
                counts[goal] = {"count": values[field], "source": reading.get("reported_source") or reading["source"],
                                "observed_at": reading["observed_at"]}
        if len(counts) == len(COUNTERS):
            break
    learned = []
    for fact in recipes.values():
        if fact["state"] == "discovered":
            dates = [row["observed_at"] for key, row in fact.items() if key in ("recipe_book", "collection")
                     and recipe_book.instant(row["observed_at"]) <= now
                     and (row.get("mark") == "learned" or row.get("state") == "discovered")]
            if dates:
                learned.append(max(dates, key=recipe_book.instant))
    if learned:
        counts[RECIPES] = {"at_least": len(learned), "source": "Saved learned recipes",
                           "observed_at": max(learned, key=recipe_book.instant)}
    return counts


async def donation_counts(entries: list[dict]) -> dict:
    """Gallery marks are per creature ID. Only a public kind can place one in a donation goal."""
    if not entries:
        return {}
    reference = await catalogue.fetch("/critter", langs="eng")
    rows = reference.get("data")
    if not isinstance(rows, list):
        return {}
    kinds = {row.get("id"): catching.CATEGORY_KIND.get(row.get("category")) for row in rows
             if isinstance(row, dict) and isinstance(row.get("id"), str) and row.get("kind") == "critter"}
    dates = defaultdict(list)
    now = datetime.now(UTC)
    for entry in entries:
        kind = kinds.get(entry["creature_id"])
        if kind and recipe_book.instant(entry["observed_at"]) <= now:
            dates[kind].append(entry["observed_at"])
    return {DONATIONS[kind]: {"at_least": len(stamps), "source": "Saved Gallery donations",
                              "observed_at": max(stamps, key=recipe_book.instant)} for kind, stamps in dates.items()}


def milestone(row: dict) -> dict:
    return {"tier": row["tier"], "threshold": row["count"], "points": row["points"]}


def compare(rows: list[dict], evidence: dict, language: str, later: bool = False) -> dict:
    first = rows[0]
    result = {field: catalogue.localized(first[field], language) for field in ("name", "goal")}
    if not evidence:
        # A named goal lists every tier, so the player can compare the count shown in game.
        more = {"later": [milestone(row) for row in rows[1:]]} if later else {}
        return {**result, "first": milestone(first), **more, "remaining": None}
    current = evidence.get("count", evidence.get("at_least"))
    result["evidence"] = evidence
    reached = [row for row in rows if row["count"] <= current]
    if reached:
        result["check_in_game"] = milestone(reached[-1])
    if len(reached) < len(rows):
        following = rows[len(reached)]
        result["next"] = milestone(following)
        gap = following["count"] - current
        result["at_most_remaining" if "at_least" in evidence else "remaining"] = gap
    return result


def priority(item: dict) -> tuple:
    if item.get("remaining") is not None:
        return (0, item["remaining"], -item["next"]["points"])
    if "at_most_remaining" in item:
        return (1, item["at_most_remaining"], -item["next"]["points"])
    if "first" in item:
        # Points follow difficulty. One legendary catch pays 1,000, two gifts to Neighbors pay 100.
        return (2, item["first"]["points"], item["first"]["threshold"])
    return (3, 0, 0)


async def plan(query, count, language, load_evidence):
    """Fetch the whole public table. No player-selected name, ID or count enters a request."""
    langs = "eng" if language == "eng" else f"{language},eng"
    source = (await catalogue.fetch(PATH, langs=langs)).copy()
    table = source.pop("data", None)
    answer = {**source, "catalogue": "Miracle Parade", "reference_url": "https://miracleparade.com/data/achievements",
              "coverage": COVERAGE}
    if source["status"] != "ok":
        return answer
    try:
        groups = ladders(table)
        if not groups:
            raise ValueError("Empty table")
        selected = matches(groups, query, language)
    except (KeyError, TypeError, ValueError, AttributeError):
        return {**answer, "status": "source_schema_changed"}
    if not selected:
        return {**answer, "status": "no_matches"}
    goals = {goal for _, goal in selected}
    if count is not None and not query:
        return {**answer, "status": "choose_goal", "hint": "Which goal does this count describe?"}
    if count is not None and len(goals) != 1:
        return {**answer, "status": "choose_goal", "goals": list(dict.fromkeys(
            catalogue.localized(rows[0]["goal"], language) for rows in selected.values()))}
    if count is not None:
        evidence = {next(iter(goals)): {"count": count, "source": "Player report for this answer"}}
    elif goals.intersection((*COUNTERS, RECIPES, *DONATIONS.values())):
        evidence, choice = await load_evidence(goals)
        if choice:
            answer["planet_choice"] = choice
    else:
        evidence = {}
    named = bool(query) and len(goals) == 1
    results = sorted((compare(rows, evidence.get(goal), language, named) for (_, goal), rows in selected.items()), key=priority)
    if not query:
        results = results[:5]
    elif len(goals) > 1 and len(results) > 5:
        answer["total_matches"] = len(results)
        answer["hint"] = "Give a more specific name or goal to narrow the results."
        results = results[:5]
    if any("first" in row for row in results):
        answer["count_hint"] = "First tiers are ideas to check. Give a count for a named goal to calculate its gap."
    return {**answer, "achievements": results}
