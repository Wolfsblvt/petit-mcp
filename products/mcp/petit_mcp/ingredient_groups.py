"""Complete a dish slot's ingredient list from the whole public item tables.

A public recipe card names at most six example ingredients for a slot and states how many items really fit.
The crop, forage and critter tables mark each member's group, so the full list can be rebuilt here without
sending a player's items anywhere. A slot is complete only when the rebuilt list agrees with the card's own
total. Otherwise the answer says that more ingredients may fit.
"""

import asyncio
import re
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

from . import catalogue

# A graded slot accepts only items cooked at that grade. The tables carry the same numeric grade.
GRADES = {"rare": 2, "stellar": 3}
# A card lists at most this many examples, so a group this small is always shown whole.
SMALL_GROUP = 6
# Cheap unheld choices shown beside the stacks a player holds. The remainder is counted, not listed.
EXAMPLE_COUNT = 3

Listed = Callable[[dict], bool]


@dataclass
class Groups:
    """Public items by group key, with the group each creature belongs to."""

    members: dict[str, list[dict]] = field(default_factory=dict)
    creature_group: dict[str, str] = field(default_factory=dict)


_built: dict[tuple[int, ...], tuple[tuple[list, ...], Groups]] = {}


def holding(item_ids) -> Listed:
    """List the items a caller holds or asked about. Everything else is summarized."""
    wanted = frozenset(item_ids)
    return lambda item: item["id"] in wanted


def _price(value) -> int | float | None:
    value = value.get("value") if isinstance(value, dict) else value
    return value if type(value) in (int, float) and value >= 0 else None


def _summary(item: dict, language: str) -> dict:
    price = _price(item.get("sellPrice"))
    return {**catalogue.item_summary(item, language), **({"sell_price": price} if price is not None else {})}


def _grade(row: dict, table: str):
    """Plants record the grade they cook at. Creatures record it as their star rarity."""
    value = row.get("cookingGrade") if table != "critter" else _price(row.get("rarity"))
    return value if type(value) is int else None


async def read_groups(language: str, *, creatures: bool = False) -> Groups | None:
    """Group the whole public tables by key, or None when a table cannot be read."""
    langs = "eng" if language == "eng" else f"{language},eng"
    names = ("crop", "forage", "critter") if creatures else ("crop", "forage")
    answers = await asyncio.gather(*(catalogue.fetch(f"/{name}", langs=langs) for name in names))
    tables = [answer.get("data") for answer in answers]
    if any(answer["status"] != "ok" for answer in answers) or not all(isinstance(data, list) for data in tables):
        return None
    # A cached answer keeps one list object, so identity says the index is still current.
    key = (len(names), *map(id, tables))
    if (cached := _built.get(key)) is not None and all(a is b for a, b in zip(cached[0], tables, strict=True)):
        return cached[1]
    groups = Groups()
    for table, rows in zip(names, tables, strict=True):
        for row in rows:
            if not isinstance(row, dict) or not isinstance(row.get("id"), str):
                continue
            if table == "critter":
                keys = [row["classKey"]] if isinstance(row.get("classKey"), str) else []
                if keys:
                    groups.creature_group[row["id"]] = keys[0]
            else:
                keys = [group["key"] for group in row.get("countsAs") or []
                        if isinstance(group, dict) and isinstance(group.get("key"), str)]
            member = {**_summary(row, language), "grade": _grade(row, table)}
            for group_key in keys:
                groups.members.setdefault(group_key, []).append(member)
    _built.clear()
    _built[key] = (tuple(tables), groups)
    return groups


def _needs_table(option: dict) -> bool:
    if not isinstance(option, dict) or not isinstance(option.get("classKey"), str):
        return False
    # A partial group still gains the player's own stacks from the tables, though it stays partial.
    return bool(option.get("partial")) or (type(option.get("count")) is int and option["count"] > len(option.get("fits") or []))


def needs_groups(slot: dict) -> bool:
    """A card whose examples already match its total needs no table."""
    return any(map(_needs_table, slot.get("options") or []))


def needs_creatures(slot: dict) -> bool:
    """Only a slot with creature examples needs the larger creature table."""
    return any(isinstance(fit, dict) and fit.get("kind") == "critter"
               for option in slot.get("options") or [] if isinstance(option, dict)
               for fit in option.get("fits") or [])


def _option_keys(option: dict, groups: Groups) -> set[str]:
    """A mixed group such as Fish is the union of the creature groups its examples belong to."""
    keys = {option["classKey"]} if isinstance(option.get("classKey"), str) else set()
    keys |= {groups.creature_group[fit["id"]] for fit in option.get("fits") or []
             if isinstance(fit, dict) and fit.get("id") in groups.creature_group}
    return keys


def complete_slot(slot: dict, groups: Groups | None, language: str, listed: Listed | None = None) -> dict:
    """Return the slot's choices: every listed stack, a few cheap others and how many more fit."""
    options = [option for option in slot.get("options") or [] if isinstance(option, dict)]
    grade = slot.get("grade")
    wanted = GRADES.get(grade) if isinstance(grade, str) else None
    # An unfamiliar grade cannot be matched to the tables, so only the card's own examples count.
    usable = groups if grade is None or wanted is not None else None
    fits: dict[str, dict] = {}
    agrees = True
    for option in options:
        mine = {item["id"]: _summary(item, language) for item in option.get("fits") or [] if item.get("id")}
        if usable is not None:
            for key in _option_keys(option, usable):
                for member in usable.members.get(key, ()):
                    if grade is None or member["grade"] == wanted:
                        mine.setdefault(member["id"], {name: value for name, value in member.items() if name != "grade"})
        count = option.get("count")
        # A card with no total makes no claim beyond its own partial flag.
        agrees &= not option.get("partial") and (type(count) is not int or len(mine) == count)
        for item_id, item in mine.items():
            fits.setdefault(item_id, item)
    if len(fits) <= SMALL_GROUP:
        chosen = list(fits.values())
    else:
        chosen = [item for item in fits.values() if listed is not None and listed(item)]
        held = {item["id"] for item in chosen}
        others = sorted((item for item in fits.values() if item["id"] not in held),
                        key=lambda item: (item.get("sell_price", float("inf")), item.get("name") or "", item["id"]))
        chosen.extend(others[:EXAMPLE_COUNT])
    result: dict[str, Any] = {"alternatives": chosen, "options_partial": bool(options) and not agrees}
    if options:
        result["fits_total"] = len(fits)
    if hidden := len(fits) - len(chosen):
        result["other_fits"] = hidden
    return result


# The ingredient lines call any swimmer with a fish class "Fish", and every other sea creature "Seafood".
FISH = {"Freshwater Fish", "Saltwater Fish"}
FOOD_TABLES = ("forage", "crop", "critter")
GRADED_LABEL = re.compile(r"(.+?) \((Rare|Stellar)\)")


def _food_labels(item: dict) -> set[str]:
    labels = {catalogue.localized(group.get("name"), "eng") for group in item.get("countsAs") or [] if isinstance(group, dict)}
    if creature := item.get("creatureClass"):
        creature = catalogue.localized(creature, "eng")
        labels |= {creature, "Fish" if creature in FISH else "Seafood"}
    return labels - {None}


def dishes_to_try(items: dict[str, dict], quantities: dict[str, int], recipes: list[dict]) -> dict[str, int]:
    """Give each dish that these items can go into the number of its ingredients they leave open.

    The item tables link most foods to their dishes but no dish at all to milk, eggs or meat, so the short
    ingredient line on each public recipe fills those in. It is a hint for ordering. The recipe card still decides."""
    linked = {link["id"] for item in items.values() for link in item.get("cooksInto") or []
              if isinstance(link, dict) and isinstance(link.get("id"), str)}
    foods = [(_food_labels(item), _grade(item, item_id.split(".")[0]), quantities.get(item_id, 0))
             for item_id, item in items.items()]
    missing = {}
    for recipe in recipes:
        if not isinstance(recipe, dict) or not isinstance(recipe.get("id"), str):
            continue
        line = next((catalogue.localized(row.get("value"), "eng") for row in recipe.get("extra") or []
                     if isinstance(row, dict) and catalogue.localized(row.get("label"), "eng") == "Ingredients"), None)
        parts = Counter(line.split(" + ")) if line else Counter()
        open_parts = 0
        for part, needed in parts.items():
            graded = GRADED_LABEL.fullmatch(part)
            names = set((graded[1] if graded else part).split(" / "))
            wanted = GRADES[graded[2].casefold()] if graded else None
            held = sum(count for labels, grade, count in foods if labels & names and wanted in (None, grade))
            open_parts += max(0, needed - held)
        if recipe["id"] in linked or parts and open_parts < parts.total():
            missing[recipe["id"]] = open_parts
    return {**dict.fromkeys(linked, max(missing.values(), default=0)), **missing}
