"""Dated home Greenmarket bids for the player who owns this private state directory."""

from datetime import UTC, datetime
import json

from .market import unix_seconds


def reading(shop: dict | None) -> dict | None:
    """Keep the crop display. A missing section supplies no evidence of an empty shop."""
    if not isinstance(shop, dict) or shop.get("source") != "Starmigo" or shop.get("kind") != "shop":
        return None
    facts = shop["facts"]
    if not isinstance(facts, dict):
        raise ValueError("Invalid shop facts.")
    crops = facts.get("crops")
    if not isinstance(crops, list):
        return None
    at = datetime.fromisoformat(shop["observed_at"])
    if at.utcoffset() is None:
        raise ValueError("A shop reading needs a timezone.")
    rows = []
    for crop in crops:
        if not isinstance(crop, dict):
            raise ValueError("Invalid crop row in a shop observation.")
        item_id, name, bid = crop.get("id"), crop.get("name"), crop.get("unit_price")
        identified = type(item_id) in (int, str) and str(item_id).strip()
        rows.append({"id": str(item_id) if identified else None, "name": name if isinstance(name, str) else None,
                     "unit_price": bid if type(bid) is int else None})
    return {"source": "Starmigo", "kind": "shop", "observed_at": at.astimezone(UTC).isoformat(timespec="microseconds"),
            "facts": {"crops": rows, "crop_refresh_end_unix": unix_seconds(facts.get("crop_refresh_end_unix"))}}


def remember(db, shop: dict | None, *, require_crops: bool = False) -> int:
    entry = reading(shop)
    if entry is None:
        if require_crops:
            raise ValueError("Invalid historical shop reading.")
        return 0
    stamp = entry["observed_at"]
    content = json.dumps(entry)
    inserted = db.execute("INSERT OR IGNORE INTO home_price_history VALUES (?,?)", (stamp, content)).rowcount
    if not inserted and db.execute("SELECT payload FROM home_price_history WHERE at=?", (stamp,)).fetchone()[0] != content:
        raise ValueError("Conflicting home crop readings have the same timestamp.")
    return inserted


def saved(db, limit: int | None = None, before: str | None = None) -> list[dict]:
    if before is None:
        rows = db.execute("SELECT payload FROM home_price_history ORDER BY at DESC LIMIT ?", (limit or -1,))
    else:
        rows = db.execute("SELECT payload FROM home_price_history WHERE at < ? ORDER BY at DESC LIMIT ?",
                          (before, limit or -1))
    return [json.loads(row[0]) for row in rows]


def combine(records: list[dict], *shops: dict | None) -> list[dict]:
    """Include older installations' current file and imported shop in chronological order."""
    entries = {item["observed_at"]: item for item in records}
    for shop in shops:
        item = reading(shop)
        if item is not None:
            stamp = item["observed_at"]
            if stamp in entries and item != entries[stamp]:
                raise ValueError("Conflicting home crop readings have the same timestamp.")
            entries[stamp] = item
    return [entries[stamp] for stamp in sorted(entries)]


def crop_timeline(records: list[dict], query: str) -> dict:
    key = query.strip().casefold()
    if not key:
        raise ValueError("Enter a crop name or Starmigo item ID.")
    result = {"source": "Starmigo home shop", "query": query, "readings_examined": len(records)}
    if not records:
        return {**result, "status": "needs_shop_reading", "timeline": []}
    ids = {row["id"] for entry in records for row in entry["facts"]["crops"]
           if row["id"] and (row["id"] == key or (row["name"] or "").casefold() == key)}
    if len(ids) != 1:
        return {**result, "status": "choose_crop_id" if ids else "no_matching_crop_in_range",
                "matching_ids": sorted(ids), "timeline": []}
    item_id = ids.pop()
    timeline = []
    previous = None
    for entry in records:
        row = next((crop for crop in entry["facts"]["crops"] if crop["id"] == item_id), None)
        bid = row["unit_price"] if row else None
        status = "observed_bid"
        if row is None:
            status = "unidentified_rows" if any(r["id"] is None for r in entry["facts"]["crops"]) else "not_listed"
        elif bid is None:
            status = "bid_unknown"
        point = {"observed_at": entry["observed_at"], "period_ends_unix": entry["facts"]["crop_refresh_end_unix"],
                 "status": status, "unit_bid": bid}
        if previous is not None and previous["unit_bid"] is not None and bid is not None:
            point.update(delta=bid - previous["unit_bid"], compared_with=previous["observed_at"])
        timeline.append(point)
        previous = point
    return {**result, "status": "ok", "item_id": item_id, "timeline": timeline,
            "coverage": "Dated home shop displays in this private player directory. Changes between reads are unknown."}
