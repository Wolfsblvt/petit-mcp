"""Answer shop, price and budget questions from public listings and local player evidence."""

from collections import Counter, defaultdict
from datetime import UTC, datetime
import re
from typing import Annotated

from pydantic import Field

from . import catalogue, seed_shopping, wallet
from .ingredients import bag_counts_at
from .reference_tables import ShopListing, page, read_shops

Limit = Annotated[int, Field(ge=1, le=50)]
Offset = Annotated[int, Field(ge=0)]
COVERAGE = ("Listed possibilities only. Check today's shelf, unlocks and remaining purchases in game. "
            "Each price is for one item. A budget tests each offer separately. "
            "Temporary and introductory offers have their own conditions.")
GUIDE = """What does a shop sell, how much is an item, or what can I buy with my funds?
Use shop for a shop, shelf or both in the player's words, e.g. Loomix Trendy Picks. A broad shop shows shelves first, each with its cheapest listing.
Pass a shelf ID as shop to open it. Use item for a name or catalogue ID, kind for clothes, furniture, seeds, hairstyles
or a more specific type. Use currency and budget for a stated amount. For saved funds use affordable=true, currency
and the selected planet. Give the balance date. Results are cheapest first within each currency. Check today's stock
and keep temporary and introductory offers separate. Use offset=next_offset for more."""


def _words(text: str) -> set[str]:
    return set(re.findall(r"\w+", catalogue.name_key(text).replace("'s", "").replace("'", "")))


def _matches(query: str, *labels: str) -> bool:
    """Match whole words across a shop and shelf, including the player's plural forms."""
    words = _words(query)
    if not words:
        return False
    for label in labels:
        available = _words(label)
        if all(word in available or any(form in available for form in catalogue.singular_forms(word)) for word in words):
            return True
    return False


def _kind(row: ShopListing, kind: str) -> bool:
    """A shelf can mix kinds. Prefer the actual item category for broad requests."""
    key = catalogue.name_key(kind)
    category = (row.ref or "").partition(".")[0]
    if key in {"neighbor outfits", "neighbour outfits", "neighbor clothing", "neighbour clothing"}:
        return row.section.startswith("wardrobe")
    if key in {"clothes", "clothing", "apparel", "wearables"}:
        return category == "clothing" or row.section.startswith("wardrobe")
    if key in {"outfit", "outfits"}:
        return row.section.startswith("wardrobe") or "outfits" in row.section
    if key in {"furniture", "furnishings"}:
        return category == "furniture"
    if key in {"seed", "seeds"}:
        return "seeds" in row.section or "seed" in _words(row.english_name)
    return _matches(kind, row.name, row.english_name, row.section, row.title.partition(":")[2],
                    row.english_title.partition(":")[2], category)


def currency_key(text: str) -> str:
    key = catalogue.name_key(text)
    return {"footprints": "footprint", "bazaar jellies": "bazaar jelly", "jelly": "bazaar jelly",
            "jellies": "bazaar jelly", "neighbor outfit tokens": "neighbor outfit token"}.get(key, key)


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


async def browse(*, shop: str | None, item: str | None, kind: str | None, currency: str | None,
                 budget: int | None, affordable: bool, records: list[dict], home: dict,
                 language: str, limit: int, offset: int) -> dict:
    """Filter the whole table locally and paginate after checking the player's funds."""
    source, rows = await read_shops(language)
    if source["status"] != "ok":
        return source
    answer = {**source, "coverage": COVERAGE}
    if shop:
        exact = [row for row in rows if catalogue.name_key(shop) == row.section]
        rows = exact or [row for row in rows if _matches(shop, row.title, row.english_title, row.section)]
    if item:
        query = catalogue.name_key(item)
        exact = [row for row in rows if query in {catalogue.name_key(row.ref), catalogue.name_key(row.name),
                                                  catalogue.name_key(row.english_name)}]
        rows = exact or [row for row in rows if _matches(item, row.name, row.english_name)]
    if kind:
        rows = [row for row in rows if _kind(row, kind)]
    if currency:
        key = currency_key(currency)
        rows = [row for row in rows if key in {currency_key(row.currency), currency_key(row.display_currency)}]
    if not rows:
        return {**answer, "status": "no_listed_match", "action": "Check the name or browse the published shelves."}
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
            return {**answer, "status": "shelves", "shelves": shelves, "action": "Pass a shelf ID as shop to see its prices."}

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
