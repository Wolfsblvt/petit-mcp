"""Read the market facts shown in the official Starmigo page."""

from datetime import UTC, datetime
import json
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlsplit

MARKET_PAGE = "https://act.hoyoverse.com/planet/event/e20261204market-r3pqf8/index.html?game_biz=hyg_global&lang=en-us"
API_HOST = "sg-act-public-api.hoyoverse.com"
API_PREFIX = "/event/hyg_wet_market"


def home_crop(shop: dict, crop: str) -> dict | None:
    key = crop.strip().casefold()
    return next((row for row in shop.get("facts", {}).get("crops") or []
                 if str(row["id"]) == key or str(row["name"]).casefold() == key), None)


def bids_for(board: dict, item_id) -> list:
    return sorted((row for row in board["facts"]["entries"] if row["id"] == item_id
                   and row.get("stale_period") is False and type(row.get("unit_price")) is int),
                  key=lambda row: row["unit_price"], reverse=True)


def watch_result(watch: dict, shop: dict, board: dict) -> dict:
    """Evaluate the home bid independently when a matching board is unavailable."""
    result = dict(watch)
    if shop.get("crop_period_expired") is not False:
        return {**result, "status": "needs_fresh_prices"}
    own = home_crop(shop, watch["crop"])
    if not own or type(own.get("unit_price")) is not int:
        return {**result, "status": "no_home_bid"}
    joint = bool(shop.get("visit")) and shop["visit"] == board.get("visit")
    bids = bids_for(board, own["id"]) if joint else []
    price = own["unit_price"]
    result.update(location="home", observed_at=shop["observed_at"], board_compared=joint)
    if bids and bids[0]["unit_price"] > price:
        price = bids[0]["unit_price"]
        result.update(location="board", visit_code=bids[0].get("visit_code"), observed_at=board["observed_at"])
    result["unit_bid"] = price
    result["period_ends_unix"] = unix_seconds(shop["facts"]["crop_refresh_end_unix"])
    if price >= watch["minimum_unit_bid"]:
        return {**result, "status": "target_met"}
    return {**result, "status": "below_target" if joint else "needs_board_read"}


def latest_market(directory: Path, kind: str, imported: dict | None) -> dict | None:
    """Choose the newer of the local collector and the imported observation for this board."""
    path = directory / (kind + ".json")
    try:
        local = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return imported
    return newer_market(local, imported)


def newer_market(local: dict | None, imported: dict | None) -> dict | None:
    if local is None:
        return imported
    if imported and datetime.fromisoformat(imported["observed_at"]) > datetime.fromisoformat(local["observed_at"]):
        return imported
    return local


def unix_seconds(value: Any) -> int | None:
    """The market sends refresh times as decimal strings as well as numbers."""
    if isinstance(value, str) and value.isascii() and value.isdecimal():
        value = int(value)
    return value if type(value) is int and value > 0 else None


def stock_matches(record: dict, section: str, query: str, limit: int) -> dict:
    """Search one dated display section without borrowing freshness from crop prices."""
    rows = record.get("facts", {}).get(section)
    if not isinstance(rows, list):
        return {"status": record.get("status", "no_observation") if "facts" not in record else "section_unavailable",
                "observed_at": record.get("observed_at")}
    matches = []
    stale = 0
    for row in rows:
        name, item_id = row.get("name"), row.get("id")
        if not ((isinstance(name, str) and query in name.casefold())
                or (item_id is not None and str(item_id) == query)):
            continue
        if section == "entries" and row.get("stale_period") is True:
            stale += 1
            continue
        result = {"id": item_id, "name": name}
        if section == "entries":
            result.update(visit_code=row.get("visit_code"), stale_period=row.get("stale_period"))
        matches.append(result)
    return {"status": "observed", "observed_at": record["observed_at"], "rows_seen": len(rows),
            "matching_rows": len(matches), "stale_matches_excluded": stale, "matches": matches[:limit]}


def response_kind(url: str) -> str | None:
    address = urlsplit(url)
    if address.scheme != "https" or address.netloc != API_HOST:
        return None
    if address.path == API_PREFIX + "/shop/home":
        return "shop"
    if address.path == API_PREFIX + "/market/list":
        values = parse_qs(address.query).get("type", [])
        if len(values) == 1 and values[0].lower() in {"crop", "seed"}:
            return values[0].lower() + "_list"
    return None


def item(raw: dict, *, price: bool) -> dict:
    result = {"id": raw.get("item_id"), "name": raw.get("name")}
    if price:
        result.update(unit_price=raw.get("price"), multiplier=raw.get("price_multiplier"))
    return result


def observation(kind: str, envelope: Any) -> dict | None:
    """Select display facts, including visit codes deliberately shared on board listings."""
    if not isinstance(envelope, dict) or envelope.get("retcode") != 0:
        return None
    data = envelope.get("data")
    if not isinstance(data, dict):
        return None
    facts: dict = {}
    if kind == "shop":
        if not any(isinstance(data.get(key), list) for key in ("crops", "seeds", "goods")):
            return None
        for key in ("crops", "seeds", "goods"):
            rows = data.get(key)
            facts[key] = [item(row, price=key == "crops") for row in rows if isinstance(row, dict)] if isinstance(rows, list) else None
        countdown = data.get("crop_countdown") or {}
        facts["crop_refresh_end_unix"] = countdown.get("refresh_end_time") if isinstance(countdown, dict) else None
        facts["crop_price_from_muip"] = data.get("crop_price_from_muip")
    elif kind in {"crop_list", "seed_list"} and isinstance(data.get("entries"), list):
        facts["entries"] = [
            {**item(row["item"], price=kind == "crop_list"), "stale_period": row.get("stale_period"),
             "visit_code": row.get("visit_code") or None}
            for row in data["entries"] if isinstance(row, dict) and isinstance(row.get("item"), dict)
        ]
        facts["coverage"] = "One displayed result set for the selected filter."
    else:
        return None
    return {"source": "Starmigo", "kind": kind, "observed_at": datetime.now(UTC).isoformat(), "facts": facts}
