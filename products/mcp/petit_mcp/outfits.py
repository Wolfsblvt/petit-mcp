"""Plan a player's outfit locally from whole clothing, outfit-set and shop tables."""

from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import UTC, datetime
from itertools import product
import re
from typing import Annotated

from pydantic import BaseModel, Field

from . import catalogue
from .collection import Name, Note
from .ingredients import ItemCount, bag_counts_at
from .reference_tables import ShopListing, read_shops, source_changed
from .shopping import currency_key
from .visits import GiftReports

DESCRIPTION = """What should I wear? Suggest a player outfit, e.g. a cool winter look in blue, or what goes with my jeans.
Use feel for the player's words. Give language for localized names and answer in that language. For other languages,
include English style, color and material words in styles, colors and materials, and add 'winter' to feel for a winter look.
Pass wearing for pieces they own and want to build around, have for
other pieces they own, and planet to include their dated saved clothing counts. No planet is needed. To price a chosen
outfit pass set_name or the exact pieces, keeping have and wearing. Add budget with amount and currency when given.
Explain the companion's suggestions separately from listed styles. Missing means ownership unconfirmed or counted zero.
Check rotating shelves in game. For a Neighbor's wardrobe use get_neighbor_wardrobe_guide."""

Names = Annotated[list[Name], Field(min_length=1, max_length=30)]
Traits = Annotated[list[Name], Field(min_length=1, max_length=12)]


class Budget(BaseModel):
    """The player's spending limit in one shop currency, including a zero-spending request."""

    amount: ItemCount
    currency: Name


STYLES = {"cool", "youthful", "romantic", "sporty", "playful", "professional", "classic", "artsy"}
COLORS = {"blue", "white", "black", "pink", "green", "brown", "yellow", "red", "gray", "purple", "orange",
          "gold", "teal", "silver", "multicolor"}
MATERIALS = {"fabric", "plush", "plastic", "yarn", "leather", "rubber", "metal", "silk", "denim", "natural-fiber", "paper"}
ALIASES = {"grey": "gray", "colourful": "multicolor", "colorful": "multicolor", "blau": "blue", "weiß": "white",
           "schwarz": "black", "rot": "red", "grün": "green", "grau": "gray", "gelb": "yellow", "braun": "brown",
           "sportlich": "sporty", "romantisch": "romantic", "klassisch": "classic", "verspielt": "playful",
           "bleu": "blue", "azul": "blue", "blu": "blue", "hiver": "winter", "invierno": "winter",
           "inverno": "winter", "snowy": "winter", "snow": "winter", "wintry": "winter"}
NEUTRALS = {"white", "black", "gray"}
CORE = ("top", "bottoms", "footwear")


@dataclass(frozen=True)
class Piece:
    id: str
    name: str
    english: str
    slot: str
    kind: str | None
    styles: list[str]
    colors: list[str]
    materials: list[str]
    sources: list[str]
    offers: list[ShopListing]

    def price(self, currency: str | None) -> ShopListing | None:
        """Only standing prices in one currency can count towards a total."""
        offers = [o for o in self.offers if not o.temporary and o.price > 0 and (not currency or o.currency == currency)]
        if len({o.currency for o in offers}) != 1:
            return None
        return min(offers, key=lambda o: o.price)


def _piece(row: dict, language: str, offers: list[ShopListing]) -> Piece | None:
    name = catalogue.localized(row.get("name"), language)
    slot = catalogue.field_value(row, "slot")
    if not name or not isinstance(slot, str) or not slot.startswith("clothing:"):
        return None
    kind = catalogue.field_value(row, "subType")
    sources = catalogue.field_value(row, "sources")
    labels = []
    if isinstance(sources, list):
        labels = [catalogue.localized(s.get("label"), language) for s in sources if isinstance(s, dict)]
    if not any(labels) and isinstance(row.get("extra"), list):
        labels = [catalogue.localized(s.get("value"), language) for s in row["extra"]
                  if isinstance(s, dict) and catalogue.localized(s.get("label"), "eng") in
                  {"Default unlocked", "Obtained from", "How to get", "Found in box"}]
    return Piece(row["id"], name, catalogue.localized(row.get("name"), "eng") or name, slot.partition(":")[2],
                 kind.removeprefix("clothing:") if isinstance(kind, str) else None,
                 catalogue.tags(row, "styles"), catalogue.tags(row, "colors"), catalogue.tags(row, "materials"),
                 [label for label in labels if label], offers)


def _sets(table: dict, language: str, items: dict[str, Piece]) -> tuple[dict, dict]:
    """A published set can offer two alternatives for one slot. Keep them as separate looks."""
    result, keys = {}, defaultdict(set)
    for section in table["sections"]:
        if not isinstance(section, dict) or not isinstance(section.get("rows"), list):
            continue
        for row in section["rows"]:
            if not isinstance(row, dict) or not isinstance(row.get("pieces"), list):
                continue
            name = catalogue.localized(row.get("set"), language)
            refs = [p.get("ref") for p in row["pieces"] if isinstance(p, dict)]
            if not name or not refs or len(refs) != len(row["pieces"]) or row.get("count", len(refs)) != len(refs):
                continue
            if not all(isinstance(ref, str) and ref in items for ref in refs):
                continue
            slots = defaultdict(list)
            for ref in refs:
                slots[items[ref].slot].append(items[ref])
            if "one-piece" in slots and ("top" in slots or "bottoms" in slots):
                continue
            result[name] = [list(look) for look in product(*slots.values())]
            for lang in (language, "eng"):
                keys[catalogue.name_key(catalogue.localized(row["set"], lang))].add(name)
    return result, keys


def _words(feel: str, styles: list[str], colors: list[str], materials: list[str]) -> set[str]:
    words = re.findall(r"[\w-]+", catalogue.name_key(feel))
    words.extend(catalogue.name_key(word) for word in styles + colors + materials)
    return {ALIASES.get(word, word) for word in words}


def _fit(piece: Piece, words: set[str], anchors: list[Piece]) -> tuple[int, list[str]]:
    """Explain each match from public traits, keeping the pairing judgment separate."""
    why = []
    score = 0
    for label, traits, weight in (("style", piece.styles, 3), ("color", piece.colors, 4), ("material", piece.materials, 2)):
        if matched := words.intersection(traits):
            why.append(f"Requested {label}: {', '.join(sorted(matched))}")
            score += weight
    if "winter" in words:
        if re.search(r"\b(winter|snow|beanie|scarf|coat|parka|sweater|cardigan)\b", piece.english, re.I):
            why.append("Winter look: " + piece.name)
            score += 4
        elif piece.kind in {"outerwear", "knitwear", "boots", "long-socks", "tights"}:
            why.append("For a winter look, try " + piece.kind)
            score += 2
        elif piece.kind in {"shorts", "sandals", "t-shirt", "short-skirt"} or re.search(r"\b(shorts|sandals)\b", piece.english, re.I):
            score -= 4
    if piece in anchors:
        return score, ["Your starting piece", *why]
    for anchor in anchors:
        if common := set(piece.styles).intersection(anchor.styles):
            why.append(f"Shares {', '.join(sorted(common))} style with {anchor.name}")
            score += 3
        if common := set(piece.colors).intersection(anchor.colors):
            why.append(f"Repeats {', '.join(sorted(common))} from {anchor.name}")
            score += 2
    if not why and NEUTRALS.intersection(piece.colors) and (anchors or words & COLORS):
        why.append("Neutral accent for the palette")
        score += 1
    return score, why


def _wardrobe(items: dict[str, Piece], named: list[str], records: list[dict], gifts: GiftReports | None) -> dict:
    """A later gift can make a dated count uncertain. Today's explicit answer takes precedence."""
    owned = {}
    current, _ = bag_counts_at(records, datetime.now(UTC))
    for row in current:
        if piece := items.get(row["item_id"]):
            evidence = {"count": row["quantity"], "observed_at": row["observed_at"]}
            if row["quantity"] and gifts:
                if gift := gifts.after_count(piece.id, piece.name, row["observed_at"], aliases=[piece.english]):
                    evidence["recheck_after_gift"] = gift
            owned[piece.id] = evidence
    for ref in named:
        owned[ref] = {"reported": "player"}
    return owned


def _have(piece: Piece, wardrobe: dict) -> bool:
    evidence = wardrobe.get(piece.id, {})
    return bool(evidence.get("reported") or (evidence.get("count") and not evidence.get("recheck_after_gift")))


def _quote(look: list[Piece], wardrobe: dict, budget: Budget | None, currency: str | None,
           fits: dict, *, name: str | None = None, suggestion: bool = False) -> dict:
    """Show every missing piece, even when its price or the player's ownership is unknown."""
    pieces, missing, unpriced = [], [], []
    totals = Counter()
    for piece in look:
        have = _have(piece, wardrobe)
        row = {"id": piece.id, "name": piece.name, "slot": piece.slot, "have": have,
               "catalogue": {"styles": piece.styles, "colors": piece.colors, "materials": piece.materials,
                             "how_to_get": piece.sources},
               "shop_prices": [{**o.offer(), "currency": o.display_currency} for o in piece.offers]}
        if piece.id in wardrobe:
            row["ownership"] = wardrobe[piece.id]
        reasons = fits[piece.id][1]
        if reasons or name:
            row["suggested_because"] = reasons or ["Part of the published set"]
        if not have:
            missing.append(piece.name)
            if price := piece.price(currency):
                totals[price.display_currency] += price.price
            else:
                unpriced.append(piece.name)
        pieces.append(row)
    missing_slots = _open_slots(look)
    partial = suggestion and bool(missing_slots or unpriced)
    price_field = "listed_piece_subtotals" if partial else "missing_shop_totals"
    result = {"pieces": pieces, "missing": missing, price_field: dict(totals), "unpriced": unpriced}
    if missing_slots:
        result["open_slots"] = missing_slots
    if name:
        result["published_set"] = name
    if budget:
        cost = sum(totals.values())
        if not partial or cost > budget.amount:
            result["within_budget"] = not unpriced and cost <= budget.amount
        if cost > budget.amount:
            result["at_least_short"] = cost - budget.amount
        elif not unpriced and not partial:
            result["remaining"] = budget.amount - cost
    return result


def _mix(items: dict[str, Piece], anchors: list[Piece], wardrobe: dict, budget: Budget | None,
         currency: str | None, fits: dict, winter: bool) -> list[Piece]:
    """Reserve enough for the remaining slots before choosing a favourite. Spend the budget once."""
    slots = ["footwear"] if any(p.slot == "one-piece" for p in anchors) else list(CORE)
    if winter:
        slots.append("headwear")
    filled = {p.slot for p in anchors}
    remaining = budget.amount if budget else None
    options = defaultdict(list)
    for piece in items.values():
        if piece.slot not in slots or piece.slot in filled:
            continue
        price = piece.price(currency)
        have = _have(piece, wardrobe)
        cost = 0 if have else price.price if price else None
        if budget and (cost is None or cost > budget.amount):
            continue
        score = fits[piece.id][0]
        if score > 0 or have or (piece.slot in CORE and score == 0):
            options[piece.slot].append((piece, cost, score))
    chosen = list(anchors)

    def rank(option):
        piece, cost, score = option
        shared = sum(bool(set(piece.colors).intersection(p.colors)) for p in chosen)
        return -score, -shared, cost is None, cost or 0, piece.id

    for index, slot in enumerate(slots):
        choices = options[slot]
        if not choices:
            continue
        if remaining is not None:
            reserve = sum(min(cost for _, cost, _ in options[key]) for key in slots[index + 1:]
                          if key in CORE and options[key])
            affordable = [option for option in choices if option[1] <= remaining]
            choices = [option for option in affordable if option[1] + reserve <= remaining] or affordable
            if not choices:
                continue
        piece, cost, _ = min(choices, key=rank)
        chosen.append(piece)
        if remaining is not None:
            remaining -= cost
    return chosen


def _set_choices(sets: dict, anchors: list[Piece], words: set[str], fits: dict,
                 wardrobe: dict, budget: Budget | None, currency: str | None) -> tuple[list[dict], list[dict]]:
    """Rank published looks by the share of pieces that fit, so long sets do not win by size."""
    ranked = []
    for name, variants in sets.items():
        for look in variants:
            if not all(p in look for p in anchors):
                continue
            score = sum(fits[p.id][0] for p in look) / len(look)
            matched = {word for p in look for word in p.styles + p.colors + p.materials if word in words}
            if not matched and not anchors and not ("winter" in words and score > 1) and not (budget and not words):
                continue
            rank = (not _open_slots(look), len(matched), score, sum(_have(p, wardrobe) for p in look))
            ranked.append((rank, name, look))
    ranked.sort(key=lambda row: row[0], reverse=True)
    suggested, outside = [], []
    for _, name, look in ranked:
        quote = _quote(look, wardrobe, budget, currency, fits, name=name, suggestion=True)
        if budget and quote.get("within_budget") is not True:
            if quote["unpriced"] and not anchors:
                continue
            if not outside:
                outside.append(quote)
        elif len(suggested) < 2:
            suggested.append(quote)
    return suggested, outside


def _conflict(look: list[Piece]) -> bool:
    slots = [p.slot for p in look]
    return len(slots) != len(set(slots)) or ("one-piece" in slots and ("bottoms" in slots or "top" in slots))


def _open_slots(look: list[Piece]) -> list[str]:
    slots = {p.slot for p in look}
    needed = ("footwear",) if "one-piece" in slots else CORE
    return [slot for slot in needed if slot not in slots]


async def plan(*, feel: str | None = None, styles: list[str] | None = None, colors: list[str] | None = None,
               materials: list[str] | None = None, wearing: list[str] | None = None, have: list[str] | None = None,
               pieces: list[str] | None = None, set_name: str | None = None, budget: Budget | None = None,
               language: str = "eng", records: list[dict] | None = None, gifts: GiftReports | None = None) -> dict:
    """Suggest compatible pieces or price the player's exact selection without changing the wardrobe."""
    langs = "eng" if language == "eng" else f"{language},eng"
    clothes = await catalogue.fetch("/clothing", langs=langs)
    if clothes["status"] != "ok":
        return clothes
    if not isinstance(clothes.get("data"), list):
        return source_changed()
    shops, listings = await read_shops(language)
    offers = defaultdict(list)
    for listing in listings:
        if listing.ref and listing.ref.startswith("clothing.") and not listing.section.startswith("wardrobe"):
            offers[listing.ref].append(listing)
    items, names = {}, defaultdict(set)
    for row in clothes["data"]:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str) or not re.fullmatch(r"clothing\.\d+", row["id"]):
            continue
        if piece := _piece(row, language, offers[row["id"]]):
            items[piece.id] = piece
            for label in (piece.name, piece.english):
                names[catalogue.name_key(label)].add(piece.id)
    if not items:
        return source_changed()
    base = {"status": "ok", "source": catalogue.SOURCE, "language": language, "observed_at": clothes.get("observed_at"),
            "coverage": "Styles, colors and materials are catalogue tags. Pairing and winter cues are suggestions. "
                        "Missing means no confirmed ownership here. Check today's stock and unlocks in game. "
                        "Only standing player shop prices count. Unpriced pieces are excluded from totals."}
    if shops["status"] != "ok":
        base["prices_unavailable"] = shops["status"]
    else:
        base["shops"] = {"url": shops["url"], "observed_at": shops.get("observed_at")}
    currency = None
    if budget:
        base["budget"] = budget.model_dump()
        key = currency_key(budget.currency)
        currencies = {o.currency for rows in offers.values() for o in rows
                      if key in {currency_key(o.currency), currency_key(o.display_currency)}}
        if len(currencies) != 1 and shops["status"] == "ok":
            return {**base, "status": "choose_currency", "currencies": sorted({o.display_currency for rows in offers.values() for o in rows})}
        currency = next(iter(currencies), budget.currency)

    sets, set_keys = {}, {}
    if not pieces:
        table = await catalogue.fetch("/datasets/outfit-sets", langs=langs)
        data = table.get("data")
        if table["status"] == "ok" and isinstance(data, dict) and isinstance(data.get("sections"), list):
            sets, set_keys = _sets(data, language, items)
        if sets:
            base["set_source"] = {"url": catalogue.SOURCE + "/data/outfit-sets", "observed_at": table.get("observed_at")}
        else:
            base["sets_unavailable"] = table["status"] if table["status"] != "ok" else "source_schema_changed"

    membership = {p.id: name for name, variants in sets.items() for look in variants for p in look}
    entries = [{"id": p.id, "name": p.name, "set": membership.get(p.id)} for p in items.values()]
    starting, unclear = catalogue.resolve_pieces(wearing or [], entries, names)
    selected, unknown = catalogue.resolve_pieces(pieces or [], entries, names)
    owned, uncertain = catalogue.resolve_pieces(have or [], entries, names)
    if unclear or unknown or uncertain:
        return {**base, "status": "choose_pieces", "unclear_names": unclear + unknown + uncertain,
                "action": "Confirm the exact name or ID before counting or matching a piece."}
    wardrobe = _wardrobe(items, starting + owned, records or [], gifts)
    anchors = [items[ref] for ref in starting]
    words = _words(feel or "", styles or [], colors or [], materials or [])
    fits = {ref: _fit(piece, words, anchors) for ref, piece in items.items()}
    if feel:
        base["your_words"] = feel
    if requested := words & (STYLES | COLORS | MATERIALS | {"winter"}):
        base["read_as"] = sorted(requested)
    if set_name and pieces:
        return {**base, "status": "choose_look", "action": "Use set_name for the published set or pieces for a custom selection."}
    if set_name:
        if not sets:
            return {**base, "status": "sets_unavailable"}
        key = catalogue.name_key(set_name)
        choices = set_keys.get(key) or {label for text, labels in set_keys.items() if key in text for label in labels}
        if len(choices) != 1:
            return {**base, "status": "choose_set" if choices else "set_not_found", "candidates": sorted(choices or sets)}
        name = next(iter(choices))
        variants = [look for look in sets[name] if all(p in look for p in anchors)]
        if not variants:
            return {**base, "status": "different_set", "action": "Use pieces for a custom outfit around the starting pieces."}
        return {**base, "sets": [_quote(look, wardrobe, budget, currency, fits, name=name) for look in variants]}
    if pieces:
        look = [items[ref] for ref in dict.fromkeys(starting + selected)]
        if _conflict(look):
            return {**base, "status": "slot_conflict", "action": "Choose one piece per slot, or a one-piece instead of a top and bottoms."}
        return {**base, "outfit": _quote(look, wardrobe, budget, currency, fits)}
    if _conflict(anchors):
        return {**base, "status": "slot_conflict", "action": "Choose one piece per slot, or a one-piece instead of a top and bottoms."}
    if not (requested or anchors or any(_have(p, wardrobe) for p in items.values()) or (budget and not words)):
        return {**base, "status": "tell_me_more", "action": "Ask for a style, color, material or a piece to start from.",
                "catalogue_styles": sorted(STYLES)}
    suggested, outside = _set_choices(sets, anchors, words, fits, wardrobe, budget, currency)
    result = {**base, "sets": suggested}
    if outside and not suggested and (requested or anchors):
        result["set_to_check"] = outside[0]
    mix = _mix(items, anchors, wardrobe, budget, currency, fits, "winter" in words)
    if len(mix) > len(anchors):
        result["mix"] = _quote(mix, wardrobe, budget, currency, fits, suggestion=True)
        for row in result["mix"]["pieces"]:
            if "suggested_because" not in row:
                row["suggested_because"] = ["Already in your wardrobe" if row["have"] else "Fills a needed slot"]
    if not suggested and "mix" not in result:
        result["status"] = "no_match"
        result["action"] = "Try another style or color, a different budget, or name pieces you already have."
    return result
