"""Published Giftarium redemption offers for exact furniture IDs."""

from . import catalogue

REFERENCE_URL = "https://miracleparade.com/data/neighbor-services"


def is_redemption_clue(label: str | None, value: str | None) -> bool:
    """Only ask for the offer table when an acquisition field names Giftarium."""
    return label in {"How to get", "Obtained from"} and "giftarium" in (value or "").casefold()


async def offers(item_ids: set[str], language: str) -> dict[str, dict]:
    """Return one unambiguous voucher offer per exact ID, using a single public table read."""
    if not item_ids:
        return {}
    langs = "eng" if language == "eng" else f"{language},eng"
    source = await catalogue.fetch("/datasets/neighbor-services", langs=langs)
    if source["status"] != "ok" or not isinstance(data := source.get("data"), dict):
        return {}
    rows_by_id: dict[str, list[dict]] = {}
    for section in data.get("sections") or []:
        if not isinstance(section, dict) or section.get("id") != "giftarium":
            continue
        for row in section.get("rows") or []:
            if not isinstance(row, dict):
                continue
            items = row.get("item")
            if not isinstance(items, list) or len(items) != 1 or not isinstance(items[0], dict):
                continue
            key = items[0].get("ref")
            if isinstance(key, str) and key in item_ids:
                rows_by_id.setdefault(key, []).append(row)

    result = {}
    for key, rows in rows_by_id.items():
        if len(rows) != 1:
            continue
        row = rows[0]
        prices = row.get("price")
        if not isinstance(prices, list) or len(prices) != 1 or not isinstance(prices[0], dict):
            continue
        price = prices[0]
        amount = price.get("qty")
        if type(amount) is not int or amount <= 0 or catalogue.localized(price.get("name"), "eng") != "Omni-Voucher":
            continue
        result[key] = {"shop": "Giftarium", "unit_omni_vouchers": amount,
                       "stand": catalogue.localized(row.get("stand"), language),
                       "reference_url": REFERENCE_URL, "observed_at": source.get("observed_at")}
    return result
