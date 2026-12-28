"""Plan published Vignette requirements using the player's dated bag counts."""

from collections import Counter
from datetime import UTC, datetime
from fractions import Fraction
import re
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, Field, ValidationError

from . import catalogue, farming, gathering
from .collection import Name, ReportOffset
from .visits import GiftReports


class ObservedSetupStatus(BaseModel):
    """A player's observation for this call and selected planet."""

    name: Name
    section: Name | None = None
    status: Literal["completed", "incomplete", "unknown"]
    observed_at: AwareDatetime | None = None


SetupStatuses = Annotated[list[ObservedSetupStatus], Field(max_length=100)]
CandidateLimit = Annotated[int, Field(ge=1, le=30)]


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


def specific_requirements(row: dict, language: str) -> tuple[list[dict], dict[str, int], list[dict]]:
    """Aggregate repeated exact requirements and retain rows that cannot be counted."""
    raw = row.get("items", [])
    items = farming.named(raw, language)
    targets = Counter()
    unresolved = []
    if not isinstance(raw, list):
        unresolved.append({"reason": "specific_items_unavailable"})
    else:
        unresolved.extend({"reason": "unreadable_specific_row", "row_index": index}
                          for index, item in enumerate(raw) if not isinstance(item, dict))
    for item in items:
        ref, quantity = item.get("ref"), item.get("qty")
        if isinstance(ref, str) and catalogue.PUBLIC_ITEM.fullmatch(ref) and type(quantity) is int and quantity > 0:
            targets[ref] += quantity
        else:
            unresolved.append({**item, "reason": "missing_exact_item_or_quantity"})
    return items, dict(targets), unresolved


def _names(items: list[dict]) -> dict[str, str]:
    return {item["ref"]: item["name"] for item in items
            if isinstance(item.get("ref"), str) and isinstance(item.get("name"), str)}


def _item_aliases(groups: list[dict], language: str) -> dict[str, set[str]]:
    """Keep public localized and English labels indexed by exact item ID, independent of display language."""
    aliases = {}
    for group in groups:
        for row in group["rows"]:
            items = row.get("items") if isinstance(row, dict) else None
            if not isinstance(items, list):
                continue
            for item in items:
                if not isinstance(item, dict) or not isinstance(item.get("ref"), str):
                    continue
                names = {name for lang in (language, "eng")
                         if isinstance(name := catalogue.localized(item.get("name"), lang), str) and name.strip()}
                aliases.setdefault(item["ref"], set()).update(names)
    return aliases


def _flexible_requirement(row: dict, language: str, unresolved: list[dict]) -> str | None:
    value = catalogue.localized(row.get("other"), language)
    if isinstance(value, str) and value.strip():
        return value
    if row.get("other"):
        unresolved.append({"reason": "flexible_requirement_unavailable"})
    return None


def _interest_matches(value, interest: str | None, language: str) -> list[dict]:
    if interest is None or not isinstance(value, list):
        return []
    key = catalogue.name_key(interest)
    return [farming.named([item], language)[0] for item in value
            if isinstance(item, dict) and (key in catalogue.title_keys(item.get("name"), language)
                                           or isinstance(item.get("ref"), str) and key == catalogue.name_key(item["ref"]))]


def _candidate(row: dict, section: str | None, counts: dict[str, dict], language: str, reports: GiftReports,
               planet: dict, observed: list[ObservedSetupStatus], aliases: dict[str, set[str]], as_of: datetime) -> dict:
    items, targets, unresolved = specific_requirements(row, language)
    names = _names(items)
    compared = gathering.compare_counts(targets, counts, reports=reports, aliases=aliases, as_of=as_of)
    known = [item for item in compared.values() if item["needed"] is not None]
    uncertain = [item for item in compared.values() if item["needed"] is None]
    flexible = _flexible_requirement(row, language, unresolved)
    if not targets and not unresolved and not flexible:
        unresolved.append({"reason": "no_countable_published_requirements"})
    name = catalogue.localized(row.get("name"), language)
    if not isinstance(name, str) or not name.strip():
        name = catalogue.localized(row.get("name"), "eng")
    return {"name": name, "section": section, "stars": row.get("stars"),
            "size": catalogue.localized(row.get("size"), language),
            "placement_rules": catalogue.localized(row.get("rules"), language),
            "other_requirement": flexible, "rewards": farming.named(row.get("reward"), language),
            "attracts": farming.named(row.get("attracts"), language),
            "specific_items": [{**item, "name": names.get(key)} for key, item in compared.items()],
            "unresolved_specific_items": unresolved,
            "recorded_available_quantity": sum(item["target"] - item["needed"] for item in known),
            "known_missing_quantity": sum(item["needed"] for item in known),
            "unknown_count_quantity": sum(item["target"] for item in uncertain),
            "unknown_count_items": len(uncertain), "specific_quantity": sum(targets.values()),
            "bag_evidence": "dated_counts" if known else "no_comparable_counts",
            "observed_setups": [observation.model_dump(mode="json") for observation in observed],
            "verify": ["Check the current in-game checklist, setup status, unlock and placement conditions.",
                       *(["Confirm eligible items for the flexible requirement."] if flexible else []),
                       *(["Resolve unavailable specific requirement rows."] if unresolved else []),
                       *(["Recount unknown or gift-affected items."] if uncertain else []),
                       *(["Resolve conflicting observed setup statuses."] if len({o.status for o in observed}) > 1 else [])],
            "plan_arguments": {**planet, "name": name, "language": language,
                               **({"section": section} if isinstance(section, str) else {})}}


def _rank(candidate: dict) -> tuple:
    """Favor positive bag evidence without turning an unchecked quantity into a small shortage."""
    stars = candidate["stars"]
    return (candidate["bag_evidence"] == "no_comparable_counts",
            bool(candidate["unresolved_specific_items"]),
            -Fraction(candidate["recorded_available_quantity"], candidate["specific_quantity"] or 1),
            len(candidate["unresolved_specific_items"]), candidate["unknown_count_quantity"],
            candidate["known_missing_quantity"], bool(candidate["other_requirement"]),
            -(stars if type(stars) is int else 0), catalogue.name_key(candidate["name"]), str(candidate["section"]))


async def candidates(records: list[dict], language: str, reports: GiftReports, *, planet: dict,
                     creature: str | None = None, reward: str | None = None,
                     observed_setups: SetupStatuses | None = None, offset: ReportOffset = 0,
                     limit: CandidateLimit = 5) -> dict:
    """Rank each published checklist independently against the same dated bag, with one public table read."""
    source, groups = await reference(language)
    if source["status"] != "ok":
        return source

    rows = []
    skipped = 0
    progression_rows = 0
    for group in groups:
        # The public directory also publishes a Decorating Skill levels/rewards table alongside setups.
        if group.get("id") == "decorating-skill":
            progression_rows += len(group["rows"])
            continue
        for row in group["rows"]:
            if not isinstance(row, dict) or not catalogue.title_keys(row.get("name"), language) or (
                    "items" not in row and "other" not in row):
                skipped += 1
                continue
            rows.append((group.get("id"), row))

    # Resolve observations against the entire directory, before applying interest filters.
    observations = {}
    unresolved_observations = []
    for observation in observed_setups or []:
        matches = [index for index, (section, row) in enumerate(rows)
                   if catalogue.name_key(observation.name) in catalogue.title_keys(row.get("name"), language)
                   and (observation.section is None or observation.section == section)]
        if len(matches) == 1:
            observations.setdefault(matches[0], []).append(observation)
        else:
            unresolved_observations.append({**observation.model_dump(mode="json"), "matches": len(matches)})

    counts = {row["item_id"]: row for row in records}
    as_of = datetime.now(UTC)
    aliases = _item_aliases(groups, language)
    ranked = []
    excluded_completed = 0
    for index, (section, row) in enumerate(rows):
        creature_matches = _interest_matches(row.get("attracts"), creature, language)
        reward_matches = _interest_matches(row.get("reward"), reward, language)
        if (creature and not creature_matches) or (reward and not reward_matches):
            continue
        observed = observations.get(index, [])
        if {observation.status for observation in observed} == {"completed"}:
            excluded_completed += 1
            continue
        summary = _candidate(row, section, counts, language, reports, planet, observed, aliases, as_of)
        ranked.append({**summary, "matching_creatures": creature_matches, "matching_rewards": reward_matches})

    ranked.sort(key=_rank)
    page = [{**summary, "rank": offset + index + 1} for index, summary in enumerate(ranked[offset:offset + limit])]
    incomplete = sum(bool(candidate["unresolved_specific_items"]) for candidate in ranked)
    return {**source, "role": planet, "status": "partial" if skipped or not rows or incomplete else "ok",
            "interest": {"creature": creature, "reward": reward}, "directory_candidates": len(rows),
            "unusable_directory_rows": skipped, "decorating_skill_rows": progression_rows,
            "candidates_with_unresolved_requirements": incomplete,
            "excluded_completed": excluded_completed,
            "unresolved_observations": unresolved_observations, "total_candidates": len(ranked),
            "offset": offset, "next_offset": offset + limit if offset + limit < len(ranked) else None,
            "candidates": page, "ranking": "Comparable dated counts first, then no unresolved published rows, larger recorded share of exact required quantities, "
            "fewer unresolved rows, fewer uncounted units, fewer known missing units, no listed flexible category, then more listed stars. "
            "Interests filter only listed exact names or IDs. Every candidate uses the same bag independently; quantities are not reserved.",
            "coverage": "Only the returned community directory is compared. Missing rows, rewards or attractions are unknown. "
            "Counts are dated reports, and later gifts can invalidate them. Zero known missing does not resolve unchecked requirements. "
            "No rank establishes completion, unlock, rewards earned or readiness. Confirm in game. "
            "Use plan_vignette with plan_arguments and include_crafting=true for acquisition, shopping and materials."}


async def attractions(creature_ids: set[str] | None, language: str, *, include_details: bool = False) -> dict:
    """Find published setups for exact targets, or all listed attractions when IDs are unspecified."""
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
            matches = {ref: item.get("name") or ref for item in farming.named(row.get("attracts"), language)
                       if isinstance(ref := item.get("ref"), str)
                       and (creature_ids is None or ref in creature_ids)}
            if not matches:
                continue
            section = group.get("id")
            ids = sorted(matches)
            setup = {"name": name, "section": section, "creature_ids": ids}
            if include_details:
                setup.update(creatures=[matches[ref] for ref in ids],
                             plan_arguments={"name": name, "section": section, "language": language})
            setups.append(setup)
    setups.sort(key=lambda setup: (-len(setup["creature_ids"]), setup["name"].casefold()))
    return {**source, "setups": setups,
            "coverage": "Listed Vignette attractions are places to try. Check the setup and current catch conditions in game. "
                        "An empty list means no attraction was listed in this selection."}


async def plan(name: str, records: list[dict], language: str, reports: GiftReports | None = None, *,
               planet: dict, include_crafting: bool = False, section: str | None = None) -> dict:
    query = catalogue.name_key(name)
    if not query:
        raise ValueError("Give the name of a Vignette.")
    reply, groups = await reference(language)
    if reply["status"] != "ok":
        return reply
    matches = []
    for group in groups:
        if section is not None and section != group.get("id"):
            continue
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
    items, targets, unresolved = specific_requirements(row, language)
    result["vignette"] = {"name": catalogue.localized(row.get("name"), language), "section": section,
                          "stars": row.get("stars"), "size": catalogue.localized(row.get("size"), language),
                          "specific_items": items, "other_requirement": _flexible_requirement(row, language, unresolved),
                          "placement_rules": catalogue.localized(row.get("rules"), language),
                          "rewards": farming.named(row.get("reward"), language),
                          "attracts": farming.named(row.get("attracts"), language)}
    requirements = []
    for item in items:
        ref, quantity = item.get("ref"), item.get("qty")
        if isinstance(ref, str) and catalogue.PUBLIC_ITEM.fullmatch(ref) and type(quantity) is int and quantity > 0:
            if item.get("name"):
                requirements.append({"name": item["name"], "quantity": quantity, "item_id": ref})
    result["unresolved_specific_items"] = unresolved
    flexible = result["vignette"]["other_requirement"]
    if not targets and not unresolved and not flexible:
        unresolved.append({"reason": "no_countable_published_requirements"})
    if unresolved:
        result["status"] = "partial"
        result["coverage"] += " Some published requirements are unavailable or unclear. Check the in-game checklist before setup."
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
    if requirements and not unresolved and len(requirements) == expected and reply.get("observed_at"):
        try:
            draft = gathering.SavedSetup(planet=planet, name=result["vignette"]["name"],
                                         reference_read_at=reply["observed_at"], requirements=requirements)
        except ValidationError:
            result["save_note"] = "Some published requirements could not be represented in a saved checklist. Check the original source."
        else:
            result["setup_draft"] = draft.model_dump(mode="json", exclude_none=True)
            result["save_note"] = "If the player asks to save this goal, pass setup_draft as setup to save_goal and retain size, placement rules and rewards in its note."
    if targets:
        names = _names(items)
        comparison = await gathering.plan(targets, records, language, reports=reports, aliases=_item_aliases(groups, language))
        if unresolved:
            if comparison["status"] == "covered_by_recorded_counts":
                comparison["status"] = "partial"
            comparison["coverage"] = (comparison.get("coverage", "") +
                                      " Only comparable exact requirements are included. Check the incomplete checklist in game.").strip()
        result["gathering"] = comparison
        for item in comparison["items"]:
            item["name"] = item.get("name") or names.get(item["item_id"])
    if include_crafting:
        items = result.get("gathering", {}).get("items", [])
        result["crafting"] = await _crafting(items, records, language, reports, planet)
    return result


async def _crafting(items: list[dict], records: list[dict], language: str, reports: GiftReports | None,
                    planet: dict) -> dict:
    """Compare exact furniture outputs and allocate materials for unambiguous recorded shortages."""
    # Creature-outing lookups import Vignettes without needing the recipe planner.
    from .recipes import MAX_RECIPES, output_options, plan_session

    outstanding = {item["item_id"]: item for item in items
                   if item["needed"] != 0 and item["item_id"].startswith("furniture.")}
    if not outstanding:
        return {"status": "no_outstanding_specific_furniture", "items": []}
    source = await output_options(set(outstanding), language)
    if source["status"] != "ok":
        return source
    options = source.pop("outputs")

    batches = {}
    choices = []
    for key, item in outstanding.items():
        known_need = item["needed"]
        rows = options[key]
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
