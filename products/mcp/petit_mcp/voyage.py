"""Plan a Starsea trip from the player's departure screen and public catalogue."""

import asyncio
from datetime import UTC, datetime
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, StringConstraints

from . import catalogue, reference_tables, snowfall

PREPARATION = "https://tooltip.gg/petit-planet/guides/starsea-travel/"
ANCHOR_GUIDE = "https://allthings.how/petit-planet-star-anchors/"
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


def _islets(data: dict, report: Report, now: datetime) -> list[dict]:
    sections = {section["id"]: section["title"] for section in data.get("sections", [])}
    zone = catalogue.name_key(report.zone)
    dockable = {catalogue.name_key(name) for name in report.dockable_islets or []}
    candidates = []
    for row in data.get("entries", []):
        fields = row["fields"]
        name, section = fields.get("islet"), row["section"]
        if not isinstance(name, str) or not name:
            continue
        is_encounter = section == "encounters"
        zone_title = fields.get("zone") if is_encounter else sections.get(section)
        if is_encounter and zone_title:
            section = next((key for key, title in sections.items() if title == zone_title), zone_title)
        if zone and zone not in {catalogue.name_key(section), catalogue.name_key(zone_title)}:
            continue
        seasonal = section == SNOWFALL_ZONE
        if seasonal and not snowfall.START <= now < snowfall.END:
            if not (zone or report.destination):
                continue
            access = "season_upcoming" if now < snowfall.START else "season_ended"
        elif catalogue.name_key(name) in dockable:
            access = "reported_dockable"
        elif is_encounter:
            access = "check_encounter"
        elif (fields.get("unlock") == LATER_ISLETS and zone and
              report.distinct_landings is not None and report.distinct_landings < 8):
            access = "more_distinct_landings"
        else:
            access = "check_chart"
        candidates.append({
            "islet": name, "zone": zone_title, "kind": fields.get("kind"), "access": access,
            "listed_unlock": fields.get("unlock"), "tier_chances": fields.get("tiers"),
            "specialties": fields.get("specialties") or [], "creatures": fields.get("creatures") or [],
            "encounter_neighbors": fields.get("neighbor") or [],
            "season_ends_at": snowfall.END.isoformat() if seasonal else None,
        })

    query = catalogue.name_key(report.destination)
    if query:
        exact = [row for row in candidates if query == catalogue.name_key(row["islet"])]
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
    for row in data.get("entries", []):
        fields = row["fields"]
        neighbors = fields.get("neighbor") or []
        if len(neighbors) != 1 or not neighbors[0].get("ref"):
            continue
        neighbor = neighbors[0]
        people[neighbor["ref"]] = {"name": neighbor["name"], "id": neighbor["ref"], "rating": fields.get(skill)}
    confirmed, unknown = set(), []
    for name in names or []:
        key = catalogue.name_key(name)
        matched = {person_id for person_id, person in people.items()
                   if key in {catalogue.name_key(person["name"]), person_id}}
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
        action += " The shop sells up to three per day. The first costs 100 Footprints and each of the next two costs 200."
        checks.append({"status": "get_anchors", "action": action})
    elif shortfall is None:
        checks.append({"status": "check_anchors", "action": "Count your Star Anchors before setting out."})
    if assessment is None:
        checks.append({"status": "choose_destination", "action": "Choose an islet from the current chart or enter a destination or resource to find in the catalogue."})
    else:
        access, name = assessment["access"], assessment["islet"]
        actions = {
            "season_ended": "The published Snowfall voyage window has ended. Choose another zone.",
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


async def plan(report: Report, *, at: datetime | None = None) -> dict:
    """Use fixed public tables. Keep player names, inventory and chart reports on this service."""
    now = at or datetime.now(UTC)
    if report.observed_at and report.observed_at > now:
        raise ValueError("Use a past voyage observation time with a UTC offset or leave it unknown.")
    islets, companions = await asyncio.gather(
        reference_tables.browse("islets", None, None, "eng", 100, 0),
        reference_tables.browse("voyage-companions", None, "skills", "eng", 100, 0),
    )
    targets = _islets(islets, report, now)
    target = targets[0] if targets else None
    assessment = target if report.destination or (target and target["access"] == "reported_dockable") else None
    anchors = report.anchors
    valid_count = anchors is not None and anchors <= ANCHOR_CAPACITY
    shortfall = max(0, report.planned_landings - anchors) if valid_count else None
    return {"status": "ok", "player_report": report.model_dump(mode="json", exclude_none=True),
            "anchor_budget": {"needed": report.planned_landings, "reported": anchors, "shortfall": shortfall,
                              "remaining_if_all_dock": anchors - report.planned_landings if valid_count and not shortfall else None},
            "checks": _departure(report, shortfall, assessment), "destination_matches": len(targets),
            "destinations": targets[:6], "crew_for": assessment["islet"] if assessment and report.skill is None else None,
            "crew": _crew(companions, report.skill or (SKILL_FOR_KIND.get(assessment["kind"]) if assessment else None),
                          report.companions),
            "reference": {"islets": islets["status"], "companions": companions["status"], "map": MAP,
                          "skills": SKILLS, "voyage_preparation": PREPARATION, "anchor_guide": ANCHOR_GUIDE,
                          "anchor_rules_checked_on": "2026-12-27", "snowfall_notice": snowfall.NOTICE},
            "coverage": "Allow one Star Anchor per docking, including a return to the same islet. Published tiers describe "
                        "islet variants, not drop or sighting odds. Destination and crew access depend on the reported chart and the game. "
                        "Seasonal Neighbor move-in has separate encounter and Bond requirements."}
