"""Compare a gathering list with the player's last bag count and published item locations."""

import re
from collections import Counter
from datetime import UTC, datetime
from typing import Annotated
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, Field, model_validator

from . import catalogue, giftarium, reference_tables
from .collection import Name
from .ingredients import ItemId, PlanetRole, bag_counts_at
from .visits import GiftReports

Target = Annotated[int, Field(gt=0, le=2**63 - 1, strict=True)]
Targets = Annotated[dict[str, Target], Field(min_length=1, max_length=50)]


class SetupRequirement(BaseModel):
    name: Name
    quantity: Target
    item_id: ItemId | None = Field(default=None, description="Public catalogue ID confirmed by the player for this row, including an item chosen for an unmatched category.")
    flexible: bool | None = Field(default=None, description="A published category requires a player-confirmed eligible item before comparing counts.")


SetupRequirements = Annotated[list[SetupRequirement], Field(min_length=1, max_length=50)]


class SavedSetup(BaseModel):
    """A dated screenshot or published Vignette checklist and choices for one planet."""

    planet: PlanetRole
    requirements: SetupRequirements
    captured_at: AwareDatetime | None = None
    reference_read_at: AwareDatetime | None = Field(default=None, description="Read time returned by plan_vignette for a published checklist; omit for a screenshot.")
    name: Name | None = None
    journal_page_id: UUID | None = Field(default=None, description="Optional source page in the same planet's journal.")

    @model_validator(mode="after")
    def distinct_source(self):
        if self.captured_at and self.reference_read_at:
            raise ValueError("Choose the screenshot capture time or the published reference read time for this checklist.")
        return self


async def compare_saved_setup(goal_id: str, setup: SavedSetup, records: list[dict], language: str,
                              reports: GiftReports) -> dict:
    """Return the comparison and its saved source coordinate without rewriting the goal."""
    result = await plan_setup(setup.requirements, records, language, setup.captured_at, setup_name=setup.name,
                              reference_read_at=setup.reference_read_at, reports=reports)
    return {**result, "role": setup.planet.model_dump(), "goal_id": goal_id,
            "journal_page_id": str(setup.journal_page_id) if setup.journal_page_id else None}


async def plan_setup(requirements: SetupRequirements, records: list[dict], language: str,
                     captured_at: datetime | None = None, *, setup_name: str | None = None,
                     reference_read_at: datetime | None = None,
                     reports: GiftReports | None = None) -> dict:
    """Resolve visible setup rows without treating their required quantities as inventory observations."""
    if captured_at and reference_read_at:
        raise ValueError("Choose the screenshot capture time or the published reference read time for this checklist.")
    result = {"requirements": [row.model_dump(exclude_none=True) for row in requirements],
              "setup_name": setup_name,
              "captured_at": captured_at.isoformat() if captured_at else None,
              "coverage": "Setup requirements are from the supplied screen. Bag counts are dated player reports. "
                          "For player-selected items in unmatched categories, check eligibility in game. "
                          "Unresolved names and unrecorded counts need checking in game."}
    if reference_read_at:
        result.update(reference_read_at=reference_read_at.isoformat(), reference_url=catalogue.SOURCE + "/data/vignettes",
                      coverage="Published Vignette requirements. Compare with the current in-game checklist before building. "
                               "Bag counts are dated player reports. Flexible categories need a player-confirmed eligible item.")
    reference = await catalogue.match_names([row.name for row in requirements], language, inventory_only=True,
                                            selected_ids={row.item_id for row in requirements if row.item_id})
    if reference["status"] != "ok":
        return {**result, "status": "catalogue_unavailable", "name_resolution": reference}

    names, unresolved = resolve_setup_rows(requirements, reference)
    targets = {key: requirements[item["row_index"]].quantity for key, item in names.items()}
    selected_records = [{**row, "name": names[row["item_id"]]["name"]} for row in records if row["item_id"] in names]
    comparison = await plan(targets, selected_records, language, reports=reports) if targets else None
    if comparison:
        for item in comparison["items"]:
            item["name"] = item.get("name") or names[item["item_id"]]["name"]
        status = "partial" if unresolved else comparison["status"]
    else:
        status = "unresolved"
    return {**result, "status": status,
            "name_resolution": {**{key: value for key, value in reference.items() if key != "selected"},
                                "matched": list(names.values()), "unresolved": unresolved},
            "gathering": comparison}


def resolve_setup_rows(requirements: SetupRequirements, reference: dict) -> tuple[dict, list]:
    """Apply the same confirmed-selection and duplicate rules to one saved checklist."""
    matched = reference["matched"]
    uncertain = {row["name"]: row for row in reference["unresolved"]}
    selected = reference.get("selected", {})
    resolved = []
    unresolved = []
    for index, row in enumerate(requirements):
        exact = matched.get(row.name)
        options = [exact] if exact else uncertain[row.name]["candidates"]
        if row.flexible and not row.item_id:
            unresolved.append({"row_index": index, "name": row.name, "reason": "flexible_category", "candidates": []})
            continue
        if row.item_id:
            chosen = next((item for item in options if item["id"] == row.item_id), None)
            if (row.flexible or not options) and row.item_id in selected:
                chosen = {**selected[row.item_id], "match_basis": "player_selected_for_unmatched_requirement"}
            reason = "selection_unavailable"
        else:
            chosen = exact
            reason = uncertain[row.name]["reason"] if not exact else None
        if chosen:
            resolved.append((index, row, chosen))
        else:
            unresolved.append({"row_index": index, "name": row.name, "reason": reason, "candidates": options})

    occurrences = Counter(item["id"] for _, _, item in resolved)
    names = {}
    for index, row, item in resolved:
        item_id = item["id"]
        if occurrences[item_id] != 1:
            unresolved.append({"row_index": index, "name": row.name, "reason": "repeated_item", "candidates": [item]})
            continue
        names[item_id] = {**item, "displayed_name": row.name, "row_index": index}
    return names, unresolved


def compare_counts(targets: dict[str, int], counts: dict[str, dict], *, reports: GiftReports | None = None,
                   aliases: dict[str, set[str]] | None = None, as_of: datetime | None = None) -> dict[str, dict]:
    """Compare dated absolute counts without consulting catalogue locations or assuming current stock."""
    if any(not catalogue.PUBLIC_ITEM.fullmatch(key) for key in targets):
        raise ValueError("Choose public catalogue item IDs for the gathering list.")
    relevant = [counts[key] for key in targets if key in counts]
    current, future = bag_counts_at(relevant, as_of or datetime.now(UTC))
    counts = {row["item_id"]: row for row in current}
    later = {row["item_id"]: row for row in future}
    items = {}
    for key, target in targets.items():
        count = counts.get(key)
        missing = max(0, target - count["quantity"]) if count else None
        gifted = None
        if reports and count and count["quantity"]:
            gifted = reports.after_count(key, count.get("name"), count["observed_at"], aliases=(aliases or {}).get(key, ()))
        if gifted:
            missing = None
        items[key] = {"item_id": key, "target": target, "recorded": count["quantity"] if count else None,
                      "observed_at": count["observed_at"] if count else None, "needed": missing}
        if key in later:
            items[key]["future_count"] = later[key]
        if gifted:
            items[key]["recount"] = {**gifted, "action": "A reported gift may have used this counted item. Check what is left."}
        if count and count.get("source") == "screenshot":
            items[key]["count_source"] = count["source"]
    return items


async def plan(targets: dict[str, int], records: list[dict], language: str, *, reports: GiftReports | None = None,
               aliases: dict[str, set[str]] | None = None) -> dict:
    """Group outstanding targets by listed location while keeping unchecked stacks uncertain."""
    items = compare_counts(targets, {row["item_id"]: row for row in records}, reports=reports, aliases=aliases)
    future_counts = [item["future_count"] for item in items.values() if "future_count" in item]
    outstanding = [key for key, item in items.items() if item["needed"] != 0]
    if not outstanding:
        return {"status": "covered_by_recorded_counts", "items": list(items.values()), "places": []}

    reference, details, names = await _locations(sorted(outstanding), language)
    places = {key: {"needed_items": [], "check_bag_first": []} for key in names}
    for key in outstanding:
        item = items[key]
        item.update(details[key])
        if (offer := item.get("glenn_temporary_offer")) and item["needed"] is not None:
            item["glenn_temporary_offer"] = {**offer, "total_dough_if_available": item["needed"] * offer["unit_dough"]}
        for place in item["location_ids"]:
            places[place]["check_bag_first" if item["needed"] is None else "needed_items"].append(key)
    stops = [{**names[key], "needed_items": place["needed_items"], "check_bag_first": place["check_bag_first"]}
             for key, place in places.items()]
    stops.sort(key=lambda stop: (-len(stop["needed_items"]), -len(stop["check_bag_first"]), stop["id"]))
    shortages = {key: items[key]["needed"] for key in outstanding if items[key]["needed"] is not None}
    return {"status": "planned" if reference["status"] == "ok" else "locations_unavailable",
            "items": list(items.values()), "places": stops, "catalogue": reference,
            **({"future_counts": future_counts} if future_counts else {}),
            **_shopping_estimate(shortages, details),
            **_giftarium_estimate(items),
            "coverage": "Locations are published possibilities. A missing location is unknown. Check uncounted stacks "
                        "before travelling, and confirm planet access and availability in game."}


async def _locations(keys: list[str], language: str) -> tuple[dict, dict, dict]:
    """Resolve public item details and the names of their linked places."""
    # Acquisition facts have translated labels and no stable field ID.
    langs = "eng" if language == "eng" else f"{language},eng"
    reference = await catalogue.fetch("/entities", ids=",".join(keys), langs=langs)
    raw = reference.pop("data", None)
    if not isinstance(raw, list):
        if reference["status"] == "ok":
            reference["status"] = "source_schema_changed"
        raw = []
    entries = {row["id"]: row for row in raw if isinstance(row, dict) and row.get("id") in keys}
    places = {}
    details = {}
    giftarium_ids = set()
    glenn_furniture = set()
    for key in keys:
        detail, locations, glenn, giftarium_piece = acquisition_details(key, entries.get(key, {}), language)
        details[key] = detail
        places.update(locations)
        if glenn:
            glenn_furniture.add(key)
        if giftarium_piece:
            giftarium_ids.add(key)
    for key, offer in (await giftarium.offers(giftarium_ids, language)).items():
        details[key]["giftarium_offer"] = offer
    for key, offer in (await reference_tables.glenn_offers(glenn_furniture)).items():
        details[key]["glenn_temporary_offer"] = offer
    return reference, details, await catalogue.describe_items(list(places.values()), language)


def acquisition_details(key: str, entry: dict, language: str) -> tuple[dict, dict, bool, bool]:
    """Interpret acquisition clues from an already-read public item, without another lookup."""
    facts = []
    shop_prices = set()
    acquisition = []
    clue = None
    glenn_furniture = False
    giftarium_piece = False
    for row in entry.get("extra") or []:
        if not isinstance(row, dict):
            continue
        label = catalogue.localized(row.get("label"), language)
        value = catalogue.localized(row.get("value"), language)
        facts.append({"label": label, "value": value})
        field = catalogue.localized(row.get("label"), "eng")
        english_value = catalogue.localized(row.get("value"), "eng")
        if key.startswith("furniture.") and reference_tables.is_glenn_furniture_source(field, english_value):
            glenn_furniture = True
        if field in {"How to get", "Obtained from"} and isinstance(value, str) and value.strip():
            acquisition.append(value)
        if key.startswith("furniture.") and giftarium.is_redemption_clue(field, english_value):
            giftarium_piece = True
        if field == "How to get":
            # Only this acquisition clue names a supported shop and currency. Ignore sellPrice.
            if match := re.fullmatch(r"Glenn's Goods: ([1-9][0-9]*) Dough", english_value or ""):
                shop_prices.add(int(match[1]))
        if clue or not value:
            continue
        if field in {"How to get", "Obtained from"}:
            clue = value
        elif field in {"Picked from", "Grows on", "Grown from", "Found in"}:
            clue = f"{label} {value}"
    locations = {}
    for location in entry.get("locations") or []:
        if isinstance(location, dict) and isinstance(location.get("id"), str) and location["id"]:
            locations[location["id"]] = location
    detail = {"name": catalogue.localized(entry.get("name"), language), "catalogue_details": facts,
              "location_ids": list(locations)}
    if clue:
        detail["clue"] = clue
    if acquisition:
        detail["acquisition_clues"] = list(dict.fromkeys(acquisition))
    if len(shop_prices) == 1:
        detail["glenn_unit_dough"] = shop_prices.pop()
    return detail, locations, glenn_furniture, giftarium_piece


def _giftarium_estimate(items: dict[str, dict]) -> dict:
    """Separate recorded shortages from a budget that assumes unchecked pieces are missing."""
    lines = []
    for key, item in items.items():
        if not (offer := item.get("giftarium_offer")):
            continue
        needed = item["needed"]
        unit = offer["unit_omni_vouchers"]
        line = {"item_id": key, "name": item.get("name") or key, "needed": needed,
                "target": item["target"], "unit_omni_vouchers": unit,
                "subtotal_omni_vouchers": None if needed is None else needed * unit}
        lines.append(line)
    if not lines:
        return {}
    known = sum(line["subtotal_omni_vouchers"] or 0 for line in lines)
    unchecked = sum(line["target"] * line["unit_omni_vouchers"] for line in lines if line["needed"] is None)
    return {"giftarium_estimate": {
        "shop": "Giftarium", "items": lines, "reference_url": giftarium.REFERENCE_URL,
        "known_shortage_omni_vouchers": known,
        "if_unchecked_items_missing_omni_vouchers": known + unchecked if unchecked else None,
        "coverage": "Only priced Giftarium pieces are included. Check the bag, voucher balance and availability in game.",
    }}


def _shopping_estimate(quantities: dict[str, int], details: dict) -> dict:
    """Price only the named gaps with a catalogue purchase clue."""
    lines = []
    for key, quantity in quantities.items():
        item = details.get(key, {})
        if price := item.get("glenn_unit_dough"):
            lines.append({"item_id": key, "name": item.get("name") or key, "quantity": quantity,
                          "unit_dough": price, "subtotal_dough": quantity * price})
    if not lines:
        return {}
    return {"shopping_estimate": {
        "shop": "Glenn's Goods", "items": lines, "subtotal_dough": sum(row["subtotal_dough"] for row in lines),
        "coverage": "This subtotal assumes you buy every unit listed here. Confirm prices and stock in game.",
    }}


async def include_recipe_stops(plan: dict, language: str) -> None:
    """Group unfilled slots by place without subtracting the already allocated bag a second time."""
    if plan.get("status") != "ok":
        return
    gaps = []
    if "recipes" in plan:
        for recipe in plan["recipes"]:
            for slot in recipe["requirements"]:
                if slot["stock"]["unfilled"]:
                    gaps.append((recipe["slug"], slot, slot["stock"]["unfilled"]))
    else:
        for slot, stock in zip(plan["requirements"], plan["stock_comparison"]["slots"], strict=True):
            if stock["unfilled"]:
                gaps.append((plan.get("slug") or plan.get("name"), slot, stock["unfilled"]))
    if not gaps:
        return
    plan["gathering"] = await recipe_stops(gaps, language)


async def recipe_stops(gaps: list[tuple[str | None, dict, int]], language: str) -> dict:
    """Rank locations by distinct unfilled slots. Multiple substitutes still fill just one slot."""
    keys = sorted({item["id"] for _, slot, _ in gaps for item in slot["alternatives"]
                   if isinstance(item.get("id"), str) and catalogue.PUBLIC_ITEM.fullmatch(item["id"])})
    details = {}
    places = {}
    sources = []
    for start in range(0, len(keys), 50):
        source, rows, names = await _locations(keys[start:start + 50], language)
        sources.append(source)
        details.update(rows)
        places.update(names)
        if source["status"] != "ok":
            break
    stops = {key: {**place, "slots": []} for key, place in places.items()}
    unplaced = []
    shopping = Counter()
    for slug, slot, quantity in gaps:
        # A substitute or grade choice belongs to the player. Count each gap once before grouping places.
        priced = (len(slot["alternatives"]) == 1 and not slot.get("options_partial") and not slot.get("grade")
                  and "glenn_unit_dough" in details.get(slot["alternatives"][0]["id"], {}))
        if priced:
            shopping[slot["alternatives"][0]["id"]] += quantity
        options = {}
        for item in slot["alternatives"]:
            key = item["id"]
            detail = details.get(key, {})
            for location in detail.get("location_ids") or [None]:
                options.setdefault(location, []).append(key)
        for location, choices in options.items():
            group = unplaced if location is None else stops[location]["slots"]
            group.append({"recipe": slug, "label": slot["label"], "unfilled": quantity, "options": choices,
                          **({"in_shopping_estimate": True} if priced else {}),
                          **({"slot_index": slot["slot_index"]} if "slot_index" in slot else {}),
                          "option_summary": _option_summary(choices, details)})
    return {
        "status": "locations_unavailable" if any(row["status"] != "ok" for row in sources) else "planned",
        "catalogue": sources,
        **_shopping_estimate(shopping, details),
        "places": sorted(stops.values(), key=lambda place: (-len(place["slots"]), place["id"])),
        "items": details, "without_location": unplaced,
        "coverage": "Check your bag first. Each recipe slot needs its listed amount once, even if several stops offer it. "
                    "Confirm grades and availability in game.",
    }


def _option_summary(choices: list[str], details: dict) -> str:
    """Keep distinct grades visible but say a shared growing or buying clue just once."""
    groups = {}
    for key in choices:
        item = details.get(key, {})
        groups.setdefault(item.get("clue"), []).append(item.get("name") or key)
    return " or ".join(" or ".join(names) + (f" ({clue})" if clue else "") for clue, names in groups.items())
