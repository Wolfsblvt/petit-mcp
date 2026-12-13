"""Dated home Greenmarket bids for the player who owns this private state directory."""

from datetime import UTC, datetime
import json
from typing import Annotated

from pydantic import Field

from .market import unit_bid, unix_seconds

MinimumBid = Annotated[int, Field(ge=1, le=9223372036854775807)]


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


def saved(db, limit: int | None = None, before: str | None = None, *, inclusive: bool = False) -> list[dict]:
    if before is None:
        rows = db.execute("SELECT payload FROM home_price_history ORDER BY at DESC LIMIT ?", (limit or -1,))
    else:
        comparison = "<=" if inclusive else "<"
        rows = db.execute(f"SELECT payload FROM home_price_history WHERE at {comparison} ? ORDER BY at DESC LIMIT ?",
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


def bid_changes(records: list[dict], since: datetime | None) -> dict:
    """Compare the displayed unit bids for identifiable crops across two shop readings."""
    if not records:
        return {"status": "needs_shop_reading"}
    latest = records[-1]
    crops = latest["facts"]["crops"]
    deadline = latest["facts"]["crop_refresh_end_unix"]
    result = {"source": "Starmigo home shop", "observed_at": latest["observed_at"], "listed_bids": crops,
              "period_ends_unix": deadline, "period_expired": datetime.now(UTC).timestamp() >= deadline if deadline else None}
    if since is not None and datetime.fromisoformat(latest["observed_at"]) <= since:
        return {**result, "status": "no_newer_reading"}
    previous = next((r for r in reversed(records[:-1]) if since is None or datetime.fromisoformat(r["observed_at"]) <= since), None)
    if previous is None:
        return {**result, "status": "needs_earlier_reading"}

    def by_id(rows):
        bids = {}
        for row in rows:
            if row["id"] is not None:
                bids.setdefault(row["id"], set()).add(unit_bid(row))
        return bids

    previous_crops = previous["facts"]["crops"]
    before = by_id(previous_crops)
    after = by_id(crops)
    names = {row["id"]: row["name"] for row in [*previous_crops, *crops] if row["name"]}
    changes, incomparable = [], []
    for item_id in sorted(before.keys() | after.keys()):
        old, new = before.get(item_id, set()), after.get(item_id, set())
        if len(old) != 1 or len(new) != 1 or None in old or None in new:
            incomparable.append(item_id)
        elif old != new:
            first, last = next(iter(old)), next(iter(new))
            changes.append({"id": item_id, "name": names.get(item_id), "before": first, "after": last, "delta": last - first})
    return {**result, "status": "compared", "compared_with": previous["observed_at"], "changes": changes,
            "previously_listed_bids": previous_crops, "incomparable_ids": incomparable,
            "unidentified_rows": any(row["id"] is None for row in [*previous_crops, *crops])}


def _compare_bids(newest: int, earlier: list[int]) -> dict[str, int]:
    return {"earlier_lower": sum(price < newest for price in earlier),
            "earlier_equal": sum(price == newest for price in earlier),
            "earlier_higher": sum(price > newest for price in earlier)}


def _periods(timeline: list[dict], minimum_unit_bid: int | None) -> dict:
    """Keep repeated checks of one period from outweighing a single check of another."""
    groups: dict[int, set[int | None]] = {}
    last_seen: dict[int, str] = {}
    unplaced = 0
    for point in timeline:
        end = point["period_ends_unix"]
        if end is None or end <= datetime.fromisoformat(point["observed_at"]).timestamp():
            unplaced += 1
            continue
        groups.setdefault(end, set()).add(point["unit_bid"])
        last_seen[end] = point["observed_at"]

    confirmed = {end: next(iter(bids)) for end, bids in groups.items() if len(bids) == 1 and None not in bids}
    result = {"observed_periods": len(groups), "confirmed_periods": len(confirmed),
              "displays_without_valid_period": unplaced}
    if minimum_unit_bid is not None:
        met = {end for end, bid in confirmed.items() if bid >= minimum_unit_bid}
        last_met = max(met, key=last_seen.__getitem__, default=None)
        result["target"] = {"minimum_unit_bid": minimum_unit_bid, "periods_met": len(met),
                            "last_observed_at": last_seen.get(last_met), "last_unit_bid": confirmed.get(last_met)}
    latest = timeline[-1]
    latest_at = datetime.fromisoformat(latest["observed_at"]).timestamp()
    latest_end = latest["period_ends_unix"]
    if latest_end in confirmed and latest_end > latest_at:
        earlier = [bid for end, bid in confirmed.items() if end <= latest_at]
        if earlier:
            result["newest_vs_earlier"] = _compare_bids(confirmed[latest_end], earlier)
    return result


def crop_timeline(records: list[dict], query: str, minimum_unit_bid: int | None = None) -> dict:
    exact_id = query.strip()
    key = exact_id.casefold()
    if not key:
        raise ValueError("Enter a crop name or Starmigo item ID.")
    result = {"source": "Starmigo home shop", "query": query, "readings_examined": len(records)}
    if not records:
        return {**result, "status": "needs_shop_reading", "timeline": []}
    ids = {row["id"] for entry in records for row in entry["facts"]["crops"]
           if row["id"] and (row["id"] == exact_id or (row["name"] or "").casefold() == key)}
    if len(ids) != 1:
        return {**result, "status": "choose_crop_id" if ids else "no_matching_crop_in_range",
                "matching_ids": sorted(ids), "timeline": []}
    item_id = ids.pop()
    timeline = []
    previous = None
    for entry in records:
        crops = entry["facts"]["crops"]
        bids = {unit_bid(crop) for crop in crops if crop["id"] == item_id}
        bid = None
        if not bids:
            status = "unidentified_rows" if any(row["id"] is None for row in crops) else "not_listed"
        elif len(bids) > 1:
            status = "conflicting_observed_bids" if len(bids - {None}) > 1 else "bid_unknown"
        else:
            bid, = bids
            status = "bid_unknown" if bid is None else "observed_bid"
        point = {"observed_at": entry["observed_at"], "period_ends_unix": entry["facts"]["crop_refresh_end_unix"],
                 "status": status, "unit_bid": bid}
        if previous is not None and previous["unit_bid"] is not None and bid is not None:
            point.update(delta=bid - previous["unit_bid"], compared_with=previous["observed_at"])
        timeline.append(point)
        previous = point
    confirmed = [point["unit_bid"] for point in timeline if point["unit_bid"] is not None]
    observed = {"confirmed_readings": len(confirmed), "lowest_unit_bid": min(confirmed, default=None),
                "highest_unit_bid": max(confirmed, default=None)}
    newest = timeline[-1]["unit_bid"]
    if newest is not None and len(confirmed) > 1:
        # Compare displays, not individual listings. Ties are observations too.
        observed["newest_vs_earlier"] = _compare_bids(newest, confirmed[:-1])
    return {**result, "status": "ok", "item_id": item_id, "timeline": timeline, "observed_range": observed,
            "price_periods": _periods(timeline, minimum_unit_bid),
            "coverage": "Dated home shop displays in this private player directory. Changes between reads are unknown."}
