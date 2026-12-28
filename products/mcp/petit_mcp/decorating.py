"""Help a player decorate a room or garden from the public furniture catalogue.

The match between a mood and a set is the companion's own reading, kept apart from what the catalogue lists. Whole
tables are read and compared on this host, so what a player owns or plans never reaches the public reference."""

import asyncio
import re
from collections import Counter
from typing import Annotated, Any, Literal

from pydantic import AwareDatetime, BaseModel, BeforeValidator, Field, StringConstraints

from . import catalogue, recipes
from .catalogue import field_value as _value, resolve_pieces as resolve, tags as _tags
from .collection import Name, Note
from .ingredients import ItemId
from .item_kinds import PART_OF_TYPE, SAME_TYPE, furniture_labels, is_type, lookup
from .reference_tables import read_shops, regular_price, shop_offers

Place = Literal["room", "garden"]
Colour = Literal["brown", "white", "green", "yellow", "blue", "multicolor", "orange", "red", "black", "gray", "pink",
                 "gold", "purple", "teal", "silver"]
Material = Literal["wood", "metal", "fabric", "stone", "ceramic", "natural-fiber", "paper", "glass", "plastic", "plush",
                   "snow-ice", "bamboo", "leather", "rubber", "yarn"]
Currency = Literal["Dough", "Footprint", "Bazaar Jelly"]
COLOUR_WORDS = {"grey": "gray", "colourful": "multicolor", "colorful": "multicolor", "multicolour": "multicolor",
                "rainbow": "multicolor", "beige": "brown", "cream": "white", "golden": "gold"}
MATERIAL_WORDS = {"wooden": "wood", "timber": "wood", "cloth": "fabric", "textile": "fabric", "rattan": "natural-fiber",
                  "wicker": "natural-fiber", "straw": "natural-fiber", "fiber": "natural-fiber", "fibre": "natural-fiber",
                  "snow": "snow-ice", "ice": "snow-ice", "porcelain": "ceramic", "metal": "metal", "iron": "metal"}
CURRENCY_WORDS = {"dough": "Dough", "footprint": "Footprint", "footprints": "Footprint", "bazaar jelly": "Bazaar Jelly",
                  "bazaar jellies": "Bazaar Jelly", "jelly": "Bazaar Jelly", "jellies": "Bazaar Jelly"}


def _word(table: dict[str, str]):
    def read(value):
        return table.get(value.strip().casefold(), value.strip().casefold()) if isinstance(value, str) else value
    return read


def _currency(value):
    return CURRENCY_WORDS.get(value.strip().casefold(), value) if isinstance(value, str) else value


ColourWord = Annotated[Colour, BeforeValidator(_word(COLOUR_WORDS))]
MaterialWord = Annotated[Material, BeforeValidator(_word(MATERIAL_WORDS))]
CurrencyWord = Annotated[Currency, BeforeValidator(_currency)]
Size = Annotated[str, StringConstraints(strip_whitespace=True, pattern=r"^\d+(\.\d+)?\s*[x×*]\s*\d+(\.\d+)?$")]


Names = Annotated[list[Name], Field(min_length=1, max_length=60)]
Colours = Annotated[list[ColourWord], Field(min_length=1, max_length=15)]
Materials = Annotated[list[MaterialWord], Field(min_length=1, max_length=15)]
Kinds = Annotated[list[Name], Field(min_length=1, max_length=10)]


class Budget(BaseModel):
    """What the player says they want to spend, in one of the currencies the shops table names."""

    amount: Annotated[int, Field(gt=0, le=10**9, strict=True)]
    currency: CurrencyWord


class DecoratingLook(BaseModel):
    """A look the player chose, kept with their goals. Pieces are public catalogue IDs; have is what they said they own."""

    feel: Note | None = Field(default=None, description="The player's own words for how the place should feel.")
    place: Place | None = None
    set: Name | None = Field(default=None, description="The catalogue set the look starts from, by its English name.")
    pieces: Annotated[list[ItemId], Field(min_length=1, max_length=60)]
    have: Annotated[list[ItemId], Field(max_length=60)] = []
    budget: Budget | None = None
    reference_read_at: AwareDatetime | None = Field(default=None, description="Read time of the catalogue answer the look came from.")


DESCRIPTION = (
    "Help decorate the player's own home in the game: a room, the whole house or the garden. When this server is "
    "connected, “my house”, “my room” or “my garden” means their planet. Use it for “I want to decorate my house in a cozy "
    "cottage style, what should I get?”, “Wie richte ich mein Schlafzimmer gemütlich ein?” or “庭をかわいくしたい”. "
    "Pass feel in the player's words; for another language add the English mood words too. Add colors, materials, place "
    "(room or garden), kinds such as bed or lighting, max_size (2x2) or a budget only when they say so. When they are broke or "
    "want it cheap without an amount, pass a budget of 300 Dough and say you assumed it. The answer suggests "
    "a few furniture sets and pieces, says why each fits, and keeps that suggestion apart from the catalogue's pieces, "
    "sources, shop prices and materials. Open one with set_name or pieces; pass have to shrink it to what is missing. "
    "Save look_draft as save_goal look to keep it; come back with goal_id. Set home_rating when they ask about it or how to raise it; no style is needed.")
COVERAGE = (
    "Sets, pieces, colours, materials, sizes and how to get each piece come from the public furniture catalogue. Prices come "
    "from its shop table with their currency; a piece without a listed shop price has none here, and a rotating shelf may "
    "not offer it today. Which mood a set suits is the companion's suggestion, from colours, materials and names. Whether "
    "a piece suits a room or a garden is read from its kind; the catalogue does not say where it can be placed. The "
    "catalogue lists no style for any piece. Owned pieces are only the ones the player named.")
SETS_SHOWN = 3
PIECES_SHOWN = 5

# The companion's reading of common mood words. It suggests; it never stands in for what the catalogue lists.
# A name word counts whole or as a plural. One that ends in * also counts as the start of a longer word, such as snow* in
# "snowdrift". Short words stay whole, so "sea" is not found in "seat" or "star" in "start".
MOODS: dict[tuple[str, ...], dict[str, tuple[str, ...]]] = {
    ("cozy", "cosy", "snug", "warm", "comfy", "homey", "homely", "gemütlich", "hygge"): {
        "colors": ("brown", "yellow", "orange"), "materials": ("wood", "fabric", "plush", "natural-fiber"),
        "words": ("cozy", "cuddly", "nook", "home", "fluffy", "warm", "toasty")},
    ("cottage", "cottagecore", "farmhouse", "countryside", "country", "rustic", "village", "cabin"): {
        "colors": ("brown", "green", "white"), "materials": ("wood", "natural-fiber", "stone"),
        "words": ("cottage", "rustic", "harvest*", "grain*", "farm*", "wooden")},
    ("modern", "minimal", "minimalist", "sleek", "clean", "urban", "city"): {
        "colors": ("white", "black", "gray", "silver"), "materials": ("metal", "glass", "plastic"),
        "words": ("modern", "minimalist", "urban", "street", "laneway")},
    ("natural", "nature", "fresh", "forest", "woodland", "green", "plants", "botanical"): {
        "colors": ("green", "brown"), "materials": ("wood", "bamboo", "natural-fiber"),
        "words": ("grove", "garden", "leaf", "forest", "greenhouse", "sprout*", "woodland", "meadow", "moss*")},
    ("romantic", "cute", "sweet", "pretty", "girly", "kawaii", "lovely", "floral", "flowery"): {
        "colors": ("pink", "white", "red", "purple"), "materials": ("fabric", "plush"),
        "words": ("heart", "flower*", "floral", "daisy", "rose", "peach", "plushie", "blossom")},
    ("elegant", "classy", "luxury", "luxurious", "fancy", "royal", "chic"): {
        "colors": ("gold", "white", "silver"), "materials": ("ceramic", "glass", "metal"),
        "words": ("golden", "marble", "radiant", "elegant", "refined", "ornate")},
    ("winter", "wintry", "snowy", "frosty", "icy", "christmas", "festive", "holiday"): {
        "colors": ("white", "blue", "red"), "materials": ("snow-ice",),
        "words": ("snow*", "frost*", "icy", "winter", "holiday", "glacial")},
    ("colorful", "colourful", "playful", "fun", "bright", "cheerful", "happy", "sunny"): {
        "colors": ("multicolor", "yellow", "orange"), "materials": (),
        "words": ("colorful", "balloon", "sunflower", "sunny", "bright", "patchwork")},
    ("beach", "seaside", "ocean", "coastal", "summer", "nautical", "harbor", "harbour"): {
        "colors": ("blue", "teal", "white"), "materials": (),
        "words": ("harbor*", "sea", "seaside", "shell", "seashell", "beach", "wave", "tidepool")},
    ("starry", "cosmic", "space", "night", "dreamy", "magical", "celestial", "fairy"): {
        "colors": ("blue", "purple", "gold"), "materials": (),
        "words": ("star", "starry", "starlight", "night", "moon*", "cloud*", "radiant")},
    ("japanese", "zen", "calm", "tea", "oriental", "peaceful", "quiet"): {
        "colors": ("brown", "green"), "materials": ("bamboo", "wood", "stone", "paper"),
        "words": ("bamboo", "tea", "teapot", "stone", "plum", "lotus", "nelumbra", "leisurely", "pagoda")},
    ("cafe", "café", "shop", "market", "bakery", "store"): {
        "colors": (), "materials": (), "words": ("market", "bazaar", "store", "café", "supermarket")},
    ("library", "study", "bookish", "reading", "studio", "artsy", "creative"): {
        "colors": ("brown",), "materials": ("wood", "paper"), "words": ("reading", "book*", "art", "studio")},
}
# Everyday words in "a room with cats" that say nothing about which piece to look for.
PLAIN_WORDS = {"the", "and", "with", "all", "this", "that", "for", "can", "own", "your", "get", "set", "way", "far", "two", "good",
               "real", "first", "free", "his", "room", "house", "home", "garden", "left", "right", "life", "day"}
# Kinds whose pieces belong indoors or outdoors. Other kinds, such as seating or lamps, can suit either.
ROOM_KINDS = {"Beds", "Cabinets", "Racks & Shelves", "Storage Containers", "Rugs", "Home Goods", "Hanging Decor",
              "Bathroom", "Home Appliances", "Kitchen Appliances", "Hanging Plants"}
GARDEN_KINDS = {"Street Decor", "Playground Decor", "Farm Decor", "Landscape Plants", "Paths & Bridges"}
TIER = re.compile(r"\b(\d+) or more")


def _footprint(row: dict) -> tuple[float, float] | None:
    size = _value(row, "footprint") or _value(row, "size")
    if not isinstance(size, dict):
        return None
    width, depth = size.get("w"), size.get("h")
    if not all(isinstance(n, (int, float)) and not isinstance(n, bool) and n > 0 for n in (width, depth)):
        return None
    return width, depth


def _size_label(size: tuple[float, float] | None) -> str | None:
    return None if size is None else "x".join(f"{n:g}" for n in size)


def suits(row: dict) -> str:
    """Room, garden or either, read from the piece's slot and kind. The catalogue publishes no placement rule."""
    slot, kind = _value(row, "slot"), row.get("subCategory")
    if slot == "furniture:interior-fixture" or kind in ROOM_KINDS:
        return "room"
    if slot == "furniture:outdoor-feature" or row.get("category") == "outdoor" or kind in GARDEN_KINDS:
        return "garden"
    return "either"


def parse_size(text: str) -> tuple[float, float]:
    width, depth = re.split(r"\s*[x×*]\s*", text.strip())
    return float(width), float(depth)


def fits_size(size: tuple[float, float] | None, limit: tuple[float, float] | None) -> bool | None:
    """Either way round. An unlisted size cannot be checked."""
    if limit is None:
        return True
    if size is None:
        return None
    (w, d), (lw, ld) = size, limit
    return (w <= lw and d <= ld) or (d <= lw and w <= ld)


def piece(row: dict, language: str, offers: dict[str, list[dict]], set_names: dict[str, str]) -> dict:
    sources = _value(row, "sources")
    how = [label for source in sources if isinstance(source, dict)
           if (label := catalogue.localized(source.get("label"), language))] if isinstance(sources, list) else []
    theme = _value(row, "setTheme")
    size = _footprint(row)
    entry = {"id": row["id"], "name": catalogue.localized(row.get("name"), language),
             "set": set_names.get(theme, theme) if isinstance(theme, str) else None, "set_key": theme if isinstance(theme, str) else None,
             "kind": row.get("subCategory"), "suits": suits(row), "size": size, "colors": _tags(row, "colors"),
             "materials": _tags(row, "materials"), "how_to_get": how, "prices": offers.get(row["id"], []),
             "craftable": isinstance(row.get("recipe"), dict), "category": row.get("category")}
    entry["_text"] = " ".join(catalogue.name_key(text) for lang in {language, "eng"}
                              for text in (catalogue.localized(row.get("name"), lang), catalogue.localized(row.get("description"), lang))
                              if text)
    entry["_name"] = catalogue.name_key(catalogue.localized(row.get("name"), "eng") or "")
    entry["_own_name"] = "" if language == "eng" else catalogue.name_key(entry["name"] or "")
    return entry


def own_words(feel: str | None, entries: list[dict]) -> list[str]:
    """The player's own words that name something in the catalogue, such as "cat" in "something with cats"."""
    moods = {word for words in MOODS for word in words}
    known = moods | set(COLOUR_WORDS) | set(MATERIAL_WORDS) | set(Colour.__args__) | set(Material.__args__) | PLAIN_WORDS
    found = []
    for word in re.findall(r"[^\W\d_]{3,}", catalogue.name_key(feel or "")):
        for form in (word, *catalogue.singular_forms(word)):
            if word in known or form in known or form in found:
                break
            if any(mentions(entry["_name"], form) for entry in entries):
                found.append(form)
                break
    return found


def reading(feel: str | None, colors: list[str] | None, materials: list[str] | None) -> dict:
    """What the companion takes the player's words to mean. This is a suggestion, shown as such."""
    text = catalogue.name_key(feel or "")
    said = set(re.findall(r"[\w'-]+", text))
    moods = [words[0] for words in MOODS if said & set(words)]
    wanted = {"colors": list(dict.fromkeys(colors or [])), "materials": list(dict.fromkeys(materials or [])),
              "words": [], "moods": moods}
    for words, traits in MOODS.items():
        if said & set(words):
            if not colors:
                wanted["colors"] += [c for c in traits["colors"] if c not in wanted["colors"]]
            if not materials:
                wanted["materials"] += [m for m in traits["materials"] if m not in wanted["materials"]]
            wanted["words"] += [w for w in traits["words"] if w not in wanted["words"]]
    for field, synonyms, known in (("colors", COLOUR_WORDS, Colour.__args__), ("materials", MATERIAL_WORDS, Material.__args__)):
        named = [synonyms.get(word, word) for word in sorted(said)]
        wanted[field] += [value for value in dict.fromkeys(named) if value in known and value not in wanted[field]]
    return wanted


def mentions(text: str, word: str) -> bool:
    """A whole word or its plural. A trailing * also accepts a longer word that starts with it."""
    tail = "" if word.endswith("*") else r"(?:s|es)?(?!\w)"
    return re.search(r"(?<!\w)" + re.escape(word.rstrip("*")) + tail, text) is not None


def _spoken(words: list[str]) -> str:
    return ", ".join(word.rstrip("*") for word in words)


def _said(words: list[str]) -> str:
    return " and ".join(f"“{word}”" for word in words)


def understood(wanted: dict) -> bool:
    return any(wanted[key] for key in ("colors", "materials", "words", "said"))


def _share(pieces: list[dict], field: str, value: str) -> int:
    return sum(value in p[field] for p in pieces)


def set_fit(name_keys: set[str], pieces: list[dict], wanted: dict, feel_key: str) -> tuple[float, list[dict]]:
    """Score one set against the reading, with every reason in words a player can check."""
    count = len(pieces)
    score, why = 0.0, []
    if any(len(key) > 1 and key in feel_key for key in name_keys):
        score += 4
        why.append({"basis": "named", "detail": "you named this set"})
    in_name = [word for word in wanted["words"] if any(mentions(key, word) for key in name_keys)]
    if in_name:
        score += 2 * len(in_name)
        why.append({"basis": "set name", "detail": f"its name suggests {_spoken(in_name)}"})
    for field, label in (("colors", "colour"), ("materials", "material")):
        for value in wanted[field]:
            if (k := _share(pieces, field, value)) and k * 3 >= count:
                score += k / count
                why.append({"basis": label, "detail": f"{k} of {count} pieces are {value.replace('-', ' ')}"})
    for word in wanted["said"]:
        if k := sum(mentions(p["_name"], word) for p in pieces):
            score += 2 * k / count
            why.append({"basis": "your words", "detail": f"{k} of {count} pieces have {_said([word])} in their name"})
    named = sum(any(mentions(p["_text"], word) for word in wanted["words"]) for p in pieces)
    if named and not any(row["basis"] == "set name" for row in why):
        score += named / count
        why.append({"basis": "piece names", "detail": f"{named} of {count} pieces have a name that suggests it"})
    return score, why


def piece_fit(entry: dict, wanted: dict) -> tuple[float, list[dict]]:
    score, why = 0.0, []
    for field, label in (("colors", "colour"), ("materials", "material")):
        hits = [value for value in wanted[field] if value in entry[field]]
        if hits:
            score += len(hits)
            why.append({"basis": label, "detail": ", ".join(v.replace("-", " ") for v in hits)})
    words = [word for word in wanted["words"] if mentions(entry["_text"], word)]
    if words:
        score += 1.5 * len(words)
        why.append({"basis": "name", "detail": f"its name or description suggests {_spoken(words)}"})
    if said := [word for word in wanted["said"] if mentions(entry["_name"], word)]:
        score += 4 * len(said)
        why.insert(0, {"basis": "your words", "detail": f"its name has {_said(said)}"})
    return score, why


def _head_word(phrase: str) -> str:
    """The piece itself in "reading chair" or "small bookshelf"."""
    said = re.findall(r"\w+", catalogue.name_key(phrase))
    return said[-1] if said else ""


def named_like(entry: dict, phrase: str, *, whole: bool = True) -> bool:
    """Whether the piece's own name says it, in English or inside a longer word of the player's language.

    Without whole, only the last English word counts: a table lamp is a lamp."""
    word = _head_word(phrase)
    forms = {word, *catalogue.singular_forms(word)} - {""}
    name = entry["_name"] if whole else _head_word(entry["_name"])
    return any(mentions(name, form) or whole and form in entry["_own_name"] for form in forms)


def typed(phrase: str, all_kinds: dict[str, set[str]]) -> set[str]:
    """The catalogue's kinds for a word: "bed" is Beds, "lamp" is Lighting and "Stuhl" is Seating."""
    said = lookup(phrase, SAME_TYPE | PART_OF_TYPE) or phrase
    key = catalogue.name_key(said).rstrip("s")
    # "tree" is not Street Decor. Other languages join their words, so there a part is enough.
    return {kind for kind, names in all_kinds.items() if any(
        is_type(said, name) or key and (re.search(r"(?<!\w)" + re.escape(key), catalogue.name_key(name)) if name == kind
                                        else key in catalogue.name_key(name)) for name in names)}


def asked_pieces(kinds: list[str] | None, all_kinds: dict[str, set[str]], entries: list[dict]) -> tuple[dict[str, set[str]], list[str]]:
    """The piece IDs behind each word the player used, and the words nothing answers to.

    A garden lantern can be Street Decor, so a piece that is called one counts beside its kind. A word that is no kind,
    such as "fence", counts only through names."""
    chosen, missing = {}, []
    for phrase in kinds or []:
        found = typed(phrase, all_kinds) or typed(_head_word(phrase), all_kinds)
        by_name = not found or lookup(phrase, PART_OF_TYPE) or lookup(_head_word(phrase), PART_OF_TYPE)
        if ids := {e["id"] for e in entries if e["kind"] in found or by_name and named_like(e, phrase, whole=not found)}:
            chosen[phrase] = ids
        else:
            missing.append(phrase)
    return chosen, missing


def left_out(entry: dict, place: str | None, asked: set[str] | None, limit, budget: Budget | None) -> str | None:
    """Why a piece is not part of the answer for what the player asked, or None."""
    if place and entry["suits"] not in (place, "either"):
        return f"suits a {entry['suits']}"
    if asked and entry["id"] not in asked:
        return "another kind"
    if fits_size(entry["size"], limit) is False:
        return "too big"
    if budget is not None and (price := regular_price(entry["prices"], budget.currency)) and price["price"] > budget.amount:
        return "over budget"
    return None


def costs(pieces: list[dict]) -> tuple[dict[str, int], list[str]]:
    """Totals per stated currency for the pieces with a standing shop price, and the names of the rest."""
    totals: Counter[str] = Counter()
    unpriced = []
    for entry in pieces:
        if price := regular_price(entry["prices"]):
            totals[price["currency"]] += price["price"]
        else:
            unpriced.append(entry["name"])
    return dict(totals), unpriced


def within_budget(pieces: list[dict], budget: Budget | None) -> dict | None:
    """Cheapest first, the pieces a budget covers in its own currency. Other currencies and unpriced pieces are not counted."""
    if budget is None:
        return None
    priced = sorted(((regular_price(p["prices"], budget.currency), p) for p in pieces), key=lambda pair: pair[0]["price"] if pair[0] else 0)
    spent, chosen, beyond, other = 0, [], [], []
    for price, entry in priced:
        if price is None:
            other.append(entry["name"])
        elif spent + price["price"] <= budget.amount:
            spent += price["price"]
            chosen.append(entry["name"])
        else:
            beyond.append(entry["name"])
    return {"budget": budget.model_dump(), "covers": chosen, "spent": spent, "left": budget.amount - spent,
            "beyond_budget": beyond, "not_priced_in_this_currency": other}


def public_piece(entry: dict, *, why: list[dict] | None = None, have: bool | None = None) -> dict:
    row = {key: entry[key] for key in ("id", "name", "set", "kind", "suits", "colors", "materials", "how_to_get")
           if entry.get(key) not in (None, [])}
    if entry["size"]:
        row["size"] = _size_label(entry["size"])
    if entry["prices"]:
        row["prices"] = entry["prices"]
    if entry["craftable"]:
        row["craftable"] = True
    if why:
        row["suggested_because"] = why
    if have is not None:
        row["have"] = have
    return row


def _palette(pieces: list[dict], field: str) -> list[str]:
    counts = Counter(value for p in pieces for value in p[field])
    return [f"{value.replace('-', ' ')} ({n})" for value, n in counts.most_common(3)]


def _how_to_get(pieces: list[dict]) -> list[str]:
    counts = Counter(label for p in pieces for label in p["how_to_get"])
    return [f"{label} ({n})" for label, n in counts.most_common(4)]


HOUSE_GATE = re.compile(r"Home Rating of ([\d,]+)")
BIGGER_HOUSE = re.compile(r"\b(bigger|larger|next|new|upgrade\w*( \w+)?) (house|home)\b|\bhouse upgrades?\b")
HOUSE_NOTE = ("A Home Rating only opens the order. Each larger house also costs what is listed here. Name both when the player asks whether "
              "an upgrade is worth it, and ask which house they live in.")


def rating_tiers(table: dict, language: str) -> dict[str, dict]:
    """Group the Home Rating criteria by their English name, with each tier's threshold read from its own wording."""
    criteria: dict[str, dict] = {}
    for section in table.get("sections") or []:
        if not isinstance(section, dict) or section.get("id") != "criteria":
            continue
        for row in section.get("rows") or []:
            if not isinstance(row, dict):
                continue
            key = catalogue.localized(row.get("criterion"), "eng")
            check = catalogue.localized(row.get("check"), "eng") or ""
            entry = criteria.setdefault(key, {"criterion": catalogue.localized(row.get("criterion"), language),
                                              "cap": row.get("cap"), "tiers": []})
            match = TIER.search(check)
            entry["tiers"].append({"check": catalogue.localized(row.get("check"), language), "points": row.get("points"),
                                   **({"needs": int(match[1])} if match else {})})
    return criteria


def star_levels(table: dict, language: str) -> list[dict]:
    for section in table.get("sections") or []:
        if isinstance(section, dict) and section.get("id") == "star-levels":
            return [{"level": catalogue.localized(r.get("rank"), language), "needs": r.get("score"),
                     **({"unlocks": u} if (u := catalogue.localized(r.get("unlocks"), language)) else {})}
                    for r in section.get("rows") or [] if isinstance(r, dict)]
    return []


def houses(table: object, language: str) -> list[dict]:
    """The houses a player can order, smallest first. A house without a published Home Rating needs none."""
    rows = []
    for section in (table.get("sections") if isinstance(table, dict) else None) or []:
        for row in section.get("rows", []) if section.get("id") == "my-house" else []:
            gate = HOUSE_GATE.search(catalogue.localized(row.get("unlock"), "eng") or "")
            cost = [{"name": catalogue.localized(part.get("name"), language), "quantity": part.get("qty")} for part in row.get("cost") or []]
            if gate or cost:
                rows.append({"house": catalogue.localized(row.get("house"), language),
                             "home_rating": int(gate[1].replace(",", "")) if gate else 0,
                             "cost": cost, "build_days": row.get("days"), "interior": catalogue.localized(row.get("interior"), language),
                             "storage": row.get("storage")})
    return sorted(rows, key=lambda row: row["home_rating"])


async def houses_asked_about(query: str, language: str) -> dict:
    """Houses are upgrades, not catalogue entries, so a name search finds nothing without this table."""
    said = catalogue.name_key(query)
    table = await catalogue.fetch("/datasets/upgrades", langs="eng" if language == "eng" else f"{language},eng")
    if table["status"] != "ok":
        return {}
    english = [catalogue.name_key(row["house"]) for row in houses(table.get("data"), "eng")]
    local = houses(table.get("data"), language)
    named = [row for name, row in zip(english, local, strict=True)
             if any(key and (key in said or len(said) > 4 and said in key) for key in (name, catalogue.name_key(row["house"])))]
    if not named and not BIGGER_HOUSE.search(said):
        return {}
    return {"houses": named or local, "house_note": HOUSE_NOTE, "houses_url": catalogue.SOURCE + "/data/upgrades"}


def rating_rules(table: dict, upgrades: object, language: str) -> dict:
    """Everything the Home Rating counts and which houses it opens, for a player who has not named a style."""
    larger = houses(upgrades, language)
    return {**({"houses": larger, "house_note": HOUSE_NOTE} if larger else {}), "criteria": list(rating_tiers(table, language).values()), "star_levels": star_levels(table, language),
            "reference_url": catalogue.SOURCE + "/data/home-rating",
            "coverage": "The public table of what the evaluator counts inside the home; a garden piece is not one of them. "
                        "Tiers of one criterion do not stack: only the highest one reached pays. This companion cannot see what "
                        "stands in the home. The Home Rating screen in game shows the current score."}


def home_rating(table: dict, pieces: list[dict], language: str) -> dict:
    """What the public Home Rating table says, and where this look would stand if every piece were placed in one home."""
    criteria = rating_tiers(table, language)
    outdoors = sum(p["suits"] == "garden" for p in pieces)
    pieces = [p for p in pieces if p["suits"] != "garden"]
    largest = lambda field: max(Counter(v for p in pieces for v in p[field]).values(), default=0)
    sets = Counter(p["set_key"] for p in pieces if p["set_key"])
    counts = {"Pieces from one set": max(sets.values(), default=0), "Variety of sets": len(sets),
              "Matching colors": largest("colors"), "Matching material": largest("materials")}
    shown = []
    for key, count in counts.items():
        if key not in criteria:
            continue
        entry = criteria[key]
        tiers = sorted((t for t in entry["tiers"] if "needs" in t and type(t["points"]) is int), key=lambda t: t["needs"])
        reached = max((t["points"] for t in tiers if count >= t["needs"]), default=0)
        upcoming = next((t for t in tiers if count < t["needs"]), None)
        shown.append({"criterion": entry["criterion"], "this_look": count, "points": reached, "most": entry["cap"],
                      **({"next": {"needs": upcoming["needs"], "points": upcoming["points"]}} if upcoming else {})})
    return {"criteria": shown,
            "not_counted": ["Matching style: the catalogue lists no style for any piece",
                            "Rare furniture and Decorations: the catalogue does not say how each piece counts",
                            "Furniture count and repeats: they depend on everything in the home"],
            **({"garden_pieces_not_counted": outdoors} if outdoors else {}),
            "star_levels": star_levels(table, language), "reference_url": catalogue.SOURCE + "/data/home-rating",
            "coverage": "Counted as if every piece of this look stood inside one home. The rating counts everything placed there, "
                        "and tiers of one criterion do not stack. Check the Home Rating screen in game."}


def saved_look(goals: list[dict], goal_id: str) -> DecoratingLook | None:
    """The look kept with one goal, or None when the goal has none."""
    goal = next((goal for goal in goals if goal["id"] == goal_id), None)
    return DecoratingLook.model_validate(goal["look"]) if goal and goal.get("look") else None


def no_saved_look(goal_id: str) -> dict:
    return {"status": "not_found", "goal_id": goal_id,
            "action": "Find the goal with list_goals, or start again from the player's words."}


async def _read(path: str, language: str) -> dict:
    langs = "eng" if language == "eng" else f"{language},eng"
    result = await catalogue.fetch(path, langs=langs)
    if result["status"] == "ok":
        data = result.get("data")
        if path == "/furniture" and not isinstance(data, list) or path != "/furniture" and not isinstance(data, dict):
            return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    return result


async def decorate(*, feel: str | None = None, place: str | None = None, colors: list[str] | None = None,
                   materials: list[str] | None = None, kinds: list[str] | None = None, budget: Budget | None = None,
                   max_size: str | None = None, set_name: str | None = None, pieces: list[str] | None = None,
                   have: list[str] | None = None, saved: DecoratingLook | None = None, goal_id: str | None = None,
                   include_home_rating: bool = False, language: str = "eng") -> dict[str, Any]:
    """Suggest sets and pieces for a mood, or open one look with what is still missing."""
    if saved is not None:
        feel = feel if feel is not None else saved.feel
        place = place or saved.place
        budget = budget or saved.budget
        if set_name is None and pieces is None:
            # The kept pieces are the look. Its set names where it started, without adding pieces back.
            pieces = list(saved.pieces)
        have = list(dict.fromkeys([*saved.have, *(have or [])]))
    furniture = await _read("/furniture", language)
    if furniture["status"] != "ok":
        return furniture
    shops, listings = await read_shops(language)
    sets_table = await _read("/datasets/furniture-sets", language)
    offers = shop_offers(listings)
    set_names, set_keys = {}, {}
    sections = (sets_table.get("data") or {}).get("sections") if sets_table["status"] == "ok" else None
    for section in sections if isinstance(sections, list) else []:
        for row in section.get("rows") or [] if isinstance(section, dict) else []:
            if isinstance(row, dict) and (english := catalogue.localized(row.get("set"), "eng")):
                set_names[english] = catalogue.localized(row.get("set"), language)
                set_keys[english] = {catalogue.name_key(english), catalogue.name_key(set_names[english])}
    rows = [row for row in furniture["data"] if isinstance(row, dict) and isinstance(row.get("id"), str)
            and catalogue.PUBLIC_ITEM.fullmatch(row["id"])]
    entries = [piece(row, language, offers, set_names) for row in rows]
    names_by_key: dict[str, set[str]] = {}
    for row in rows:
        for lang in {language, "eng"}:
            if label := catalogue.localized(row.get("name"), lang):
                names_by_key.setdefault(catalogue.name_key(label), set()).add(row["id"])
    by_set: dict[str, list[dict]] = {}
    for entry in entries:
        if entry["set_key"]:
            by_set.setdefault(entry["set_key"], []).append(entry)
            set_keys.setdefault(entry["set_key"], {catalogue.name_key(entry["set_key"])})
    all_kinds: dict[str, set[str]] = {}
    for row in furniture["data"]:
        if names := furniture_labels(row, language):
            all_kinds.setdefault(names[0], set()).update(names)
    by_word, unknown_kinds = asked_pieces(kinds, all_kinds, entries)
    chosen = set().union(*by_word.values()) or None
    limit = parse_size(max_size) if max_size else None
    wanted = reading(feel, colors, materials)
    wanted["said"] = [word for word in own_words(feel, entries) if word not in wanted["words"]]
    asked = {key: value for key, value in (("place", place), ("kinds", kinds), ("max_size", max_size),
                                            ("budget", budget.model_dump() if budget else None)) if value}
    base = {"status": "ok", "source": catalogue.SOURCE, "observed_at": furniture.get("observed_at"),
            **({"your_words": feel} if feel else {}), **({"asked": asked} if asked else {})}
    if unknown_kinds:
        base["kinds_not_found"] = {"said": unknown_kinds, "known_kinds": sorted(all_kinds)}
    if shops["status"] != "ok":
        base["prices_unavailable"] = shops["status"]
    rating, upgrades = None, None
    if include_home_rating:
        table, larger = await asyncio.gather(_read("/datasets/home-rating", language), _read("/datasets/upgrades", language))
        upgrades = larger.get("data")
        rating = table.get("data") if table["status"] == "ok" else None
        if rating is None:
            base["home_rating_unavailable"] = table["status"]

    if set_name is not None or pieces:
        kept_set = saved.set if saved is not None and set_name is None else None
        look = _look(base, entries, by_set, set_keys, names_by_key, set_name, pieces or [], have or [], wanted,
                     feel, place, chosen, limit, budget, rating, language, goal_id, furniture.get("observed_at"),
                     kept_set)
        return await with_materials(look, language)
    feel_key = catalogue.name_key(feel or "")
    named = any(len(key) > 1 and key in feel_key for keys in set_keys.values() for key in keys)
    if not (understood(wanted) or place or chosen or named or budget):
        if rating is not None:
            return {**base, "status": "rating_rules", "home_rating": rating_rules(rating, upgrades, language),
                    "action": "Tell the player which criteria usually pay most and what costs points. Ask for their current score and "
                              "what they already placed. Pass pieces with home_rating to count a look, or a style in feel to get ideas."}
        return {**base, "status": "tell_me_more", "known_moods": [words[0] for words in MOODS],
                "action": "Ask how the room or garden should feel, or which colours, materials or pieces the player imagines. "
                          "Pass their words as feel, with English mood words for another language."}
    # The evaluator only looks inside the home, so a garden fence is no cheap way to a better rating.
    place = place or ("room" if rating else None)
    return _ideas(base, entries, by_set, set_keys, wanted, feel_key, place, by_word,
                  limit, budget, rating_rules(rating, upgrades, language) if rating is not None else None)


async def with_materials(look: dict, language: str) -> dict:
    """List what the craftable pieces the player still needs are made from, and add it up for the whole look."""
    wanted = {row["id"]: row for row in look.get("pieces", []) if row.get("craftable") and not row["have"]}
    if not wanted:
        return look
    langs = "eng" if language == "eng" else f"{language},eng"
    designs, *tables = await asyncio.gather(*(catalogue.fetch(path, langs=langs) for path in ("/recipe", "/forage", "/critter")))
    if designs["status"] != "ok" or not isinstance(designs.get("data"), list):
        look["materials_unavailable"] = designs["status"] if designs["status"] != "ok" else "source_schema_changed"
        return look
    names = {row["id"]: catalogue.localized(row.get("name"), language) for table in tables
             if table["status"] == "ok" and isinstance(table.get("data"), list)
             for row in table["data"] if isinstance(row, dict) and isinstance(row.get("id"), str)}
    totals: Counter[str] = Counter()
    listed = set()
    for card in designs["data"]:
        made = card.get("output") if isinstance(card, dict) else None
        key = made.get("id") if isinstance(made, dict) else None
        if key not in wanted or key in listed or (needs := recipes.material_requirements(card)) is None:
            continue
        listed.add(key)
        wanted[key]["craft_from"] = [f"{amount} {names.get(item) or item}" for item, amount in needs.items()]
        totals.update(needs)
    if listed:
        look["missing_crafting_materials"] = {
            "pieces": len(listed),
            "total": [{"id": item, "name": names.get(item) or item, "quantity": amount} for item, amount in totals.most_common()],
            "note": "One of each missing craftable piece. Each design needs its Inspo Card. Ask which ones they have."}
    if unlisted := [row["name"] for key, row in wanted.items() if key not in listed]:
        look["materials_not_listed"] = unlisted
    return look


def _ideas(base, entries, by_set, set_keys, wanted, feel_key, place, by_word, limit, budget, rules) -> dict:
    chosen = set().union(*by_word.values())
    # With a mood, colour or set name to go on, only sets that fit it are suggested. With only a place or kind, the
    # sets with the most fitting pieces come first.
    fit_needed = understood(wanted) or any(
        len(key) > 1 and key in feel_key for keys in set_keys.values() for key in keys)
    ranked = []
    for key, members in by_set.items():
        fitting = [p for p in members if left_out(p, place, None, limit, None) is None]
        if not fitting or (chosen and not any(p["id"] in chosen for p in members)):
            continue
        score, why = set_fit(set_keys.get(key, set()), members, wanted, feel_key)
        if place:
            why.append({"basis": "place", "detail": f"{len(fitting)} of {len(members)} pieces suit a {place}"})
        if chosen:
            why.append({"basis": "kind", "detail": "includes " + ", ".join(p["name"] or p["id"] for p in fitting if p["id"] in chosen)})
        if score <= 0 and fit_needed:
            continue
        ranked.append((score * len(fitting) / len(members), len(fitting), key, members, fitting, why))
    ranked.sort(key=lambda row: (-row[0], -row[1], row[2]))
    if budget is not None:
        # Two sets the budget can start, then the best one it cannot, which the player may craft or earn instead.
        starts = [row for row in ranked if within_budget(row[4], budget)["covers"]]
        others = [row for row in ranked if row not in starts]
        ranked = [*starts[:2], *others[:1], *starts[2:], *others[1:]]
    shown_sets = []
    for _, _, key, members, fitting, why in ranked[:SETS_SHOWN]:
        totals, unpriced = costs(fitting)
        summary = {"set": members[0]["set"], "pieces": len(members), "suggested_because": why,
                   "catalogue": {"colours": _palette(members, "colors"), "materials": _palette(members, "materials"),
                                 "how_to_get": _how_to_get(members), "shop_prices_total": totals,
                                 "pieces_without_shop_price": len(unpriced)}}
        if len(fitting) != len(members):
            summary["fitting_pieces"] = len(fitting)
        if budget is not None:
            covered = within_budget(fitting, budget)
            summary["budget_covers"] = {"pieces": len(covered["covers"]), "of": len(fitting),
                                        "without_a_price_in_" + budget.currency: len(covered["not_priced_in_this_currency"])}
        shown_sets.append(summary)
    in_shown = {row[2] for row in ranked[:SETS_SHOWN]}
    scored = []
    for entry in entries:
        if entry["set_key"] in in_shown or left_out(entry, place, chosen, limit, budget) is not None:
            continue
        score, why = piece_fit(entry, wanted)
        if carried := [_head_word(word) for word in by_word
                       if _head_word(word) not in wanted["said"] and named_like(entry, word)]:
            score += 4
            why.insert(0, {"basis": "your words", "detail": f"its name has {_said(carried)}"})
        price = regular_price(entry["prices"], budget.currency) if budget is not None else None
        if score > 0 or chosen or (price and not understood(wanted)):
            scored.append((score, entry["name"] or "", entry, why, price["price"] if price else None))
    # With a budget, what the player can buy comes before what has no price in that currency.
    scored.sort(key=lambda row: (budget is not None and row[4] is None, -row[0], row[4] or 0, row[1]))
    per_set: Counter[str | None] = Counter()
    per_kind: Counter[str | None] = Counter()
    picked, unmet = [], []
    # Someone who asks for a chair, a shelf and a lantern sees one of each before a second chair.
    for word, found in by_word.items():
        fitting = [row for row in scored if row[2]["id"] in found]
        if row := next((row for row in fitting if row not in picked), None):
            per_set[row[2]["set_key"]] += 1
            picked.append(row)
            if not row[3]:
                row[3].append({"basis": "kind", "detail": "the kind you asked for; nothing in the catalogue ties it to the mood"
                               if understood(wanted) else "the kind you asked for"})
        elif not fitting and not any(p["id"] in found for ranked_set in ranked[:SETS_SHOWN] for p in ranked_set[4]):
            unmet.append(word)
    for row in scored:
        if row in picked or (row[0] <= 0 and understood(wanted)):
            continue
        # The cheapest pieces are often all fences. A small budget should still show more than one kind.
        if budget is not None and not chosen:
            per_kind[row[2]["kind"]] += 1
            if per_kind[row[2]["kind"]] > 2:
                continue
        # Two from one set at most, so a single set does not crowd out the other ideas.
        if row[2]["set_key"] is None or per_set[row[2]["set_key"]] < 2:
            per_set[row[2]["set_key"]] += 1
            picked.append(row)
    read_as = {key: wanted[key] for key in ("moods", "colors", "materials") if wanted[key]}
    if read_as:
        base = {**base, "read_as": {**read_as, "note": "The companion's reading of the player's words, used to suggest; "
                                                       "not a catalogue fact."}}
    result = {**base, "sets": shown_sets, "pieces": [public_piece(e, why=why) for _, _, e, why, _ in picked[:max(PIECES_SHOWN, len(by_word))]]}
    if unmet:
        result["nothing_fits_for"] = {"said": unmet, "note": "The catalogue has this kind, but no piece fits the place, size or budget."}
    if not shown_sets and not result["pieces"]:
        result["status"] = "no_match"
        result["action"] = ("Ask which colours, materials or kind of piece the player imagines, or pass set_name to open a "
                            "set they already like.")
    if rules is not None:
        result["home_rating"] = {**rules,
                                 "note": "Open a set with home_rating to see where a whole look would stand."}
    result["next"] = ("Open a set with set_name, or name pieces, to list each piece with how to get it and its shop prices. "
                      "Pass have with the pieces the player owns to see what is missing.")
    result["coverage"] = COVERAGE
    return result


def _look(base, entries, by_set, set_keys, names_by_key, set_name, piece_names, have_names, wanted, feel, place,
          asked, limit, budget, rating, language, goal_id, read_at, kept_set=None) -> dict:
    chosen_set = kept_set if kept_set in by_set else None
    look_ids: list[str] = []
    if set_name is not None:
        key = catalogue.name_key(set_name)
        exact = [k for k, keys in set_keys.items() if key in keys and k in by_set]
        close = [k for k, keys in set_keys.items() if k in by_set and any(key and (key in n or n in key) for n in keys)]
        options = exact or close
        if len(options) != 1:
            return {**base, "status": "choose_set" if options else "set_not_found",
                    "candidates": [by_set[k][0]["set"] for k in options] or sorted(e[0]["set"] for e in by_set.values()),
                    "action": "Ask which set the player means and pass its name as set_name."}
        chosen_set = options[0]
        look_ids += [e["id"] for e in by_set[chosen_set]]
    found, unclear = resolve(piece_names, entries, names_by_key)
    look_ids = list(dict.fromkeys([*look_ids, *found]))
    if not look_ids:
        return {**base, "status": "choose_pieces", "unclear_pieces": unclear,
                "action": "Ask which pieces the player means, then pass their names or IDs as pieces."}
    by_id = {e["id"]: e for e in entries}
    owned, unclear_have = resolve(have_names, entries, names_by_key)
    owned_set = set(owned)
    look = [by_id[i] for i in look_ids]
    listed, missing, left = [], [], []
    for entry in look:
        reason = left_out(entry, place, asked, limit, None)
        if reason:
            left.append({"name": entry["name"], "reason": reason})
            continue
        has = entry["id"] in owned_set
        row = public_piece(entry, have=has)
        if chosen_set and entry["set_key"] == chosen_set:
            del row["set"]  # Named once on the look.
        listed.append(row)
        if not has:
            missing.append(entry)
    totals, unpriced = costs(missing)
    result = {**base, "look": {"set": by_set[chosen_set][0]["set"] if chosen_set else None, "pieces": len(look),
                               **({"suggested_because": set_fit(set_keys.get(chosen_set, set()), by_set[chosen_set], wanted,
                                                                catalogue.name_key(feel or ""))[1]}
                                  if chosen_set and feel else {})},
              "pieces": listed, "missing": len(missing), "have": [by_id[i]["name"] for i in owned if i in set(look_ids)],
              "missing_shop_prices_total": totals, "missing_without_shop_price": unpriced}
    if extra := [by_id[i]["name"] for i in owned if i not in set(look_ids)]:
        result["have_outside_this_look"] = extra
    if unclear or unclear_have:
        result["unclear_names"] = unclear + unclear_have
    if left:
        result["left_out"] = left
    if covered := within_budget(missing, budget):
        result["within_budget"] = covered
    if rating is not None:
        result["home_rating"] = home_rating(rating, [e for e in look if not left_out(e, place, asked, limit, None)], language)
    draft = DecoratingLook(feel=feel, place=place, set=chosen_set, pieces=look_ids[:60],
                           have=[i for i in owned if i in set(look_ids)][:60], budget=budget,
                           reference_read_at=read_at)
    result["look_draft"] = draft.model_dump(mode="json", exclude_none=True)
    if goal_id:
        result["goal_id"] = goal_id
    result["next"] = ("To keep this look with the player's goals, pass look_draft as look to save_goal, or to edit_goal for a "
                      "saved one. When asked what it costs, give missing_crafting_materials beside the shop prices. "
                      "plan_furniture compares one craftable piece with the bag.")
    result["coverage"] = COVERAGE
    return result
