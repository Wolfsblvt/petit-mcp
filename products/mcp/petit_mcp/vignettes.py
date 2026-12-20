"""Plan published Vignette requirements using the player's dated bag counts."""

from collections import Counter
import re

from pydantic import ValidationError

from . import catalogue, farming, gathering
from .visits import GiftReports


async def reference(language: str) -> tuple[dict, list[dict]]:
    """Read the same localized Vignette table for setup planning and attraction lookups."""
    reply = await catalogue.fetch("/datasets/vignettes", langs="eng" if language == "eng" else f"{language},eng")
    if reply["status"] != "ok":
        return reply, []
    data = reply.pop("data")
    groups = data.get("sections") if isinstance(data, dict) else None
    if not isinstance(groups, list) or any(not isinstance(group, dict) or not isinstance(group.get("rows"), list)
                                           for group in groups):
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}, []
    return {**reply, "reference_url": catalogue.SOURCE + "/data/vignettes"}, groups


async def attractions(creature_ids: set[str], language: str) -> dict:
    """Find published setups listing one or more exact targets without sending the target list upstream."""
    source, groups = await reference(language)
    if source["status"] != "ok":
        return source
    setups = []
    for group in groups:
        for row in group["rows"]:
            if not isinstance(row, dict):
                continue
            name = catalogue.localized(row.get("name"), language)
            if not isinstance(name, str) or not name:
                continue
            matches = sorted({ref for item in farming.named(row.get("attracts"), language)
                              if isinstance(ref := item.get("ref"), str) and ref in creature_ids})
            if matches:
                setups.append({"name": name, "section": group.get("id"), "creature_ids": matches})
    setups.sort(key=lambda setup: (-len(setup["creature_ids"]), setup["name"].casefold()))
    return {**source, "setups": setups,
            "coverage": "Listed Vignette attractions are places to try. Check the setup and current catch conditions in game. "
                        "An empty list means no attraction was listed for the matched creatures."}


async def plan(name: str, records: list[dict], language: str, reports: GiftReports | None = None, *,
               planet: dict, include_crafting: bool = False) -> dict:
    query = catalogue.name_key(name)
    if not query:
        raise ValueError("Give the name of a Vignette.")
    reply, groups = await reference(language)
    if reply["status"] != "ok":
        return reply
    matches = []
    for group in groups:
        for row in group["rows"]:
            if not isinstance(row, dict) or ("items" not in row and "other" not in row):
                continue
            keys = catalogue.title_keys(row.get("name"), language)
            if any(query in key for key in keys):
                matches.append((query in keys, group.get("id"), row))
    exact = [match for match in matches if match[0]]
    choices = exact or matches
    result = {**reply,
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
    if include_crafting:
        items = result.get("gathering", {}).get("items", [])
        result["crafting"] = await _crafting(items, records, language, reports, planet)
    return result


async def _crafting(items: list[dict], records: list[dict], language: str, reports: GiftReports | None,
                    planet: dict) -> dict:
    """Compare exact furniture outputs and allocate materials for unambiguous recorded shortages."""
    # Creature-outing lookups import Vignettes without needing the recipe planner.
    from .recipes import MAX_RECIPES, plan_session

    outstanding = {item["item_id"]: item for item in items
                   if item["needed"] != 0 and item["item_id"].startswith("furniture.")}
    if not outstanding:
        return {"status": "no_outstanding_specific_furniture", "items": []}
    source = await catalogue.fetch("/recipe", langs=language)
    if source["status"] != "ok":
        return source
    data = source.pop("data")
    if not isinstance(data, list):
        return {**source, "status": "source_schema_changed"}
    options = {key: {} for key in outstanding}
    for row in data:
        output = row.get("output") if isinstance(row, dict) else None
        key = output.get("id") if isinstance(output, dict) else None
        if not isinstance(key, str) or key not in options:
            continue
        slug, count = row.get("slug"), row.get("outputQty")
        if not isinstance(slug, str) or not catalogue.SEGMENT.fullmatch(slug):
            continue
        quantity = count if type(count) is int and count > 0 else None
        choice = {"slug": slug, "name": catalogue.localized(row.get("name"), language), "output_per_craft": quantity}
        prior = options[key].setdefault(slug, choice)
        if prior["output_per_craft"] != quantity:
            prior["output_per_craft"] = None

    batches = {}
    choices = []
    for key, item in outstanding.items():
        known_need = item["needed"]
        rows = list(options[key].values())
        for row in rows:
            if known_need is not None and (quantity := row["output_per_craft"]):
                row["crafts_for_recorded_shortage"] = (known_need + quantity - 1) // quantity
        choices.append({"item_id": key, "name": item["name"], "needed": known_need, "recipes": rows})
        if len(rows) == 1 and (count := rows[0].get("crafts_for_recorded_shortage")):
            batches[rows[0]["slug"]] = count
    result = {**source, "items": choices,
              "coverage": "Only exact catalogue outputs are shown. Check uncounted furniture, alternate recipes, "
                          "recipe unlocks and material grades in game. An empty recipe list leaves other sources unknown. "
                          "The material plan only covers recorded shortages with one recipe and a known output quantity."}
    if batches and len(batches) <= MAX_RECIPES:
        result["material_plan"] = await plan_session(
            batches, language, planet["uid"], planet["server"], records, reports=reports)
    return result
