"""Plan published Vignette requirements using the player's dated bag counts."""

from collections import Counter
import re

from pydantic import ValidationError

from . import catalogue, farming, gathering
from .visits import GiftReports


async def plan(name: str, records: list[dict], language: str, reports: GiftReports | None = None, *, planet: dict) -> dict:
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
                          "rewards": farming.named(row.get("reward"), language),
                          "attracts": farming.named(row.get("attracts"), language)}
    targets = Counter()
    unresolved = []
    requirements = []
    for item in items:
        ref, quantity = item.get("ref"), item.get("qty")
        if isinstance(ref, str) and catalogue.PUBLIC_ITEM.fullmatch(ref) and type(quantity) is int and quantity > 0:
            targets[ref] += quantity
            if item.get("name"):
                requirements.append({"name": item["name"], "quantity": quantity, "item_id": ref})
        else:
            unresolved.append(item)
    result["unresolved_specific_items"] = unresolved
    flexible = result["vignette"]["other_requirement"]
    flexible_rows = []
    if flexible:
        for part in flexible.split(";"):
            match = re.fullmatch(r"([^,;/\n]+?)\s+[xX×]\s*([0-9]+)", part.strip())
            if not match or int(match[2]) <= 0:
                break
            flexible_rows.append({"name": match[1].strip(), "quantity": int(match[2]), "flexible": True})
        else:
            requirements.extend(flexible_rows)
    expected = len(items) + (len(flexible.split(";")) if flexible else 0)
    if requirements and len(requirements) == expected and reply.get("observed_at"):
        try:
            draft = gathering.SavedSetup(planet=planet, name=result["vignette"]["name"],
                                         reference_read_at=reply["observed_at"], requirements=requirements)
        except ValidationError:
            result["save_note"] = "Some published requirements could not be represented in a saved checklist. Check the original source."
        else:
            result["setup_draft"] = draft.model_dump(mode="json", exclude_none=True)
            result["save_note"] = "If the player asks to save this goal, pass setup_draft as setup to save_goal and retain size, placement rules and rewards in its note."
    if targets:
        result["gathering"] = await gathering.plan(dict(targets), records, language, reports=reports)
        names = {item.get("ref"): item.get("name") for item in items}
        for item in result["gathering"]["items"]:
            item["name"] = item.get("name") or names.get(item["item_id"])
    return result
