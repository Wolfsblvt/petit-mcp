"""Compare dated Planet Card counts with the community Omnidex reward table."""

from datetime import UTC, datetime
from typing import Annotated, Literal, get_args

from pydantic import AwareDatetime, ConfigDict, Field, model_validator

from . import catalogue
from .ingredients import ItemCount, PlanetRole
from .progress import collection_progress, count

Subgroup = Literal["fish", "insects", "shore-dwellers", "crops", "flowers"]
SubgroupCounts = dict[Subgroup, Annotated[int, Field(ge=0, strict=True)]]
CARD_TRACKS = {"dishes", "furniture", "clothing", *get_args(Subgroup)}


class CountReport(PlanetRole):
    """The player's dated reading for one track, independent of the Planet Card."""

    model_config = ConfigDict(extra="forbid")
    track: Literal["fish", "insects", "shore-dwellers", "crops", "flowers", "dishes", "furniture", "clothing"]
    collected: ItemCount
    total: Annotated[int, Field(gt=0, le=2**63 - 1, strict=True)]
    observed_at: AwareDatetime = Field(default_factory=lambda: datetime.now(UTC), description="Omit when the player reads it out now.")

    @model_validator(mode="after")
    def check_count(self):
        if self.collected > self.total or self.observed_at > datetime.now(UTC):
            raise ValueError("Check the count, total and observation time. Use a past or current reading.")
        return self

    def values(self):
        return self.uid, self.server, self.track, self.collected, self.total, self.observed_at.astimezone(UTC).isoformat(timespec="microseconds")


class ConflictingRewardOptions(ValueError):
    """The same session requested a reward comparison and opted out of it."""


def session_priority(priority: bool | None, counts: SubgroupCounts | None) -> bool | None:
    """A count is a one-visit request for reward advice, even without a saved preference."""
    if not counts:
        return priority
    if priority is False:
        raise ConflictingRewardOptions("Omit subgroup_counts when skipping reward advice.")
    return True


def prioritize(suggestions: list[dict], plan: dict, *, dish: dict | None = None) -> dict[str, str]:
    """Put tied discovery milestones first, leaving the other activities and their budget intact."""
    nearest = plan.get("nearest_known_collection_rewards") or []
    tracks = [row for row in plan.get("collection_tracks", []) if row["track"] in nearest]
    if not tracks:
        status = plan["status"]
        if status == "ok":
            known = any(row.get("current") is not None for row in plan["collection_tracks"])
            message = ("No higher reward is listed for the counts you have. Check claims in your Omnidex." if known else
                       "No matching discovery counts yet. Try supplying a fish or flower count.")
            status = "no_known_collection_milestone"
        elif status == "choose_role":
            message = "Choose one planet to compare its Omnidex rewards."
        elif status in {"not_connected", "role_unavailable", "no_saved_observation"}:
            message = "For reward advice, supply a discovery count or select a saved Planet Card."
        elif status == "rate_limited":
            message = "The reward catalogue is limiting requests. Try again later."
        else:
            message = "The Omnidex reward table couldn’t be read. Try again later."
        return {"reward_status": status, "reward_message": message}
    gap = tracks[0]["next_threshold"]["remaining"]
    names = " or ".join(row["track"].title() for row in tracks)
    action = f"Open {names} in your Omnidex and look for an undiscovered entry."
    if dish and dish.get("status") in {"check_unlocks", "check_reservations"}:
        action = dish["action"]
    if dish and dish.get("status") == "candidate" and dish.get("name"):
        action = f"Check whether {dish['name']} is undiscovered in your Omnidex."
        if dish.get("cookware"):
            action += f" If it is, check the recipe at your {dish['cookware']}."
    entry = "new discovery" if gap == 1 else "new discoveries"
    suggestions.insert(0, {"action": action,
            "reason": f"Your closest known reward takes {gap} {entry} in {names}.",
            **({"dish_to_check": dish} if dish is not None else {}),
            "source": plan.get("source"), "milestones": [
                {"track": row["track"], "count": row["current"], "count_source": row["count_source"],
                 "observed_at": row["count_observed_at"], **row["next_threshold"],
                 **({"recipe_lookup": row["recipe_lookup"]} if "recipe_lookup" in row else {})} for row in tracks],
            "coverage": "Choose one track. Discoveries and reward claims need in-game confirmation."})
    return {"reward_status": plan["status"]}


def reward_items(row: dict, language: str) -> list:
    return [{"name": catalogue.localized(item.get("name"), language), "quantity": count(item.get("qty")),
             "item_id": item.get("ref")} for item in row.get("reward") or [] if isinstance(item, dict)]


def published(rows: list, language: str) -> list[dict]:
    return [{"count": row["count"], "rewards": reward_items(row, language)} for row in sorted(rows, key=lambda row: row["count"])]


def thresholds(rows: list, current: int | None, key: str, language: str) -> dict:
    """Keep the last crossed threshold distinct from a reward actually received."""
    reached = upcoming = None
    if current is None:
        return {"current": None, "last_threshold_reached": None, "next_threshold": None}
    for row in sorted(rows, key=lambda row: row[key]):
        amount = row[key]
        milestone = {"threshold": amount, "rewards": reward_items(row, language)}
        if key == "score":
            milestone.update(rank=row.get("rank"), title=catalogue.localized(row.get("title"), language))
        if amount > current:
            upcoming = {**milestone, "remaining": amount - current}
            break
        reached = milestone
    return {"current": current, "last_threshold_reached": reached, "next_threshold": upcoming}


async def plan(latest: dict, categories: dict, subgroup_counts: SubgroupCounts | None, language: str,
               reports: list[dict] | None = None) -> dict:
    """Only public dataset and language parameters leave the service."""
    reference = await catalogue.fetch("/datasets/omnidex", langs=language)
    if reference["status"] != "ok":
        return reference
    data = reference.pop("data")
    sections = data.get("sections") if isinstance(data, dict) else None
    tables = {section.get("id"): section.get("rows") for section in sections or [] if isinstance(section, dict)}
    milestones, ranks = tables.get("collection-milestones"), tables.get("archivist-ranks")
    if not isinstance(milestones, list) or not isinstance(ranks, list) or not milestones or not ranks:
        return {**reference, "status": "source_schema_changed"}
    by_track = {}
    for row in milestones:
        label = catalogue.localized(row.get("category"), "eng") if isinstance(row, dict) else None
        if not isinstance(label, str) or type(row.get("count")) is not int or row["count"] < 0:
            return {**reference, "status": "source_schema_changed"}
        by_track.setdefault(label.casefold(), []).append(row)
    if any(not isinstance(row, dict) or type(row.get("score")) is not int or row["score"] < 0 for row in ranks):
        return {**reference, "status": "source_schema_changed"}

    progress = collection_progress(categories, "nearest_finish")
    direct = {row["category"]: row["collected"] for row in [*progress["unfinished"], *progress["complete"], *progress["unranked"]]
              if "reason" not in row and row["category"] in CARD_TRACKS and row["collected"] is not None
              and (row["total"] is None or row["collected"] <= row["total"])}
    saved = {row["track"]: row for row in reports or []}
    tracks = []
    for track, rows in by_track.items():
        if track in direct:
            current, source, stamp = direct[track], categories.get("source"), categories.get("observed_at")
        elif track in (subgroup_counts or {}):
            current, source, stamp = subgroup_counts[track], "player supplied for this request", None
        elif track in saved:
            report = saved[track]
            current, source, stamp = report["collected"], "player report", report["observed_at"]
        else:
            current, source, stamp = None, None, None
        entry = {"track": track, "count_source": source, "count_observed_at": stamp,
                 **thresholds(rows, current, "count", language)}
        if current is None:
            entry["published_milestones"] = published(rows, language)
        if source == "player report":
            entry["reported_total"] = saved[track]["total"]
        if track == "dishes" and entry["next_threshold"]:
            entry["recipe_lookup"] = "plan_dish_discoveries"
        tracks.append(entry)
    tracks.sort(key=lambda t: (t["next_threshold"] is None,
                               (t["next_threshold"] or {}).get("remaining", 0), t["track"]))

    score_card = latest
    score = count((latest.get("facts", {}).get("omnidex") or {}).get("score"))
    if score is None:
        score_card = categories
        score = count((categories.get("facts", {}).get("omnidex") or {}).get("score"))
    gaps = {row["track"]: row["next_threshold"]["remaining"] for row in tracks if row["next_threshold"]}
    nearest = min(gaps.values(), default=None)
    return {**reference, "role": latest.get("role"), "player_reports": reports or [], "latest_card_at": latest.get("observed_at"),
            "category_card_at": categories.get("observed_at"), "collection_tracks": tracks,
            "nearest_known_collection_rewards": [track for track, gap in gaps.items() if gap == nearest],
            "archivist_score": {**thresholds(ranks, score, "score", language),
                                "score_observed_at": score_card["observed_at"] if score is not None else None,
                                "score_source": score_card.get("source") if score is not None else None},
            "coverage": "Thresholds come from the public Omnidex table. A reached threshold does not confirm a claim. "
                        "Creature and plant totals do not identify their subgroup counts. Named discoveries remain unknown."}
