"""Plan Keepsakes and seasonal Neighbor invitations from published rules and player reports."""

from datetime import UTC, datetime
from typing import Annotated, Literal, NotRequired, TypedDict

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, PastDatetime

from . import catalogue, daily_tasks
from .farming import named, rows

NOTICE = "https://planet.hoyoverse.com/en-us/news/168255"
START = datetime(2026, 12, 10, 22, tzinfo=UTC)
PASS_SALES_END = datetime(2027, 2, 21, 19, tzinfo=UTC)
END = datetime(2027, 2, 21, 22, tzinfo=UTC)
BOND_TABLE = "https://api.miracleparade.com/v1/datasets/bond-levels?langs=eng"
Neighbor = Literal["Heyu", "Medowlyn", "Rebella"]


class KeepsakePlan(TypedDict):
    """Keep the report and season window visible even when the catalogue is unavailable."""

    status: str
    reference: dict
    official_notice: str
    pass_period: Literal["upcoming", "active", "ended"]
    ends_exclusive_utc: str
    pass_sales_period: Literal["upcoming", "active", "ended"]
    pass_sales_end_exclusive_utc: str
    player_report: dict
    coverage: str
    neighbors: NotRequired[list[dict] | None]
    matches: NotRequired[list[dict] | None]
    footprints_outlook: NotRequired[dict | None]
    earning_activity: NotRequired[str | None]
    saved_report: NotRequired[dict | None]
    report_action: NotRequired[str | None]


class Invitation(BaseModel):
    """Progress for one seasonal Neighbor. Use observed_at for a past in-game reading."""

    model_config = ConfigDict(extra="forbid")
    neighbor: Neighbor
    starsea_encounters: Annotated[int, Field(ge=0, strict=True)] | None = None
    bond_level: Annotated[int, Field(ge=0, strict=True)] | None = None
    observed_at: Annotated[AwareDatetime, PastDatetime] | None = None


def invitation_move(report: Invitation, now: datetime, *, live_report: bool = True) -> dict:
    """Choose the first move for the named Neighbor without inferring encounters from ordinary visits."""
    name = report.neighbor
    at = report.observed_at or (now if live_report else None)
    encounters = None if report.starsea_encounters is None else max(0, 2 - report.starsea_encounters)
    bond = None if report.bond_level is None else max(0, 2 - report.bond_level)
    ready = encounters == 0 and bond == 0 and at is not None and START <= at < END and at <= now
    if now < START:
        status, action = "upcoming", f"Look for {name} in the Starsea when the Season of Snowfall begins."
    elif ready:
        status, action = "requirements_reported_met", f"Check the move-in invitation for {name} in game."
    elif at is None or at > now:
        status, action = "check_progress", f"Confirm when you observed {name}'s progress to check whether it counts for the season."
    elif now >= END:
        status, action = "season_ended", f"Check whether you had two Starsea encounters and Bond Level 2 with {name} before the season ended."
    elif at < START:
        status, action = "check_progress", f"Check your progress with {name} since the season began."
    elif encounters:
        status, action = "seek_encounter", f"Look for {name} in the Starsea for your next encounter."
    elif bond is not None and bond > 0:
        status, action = "raise_bond", f"Check {name}'s Bond Level 2 reunion objective in the Starsea."
    else:
        missing = "Starsea encounter count" if encounters is None else "Bond level"
        status, action = "check_progress", f"Check your {missing} for {name}."
    return {"action": action, "source": "official season rules and player report",
            "reason": f"To invite {name}, the season requires two Starsea encounters and Bond Level 2 before it ends.",
            "snowfall_invitation": {"status": status, "player_report": report.model_dump(mode="json", exclude_none=True),
                "report_as_of": at.isoformat() if at is not None else None, "season_ends_exclusive_utc": END.isoformat(),
                "encounters_missing_at_reading": encounters, "bond_levels_missing_at_reading": bond,
                "official_notice": NOTICE, "bond_reference": BOND_TABLE}}


def matches_item(items, query, language):
    """Match an exact localized or English name, or the catalogue identifier."""
    for item in items or []:
        if isinstance(item, dict) and (query in catalogue.title_keys(item.get("name"), language)
                                      or query == catalogue.name_key(item.get("ref"))):
            return True
    return False


def stage_budget(track, target, completed, remaining_next, balance):
    """Count each stage once, even when both pass tracks list its rewards."""
    if completed is not None and completed >= target:
        return {"status": "stage_already_reached", "archiboos_to_reach_stage": 0}
    start = (completed or 0) + 1
    costs = []
    for level in range(start, target + 1):
        amounts = {row["cost"] for row in track if row.get("stage") == level and type(row.get("cost")) is int and row["cost"] >= 0}
        if len(amounts) != 1:
            return {"status": "stage_cost_unconfirmed", "stage": level}
        costs.append(amounts.pop())
    total = sum(costs)
    if completed is None:
        return {"status": "progress_unknown", "archiboos_from_start": total}
    if remaining_next is None:
        later = total - costs[0]
        result = {"status": "next_stage_progress_unknown", "archiboos_from_stage_boundary": total,
                  "full_next_stage_cost": costs[0], "later_stage_cost": later}
        if balance is not None:
            result["additional_archiboos_at_most"] = max(0, total - balance)
            result["additional_archiboos_at_least"] = max(0, later - balance)
        return result
    if remaining_next > costs[0]:
        return {"status": "check_next_stage_amount", "full_next_stage_cost": costs[0]}
    amount = remaining_next + sum(costs[1:])
    return {"status": "calculated", "archiboos_to_reach_stage": amount,
            "additional_archiboos_needed": max(0, amount - balance) if balance is not None else None}


async def plan(neighbor, reward, completed_stage, remaining_next, available, has_pass, language, checklist=None, *,
               game_day_start: datetime | None = None):
    if completed_stage is not None and not neighbor:
        raise ValueError("Name the Neighbor whose last completed stage you are reporting.")
    if remaining_next is not None and completed_stage is None:
        raise ValueError("Include the last completed stage, using zero if you have yet to complete the first stage.")
    guide = await catalogue.fetch("/datasets/season-of-snowfall", langs="eng" if language == "eng" else f"{language},eng")
    table = guide.pop("data", {})
    now = datetime.now(UTC)
    period = "upcoming" if now < START else "ended" if now >= END else "active"
    sales = "upcoming" if now < START else "ended" if now >= PASS_SALES_END else "active"
    answer = {"reference": guide, "official_notice": NOTICE, "pass_period": period,
              "pass_sales_period": sales, "pass_sales_end_exclusive_utc": PASS_SALES_END.isoformat(),
              "ends_exclusive_utc": END.isoformat(), "player_report": {"neighbor": neighbor, "completed_stage": completed_stage,
                  "remaining_for_next_stage": remaining_next, "available_archiboos": available, "has_travel_pass": has_pass},
              "coverage": "A stage cost is paid once for its listed tracks. Travel Pass sales end before redemption. "
                          "The pass feature opens after First Starsea Voyage. The balance and progress belong to the "
                          "player's report. Confirm the current redemption screen and whether a reward has been claimed."}
    if guide["status"] != "ok":
        return {**answer, "status": guide["status"]}
    tracks = {}
    choices = {}
    for row in rows(table, "neighbor-keepsakes"):
        people = named(row.get("neighbor"), language)
        if len(people) != 1 or not people[0].get("ref") or type(row.get("stage")) is not int or row["stage"] <= 0:
            continue
        person = people[0]
        choices[person["ref"]] = person
        if not neighbor or matches_item(row["neighbor"], catalogue.name_key(neighbor), language):
            tracks.setdefault(person["ref"], []).append(row)
    if not choices:
        return {**answer, "status": "source_schema_changed"}
    if not tracks or (not neighbor and not reward):
        return {**answer, "status": "choose_neighbor", "neighbors": list(choices.values())}
    results = []
    for ref, track in tracks.items():
        for row in track:
            if reward and not matches_item(row.get("reward"), catalogue.name_key(reward), language):
                continue
            track_name = catalogue.localized(row.get("track"), "eng")
            access = {"Free": "free", "Travel Pass": "pass_owned" if has_pass is True else
                      "pass_required" if has_pass is False else "confirm_pass"}.get(track_name, "unknown_track")
            results.append({"neighbor": choices[ref], "stage": row["stage"], "track": catalogue.localized(row.get("track"), language),
                            "access": access, "rewards": named(row.get("reward"), language),
                            "extra_copy_archiboos": row.get("repeat"),
                            "budget": stage_budget(track, row["stage"], completed_stage, remaining_next, available)})
    if checklist is not None and period == "active" and results:
        daily = await daily_tasks.plan(checklist, language, now=now, game_day_start=game_day_start)
        outlook = {"reference_status": daily["status"], "checklist_observation": daily["checklist_observation"],
                   "player_report": checklist.player_report()}
        if game_day_start is not None:
            outlook["game_day_start"] = game_day_start.isoformat()
        if daily["status"] == "ok":
            tasks = [task for activity in daily["activities"] for task in activity["tasks"] if task.get("snowfall_archiboos")]
            potential = sum(task["snowfall_archiboos"] for task in tasks)
            outlook.update(open_tasks_with_listed_rewards=tasks, potential_archiboos=potential,
                           completed_footprints=[t for t in daily["reported_done"] if t.get("snowfall_archiboos")],
                           unresolved_tasks=daily["unresolved"])
            for entry in results:
                budget = entry["budget"]
                gap = budget.get("additional_archiboos_needed")
                if gap is not None:
                    budget["shortfall_if_listed_rewards_collected"] = max(0, gap - potential)
                elif potential and "additional_archiboos_at_most" in budget:
                    budget["shortfall_range_if_listed_rewards_collected"] = {
                        "minimum": max(0, budget["additional_archiboos_at_least"] - potential),
                        "maximum": max(0, budget["additional_archiboos_at_most"] - potential)}
        answer["footprints_outlook"] = outlook
    return {**answer, "status": "listed" if results else "reward_not_found", "matches": results,
            "earning_activity": "Complete the season's Daily Footprints." if period == "active" else None}
