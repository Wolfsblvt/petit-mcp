"""Find sourced Memo instructions and the features that explicitly require them."""

import re

from . import catalogue
from .catalogue import name_key as key, title_keys
from .farming import named, rows


def memo_link(feature):
    # The table publishes prose, not a relationship ID. Join only the explicit named requirement.
    condition = catalogue.localized(feature.get("unlock"), "eng") or ""
    match = re.fullmatch(r'Finish the memo "([^"]+)"\.?', condition)
    return key(match[1]) if match else None


def recipe_clues(plan: dict) -> list[str]:
    """Only a Memo and its own text can name a dish. Feature names and people are context."""
    clues = []
    for entry in plan.get("entries", []):
        candidates = [entry] if entry["kind"] == "memo" else entry["required_memo_entries"]
        for memo in candidates:
            clues.extend(key(memo[field]) for field in ("title", "instruction", "description") if memo[field])
    return clues


async def plan(query, neighbor, language, limit, offset):
    """Search the public table locally, without disclosing a player's search terms or notes."""
    guide = await catalogue.fetch("/datasets/quests", langs="eng" if language == "eng" else f"{language},eng")
    table = guide.pop("data", {})
    if guide["status"] != "ok":
        return guide
    features = rows(table, "feature-unlocks")
    memos = [(section, row) for section in ("neighbor-memos", "planet-memos") for row in rows(table, section)]
    if not features and not memos:
        return {**guide, "status": "source_schema_changed"}
    wanted, person = key(query), key(neighbor)
    matches = []
    linked_memos = {}
    for section, row in memos:
        title = catalogue.localized(row.get("memo"), language)
        if not title:
            continue
        people = named(row.get("neighbor"), language)
        english = key(catalogue.localized(row.get("memo"), "eng"))
        detail = {"kind": "memo", "section": section, "title": title, "neighbors": people,
                  "instruction": catalogue.localized(row.get("unlock"), language),
                  "description": catalogue.localized(row.get("description"), language)}
        if english:
            linked_memos.setdefault(english, []).append(detail)
        if not wanted and not person:
            continue
        names = {key(p.get("name")) for p in people + named(row.get("neighbor"), "eng")}
        refs = {key(p.get("ref")) for p in people}
        if person and person not in names | refs:
            continue
        titles = title_keys(row.get("memo"), language)
        if not wanted or any(wanted in t for t in titles):
            following = [catalogue.localized(f.get("feature"), language) for f in features if english and memo_link(f) == english]
            matches.append((wanted in titles, {**detail, "unlocks_features": following}))
    if not person:
        for feature in features:
            titles = title_keys(feature.get("feature"), language)
            if not titles or (wanted and not any(wanted in t for t in titles)):
                continue
            matches.append((wanted in titles, {"kind": "feature", "title": catalogue.localized(feature.get("feature"), language),
                            "requirement": catalogue.localized(feature.get("unlock"), language),
                            "required_memo_entries": linked_memos.get(memo_link(feature), [])}))
    matches.sort(key=lambda hit: not hit[0])
    end = offset + limit
    return {**guide, "status": "ok" if matches else "no_matches", "total_matches": len(matches),
            "entries": [detail for _, detail in matches[offset:end]], "next_offset": end if end < len(matches) else None,
            "coverage": "Community reference. Descriptions can combine clues from several stages. Only instruction "
                        "contains a listed unlock condition. Check your in-game Memo for the current stage and completion. "
                        "Multiple entries for one required Memo title are "
                        "possible matches for that same requirement."}
