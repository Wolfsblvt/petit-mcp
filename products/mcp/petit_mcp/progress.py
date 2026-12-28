"""Comparable counters shared by saved Planet Card and Battle Chronicle observations."""

from collections import Counter
from datetime import datetime
from typing import Literal

CATEGORY_NAMES = {1: "creatures", 2: "plants", 3: "dishes", 4: "furniture", 5: "clothing", 6: "miscellaneous"}
CollectionFocus = Literal["nearest_finish", "least_complete"]
ReadingSource = Literal["HoYoLAB Planet Card", "HoYoLAB Battle Chronicle"]


def count(value):
    """Some Planet Card counters arrive as decimal strings, including zero."""
    if isinstance(value, str) and value.isascii() and value.isdecimal():
        return int(value)
    return value if type(value) is int and value >= 0 else None


def _category_counts(omnidex: dict) -> list[dict]:
    """Keep repeated rows for review without joining partial counts or choosing a winner."""
    entries = []
    for row in omnidex.get("categories") or []:
        name = CATEGORY_NAMES.get(count(row.get("type_id"))) or row.get("type")
        entries.append({"category": name, "collected": count(row.get("collected")), "total": count(row.get("total"))})
    occurrences = Counter(entry["category"] for entry in entries)
    for entry in entries:
        name = entry["category"]
        if name and name != "unknown" and occurrences[name] > 1:
            entry["reason"] = "duplicate_category"
    return entries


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
    for row in _category_counts(omnidex):
        name = row["category"]
        if name and name != "unknown" and "reason" not in row:
            include(f"omnidex.categories.{name}", row, ("collected", "total"))
    return result


def reading_coverage(uid: str, server: str, sections: dict, *, shared: bool = False) -> dict:
    """Keep unknown sections distinct from saved empty lists and unsupported sharing fields."""
    names = ["profile", "omnidex", "categories", "neighbors"]
    if not shared:
        names.extend(["activity", "record_card"])
    return {"role": {"uid": uid, "server": server},
            "status": "observed" if sections else "no_saved_observation",
            "origin": "player-shared readings" if shared else "saved readings",
            "sections": {key: sections.get(key) for key in names},
            "coverage": "Latest observation per section across sources. A missing section is unknown. "
                        "Observation times do not confirm a live connection or an upstream update."}


def check_comparison_dates(since: datetime | None, until: datetime | None) -> None:
    """Keep ambiguous local times and reversed intervals out of both journals."""
    if any(value is not None and value.utcoffset() is None for value in (since, until)):
        raise ValueError("Include a timezone offset in the comparison date.")
    if since is not None and until is not None and since >= until:
        raise ValueError("Choose an end time after the start of the comparison.")


def record_card_progress(facts: dict) -> str | None:
    """The record card's display label is independent of numeric Omnidex totals."""
    value = (facts.get("record_card") or {}).get("omnidex_progress")
    if type(value) is int and value >= 0:
        return str(value)
    return _display_label(value)


def _display_label(value) -> str | None:
    if isinstance(value, str) and (text := value.strip()) and len(text) <= 200:
        if not any(ord(char) < 32 or ord(char) == 127 for char in text):
            return text
    return None


def compare_readings(earlier: dict, latest: dict) -> dict:
    """Compare counters actually present at both ends of a planet's observation interval."""
    before, after = counters(earlier["facts"]), counters(latest["facts"])
    comparable = sorted(before.keys() & after.keys())
    note = {}
    prior_label, latest_label = record_card_progress(earlier["facts"]), record_card_progress(latest["facts"])
    if prior_label is not None or latest_label is not None:
        note["record_card_omnidex_progress"] = {"from": prior_label, "to": latest_label}
    earlier_profile = earlier["facts"].get("profile") or {}
    latest_profile = latest["facts"].get("profile") or {}
    labels = []
    for field in ("planet", "galaxy"):
        old = _display_label(earlier_profile.get(field))
        new = _display_label(latest_profile.get(field))
        if old is not None and new is not None and old != new:
            labels.append({"field": field, "from": old, "to": new})
    if labels:
        note["profile_label_changes"] = labels
    if earlier.get("source") and latest.get("source") and earlier["source"] != latest["source"]:
        note["comparison_note"] = "These sources may count differently. A lower number alone doesn’t mean you lost progress."
    return {"status": "ok", "since": earlier["observed_at"], "until": latest["observed_at"],
            **note,
            "earlier_source": earlier.get("source"), "latest_source": latest.get("source"),
            "unchanged_unfinished": unchanged_unfinished(earlier, latest),
            "changes": [{"field": key, "from": before[key], "to": after[key], "delta": after[key] - before[key]}
                        for key in comparable if before[key] != after[key]],
            "compared_fields": comparable, "incomparable_fields": sorted(before.keys() ^ after.keys()),
            "only_in_earlier": sorted(before.keys() - after.keys()), "only_in_latest": sorted(after.keys() - before.keys()),
            "coverage": "Comparable observed totals across the two reads. No intervening event history."}


def progress_timeline(baseline: dict | None, later: list[dict], since, limit: int) -> dict:
    """Show each observed transition in order, even when intermediate gains and decreases cancel out."""
    previous = baseline
    entries = []
    for reading in later[:limit]:
        entry = {"observed_at": reading["observed_at"], "source": reading.get("source")}
        if previous is None:
            entry.update(status="first_observation", observed_counts=counters(reading["facts"]))
            if (label := record_card_progress(reading["facts"])) is not None:
                entry["record_card_omnidex_progress"] = {"from": None, "to": label}
        else:
            diff = compare_readings(previous, reading)
            if "comparison_note" in diff:
                entry["comparison_note"] = diff["comparison_note"]
            if "record_card_omnidex_progress" in diff:
                entry["record_card_omnidex_progress"] = diff["record_card_omnidex_progress"]
            if "profile_label_changes" in diff:
                entry["profile_label_changes"] = diff["profile_label_changes"]
            entry.update(compared_with=diff["since"], previous_source=diff["earlier_source"], changes=diff["changes"],
                         comparable_count=len(diff["compared_fields"]), only_in_previous=diff["only_in_earlier"],
                         only_in_this_reading=diff["only_in_latest"])
            if diff["changes"] or diff.get("profile_label_changes"):
                entry["status"] = "values_changed"
            elif diff["compared_fields"]:
                entry["status"] = "comparable_values_unchanged"
            else:
                entry["status"] = "no_comparable_counts"
        entries.append(entry)
        previous = reading
    beginning = {} if since else {"also_check": "The first reading is not when the player began. For how their planet looked or felt "
                                               "back then, look with search_journal_pages, pictures included."}
    return {"status": "observed" if entries else ("no_newer_reading" if baseline else "no_readings"), **beginning,
            "requested_since": since.isoformat() if since else None, "baseline_at": baseline["observed_at"] if baseline else None,
            "readings": entries, "next_since": entries[-1]["observed_at"] if len(later) > limit else None,
            "coverage": "Each change compares consecutive saved readings. A lower total can reflect a source correction. "
                        "These observations do not establish which events happened or exactly when."}


def category_rank(row: dict, focus: CollectionFocus) -> tuple:
    """Rank complete pairs of counts without rounding the fraction explored."""
    fraction = row["collected"] / row["total"] if focus == "least_complete" else 0
    return fraction, row["remaining"], row["category"]


def collection_progress(card: dict, focus: CollectionFocus) -> dict:
    """Rank observed, unfinished categories while keeping incomplete evidence visible."""
    omnidex = card.get("facts", {}).get("omnidex") or {}
    unfinished, complete, unranked = [], [], []
    for entry in _category_counts(omnidex):
        name, have, total = entry["category"], entry["collected"], entry["total"]
        if "reason" in entry or not name or name == "unknown" or have is None or not total or have > total:
            unranked.append(entry)
            continue
        entry.update(remaining=total - have, percent_complete=round(100 * have / total, 2))
        if have == total:
            complete.append(entry)
        else:
            unfinished.append(entry)
    unfinished.sort(key=lambda row: category_rank(row, focus))
    return {"status": "observed" if omnidex.get("categories") is not None else "categories_unavailable",
            "source": card.get("source"), "observed_at": card.get("observed_at"), "focus": focus,
            "latest_card_at": card.get("latest_card_at", card.get("observed_at")),
            "unfinished": unfinished, "complete": complete, "unranked": unranked,
            "coverage": "Category totals from this reading. Individual discoveries and play time are unknown."}


def unchanged_unfinished(earlier: dict, latest: dict) -> list[dict]:
    """Find unfinished categories with the same counts at both ends, least complete first."""
    if not earlier.get("source") or earlier["source"] != latest.get("source"):
        return []

    def comparable(card):
        return {row["category"]: row for row in collection_progress(card, "least_complete")["unfinished"]}

    previous = comparable(earlier)
    return [row for name, row in comparable(latest).items() if previous.get(name) == row]


def collection_suggestion(card: dict, focus: CollectionFocus = "nearest_finish") -> dict | None:
    """Suggest an unfinished category using the player's chosen meaning of progress."""
    ranked = collection_progress(card, focus)["unfinished"]
    if not ranked:
        return None
    entry = ranked[0]
    other: CollectionFocus = "nearest_finish" if focus == "least_complete" else "least_complete"
    alternate = min(ranked, key=lambda row: category_rank(row, other))
    reason = "It has the lowest completion percentage" if focus == "least_complete" else "It has the fewest discoveries left"
    return {"action": f"Open the {entry['category']} category in your Omnidex.", "category": entry["category"],
            **({"alternative_focus": {"focus": other, "category": alternate["category"]}}
               if alternate["category"] != entry["category"] else {}),
            "source": card["source"], "observed_at": card["observed_at"],
            "latest_card_at": card.get("latest_card_at", card["observed_at"]),
            "reason": f"{reason}. {entry['collected']} of {entry['total']} recorded, {entry['remaining']} remaining.",
            "reward_lookup": "plan_omnidex_rewards",
            "coverage": "The card does not identify which entries remain."}
