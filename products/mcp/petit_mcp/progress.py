"""Comparable counters shared by saved Planet Card and Battle Chronicle observations."""

CATEGORY_NAMES = {1: "creatures", 2: "plants", 3: "dishes", 4: "furniture", 5: "clothing", 6: "miscellaneous"}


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


def collection_suggestion(card: dict) -> dict | None:
    """Recommend the observed, named category with the fewest discoveries left."""
    omnidex = card.get("facts", {}).get("omnidex") or {}
    candidates = []
    for row in omnidex.get("categories") or []:
        have, total = count(row.get("collected")), count(row.get("total"))
        name = CATEGORY_NAMES.get(count(row.get("type_id"))) or row.get("type")
        if name and name != "unknown" and have is not None and total is not None and have < total:
            candidates.append((total - have, name, have, total))
    if not candidates:
        return None
    missing, name, have, total = min(candidates)
    return {"action": f"Open the {name} category in your Omnidex.",
            "source": card["source"], "observed_at": card["observed_at"],
            "reason": f"It has the fewest discoveries left: {have} of {total} recorded, {missing} remaining.",
            "coverage": "The card does not identify which entries remain."}
