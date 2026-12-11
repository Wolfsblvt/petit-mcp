"""Plan a named Season of Snowfall Keepsake from published stage costs and player-reported progress."""

from datetime import UTC, datetime

from . import catalogue, daily_tasks
from .farming import named, rows

NOTICE = "https://planet.hoyoverse.com/en-us/news/168255"
START = datetime(2026, 12, 10, 22, tzinfo=UTC)
END = datetime(2027, 2, 21, 22, tzinfo=UTC)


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


async def plan(neighbor, reward, completed_stage, remaining_next, available, has_pass, language, checklist=None):
    if completed_stage is not None and not neighbor:
        raise ValueError("Name the Neighbor whose last completed stage you are reporting.")
    if remaining_next is not None and completed_stage is None:
        raise ValueError("Include the last completed stage, using zero if you have yet to complete the first stage.")
    guide = await catalogue.fetch("/datasets/season-of-snowfall", langs="eng" if language == "eng" else f"{language},eng")
    table = guide.pop("data", {})
    now = datetime.now(UTC)
    period = "upcoming" if now < START else "ended" if now >= END else "active"
    answer = {"reference": guide, "official_notice": NOTICE, "pass_period": period,
              "ends_exclusive_utc": END.isoformat(), "player_report": {"neighbor": neighbor, "completed_stage": completed_stage,
                  "remaining_for_next_stage": remaining_next, "available_archiboos": available, "has_travel_pass": has_pass},
              "coverage": "A stage cost is paid once for its listed tracks. The balance and progress belong to the "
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
        daily = await daily_tasks.plan(checklist, language)
        outlook = {"reference_status": daily["status"]}
        if daily["status"] == "ok":
            tasks = [task for activity in daily["activities"] for task in activity["tasks"] if task.get("snowfall_archiboos")]
            potential = sum(task["snowfall_archiboos"] for task in tasks)
            outlook.update(open_tasks_with_listed_rewards=tasks, potential_archiboos=potential,
                           unresolved_tasks=daily["unresolved"])
            for entry in results:
                gap = entry["budget"].get("additional_archiboos_needed")
                if gap is not None:
                    entry["budget"]["shortfall_if_listed_rewards_collected"] = max(0, gap - potential)
        answer["footprints_outlook"] = outlook
    return {**answer, "status": "listed" if results else "reward_not_found", "matches": results,
            "earning_activity": "Complete the season's Daily Footprints." if period == "active" else None}
