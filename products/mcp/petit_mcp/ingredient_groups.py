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
from .ingredients import compare_stock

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


def listed_price(value) -> int | float | None:
    value = value.get("value") if isinstance(value, dict) else value
    return value if type(value) in (int, float) and value >= 0 else None


def _summary(item: dict, language: str) -> dict:
    price = sell_price(item)
    return {**catalogue.item_summary(item, language), **({"sell_price": price} if price is not None else {})}


def sell_price(item: dict) -> int | float | None:
    """Normal sell value of this exact catalogue item, including its grade."""
    price = item.get("sellPrice")
    amount = listed_price(price)
    if amount is None and isinstance(price, dict):
        return listed_price(price.get("game"))
    return amount


def creature_rarity(row: dict) -> str:
    """The game calls a tier 3 creature rare when it is first caught, and uses the same tier names for furniture."""
    return {2: "uncommon", 3: "rare"}.get(listed_price(row.get("rarity")), "none listed")


def _grade(row: dict, table: str):
    """Plants record the grade they cook at. Creatures record it as their star rarity."""
    value = row.get("cookingGrade") if table != "critter" else listed_price(row.get("rarity"))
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
    groups = build_groups(dict(zip(names, tables, strict=True)), language)
    _built.clear()
    _built[key] = (tuple(tables), groups)
    return groups


def build_groups(tables: dict[str, list], language: str) -> Groups:
    """Build the same group index from public tables already read for a bag review."""
    groups = Groups()
    for table, rows in tables.items():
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
FISH = {"Freshwater Fish", "Saltwater Fish", "Freshwater and Saltwater Fish"}
SEAFOOD = {"Seafood", "Shellfish", "Crab", "Lobster", "Sea Urchin", "Shrimp"}
FOOD_GROUPS = FISH | SEAFOOD | {"Fish", "Grains", "Vegetable", "Vegetables", "Fruit", "Mushroom"}
FOOD_TABLES = ("forage", "crop", "critter")
# Spoken aliases name catalogue groups. Membership always comes from the item tables.
SPOKEN_GROUPS = {
    "grain": "Grains", "vegetable": "Vegetables", "getreide": "Grains", "fisch": "Fish", "fische": "Fish",
    "gemüse": "Vegetables", "obst": "Fruit", "frucht": "Fruit", "früchte": "Fruit",
    "pilz": "Mushroom", "pilze": "Mushroom", "pilzen": "Mushroom", "meeresfrüchte": "Seafood",
}
GRADED_LABEL = re.compile(r"(.+?) \((Rare|Stellar)\)")
ACQUISITION = ("How to get", "Obtained from", "Grown from", "Grows on", "Habitat", "Distribution", "Islets",
               "Seed unlocked", "Galaxy")


def _food_labels(item: dict) -> set[str]:
    labels = {catalogue.localized(group.get("name"), "eng") for group in item.get("countsAs") or [] if isinstance(group, dict)}
    if creature := catalogue.localized(item.get("creatureClass"), "eng"):
        labels.add(creature)
        if creature in FISH:
            labels.add("Fish")
        elif creature in SEAFOOD:
            labels.add("Seafood")
    return labels - {None}


def dishes_to_try(items: dict[str, dict], quantities: dict[str, int], recipes: list[dict]) -> dict[str, int]:
    """Give each dish that these items can go into the number of its ingredients they leave open.

    The item tables link most foods to their dishes but no dish at all to milk, eggs or meat, so the short
    ingredient line on each public recipe fills those in. It is a hint for ordering. The recipe card still decides."""
    return dish_bag_fit(items, quantities, recipes)[0]


def _bag_foods(items: dict[str, dict]) -> list[tuple]:
    return [(key, _food_labels(item) | {catalogue.localized(item.get("name"), "eng")},
             _grade(item, key.split(".")[0])) for key, item in sorted(items.items())]


def _fitting(part: str, foods: list[tuple], *, spoken: bool = False) -> list[str]:
    """The held foods one part of an ingredient line takes, such as "Rice (Rare)" or "Fruit / Flower"."""
    graded = GRADED_LABEL.fullmatch(part)
    names = set((graded[1] if graded else part).split(" / "))
    if any(name.endswith(" Dish") for name in names):
        return []  # "Vegetable / Meat Dish" asks for a finished dish, not for a vegetable.
    wanted = GRADES[graded[2].casefold()] if graded else None
    if spoken and names & {"Vegetable", "Vegetables"}:
        names.update(("Vegetable", "Vegetables"))
    return [key for key, labels, grade in foods if labels & names and wanted in (None, grade)]


@dataclass(frozen=True)
class SpokenAmount:
    """A count for one possible ingredient or a whole kind, with no claimed stack identity."""

    name: str
    members: frozenset[str]
    quantity: int | None
    kind: str | None = None


def spoken_options(requirements: list[dict], spoken: tuple[SpokenAmount, ...]) -> tuple[list[dict], dict, set[str]]:
    """Fit a single pool per report. A narrower slot or an unknown amount needs a check."""
    if not spoken:
        return requirements, {}, set()
    demand = sum(slot["quantity"] or 0 for slot in requirements)
    counts = {}
    uncertain = set()
    options = []
    for requirement in requirements:
        members = {item["id"] for item in requirement["alternatives"]}
        added = []
        for index, stock in enumerate(spoken):
            if not (stock.members & members) or stock.quantity == 0:
                continue
            key = f"spoken:{index}"
            check = stock.quantity is None or not stock.members <= members
            added.append({"id": key, "name": stock.name, "check_spoken": check})
            # Unknown stock can suggest a dish, but never confirms its quantities.
            counts[key] = stock.quantity if stock.quantity is not None else demand
            if check:
                uncertain.add(key)
        options.append({**requirement, "alternatives": [*requirement["alternatives"], *added]})
    return options, counts, uncertain


def spoken_dish_fit(items: dict[str, dict], counts: dict[str, int], recipes: list[dict],
                    spoken: tuple[SpokenAmount, ...]) -> dict[str, tuple[int, int, int]]:
    """Rank the catalogue's short ingredient lines before loading the exact cards for a page."""
    foods = _bag_foods(items)
    held = set(counts).union(*(stock.members for stock in spoken if stock.quantity != 0))
    linked = {link["id"] for key in held if key in items for link in items[key].get("cooksInto") or []
              if isinstance(link, dict) and isinstance(link.get("id"), str)}
    priorities = {}
    for recipe in recipes:
        if not isinstance(recipe, dict) or not isinstance(recipe.get("id"), str) or not (line := recipe_fact(recipe, "Ingredients")):
            continue
        slots = [{"label": part, "quantity": 1, "alternatives": [{"id": key} for key in _fitting(part, foods, spoken=True)]}
                 for part in line.split(" + ")]
        slots, pools, uncertain = spoken_options(slots, spoken)
        stock = compare_stock(slots, counts | pools, deferred_items=frozenset(uncertain))
        used = {key for slot in stock["slots"] for key in slot["use"]}
        if used:
            gaps = sum(slot["unfilled"] for slot in stock["slots"])
            priorities[recipe["id"]] = gaps, -len(used), len(used & uncertain)
    last = max((rank[0] for rank in priorities.values()), default=0) + 1
    return {**dict.fromkeys(linked, (last, 0, 0)), **priorities}


def one_short(items: dict[str, dict], quantities: dict[str, int], recipes: list[dict], language: str, *,
              spoken: tuple[SpokenAmount, ...] = ()) -> dict[str, str]:
    """Name the single part each recipe still needs. One stack is never counted for two parts."""
    foods, needs = _bag_foods(items), {}
    for recipe in recipes:
        if not isinstance(recipe, dict) or not isinstance(recipe.get("id"), str) or not (line := recipe_fact(recipe, "Ingredients")):
            continue
        parts = line.split(" + ")
        shown = (recipe_fact(recipe, "Ingredients", language) or line).split(" + ")
        if len(shown) != len(parts):
            shown = parts
        wanted = Counter(parts)
        if not spoken and sum(max(0, count - sum(quantities[key] for key in _fitting(part, foods)))
                              for part, count in wanted.items()) > 1:
            continue
        slots = [{"label": part, "quantity": 1, "alternatives": [{"id": key} for key in _fitting(part, foods, spoken=bool(spoken))]}
                 for part in parts]
        slots, pools, uncertain = spoken_options(slots, spoken)
        used = compare_stock(slots, quantities | pools)["slots"]
        if any(uncertain.intersection(slot["use"]) for slot in used):
            continue
        open_slots = [index for index, slot in enumerate(used) if slot["unfilled"]]
        if len(open_slots) == 1:
            needs[recipe["id"]] = shown[open_slots[0]]
    return needs


def dish_bag_fit(items: dict[str, dict], quantities: dict[str, int], recipes: list[dict],
                 *, priced: bool = False) -> tuple[dict[str, int], dict[str, float]]:
    """Order public recipe leads before loading the exact cards for a page."""
    linked = {link["id"] for item in items.values() for link in item.get("cooksInto") or []
              if isinstance(link, dict) and isinstance(link.get("id"), str)}
    foods = _bag_foods(items)
    prices = {key: sell_price(item) for key, item in items.items()} if priced else {}
    missing, values = {}, {}
    for recipe in recipes:
        if not isinstance(recipe, dict) or not isinstance(recipe.get("id"), str):
            continue
        line = recipe_fact(recipe, "Ingredients")
        parts = Counter(line.split(" + ")) if line else Counter()
        open_parts = 0
        slots = []
        for part, needed in parts.items():
            matching = _fitting(part, foods)
            held = sum(quantities.get(key, 0) for key in matching)
            open_parts += max(0, needed - held)
            if priced:
                slots.append({"label": part, "quantity": needed, "alternatives": [{"id": key} for key in matching]})
        if recipe["id"] in linked or parts and open_parts < parts.total():
            missing[recipe["id"]] = open_parts
            if priced and slots and open_parts == 0:
                allocation = compare_stock(slots, quantities)
                used = [(prices[key], count) for slot in allocation["slots"] for key, count in slot["use"].items()]
                if allocation["status"] == "covered_by_recorded_counts" and all(price is not None for price, _ in used):
                    values[recipe["id"]] = sum(price * count for price, count in used)
                else:
                    missing[recipe["id"]] = sum(slot["unfilled"] or 0 for slot in allocation["slots"])
    return {**dict.fromkeys(linked, max(missing.values(), default=0)), **missing}, values


LISTED_DISHES = 10
# A graded slot reads "Rice (Stellar)", in the player's language too.
SLOT_GRADE = re.compile(r"\s*[(（][^()（）]*[)）]$")


def recipe_fact(recipe: dict, label: str, language: str = "eng") -> str | None:
    """One line of a public recipe's summary, such as its Ingredients or where it is Cooked in."""
    return next((catalogue.localized(row.get("value"), language) for row in recipe.get("extra") or []
                 if isinstance(row, dict) and catalogue.localized(row.get("label"), "eng") == label), None)


def _slots(line: str) -> list[list[str]]:
    """"Vegetable / Meat Dish + Rice (Stellar)" as the labels each slot takes, without grades."""
    return [SLOT_GRADE.sub("", part).split(" / ") for part in line.split(" + ")]


class Pantry:
    """What each food in the public tables counts as, and which dishes have a slot for it."""

    def __init__(self, foods: list[dict], recipes: list[dict], language: str):
        self.language = language
        self.members: dict[str, set[str]] = {}
        self.named: dict[str, set[str]] = {}
        self.foods = {food["id"]: food for food in foods}
        self.titles: dict[str, str] = {}
        self.dishes = []
        for food in foods:
            for label in _food_labels(food):
                self.members.setdefault(label, set()).add(food["id"])
            for key in catalogue.title_keys(food.get("name"), language):
                self.named.setdefault(key, set()).add(food["id"])
        for food in foods:
            for group in [*(food.get("countsAs") or []), {"name": food.get("creatureClass")}]:
                if isinstance(group, dict) and (label := catalogue.localized(group.get("name"), "eng")):
                    self._title(label, catalogue.localized(group["name"], language))
        for recipe in recipes:
            if not isinstance(recipe, dict) or not isinstance(recipe.get("id"), str) or not (line := recipe_fact(recipe, "Ingredients")):
                continue
            slots, shown = _slots(line), recipe_fact(recipe, "Ingredients", language) or line
            here = _slots(shown)
            if [len(slot) for slot in slots] == [len(slot) for slot in here]:
                for label, title in zip(sum(slots, []), sum(here, []), strict=True):
                    self._title(label, title)
            self.dishes.append((recipe, slots, shown))

    def _title(self, label: str, title: str | None) -> None:
        for name in (label, title):
            if name:
                self.titles.setdefault(catalogue.name_key(name), label)
                if label in FOOD_GROUPS:
                    for form in catalogue.singular_forms(name):
                        self.titles.setdefault(catalogue.name_key(form), label)

    def labels(self, said: str) -> set[str]:
        """Slot labels the named food can fill: its own, every wider group it belongs to, and any kind inside a named group."""
        for key in map(catalogue.name_key, (said, *catalogue.singular_forms(said))):
            group = self.titles.get(key)
            foods = self._members(group) if group else self.named.get(key, set())
            if group or foods:
                return {label for label, members in self.members.items()
                        if foods and (foods <= members or members <= foods)} | ({group} if group else set())
        return set()

    def _members(self, group: str) -> set[str]:
        # Some short recipe lines say Vegetable, while the public items use Vegetables.
        return self.members.get(group, self.members.get("Vegetables", set()) if group == "Vegetable" else set())

    def group(self, said: str) -> str | None:
        """Resolve an exact group label, before suggesting similarly named individual items."""
        for form in (said, *catalogue.singular_forms(said)):
            if label := self.titles.get(catalogue.name_key(form)):
                return label if label in FOOD_GROUPS else None
        return None

    def spoken_group(self, said: str, quantity: int | None) -> SpokenAmount | None:
        """Resolve a spoken kind only when the catalogue supplies members for it."""
        label = SPOKEN_GROUPS.get(catalogue.name_key(said)) or self.group(said)
        if label in ("Vegetable", "Vegetables"):
            members = self._members("Vegetable") | self._members("Vegetables")
            return SpokenAmount(said, frozenset(members), quantity, "Vegetables") if members else None
        if label and (members := self._members(label)):
            return SpokenAmount(said, frozenset(members), quantity, label)
        return None

    def acquisition(self, label: str) -> list[dict]:
        """A few public group members with a documented way to find them."""
        examples = []
        seen = set()
        def rank(food):
            distribution = recipe_fact(food, "Distribution")
            grade = recipe_fact(food, "Grade")
            return distribution not in (None, "All Regions"), grade not in (None, "Regular"), food["id"]

        foods = sorted((self.foods[ref] for ref in self._members(label)), key=rank)
        for food in foods:
            name = catalogue.localized(food.get("name"), self.language)
            facts = [{"label": catalogue.localized(line.get("label"), self.language),
                      "detail": catalogue.localized(line.get("value"), self.language)}
                     for line in food.get("extra") or [] if isinstance(line, dict)
                     and catalogue.localized(line.get("label"), "eng") in ACQUISITION]
            if name and name not in seen and facts:
                seen.add(name)
                examples.append({"id": food["id"], "name": name, "where_to_get": facts})
            if len(examples) == 2:
                break
        return examples

    def taking(self, wanted: dict[str, set[str]]) -> list[dict]:
        """Dishes with a separate slot for every named food. Those that name the foods most closely and need little else come first."""
        found = []
        for recipe, slots, shown in self.dishes:
            if (fit := self._place(list(wanted.values()), slots)) is not None:
                found.append((fit, len(slots), recipe, shown))
        return [{"recipe_id": recipe["id"], "slug": recipe.get("slug"), "name": catalogue.localized(recipe.get("name"), self.language),
                 "ingredients": shown,
                 **({"cooked_in": cooked} if (cooked := recipe_fact(recipe, "Cooked in", self.language)) else {})}
                for *_, recipe, shown in sorted(found, key=lambda row: (row[0], row[1], row[2]["id"]))]

    def _place(self, wanted: list[set[str]], slots: list[list[str]]) -> int | None:
        """The smallest total group size over all ways to give each food its own slot. A wide group is a looser fit."""
        if not wanted:
            return 0
        first, rest = wanted[0], wanted[1:]
        fits = []
        for index, slot in enumerate(slots):
            if hits := first.intersection(slot):
                after = self._place(rest, slots[:index] + slots[index + 1:])
                if after is not None:
                    fits.append(after + min(len(self.members.get(label, ())) for label in hits))
        return min(fits, default=None)


async def read_pantry(language: str) -> Pantry | None:
    """The whole public food and recipe tables, so no clue leaves this server."""
    langs = "eng" if language == "eng" else f"{language},eng"
    answers = await asyncio.gather(*(catalogue.fetch(f"/{name}", langs=langs) for name in (*FOOD_TABLES, "recipe")))
    if any(answer["status"] != "ok" or not isinstance(answer.get("data"), list) for answer in answers):
        return None
    *foods, recipes = (answer["data"] for answer in answers)
    return Pantry([row for table in foods for row in table if isinstance(row, dict) and isinstance(row.get("id"), str)],
                  recipes, language)


def dishes_with(pantry: Pantry, named: dict[str, set[str]], unread: list[str]) -> dict:
    """Which listed dishes have a slot for each food the player named."""
    dishes = pantry.taking(named) if named else []
    alone = {} if dishes or len(named) < 2 else {said: pantry.taking({said: labels}) for said, labels in named.items()}
    acquisition = {said: examples for said in named if (label := pantry.group(said))
                   and (examples := pantry.acquisition(label))}
    return {"named": list(named), **({"not_recognised": unread} if unread else {}), "total": len(dishes),
            "dishes": dishes[:LISTED_DISHES],
            **({"where_to_get_ingredients": acquisition} if acquisition else {}),
            **({"no_dish_takes_all": {said: {"total": len(rows), "closest": rows[:3]} for said, rows in alone.items()}} if alone else {}),
            "coverage": "Matched on each dish's public ingredient line, closest first. A food also fits a slot for its wider "
                        "group, such as a tomato in Vegetables. A named quest dish can still be a different one. "
                        "Check slot grades and the recipe card in game."}
