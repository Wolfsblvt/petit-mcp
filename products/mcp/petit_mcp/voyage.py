"""Plan a Starsea trip from the player's departure screen and public catalogue."""

import asyncio
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, StringConstraints

from . import before_reset, catalogue, catching, galaxy, gathering, hunting, ingredient_groups, ingredients, recipes, reference_tables, snowfall
from .visits import GiftReports

PREPARATION = "https://tooltip.gg/petit-planet/guides/starsea-travel/"
ANCHOR_GUIDE = "https://miracleparade.com/guides/star-anchors"
ANCHOR_CAPACITY = 10
MAP = "https://miracleparade.com/starsea"
SKILLS = catalogue.BASE + "/datasets/voyage-companions?langs=eng"
SNOWFALL_ZONE = "season-of-snowfall-h84"
FIRST_ISLETS = "From the start"
LATER_ISLETS = "After landing on 8 different Islets"
SKILL_FOR_KIND = {
    "Ore": "mining", "Crop": "harvesting", "Insect": "bug-catching", "Shore-Dweller": "beachcombing",
    "Freshwater Fish": "fishing", "Saltwater Fish": "fishing", "Freshwater and Saltwater Fish": "fishing",
}
HOME_TREES = {"planetoid." + key: name for name, key in galaxy.REGIONS.items()}
OTHER_LEADS = 8

Skill = Literal["mining", "woodcutting", "fishing", "bug-catching", "beachcombing", "harvesting"]
Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=120)]
Count = Annotated[int, Field(ge=0, strict=True)]


class Report(BaseModel):
    """Only supplied facts describe the player. A missing list leaves availability unknown."""

    model_config = ConfigDict(extra="forbid")
    voyage_unlocked: StrictBool | None = None
    anchors: Count | None = None
    planned_landings: Annotated[int, Field(ge=1, strict=True)] = 1
    zone: Name | None = None
    destination: Name | None = None
    dockable_islets: list[Name] | None = None
    distinct_landings: Count | None = None
    companions: list[Name] | None = None
    skill: Skill | None = None
    observed_at: AwareDatetime | None = None
    want: list[Name] | None = None
    craft: Name | None = None
    season: hunting.Season | None = None
    weather: hunting.Weather | None = None
    planet_hour: catching.HourWord | None = None
    game_server: before_reset.GameServer | None = None


DESCRIPTION = (
    "Which islet is worth visiting tonight and what should I bring? Pick a Starsea trip from this planet's "
    "wanted creatures, not-donated marks and open goals, or just what the player says. Use report.want for "
    "creatures or materials, craft for a dish or craft name, and planet_hour (tonight = 22, now uses the selected planet's server or report.game_server), season and weather "
    "when known. Give the reported voyage unlock, anchors, chart, selectable crew and capture time. "
    "Use galaxy for a one-question choice when checking wood and trees. "
    "For a specific islet, resource, creature or Neighbor use destination. Check access before spending. "
    "One anchor per docking, listed finds are leads. Read only.")


@dataclass
class Journal:
    """Only records from the selected planet and the player's open goals."""

    collection: list[dict]
    donations: list[dict]
    goals: list[dict]
    counts: list[dict]
    gifts: GiftReports | None = None


def at_server_hour(report: Report, planet_server: str | None) -> tuple[Report, dict, dict | None]:
    """Put the server's hour in place of a reported “now”. A game server named in the report comes first."""
    hour, clock, ask = catching.resolve_now(report.planet_hour, report.game_server or planet_server)
    return report.model_copy(update={"planet_hour": hour}), clock, ask


def _islets(data: dict, report: Report, now: datetime) -> list[dict]:
    sections = {section["id"]: section["title"] for section in data.get("sections", [])}
    english_zones = {section["id"]: section.get("english", section["title"]) for section in data.get("sections", [])}
    zone = catalogue.name_key(report.zone)
    dockable = {catalogue.name_key(name) for name in report.dockable_islets or []}
    candidates = []
    for row in data.get("entries", []):
        fields = row["fields"]
        names = row.get("names", {})
        name, section = fields.get("islet"), row["section"]
        if not isinstance(name, str) or not name:
            continue
        is_encounter = section == "encounters"
        english = catalogue.localized(names.get("islet"), "eng") or name
        zone_title = fields.get("zone") if is_encounter else sections.get(section)
        if is_encounter and zone_title:
            section = next((key for key, title in sections.items() if title == zone_title or
                            english_zones[key] == catalogue.localized(names.get("zone"), "eng")), zone_title)
        if zone and zone not in {catalogue.name_key(section), catalogue.name_key(zone_title),
                                catalogue.name_key(english_zones.get(section))}:
            continue
        snowfall_zone = section == SNOWFALL_ZONE
        seasonal_encounter = snowfall_zone and is_encounter
        before_open = snowfall_zone and now < snowfall.START
        encounter_ended = seasonal_encounter and now >= snowfall.END
        if before_open or encounter_ended:
            if not (zone or report.destination):
                continue
            access = "season_upcoming" if before_open else "season_ended"
        elif {catalogue.name_key(name), catalogue.name_key(english)} & dockable:
            access = "reported_dockable"
        elif is_encounter:
            access = "check_encounter"
        elif ((catalogue.localized(names.get("unlock"), "eng") or fields.get("unlock")) == LATER_ISLETS and zone and
              report.distinct_landings is not None and report.distinct_landings < 8):
            access = "more_distinct_landings"
        else:
            access = "check_chart"
        candidates.append({
            "islet": name, "english": english, "zone": zone_title, "access": access,
            "kind": catalogue.localized(names.get("kind"), "eng") or fields.get("kind"),
            "listed_unlock": catalogue.localized(names.get("unlock"), "eng") or fields.get("unlock"),
            "tier_chances": fields.get("tiers"),
            "specialties": fields.get("specialties") or [], "creatures": fields.get("creatures") or [],
            "encounter_neighbors": fields.get("neighbor") or [],
            "season_ends_at": snowfall.END.isoformat() if seasonal_encounter else None,
            **({"snowfall_collection_title_ends_at": snowfall.END.isoformat()} if snowfall_zone else {}),
        })

    query = catalogue.name_key(report.destination)
    if query:
        exact = [row for row in candidates if query in {catalogue.name_key(row["islet"]), catalogue.name_key(row["english"])}]
        candidates = exact or [row for row in candidates if reference_tables.matches(
            [row[k] for k in ("islet", "kind", "specialties", "creatures", "encounter_neighbors")], query)]
    priorities = {"reported_dockable": 0, "check_chart": 1, "check_encounter": 2, "more_distinct_landings": 3,
                  "season_upcoming": 4, "season_ended": 4}
    return sorted(candidates, key=lambda row: (
        priorities[row["access"]],
        report.skill is not None and SKILL_FOR_KIND.get(row["kind"]) != report.skill,
        row["listed_unlock"] != FIRST_ISLETS, row["zone"] or "", row["islet"]))


def _crew(data: dict, skill: str | None, names: list[str] | None) -> dict:
    if not skill or data["status"] != "ok":
        return {"skill": skill, "matches": [], "suggested": [], "unmatched_reports": []}
    people: dict[str, dict] = {}
    aliases = {}
    for row in data.get("entries", []):
        fields = row["fields"]
        neighbors = fields.get("neighbor") or []
        if len(neighbors) != 1 or not neighbors[0].get("ref"):
            continue
        neighbor = neighbors[0]
        aliases[neighbor["ref"]] = catalogue.name_key(neighbor.get("english"))
        people[neighbor["ref"]] = {"name": neighbor["name"], "id": neighbor["ref"],
                                   "rating": catalogue.localized(row.get("names", {}).get(skill), "eng") or fields.get(skill)}
    confirmed, unknown = set(), []
    for name in names or []:
        key = catalogue.name_key(name)
        matched = {person_id for person_id, person in people.items()
                   if key in {catalogue.name_key(person["name"]), aliases[person_id], person_id}}
        if len(matched) == 1:
            confirmed.update(matched)
        else:
            unknown.append(name)
    ranks = {"Expert": 0, "Enthusiast": 1, "Weak": 3}
    matches = sorted((person for person_id, person in people.items()
                      if person_id in confirmed or names is None and person["rating"] in {"Expert", "Enthusiast"}),
                     key=lambda person: (ranks.get(person["rating"], 2), person["name"]))
    suggested = [person for person in matches if person["rating"] in {"Expert", "Enthusiast"}][:2]
    return {"skill": skill, "matches": matches, "suggested": suggested,
            "availability": "reported_choices" if names is not None else "catalogue_examples",
            "unmatched_reports": unknown}


def _departure(report: Report, shortfall: int | None, assessment: dict | None) -> list[dict]:
    checks = []
    if report.voyage_unlocked is False:
        checks.append({"status": "unlock_voyage", "action": "Follow Travel Preparations with Elsasani and check the Starboat at the Planet Station. Check for the two free introductory anchors before buying any."})
    elif report.voyage_unlocked is None:
        checks.append({"status": "check_voyage_unlock", "action": "Open the Starboat with Elsasani and check whether you can depart."})
    if report.anchors is not None and report.anchors > ANCHOR_CAPACITY:
        checks.append({"status": "check_anchors", "action": "Recount your Star Anchors. The guide lists a bag limit of ten."})
    elif report.planned_landings > ANCHOR_CAPACITY:
        checks.append({"status": "split_departures", "action": "A bag holds ten Star Anchors. Plan another departure for the remaining landings and check the shop before sailing again."})
    elif shortfall:
        unit = "Star Anchor" if shortfall == 1 else "Star Anchors"
        action = f"Find {shortfall} more {unit} or plan fewer landings. Check today’s remaining stock at Loomix Mart."
        if shortfall > 3:
            action += " If you’ve claimed the introductory anchors, this takes more than one day of purchases."
        action += " The shop sells up to three per day at 300 Footprints each."
        checks.append({"status": "get_anchors", "action": action})
    elif shortfall is None:
        checks.append({"status": "check_anchors", "action": "Count your Star Anchors before setting out."})
    if assessment is None:
        checks.append({"status": "choose_destination", "action": "Choose an islet from the current chart or enter a destination or resource to find in the catalogue."})
    else:
        access, name = assessment["access"], assessment["islet"]
        actions = {
            "season_ended": "This Snowfall Neighbor encounter has ended. Ordinary Hexia H84 voyages remain possible.",
            "season_upcoming": "Wait for the published Snowfall window or choose another zone.",
            "more_distinct_landings": "Land on eight different islets for the published unlock, then recheck the chart.",
            "check_encounter": f"Look for {name} on this voyage’s chart. Encounters can change between trips.",
            "check_chart": f"Check whether you can dock at {name} on the current voyage chart.",
        }
        if access in actions:
            checks.append({"status": access, "action": actions[access]})
        elif not checks:
            checks.append({"status": "reported_ready", "action": f"Prepare to dock at {name}. Recheck the chart before spending an anchor."})
    if report.planned_landings > 1:
        checks.append({"status": "check_other_landings", "action": "Check the remaining stops on the chart before spending their anchors."})
    return checks


async def _needs(report: Report, journal: Journal, language: str, now: datetime, warnings: list[str]) -> dict:
    """Compare open goals and an optional one-off craft with the same dated bag."""
    needs = defaultdict(list)
    counts, future = ingredients.bag_counts_at(journal.counts, now)
    bag = {row["item_id"]: row for row in counts}
    for goal in journal.goals:
        if setup := goal.get("setup"):
            targets = Counter()
            for item in setup["requirements"]:
                if item.get("item_id"):
                    targets[item["item_id"]] += item["quantity"]
            for key, check in gathering.compare_counts(targets, bag, reports=journal.gifts, as_of=now).items():
                if check["needed"]:
                    needs[key].append({"goal": goal["title"], **check})

    batches = Counter()
    purposes = defaultdict(list)
    for goal in journal.goals:
        for slug, count in (goal.get("crafts") or {}).items():
            batches[slug] += count
            purposes[slug].append(goal["title"])
    if not batches and not report.craft:
        return needs
    if future:
        warnings.append("Check future-dated bag readings before relying on them.")
    langs = "eng" if language == "eng" else f"{language},eng"
    table = await catalogue.fetch("/recipe", langs=langs)
    if table["status"] != "ok" or not isinstance(table.get("data"), list):
        warnings.append("The recipe table was unavailable. Check ingredients in game.")
        return needs
    cards = {row["slug"]: row for row in table["data"] if isinstance(row, dict) and row.get("slug")}
    if report.craft:
        query = catalogue.name_key(report.craft)
        # Furniture designs carry a card label before the piece: "Inspo Card: Oak Shelf".
        found = [slug for slug, row in cards.items() if query in {slug, row.get("id"), *(
            form for name in catalogue.title_keys(row.get("name"), language) for form in (name, name.partition(":")[2].strip()))}]
        if len(found) == 1:
            batches.setdefault(found[0], 1)
        else:
            warnings.append("Give the exact dish or craft name or recipe slug to check its materials.")

    slots, sources = [], []
    for slug, count in batches.items():
        card = cards.get(slug)
        if not card:
            warnings.append(f"Check the recipe for {slug} in game.")
            continue
        requirements, _ = await recipes.card_requirements(card, count, language, whole_table=True,
                                                          listed=lambda item: True)
        if not requirements:
            warnings.append(f"Check the recipe for {slug} in game.")
        slots.extend(requirements)
        sources.extend([{"recipe": catalogue.localized(card.get("name"), language) or slug,
                         "goals": purposes[slug]}] * len(requirements))
    comparison = ingredients.compare_stock(slots, {key: row["quantity"] for key, row in bag.items()})
    unchecked = any(row["unrecorded_options"] or row["options_partial"] or row.get("other_fits")
                    for row in comparison["slots"])
    for slot, check, source in zip(slots, comparison["slots"], sources, strict=True):
        if not check["unfilled"]:
            continue
        options = [item["id"] for item in slot["alternatives"]]
        readings = [bag[key] for key in options if key in bag]
        # An unknown substitute in another slot may free the stack allocated there.
        uncertain = unchecked and not check["minimum_short_from_recorded_counts"]
        if journal.gifts and any(row["quantity"] and journal.gifts.after_count(
                row["item_id"], None, row["observed_at"]) for row in readings):
            uncertain = True
        for key in options:
            needs[key].append({**source, "slot": slot["label"], "recorded_counts": readings,
                               "check_bag": bool(uncertain), "unfilled": check["unfilled"]})
    return needs


async def _fill_creatures(targets: list[dict], creatures: list, language: str, warnings: list[str]) -> None:
    """Some map rows only give specialties. Join the separate islet directory by unique place name."""
    missing = [row for row in targets if not row["creatures"] and not row["encounter_neighbors"]]
    if not missing:
        return
    langs = "eng" if language == "eng" else f"{language},eng"
    table = await catalogue.fetch("/islet", langs=langs)
    if table["status"] != "ok" or not isinstance(table.get("data"), list):
        warnings.append("The islet creature directory was unavailable. Some catches may be missing.")
        return
    places = defaultdict(list)
    for row in table["data"]:
        if isinstance(row, dict) and row.get("kind") == "islet":
            for name in catalogue.title_keys(row.get("name"), language):
                places[name].append(row)
    directory = {row["id"]: row for row in creatures if isinstance(row, dict) and row.get("id")}
    for target in missing:
        matches = places[catalogue.name_key(target["english"])]
        if len(matches) != 1:
            continue
        for item in matches[0].get("creatures") or []:
            if not isinstance(item, dict) or not item.get("id"):
                continue
            key = item["id"]
            names = directory.get(key, item).get("name")
            target["creatures"].append({"ref": key, "name": catalogue.localized(names, language) or key,
                                        "english": catalogue.localized(names, "eng")})


def _creature_lead(row: dict, report: Report) -> dict:
    """Use only the islet windows. A mainland daytime rule cannot rescue a night catch."""
    rules = row.get("spawn") or []
    if not isinstance(rules, list):
        rules = []
    fit = catching.creature_fit(rules, "starsea", report.season, report.planet_hour, report.weather)
    windows = [window for window in catching.listed_windows(rules)
               if not window["regions"] or "Starsea" in window["regions"]]
    checks = [label for label, value, field in (
        ("in-game hour", report.planet_hour, "hours"), ("season", report.season, "seasons"),
        ("weather", report.weather, "weather")) if value is None and any(w[field] for w in windows)]
    seasons = {season for window in windows for season in window["seasons"] or []}
    leaving = (report.season if report.season and seasons == {report.season}
               and all(w["seasons"] for w in windows) and all(isinstance(rule, dict) for rule in rules) else None)
    return {"fit": fit[0] if fit else "outside", "windows": windows, "check": checks,
            **({"leaving_after": leaving} if leaving else {})}


async def _add_chopped(targets: list[dict], report: Report, needs: dict, language: str, warnings: list[str], home: galaxy.Home) -> set[str]:
    """Islets list trees. Join the wood, sap and fibre each tree drops, and return the asked names this explains."""
    langs = "eng" if language == "eng" else f"{language},eng"
    table = await catalogue.fetch("/forage", langs=langs)
    rows = [row for row in table.get("data") or [] if isinstance(row, dict) and row.get("id")] if table["status"] == "ok" else []
    trees = {catalogue.name_key(catalogue.localized(row.get("name"), "eng")): row for row in rows}
    asked = {catalogue.name_key(name) for name in report.want or []}
    explained = set()
    for row in rows:
        dropped = ingredient_groups.recipe_fact(row, "Dropped when chopping")
        names = catalogue.title_keys(row.get("name"), language) | {row["id"]}
        if not dropped or not (asked & names or row["id"] in needs):
            continue
        sources = galaxy.tree_names(dropped)
        name = catalogue.localized(row.get("name"), language) or row["id"]
        found = False
        for target in targets:
            tree = next((item for item in target["specialties"] if catalogue.name_key(item.get("english")) in sources), None)
            if tree:
                target["specialties"].append({"ref": row["id"], "name": name, "from": tree["name"],
                                              "english": catalogue.localized(row.get("name"), "eng")})
                found = True
        crafting = any(gap.get("goals") == [] for gap in needs.get(row["id"], []))
        if (asked & names or crafting) and not found:
            explained |= asked & names
            listed = ingredient_groups.recipe_fact(row, "Dropped when chopping", language)
            places = galaxy.tree_locations(trees, sources)
            where = HOME_TREES.get(next(iter(places))) if len(places) == 1 else None
            if home.name and "planetoid." + home.region in places:
                local = [catalogue.localized(trees[key]["name"], language) for key in sources
                         if "planetoid." + home.region in galaxy.locations(trees[key])]
                warnings.append(f"{name} · {home.note()}. Check {', '.join(local)} at home before spending an anchor.")
                continue
            if where and where == home.other:
                warnings.append(f"{name} drops when you chop {listed} in {where}. {home.note()}. {galaxy.TRAVEL}")
                continue
            warnings.append(f"{name} drops when you chop {listed}." + (f" The catalogue places these trees in the {where} galaxy." if where else "") +
                            " No islet here lists them, so look for one before you spend an anchor on it.")
    return explained


def _packing(kind: str | None, skill: str | None) -> str:
    tools = {"fishing": "fishing rod", "bug-catching": "bug net", "mining": "mattock",
             "woodcutting": "mattock", "harvesting": "room for crops", "beachcombing": "room for shore finds"}
    return tools.get(skill or SKILL_FOR_KIND.get(kind), "room for finds")


def _rank(targets: list[dict], report: Report, journal: Journal, needs: dict, creatures: list,
          language: str, warnings: list[str], explained: set[str]) -> dict:
    """Rank distinct leads within the chart, giving tonight's request priority over saved interests."""
    by_id = {row["id"]: row for row in creatures if isinstance(row, dict) and row.get("id")}
    for row in targets:
        for item in row["creatures"]:
            if key := item.get("ref") or item.get("itemId"):
                by_id.setdefault(key, {"id": key, "name": {language: item.get("name"), "eng": item.get("english")}})
    marks, unmatched = catching.player_marks(list(by_id.values()), language, journal.collection, journal.donations)
    if unmatched:
        warnings.append("Some wanted names could not be matched uniquely. Check the game name or ID.")
    wanted = {catalogue.name_key(name): name for name in report.want or []}
    names = defaultdict(set)
    for row in targets:
        for item in row["creatures"] + row["specialties"]:
            key = item.get("ref") or item.get("itemId")
            if key:
                for label in (item.get("name"), item.get("english"), key):
                    if label:
                        names[catalogue.name_key(label)].add(key)
    for key, row in by_id.items():
        for label in catalogue.title_keys(row.get("name"), language):
            names[label].add(key)
    explicit = {next(iter(names[name])) for name in wanted if len(names[name]) == 1}
    missing = [label for name, label in wanted.items() if len(names[name]) != 1 and name not in explained]
    if missing:
        warnings.append("Check the exact name or ID for: " + ", ".join(missing))
    outside = set()
    conditions = report.planet_hour is not None or report.season or report.weather
    ranked = []
    for row in targets:
        if row["access"] in {"season_ended", "season_upcoming", "more_distinct_landings"}:
            continue
        if report.dockable_islets is not None and row["access"] != "reported_dockable":
            continue
        leads = {}
        for item in row["creatures"] + row["specialties"]:
            key = item.get("ref") or item.get("itemId")
            if not key or key in leads:
                continue
            reasons = []
            if key in explicit:
                reasons.append("requested")
            evidence = marks.get(key, [])
            reasons.extend(mark["kind"] for mark in evidence)
            gaps = needs.get(key, [])
            if gaps:
                reasons.append("check_bag" if all(gap.get("check_bag") for gap in gaps) else "needed")
            # Someone after wood or a dish does not need the rest of the catch list.
            if not reasons and not report.destination and (wanted or report.craft or not (conditions and key in by_id)):
                continue
            lead = {"name": item.get("name") or key, "id": key, "reasons": reasons}
            if item.get("from"):
                lead["chop"] = item["from"]
            if evidence:
                lead["marks"] = evidence
            if gaps:
                lead["material_goals"] = gaps
            if key in by_id or key.startswith("critter."):
                lead.update(_creature_lead(by_id.get(key, {}), report))
                if lead["fit"] == "outside":
                    outside.add(lead["name"])
                    continue
            leads[key] = lead
        # A recorded gap is stronger than an unchecked alternative. Each item counts once.
        useful = [lead for lead in leads.values() if lead["reasons"] and lead["reasons"] != ["check_bag"]]
        score = (len(explicit & leads.keys()), sum("leaving_after" in lead for lead in leads.values()),
                 len(useful), sum(lead.get("fit") == "listed" for lead in leads.values()), len(leads))
        ranked.append((score, row, list(leads.values())))
    ranked.sort(key=lambda result: result[0], reverse=True)
    if outside:
        warnings.append("Outside the listed Starsea windows: " + ", ".join(sorted(outside)))
    if not ranked:
        return {"action": "Check the current chart for a dockable islet before spending an anchor."}
    if wanted and not ranked[0][0][0]:
        return {"action": "No available islet here matches your request. Check the chart or try another target."}
    choices = []
    for score, row, leads in ranked[:3]:
        if not leads and (wanted or report.craft or outside) and not report.destination:
            continue
        skill = report.skill or SKILL_FOR_KIND.get(row["kind"])
        reason = "Your targets" if any(lead["reasons"] for lead in leads) else "Listed specialties or creatures"
        if not leads and (items := row["specialties"] + row["creatures"]):
            reason = "Listed here: " + ", ".join(item["name"] for item in items[:2] if item.get("name"))
        if not leads and report.skill and SKILL_FOR_KIND.get(row["kind"]) == report.skill:
            reason = f"Listed {report.skill} stop"
        if not leads and not row["specialties"] and not row["creatures"]:
            reason = row["kind"] or "Check the encounter on the chart"
        # A whole fishing table would bury the answer. Keep every personal lead and the rarer windows.
        others = sorted((lead for lead in leads if not lead["reasons"]),
                        key=lambda lead: not any(w["hours"] or w["seasons"] or w["weather"] for w in lead.get("windows", [])))
        shown = [lead for lead in leads if lead["reasons"]] + others[:OTHER_LEADS]
        tools = [_packing(row["kind"], skill)]
        if any(lead.get("chop") for lead in shown) and "mattock" not in tools:
            tools = ["mattock", *(tool for tool in tools if tool != "room for finds")]
        choices.append({"islet": row["islet"], "access": row["access"], "reason": reason, "leads": shown,
                        **({"more_listed": more} if (more := len(leads) - len(shown)) else {}),
                        "bring": ["1 Star Anchor", *tools, "free bag space"],
                        "season_ends_at": row["season_ends_at"]})
    if not choices:
        return {"action": "No matching lead for these conditions. Check the chart or change the target."}
    return {"first": choices[0], "alternatives": choices[1:]}


async def plan(report: Report, *, at: datetime | None = None, language: str = "eng",
               journal: Journal | None = None, planet: ingredients.PlanetRole | None = None,
               choice: dict | None = None, home: galaxy.Home = galaxy.Home()) -> dict:
    """Use fixed public tables. Keep player names, inventory and chart reports on this service."""
    now = at or datetime.now(UTC)
    if report.observed_at and report.observed_at > now:
        raise ValueError("Use a past voyage observation time with a UTC offset or leave it unknown.")
    reported = report.model_dump(mode="json", exclude_none=True)
    season, season_basis = await catching.resolve_season(report.season)
    report = report.model_copy(update={"season": season})
    journal = journal or Journal([], [], [], [])
    warnings = []
    islets, companions, needs = await asyncio.gather(
        reference_tables.browse("islets", None, None, language, sys.maxsize, 0, keep_names=True),
        reference_tables.browse("voyage-companions", None, "skills", language, sys.maxsize, 0, keep_names=True),
        _needs(report, journal, language, now, warnings),
    )
    targets = _islets(islets, report, now)
    if report.destination and not targets:
        # A resource can come from a listed tree without appearing on the map itself.
        report = report.model_copy(update={"want": [*(report.want or []), report.destination], "destination": None})
        targets = _islets(islets, report, now)
    creatures = []
    creature_status = "not_requested"
    if targets and (journal.collection or journal.donations or report.want or report.craft or needs
                    or report.season or report.weather or report.planet_hour is not None):
        langs = "eng" if language == "eng" else f"{language},eng"
        table = await catalogue.fetch("/critter", langs=langs)
        creature_status = table["status"]
        if creature_status == "ok" and isinstance(table.get("data"), list):
            creatures = table["data"]
        else:
            warnings.append("Creature windows unavailable. Check hours, season and weather in game.")
        if journal.collection or journal.donations or report.want or report.craft:
            await _fill_creatures(targets, creatures, language, warnings)
    explained = await _add_chopped(targets, report, needs, language, warnings, home) if targets and (report.want or needs) else set()
    matched = len(targets)
    recommendation = _rank(targets, report, journal, needs, creatures, language, warnings, explained)
    first = recommendation.get("first")
    if first:
        order = [first["islet"], *(row["islet"] for row in recommendation["alternatives"])]
        targets.sort(key=lambda row: order.index(row["islet"]) if row["islet"] in order else len(order))
    assessment = targets[0] if targets and (first or report.destination) else None
    if assessment and not first and assessment["access"] == "reported_dockable":
        assessment = None
    if not report.destination:
        # The choice already carries the leads. Name what else lives there without repeating every record.
        targets = [{**row, "creatures": [item["name"] for item in row["creatures"]]} for row in targets[:3]]
    anchors = report.anchors
    valid_count = anchors is not None and anchors <= ANCHOR_CAPACITY
    shortfall = max(0, report.planned_landings - anchors) if valid_count else None
    return {"status": "ok", "player_report": reported, "galaxy_basis": home.note(), "season": season, "season_basis": season_basis,
            "planet": planet.model_dump() if planet else None, "planet_choice": choice,
            "recommendation": recommendation, "warnings": warnings,
            "anchor_budget": {"needed": report.planned_landings, "reported": anchors, "shortfall": shortfall,
                              "remaining_if_all_dock": anchors - report.planned_landings if valid_count and not shortfall else None},
            "checks": _departure(report, shortfall, assessment), "destination_matches": matched,
            "destinations": targets[:6], "crew_for": assessment["islet"] if assessment and report.skill is None else None,
            "crew": _crew(companions, report.skill or (SKILL_FOR_KIND.get(assessment["kind"]) if assessment else None),
                          report.companions),
            "reference": {"source": "Miracle Parade", "creatures": creature_status, "islets": islets["status"],
                          "companions": companions["status"], "map": MAP,
                          "skills": SKILLS, "voyage_preparation": PREPARATION, "anchor_guide": ANCHOR_GUIDE,
                          "anchor_rules_checked_on": "2026-12-28",
                          "snowfall_voyage_guide": "https://www.hoyolab.com/article/47743405?lang=en-us",
                          "anchor_price": "Loomix Mart sells up to three a day at 300 Footprints each, after the two free ones.", "snowfall_notice": snowfall.NOTICE},
            "coverage": "Listed catches and materials are leads. Unmarked creatures and uncounted stacks are unknown. "
                        "Allow one Star Anchor per docking, including a return to the same islet. Published tiers describe "
                        "islet variants, not drop or sighting odds. Destination and crew access depend on the reported chart and the game. "
                        "Ordinary Hexia H84 voyages can continue after Snowfall. The Snow-Defying Explorer title requires "
                        "all 48 Snowfall creatures before the season ends. Seasonal Neighbor move-in has separate encounter "
                        "and Bond requirements."}
