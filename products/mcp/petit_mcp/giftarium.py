"""Published Giftarium redemption offers, by exact ID or as a shop shelf."""

from . import catalogue
from .reference_tables import ShopListing

REFERENCE_URL = "https://miracleparade.com/data/neighbor-services"
SHELF = "giftarium"


async def _table(language: str) -> tuple[dict, dict | None]:
    langs = "eng" if language == "eng" else f"{language},eng"
    source = await catalogue.fetch("/datasets/neighbor-services", langs=langs)
    data = source.get("data") if source["status"] == "ok" else None
    sections = data.get("sections") if isinstance(data, dict) else None
    return source, next((row for row in sections or [] if isinstance(row, dict) and row.get("id") == SHELF), None)


def _only(value) -> dict | None:
    return value[0] if isinstance(value, list) and len(value) == 1 and isinstance(value[0], dict) else None


async def listings(language: str) -> list[ShopListing] | None:
    """The Giftarium as one more shelf. None when its table could not be read, which is not an empty shop."""
    _, section = await _table(language)
    if section is None:
        return None
    title = catalogue.localized(section.get("title"), language) or "Giftarium"
    found = []
    for row in section.get("rows") or []:
        if not isinstance(row, dict) or not (item := _only(row.get("item"))) or not (price := _only(row.get("price"))):
            continue
        amount, currency = price.get("qty"), catalogue.localized(price.get("name"), "eng")
        name = catalogue.localized(item.get("name"), language)
        if type(amount) is not int or amount <= 0 or not currency or not name:
            continue
        found.append(ShopListing(
            section=SHELF, title=title, english_title="Omni-Gallery: Giftarium souvenirs", name=name,
            english_name=catalogue.localized(item.get("name"), "eng") or name,
            ref=item.get("ref") if isinstance(item.get("ref"), str) else None, price=amount, currency=currency,
            display_currency=catalogue.localized(price.get("name"), language) or currency,
            restocks=catalogue.localized(row.get("stand"), language), limit=None, level=None, temporary=False))
    return found or None


def is_redemption_clue(label: str | None, value: str | None) -> bool:
    """Only ask for the offer table when an acquisition field names Giftarium."""
    return label in {"How to get", "Obtained from"} and "giftarium" in (value or "").casefold()


async def offers(item_ids: set[str], language: str) -> dict[str, dict]:
    """Return one unambiguous voucher offer per exact ID, using a single public table read."""
    if not item_ids:
        return {}
    source, section = await _table(language)
    rows_by_id: dict[str, list[dict]] = {}
    for row in (section or {}).get("rows") or []:
        if not isinstance(row, dict) or not (item := _only(row.get("item"))):
            continue
        key = item.get("ref")
        if isinstance(key, str) and key in item_ids:
            rows_by_id.setdefault(key, []).append(row)

    result = {}
    for key, rows in rows_by_id.items():
        if len(rows) != 1:
            continue
        row = rows[0]
        if not (price := _only(row.get("price"))):
            continue
        amount = price.get("qty")
        if type(amount) is not int or amount <= 0 or catalogue.localized(price.get("name"), "eng") != "Omni-Voucher":
            continue
        result[key] = {"shop": "Giftarium", "unit_omni_vouchers": amount,
                       "stand": catalogue.localized(row.get("stand"), language),
                       "reference_url": REFERENCE_URL, "observed_at": source.get("observed_at")}
    return result
