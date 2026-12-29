"""Compare furniture designs independently with one bag, using only whole public tables."""

import asyncio
from collections import Counter
from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field

from . import catalogue, decorating, gathering, ingredient_groups, recipes, spare, starting
from .collection import Name
from .ingredients import ItemCount, compare_stock
from .visits import GiftReports

DESCRIPTION = (
    "What can I craft with 30 wood and some stone for my garden? What can I still make with these leftovers? "
    "Do I have enough for two benches? Check furniture designs against the player's materials. "
    "Pass said_counts by material name or catalogue ID, with quantity null for 'some' and zero only for none. "
    "Use the player's language. No planet needed for spoken counts. With uid and server, use that planet's dated "
    "bag too. Spoken counts replace the same stacks for this check only. For leftovers alone omit the planet. "
    "Use item for a name or kind like bench, place for garden or room, crafts for the requested number of batches. "
    "Show covered choices and what is nearly there, including where to find missing materials. Each choice uses "
    "the same bag independently. Treat if_confirmed as conditional on the exact stack. Explain open counts, "
    "check the design unlock in game and follow next_offset "
    "with the same inputs. For what is worth crafting for Dough, set for_dough, with or without a bag, and give "
    "both listed prices with sale_note. Check sell_materials for designs that lose Dough. "
    "Pass keep_in_bag by catalogue ID for extra holds in the sale comparison. For cooking use find_dishes_from_my_bag."
)
SALE_NOTE = (
    "Listed prices from the game's item tables. No public guide says that Glenn takes furniture, so sell one piece "
    "before making a batch. Keep materials that a goal or an upgrade still needs."
)


class Material(BaseModel):
    """A stack as the player described it. An open amount overrides an older count too."""

    model_config = ConfigDict(extra="forbid")
    name: Name
    quantity: ItemCount | None = None


SaidCounts = Annotated[list[Material], Field(min_length=1, max_length=500)]
Crafts = Annotated[int, Field(ge=1, le=10**9, strict=True)]
Limit = Annotated[int, Field(ge=1, le=12)]
Offset = Annotated[int, Field(ge=0)]


def check_inputs(uid: str | None, server: str | None, said_counts: SaidCounts | None, item: str | None,
                 for_dough: bool = False) -> None:
    if (uid is None) != (server is None):
        raise ValueError("Give both uid and server for a planet, or neither.")
    if not uid and not said_counts and not item and not for_dough:
        raise ValueError("Tell me what materials you have, choose a planet with list_planets or name a design to check.")


def _names(row: dict, language: str) -> set[str]:
    return {catalogue.name_key(name) for lang in (language, "eng")
            if (name := catalogue.localized(row.get("name"), lang))}


def _said(readings: list[Material], materials: dict, language: str) -> tuple[dict, list, dict]:
    """Only exact labels identify stacks. A broad word like wood can name several different materials."""
    aliases = {key: _names(row, language) | {key} for key, row in materials.items()}
    readings_by_id, unresolved, withheld = {}, [], {}
    for reading in readings:
        word = catalogue.name_key(reading.name)
        matches = [key for key, names in aliases.items() if word in names]
        if not matches and language == "eng":
            forms = catalogue.singular_forms(word)
            matches = [key for key, names in aliases.items() if names.intersection(forms)]
        if len(matches) == 1:
            readings_by_id.setdefault(matches[0], []).append(reading)
            continue
        if not matches:
            matches = [key for key, names in aliases.items() if any(word in name for name in names)]
        for key in matches:
            withheld.setdefault(key, []).append(reading)
        unresolved.append({**reading.model_dump(), "reason": "ambiguous" if len(matches) > 1 else "check_name",
                           "candidates": [{"item_id": key, "name": catalogue.localized(materials[key].get("name"), language)}
                                          for key in matches]})
    counts = {}
    for key, group in readings_by_id.items():
        amounts = {reading.quantity for reading in group}
        if len(amounts) == 1:
            counts[key] = amounts.pop()
        else:
            withheld[key] = group
            unresolved.append({"item_id": key, "reason": "conflicting_quantities",
                               "readings": [r.model_dump() for r in group]})
    return counts, unresolved, withheld


def _stock(materials: dict, targets: dict, readings: list[Material], records: list[dict], reports: GiftReports | None,
           language: str) -> tuple[dict, list]:
    said, unresolved, withheld = _said(readings, materials, language)
    saved = {row["item_id"]: row for row in records if row["item_id"] not in said and row["item_id"] not in withheld}
    aliases = {key: _names(row, language) for key, row in materials.items()}
    checked = gathering.compare_counts(targets, saved, reports=reports, aliases=aliases)
    bag = {}
    for key in materials:
        name = catalogue.localized(materials[key].get("name"), language) or key
        if key in said:
            bag[key] = {"name": name, "quantity": said[key], "source": starting.SAID}
        elif key in saved:
            check = checked[key]
            bag[key] = {"name": name, "quantity": check["recorded"] if check["needed"] is not None else None,
                        "observed_at": check["observed_at"], "source": saved[key].get("source")}
            for flag in ("recount", "future_count"):
                if flag in check:
                    bag[key][flag] = check[flag]
        elif key in withheld:
            bag[key] = {"name": name, "quantity": None, "check": "confirm_material"}
            group = withheld[key]
            if len(group) == 1 and group[0].quantity is not None:
                bag[key]["if_confirmed"] = group[0].model_dump()
        else:
            bag[key] = {"name": name, "quantity": None}
    return bag, unresolved


def _reserve(bag: dict, cards: list, items: dict, goals: list, keep: dict, language: str) -> list:
    """Set aside known plans once, after spoken counts have replaced the same dated stacks."""
    counts = {key: max(0, stack["quantity"] - keep.get(key, 0))
              for key, stack in bag.items() if stack["quantity"] is not None}
    public = {**items, **{card["id"]: card for card in cards if isinstance(card, dict) and isinstance(card.get("id"), str)}}
    cards_by_id, slots = spare.public_requirements(public, set(counts), language)
    material_goals = [goal for goal in goals if any(goal.get(field) for field in ("crafts", "setup", "look"))]
    needs, unchecked = spare.commitments(material_goals, {}, cards_by_id, slots, {}, language)
    reserved = Counter()
    for need, slot in zip(needs, compare_stock(needs, counts)["slots"], strict=True):
        reserved.update(slot["use"])
        if slot["unfilled"]:
            unchecked.append({**need["reason"], "ingredient": slot["label"], "unfilled": slot["unfilled"]})
    for key, stack in bag.items():
        if amount := reserved[key] + keep.get(key, 0):
            stack["set_aside"] = amount
            if stack["quantity"] is not None:
                stack["quantity"] = max(0, counts[key] - reserved[key])
    return unchecked


def _clues(row: dict, language: str, labels: tuple[str, ...]) -> dict:
    return {label: value for label in labels if (value := ingredient_groups.recipe_fact(row, label, language))}


def acquisition_clues(row: dict, language: str) -> dict:
    """Keep the published ways to find a material or other item."""
    clues = _clues(row, language, ("Obtained from", "How to get", "Found as", "Dropped when chopping", "Dropped by",
                                   "Picked from", "Grown from", "Grows on", "Distribution", "Habitat", "Islets"))
    if locations := row.get("locations"):
        clues["locations"] = [catalogue.localized(loc.get("name"), language) or loc.get("id")
                              for loc in locations if isinstance(loc, dict)]
    return clues


def _match(piece: dict, recipe: dict, item: str | None, language: str) -> int:
    """Prefer a whole name over a kind or a fragment, including names in the player's language."""
    if not item:
        return 1
    word = catalogue.name_key(item)
    names = _names(piece, language)
    if word in names or word in _names(recipe, language) or word in (piece.get("id"), recipe.get("id"), recipe.get("slug")):
        return 3
    terms = [word, *catalogue.singular_forms(word)] if language == "eng" else [word]
    if any(term in name for term in terms for name in names):
        return 2
    kind = ingredient_groups.recipe_fact(piece, "Type", language)
    categories = (kind, piece.get("subCategory"))
    return int(any(term in catalogue.name_key(value) for term in terms for value in categories if value))


def _compare(recipe: dict, piece: dict, needs: dict, bag: dict, materials: dict, crafts: int, language: str) -> dict:
    name = catalogue.localized(piece.get("name"), language) or catalogue.localized(recipe.get("name"), language)
    design = {"name": name or recipe["id"], "recipe_id": recipe["id"], "slug": recipe.get("slug"),
              "item_id": recipe["output"]["id"], "output_per_craft": recipes.quantity(recipe.get("outputQty"), 1),
              "design_sources": _clues(recipe, language, ("Obtained from", "Found in box"))}
    if not needs:
        return {**design, "status": "incomplete_recipe", "max_crafts": None, "materials": []}
    lines, capacities = [], []
    for key, amount in needs.items():
        stack = bag[key]
        quantity = stack["quantity"]
        required = amount * crafts
        missing = None if quantity is None else max(0, required - quantity)
        if quantity is not None:
            capacities.append(quantity // amount)
        line = {"item_id": key, **stack, "per_craft": amount, "required": required, "missing": missing}
        if possible := line.get("if_confirmed"):
            line["if_confirmed"] = {**possible, "crafts_from_this_stack": possible["quantity"] // amount}
        if missing != 0:
            line["where_to_find"] = acquisition_clues(materials[key], language)
        lines.append(line)
    maximum = min(capacities) if len(capacities) == len(lines) else None
    status = "short" if any(line["missing"] for line in lines) else "check_counts" if maximum is None else "covered"
    return {**design, "status": status, "max_crafts": maximum, "materials": lines}


def _sale(piece: dict, needs: dict | None, materials: dict, output: int | None) -> dict | None:
    """Compare one batch with selling its materials. A price missing on either side leaves nothing to compare."""
    price = ingredient_groups.sell_price(piece)
    costs = [ingredient_groups.sell_price(materials[key]) for key in needs or {}]
    if price is None or output is None or not costs or None in costs:
        return None
    raw = sum(cost * amount for cost, amount in zip(costs, needs.values(), strict=True))
    return {"furniture_dough": price * output, "materials_dough": raw, "gain": price * output - raw}


def _worth(design: dict) -> tuple:
    """A counted bag asks what the whole stack can add. Without one, compare what each Dough of materials turns into."""
    sale = design["sale"]
    return (-sale["gain"] * (design["max_crafts"] or 0), -sale["furniture_dough"] / max(sale["materials_dough"], 1),
            -sale["gain"], design["name"], design["recipe_id"])


def _mentioned(line: dict) -> bool:
    """The player may have named this material and has some of it."""
    return (line.get("source") == starting.SAID or "check" in line) and line.get("if_confirmed", line)["quantity"] != 0


def _named(design: dict) -> int:
    """"Wood and stone" is a wish to use both. Two kinds of wood still answer to one mention."""
    return len({line.get("if_confirmed", {}).get("name") if "check" in line else line["item_id"]
                for line in design["materials"] if _mentioned(line)})


def _lacking(line: dict) -> bool:
    """"Some stone" may be enough. An amount that falls short, or a material nobody mentioned, isn't."""
    quantity = line.get("if_confirmed", line)["quantity"]
    return not _mentioned(line) if quantity is None else quantity < line["required"]


def _rank(design: dict) -> tuple:
    """Put what may already work first, then a single small gap before several, and a known gap before a guess."""
    gaps = [line["missing"] for line in design["materials"] if line["missing"] != 0]
    unchecked = sum(line["quantity"] is None and "source" not in line and "check" not in line
                    for line in design["materials"])
    conditional = any("if_confirmed" in line for line in design["materials"])
    return (design["status"] == "incomplete_recipe", sum(map(_lacking, design["materials"])), unchecked, -_named(design), gaps.count(None),
            design.get("suggested_for") == "either", not conditional, sum(amount for amount in gaps if amount),
            design["name"], design["recipe_id"])


async def find(*, records: list[dict], reports: GiftReports | None, said_counts: SaidCounts | None,
               item: str | None, place: str | None, crafts: int, language: str, limit: int, offset: int,
               item_ids: set[str] | None = None, for_dough: bool = False,
               goals: list[dict] | None = None, keep: dict[str, int] | None = None) -> dict:
    """Read the same four lists for every question. Only a public language code goes upstream."""
    langs = "eng" if language == "eng" else f"{language},eng"
    paths = ("/recipe", "/furniture", "/forage", "/critter")
    tables = await asyncio.gather(*(catalogue.fetch(path, langs=langs) for path in paths))
    for path, table in zip(paths, tables, strict=True):
        if table["status"] != "ok":
            return {**table, "table": path}
        if not isinstance(table.get("data"), list) or not table["data"]:
            return {"status": "source_schema_changed", "table": path, "source": catalogue.SOURCE}
    cards, furniture, forage, creatures = (table["data"] for table in tables)
    pieces = {row["id"]: row for row in furniture if isinstance(row, dict) and isinstance(row.get("id"), str)}
    items = {row["id"]: row for row in forage + creatures if isinstance(row, dict) and isinstance(row.get("id"), str)}
    designs, materials, targets = [], {}, {}
    listed = 0
    for card in cards:
        output = card.get("output") if isinstance(card, dict) else None
        if not isinstance(output, dict) or output.get("kind") != "furniture":
            continue
        if not isinstance(card.get("id"), str) or not isinstance(output.get("id"), str):
            continue
        if item_ids is not None and output["id"] not in item_ids:
            continue
        listed += 1
        needs = recipes.material_requirements(card)
        for key, amount in (needs or {}).items():
            materials[key] = items.get(key, {})
            targets[key] = max(targets.get(key, 0), amount * crafts)
        piece = pieces.get(output["id"], {})
        if place and decorating.suits(piece) not in (place, "either"):
            continue
        if match := _match(piece, card, item, language):
            designs.append((match, card, piece, needs))

    bag, unresolved = _stock(materials, targets, said_counts or [], records, reports, language)
    check_plans = []
    if for_dough and (goals or keep):
        # A goal may have alternatives that don't appear in any furniture recipe.
        extra_items = {key: items.get(key, {}) for key in {row["item_id"] for row in records} - materials.keys()}
        extra_bag, _ = _stock(extra_items, {key: 1 for key in extra_items}, [], records, reports, language)
        bag.update(extra_bag)
        check_plans = _reserve(bag, cards, items, goals or [], keep or {}, language)
    covered, to_check, sell_materials = [], [], []
    best = max((match for match, *_ in designs), default=0)
    for match, card, piece, needs in designs:
        if match != best:
            continue
        sale = _sale(piece, needs, materials, recipes.quantity(card.get("outputQty"), 1)) if for_dough else None
        if for_dough and (sale is None or sale["gain"] == 0):
            continue
        if not item and item_ids is None and (records or said_counts) and not any(bag[key]["quantity"] or "check" in bag[key] or "recount" in bag[key]
                                or "future_count" in bag[key] or "set_aside" in bag[key] or bag[key].get("source") == starting.SAID
                                for key in needs or {}):
            continue
        design = _compare(card, piece, needs, bag, materials, crafts, language)
        if sale:
            design["sale"] = sale
        if place:
            design["suggested_for"] = decorating.suits(piece)
        if sale and sale["gain"] < 0:
            sell_materials.append(design)
        else:
            (covered if design["status"] == "covered" else to_check).append(design)
    covered.sort(key=lambda row: (row.get("suggested_for") == "either", -_named(row), -row["max_crafts"], row["name"]))
    to_check.sort(key=_rank)
    if for_dough:
        covered.sort(key=_worth)
        to_check.sort(key=_worth)
        sell_materials.sort(key=lambda row: (row["status"] != "covered", *_worth(row)))
    end = offset + limit
    return {"status": "ok", "source": catalogue.SOURCE, "observed_at": tables[0].get("observed_at"),
            "designs_listed": listed,
            "said_counts": [reading.model_dump() for reading in said_counts or []],
            "item": item, "place": place, "crafts": crafts, "unresolved": unresolved,
            "covered": covered[offset:end], "to_check": to_check[offset:end],
            "total_covered": len(covered), "total_to_check": len(to_check),
            "next_offset": end if end < max(len(covered), len(to_check), len(sell_materials)) else None,
            "coverage": "Each design uses the same bag separately. Check whether you have its Inspo Card in game. "
                        "An unknown quantity leaves the shortfall and batch limit open. Nothing was saved or used. "
                        "Room and garden suggestions use furniture kinds, not placement rules.",
            **({"sale_note": SALE_NOTE, "sell_materials": sell_materials[offset:end],
                "total_sell_materials": len(sell_materials)} if for_dough else {}),
            **({"check_plans": check_plans} if check_plans else {})}
