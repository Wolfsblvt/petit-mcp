"""Comparable counters shared by saved Planet Card and Battle Chronicle observations."""

from typing import Literal

CATEGORY_NAMES = {1: "creatures", 2: "plants", 3: "dishes", 4: "furniture", 5: "clothing", 6: "miscellaneous"}
CollectionFocus = Literal["nearest_finish", "least_complete"]


def count(value):
    """Some Planet Card counters arrive as decimal strings, including zero."""
    if isinstance(value, str) and value.isascii() and value.isdecimal():
        return int(value)
    return value if type(value) is int and value >= 0 else None


def counters(facts: dict) -> dict[str, int]:
    """Project only observed, numeric counters. An absent observation cannot mean zero."""
    result = {}

    def include(prefix, record, keys):
        for key in keys:
            value = count(record.get(key))
            if value is not None:
                result[f"{prefix}.{key}"] = value

    include("profile", facts.get("profile") or {}, ("level", "tree_level", "active_days"))
    include("record_card", facts.get("record_card") or {}, ("level", "active_days", "residents", "acquaintances", "home_rating"))
    omnidex = facts.get("omnidex") or {}
    include("omnidex", omnidex, ("collected", "total", "score", "recent_score", "recent_achievement_score"))
    for row in omnidex.get("categories") or []:
        name = CATEGORY_NAMES.get(count(row.get("type_id"))) or row.get("type")
        if name and name != "unknown":
            include(f"omnidex.categories.{name}", row, ("collected", "total"))
    return result


def collection_progress(card: dict, focus: CollectionFocus) -> dict:
    """Rank observed, unfinished categories while keeping incomplete evidence visible."""
    omnidex = card.get("facts", {}).get("omnidex") or {}
    unfinished, complete, unranked = [], [], []
    for row in omnidex.get("categories") or []:
        have, total = count(row.get("collected")), count(row.get("total"))
        name = CATEGORY_NAMES.get(count(row.get("type_id"))) or row.get("type")
        entry = {"category": name, "collected": have, "total": total}
        if not name or name == "unknown" or have is None or total is None or total == 0 or have > total:
            unranked.append(entry)
            continue
        entry.update(remaining=total - have, percent_complete=round(100 * have / total, 2))
        if have == total:
            complete.append(entry)
        else:
            unfinished.append(entry)
    if focus == "least_complete":
        unfinished.sort(key=lambda r: (r["collected"] / r["total"], r["remaining"], r["category"]))
    else:
        unfinished.sort(key=lambda r: (r["remaining"], r["category"]))
    return {"status": "observed" if omnidex.get("categories") is not None else "categories_unavailable",
            "source": card.get("source"), "observed_at": card.get("observed_at"), "focus": focus,
            "latest_card_at": card.get("latest_card_at", card.get("observed_at")),
            "unfinished": unfinished, "complete": complete, "unranked": unranked,
            "coverage": "Category totals from this reading. Individual discoveries and play time are unknown."}


def collection_suggestion(card: dict, focus: CollectionFocus = "nearest_finish") -> dict | None:
    """Suggest an unfinished category using the player's chosen meaning of progress."""
    ranked = collection_progress(card, focus)["unfinished"]
    if not ranked:
        return None
    entry = ranked[0]
    reason = "It has the lowest completion percentage" if focus == "least_complete" else "It has the fewest discoveries left"
    return {"action": f"Open the {entry['category']} category in your Omnidex.",
            "source": card["source"], "observed_at": card["observed_at"],
            "latest_card_at": card.get("latest_card_at", card["observed_at"]),
            "reason": f"{reason}. {entry['collected']} of {entry['total']} recorded, {entry['remaining']} remaining.",
            "reward_lookup": "plan_omnidex_rewards",
            "coverage": "The card does not identify which entries remain."}
