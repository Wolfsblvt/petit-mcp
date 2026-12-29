"""Turn a community recipe into requirements for a specified number of crafts."""

import asyncio
import re
from collections import Counter
from datetime import UTC, datetime
from typing import Annotated, Literal, get_args

from pydantic import BeforeValidator, Field

from . import bag_names, catalogue, cooking_value, giftarium, ingredient_groups, recipe_book, reference_tables
from .catalogue import localized
from .collection import Name
from .farming import named, rows
from .planning import is_open_goal
from .ingredients import available_counts, bag_counts_at, largest_batch, plan_from_records
from .visits import GiftReports

RecipeSlug = Annotated[str, Field(pattern=f"^{catalogue.SEGMENT.pattern}$", max_length=120)]
MAX_RECIPES = 20
LOOK_FOR = 3
CraftingList = Annotated[dict[RecipeSlug, Annotated[int, Field(ge=1, strict=True)]], Field(min_length=1, max_length=MAX_RECIPES)]
ChefLevel = Annotated[int, Field(ge=1, strict=True)]
Cookware = Annotated[str, Field(min_length=1, max_length=100)]
DishCategory = Literal["Simple", "Signature", "Banquet", "Secret", "Miracle Feast"]
DishKind = Literal["Main Dish", "Drink", "Dessert", "Grilled Dish", "Stew", "Soup", "Stir-Fry", "Fried Food"]
DISH_WORDS = {"main": "Main Dish", "juice": "Drink", "sweet": "Dessert", "something sweet": "Dessert", "cake": "Dessert",
              "grilled": "Grilled Dish", "stir fry": "Stir-Fry", "stir-fries": "Stir-Fry", "stir fries": "Stir-Fry",
              "fried": "Fried Food", **{kind.casefold(): kind for kind in get_args(DishKind)}}


def _dish_type(value):
    """Take the player's word, such as desserts or something sweet."""
    if not isinstance(value, str):
        return value
    key = catalogue.name_key(value)
    return DISH_WORDS.get(key) or DISH_WORDS.get(key.removesuffix("es")) or DISH_WORDS.get(key.removesuffix("s"), value)


DishType = Annotated[DishKind, BeforeValidator(_dish_type)]
IngredientId = Annotated[str, Field(min_length=1, max_length=160, description="An in-game name or an item ID.")]
FOOD_ID = re.compile(r"(?:crop|forage|critter)\.[0-9]{1,24}")
IngredientQuery = Annotated[str, Field(min_length=1, max_length=160)]
RecipeMarks = Annotated[dict[Name, Literal["learned", "locked", "unknown"]], Field(min_length=1, max_length=200)]
PlanningStates = dict[str, str | dict]

# These Memos name the appliance explicitly. Dish discovery levels are separate.
COOKWARE_MEMOS = {
    "oven": "Try Out New Kitchen Appliances",
    "blender": "More New Kitchen Appliances",
}
# What each appliance is called in the game, so a question in the player's language finds it.
COOKWARE_NAMES = {
    "cooking pot": {"eng": "Cooking Pot", "deu": "Kochtopf", "fra": "Casserole", "spa": "Olla", "por": "Panela", "ita": "Pentola",
                    "rus": "Кастрюля", "tur": "Pişirme Tenceresi", "vie": "Nồi", "tha": "หม้อปรุงอาหาร", "jpn": "鍋",
                    "kor": "냄비", "chs": "煮锅", "cht": "煮鍋"},
    "oven": {"eng": "Oven", "deu": "Ofen", "fra": "Four", "spa": "Horno", "por": "Forno", "ita": "Forno",
             "rus": "Духовая печь", "tur": "Fırın", "vie": "Lò Nướng", "tha": "เตาอบ", "jpn": "オーブン",
             "kor": "오븐", "chs": "烤箱", "cht": "烤箱"},
    "blender": {"eng": "Blender", "deu": "Entsafter", "fra": "Mixeur", "spa": "Licuadora", "por": "Liquidificador",
                "ita": "Frullatore", "rus": "Блендер", "tur": "Blender", "vie": "Máy Ép Trái Cây",
                "tha": "เครื่องคั้นน้ำผลไม้", "jpn": "ミキサー", "kor": "착즙기", "chs": "榨汁机", "cht": "榨汁機"},
}
# Everyday words for the same appliance. The German game, for one, calls its blender a juicer.
COOKWARE_WORDS = {"oven": ("backofen",), "blender": ("mixer", "juicer")}
COOKWARE_KEYS = {catalogue.name_key(name): appliance for appliance, names in COOKWARE_NAMES.items() for name in names.values()}
WITHOUT_SPACES = {"tha", "jpn", "kor", "chs", "cht"}


# Miracle Parade's Life Guide. Recipes name only the cookware, so players went looking for a pot in the world.
HOW_TO_COOK = ("Go to a Cooking Counter, tap Cook, add the ingredients and choose the listed cookware there. "
               "The cookware is a choice at the counter, so don't send the player looking for it.")
# The game's own name for the Cooking Counter. Without it an answer in the player's language makes one up.
COUNTER_NAMES = {"deu": "Küchentheke", "fra": "Comptoir de cuisine", "spa": "Encimera de cocina",
                 "por": "Estação de Culinária", "ita": "Piano cottura", "rus": "Кухонная стойка", "tur": "Yemek Tezgahı",
                 "vie": "Bếp", "tha": "เคาน์เตอร์ทำอาหาร", "jpn": "調理台", "kor": "요리 작업대", "chs": "烹饪台", "cht": "流理臺"}


def cookware_key(name: str | None) -> str:
    """Name an appliance the same way whether a report or a recipe calls it Oven or Ofen."""
    # The Vietnamese catalogue writes a line break inside its blender's name.
    key = catalogue.name_key((name or "").replace("\\n", " "))
    return COOKWARE_KEYS.get(key, key)


def how_to_cook(language: str) -> str:
    name = COUNTER_NAMES.get(language)
    return HOW_TO_COOK if name is None else f"{HOW_TO_COOK} The player's game calls the counter {name}."


def _cookware_guidance(cookware) -> dict:
    """Provide an in-game next step for cookware with a named Memo."""
    memo = COOKWARE_MEMOS.get(catalogue.name_key(localized(cookware, "eng")))
    if memo is None:
        return {}
    return {"cookware_unlock": {
        "memo_query": memo,
        "talk_to": "Mobai",
        "reference_url": f"{catalogue.SOURCE}/data/quests",
        "coverage": "The Memo describes where to get the appliance. Check your Memo in game for its current stage.",
    }}


async def name_memos(answers: list[dict], language: str) -> None:
    """Add the title this player's game shows for each appliance Memo. The English title still finds it here."""
    unlocks = [row["cookware_unlock"] for row in answers if row.get("cookware_unlock")]
    if language == "eng" or not unlocks:
        return
    guide = await catalogue.fetch("/datasets/quests", langs=f"{language},eng")
    titles = {localized(row.get("memo"), "eng"): localized(row.get("memo"), language)
              for row in rows(guide.get("data"), "planet-memos")}
    for unlock in unlocks:
        if title := titles.get(unlock["memo_query"]):
            unlock["memo_name"] = title


async def cookware_asked_about(query: str, language: str) -> dict:
    """The guides never say how to get an appliance, so a question naming one also gets its Memo."""
    said = catalogue.name_key(query)

    def asked(appliance: str) -> bool:
        names = COOKWARE_NAMES[appliance]
        local = names.get(language, names["eng"])
        if language in WITHOUT_SPACES and catalogue.name_key(local) in said:
            return True
        words = (names["eng"], local, *COOKWARE_WORDS[appliance])
        return any(re.search(rf"(?<!\w){re.escape(catalogue.name_key(word))}s?(?!\w)", said) for word in words)

    found = {name: {"name": COOKWARE_NAMES[name].get(language, name.capitalize()), **_cookware_guidance({"eng": name})["cookware_unlock"]}
             for name in COOKWARE_MEMOS if asked(name)}
    await name_memos([{"cookware_unlock": unlock} for unlock in found.values()], language)
    return {"cookware_unlock": found} if found else {}


def secret_recipe_teachers(table: dict, language: str) -> dict[str, list[dict]]:
    """The cooking table links secret recipes to Neighbors by ID, including variants omitted from profiles."""
    teachers = {}
    for row in rows(table, "secret-recipes"):
        for dish in named(row.get("dish"), language):
            recipe_id = dish.get("ref")
            if not isinstance(recipe_id, str) or not re.fullmatch(r"recipe\.[0-9]+", recipe_id):
                continue
            for neighbor in named(row.get("neighbor"), language):
                neighbor_id = neighbor.get("ref")
                if isinstance(neighbor_id, str) and neighbor_id.startswith("neighbor."):
                    teachers.setdefault(recipe_id, {})[neighbor_id] = {
                        "id": neighbor_id, "name": neighbor["name"], "kind": "neighbor", "source": "secret-recipes"}
    return {key: list(entries.values()) for key, entries in teachers.items()}


async def _include_recipe_teachers(locked: list[dict], language: str) -> dict:
    """Match public Secret Recipe labels without passing any player book contents to the catalogue."""
    guide = await catalogue.fetch("/neighbor", langs=language if language == "eng" else f"{language},eng")
    residents = guide.pop("data", None)
    if guide["status"] != "ok":
        return guide
    if not isinstance(residents, list):
        return {**guide, "status": "source_schema_changed"}
    teachers = {}
    for resident in residents:
        if not isinstance(resident, dict) or resident.get("kind") != "neighbor" or not resident.get("id"):
            continue
        fields = resident.get("extra")
        if not isinstance(fields, list):
            continue
        teacher = catalogue.item_summary(resident, language)
        for field in fields:
            if not isinstance(field, dict) or localized(field.get("label"), "eng") != "Secret Recipe":
                continue
            title = localized(field.get("value"), language)
            if not title:
                continue
            prefix, sep, remainder = title.partition(":")
            if sep and catalogue.name_key(prefix) == catalogue.name_key(localized(field.get("label"), language)):
                title = remainder.strip()
            teachers.setdefault(catalogue.name_key(title), {})[teacher["id"]] = teacher
    for row in locked:
        if not row.get("listed_recipe_teachers") and (matches := teachers.get(catalogue.name_key(row["name"]))):
            row["listed_recipe_teachers"] = list(matches.values())
    return {**guide, "coverage": "Exact titles listed under a Neighbor’s Secret Recipe. Check their event in game for the unlock. "
                                "An absent match leaves the source unknown."}


async def compare_book(marks: RecipeMarks, language: str, *, include_unlocks: bool = False) -> dict:
    """Resolve visible recipe labels and retain conflicting marks without writing collection state."""
    result = await catalogue.match_names(list(marks), language, kind="recipe")
    if result["status"] != "ok":
        return {**result, "reported_marks": marks}
    matched = result.pop("matched")
    by_id = {}
    for label, item in matched.items():
        if not re.fullmatch(r"recipe\.[0-9]+", item["id"]):
            result["unresolved"].append({"name": label, "reason": "noncanonical_recipe_id"})
            continue
        row = by_id.setdefault(item["id"], {"recipe_id": item["id"], "name": item["name"],
                                           "slug": item.get("slug"), "marks": {}})
        row["marks"][label] = marks[label]
    discovered = {}
    locked = {}
    for row in by_id.values():
        known = set(row["marks"].values()) - {"unknown"}
        row["reported_state"] = "conflicting" if len(known) > 1 else next(iter(known), "unknown")
        if row["reported_state"] == "learned":
            discovered[row["recipe_id"]] = row["name"]
        elif row["reported_state"] == "locked":
            locked[row["recipe_id"]] = row
    if include_unlocks and locked:
        reference = await discoveries({}, None, None, language, len(locked), 0,
                                      recipe_ids=set(locked), known_items=locked)
        for dish in reference.pop("dishes", []):
            locked[dish["recipe_id"]]["listed_cooking"] = {key: dish[key] for key in ("chef_level", "cookware", "category")}
            if unlock := dish.get("cookware_unlock"):
                locked[dish["recipe_id"]]["cookware_unlock"] = unlock
            if teachers := dish.get("listed_recipe_teachers"):
                locked[dish["recipe_id"]]["listed_recipe_teachers"] = teachers
        result["cooking_reference"] = reference
        without_level = [row for row in locked.values() if row.get("listed_cooking", {}).get("chef_level") is None]
        if without_level:
            result["recipe_teacher_reference"] = await _include_recipe_teachers(without_level, language)
    return {**result, "recipes": list(by_id.values()), "learned_entries_to_review": discovered,
            "coverage": "Only the supplied marks are compared. An unshown or unclear recipe may already be learned. "
                        "A locked mark does not make the dish a wanted entry. This comparison saves nothing."}


async def chef_progress(level: int | None, language: str) -> dict:
    """Return published milestones around and beyond the player's reported level."""
    result = await catalogue.fetch("/datasets/cooking", langs=language)
    if result["status"] != "ok":
        return result
    data = result.pop("data")
    sections = data.get("sections") if isinstance(data, dict) else None
    table = next((section for section in sections if isinstance(section, dict)
                  and section.get("id") == "chef-levels"), None) if isinstance(sections, list) else None
    level_rows = table.get("rows") if table else None
    if not isinstance(level_rows, list) or not level_rows:
        return {**result, "status": "source_schema_changed"}
    milestones = {}
    for row in level_rows:
        if not isinstance(row, dict) or type(row.get("level")) is not int or row["level"] < 1:
            continue
        rank = row["level"]
        milestones[rank] = {"level": rank, "title": localized(row.get("title"), language),
                            "requirement": localized(row.get("requirement"), language),
                            "unlocks": localized(row.get("unlocks"), language)}
    if not milestones:
        return {**result, "status": "source_schema_changed"}
    proficiency = [{"level": row.get("level"), "name": localized(row.get("name"), language),
                    "from_percent": row.get("from"), "batch": localized(row.get("batch"), language)}
                   for row in rows(data, "proficiency")]
    return {**result, "reported_level": level, "current": milestones.get(level),
            "next": milestones.get(level + 1) if level is not None else None, "highest_listed_level": max(milestones),
            "milestones": [milestones[key] for key in sorted(milestones) if level is None or key > level],
            "proficiency": proficiency,
            "coverage": "The level is player-reported. Requirements describe reaching the listed level. "
                        "A missing row or requirement is unknown. Check your actual progress in game."}


def journal_evidence(page: dict) -> dict:
    """Report the state and date of an exact recipe entry without including its notes."""
    entries = page["entries"]
    if not entries:
        return {"source": page["source"], "state": "unrecorded"}
    entry = entries[0]
    return {"source": page["source"], "state": entry["state"], "observed_at": entry["observed_at"]}


def _meal_effects_by_recipe(data: dict, language: str, query: str | None, *, gifted_only: bool) -> dict[str, list[dict]]:
    """Join named effects to their dish IDs. Eating and gift chances have different fields."""
    descriptions = {
        catalogue.name_key(localized(row.get("effect"), "eng")): row for row in rows(data, "meal-effects")
    }
    key = catalogue.name_key(query)
    effects = {}
    for row in rows(data, "dish-effects"):
        if not isinstance(row.get("dish"), list):
            continue
        for field, chance_field, trigger in (("effect", "chance", "eaten"), ("gift", "gift_chance", "gifted")):
            if gifted_only and trigger != "gifted":
                continue
            title = localized(row.get(field), language)
            if not title or (key and not any(key in alias for alias in catalogue.title_keys(row.get(field), language))):
                continue
            details = descriptions.get(catalogue.name_key(localized(row.get(field), "eng")), {})
            chance = row.get(chance_field)
            effect = {"name": title, "when": trigger,
                      "chance_percent": chance if type(chance) in (int, float) and 0 <= chance <= 100 else None,
                      "description": localized(details.get("what"), language),
                      "duration_or_gain": localized(details.get("length"), language)}
            for dish in row["dish"]:
                recipe_id = dish.get("ref") if isinstance(dish, dict) else None
                if isinstance(recipe_id, str):
                    effects.setdefault(recipe_id, []).append(effect)
    return effects


def _meal_effect_choices(data: dict, language: str, *, gifted_only: bool) -> list[dict]:
    """List each published effect once, without its tier, so "fishing" can find the one that helps with it."""
    choices = {}
    for listed in _meal_effects_by_recipe(data, language, None, gifted_only=gifted_only).values():
        for effect in listed:
            name = re.sub(r"\s+[IVX]+$", "", effect["name"])
            choices.setdefault(name, {"name": name, "when": effect["when"], "description": effect["description"]})
    return sorted(choices.values(), key=lambda choice: choice["name"])


async def discoveries(states: PlanningStates, chef_level: int | None, cookware: str | None,
                      language: str, limit: int, offset: int, *, include_discovered: bool = False,
                      ingredient_id: IngredientId | None = None, category: DishCategory | None = None,
                      dish_type: DishType | None = None, recipe_ids: set[str] | None = None, known_items: dict[str, dict] | None = None,
                      meal_effect: Name | None = None, gifted_effects_only: bool = False,
                      recipe_priority: dict[str, int | tuple[int, int, int]] | None = None, minimum_chef_level: int | None = None,
                      prefer_low_cost: bool = False, best_paid_first: bool = False, saved_level: int | None = None,
                      bag_values: dict | None = None, dish_reports: dict | None = None,
                      include_ingredient_lines: bool = False) -> dict:
    """Choose dishes from the public discovery table using the player's stated conditions and journal.

    Best paid first puts the dearest dishes first among those equally far from ready. Dishes above the saved Chef Level follow."""
    result = await catalogue.fetch("/datasets/cooking", langs=language if language == "eng" else f"{language},eng")
    if result["status"] != "ok":
        return result
    data = result.pop("data")
    sale_reference = cooking_value.SaleReference(data)
    sections = data.get("sections") if isinstance(data, dict) else None
    table = next((s for s in sections if isinstance(s, dict) and s.get("id") == "dishes"), None) if isinstance(sections, list) else None
    if not table or not isinstance(table.get("rows"), list):
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    if meal_effect and not rows(data, "dish-effects"):
        return {**result, "status": "meal_effects_unavailable",
                "action": "The catalogue did not supply meal effects. Try your effect again later or compare all dishes."}
    effects = _meal_effects_by_recipe(data, language, meal_effect, gifted_only=gifted_effects_only)
    if meal_effect and not effects:
        return {**result, "status": "choose_meal_effect",
                "meal_effects": _meal_effect_choices(data, language, gifted_only=gifted_effects_only),
                "action": "Ask again with the listed name whose description fits what the player wants to do. "
                          "If none fits, say the catalogue lists no such effect."}
    teachers = secret_recipe_teachers(data, language)
    links = None
    ingredient_lines = {"include_recipe_ingredients": True} if include_ingredient_lines else {}
    if ingredient_id is not None:
        cooking = await catalogue.cooking_uses(ingredient_id, language, **ingredient_lines)
        if cooking["status"] != "ok":
            return cooking
        links = cooking.pop("recipes")
        result["ingredient"] = cooking
    names = links if links is not None else known_items
    if names is None:
        # A page selected using learned marks must never choose the public entity IDs.
        public_refs = [{"id": ref["ref"]} for row in table["rows"] if isinstance(row, dict)
                       and isinstance(row.get("dish"), list) for ref in row["dish"]
                       if isinstance(ref, dict) and isinstance(ref.get("ref"), str)
                       and re.fullmatch(r"recipe\.[0-9]+", ref["ref"])]
        names = await catalogue.describe_items(public_refs, language, **ingredient_lines)
    choices = []
    skipped = 0
    for row in table["rows"]:
        if not isinstance(row, dict) or not isinstance(row.get("dish"), list):
            skipped += 1
            continue
        if category and localized(row.get("category"), "eng") != category:
            continue
        if dish_type and localized(row.get("type"), "eng") != dish_type:
            continue
        station = localized(row.get("cookware"), language)
        english_station = localized(row.get("cookware"), "eng")
        known_stations = {name.casefold() for name in (station, english_station) if isinstance(name, str) and name}
        if cookware and known_stations and cookware.strip().casefold() not in known_stations:
            continue
        level = row.get("chef")
        level = level if type(level) is int and level > 0 else None
        if chef_level is not None and level is not None and chef_level < level:
            continue
        if minimum_chef_level is not None and (level is None or level < minimum_chef_level):
            continue
        dish_category = localized(row.get("category"), language)
        strength = row.get("strength")
        strength = strength if type(strength) is int and strength >= 0 else None
        unknown = []
        if chef_level is not None and level is None:
            unknown.append("chef_level")
        if cookware and not known_stations:
            unknown.append("cookware")
        price = ingredient_groups.listed_price(row.get("priceLow"))
        high = ingredient_groups.listed_price(row.get("priceHigh"))
        for ref in row["dish"]:
            key = ref.get("ref") if isinstance(ref, dict) else None
            if not isinstance(key, str) or not re.fullmatch(r"recipe\.[0-9]+", key):
                skipped += 1
                continue
            if recipe_ids is not None and key not in recipe_ids:
                continue
            if meal_effect and key not in effects:
                continue
            evidence = states.get(key, "unrecorded")
            state = recipe_book.state_of(evidence)
            if links is not None and key not in links:
                continue
            if state == "discovered" and not include_discovered:
                continue
            terms = sale_reference.terms(key, row, (dish_reports or {}).get(key, {}))
            choices.append({"recipe_id": key, "name": localized(ref.get("name"), language), "chef_level": level,
                            "cookware": station, "category": dish_category,
                            "dish_type": localized(row.get("type"), language), "strength": strength,
                            **({"listed_min_sell_price": price} if price is not None else {}),
                            **({"listed_max_sell_price": high} if high is not None else {}),
                            **({"cooking_sale": terms} if bag_values is not None or "fixed_dough" in terms else {}),
                            "journal_state": state, "unconfirmed_conditions": unknown,
                            **({"recipe_evidence": evidence} if isinstance(evidence, dict)
                               and ("recipe_book" in evidence or "future_sources" in evidence) else {}),
                            **({"meal_effects": effects[key]} if key in effects else {}),
                            **({"listed_recipe_teachers": teachers[key]} if key in teachers else {}),
                            **_cookware_guidance(row.get("cookware"))})
    def pay(c):
        if not best_paid_first:
            return ()
        above = saved_level is not None and (c["chef_level"] or 0) > saved_level
        if bag_values is None:
            return above, -c.get("listed_min_sell_price", -1)
        bounds = cooking_value.estimate(c["cooking_sale"], bag_values.get(c["recipe_id"]))
        return above, _sale_order(bounds)

    priority = recipe_priority or {}
    # A dish the bag feeds nothing into comes after every dish it does.
    choices.sort(key=lambda c: (c["recipe_id"] not in priority, priority.get(c["recipe_id"], 0), pay(c),
                                bool(c["unconfirmed_conditions"]), c["journal_state"] != "wanted" and
                                c.get("recipe_evidence", {}).get("collection", {}).get("state") != "wanted",
                                c.get("listed_min_sell_price", float("inf")) if prefer_low_cost else 0,
                                c["chef_level"] is None, c["chef_level"] or 0, c["name"] or "", c["recipe_id"]))
    page = choices[offset:offset + limit]
    for choice in page:
        detail = names[choice["recipe_id"]]
        if links is not None:
            choice["ingredient_match"] = detail["match"]
        choice["slug"] = detail["slug"]
        choice["name"] = choice["name"] or detail["name"]
        if include_ingredient_lines and (line := detail.get("listed_ingredients") or detail.get("ingredients")):
            choice["listed_ingredients"] = line
    await name_memos(page, language)
    return {**result, "dishes": page, "matching_or_unconfirmed": len(choices), "unreadable_entries": skipped,
            "next_offset": offset + limit if offset + limit < len(choices) else None,
            "coverage": "Unrecorded dishes may already be known in game. "
                        "A listed discovery level does not confirm recipe unlocks, ingredient stock or cookware ownership."}


async def reward_dish(states: PlanningStates, language: str, records: list[dict], uid: str, server: str,
                      *, reports: GiftReports | None = None, set_aside: dict | None = None,
                      cookware: dict | None = None, chef_level: int | None = None) -> dict:
    """Choose one dish to check in game when cooking is the nearest reward track."""
    records, future = bag_counts_at(records, datetime.now(UTC))
    has_locks = any(recipe_book.state_of(state) in {"locked", "conflicting", "pending"} for state in states.values())
    options = await discoveries(states, chef_level, None, language, 6 if records or cookware or has_locks else 1, 0)
    if options["status"] != "ok":
        return options
    if not options["dishes"]:
        return {"status": "no_candidate", "source": options["source"]}

    candidates, blocked = [], []
    for row in options["dishes"]:
        station = row.get("cookware")
        appliance = (cookware or {}).get(cookware_key(station))
        if row["journal_state"] in {"locked", "conflicting", "pending"}:
            blocked.append(f"Check the recipe book for {row['name'] or row['recipe_id']}.")
        elif appliance is not None and appliance["value"] != "available":
            blocked.append(f"Check the {station} for {row['name'] or row['recipe_id']}.")
        else:
            candidates.append(row)
    if not candidates:
        return {"status": "check_unlocks", "source": options["source"],
                "action": " ".join(blocked)}
    ranked = await compare_dishes(candidates, records, uid, server, language, first_covered=True,
                                  reports=reports, set_aside=set_aside)
    chosen = ranked[0]
    checks = {
        "check_recent_gifts": "Check the bag after gifting, then confirm grades, the discovery mark, Chef Level and cookware.",
        "covered_by_recorded_counts": "Your recorded quantities cover one dish. Check the discovery mark, Chef Level and cookware in game.",
        "check_ingredient_grades": "Your quantities cover one dish. Check the ingredient grades, discovery mark, Chef Level and cookware.",
        "check_unrecorded_counts": "Check your bag against the recipe slots, then confirm the discovery mark, Chef Level and cookware in game.",
        "need_more_ingredients": "Your recorded bag is short. Check the missing quantities before cooking.",
        "incomplete_recipe": "The published ingredient list is incomplete. Check the recipe in game.",
        "recipe_unavailable": "The ingredient list could not be checked. Confirm it in game.",
    }
    instructions = [row["action"] for row in chosen.get("recount_before_cooking", [])]
    if future:
        instructions.append("Check counts dated after this plan: " + ", ".join(row["item_id"] for row in future) + ".")
    if set_aside:
        instructions.append("The comparison leaves your reserved ingredients aside.")
    if chosen["stock_status"] not in {"covered_by_recorded_counts", "check_ingredient_grades"}:
        instructions.extend(blocked)
    instructions.append(checks[chosen["stock_status"]])
    return {"status": "candidate", "source": options["source"], **chosen, "check": " ".join(instructions),
            **({"future_counts": future} if future else {}), **({"set_aside": set_aside} if set_aside else {}),
            "dishes_compared": len(ranked), "eligible_dishes": options["matching_or_unconfirmed"]}


def quantity(value, crafts: int) -> int | None:
    return value * crafts if type(value) is int and value > 0 else None


def material_requirements(recipe: dict) -> dict[str, int] | None:
    """Add repeated lines before checking a stack. An empty or partial card can't prove a fit."""
    lines = recipe.get("materials")
    if not isinstance(lines, list) or not lines:
        return None
    totals = Counter()
    for line in lines:
        item = line.get("item") if isinstance(line, dict) else None
        key = item.get("id") if isinstance(item, dict) else None
        if not isinstance(key, str) or not catalogue.PUBLIC_ITEM.fullmatch(key):
            return None
        amount = quantity(line.get("qty"), 1)
        if amount is None:
            return None
        totals[key] += amount
    return dict(totals)


async def output_options(item_ids: set[str], language: str) -> dict:
    """Find recipes whose published output is an exact requested item."""
    source = await catalogue.fetch("/recipe", langs=language)
    if source["status"] != "ok":
        return source
    data = source.pop("data")
    if not isinstance(data, list):
        return {**source, "status": "source_schema_changed"}
    return {**source, "outputs": recipes_for_outputs(data, item_ids, language)}


def recipes_for_outputs(data, item_ids: set[str], language: str) -> dict:
    """Find published ways to make an item from an already-read recipe table."""
    options = {key: {} for key in item_ids}
    for row in data:
        output = row.get("output") if isinstance(row, dict) else None
        key = output.get("id") if isinstance(output, dict) else None
        if not isinstance(key, str) or key not in options:
            continue
        slug, count = row.get("slug"), row.get("outputQty")
        if not isinstance(slug, str) or not catalogue.SEGMENT.fullmatch(slug):
            continue
        per_craft = quantity(count, 1)
        choice = {"slug": slug, "name": localized(row.get("name"), language), "output_per_craft": per_craft}
        prior = options[key].setdefault(slug, choice)
        if prior["output_per_craft"] != per_craft:
            prior["output_per_craft"] = None
    return {key: list(choices.values()) for key, choices in options.items()}


async def furniture_acquisition(item: str, units: int, language: str) -> dict:
    """Resolve one furniture piece and return published purchase or crafting information."""
    if re.fullmatch(r"furniture\.[0-9]{1,24}", item):
        key = item
    else:
        match = await catalogue.match_names([item], language, kind="furniture", inventory_only=True, close=12)
        if match["status"] != "ok":
            return match
        if item not in match["matched"]:
            return {**match, "status": "choose_furniture"}
        key = match["matched"][item]["id"]

    langs = f"{language},eng" if language != "eng" else language
    reference = await catalogue.fetch("/entities", ids=key, langs=langs)
    if reference["status"] != "ok":
        return reference
    rows = reference.pop("data")
    if not isinstance(rows, list):
        return {**reference, "status": "source_schema_changed"}
    entity = next((row for row in rows if isinstance(row, dict) and row.get("id") == key
                   and row.get("kind") == "furniture"), None)
    if entity is None:
        return {**reference, "status": "furniture_not_found"}
    details = []
    at_giftarium = False
    at_glenns = False
    for row in entity.get("extra") or []:
        if not isinstance(row, dict):
            continue
        english_label = localized(row.get("label"), "eng")
        if english_label not in {"How to get", "Obtained from"}:
            continue
        if value := localized(row.get("value"), language):
            details.append(value)
        english_value = localized(row.get("value"), "eng")
        if giftarium.is_redemption_clue(english_label, english_value):
            at_giftarium = True
        if reference_tables.is_glenn_furniture_source(english_label, english_value):
            at_glenns = True
    buy_price = entity.get("buyPrice")
    listed_value = buy_price.get("value") if isinstance(buy_price, dict) else None
    options = await output_options({key}, language)
    choices = options.pop("outputs", {}).get(key, [])
    for choice in choices:
        if count := choice["output_per_craft"]:
            choice["crafts_for_quantity"] = (units + count - 1) // count
    result = {**reference, "furniture": catalogue.item_summary(entity, language), "quantity": units,
              "acquisition_clues": details, "recipe_catalogue": options, "crafting_options": choices,
              "coverage": "Acquisition clues and prices come from the public catalogue. Check today's shelf, price and "
                          "recipe unlock in game. An empty recipe list leaves other sources unknown."}
    shops = await reference_tables.read_shops(language)
    if prices := reference_tables.shop_offers(shops[1]).get(key):
        result["shop_prices"] = prices
        if standing := reference_tables.regular_price(prices):
            result["shop_total"] = {"amount": units * standing["price"], "currency": standing["currency"]}
    if listed_value is not None and "shop_total" not in result:
        # A catalogue value alone names no currency.
        result["value_without_currency"] = listed_value
    if len(choices) == 1 and (crafts := choices[0].get("crafts_for_quantity")):
        result["materials"] = await plan(choices[0]["slug"], crafts, language)
    if at_giftarium and (offer := (await giftarium.offers({key}, language)).get(key)):
        result["giftarium_offer"] = {**offer, "total_omni_vouchers": units * offer["unit_omni_vouchers"]}
    if at_glenns and (offer := (await reference_tables.glenn_offers({key}, shops)).get(key)):
        limit = offer["limit_per_purchase"]
        result["glenn_temporary_offer"] = {
            **offer, "total_dough_if_available": units * offer["unit_dough"],
            "purchases_if_available": (units + limit - 1) // limit if limit else None,
        }
    return result


async def plan(slug: str, crafts: int, language: str, *, dish_only: bool = False,
               listed: ingredient_groups.Listed | None = None) -> dict:
    """Keep interchangeable dish ingredients in one slot and scale each slot once.

    A slot reports every item the caller's `listed` test accepts, such as the stacks a player holds,
    a few cheap others and how many more fit. The public tables complete groups the card only samples."""
    result = await catalogue.detail("recipe", slug, language if language == "eng" else f"{language},eng")
    if result["status"] != "ok":
        return result
    recipe = result.pop("data")
    if not isinstance(recipe, dict) or recipe.get("kind") != "recipe":
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    dish = recipe.get("dish") or {}
    if dish_only and (not isinstance(dish, dict) or not dish):
        output = recipe.get("output")
        if recipe.get("materials") or (isinstance(output, dict) and output.get("kind") == "furniture"):
            return {**result, "status": "craft_recipe", "recipe_id": recipe.get("id"),
                    "action": "The card lists a craft. Check the current objective for the name of the dish."}
        return {**result, "status": "dish_card_unconfirmed", "recipe_id": recipe.get("id"),
                "action": "The public card does not provide cooking details. Check the exact recipe card in game."}
    requirements, unreadable = await card_requirements(recipe, crafts, language, listed=listed)
    cookware = _cookware_guidance(dish.get("cookware"))
    await name_memos([cookware], language)
    return {**result, "recipe_id": recipe.get("id"), "name": localized(recipe.get("name"), language),
            **({"ingredient_tables": "unavailable"} if unreadable else {}),
            "crafts": crafts, "expected_output": quantity(recipe.get("outputQty"), crafts),
            "requirements": requirements, "has_listed_requirements": bool(requirements),
            "station": localized(dish.get("cookware"), language), "recipe_source": dish.get("source"),
            **({"how_to_cook": how_to_cook(language)} if dish.get("cookware") else {}),
            **cookware,
            "reference_details": [{"label": localized(row.get("label"), language),
                                   "value": localized(row.get("value"), language)} for row in recipe.get("extra") or []],
            "coverage": "Choose alternatives within each slot. Missing counts or unlisted requirements are unknown. Check your bag and recipe unlock in game."}


async def card_requirements(recipe: dict, crafts: int, language: str, *,
                            listed: ingredient_groups.Listed | None = None, whole_table: bool = False) -> tuple[list, bool]:
    """Scale a public recipe row. A whole-table caller uses only embedded material IDs and names."""
    dish = recipe.get("dish") or {}
    requirements = []
    slots = [slot for slot in dish.get("slots") or [] if isinstance(slot, dict)]
    wide = [slot for slot in slots if ingredient_groups.needs_groups(slot)]
    groups = await ingredient_groups.read_groups(
        language, creatures=any(map(ingredient_groups.needs_creatures, wide))) if wide else None
    for slot in slots:
        requirements.append({"label": localized(slot.get("label"), language),
                             "quantity": quantity(slot.get("qty"), crafts), "grade": slot.get("grade"),
                             **ingredient_groups.complete_slot(slot, groups, language, listed)})

    materials = recipe.get("materials") or []
    names = {} if whole_table else await catalogue.describe_items([row.get("item") or {} for row in materials], language)
    for row in materials:
        ref = row.get("item") or {}
        item = names.get(ref.get("id")) or catalogue.item_summary(ref, language)
        requirements.append({"label": item["name"], "quantity": quantity(row.get("qty"), crafts),
                             "alternatives": [item] if item["id"] else []})

    # Several distinct slots can share a label even when they take different substitutes.
    labels = Counter(slot["label"] for slot in requirements)
    for index, slot in enumerate(requirements):
        if labels[slot["label"]] > 1:
            slot["slot_index"] = index

    return requirements, bool(wide) and groups is None


async def plan_dish_card(recipe_id: str, slug: str | None, language: str, *,
                         listed: ingredient_groups.Listed | None = None) -> dict:
    """Resolve the matching cooking card before using its ingredient requirements."""
    if not slug:
        return {"status": "recipe_slug_unavailable"}
    detail = await plan(slug, 1, language, dish_only=True, listed=listed)
    if detail["status"] in {"ok", "craft_recipe", "dish_card_unconfirmed"} and detail.get("recipe_id") != recipe_id:
        return {"status": "recipe_card_mismatch", "indexed_id": recipe_id, "card_id": detail.get("recipe_id"),
                "action": "The public index and card disagree. Check the exact recipe card in game before using its ingredients."}
    return detail


async def goal_uses(goals: list[dict], ingredient: str, language: str, offset: int) -> dict:
    """Look up each distinct saved recipe once. Only public slugs and material IDs leave the journal."""
    query = catalogue.name_key(ingredient)
    if not query:
        raise ValueError("Enter an ingredient name or an exact item ID.")
    by_id = bool(re.fullmatch(r"[a-z0-9_-]+\.[a-z0-9_.-]+", query))
    orders = {}
    for goal in goals:
        if is_open_goal(goal):
            for slug, count in (goal.get("crafts") or {}).items():
                orders.setdefault(slug, []).append((goal, count))

    page = list(orders)[offset:offset + MAX_RECIPES]
    matches, incomplete = [], []
    batches = {}
    if by_id:
        asked: ingredient_groups.Listed = lambda item: catalogue.name_key(item["id"]) == query
    else:
        asked = lambda item: query in catalogue.name_key(item.get("name"))
    for slug in page:
        recipe = await plan(slug, 1, language, listed=asked)
        slots = recipe.get("requirements") or []
        if not slots:
            incomplete.append(slug)
            continue
        for index, slot in enumerate(slots):
            options = slot["alternatives"]
            partial = slot.get("options_partial", False)
            if not options or partial or slot["quantity"] is None or (
                    not by_id and any(not item.get("name") for item in options)):
                if slug not in incomplete:
                    incomplete.append(slug)
            if by_id:
                hits = [item for item in options if catalogue.name_key(item["id"]) == query]
            else:
                hits = [item for item in options if query in catalogue.name_key(item.get("name"))]
            if not hits:
                continue
            only = len(options) == 1 and not partial and not slot.get("other_fits")
            name = recipe.get("name") or slug
            choice = hits[0].get("name") or hits[0]["id"]
            if len(hits) > 1:
                choice = slot["label"] or "ingredients"
            grade = f" ({slot['grade']})" if slot.get("grade") else ""
            for goal, count in orders[slug]:
                batches[goal["id"]] = goal["crafts"]
                total = quantity(slot["quantity"], count)
                use = f"{total or '?'} × {choice}{grade}"
                if len(hits) > 1:
                    use += f" · {len(hits)} matching options"
                elif not only:
                    use += " as an option"
                matches.append({"goal_id": goal["id"], "title": goal["title"], "slug": slug,
                                "recipe": name, "crafts": count, "slot_index": index,
                                "label": slot["label"], "grade": slot.get("grade"),
                                "quantity": total, "items": hits, "only_listed_choice": only,
                                "summary": f"{goal['title']} · {count} × {name} · {use}"})
    end = offset + len(page)
    return {"ingredient": ingredient, "language": language, "offset": offset,
            "next_offset": end if end < len(orders) else None, "matches": matches,
            "crafts_by_goal": batches, "incomplete_recipes": incomplete, "source": catalogue.SOURCE,
            "coverage": "Open goals with saved recipes only. Quantities are per slot across the saved batches. "
                        "A possible use does not confirm stock, a reservation or a safe sale. "
                        "Pass the matching goal_ids to plan_crafting_session to check all their saved batches together."}


def chef_level_check(required: int | None, evidence: dict | None) -> dict | None:
    """Compare a dish's listed Chef Level with the player's dated or stated level."""
    level = (evidence or {}).get("level")
    if required is None or level is None:
        return None
    if level >= required:
        return {"status": "reached", "required": required}
    return {"status": "above_current_level", "required": required, "levels_to_go": required - level}


async def dish_page(states: PlanningStates, records: list[dict] | None, uid: str, server: str, chef_level: int | None,
                    cookware: str | None, language: str, limit: int, offset: int, ingredient_id: IngredientId | None,
                    *, category: DishCategory | None = None, dish_type: DishType | None = None,
                    reports: GiftReports | None = None, learned_only: bool = False, meal_effect: Name | None = None,
                    chef_evidence: dict | None = None, best_paid_first: bool = False, asked_about: set[str] | None = None,
                    dish_reports: dict | None = None, one_ingredient_away: bool = False,
                    spoken: tuple[ingredient_groups.SpokenAmount, ...] = (), closed_bag: bool = False) -> dict:
    """Keep the menu’s planet and applied filters with the result, including an empty bag.

    A stated level filters the menu. A saved level marks each dish instead, because the player may have
    levelled since that report and may be asking about higher dishes on purpose."""
    saved_level = (chef_evidence or {}).get("level")
    group_recipes = None
    group_info = None
    requested_ingredient = ingredient_id
    if ingredient_id is not None and not FOOD_ID.fullmatch(ingredient_id):
        named = await ingredient_named(ingredient_id, language)
        if named["status"] == "ok":
            ingredient_id = named["id"]
        else:
            pantry = await ingredient_groups.read_pantry(language)
            if not pantry or not (group := pantry.group(ingredient_id)):
                return {**named, "role": {"uid": uid, "server": server}}
            matches = pantry.taking({ingredient_id: pantry.labels(ingredient_id)})
            group_recipes = {row["recipe_id"]: row for row in matches}
            group_info = {"group": ingredient_id, "examples": pantry.acquisition(group),
                          "coverage": "Matches public ingredient lines. Check the recipe card for exact choices and grades."}
            ingredient_id = None
    if records is None:
        page = await discoveries(states, chef_level, cookware, language, limit, offset, ingredient_id=ingredient_id,
                                 category=category, dish_type=dish_type, meal_effect=meal_effect,
                                 best_paid_first=best_paid_first, saved_level=saved_level, known_items=group_recipes,
                                 recipe_ids=set(group_recipes) if group_recipes is not None else None,
                                 include_ingredient_lines=True)
    else:
        records, future_counts = bag_counts_at(records, datetime.now(UTC))
        records, names = await bag_names.labelled(records, language)
        if one_ingredient_away:
            page = await dishes_one_short(states, records, chef_level, cookware, language, ingredient_id,
                                          category=category, dish_type=dish_type, learned_only=learned_only,
                                          meal_effect=meal_effect, saved_level=saved_level, group_recipes=group_recipes,
                                          spoken=spoken)
        else:
            page = await pantry_dishes(states, records, uid, server, chef_level, cookware, language, limit, offset, ingredient_id,
                                       category=category, dish_type=dish_type, reports=reports,
                                       learned_only=learned_only, meal_effect=meal_effect, asked_about=asked_about,
                                       best_paid_first=best_paid_first, saved_level=saved_level, dish_reports=dish_reports,
                                       group_recipes=group_recipes, spoken=spoken, closed_bag=closed_bag)
        if future_counts:
            page["future_counts"] = future_counts
        if names:
            page["bag_names"] = names
    if chef_evidence is not None:
        page["chef_level_evidence"] = chef_evidence
        for dish in page.get("dishes", []):
            if check := chef_level_check(dish.get("chef_level"), chef_evidence):
                dish["chef_level_check"] = check
    if future_marks := recipe_book.future_recipe_marks(states):
        page["future_recipe_marks"] = future_marks
    return {**page, "role": {"uid": uid, "server": server},
            **({"how_to_cook": how_to_cook(language)} if page.get("dishes") or page.get("one_ingredient_away") else {}),
            **({"ingredient": group_info} if group_info is not None else {}),
            "menu": {"compare_bag": records is not None, "chef_level": chef_level, "cookware": cookware,
                     "language": language, "limit": limit, "offset": offset,
                     "ingredient_id": requested_ingredient if group_info is not None else ingredient_id,
                     **({"category": category} if category is not None else {}),
                     **({"dish_type": dish_type} if dish_type is not None else {}),
                     **({"meal_effect": meal_effect} if meal_effect is not None else {}),
                     **({"best_paid_first": True} if best_paid_first else {}),
                     **({"one_ingredient_away": True} if one_ingredient_away else {}),
                     **({"learned_only": True} if learned_only else {})}}


async def ingredient_named(name: str, language: str) -> dict:
    """Turn the player's word for a food into its public ID on this host, or offer the close names."""
    said = re.sub(r"^(?:crop|forage|critter)\.", "", name.strip()).replace("-", " ")
    forms = list(dict.fromkeys((said, *catalogue.singular_forms(said))))
    options = {}
    for lang in dict.fromkeys((language, "eng")):
        found = await catalogue.match_names(forms, lang, inventory_only=True, close=8)
        if found["status"] != "ok":
            return found
        close = {row["name"]: row.get("candidates", []) for row in found["unresolved"]}
        for form in forms:
            exact = [found["matched"][form]] if form in found["matched"] else close.get(form, [])
            foods = {row["id"]: row for row in exact if FOOD_ID.fullmatch(row["id"])}
            same = [key for key, row in foods.items() if catalogue.name_key(form) in
                    {catalogue.name_key(row[label]) for label in ("name", "alt") if row.get(label)}]
            if len(same) == 1:
                return {"status": "ok", "id": same[0]}
            options |= foods
    return {"status": "choose_ingredient", "source": catalogue.SOURCE, "candidates": list(options.values()),
            "action": "Choose the ingredient the player means, by its in-game name or ID."}


NEEDS_BAG = "Record a positive count for an ingredient you have, then compare dishes."
NEEDS_LEARNED = "Save learned recipe-book marks for this planet, or compare all recipes."
NAMED_PER_INGREDIENT = 8


async def dishes_one_short(states: PlanningStates, records: list[dict], chef_level: int | None, cookware: str | None,
                           language: str, ingredient_id: IngredientId | None, *, category: DishCategory | None,
                           dish_type: DishType | None, learned_only: bool, meal_effect: Name | None,
                           saved_level: int | None, group_recipes: dict[str, dict] | None,
                           spoken: tuple[ingredient_groups.SpokenAmount, ...] = ()) -> dict:
    """Group every dish this bag nearly makes by the one ingredient it still needs, the most useful one first."""
    held = {row["item_id"]: row["quantity"] for row in records
            if row["quantity"] > 0 and row["item_id"].split(".")[0] in ingredient_groups.FOOD_TABLES}
    if not held and not any(stock.quantity != 0 and stock.members for stock in spoken):
        return {"status": "needs_bag_counts", "action": NEEDS_BAG}
    langs = language if language == "eng" else f"{language},eng"
    wanted = set(held).union(*(stock.members for stock in spoken))
    lookup, table = await asyncio.gather(catalogue.held_items(wanted, langs), catalogue.fetch("/recipe", langs=langs))
    for source in (lookup, table):
        if source["status"] != "ok":
            return {key: value for key, value in source.items() if key not in {"items", "data"}}
    if not isinstance(table.get("data"), list):
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    needs = ingredient_groups.one_short(lookup["items"], held, table["data"], language, spoken=spoken)
    recipe_ids = set(needs) if group_recipes is None else set(needs) & set(group_recipes)
    if learned_only:
        learned = {key for key, state in states.items() if recipe_book.state_of(state) == "discovered"}
        if not learned:
            return {"status": "needs_learned_recipes", "action": NEEDS_LEARNED}
        recipe_ids &= learned
    page = await discoveries(states, chef_level, cookware, language, max(1, len(needs)), 0, include_discovered=True,
                             ingredient_id=ingredient_id, category=category, dish_type=dish_type, recipe_ids=recipe_ids,
                             meal_effect=meal_effect, saved_level=saved_level, known_items=group_recipes)
    if page["status"] != "ok":
        return page
    groups: dict[str, dict] = {}
    for dish in page.pop("dishes"):
        group = groups.setdefault(needs[dish["recipe_id"]], {"opens": 0, "dishes": [], "above_chef_level": 0})
        if saved_level is not None and (dish["chef_level"] or 0) > saved_level:
            group["above_chef_level"] += 1
            continue
        group["opens"] += 1
        if len(group["dishes"]) < NAMED_PER_INGREDIENT:
            group["dishes"].append({key: dish[key] for key in ("recipe_id", "name", "chef_level", "cookware", "journal_state")})
    ranked = sorted(groups.items(), key=lambda pair: (-pair[1]["opens"], -pair[1]["above_chef_level"], pair[0]))
    return {"status": "ok", "source": page["source"], "observed_at": page.get("observed_at"),
            "one_ingredient_away": [{"get_one": label, **group} for label, group in ranked],
            "dishes_one_away": page["matching_or_unconfirmed"],
            "coverage": "Every published dish these counts leave exactly one ingredient short, with nothing left to page. "
                        "The same bag is used for each dish alone. A food the player has not counted may already fill the gap. "
                        "Check grades, cookware and unlocks in game."}


async def pantry_dishes(states: PlanningStates, records: list[dict], uid: str, server: str, chef_level: int | None,
                        cookware: str | None, language: str, limit: int, offset: int,
                        ingredient_id: IngredientId | None = None, *, category: DishCategory | None = None,
                        dish_type: DishType | None = None, reports: GiftReports | None = None, learned_only: bool = False,
                        meal_effect: Name | None = None, best_paid_first: bool = False, saved_level: int | None = None,
                        asked_about: set[str] | None = None, dish_reports: dict | None = None,
                        group_recipes: dict[str, dict] | None = None,
                        spoken: tuple[ingredient_groups.SpokenAmount, ...] = (), closed_bag: bool = False) -> dict:
    """Compare alternative dishes separately against one planet's recorded bag.

    Items the player just named keep the menu to dishes that use one of them. The saved bag fills the other slots."""
    recipe_ids = set(group_recipes) if group_recipes is not None else None
    filtered = group_recipes is not None or ingredient_id is not None
    if learned_only:
        learned = {key for key, state in states.items() if recipe_book.state_of(state) == "discovered"}
        if not learned:
            return {"status": "needs_learned_recipes", "action": NEEDS_LEARNED}
        recipe_ids = learned if recipe_ids is None else learned & recipe_ids
    if not filtered and not (any(row["quantity"] > 0 for row in records)
                             or any(stock.quantity != 0 and stock.members for stock in spoken)):
        return {"status": "needs_bag_counts", "role": {"uid": uid, "server": server},
                "action": NEEDS_BAG}
    scope = "something the player just named" if spoken and closed_bag else "at least one stack in this bag"
    using_spoken = bool(spoken or closed_bag)
    priority = await spoken_dish_priority(records, language, spoken) if using_spoken else None
    values = {}
    if priority is None or best_paid_first:
        fed, values = await dishes_fed_by(records, language, priced=best_paid_first)
        if priority is None:
            priority = fed
    if asked_about and priority and any(row["item_id"] not in asked_about for row in records):
        named_records = [row for row in records if row["item_id"] in asked_about]
        if using_spoken:
            named = await spoken_dish_priority(named_records, language, spoken)
        else:
            named, _ = await dishes_fed_by(named_records, language)
        if about := {key: gap for key, gap in priority.items() if key in (named or {})}:
            priority, scope = about, "something the player just named, with this bag for the rest"
    if filtered:
        # A chosen ingredient may be one the player has yet to get, so its other dishes stay on the menu.
        scope = "the chosen ingredient"
    elif priority or (using_spoken and priority is not None):
        candidates = set(priority)
        recipe_ids = candidates if recipe_ids is None else recipe_ids & candidates
    page = await discoveries(states, chef_level, cookware, language, limit, offset, include_discovered=True,
                             ingredient_id=ingredient_id, category=category, dish_type=dish_type, recipe_ids=recipe_ids,
                             meal_effect=meal_effect, recipe_priority=priority, best_paid_first=best_paid_first,
                             saved_level=saved_level, bag_values=values, dish_reports=dish_reports, known_items=group_recipes)
    if page["status"] != "ok":
        return page
    alternatives = await compare_dishes(page["dishes"], records, uid, server, language, ingredient_id=ingredient_id,
                                         reports=reports, best_paid_first=best_paid_first, saved_level=saved_level,
                                         spoken=spoken, closed_bag=closed_bag)
    return {**page, "dishes": alternatives, "role": {"uid": uid, "server": server}, "examined": len(alternatives),
            **({"menu_scope": f"Dishes that use {scope}, those with the fewest missing ingredients first"
                              + (", then estimated sale value for this bag. Short ingredient lists guide paging."
                                 if best_paid_first else ".")} if priority or filtered else {}),
            "coverage": "Each dish uses the same dated bag independently. For a selected ingredient, confirmed "
                        "options come first, then stock coverage within each group. Check grades, cookware and "
                        "unlocks in game. Continue at next_offset for more dishes.",
            **({"recipe_coverage": "Only recipes with learned book marks or earlier discovery evidence that remains current. "
                                   "The game may have additional learned recipes."} if learned_only else {})}


async def spoken_dish_priority(records: list[dict], language: str,
                               spoken: tuple[ingredient_groups.SpokenAmount, ...]) -> dict | None:
    """Rank spoken choices from local catalogue tables, without sending reported names or counts."""
    counts = {row["item_id"]: row["quantity"] for row in records
              if row["quantity"] > 0 and row["item_id"].split(".")[0] in ingredient_groups.FOOD_TABLES}
    wanted = set(counts).union(*(stock.members for stock in spoken))
    langs = language if language == "eng" else f"{language},eng"
    lookup, table = await asyncio.gather(catalogue.held_items(wanted, langs), catalogue.fetch("/recipe", langs=langs))
    if lookup["status"] != "ok" or table["status"] != "ok" or not isinstance(table.get("data"), list):
        return None
    return ingredient_groups.spoken_dish_fit(lookup["items"], counts, table["data"], spoken)


async def dishes_fed_by(records: list[dict], language: str, *, priced: bool = False) -> tuple[dict | None, dict]:
    """Limit a bag menu to dishes at least one positive stack goes into, each with its count of missing ingredients.

    None keeps the full menu. The whole public tables are read, so the source never learns what the player holds."""
    held = {row["item_id"]: row["quantity"] for row in records
            if row["quantity"] > 0 and row["item_id"].split(".")[0] in ingredient_groups.FOOD_TABLES}
    if not held:
        return None, {}
    lookup, table = await asyncio.gather(
        catalogue.held_items(set(held), language if language == "eng" else f"{language},eng"),
        catalogue.fetch("/recipe", langs="eng"))
    if lookup["status"] != "ok":
        return None, {}
    listed = table.get("data") if table["status"] == "ok" else None
    recipes = listed if isinstance(listed, list) else []
    if not priced:
        return ingredient_groups.dishes_to_try(lookup["items"], held, recipes) or None, {}
    gaps, values = ingredient_groups.dish_bag_fit(lookup["items"], held, recipes, priced=True)
    return gaps or None, values


def _raw_value(detail: dict, comparison: dict) -> int | float | None:
    """What the counted ingredients of one dish would sell for uncooked, or None while any is missing or unpriced."""
    if comparison["status"] != "covered_by_recorded_counts":
        return None
    prices = {}
    for requirement in detail["requirements"]:
        for item in requirement["alternatives"]:
            prices.setdefault(item["id"], set()).add(ingredient_groups.listed_price(item.get("sell_price")))
    total = 0
    for slot in comparison["slots"]:
        for key, count in slot["use"].items():
            quotes = prices[key]
            if len(quotes) != 1 or None in quotes:
                return None
            total += next(iter(quotes)) * count
    return total


def _sale_order(bounds: list | tuple | None) -> tuple:
    """Prefer a higher lower estimate, using the upside to break ties."""
    return (-bounds[0], -bounds[1]) if bounds is not None else (float("inf"), float("inf"))


async def compare_dishes(candidates: list[dict], records: list[dict], uid: str, server: str, language: str,
                         *, first_covered: bool = False, ingredient_id: IngredientId | None = None,
                         reports: GiftReports | None = None, set_aside: dict | None = None,
                         best_paid_first: bool = False, saved_level: int | None = None,
                         spoken: tuple[ingredient_groups.SpokenAmount, ...] = (), closed_bag: bool = False) -> list[dict]:
    """Keep the original discovery order among dishes with equally well-established ingredients."""
    alternatives = []
    held = ({row["item_id"] for row in records} | set(set_aside or ()) | {ingredient_id} - {None})
    listed = ingredient_groups.holding(held.union(*(stock.members for stock in spoken)))
    for candidate in candidates:
        detail = await plan_dish_card(candidate["recipe_id"], candidate.get("slug"), language, listed=listed)
        if detail["status"] != "ok":
            if terms := candidate.get("cooking_sale"):
                candidate = {**candidate, "cooking_sale": cooking_value.comparison(terms, None, None)}
            alternatives.append({**candidate, "stock_status": "recipe_unavailable", "lookup_status": detail["status"],
                                 "retry_after": detail.get("retry_after"),
                                 **({"lookup_action": detail["action"]} if detail.get("action") else {})})
            continue
        if ingredient_id is not None:
            fits = any(item["id"] == ingredient_id for slot in detail["requirements"] for item in slot["alternatives"])
            candidate = {**candidate, "ingredient_match": "listed_alternative" if fits else "unconfirmed"}
        requirements, pools, uncertain = ingredient_groups.spoken_options(detail["requirements"], spoken)
        comparison = plan_from_records({**detail, "requirements": requirements}, uid, server, records, reports=reports,
                                       set_aside=set_aside, counts_for_this_check=pools,
                                       deferred_items=frozenset(uncertain))["stock_comparison"]
        grades = [{"ingredient": slot["label"], "grade": slot["grade"]} for slot in detail["requirements"] if slot.get("grade")]
        status = comparison["status"]
        if checks := comparison.get("recount_before_cooking"):
            candidate = {**candidate, "recount_before_cooking": checks}
            if status == "covered_by_recorded_counts":
                status = "check_recent_gifts"
        elif grades and status == "covered_by_recorded_counts":
            status = "check_ingredient_grades"
        # "Rice (Rare)" alone reads as if any counted rice might do, so name what the empty slot takes.
        slots = []
        needs_check = False
        used_spoken = False
        for row, slot, original in zip(comparison["slots"], requirements, detail["requirements"], strict=True):
            reported = [{"name": item["name"], "quantity": row["use"][item["id"]], "check": item["check_spoken"]}
                        for item in slot["alternatives"] if item["id"] in pools and item["id"] in row["use"]]
            use = {key: count for key, count in row["use"].items() if key not in pools}
            used_spoken |= bool(reported)
            needs_check |= any(item["check"] for item in reported)
            names = [item["name"] for item in original["alternatives"] if item.get("name")][:LOOK_FOR]
            slots.append({"ingredient": row["label"], "needed": row["needed"], "use": use, "unfilled": row["unfilled"],
                          **({"use_spoken": reported} if reported else {}),
                          **({"look_for": names} if row["unfilled"] and names else {}),
                          **({"swap_to_check": row["swap_to_check"]} if "swap_to_check" in row and not pools else {}),
                          "has_unchecked_alternatives": bool(row["unrecorded_options"]) or row["options_partial"],
                          **({"other_fits": row["other_fits"]} if row.get("other_fits") else {})})
        if closed_bag and status == "check_unrecorded_counts":
            status = "need_more_ingredients"
        if needs_check and status in {"covered_by_recorded_counts", "check_ingredient_grades"}:
            status = "check_spoken_ingredients"
        raw = None if used_spoken else _raw_value(detail, comparison)
        if raw is not None:
            candidate = {**candidate, "ingredients_sell_for": raw}
        if "cooking_sale" in candidate:
            candidate = {**candidate, "cooking_sale": cooking_value.comparison(candidate["cooking_sale"], raw, raw)}
        if recipe_source := detail.get("recipe_source"):
            candidate = {**candidate, "recipe_source": recipe_source}
        if station := detail.get("station"):
            candidate = {**candidate, "cookware": station}
        alternatives.append({**candidate, "stock_status": status, "check_grades_for": grades, "slots": slots,
                             "counts_used": [row for row in comparison["records_used"] if row["item_id"] not in pools]})
        if first_covered and status == "covered_by_recorded_counts":
            break
    order = {"covered_by_recorded_counts": 0, "check_ingredient_grades": 1, "check_recent_gifts": 2, "check_spoken_ingredients": 2,
             "check_unrecorded_counts": 2,
             "need_more_ingredients": 3, "incomplete_recipe": 4, "recipe_unavailable": 5}
    alternatives.sort(key=lambda entry: (ingredient_id is not None and entry.get("ingredient_match") != "listed_alternative",
                                         closed_bag and "slots" not in entry,
                                         sum(slot["unfilled"] or 0 for slot in entry.get("slots", [])) if closed_bag else 0,
                                         order[entry["stock_status"]],
                                         (saved_level is not None and (entry["chef_level"] or 0) > saved_level,
                                          _sale_order(entry.get("cooking_sale", {}).get("dish_dough")))
                                         if best_paid_first else (),
                                         bool(entry["unconfirmed_conditions"])))
    return alternatives


def _smaller_batches(dishes: list[dict], comparison: dict, set_aside: dict[str, int] | None,
                     reports: GiftReports | None, extras: CraftingList | None = None) -> list[dict]:
    """Offer independent ways to keep every dish, without counting possibly gifted substitutes."""
    counts = available_counts(comparison["records_used"], set_aside)
    if reports:
        for row in comparison["records_used"]:
            if reports.after_count(row["item_id"], row.get("name"), row["observed_at"]):
                counts.pop(row["item_id"])
    options = []
    for dish in dishes:
        # In a mixed preview, only the extra batches are negotiable.
        adjustable = extras.get(dish["slug"], 0) if extras is not None else dish["crafts"]
        if adjustable < 2:
            continue
        fixed = [slot for other in dishes if other is not dish for slot in other["requirements"]]
        crafts = largest_batch(dish["requirements"], counts, dish["crafts"],
                               upper=dish["crafts"] - 1, alongside=fixed)
        saved_count = dish["crafts"] - adjustable
        if crafts <= saved_count:
            continue
        name = dish.get("name") or dish["slug"]
        option = {"slug": dish["slug"], "crafts": crafts}
        if extras is not None:
            remaining = crafts - saved_count
            option["extra_crafts"] = remaining
            action = f"Try {remaining} extra × {name} instead of {adjustable}. Keep all saved batches and other quantities."
        else:
            action = f"Try {crafts} × {name} instead of {dish['crafts']}."
            if fixed:
                action += " Keep the other quantities."
        options.append({**option, "action": action})
    return options


def saved_batches(goals: list[dict], goal_ids: list[str]) -> dict[str, CraftingList]:
    """Resolve each selected goal once within this player's open journal."""
    available = {g["id"]: g["crafts"] for g in goals if is_open_goal(g) and g.get("crafts")}
    if not goal_ids or set(goal_ids).difference(available):
        raise ValueError("Choose open goals with saved recipes. Check the current goal list and try again.")
    return {key: available[key] for key in goal_ids}


async def plan_session(crafts_by_recipe: CraftingList | None, language: str, uid: str, server: str, records: list[dict],
                       *, set_aside: dict[str, int] | None = None, reports: GiftReports | None = None,
                       saved: dict[str, CraftingList] | None = None) -> dict:
    """Allocate one planet's recorded bag across all requested crafts."""
    if not crafts_by_recipe and not saved:
        raise ValueError("Choose open goal_ids, crafts_by_recipe or both for this comparison.")
    extras = crafts_by_recipe if saved is not None else None
    if saved is not None:
        crafts_by_recipe = Counter()
        for batches in saved.values():
            crafts_by_recipe.update(batches)
        if extras:
            crafts_by_recipe.update(extras)
        if len(crafts_by_recipe) > MAX_RECIPES:
            raise ValueError(f"Choose up to {MAX_RECIPES} different recipes across the goals and extra crafts for one bag check.")
    records, _ = await bag_names.labelled(records, language)
    dishes = []
    requirements = []
    listed = ingredient_groups.holding({row["item_id"] for row in records} | set(set_aside or ()))
    for slug, crafts in crafts_by_recipe.items():
        dish = await plan(slug, crafts, language, listed=listed)
        if dish["status"] != "ok":
            return {**dish, "failed_recipe": slug, "source": catalogue.SOURCE,
                    "coverage": "A recipe lookup failed. Retry the crafting list once this recipe is available."}
        dish = {**dish, "slug": slug, "crafts": crafts}
        dishes.append(dish)
        requirements.extend(dish["requirements"])

    comparison = plan_from_records({"requirements": requirements}, uid, server, records,
                                   set_aside=set_aside, reports=reports)["stock_comparison"]
    if (comparison["status"] in {"need_more_ingredients", "check_unrecorded_counts"}
            and all(dish["requirements"] for dish in dishes)):
        if options := _smaller_batches(dishes, comparison, set_aside, reports, extras):
            comparison["smaller_batches"] = options
    allocated = {}
    for slot in comparison["slots"]:
        for item, amount in slot["use"].items():
            allocated[item] = allocated.get(item, 0) + amount
    comparison["allocated_counts"] = allocated
    slots = iter(comparison.pop("slots"))
    for dish in dishes:
        dish["requirements"] = [{**slot, "stock": next(slots)} for slot in dish["requirements"]]
        if not dish["requirements"]:
            comparison["status"] = "incomplete_recipe"
    result = {"status": "ok", "source": catalogue.SOURCE, "recipes": dishes, "stock_comparison": comparison}
    if saved is not None:
        result["crafts_by_goal"] = saved
    if extras:
        result["extra_crafts"] = extras
    return result
