"""Reverse the shared Neighbor gift guide for one already-resolved catalogue item."""

from . import quick_gifts

_CATEGORY_TAGS = {
    "flower.white": ("forage", "color:white"),
}


def _matches(choice: dict, item_id: str, item: dict, tags: dict[str, str]) -> bool:
    basis = choice.get("basis")
    choice_id = choice.get("id")
    if not isinstance(choice_id, str):
        return False
    if basis == "exact" or basis == "guide":
        return choice_id == item_id
    if basis != "category":
        return False
    category = _CATEGORY_TAGS.get(choice_id)
    return bool(category and item.get("kind") == category[0] and category[1] in tags)


def for_item(item_id: str, item: dict, tags: dict[str, str], language: str,
             known_reactions: list[dict]) -> list[dict]:
    """Return one sourced guide tip per Neighbor, leaving catalogue reactions authoritative."""
    guide = quick_gifts.guide()
    blocked = {row.get("slug") for row in known_reactions
               if row.get("reaction") in {"disliked", "mixed"}}
    matches = []
    for slug, neighbor in guide.items():
        if slug in blocked:
            continue
        choices = [neighbor.get("first", {}), *neighbor.get("alternatives", [])]
        for choice in choices:
            if not _matches(choice, item_id, item, tags):
                continue
            local = lambda field: choice.get(field, {}).get(language) or choice.get(field, {}).get("eng", "")
            matches.append({
                "slug": slug,
                "neighbor": neighbor.get("names", {}).get(language) or neighbor.get("names", {}).get("eng", slug),
                "item": local("item"),
                "basis": choice["basis"],
                "reaction": choice.get("reaction", "guide_only"),
                "how": local("how"),
                "why": local("why"),
                "sources": choice.get("sources", []),
            })
            break
    return matches
