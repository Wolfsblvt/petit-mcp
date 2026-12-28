"""Browse the public game data tables without sending player search terms upstream."""

from dataclasses import dataclass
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


@dataclass(frozen=True)
class ShopListing:
    """One published offer. A shelf can list the same item on different terms."""

    section: str
    title: str
    english_title: str
    name: str
    english_name: str
    ref: str | None
    price: int
    currency: str
    display_currency: str
    restocks: str | None
    limit: int | None
    level: int | None
    temporary: bool

    def offer(self) -> dict:
        """Keep the furniture planners' English currency keys for their budget calculations."""
        result = {"shop": self.title, "price": self.price, "currency": self.currency}
        if self.temporary:
            result["temporary"] = True
        if self.restocks:
            result["restocks"] = self.restocks
        if self.limit:
            result["limit_per_purchase"] = self.limit
        if self.level and self.level > 1:
            result["shop_level"] = self.level
        return result


def _label(value, language: str) -> str:
    name = catalogue.localized(value, language)
    return name.strip() if isinstance(name, str) else ""


def _positive(value) -> int | None:
    return value if type(value) is int and value > 0 else None


def shop_listings(table: dict, language: str) -> list[ShopListing]:
    """Read the whole shops table once. Box contents are chances, not sales."""
    listings = []
    for section in table.get("sections") or []:
        if not isinstance(section, dict) or not isinstance(section.get("rows"), list):
            continue
        key = section.get("id")
        if not isinstance(key, str) or not key or key == "box-contents":
            continue
        title = _label(section.get("title"), language) or key
        english_title = _label(section.get("title"), "eng") or title
        for row in section["rows"]:
            items = row.get("item") if isinstance(row, dict) else None
            if not isinstance(items, list) or len(items) != 1 or not isinstance(items[0], dict):
                continue
            item = items[0]
            ref = item.get("ref") if isinstance(item.get("ref"), str) else None
            name = _label(item.get("name"), language) or ref
            currency = _label(row.get("currency"), "eng")
            price = row.get("price")
            if not name or not currency or type(price) is not int or price < 0:
                continue
            terms = _label(row.get("restocks"), "eng").casefold()
            temporary = key == "glenn-offers" or terms.startswith(("temporary", "limited time"))
            listings.append(ShopListing(
                section=key, title=title, english_title=english_title, name=name,
                english_name=_label(item.get("name"), "eng") or name, ref=ref,
                price=price, currency=currency, display_currency=_label(row.get("currency"), language) or currency,
                restocks=_label(row.get("restocks"), language) or None,
                limit=_positive(row.get("limit")), level=_positive(row.get("level")), temporary=temporary,
            ))
    return listings


async def read_shops(language: str) -> tuple[dict, list[ShopListing]]:
    """Only the display language leaves this host."""
    result = await catalogue.fetch("/datasets/shops", langs="eng" if language == "eng" else f"{language},eng")
    if result["status"] != "ok":
        return result, []
    table = result.pop("data", None)
    if not isinstance(table, dict) or not isinstance(table.get("sections"), list):
        return source_changed(), []
    listings = shop_listings(table, language)
    if not listings:
        return source_changed(), []
    return {**result, "url": catalogue.SOURCE + "/data/shops"}, listings


def shop_offers(listings: list[ShopListing]) -> dict[str, list[dict]]:
    """Project the common listings onto furniture IDs."""
    offers: dict[str, list[dict]] = {}
    for listing in listings:
        if listing.ref and listing.ref.startswith("furniture."):
            offers.setdefault(listing.ref, []).append(listing.offer())
    return offers


def regular_price(offers: list[dict], currency: str | None = None) -> dict | None:
    """The cheapest standing price, optionally in one currency. A temporary half-price offer is shown, not counted."""
    standing = [o for o in offers if not o.get("temporary") and (currency is None or o["currency"] == currency)]
    if len({o["currency"] for o in standing}) != 1:
        return None
    return min(standing, key=lambda o: o["price"])


async def glenn_offers(item_ids: set[str], shops: tuple[dict, list[ShopListing]] | None = None) -> dict[str, dict]:
    """Join exact furniture IDs to published temporary offers, without inferring today's stock."""
    if not item_ids:
        return {}
    source, listings = shops if shops is not None else await read_shops("eng")
    offers = {}
    duplicates = set()
    for listing in listings:
        ref = listing.ref
        if listing.section != "glenn-offers" or ref not in item_ids or listing.currency != "Dough":
            continue
        if ref in offers:
            duplicates.add(ref)
        offers[ref] = {
            "shop": "Glenn's Goods", "unit_dough": listing.price,
            "limit_per_purchase": listing.limit, "minimum_shop_level": listing.level,
            "reference_url": source["url"], "observed_at": source.get("observed_at"),
            "availability": "temporary_offer_unconfirmed",
        }
    return {ref: offer for ref, offer in offers.items() if ref not in duplicates}


async def browse(table: str | None, query: str | None, section: str | None,
                 language: str, limit: int, offset: int, *, keep_names: bool = False) -> dict:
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
        datasets, titles = [], {}
        for entry in raw:
            if not isinstance(entry, dict) or not isinstance(entry.get("key"), str):
                return source_changed()
            key = entry["key"]
            titles[key] = catalogue.localized(entry.get("title"), language)
            if matches(entry, query):
                datasets.append({"table": key, "title": titles[key],
                                 "description": catalogue.localized(entry.get("intro"), language),
                                 "url": catalogue.SOURCE + "/data/" + key})
        answer = {**result, **page(datasets, limit, offset), "coverage": "Public reference tables. Choose a table key to search its rows."}
        if query and not datasets:
            answer.update(tables=titles, coverage="No table has these words in its title or description. Their rows were not searched. "
                                                  "Choose the likeliest table by its key and search again.")
        return answer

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
        if keep_names:
            sections[-1]["english"] = catalogue.localized(group.get("title"), "eng")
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
            record = {"section": section_id, "fields": values}
            if keep_names:
                # Voyage rules use English keys even when the chart is in another language.
                record["names"] = {key: value for key, value in row.items()
                                   if key in fields and isinstance(value, dict)}
                for key, column in fields.items():
                    if column["type"] == "items" and isinstance(row.get(key), list):
                        for item, raw_item in zip(values[key], (r for r in row[key] if isinstance(r, dict))):
                            item["english"] = catalogue.localized(raw_item.get("name"), "eng")
            records.append(record)
    shown = page(records, limit, offset)
    # The shop table alone has dozens of shelves. A section without a row here keeps its ID and title.
    used = {record["section"] for record in shown["entries"]}
    for part in sections:
        if part["id"] not in used:
            del part["columns"]
    return {**result, "table": table, "title": catalogue.localized(raw.get("title"), language),
            "description": catalogue.localized(raw.get("intro"), language), "url": catalogue.SOURCE + "/data/" + table,
            "sections": sections, **shown,
            "coverage": "Community reference rows with their published columns. Empty cells are unknown or unlisted. Search stays local. A listed task, item or event does not establish personal progress, availability or ownership. If a dated in-game screenshot disagrees with the table, explain the discrepancy and use the screenshot's visible requirement for that player's plan."}
