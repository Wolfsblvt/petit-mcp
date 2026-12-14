"""Read the current collector's saved observations without opening a browser."""

import os
from pathlib import Path

from . import checkin
from .journal import Journal
from .market import saved_market


def saved_check_in(book: Journal) -> dict | None:
    if not book.path.is_file():
        return None
    with book.open() as db:
        return checkin.saved(db)


def connection_status(directory: Path) -> dict:
    """Summarize private observations and device-local refresh receipts."""
    book = Journal(directory / "companion.sqlite3")
    roles = book.saved_roles() if book.path.is_file() else []
    cards = []
    for role in roles:
        snapshot = book.latest(role["uid"], role["server"])
        if snapshot:
            cards.append({**role, "source": snapshot["source"], "sections": sorted(snapshot["facts"]),
                          "snapshot_status": snapshot.get("status", "observed")})
    market = {}
    shop_visit = None
    for kind in ("shop", "crop_list", "seed_list"):
        view = saved_market(directory, kind, book.imported_market(kind))
        market[kind] = {k: view[k] for k in ("status", "observed_at", "age_seconds") if k in view}
        if kind == "shop":
            market[kind]["crop_period_expired"] = view.get("crop_period_expired")
            shop_visit = view.get("visit")
        else:
            market[kind]["same_visit_as_shop"] = bool(shop_visit) and shop_visit == view.get("visit")
    web = saved_check_in(book)
    readings = bool(cards) or web is not None or any(row["status"] == "saved_observation" for row in market.values())
    browser = (directory / "browser").is_dir()
    sdk = bool(os.environ.get("PETIT_HOYOLAB_SESSION"))
    refresh = {"planet_card": [], "market": [], "web_check_in": []}
    if sdk:
        refresh["planet_card"].append({"tool": "get_planet_snapshot"})
        refresh["web_check_in"].append({"tool": "get_web_check_in"})
    for source, options in refresh.items():
        if browser:
            options.append({"tool": "refresh_player_data", "arguments": {"source": source}})
        if not options:
            options.append({"action": "Collect this reading on the player's collector. If the journal is on "
                                      "another host, transfer it with petit-data export-readings and ingest-readings."})
    return {"status": "has_observations" if readings else "no_saved_observations",
            "planet_cards": cards, "market_views": market,
            "web_check_in_observed_at": web["observed_at"] if web else None, "local_refresh": book.refresh_status(),
            "local_browser_profile_present": browser, "sdk_connection_configured": sdk,
            "refresh_options": refresh,
            "coverage": "Saved observations confirm previous reads. A new source read is required to confirm a sign-in still works."}
