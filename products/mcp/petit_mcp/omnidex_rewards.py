"""Compare dated Planet Card counts with the community Omnidex reward table."""

from typing import Annotated, Literal

from pydantic import Field

from . import catalogue
from .progress import collection_progress, count

Subgroup = Literal["fish", "insects", "shore-dwellers", "crops", "flowers"]
SubgroupCounts = dict[Subgroup, Annotated[int, Field(ge=0, strict=True)]]
CARD_TRACKS = {"dishes", "furniture", "clothing"}


def reward_items(row: dict, language: str) -> list:
    return [{"name": catalogue.localized(item.get("name"), language), "quantity": count(item.get("qty")),
             "item_id": item.get("ref")} for item in row.get("reward") or [] if isinstance(item, dict)]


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


async def plan(latest: dict, categories: dict, subgroup_counts: SubgroupCounts | None, language: str) -> dict:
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
              if row["category"] in CARD_TRACKS and row["collected"] is not None
              and (row["total"] is None or row["collected"] <= row["total"])}
    tracks = []
    for track, rows in by_track.items():
        if track in direct:
            current, source, stamp = direct[track], categories.get("source"), categories.get("observed_at")
        elif track in (subgroup_counts or {}):
            current, source, stamp = subgroup_counts[track], "player supplied for this request", None
        else:
            current, source, stamp = None, None, None
        entry = {"track": track, "count_source": source, "count_observed_at": stamp,
                 **thresholds(rows, current, "count", language)}
        if track == "dishes" and entry["next_threshold"]:
            entry["recipe_lookup"] = "plan_dish_discoveries"
        tracks.append(entry)
    tracks.sort(key=lambda t: (t["next_threshold"] is None,
                               (t["next_threshold"] or {}).get("remaining", 0), t["track"]))

    score_card = latest
    score = count((latest["facts"].get("omnidex") or {}).get("score"))
    if score is None:
        score_card = categories
        score = count((categories["facts"].get("omnidex") or {}).get("score"))
    gaps = {row["track"]: row["next_threshold"]["remaining"] for row in tracks if row["next_threshold"]}
    nearest = min(gaps.values(), default=None)
    return {**reference, "role": latest["role"], "latest_card_at": latest["observed_at"],
            "category_card_at": categories["observed_at"], "collection_tracks": tracks,
            "nearest_known_collection_rewards": [track for track, gap in gaps.items() if gap == nearest],
            "archivist_score": {**thresholds(ranks, score, "score", language),
                                "score_observed_at": score_card["observed_at"] if score is not None else None,
                                "score_source": score_card.get("source") if score is not None else None},
            "coverage": "Thresholds come from the public Omnidex table. A reached threshold does not confirm a claim. "
                        "Creature and plant totals do not identify their subgroup counts. Named discoveries remain unknown."}
