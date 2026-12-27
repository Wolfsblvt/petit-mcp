"""Read the market facts shown in the official Starmigo page."""

from collections.abc import Iterable
from dataclasses import dataclass
from datetime import UTC, datetime
import json
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlsplit

MARKET_PAGE = "https://act.hoyoverse.com/planet/event/e20261204market-r3pqf8/index.html?game_biz=hyg_global&lang=en-us"
API_HOST = "sg-act-public-api.hoyoverse.com"
API_PREFIX = "/event/hyg_wet_market"


def unit_bid(row: dict) -> int | None:
    """Keep unknown and invalid prices distinct from a confirmed zero."""
    value = row.get("unit_price")
    return value if type(value) is int and value >= 0 else None


def board_item_filter(record: dict) -> str | None:
    """Return the exact displayed item filter. All-zero values mean all items."""
    raw = str((record.get("facts") or {}).get("filter_item_id") or "")
    return raw if raw.isascii() and raw.isdecimal() and raw.strip("0") else None


@dataclass(frozen=True)
class SaleTravel:
    """Buyer choices for this comparison only, shared by sales and watch suggestions."""

    home_only: bool = False
    skipped: frozenset[str] = frozenset()

    def allows(self, row: dict) -> bool:
        code = row.get("visit_code")
        return not self.home_only and not (isinstance(code, str) and code.strip() in self.skipped)

    def choices(self) -> dict:
        return {**({"home_only": True} if self.home_only else {}),
                **({"skip_buyer_codes": sorted(self.skipped)} if self.skipped else {})}


def observation_pending(record: dict) -> bool:
    """A display can have a valid deadline even though its capture time has yet to arrive."""
    stamp = record.get("observed_at")
    if not stamp:
        return False
    return datetime.fromisoformat(stamp) > datetime.now(UTC)


def crop_quotes(shop: dict, board: dict, crop: str, travel: SaleTravel = SaleTravel()) -> dict:
    """Resolve the requested item before comparing home and same-visit board quotes."""
    home = shop.get("facts", {}).get("crops") or []
    joint = (not travel.home_only and bool(shop.get("visit")) and shop["visit"] == board.get("visit")
             and not observation_pending(board) and not period(board, "entries").get("period_expired"))
    listings = board.get("facts", {}).get("entries", []) if joint else []
    active = [r for r in listings if r.get("stale_period") is False]
    key = crop.strip().casefold()
    identities = {}
    for row in [*home, *active]:
        if row.get("id") is None:
            continue
        item_id = str(row["id"])
        if item_id.casefold() == key or (isinstance(row.get("name"), str) and row["name"].casefold() == key):
            identities[item_id] = row.get("name") or identities.get(item_id)
    if not identities:
        unnamed_ids = [r for r in home if r.get("id") is None and isinstance(r.get("name"), str)
                       and r["name"].casefold() == key]
        if len(unnamed_ids) == 1 and unit_bid(unnamed_ids[0]) is not None:
            row = unnamed_ids[0]
            return {"status": "home_only_unidentified", "crop": row["name"], "item_id": None,
                    "home_unit_bid": row["unit_price"], "board_bids": [], "visit_prices": {}, "matching_listings": 0,
                    "conflicting_visit_bids": {}, "board_compared": False}
        return {"status": "no_home_bid", "available_crops": [r["name"] for r in home if r.get("name")]}
    if len(identities) > 1:
        return {"status": "choose_crop_id", "choices": [{"id": item_id, "name": name} for item_id, name in identities.items()]}
    item_id, name = next(iter(identities.items()))
    home_prices = {unit_bid(r) for r in home if r.get("id") is not None and str(r["id"]) == item_id}
    home_price = next(iter(home_prices)) if len(home_prices) == 1 else None
    # A skipped buyer must not silently resolve an ambiguous name to a different grade.
    observed = [r for r in active if r.get("id") is not None and str(r["id"]) == item_id]
    matching = [r for r in observed if travel.allows(r)]
    filtered_to = board_item_filter(board) if joint else None
    # Trust matching rows that were actually observed even if the request filter disagrees.
    restricted = {"board_filtered_to_item_id": filtered_to} if filtered_to and filtered_to != item_id and not observed else {}
    bids = sorted((r for r in matching if unit_bid(r) is not None),
                  key=lambda r: r["unit_price"], reverse=True)
    known_home = home_prices - {None}
    if not known_home and not bids:
        return {"status": "no_home_bid", "item_id": item_id, **restricted,
                "available_crops": [r["name"] for r in home if r.get("name")]}
    visit_prices: dict[str, set[int | None]] = {}
    for row in matching:
        code = row.get("visit_code")
        if isinstance(code, str) and code.strip():
            visit_prices.setdefault(code.strip(), set()).add(unit_bid(row))
    conflicts = {code: sorted(prices - {None}) for code, prices in visit_prices.items() if len(prices) > 1}
    comparable = [row for row in bids if not isinstance(row.get("visit_code"), str) or row["visit_code"].strip() not in conflicts]
    status = "ok" if home_price is not None else "board_bids_only"
    if home_price is None and not comparable:
        status = "needs_bid_confirmation"
    return {"status": status, "crop": name or item_id, "item_id": item_id, "home_unit_bid": home_price,
            "board_bids": comparable, "visit_prices": visit_prices, "matching_listings": len(matching),
            "conflicting_visit_bids": conflicts, "board_compared": joint and not restricted, **restricted,
            "conflicting_home_bids": sorted(known_home) if len(home_prices) > 1 else []}


def watch_result(watch: dict, shop: dict, board: dict, travel: SaleTravel = SaleTravel()) -> dict:
    """Evaluate the home bid independently when a matching board is unavailable."""
    result = dict(watch)
    if shop.get("crop_period_expired") is not False or observation_pending(shop):
        return {**result, "status": "needs_fresh_prices"}
    quotes = crop_quotes(shop, board, watch["crop"], travel)
    if "board_bids" not in quotes:
        return {**result, **quotes}
    bids, joint, price = quotes["board_bids"], quotes["board_compared"], quotes["home_unit_bid"]
    if restricted := quotes.get("board_filtered_to_item_id"):
        result["board_filtered_to_item_id"] = restricted
    conflicts = quotes["conflicting_visit_bids"]
    home_conflicts = quotes.get("conflicting_home_bids", [])
    if home_conflicts:
        result["conflicting_home_bids"] = home_conflicts
    if conflicts:
        result["conflicting_visit_bids"] = conflicts
    if price is None and not bids:
        return {**result, "status": "needs_bid_confirmation",
                "observed_at": shop["observed_at"] if home_conflicts else board["observed_at"]}
    result.update(location="home", observed_at=shop["observed_at"], board_compared=joint, item_id=quotes["item_id"])
    if bids and (price is None or bids[0]["unit_price"] > price):
        price = bids[0]["unit_price"]
        code = bids[0].get("visit_code")
        result.update(location="board", visit_code=code.strip() if isinstance(code, str) else None,
                      observed_at=board["observed_at"])
    result["unit_bid"] = price
    result["period_ends_unix"] = unix_seconds(shop["facts"]["crop_refresh_end_unix"])
    if result["location"] == "board":
        result["period_ends_unix"] = comparison_deadline(shop, board)
    if price >= watch["minimum_unit_bid"]:
        if result["location"] == "board":
            home = quotes["home_unit_bid"]
            result.update(home_unit_bid=home, home_observed_at=shop["observed_at"])
            # Only offer a different, reachable buyer who also beats staying home.
            primary = result["visit_code"]
            for bid in bids:
                code = bid.get("visit_code")
                if bid["unit_price"] < watch["minimum_unit_bid"] or (home is not None and bid["unit_price"] <= home):
                    break
                if isinstance(code, str) and code.strip() and code.strip() != primary:
                    result["backup_buyer"] = {"visit_code": code.strip(), "unit_bid": bid["unit_price"]}
                    break
        return {**result, "status": "target_met"}
    if any(bid >= watch["minimum_unit_bid"] for bid in home_conflicts) or any(
            max(prices) >= watch["minimum_unit_bid"] for prices in conflicts.values()):
        return {**result, "status": "needs_bid_confirmation"}
    return {**result, "status": "below_target" if joint or travel.home_only else "needs_board_read",
            **({"action": "Check a crop board for this item before comparing away bids."} if restricted else {})}


def include_price_watches(suggestions: list[dict], matches: Iterable[dict], minutes: int | None) -> None:
    """Put expiring matches ahead of routine goals without assigning a travel time."""
    now = datetime.now(UTC).timestamp()
    goal_ends = []
    finish = now
    for goal in suggestions:
        if "goal_id" not in goal:
            continue
        # Without a visit budget, the plan can include goals with no estimate.
        if goal.get("estimated_minutes") is None:
            break
        finish += goal["estimated_minutes"] * 60
        goal_ends.append((finish, goal))
    urgent = []
    for match in matches:
        if match["status"] != "target_met":
            continue
        deadline = match["period_ends_unix"]
        if deadline <= now:
            continue
        shop = f" in {match['label']}" if "label" in match else ""
        reason = (f"The {match['location']} bid of {match['unit_bid']} Dough per unit meets "
                  f"your target of {match['minimum_unit_bid']}.")
        code = match.get("visit_code")
        code = code.strip() if isinstance(code, str) else None
        if match["location"] == "board" and not code:
            reason += " Check the board for a visit code."
        # A reopened card recalculates the timing advice without parsing the original answer.
        watch_summary = reason
        expires_during_visit = minutes is not None and deadline <= now + minutes * 60
        crossing = next((goal for end, goal in goal_ends if deadline <= end), None)
        if expires_during_visit:
            reason += " This price period ends during your visit."
        if crossing:
            reason += (f" Check before “{crossing['action']}”. Based on your estimates, "
                       "the bid would expire by the time you finish that goal.")
        move = {"action": f"Check your price watch for {match['crop']}{shop}.", "reason": reason,
                "source": match.get("source", "player watch and Starmigo"), "observed_at": match["observed_at"],
                "expires_unix": deadline, "watch": match, "watch_summary": watch_summary}
        if code:
            move["visit_code"] = code
        if crossing:
            move["check_before_goal_id"] = crossing["goal_id"]
        if expires_during_visit or crossing:
            urgent.append(move)
        else:
            suggestions.append(move)
    suggestions[:0] = sorted(urgent, key=lambda move: move["expires_unix"])


def latest_market(directory: Path, kind: str, imported: dict | None) -> dict | None:
    """Choose the newer of the local collector and the imported observation for this board."""
    path = directory / (kind + ".json")
    try:
        local = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return imported
    return newer_market(local, imported)


def saved_market(directory: Path, kind: str, imported: dict | None) -> dict:
    """Read the selected local or imported view, including its age and reported crop deadline."""
    try:
        record = latest_market(directory, kind, imported)
        if record is None:
            return {"status": "no_observation", "kind": kind, "action": "Open the relevant Starmigo view using petit-connect."}
        if record["kind"] != kind or record["source"] != "Starmigo" or not isinstance(record["facts"], dict):
            raise ValueError
        captured = datetime.fromisoformat(record["observed_at"])
        current = datetime.now(UTC)
        age = (current - captured).total_seconds()
    except (ValueError, KeyError, TypeError, OSError):
        return {"status": "unreadable_observation", "kind": kind}
    deadline = unix_seconds(record["facts"].get("crop_refresh_end_unix")) if kind == "shop" else None
    return {**record, "status": "saved_observation", "age_seconds": round(age),
            "crop_period_expired": current.timestamp() >= deadline if deadline and captured <= current else None}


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


def period(record: dict, section: str) -> dict:
    """Keep the deadline of each shelf and board independent. Older displays may lack one."""
    facts = record.get("facts") or {}
    source = {"entries": "board", "seeds": "seed", "goods": "goods", "crops": "crop"}[section]
    deadline = unix_seconds(facts.get(f"{source}_refresh_end_unix"))
    result = {}
    if deadline:
        result.update(period_ends_unix=deadline, period_expired=datetime.now(UTC).timestamp() >= deadline)
    if observation_pending(record):
        result.update(observation_pending=True, period_expired=None)
    if section == "entries":
        for field in ("filter_item_id", "reported_page_size"):
            if facts.get(field) is not None:
                result[field] = facts[field]
    return result


def comparison_deadline(shop: dict, board: dict) -> int | None:
    """A comparison stops being current as soon as either of its prices turns over."""
    home = unix_seconds(shop["facts"].get("crop_refresh_end_unix"))
    away = unix_seconds(board.get("facts", {}).get("board_refresh_end_unix"))
    return min(home, away) if home and away else home


def stock_matches(record: dict, section: str, query: str, limit: int) -> dict:
    """Search one dated display section without borrowing freshness from crop prices."""
    rows = record.get("facts", {}).get(section)
    if not isinstance(rows, list):
        return {"status": record.get("status", "no_observation") if "facts" not in record else "section_unavailable",
                "observed_at": record.get("observed_at")}
    timing = period(record, section)
    if timing.get("observation_pending"):
        return {**timing, "status": "observation_pending", "observed_at": record["observed_at"],
                "rows_seen": len(rows), "matches": [], "action": "Check the market observation time before using this stock."}
    filtered_to = board_item_filter(record) if section == "entries" else None
    if filtered_to:
        timing["board_filtered_to_item_id"] = filtered_to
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
        if section == "entries" and not timing.get("period_expired"):
            result.update(visit_code=row.get("visit_code"), stale_period=row.get("stale_period"))
        matches.append(result)
    if timing.get("period_expired"):
        return {**timing, "status": "period_expired", "observed_at": record["observed_at"],
                "rows_seen": len(rows), "matches": [], "previous_matches": matches[:limit],
                "action": "Refresh the market before checking this stock."}
    if filtered_to and not matches and query != filtered_to:
        timing["action"] = ("The saved seed board was filtered to one item. "
                            "Check with the filter cleared or select the item you want.")
    return {**timing, "status": "observed", "observed_at": record["observed_at"], "rows_seen": len(rows),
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


def observation(kind: str, envelope: Any, *, request_url: str = "") -> dict | None:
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
            facts[key] = None
            if isinstance(rows, list):
                facts[key] = [item(row if isinstance(row, dict) else {}, price=key == "crops") for row in rows]
        countdown = data.get("crop_countdown") or {}
        facts["crop_refresh_end_unix"] = countdown.get("refresh_end_time") if isinstance(countdown, dict) else None
        facts["crop_price_from_muip"] = data.get("crop_price_from_muip")
        for name in ("seed", "goods"):
            timer = data.get(f"{name}_countdown")
            if isinstance(timer, dict) and (end := unix_seconds(timer.get("refresh_end_time"))):
                facts[f"{name}_refresh_end_unix"] = end
    elif kind in {"crop_list", "seed_list"} and isinstance(data.get("entries"), list):
        facts["entries"] = [
            {**item(row["item"], price=kind == "crop_list"), "stale_period": row.get("stale_period"),
             "visit_code": row.get("visit_code") or None}
            for row in data["entries"] if isinstance(row, dict) and isinstance(row.get("item"), dict)
        ]
        if end := unix_seconds(data.get("cur_refresh_end_time")):
            facts["board_refresh_end_unix"] = end
        size = data.get("page_size")
        if type(size) is int and size > 0:
            facts["reported_page_size"] = size
        filters = parse_qs(urlsplit(request_url).query, keep_blank_values=True).get("filter_item_id", [])
        if len(filters) == 1 and filters[0].isascii() and filters[0].isdecimal():
            facts["filter_item_id"] = filters[0]
        facts["coverage"] = "One displayed result set. The reported page size is not a total listing count."
    else:
        return None
    return {"source": "Starmigo", "kind": kind, "observed_at": datetime.now(UTC).isoformat(), "facts": facts}
