"""Match a player's word for furniture or clothes to the catalogue's type, such as "lamp" to Lighting."""

import re

from . import catalogue

# Another word for the whole type. The names leave these out for many pieces: "Bazaar Lantern" is Lighting.
SAME_TYPE = {"lamp": "Lighting", "light": "Lighting", "shelf": "Racks & Shelves", "bookshelf": "Racks & Shelves",
             "bookcase": "Racks & Shelves", "carpet": "Rugs"}
# One sort of piece inside a type. Its name is the better match where names can be searched.
PART_OF_TYPE = {"chair": "Seating", "armchair": "Seating", "sofa": "Seating", "couch": "Seating", "stool": "Seating",
                "bench": "Seating", "desk": "Tables", "lantern": "Lighting", "wardrobe": "Cabinets"}
# The catalogue types clothes in English only.
CLOTHES_TYPE = {"top": "top", "bottom": "bottom", "hat": "hat", "headwear": "hat", "shoe": "shoes", "footwear": "shoes",
                "dress": "dress", "sock": "socks", "accessory": "accessory"}
PART_OF_CLOTHES = {"blouse": "top", "cap": "hat", "beanie": "hat", "purse": "accessory", "jewelry": "accessory",
                   "jewellery": "accessory"}
# The word the item names use.
NAME_WORDS = {"trousers": "pants", "bag": "backpack"}
IRREGULAR = {"shelves": "shelf", "bookshelves": "bookshelf"}


def words(text: str) -> set[str]:
    return set(re.findall(r"\w+", catalogue.name_key(text).replace("'s", "").replace("'", "")))


def lookup(word: str, table: dict[str, str]) -> str | None:
    key = catalogue.name_key(word)
    return next((table[form] for form in (key, IRREGULAR.get(key), *catalogue.singular_forms(key)) if form in table), None)


def furniture_labels(row: dict, language: str) -> list[str]:
    """The piece's type, first in English and then in the player's language."""
    kind = row.get("subCategory")
    if not isinstance(kind, str) or not kind:
        return []
    return [kind, *(label for fact in row.get("extra") or [] if catalogue.localized(fact.get("label"), "eng") == "Type"
                    if (label := catalogue.localized(fact.get("value"), language)) and label != kind)]


def is_type(word: str, label: str) -> bool:
    """Types are plural labels, so "table" also finds Tables."""
    listed = words(label)
    listed |= {form for item in listed for form in catalogue.singular_forms(item)}
    return bool(said := words(word)) and said <= listed


def clothes_labels(row: dict) -> list[str]:
    kind = row.get("category")
    return [kind] if isinstance(kind, str) and kind else []
