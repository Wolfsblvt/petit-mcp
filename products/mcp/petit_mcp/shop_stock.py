"""Compare dated seed and goods displays from one home shop."""

from datetime import UTC, datetime
import json
from typing import Literal

Shelf = Literal["seeds", "goods"]
SHELVES = ("seeds", "goods")


def reading(section: Shelf, observed_at: str, items: list) -> dict:
    if section not in SHELVES or not isinstance(items, list):
        raise ValueError("Invalid shop stock reading.")
    stamp = datetime.fromisoformat(observed_at)
    if stamp.utcoffset() is None:
        raise ValueError("A shop stock reading needs a timezone.")
    rows = []
    for item in items:
        if not isinstance(item, dict):
            raise ValueError("Invalid shop item.")
        key, name = item.get("id"), item.get("name")
        rows.append({"id": str(key) if type(key) in (str, int) and str(key).strip() else None,
                     "name": name if isinstance(name, str) else None})
    return {"section": section, "observed_at": stamp.astimezone(UTC).isoformat(timespec="microseconds"), "items": rows}


def from_shop(shop: dict | None) -> list[dict]:
    if not shop or shop.get("kind") != "shop" or shop.get("source") != "Starmigo":
        return []
    return [reading(section, shop["observed_at"], shop["facts"][section]) for section in SHELVES
            if isinstance(shop["facts"].get(section), list)]


def remember(db, records: list[dict]) -> int:
    added = 0
    for record in records:
        value = reading(record["section"], record["observed_at"], record["items"])
        key = value["section"], value["observed_at"]
        payload = json.dumps(value["items"])
        inserted = db.execute("INSERT OR IGNORE INTO home_stock_history VALUES (?,?,?)", (*key, payload)).rowcount
        if not inserted and db.execute("SELECT items FROM home_stock_history WHERE section=? AND at=?", key).fetchone()[0] != payload:
            raise ValueError("Conflicting shop stock at the same observation time.")
        added += inserted
    return added


def saved(db, section: Shelf | None = None, limit: int = -1, through: str | None = None) -> list[dict]:
    query = "SELECT section,at,items FROM home_stock_history"
    parameters = []
    if section is not None:
        query += " WHERE section=?"
        parameters.append(section)
        if through is not None:
            query += " AND at<=?"
            parameters.append(through)
    rows = db.execute(query + " ORDER BY at DESC,section LIMIT ?", (*parameters, limit))
    return [{"section": r[0], "observed_at": r[1], "items": json.loads(r[2])} for r in rows]


def combine(records: list[dict], *shops: dict | None) -> list[dict]:
    unique = {}
    for record in [*records, *(row for shop in shops for row in from_shop(shop))]:
        key = record["observed_at"], record["section"]
        if key in unique and unique[key] != record:
            raise ValueError("Conflicting shop stock at the same observation time.")
        unique[key] = record
    return [unique[key] for key in sorted(unique)]


def changes(records: list[dict], section: Shelf, since: datetime | None) -> dict:
    """Compare item membership only where both displays distinguish the item by ID."""
    rows = [r for r in records if r["section"] == section]
    answer = {"source": "Starmigo home shop", "section": section,
              "coverage": "Two observed displays. Stock quantities, prices and changes between visits are unknown."}
    if not rows:
        return {**answer, "status": "needs_stock_reading"}
    latest = rows[-1]
    answer.update(observed_at=latest["observed_at"], listed_items=latest["items"])
    if since is not None and datetime.fromisoformat(latest["observed_at"]) <= since:
        return {**answer, "status": "no_newer_reading"}
    previous = next((r for r in reversed(rows[:-1]) if since is None or datetime.fromisoformat(r["observed_at"]) <= since), None)
    if previous is None:
        return {**answer, "status": "needs_earlier_reading"}
    before = {r["id"]: r for r in previous["items"] if r["id"] is not None}
    after = {r["id"]: r for r in latest["items"] if r["id"] is not None}
    missing_before = any(r["id"] is None for r in previous["items"])
    missing_after = any(r["id"] is None for r in latest["items"])
    added = [row for key, row in after.items() if key not in before]
    removed = [row for key, row in before.items() if key not in after]
    return {**answer, "status": "compared", "compared_with": previous["observed_at"],
            "newly_listed": [] if missing_before else added, "no_longer_listed": [] if missing_after else removed,
            "unconfirmed_additions": added if missing_before else [], "unconfirmed_removals": removed if missing_after else [],
            "unidentified_rows": {"previous": missing_before, "latest": missing_after}}
