"""Answer shop, price and budget questions from public listings and local player evidence."""

from collections import Counter, defaultdict
from datetime import UTC, datetime
import re
from typing import Annotated

from pydantic import Field

from . import catalogue, decorating, giftarium, item_kinds, seed_shopping, wallet
from .ingredients import bag_counts_at
from .item_kinds import words
from .reference_tables import ShopListing, page, read_shops

Limit = Annotated[int, Field(ge=1, le=50)]
Offset = Annotated[int, Field(ge=0)]
COVERAGE = ("Listed possibilities only. Check today's shelf, unlocks and remaining purchases in game. "
            "Each price is for one item. A budget tests each offer separately. "
            "Temporary and introductory offers have their own conditions.")
GLENN_LEVELS = catalogue.SOURCE + "/guides/glenns-goods"
GUIDE = """What does a shop sell, how much is an item, or what can I buy with my funds?
Use shop for a shop, shelf or both in the player's words, e.g. Loomix Trendy Picks. A broad shop shows shelves first, each with its cheapest listing.
Pass a shelf ID as shop to open it. Use item for a name or catalogue ID, kind for clothes, furniture, seeds, hairstyles
or a furniture type such as Lighting or Seating. Currency Omni-Voucher opens the Giftarium, where vouchers are spent.
Is it worth upgrading Glenn's stall? Shop "Glenn's Goods" also lists what each higher shop level adds.
Use currency and budget for a stated amount. For saved funds use affordable=true, currency and the selected planet. Give the balance date. Results are cheapest first within each
currency. Check today's stock and keep temporary and introductory offers separate. Use offset=next_offset for more."""

NEIGHBOR_OUTFITS = {"neighbor outfits", "neighbour outfits", "neighbor clothing", "neighbour clothing"}
CLOTHES = {"clothes", "clothing", "apparel", "wearables"}
OUTFITS = {"outfit", "outfits"}
FURNITURE = {"furniture", "furnishings"}
SEEDS = {"seed", "seeds"}
BROAD_KINDS = NEIGHBOR_OUTFITS | CLOTHES | OUTFITS | FURNITURE | SEEDS


def _matches(query: str, *labels: str) -> bool:
    """Match whole words across a shop and shelf, including the player's plural forms."""
    said = words(query)
    if not said:
        return False
    for label in labels:
        available = words(label)
        if all(word in available or any(form in available for form in catalogue.singular_forms(word)) for word in said):
            return True
    return False


async def _of_kind(rows: list[ShopListing], kind: str, language: str) -> tuple[list[ShopListing], dict]:
    """Prefer the catalogue's own item type. The whole public table is read, never a player's words."""
    kind = item_kinds.lookup(kind, item_kinds.NAME_WORDS) or kind
    named = [row for row in rows if _kind(row, kind)]
    if catalogue.name_key(kind) in BROAD_KINDS:
        return named, {}
    exact, wider = (item_kinds.lookup(kind, table) for table in (item_kinds.CLOTHES_TYPE, item_kinds.PART_OF_CLOTHES))
    clothes = bool(exact or wider)
    if not clothes:
        exact, wider = (item_kinds.lookup(kind, table) for table in (item_kinds.SAME_TYPE, item_kinds.PART_OF_TYPE))
    table = await catalogue.fetch("/clothing" if clothes else "/furniture",
                                  langs="eng" if language == "eng" else f"{language},eng")
    if table["status"] != "ok" or not isinstance(table.get("data"), list):
        return named, {"kind_coverage": "Item types could not be read. This checked names and shelves only."}
    types = {row["id"]: item_kinds.clothes_labels(row) if clothes else item_kinds.furniture_labels(row, language)
             for row in table["data"]}

    def of_type(word: str) -> list[ShopListing]:
        return [row for row in rows if any(item_kinds.is_type(word, label) for label in types.get(row.ref, ()))]
    if typed := of_type(exact or kind):
        return typed, {}
    if named:
        return named, {}
    if wider and (typed := of_type(wider)):
        return typed, {"kind_coverage": f"No listed name says {kind}. These are all pieces of the type {wider}."}
    sold = [] if clothes else sorted({types[row.ref][0] for row in rows if types.get(row.ref)})
    return [], {"furniture_kinds": sold} if sold else {}


def _kind(row: ShopListing, kind: str) -> bool:
    """A shelf can mix kinds. Prefer the actual item category for broad requests."""
    key = catalogue.name_key(kind)
    category = (row.ref or "").partition(".")[0]
    if key in NEIGHBOR_OUTFITS:
        return row.section.startswith("wardrobe")
    if key in CLOTHES:
        return category == "clothing" or row.section.startswith("wardrobe")
    if key in OUTFITS:
        return row.section.startswith("wardrobe") or "outfits" in row.section
    if key in FURNITURE:
        return category == "furniture"
    if key in SEEDS:
        return "seeds" in row.section or "seed" in words(row.english_name)
    return _matches(kind, row.name, row.english_name, row.section, row.title.partition(":")[2],
                    row.english_title.partition(":")[2], category)


def currency_key(text: str) -> str:
    key = catalogue.name_key(text)
    return {"footprints": "footprint", "bazaar jellies": "bazaar jelly", "jelly": "bazaar jelly",
            "jellies": "bazaar jelly", "neighbor outfit tokens": "neighbor outfit token",
            "omni-vouchers": "omni-voucher", "omni voucher": "omni-voucher", "omni vouchers": "omni-voucher",
            "voucher": "omni-voucher", "vouchers": "omni-voucher"}.get(key, key)


def _cheapest(rows: list[ShopListing]) -> list[dict]:
    """The lowest price in each currency, leaving out free starter offers."""
    lowest = {}
    for row in sorted(rows, key=lambda row: (row.price, row.name)):
        if row.price:
            lowest.setdefault(row.display_currency, {"name": row.name, "price": row.price, "currency": row.display_currency})
    return list(lowest.values())


def _shelves(rows: list[ShopListing]) -> list[dict]:
    shelves = defaultdict(list)
    for row in rows:
        shelves[row.section].append(row)
    return [{"id": key, "shop": group[0].title, "listings": len(group),
             "currencies": sorted({row.display_currency for row in group}), "cheapest": _cheapest(group),
             **({"temporary": True} if all(row.temporary for row in group) else {})}
            for key, group in shelves.items()]


def _shop_levels(rows: list[ShopListing]) -> dict:
    """What a better Glenn's Goods adds, counted from the level each offer needs."""
    glenn = [row for row in rows if row.section.startswith("glenn-") and row.level]
    opens_at = {}
    for row in glenn:
        opens_at[row.section] = min(row.level, opens_at.get(row.section, row.level))
    added = []
    for level in sorted({row.level for row in glenn if row.level > 1}):
        shelves = Counter(row.title for row in glenn if row.level == level)
        fresh = sorted({row.title for row in glenn if opens_at[row.section] == level})
        added.append({"level": level, "more_items": sum(shelves.values()), "by_shelf": dict(shelves.most_common()),
                      **({"new_shelves": fresh} if fresh else {})})
    if not added:
        return {}
    return {"shop_levels": {"adds": added, "url": GLENN_LEVELS, "coverage":
            "Counted from the level each listed item needs. Several shelves also show more items a day at a higher level. "
            "No table gives the cost of a level or how to reach it. Ask what the upgrade screen in game says."}}


async def _balance(rows: list[ShopListing], budget: int | None, records: list[dict], language: str) -> dict:
    """Resolve the selected currency against public IDs before consulting a dated count."""
    names = {row.currency: row.display_currency for row in rows}
    if len(names) != 1:
        return {"status": "choose_currency", "currencies": sorted(names.values())}
    english, currency = next(iter(names.items()))
    if budget is not None:
        return {"status": "known", "amount": budget, "currency": currency, "source": "supplied for this trip"}
    unknown = {"status": "balance_unknown", "currency": currency}
    if not any(row["item_id"].startswith("currency.") for row in records):
        return unknown
    current, future = bag_counts_at(records, datetime.now(UTC))
    funds = await wallet.balances(current + future, language)
    matches = [row for row in funds["balances"] if row["name"] and
               currency_key(row["name"]) in {currency_key(english), currency_key(currency)}]
    if len(matches) != 1 or any(currency_key(row["name"]) == currency_key(currency)
                                for row in funds["uncounted_currencies"] if row["name"]):
        return {**unknown, "currency_reference": funds["reference"]}
    count = matches[0]
    if any(row["item_id"] == count["item_id"] for row in future):
        return {**unknown, "future_counts": [count]}
    return {"status": "known", "amount": count["quantity"], "currency": currency, "currency_id": count["item_id"],
            "observed_at": count["observed_at"], "source": count.get("source", "player-recorded balance")}


def _entry(row: ShopListing, home: dict) -> dict:
    result = {**row.offer(), "currency": row.display_currency, "name": row.name, "shelf": row.section}
    if row.ref:
        result["item_id"] = row.ref
    if row.section == giftarium.SHELF:
        result["reference_url"] = giftarium.REFERENCE_URL
    if row.level:
        result["shop_level"] = row.level
    if home and row.section.startswith("glenn-"):
        shelf = "seeds" if "seeds" in row.section else "goods"
        labels = {row.english_name.casefold(), row.name.casefold()}
        sighting = seed_shopping.sightings(home, shelf, labels)
        if sighting.get("matching_rows"):
            result["home_sighting"] = {"source": home["source"], "shelf": shelf, **sighting}
            if home.get("label"):
                result["home_sighting"]["label"] = home["label"]
    return result


BROWSE = "Check the name or browse the published shelves."


async def _unlisted(item: str, language: str) -> dict:
    """Tell an item no published shop lists from a name the catalogue does not know. The name is compared here."""
    # Each index has one language, and a player may well say the English name.
    for spoken in dict.fromkeys((language, "eng")):
        names = await catalogue.match_names([item], spoken, close=3, selected_ids={item.strip()})
        if names["status"] != "ok":
            return {"action": BROWSE}
        exact = [*names["selected"].values(), *names["matched"].values()]
        found = [*exact, *(row for entry in names["unresolved"] for row in entry["candidates"])]
        if found:
            break
    known = [{field: row[field] for field in ("name", "id", "kind", "slug") if field in row} for row in found[:3]]
    if exact:
        return {"in_catalogue": known, "action": "The item exists, but no published shop lists it. Say both, and look for where it comes from "
                                                 "in get_catalogue_entry and search_game_guides. If neither says, it is unknown."}
    if house := await decorating.houses_asked_about(item, language):
        return {**house, "action": "A house is no shop item. The player orders it from Housing Services, so answer with its cost and Home Rating."}
    if known:
        return {"in_catalogue": known, "action": "No item has exactly this name. Ask whether the player means one of these."}
    return {"in_catalogue": [], "action": "No published item has this name. Say that first, and ask which item the player means or what the "
                                          "game calls it. Do not suggest shops, events or drops for it."}


SPENDING = re.compile(r"\b(?:spend|spent|spending|buy|buys|buying|worth|shop|shops|price|prices|cost|costs|redeem|exchange|trade)\b"
                      r"|\bwhat (?:to )?do with\b|\buses? (?:for|of)\b", re.I)
# What a player calls each currency, by the name the shops print.
SAID_AS = {"Omni-Voucher": r"omni[- ]?vouchers?|vouchers?|giftarium", "Footprint": r"footprints?",
           "Bazaar Jelly": r"bazaar jell(?:y|ies)", "Neighbor Outfit Token": r"(?:neighbor )?outfit tokens?"}


async def spending_asked_about(query: str, language: str) -> dict:
    """The guides name where a currency is spent but not what it buys, so that question also gets the shelf."""
    said = [name for name, words in SAID_AS.items() if re.search(rf"\b(?:{words})\b", query, re.I)]
    if len(said) != 1 or not (SPENDING.search(query) or "giftarium" in query.casefold()):
        return {}
    answer = await browse(shop=None, item=None, kind=None, currency=said[0], budget=None, affordable=False,
                          records=[], home={}, language=language, limit=20, offset=0)
    kept = {key: answer[key] for key in ("status", "url", "coverage", "total_matches", "entries", "conditional_offers",
                                         "shelves", "unread_shelf") if key in answer}
    return {"what_it_buys": {"currency": said[0], **kept,
                             "action": f"browse_shops with currency={said[0]} and budget keeps what fits an amount."}}


async def browse(*, shop: str | None, item: str | None, kind: str | None, currency: str | None,
                 budget: int | None, affordable: bool, records: list[dict], home: dict,
                 language: str, limit: int, offset: int) -> dict:
    """Filter the whole table locally and paginate after checking the player's funds."""
    source, rows = await read_shops(language)
    if source["status"] != "ok":
        return source
    answer = {**source, "coverage": COVERAGE}
    vouchers = await giftarium.listings(language)
    if vouchers is None:
        answer["unread_shelf"] = "The Giftarium and its Omni-Voucher prices could not be read. They are missing here, not empty."
    rows = [*rows, *(vouchers or [])]
    if shop:
        exact = [row for row in rows if catalogue.name_key(shop) == row.section]
        rows = exact or [row for row in rows if _matches(shop, row.title, row.english_title, row.section)]
    if item:
        query = catalogue.name_key(item)
        exact = [row for row in rows if query in {catalogue.name_key(row.ref), catalogue.name_key(row.name),
                                                  catalogue.name_key(row.english_name)}]
        named = exact or [row for row in rows if _matches(item, row.name, row.english_name)]
        if not named and not kind:
            # "Carpet" names no item, but it is a type of furniture.
            named, about_kind = await _of_kind(rows, item, language)
            if named:
                answer |= {"item_matched": f"No item is called {item}. These are items of that type.", **about_kind}
        rows = named
    if kind:
        rows, about_kind = await _of_kind(rows, kind, language)
        answer |= about_kind
    if currency:
        key = currency_key(currency)
        rows = [row for row in rows if key in {currency_key(row.currency), currency_key(row.display_currency)}]
    if not rows:
        unlisted = {"action": BROWSE}
        # An item filtered out by type or currency is on a shelf, so its name is fine.
        if item and not named:
            unlisted = {"action": "This shop does not list it. Search again without shop."} if shop else await _unlisted(item, language)
        return {**answer, "status": "no_listed_match", **unlisted}
    if affordable or budget is not None:
        funds = await _balance(rows, budget, records, language)
        answer["budget"] = funds
        if funds["status"] != "known":
            return {**answer, "status": funds["status"]}
        rows = [row for row in rows if row.price <= funds["amount"]]
        if not rows:
            return {**answer, "status": "nothing_within_budget", "total_matches": 0, "entries": []}
    elif not item and not kind:
        shelves = _shelves(rows)
        if len(shelves) > 1:
            return {**answer, "status": "shelves", "shelves": shelves, **(_shop_levels(rows) if shop else {}), "action": "Pass a shelf ID as shop to see its prices."}

    # Keep conditional offers out of the regular ranking, including the first free Star Anchors.
    rows.sort(key=lambda row: (row.temporary or row.price == 0, row.currency, row.price, row.name, row.section))
    result = page(rows, limit, offset)
    visible = result.pop("entries")
    # Rows sort by currency, so the first page alone can hide everything sold for another one.
    regular = [row for row in rows if not row.temporary and row.price > 0]
    if offset == 0 and len(cheapest := _cheapest(regular)) > 1:
        counts = Counter(row.display_currency for row in regular)
        result["other_prices"] = {"cheapest_by_currency": [{**row, "listings": counts[row["currency"]]} for row in cheapest],
                                  "action": "Pass one of these as currency to see what it buys, cheapest first."}
    result["entries"] = [_entry(row, home) for row in visible if not row.temporary and row.price > 0]
    if conditional := [_entry(row, home) for row in visible if row.temporary or row.price == 0]:
        result["conditional_offers"] = conditional
    shown = result["entries"] + result.get("conditional_offers", [])
    if home.get("market_scope") and any("home_sighting" in entry for entry in shown):
        result["market_scope"] = home["market_scope"]
    return {**answer, **result}
