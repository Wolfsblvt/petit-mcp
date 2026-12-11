"""Use catalogue gift preferences to help a player choose what to bring on a visit."""

from . import catalogue

PREFERENCES = {"loved": "lovedGifts", "liked": "likedGifts", "disliked": "dislikedGifts"}


async def visit(slug: str, language: str, candidates: list[str] | None) -> dict:
    result = await catalogue.detail("neighbor", slug, language)
    if result["status"] != "ok":
        return result
    entry = result.pop("data")
    if not isinstance(entry, dict) or entry.get("kind") != "neighbor":
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    refs = []
    preferences = {}
    for preference, field in PREFERENCES.items():
        rows = entry.get(field)
        if rows is None:
            continue
        if not isinstance(rows, list) or any(not isinstance(row, dict) or not isinstance(row.get("id"), str) for row in rows):
            return {"status": "source_schema_changed", "source": catalogue.SOURCE}
        for row in rows:
            refs.append(row)
            preferences.setdefault(row["id"], set()).add(preference)
    descriptions = await catalogue.describe_items(refs, language)
    ranked = {key: [] for key in (*PREFERENCES, "conflicting", "unlisted")}
    for key in dict.fromkeys(preferences if candidates is None else candidates):
        info = descriptions.get(key, {"id": key})
        labels = preferences.get(key, set())
        if len(labels) == 1:
            preference, = labels
        else:
            preference = "conflicting" if labels else "unlisted"
        ranked[preference].append(info)
    best = ranked["loved"] or ranked["liked"]
    return {**result, "neighbor": catalogue.item_summary(entry, language),
            "birthday": (entry.get("birthday") or {}).get("value"), "gifts": ranked,
            "suggestion": best[0] if best else None,
            "selection": "player-supplied candidates" if candidates is not None else "catalogue-listed gifts",
            "coverage": "Reference preferences for the named Neighbor. Unlisted gifts have unknown reactions. Your roster, Bond and today's gift status are unknown."}


async def gift_from_records(slug: str, language: str, records: list[dict]) -> dict:
    """Match listed favorites to dated bag counts, keeping journal data on this installation."""
    plan = await visit(slug, language, None)
    if plan["status"] != "ok":
        return plan
    counts = {row["item_id"]: row for row in records}
    available, unchecked, counted_zero = [], [], []
    for reaction in ("loved", "liked"):
        for item in plan["gifts"][reaction]:
            gift = {**item, "reaction": reaction}
            count = counts.get(item["id"])
            if count is None:
                unchecked.append(gift)
                continue
            gift.update(quantity=count["quantity"], counted_at=count["observed_at"])
            if count.get("source") == "screenshot":
                gift["count_source"] = count["source"]
            if count["quantity"] > 0:
                available.append(gift)
            else:
                counted_zero.append(gift)
    return {"status": "ok", "source": plan["source"], "observed_at": plan["observed_at"],
            "neighbor": plan["neighbor"], "birthday": plan["birthday"], "stock_source": "player-recorded bag counts",
            "suggestion": available[0] if available else None, "recorded_choices": available,
            "check_bag_for": unchecked, "recorded_zero": counted_zero,
            "coverage": "Positive stock is from the last count. Confirm it before visiting. Daily gift availability and Bond are unknown."}
