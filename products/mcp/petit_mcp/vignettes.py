"""Plan published Vignette requirements using the player's dated bag counts."""

from collections import Counter

from . import catalogue, farming, gathering
from .visits import GiftReports


async def plan(name: str, records: list[dict], language: str, reports: GiftReports | None = None) -> dict:
    query = catalogue.name_key(name)
    if not query:
        raise ValueError("Give the name of a Vignette.")
    reply = await catalogue.fetch("/datasets/vignettes", langs="eng" if language == "eng" else f"{language},eng")
    if reply["status"] != "ok":
        return reply
    data = reply.pop("data")
    groups = data.get("sections") if isinstance(data, dict) else None
    if not isinstance(groups, list):
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    matches = []
    for group in groups:
        if not isinstance(group, dict) or not isinstance(group.get("rows"), list):
            return {"status": "source_schema_changed", "source": catalogue.SOURCE}
        for row in group["rows"]:
            if not isinstance(row, dict) or ("items" not in row and "other" not in row):
                continue
            keys = catalogue.title_keys(row.get("name"), language)
            if any(query in key for key in keys):
                matches.append((query in keys, group.get("id"), row))
    exact = [match for match in matches if match[0]]
    choices = exact or matches
    result = {**reply, "reference_url": catalogue.SOURCE + "/data/vignettes",
              "coverage": "Published community Vignette reference. Compare against the visible setup checklist in game before using the plan. "
                          "If a screenshot disagrees, preserve its visible requirements. Flexible categories need player-confirmed items. "
                          "Recorded bag counts do not establish that a setup is complete."}
    if len(choices) != 1:
        return {**result, "status": "choose_vignette" if choices else "not_found", "matches": [
            {"name": catalogue.localized(row.get("name"), language), "section": section}
            for _, section, row in choices]}
    _, section, row = choices[0]
    items = farming.named(row.get("items"), language)
    result["vignette"] = {"name": catalogue.localized(row.get("name"), language), "section": section,
                          "stars": row.get("stars"), "size": catalogue.localized(row.get("size"), language),
                          "specific_items": items, "other_requirement": catalogue.localized(row.get("other"), language),
                          "placement_rules": catalogue.localized(row.get("rules"), language),
                          "rewards": farming.named(row.get("reward"), language)}
    targets = Counter()
    unresolved = []
    for item in items:
        ref, quantity = item.get("ref"), item.get("qty")
        if isinstance(ref, str) and catalogue.PUBLIC_ITEM.fullmatch(ref) and type(quantity) is int and quantity > 0:
            targets[ref] += quantity
        else:
            unresolved.append(item)
    result["unresolved_specific_items"] = unresolved
    if targets:
        result["gathering"] = await gathering.plan(dict(targets), records, language, reports=reports)
        names = {item.get("ref"): item.get("name") for item in items}
        for item in result["gathering"]["items"]:
            item["name"] = item.get("name") or names.get(item["item_id"])
    return result
