"""Read the current collector's saved observations without opening a browser."""

import asyncio
from datetime import datetime
import os
from pathlib import Path
import socket
import sys

from . import checkin
from .connect import CARD_LOGIN_ACTION, MARKET_LOGIN_ACTION
from .journal import Journal
from .market import period, saved_market

REFRESH_SOCKET = "refresh.sock"
WINDOWS_MANIFEST = "chrome-native-host.json"
LOGIN_ACTIONS = {"planet_card": CARD_LOGIN_ACTION, "market": MARKET_LOGIN_ACTION, "web_check_in": checkin.LOGIN_ACTION}
COLLECTOR_PAGES = {"planet_card": "HoYoLAB Planet Card", "market": "Starmigo market", "web_check_in": "HoYoLAB web check-in"}
COLLECTOR_RECONNECT = (
    "Use the sign-in route configured on that collector. It needs access to the browser session you sign in to. "
    "If the connection is unavailable, ask the collector operator to restore it. Use the saved dates until a new reading arrives."
)


def regular_collector_configured(directory: Path) -> bool:
    """Use a selected regular Chrome route even when Windows Chrome is closed."""
    if sys.platform == "win32":
        return (directory / WINDOWS_MANIFEST).is_file()
    return (directory / REFRESH_SOCKET).is_socket()


def signal_collection(directory: Path, source: str) -> None:
    """Signal one source on the local platform's collector transport."""
    message = (source + "\n").encode("ascii")
    if sys.platform == "win32":
        from .windows_chrome import send_refresh
        send_refresh(directory, message)
    else:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as sender:
            sender.setblocking(False)
            sender.sendto(message, str(directory / REFRESH_SOCKET))


def refresh_recovery_action(source: str, status: str, *, imported: bool = False) -> str | None:
    """Explain what to check for a known source and refresh outcome."""
    if status in {"page_load_timed_out", "reader_timed_out"}:
        page = COLLECTOR_PAGES.get(source, "the official page")
        stage = "page loading" if status == "page_load_timed_out" else "reading the page"
        return (f"The collector timed out during {stage} for {page}. Check for a newer attempt before retrying. "
                "Use the saved reading date until a new reading arrives.")
    if source == "planet_card" and status in {"card_not_displayed", "card_region_unavailable"}:
        detail = ("The selected Card did not appear" if status == "card_not_displayed" else
                  "The Card appeared but its region could not be verified")
        return (f"{detail} on the collector. Check the official Card in regular Chrome and use the saved date "
                "until a complete reading arrives.")
    if source == "planet_card" and status == "no_complete_observation":
        where = "on its configured collector" if imported else "in the local connector"
        return (f"Open the HoYoLAB Planet Card {where} and check the selected planet and region. "
                "Check saved readings again once a complete Card has been collected.")
    if source == "market" and status == "no_complete_observation":
        where = "on its configured collector" if imported else "in the local connector"
        return (f"Open the Starmigo market {where} and check that your home shop loads. "
                "Use the saved reading dates until a new reading arrives.")
    if source == "web_check_in" and status == "no_personal_reading":
        where = "on its configured collector" if imported else "in the local connector"
        return (f"Open the HoYoLAB web check-in {where} and confirm the rewards page shows your personal reward status. "
                "Use the saved reading date until a new reading arrives.")
    if source == "web_check_in" and status == "planet_card_unverified":
        return "Read the selected Planet Card on the collector first, then retry web check-in. The last confirmed reward status is still shown if available."
    if status == "regular_chrome_sign_in_required":
        page = COLLECTOR_PAGES.get(source, "the official HoYoLAB page")
        return (f"Open {page} in the collector’s regular Chrome and sign in there. "
                "Check the selected account, then click the Dear Little Planet extension icon to read again.")
    if source == "planet_card" and status == "different_planet":
        return "Open the planet selected for this collector in regular Chrome, then read the Planet Card again."
    if status == "sign_in_required":
        if imported and source in COLLECTOR_PAGES:
            return f"The collector reported sign-in required for {COLLECTOR_PAGES[source]}. " + COLLECTOR_RECONNECT
        return LOGIN_ACTIONS.get(source)
    if status == "profile_in_use":
        if imported:
            return "The collector’s browser is busy. Wait for the active read or reconnect to finish, then check for newer readings."
        return ("If the collector's sign-in window is open, finish signing in and close that window. "
                "If a refresh is running, let it finish before retrying.")
    return None


def refresh_warnings(book: Journal, **observations: str | None) -> dict:
    """Surface later failed reads alongside the saved data an answer actually uses."""
    attempts = book.refresh_status(imported=None)
    warnings = {}
    for source, observed_at in observations.items():
        latest = attempts.get(source)
        if not latest or latest["status"] == "refreshed":
            continue
        if observed_at and datetime.fromisoformat(observed_at) >= datetime.fromisoformat(latest["finished_at"]):
            continue
        imported = bool(latest.pop("imported"))
        action = refresh_recovery_action(source, latest["status"], imported=imported) or (
            "Check get_connection_status before retrying. Treat saved readings as dated observations."
        )
        warnings[source] = {**latest, "observed_at": observed_at, "action": action}
    return {"refresh_warnings": warnings} if warnings else {}


def saved_check_in(book: Journal) -> dict | None:
    if not book.path.is_file():
        return None
    with book.open() as db:
        return checkin.saved(db)


def connection_status(directory: Path, *, include_section_dates: bool = False, include_web_status: bool = False) -> dict:
    """Summarize private observations and separate local and upstream refresh receipts."""
    book = Journal(directory / "companion.sqlite3")
    roles = book.saved_roles() if book.path.is_file() else []
    cards = []
    for role in roles:
        snapshot = book.latest(role["uid"], role["server"])
        if snapshot:
            complete = book.latest(role["uid"], role["server"], complete_planet_card=True)
            cards.append({**role, "source": snapshot["source"], "sections": sorted(snapshot["facts"]),
                          "snapshot_status": snapshot.get("status", "observed"),
                          "snapshot_observed_at": snapshot["observed_at"],
                          "complete_planet_card_at": complete["observed_at"] if complete else None})
            if include_section_dates:
                cards[-1]["section_readings"] = book.coverage(role["uid"], role["server"])["sections"]
    market = {}
    shop_visit = None
    for kind in ("shop", "crop_list", "seed_list"):
        view = saved_market(directory, kind, book.imported_market(kind))
        market[kind] = {k: view[k] for k in ("status", "observed_at", "age_seconds") if k in view}
        if kind == "shop":
            market[kind]["crop_period_expired"] = view.get("crop_period_expired")
            shop_visit = view.get("visit")
            for section in ("crops", "seeds", "goods"):
                if timing := period(view, section):
                    market[kind][section] = timing
        else:
            market[kind].update(period(view, "entries"))
            market[kind]["same_visit_as_shop"] = bool(shop_visit) and shop_visit == view.get("visit")
    web = saved_check_in(book)
    readings = bool(cards) or web is not None or any(row["status"] == "saved_observation" for row in market.values())
    browser = (directory / "browser").is_dir()
    sdk = bool(os.environ.get("PETIT_HOYOLAB_SESSION"))
    refresh = {"planet_card": [], "market": [], "web_check_in": []}
    if sdk:
        refresh["web_check_in"].append({"tool": "get_web_check_in"})
    for source, options in refresh.items():
        if browser or regular_collector_configured(directory):
            options.append({"tool": "refresh_player_data", "arguments": {"source": source}})
        if not options:
            options.append({"action": "Collect this reading on the player's collector. If the journal is on "
                                      "another host, transfer it with petit-data export-readings and ingest-readings."})
    if sdk:
        refresh["battle_chronicle"] = [{"tool": "get_planet_snapshot"}]
    upstream = book.refresh_status(imported=True)
    local = book.refresh_status()
    observations = {"planet_cards": cards, "market_views": market,
                    "web_check_in_observed_at": web["observed_at"] if web else None}
    latest_readings = {source: max(map(datetime.fromisoformat, reading_times(observations, source).values()), default=None)
                       for source in ("planet_card", "web_check_in")}
    # A board can advance independently of the personal shop; only the shop confirms recovery for this source.
    shop_at = market["shop"].get("observed_at")
    latest_readings["market"] = datetime.fromisoformat(shop_at) if shop_at else None
    reconnect = []
    for name, attempts in (("local_refresh", local), ("collector_refresh", upstream)):
        imported = name == "collector_refresh"
        for source, attempt in attempts.items():
            observed = latest_readings.get(source)
            if attempt["status"] != "refreshed" and observed and observed >= datetime.fromisoformat(attempt["finished_at"]):
                # Importing a fresh observation does not overwrite the receipt for an earlier failed attempt.
                attempt["reading_after_attempt"] = True
            elif action := refresh_recovery_action(source, attempt["status"], imported=imported):
                attempt["action"] = action
        signed_out = [source for source in LOGIN_ACTIONS if attempts.get(source, {}).get("status") in
                      {"sign_in_required", "regular_chrome_sign_in_required"}
                      and not attempts[source].get("reading_after_attempt")]
        if len(signed_out) > 1:
            sign_in_routes = {attempts[source]["status"] for source in signed_out}
            if len(sign_in_routes) > 1:
                # Each route has its own instructions when a browser or collector changed between attempts.
                continue
            if sign_in_routes == {"regular_chrome_sign_in_required"}:
                pages = ", ".join(COLLECTOR_PAGES[source] for source in signed_out)
                action = (f"Sign in to these pages in the collector’s regular Chrome: {pages}. "
                          "Check the selected account, then click the Dear Little Planet extension icon to read again.")
            elif imported:
                action = "Several sources on the collector reported sign-in required. " + COLLECTOR_RECONNECT
            else:
                action = ("Several local sources reported sign-in required. Open their official pages in the local collector’s "
                          "configured browser. For the dedicated Linux Chrome connector, run "
                          "petit-connect --all --state-dir PATH --sign-in-browser /usr/bin/google-chrome with the installed Chrome path. "
                          "Finish sign-in and verify the new reading dates after collection.")
            reconnect.append({"attempts": name, "sources": signed_out, "action": action})
    return {"status": "has_observations" if readings else "no_saved_observations",
            "collector_refresh": upstream, **observations, "local_refresh": local,
            **({"web_check_in_reading": web} if include_web_status and web is not None else {}),
            "local_browser_profile_present": browser, "sdk_connection_configured": sdk,
            **({"regular_chrome_configured": regular_collector_configured(directory)} if sys.platform == "win32" else {}),
            "refresh_options": refresh,
            **({"reconnect_actions": reconnect} if reconnect else {}),
            "coverage": "Saved observations confirm previous reads. A new source read is required to confirm a sign-in still works."}


def reading_times(status: dict, source: str) -> dict[str, str]:
    """Track each role or market view independently across a collection."""
    if source == "planet_card":
        return {f"{card['server']}/{card['uid']}": card["complete_planet_card_at"] for card in status["planet_cards"]
                if card["complete_planet_card_at"]}
    if source == "market":
        return {key: view["observed_at"] for key, view in status["market_views"].items() if view.get("observed_at")}
    at = status["web_check_in_observed_at"]
    return {"web_check_in": at} if at else {}


def refresh_progress(before: dict[str, str], status: dict, source: str) -> dict:
    """Verify what a caller can read after a local or upstream visit, independently of the attempt receipt."""
    current = reading_times(status, source)
    advanced = [key for key, at in current.items()
                if key not in before or datetime.fromisoformat(at) > datetime.fromisoformat(before[key])]
    answer = {"source": source, "observed_at": current, "updated": advanced}
    if source == "market":
        views = status["market_views"]
        answer["market_views"] = views
        if "shop" in advanced:
            missing = [k for k in ("crop_list", "seed_list")
                       if k not in advanced or not views[k].get("same_visit_as_shop")]
            calls = [{"tool": "get_market_observation", "arguments": {"kind": kind}}
                     for kind in advanced if kind not in missing]
            return {**answer, "status": "partial" if missing else "refreshed", "missing_boards": missing,
                    "readings_to_open": calls,
                    "action": "Use only matching lists and check the shop and board deadlines before recommending a sale."}
    elif advanced:
        if source == "planet_card":
            calls = [{"tool": "get_saved_planet", "arguments": {"server": server, "uid": uid, "complete_planet_card": True}}
                     for server, uid in (key.split("/", 1) for key in advanced)]
        else:
            calls = [{"tool": "get_web_check_in", "arguments": {}}]
            if reading := status.get("web_check_in_reading"):
                answer["reading"] = reading
        return {**answer, "status": "refreshed", "readings_to_open": calls}
    return {**answer, "status": "refresh_unconfirmed",
            "action": "No complete new reading confirmed yet. Check get_connection_status before retrying."}


async def request_collection(directory: Path, source: str, *, wait_seconds: float = 25) -> dict:
    """Signal the collector and verify new observations in this server's journal."""
    initial = connection_status(directory)
    before = reading_times(initial, source)
    lanes = ("local_refresh", "collector_refresh")
    previous = {lane: initial.get(lane, {}).get(source) for lane in lanes}
    try:
        signal_collection(directory, source)
    except OSError:
        action = ("Open regular Chrome with the Dear Little Planet Collector enabled, then click its icon. "
                  "Use dated readings until a fresh read arrives." if sys.platform == "win32" else
                  "The collector did not receive this request. Check the collector and use dated readings.")
        return {"source": source, "status": "collector_unavailable", "observed_at": before,
                "action": action}
    deadline = asyncio.get_running_loop().time() + wait_seconds
    while True:
        status = connection_status(directory, include_web_status=source == "web_check_in")
        answer = refresh_progress(before, status, source)
        if answer["status"] != "refresh_unconfirmed":
            return answer
        changed = [attempt for lane in lanes if (attempt := status.get(lane, {}).get(source)) and attempt != previous[lane]]
        if changed:
            attempt = max(changed, key=lambda row: datetime.fromisoformat(row["finished_at"]))
            if attempt["status"] == "refreshed":
                # The reading is saved before its receipt, so the status above may have missed what this receipt confirms.
                status = connection_status(directory, include_web_status=source == "web_check_in")
                answer = refresh_progress(before, status, source)
                if answer["status"] != "refresh_unconfirmed":
                    return answer
                return {**answer, "finished_at": attempt["finished_at"],
                        "action": "The collector finished. No complete new reading was confirmed here. "
                                  "Use get_connection_status to check for newer saved readings before retrying. "
                                  "Keep any earlier readings dated."}
            return {**answer, **attempt, "action": attempt.get("action",
                    "The collector could not complete this read. Check the source and use dated readings.")}
        if asyncio.get_running_loop().time() >= deadline:
            previous_at = max((row["finished_at"] for row in previous.values() if row),
                              key=datetime.fromisoformat, default=None)
            return {**answer, "previous_attempt_at": previous_at,
                    "action": "The collector may still be working. Use get_connection_status to check for new "
                    "readings or a newer collector attempt before retrying. Keep saved readings dated."}
        await asyncio.sleep(1)
