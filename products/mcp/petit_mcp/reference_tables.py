"""Browse the public game data tables without sending player search terms upstream."""

import json

from . import catalogue, farming


def matches(value, query: str | None) -> bool:
    if not query:
        return True
    text = catalogue.name_key(json.dumps(value, ensure_ascii=False))
    return all(word in text for word in catalogue.name_key(query).split())


def page(rows: list[dict], limit: int, offset: int) -> dict:
    end = offset + limit
    return {"total_matches": len(rows), "entries": rows[offset:end],
            "next_offset": end if end < len(rows) else None}


def source_changed() -> dict:
    return {"status": "source_schema_changed", "source": catalogue.SOURCE}


async def next_bond_requirement(neighbor_id: str, bond_level: int, language: str) -> dict:
    """Find the published requirement for the very next level of one Neighbor."""
    guide = await browse("bond-levels", neighbor_id, "bond-memos", language, 100, 0)
    if guide["status"] != "ok":
        return {**guide, "reported_bond_level": bond_level}
    target = bond_level + 1
    names = []
    for row in guide["entries"]:
        fields = row["fields"]
        if type(fields.get("level")) is not int or fields["level"] != target:
            continue
        neighbors = fields.get("neighbor") or []
        if any(neighbor.get("ref") == neighbor_id for neighbor in neighbors):
            requirement = fields.get("memo")
            if isinstance(requirement, str) and requirement.strip():
                names.append(requirement.strip())
    return {"status": "listed" if names else "no_listed_requirement", "reported_bond_level": bond_level,
            "target_bond_level": target, "requirements": list(dict.fromkeys(names)),
            "source": guide["source"], "observed_at": guide.get("observed_at"), "reference_url": guide["url"],
            "coverage": "Based on the Bond level you supplied. Check the in-game Memo for its current stage. "
                        "A missing row leaves the requirement unknown."}


def is_glenn_furniture_source(label: str | None, value: str | None) -> bool:
    """Recognize the catalogue's acquisition fields that route furniture to Glenn's Goods."""
    return label in {"How to get", "Obtained from"} and (
        value == "Glenn's Goods" or (value or "").startswith("Glenn's Goods: "))


def shop_offers(table: dict, language: str) -> dict[str, list[dict]]:
    """Every listed shop price for each furniture piece, with the currency the table states."""
    offers: dict[str, list[dict]] = {}
    for section in table.get("sections") or []:
        if not isinstance(section, dict):
            continue
        temporary = section.get("id") == "glenn-offers"
        shop = catalogue.localized(section.get("title"), language)
        for row in section.get("rows") or []:
            items = row.get("item") if isinstance(row, dict) else None
            if not isinstance(items, list) or len(items) != 1 or not isinstance(items[0], dict):
                continue
            ref, price = items[0].get("ref"), row.get("price")
            currency = catalogue.localized(row.get("currency"), "eng")
            if not isinstance(ref, str) or not ref.startswith("furniture.") or type(price) is not int or price <= 0 \
                    or not currency:
                continue
            offer = {"shop": shop, "price": price, "currency": currency}
            if temporary:
                offer["temporary"] = True
            if restocks := catalogue.localized(row.get("restocks"), language):
                offer["restocks"] = restocks
            if type(level := row.get("level")) is int and level > 1:
                offer["shop_level"] = level
            offers.setdefault(ref, []).append(offer)
    return offers


def regular_price(offers: list[dict], currency: str | None = None) -> dict | None:
    """The cheapest standing price, optionally in one currency. A temporary half-price offer is shown, not counted."""
    standing = [o for o in offers if not o.get("temporary") and (currency is None or o["currency"] == currency)]
    return min(standing, key=lambda o: o["price"]) if standing else None


async def glenn_offers(item_ids: set[str]) -> dict[str, dict]:
    """Join exact furniture IDs to published temporary offers, without inferring today's stock."""
    if not item_ids:
        return {}
    source = await browse("shops", None, "glenn-offers", "eng", 100, 0)
    if source["status"] != "ok":
        return {}
    offers = {}
    duplicates = set()
    for row in source["entries"]:
        fields = row["fields"]
        items = fields.get("item") or []
        if len(items) != 1:
            continue
        ref = items[0].get("ref")
        if not isinstance(ref, str) or ref not in item_ids:
            continue
        price, limit, level = fields.get("price"), fields.get("limit"), fields.get("level")
        if fields.get("currency") != "Dough" or type(price) is not int or price <= 0:
            continue
        if ref in offers:
            duplicates.add(ref)
        offers[ref] = {
            "shop": "Glenn's Goods", "unit_dough": price,
            "limit_per_purchase": limit if type(limit) is int and limit > 0 else None,
            "minimum_shop_level": level if type(level) is int and level > 0 else None,
            "reference_url": source["url"], "observed_at": source.get("observed_at"),
            "availability": "temporary_offer_unconfirmed",
        }
    return {ref: offer for ref, offer in offers.items() if ref not in duplicates}


async def browse(table: str | None, query: str | None, section: str | None,
                 language: str, limit: int, offset: int) -> dict:
    """List available datasets or search one dataset and preserve its column semantics."""
    if table is None:
        if section is not None:
            raise ValueError("Choose a table before selecting a section.")
        result = await catalogue.fetch("/datasets")
        if result["status"] != "ok":
            return result
        raw = result.pop("data")
        if not isinstance(raw, list):
            return source_changed()
        datasets = []
        for entry in raw:
            if not isinstance(entry, dict) or not isinstance(entry.get("key"), str):
                return source_changed()
            if matches(entry, query):
                key = entry["key"]
                datasets.append({"table": key, "title": catalogue.localized(entry.get("title"), language),
                                 "description": catalogue.localized(entry.get("intro"), language),
                                 "url": catalogue.SOURCE + "/data/" + key})
        return {**result, **page(datasets, limit, offset), "coverage": "Public reference tables. Choose a table key to search its rows."}

    if not catalogue.SEGMENT.fullmatch(table):
        raise ValueError("Choose a table key returned by the public table index.")
    result = await catalogue.fetch("/datasets/" + table, langs="eng" if language == "eng" else f"{language},eng")
    if result["status"] != "ok":
        return result
    raw = result.pop("data")
    if not isinstance(raw, dict) or not isinstance(raw.get("sections"), list):
        return source_changed()
    sections, records = [], []
    for group in raw["sections"]:
        if not isinstance(group, dict) or not isinstance(group.get("id"), str) or not isinstance(group.get("rows"), list):
            return source_changed()
        section_id = group["id"]
        columns = group.get("columns")
        if not isinstance(columns, list) or any(not isinstance(c, dict) or not isinstance(c.get("key"), str) for c in columns):
            return source_changed()
        # Keep useful reference facts, quantities, dates and item IDs rather than character dialogue.
        fields = {c["key"]: {"label": catalogue.localized(c.get("label"), language), "type": c.get("type")}
                  for c in columns if c["key"] != "quip"}
        sections.append({"id": section_id, "title": catalogue.localized(group.get("title"), language), "columns": fields})
        if section is not None and section_id != section:
            continue
        for row in group["rows"]:
            if not isinstance(row, dict):
                return source_changed()
            if not matches({k: v for k, v in row.items() if k != "quip"}, query):
                continue
            values = {}
            for key, column in fields.items():
                value = row.get(key)
                if column["type"] == "items":
                    values[key] = farming.named(value, language)
                elif isinstance(value, dict):
                    values[key] = catalogue.localized(value, language)
                else:
                    values[key] = value
            for key in ("start", "end", "href", "id", "untilClaimed"):
                if key in row and isinstance(row[key], (str, int, bool)):
                    values[key] = row[key]
            records.append({"section": section_id, "fields": values})
    return {**result, "table": table, "title": catalogue.localized(raw.get("title"), language),
            "description": catalogue.localized(raw.get("intro"), language), "url": catalogue.SOURCE + "/data/" + table,
            "sections": sections, **page(records, limit, offset),
            "coverage": "Community reference rows with their published columns. Empty cells are unknown or unlisted. Search stays local. A listed task, item or event does not establish personal progress, availability or ownership. If a dated in-game screenshot disagrees with the table, explain the discrepancy and use the screenshot's visible requirement for that player's plan."}
