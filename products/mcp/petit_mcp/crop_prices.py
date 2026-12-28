"""Compare dated home shop bids with published Greenmarket ranges for the same harvest grade."""

from datetime import UTC, datetime
from typing import Annotated

from pydantic import Field

from . import catalogue
from .market import unit_bid, unix_seconds

# An empty reading is not the end of "is this a good price?".
JUDGE_WITHOUT_READING = {"judge_a_price": "assess_home_crop_bids with the crop's name gives its normal price and usual Greenmarket range "
                                          "without any saved reading. Use it before saying a price can't be judged."}
AskedCrop = Annotated[str, Field(min_length=1, max_length=100)]


def grade_index(data: dict | None, language: str) -> dict[str, list[dict]] | None:
    """Index the public harvest variants by their numeric Starmigo item ID."""
    sections = data.get("sections") if isinstance(data, dict) else None
    if not isinstance(sections, list):
        return None
    grades = {}
    for section in sections:
        if not isinstance(section, dict) or not isinstance(section.get("rows"), list):
            continue
        for row in section["rows"]:
            if not isinstance(row, dict) or not isinstance(row.get("item"), list):
                continue
            for item in row["item"]:
                identity = item.get("ref") if isinstance(item, dict) else None
                match = catalogue.PUBLIC_ITEM.fullmatch(identity) if isinstance(identity, str) else None
                if not match or match[1] not in {"crop", "forage"}:
                    continue
                grade = {"catalogue_id": identity, "name": catalogue.localized(item.get("name"), language),
                         "grade": catalogue.localized(row.get("grade"), language),
                         "base": row.get("sell"), "low": row.get("market_low"), "high": row.get("market_high")}
                grades.setdefault(identity.split(".")[1], []).append(grade)
    return grades or None


def named_grades(crop: str, data: dict | None) -> dict[str, tuple[dict, dict]]:
    """Every harvest grade with this name in any game language, or this catalogue ID, as its table row and item."""
    sections = data.get("sections") if isinstance(data, dict) else None
    word = crop.strip()
    # German crops mostly take an n: Tomaten, Kartoffeln. Only a listed crop's whole name can match.
    german = [word[:-1]] if len(word) > 3 and word.endswith("n") else []
    said = {catalogue.name_key(form) for form in (word, word.replace("-", " "), *catalogue.singular_forms(word), *german)}
    found = {}
    for section in sections if isinstance(sections, list) else []:
        for row in section.get("rows") or [] if isinstance(section, dict) else []:
            for item in row.get("item") or [] if isinstance(row, dict) else []:
                names, identity = item.get("name"), item.get("ref")
                if not isinstance(names, dict) or not isinstance(identity, str):
                    continue
                known = {catalogue.name_key(name) for name in names.values() if isinstance(name, str)}
                if said & known or word in (identity, identity.partition(".")[2]):
                    found[identity] = row, item
    return found


def market_rows(*readings: dict) -> list[dict]:
    """Every crop row the given shop and board readings show."""
    return [row for view in readings for shelf in ("crops", "entries") for row in (view.get("facts") or {}).get(shelf) or []]


async def market_name(crop: str, rows: list[dict] | None = None) -> str:
    """A crop named in any game language, by the English name Starmigo readings carry.

    Give the rows it is compared with. A crop they already show under this name or ID stays as said, without a lookup.
    So does an unknown or ambiguous name. The whole public table is read, so the player's words stay here."""
    said = crop.strip()
    if said.isdecimal() or rows is not None and (not rows or any(
            isinstance(row.get("name"), str) and row["name"].casefold() == said.casefold() for row in rows)):
        return crop
    lookup = await catalogue.fetch("/datasets/crop-grades")
    grades = named_grades(said, lookup.get("data")) if lookup["status"] == "ok" else {}
    if len(grades) != 1:
        return crop
    (_, item), = grades.values()
    return catalogue.localized(item["name"], "eng") or crop


async def market_harvest(harvest: list, rows: list[dict]) -> list:
    """The same stacks, named the way these readings name them."""
    return [stack.model_copy(update={"crop": await market_name(stack.crop, rows)}) for stack in harvest]


async def published(crop: str, language: str = "eng") -> dict:
    """The listed price of one named grade, so a bid the player mentions can be judged without any reading.

    The whole table is read in every language and matched here. A plain crop name means the regular grade.
    A table that was read and lists no such crop says so. An empty answer means the price stays unknown."""
    lookup = await catalogue.fetch("/datasets/crop-grades")
    data = lookup.get("data") if lookup["status"] == "ok" else None
    sections = data.get("sections") if isinstance(data, dict) else None
    found = {}
    for identity, (row, item) in named_grades(crop, data).items():
        if type(row.get("sell")) is not int:
            continue
        found[identity] = {"crop": catalogue.localized(item["name"], language),
                           "grade": catalogue.localized(row.get("grade"), language), "normal_price": row["sell"]}
        low, high = row.get("market_low"), row.get("market_high")
        if type(low) is int and type(high) is int and 0 <= low <= high:
            found[identity]["greenmarket_range"] = [low, high]
    if sections and not found:
        return {"published_price": {"crop": crop, "status": "not_a_listed_crop", "reference": catalogue.SOURCE + "/data/crop-grades",
                                    "meaning": "The community's crop table lists no crop with this name in any game language. "
                                               "Tell the player, and ask what the game calls it."}}
    if len(found) != 1:
        return {}
    price, = found.values()
    return {"published_price": {**price, "currency": "Dough", "reference": catalogue.SOURCE + "/data/crop-grades",
                                "meaning": "Community reference for this grade, not a live bid. Other grades have their own prices."}}


def assess(row: dict, grades: dict[str, list[dict]] | None, conflicting: set[str]) -> dict:
    """Keep unknown reference values and contradictory readings out of the arithmetic."""
    item_id = str(row["id"]) if row.get("id") is not None else None
    bid = row.get("unit_price")
    result = {"item_id": item_id, "display_name": row.get("name"), "observed_unit_bid": bid}
    if item_id in conflicting:
        return {**result, "status": "conflicting_observed_bids"}
    if type(bid) is not int or bid < 0:
        return {**result, "status": "bid_unknown"}
    if grades is None:
        return {**result, "status": "reference_unavailable"}
    matches = grades.get(item_id, [])
    if len(matches) != 1:
        return {**result, "status": "ambiguous_reference" if matches else "unmatched_item_id"}
    reference, = matches
    result["reference"] = reference
    base, low, high = (reference[k] for k in ("base", "low", "high"))
    if type(base) is int and base >= 0:
        result["difference_from_base"] = bid - base
    if type(low) is not int or type(high) is not int or not 0 <= low <= high:
        return {**result, "status": "range_unavailable"}
    if bid < low or bid > high:
        return {**result, "status": "outside_published_range"}
    return {**result, "status": "within_published_range", "above_minimum": bid - low,
            "below_maximum": high - bid}


async def home_bids(shop: dict, language: str) -> dict:
    """Fetch only the public table and compare it with the shop inside this workspace."""
    facts = shop.get("facts")
    if not isinstance(facts, dict):
        return shop
    rows = facts.get("crops")
    cutoff = unix_seconds(facts.get("crop_refresh_end_unix"))
    stamp = datetime.fromisoformat(shop["observed_at"])
    now = datetime.now(UTC)
    period = "unknown"
    if cutoff is not None and stamp.tzinfo is not None and stamp <= now:
        period = "expired" if cutoff <= now.timestamp() else "open"
    result = {"source": shop.get("source"), "observed_at": shop["observed_at"], "period_ends_unix": cutoff,
              "price_period": period, "currency": "Dough", "bids": [],
              "coverage": "Dated home buying prices compared with a community reference for the same item ID. "
                          "A listed maximum is not a promised future bid."}
    if not isinstance(rows, list):
        return {**result, "status": "crop_section_unavailable"}
    if not rows:
        return {**result, "status": "no_listed_crops"}
    lookup = await catalogue.fetch("/datasets/crop-grades", langs=language)
    data = lookup.pop("data", None)
    grades = grade_index(data, language) if lookup["status"] == "ok" else None
    result["catalogue"] = lookup
    prices = {}
    for row in rows:
        if row.get("id") is not None:
            prices.setdefault(str(row["id"]), set()).add(unit_bid(row))
    conflicts = {key for key, values in prices.items() if len(values) > 1}
    result["bids"] = [assess(row, grades, conflicts) for row in rows]
    if grades is None:
        return {**result, "status": lookup["status"] if lookup["status"] != "ok" else "source_schema_changed"}
    return {**result, "status": "assessed"}


async def judge(shop: dict | None, language: str, crop: str | None) -> dict:
    """Saved home bids against published prices, and the price of a crop the player asks about with or without a reading."""
    bids = await home_bids(shop, language) if shop is not None else {"status": "no_shared_shop"}
    if not crop:
        return bids
    return {**bids, **(await published(crop, language)
                       or {"published_price": {"crop": crop, "status": "price_not_found",
                                               "action": "Check the crop's full name and grade. The reference may also be unavailable right now."}})}
