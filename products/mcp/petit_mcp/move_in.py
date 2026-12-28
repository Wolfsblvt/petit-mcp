"""Compare the public move-in roster with one planet's last display and the player's priorities."""

import asyncio
from collections import defaultdict
from datetime import UTC, datetime
from typing import Annotated, Literal, get_args

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, PastDatetime

from . import catalogue, farming, neighbor_reports, reference_tables, snowfall, visits
from .galaxy import Galaxy, Home
from .collection import Name
from .ingredients import ItemCount

DESCRIPTION = ("Who should I invite to move in next? Compare all Neighbors, even without a planet. "
               "Start with the permanent choice and ask the player to decide. Give their galaxy, "
               "favorite or desired perk, and only Bond levels and encounters they report in game. "
               "A missing name on the last Card leaves residency unknown. Never infer Bond from favor.")
WARNING = ("Treat moving in as permanent. Slots are limited and players know no way to ask a Neighbor "
           "to leave. Check Starcove and a free slot in game before choosing. The decision is yours.")
GUIDE = "https://miracleparade.com/guides/inviting-neighbors"
MOVE_IN_BOND = 3
# The invitation guide describes the starting residents as player reports.
STARTERS = {"Yunguo": "Either galaxy", "Isaki": "Hexia", "Msafiri": "Taffeh"}


class Progress(BaseModel):
    """What the player saw in Starcove, independent of the Planet Card's favor field."""

    model_config = ConfigDict(extra="forbid")
    neighbor: Name
    bond_level: ItemCount | None = None
    starsea_encounters: ItemCount | None = None
    observed_at: Annotated[AwareDatetime, PastDatetime] | None = None


Reports = Annotated[list[Progress], Field(max_length=50)]


def by_neighbor(table: dict, section: str) -> dict:
    """Group public table rows by Neighbor reference, independent of display language."""
    grouped = defaultdict(list)
    for row in farming.rows(table, section):
        for person in farming.named(row.get("neighbor"), "eng"):
            if isinstance(person.get("ref"), str):
                grouped[person["ref"]].append(row)
    return grouped


def _house(row: dict, costs: list, shops: dict, language: str) -> dict:
    request = catalogue.field_value(row, "houseRequest") or {}
    if not isinstance(request, dict):
        request = {}
    category = request.get("category") or {}
    house = {"prepare": catalogue.localized(category.get("prepare"), language) if isinstance(category, dict) else None,
             "quest": catalogue.localized(request.get("questName"), language)}
    if request.get("confidence") == "conflict":
        house["check_in_game"] = True
    buy = request.get("buy")
    if isinstance(buy, dict) and isinstance(entity := buy.get("entity"), dict):
        item = entity.get("id")
        if isinstance(item, str) and item in shops:
            offer = shops[item]
            house["example_purchase"] = {"name": offer.name, "price": offer.price, "currency": offer.display_currency,
                                         "shop": offer.title, "restocks": offer.restocks}
    if request.get("note"):
        house["note"] = catalogue.localized(request["note"], language)
    if costs:
        house["co_build"] = [{
            "house": step.get("house"), "step": step.get("step"),
            "action": catalogue.localized(step.get("action"), language),
            "cost": [f"{item['qty']} × {item['name']}" for item in farming.named(step.get("cost"), language)
                     if item.get("qty") and item["name"]] or None,
        } for step in costs]
    return house


def _benefits(row: dict, perks: list, gifts: list, language: str) -> dict:
    extra = row.get("extra")
    facts = {}
    if isinstance(extra, list):
        for item in extra:
            if isinstance(item, dict) and isinstance(label := catalogue.localized(item.get("label"), "eng"), str):
                facts[label] = catalogue.localized(item.get("value"), language)
    benefits = {"voyage_skills": facts.get("Voyage skills"), "perks": [
        {"level": perk.get("level"), "name": catalogue.localized(perk.get("perk"), language),
         "effect": catalogue.localized(perk.get("effect"), language)} for perk in perks]}
    for gift in gifts:
        for kind in ("outfit", "recipe"):
            if items := farming.named(gift.get(kind), language):
                benefits[f"bff_{kind}"] = items[0]["name"]
    return benefits


def _season(report: Progress | None, name: str, now: datetime) -> dict:
    """The season deadline and the ordinary move-in button have different thresholds."""
    progress = snowfall.Invitation(neighbor=name, bond_level=report.bond_level if report else None,
                                   starsea_encounters=report.starsea_encounters if report else None,
                                   observed_at=report.observed_at if report else None)
    check = snowfall.invitation_move(progress, now)["snowfall_invitation"]
    return {"season": "Season of Snowfall", "zone": "Hexia H84", "status": check["status"],
            "encounters_missing": check["encounters_missing_at_reading"],
            "bond_levels_missing": check["bond_levels_missing_at_reading"]}


def _priority(candidate: dict, galaxy: str | None) -> tuple:
    """Prefer a documented short path. Unknown progress never counts as zero work."""
    gap = candidate["bond_levels_missing"]
    season = candidate.get("seasonal_gate")
    blocked = season is not None and season["status"] != "requirements_reported_met"
    other_map = bool(galaxy and candidate["galaxy"] and candidate["galaxy"] != galaxy)
    starter = candidate.get("reported_starter")
    likely_present = starter == "Either galaxy" or bool(galaxy and starter == galaxy)
    return (blocked, gap is None, gap, likely_present, other_map)


def _suggest(candidates: list, favorite: str | None, perk: str | None, galaxy: str | None) -> dict:
    options = [row for row in candidates if row["residency"] != "seen_on_card"]
    if favorite:
        chosen = next((row for row in candidates if row.get("favorite")), None)
        if not chosen:
            return {"reason": "Check the name against the move-in list."}
        if chosen["residency"] == "seen_on_card":
            return {"name": chosen["name"], "reason": "Your favorite appeared on the Card. Check their status in Starcove."}
        return {"name": chosen["name"], "reason": "Your favorite. Check their route and keep a slot for them if you like."}
    if perk:
        options = [row for row in options if row.get("perk_matches")]
        if not options:
            return {"reason": "No matching perk among the other Neighbors. Try a skill or a shorter perk name."}
    if not options:
        return {"reason": "Check the current residents in Starcove."}
    if galaxy:
        nearby = [row for row in options if row["galaxy"] in (None, galaxy)]
        options = nearby or options
    best = min(options, key=lambda row: _priority(row, galaxy))
    priority = _priority(best, galaxy)
    if perk:
        reason = "Matches your interest. Check the perk level separately from the move-in level."
    elif best["bond_levels_missing"] is not None and not priority[0]:
        reason = "Fewest Bond levels left among the reported routes with no outstanding seasonal check."
    else:
        letters = [row["name"] for row in options if row.get("letter_route")
                   and (not galaxy or row["galaxy"] in (None, galaxy))]
        if letters:
            return {"names": letters, "reason": "Check PuffPost for a letter that starts a Memo. "
                    "These routes can begin without a voyage. Check Starcove for unsettled contacts and compare Bond."}
        reason = "Check Starcove for unsettled contacts first. Compare their Bond and the meeting routes before choosing."
    return {"names": [row["name"] for row in options if _priority(row, galaxy) == priority],
            "reason": reason}


async def plan(roster: dict, language: str, galaxy: str | None, favorite: str | None, perk: str | None,
               progress: list[Progress] | None, *, saved: list[dict] = ()) -> dict:
    """Read fixed public tables, then compare names and progress entirely on the server."""
    langs = language if language == "eng" else f"{language},eng"
    paths = ("/neighbor", "/datasets/friendship", "/datasets/bond-levels")
    *references, shop_reading = await asyncio.gather(*(catalogue.fetch(path, langs=langs) for path in paths),
                                                     reference_tables.read_shops(language))
    sources = {path: {key: value for key, value in ref.items() if key != "data"}
               for path, ref in zip(paths, references, strict=True)}
    sources["/datasets/shops"], listings = shop_reading
    shops = {item.ref: item for item in listings if item.section.startswith("glenn-") and not item.temporary}
    answer = {"warning": WARNING, "guide": GUIDE, "sources": sources, "galaxy": galaxy,
              "roster": {key: value for key, value in roster.items() if key != "entries"}}
    people, friendship, bond = (ref.get("data") for ref in references)
    if not isinstance(people, list) or not people or any(
            not isinstance(row, dict) or row.get("role") not in {"npc", "neighbor"} or
            not isinstance(row.get("id"), str) or not isinstance(catalogue.localized(row.get("name"), "eng"), str)
            or not catalogue.localized(row.get("name"), "eng") for row in people):
        if references[0]["status"] == "ok":
            sources[paths[0]]["status"] = "source_schema_changed"
        return {**answer, "status": "move_in_list_unavailable"}

    for path, table in zip(paths[1:], (friendship, bond), strict=True):
        if sources[path]["status"] == "ok" and not isinstance(table, dict):
            sources[path]["status"] = "source_schema_changed"
    names, unnamed = visits.roster_names(roster) if "entries" in roster else ({}, 0)
    favor = visits.favor_levels(roster)
    if not roster:
        answer["roster"] = {"status": "no_planet_selected"}
    answer["roster"]["unnamed_rows"] = unnamed
    answer["roster"]["shown"] = list(names.values())
    perks = by_neighbor(friendship, "perks")
    costs = by_neighbor(friendship, "co-build")
    memos = by_neighbor(bond, "bond-memos")
    gifts = by_neighbor(bond, "bff-gifts")
    now = datetime.now(UTC)
    candidates, used = [], set()
    for row in people:
        if row["role"] != "neighbor":
            continue
        key = row["id"]
        english = catalogue.localized(row["name"], "eng")
        aliases = catalogue.title_keys(row["name"], language) | {catalogue.name_key(key)}
        if isinstance(row.get("slug"), str):
            aliases.add(catalogue.name_key(row["slug"]))
        shown = [name for name in names if catalogue.name_key(name) in aliases]
        reports = [report for report in progress or [] if catalogue.name_key(report.neighbor) in aliases]
        if len(reports) > 1:
            raise ValueError(f"Give one current Bond report for {english}.")
        report = reports[0] if reports else None
        if report:
            used.add(report.neighbor)
        bond_reading = neighbor_reports.bond_reading(aliases, saved, now,
            level=report.bond_level if report else None, observed_at=report.observed_at if report else None)
        level = bond_reading.pop("bond_level")
        map_name = catalogue.field_value(row, "galaxy")
        route = catalogue.localized(catalogue.field_value(row, "unlock"), language)
        benefits = _benefits(row, perks[key], gifts[key], language)
        candidate = {"name": catalogue.localized(row["name"], language), "id": key, "meet": route,
                     "galaxy": map_name.title() if isinstance(map_name, str) else None,
                     "residency": "seen_on_card" if shown else "not_seen" if "entries" in roster else "unknown",
                     "card_favor": favor.get(shown[0]) if len(shown) == 1 else None,
                     "reported_bond": level, "bond_levels_missing": max(0, MOVE_IN_BOND - level) if level is not None else None,
                     "house": _house(row, costs[key], shops, language), "brings": benefits, **bond_reading}
        if english in STARTERS:
            candidate["reported_starter"] = STARTERS[english]
        if "PuffPost" in (catalogue.localized(catalogue.field_value(row, "unlock"), "eng") or ""):
            candidate["letter_route"] = True
        if report:
            candidate["report"] = report.model_dump(mode="json", exclude_none=True)
        if english in get_args(snowfall.Neighbor):
            # The seasonal deadline needs evidence captured together. Keep the ordinary Bond reading independent.
            season = [row for row in saved if row["type"] == "snowfall" and row["neighbor"] == english
                      and row.get("starsea_encounters") is not None and row.get("observed_at")
                      and datetime.fromisoformat(row["observed_at"]) <= now]
            if report is None and season:
                latest = max(season, key=lambda row: datetime.fromisoformat(row["observed_at"]))
                report = Progress(neighbor=english, bond_level=latest["bond_level"],
                                  starsea_encounters=latest["starsea_encounters"], observed_at=latest["observed_at"])
            candidate["seasonal_gate"] = _season(report, english, now)
        if level is None or level < MOVE_IN_BOND:
            candidate["bond_memos"] = {str(memo["level"]): catalogue.localized(memo.get("memo"), language)
                                       for memo in memos[key] if type(memo.get("level")) is int
                                       and (level or 0) < memo["level"] <= MOVE_IN_BOND}
        if favorite and catalogue.name_key(favorite) in aliases:
            candidate["favorite"] = True
        if perk:
            terms = [benefits.get("voyage_skills"), benefits.get("bff_recipe"), benefits.get("bff_outfit")]
            terms.extend(value for item in benefits["perks"] for value in (item["name"], item["effect"]))
            matches = [term for term in terms if term and catalogue.name_key(perk) in catalogue.name_key(term)]
            if matches:
                candidate["perk_matches"] = matches
        candidates.append(candidate)
    if not candidates:
        return {**answer, "status": "move_in_list_unavailable"}
    answer.update({"status": "ok", "move_in_bond": MOVE_IN_BOND,
                   "route": "Check Starcove for Not Settled. For Starsea encounters, meet again for Bond 2. "
                            "Chat, give a daily gift and finish the first Bond Memo for 3. After you choose, "
                            "talk to them, collect the Building Kit from Mobai and place it.",
                   "living_together": "Settling opens the Shared Diary. Homi Decor opens at Bond 6. "
                                      "Some perks also require residency, including Rebella's stone guessing.",
                   "galaxy_note": "Players report meeting other galaxies' Neighbors later. A listed map is a starting clue. "
                                  "Check reported starters in game before counting slots.",
                   "snowfall": {"requires": "Two Starsea encounters and Bond 2 before the deadline, then check the usual Bond 3 invitation.",
                                "ends_exclusive_utc": snowfall.END.isoformat(), "source": snowfall.NOTICE},
                   "coverage": "Not seen means only missing from this display. Favor is separate from Bond. "
                               "Missing costs, skills and perks are unknown. Purchases are examples for decoration, "
                               "not move-in fees. Co-build costs are for later house work.",
                   "unmatched_reports": [report.neighbor for report in progress or [] if report.neighbor not in used],
                   "suggestion": _suggest(candidates, favorite, perk, galaxy), "neighbors": candidates})
    if galaxy:
        home = Home(galaxy)
        away = [row["name"] for row in candidates if row["galaxy"] == home.other and row["residency"] != "seen_on_card"]
        if away:
            answer["other_galaxy"] = home.elsewhere(away)
        # Keep a favorite, perk match or reported contact even on the other map.
        answer["neighbors"] = [row for row in candidates if row["galaxy"] != home.other
                               or row.get("favorite") or row.get("perk_matches") or row.get("report") or row.get("bond_source")
                               or row["residency"] == "seen_on_card"]
    return answer
