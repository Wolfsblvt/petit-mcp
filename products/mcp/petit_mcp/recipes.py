"""Turn a community recipe into requirements for a specified number of crafts."""

from . import catalogue
from .catalogue import localized


def quantity(value, crafts: int) -> int | None:
    return value * crafts if type(value) is int and value > 0 else None


async def plan(slug: str, crafts: int, language: str) -> dict:
    """Keep interchangeable dish ingredients in one slot and scale each slot once."""
    result = await catalogue.detail("recipe", slug, language)
    if result["status"] != "ok":
        return result
    recipe = result.pop("data")
    if not isinstance(recipe, dict) or recipe.get("kind") != "recipe":
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    requirements = []
    dish = recipe.get("dish") or {}
    for slot in dish.get("slots") or []:
        options = slot.get("options") or []
        choices = {item["id"]: catalogue.item_summary(item, language) for option in options
                   for item in option.get("fits") or [] if item.get("id")}
        requirements.append({"label": localized(slot.get("label"), language),
                             "quantity": quantity(slot.get("qty"), crafts), "grade": slot.get("grade"),
                             "alternatives": list(choices.values()),
                             "options_partial": any(option.get("partial") for option in options)})

    materials = recipe.get("materials") or []
    names = await catalogue.describe_items([row.get("item") or {} for row in materials], language)
    for row in materials:
        ref = row.get("item") or {}
        item = names.get(ref.get("id")) or catalogue.item_summary(ref, language)
        requirements.append({"label": item["name"], "quantity": quantity(row.get("qty"), crafts),
                             "alternatives": [item] if item["id"] else []})

    return {**result, "recipe_id": recipe.get("id"), "name": localized(recipe.get("name"), language),
            "crafts": crafts, "expected_output": quantity(recipe.get("outputQty"), crafts),
            "requirements": requirements, "has_listed_requirements": bool(requirements),
            "station": localized(dish.get("cookware"), language), "recipe_source": dish.get("source"),
            "reference_details": [{"label": localized(row.get("label"), language),
                                   "value": localized(row.get("value"), language)} for row in recipe.get("extra") or []],
            "coverage": "Choose alternatives within each slot. Missing counts or unlisted requirements are unknown. Check your bag and recipe unlock in game."}
