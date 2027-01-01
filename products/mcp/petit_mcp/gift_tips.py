"""Reverse the shared Neighbor gift guide for one already-resolved catalogue item."""

from . import quick_gifts


def for_item(item_id: str, language: str,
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
            # A specific dish can have a category-based reaction. The item ID still matches.
            if choice.get("id") != item_id and item_id not in choice.get("matching_ids", []):
                continue
            def local(field):
                return choice[field].get(language) or choice[field]["eng"]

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
