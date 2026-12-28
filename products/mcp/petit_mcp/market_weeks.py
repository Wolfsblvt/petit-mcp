"""Say when the published Greenmarket calendar features a crop, so "sell now or wait?" has a real answer.

The calendar names crops and weeks. It holds no bids, so a featured week is a chance to compare, never a promised price.
"""

import re
from datetime import UTC, datetime, timedelta, timezone

from . import catalogue
from .before_reset import PRICE_UPDATE_HOURS, REGIONS, RESET_GUIDE, SERVER_OFFSETS, next_wall_time

REFERENCE = catalogue.SOURCE + "/guides/how-to-grow-dreamcrown-crops"
MEANING = ("The Greenmarket buys featured crops in bulk. The community guide puts its bids between half and double the normal "
           "price, and each planet pays differently. A featured week is a good time to compare bids, not a promised better price. "
           "Glenn's shop does not buy a crop while today's Greenmarket is buying it. The guide describes Dreamcrown crops this way too. "
           "Check other grades on the board.")
GRADE = re.compile(r"^(?:plump|strange|stunted|dreamcrown|[a-z]+-crown)-")
CLOCKS = {region: timezone(timedelta(hours=SERVER_OFFSETS[server])) for server, region in REGIONS.items()}


def price_updates(now: datetime | None = None) -> dict:
    """When today's crop prices give way to new ones. Servers sharing a clock share a line."""
    current = now or datetime.now(UTC)
    zones: dict[int, list[str]] = {}
    for server in REGIONS:
        zones.setdefault(SERVER_OFFSETS[server], []).append(server)
    return {"price_updates": {
        "server_time": [f"{hour:02}:00" for hour in PRICE_UPDATE_HOURS],
        "next_utc": {", ".join(servers): next_wall_time(current.astimezone(timezone(timedelta(hours=offset))), PRICE_UPDATE_HOURS)
                     .astimezone(UTC).isoformat() for offset, servers in zones.items()},
        "meaning": "The community guide says Greenmarket crop prices change at these times each day, and Glenn pays the current one. "
                   "To keep a price, sell before the next change. Shop stock changes at 06:00 server time. "
                   "Ask which server the player is on if you don't know it.",
        "reference": RESET_GUIDE}}


async def featured(crops: dict[str, list[str]], region: str | None = None, now: datetime | None = None) -> dict:
    """Find each crop's current and next featured week. crops maps a label to names in any language or catalogue slugs.

    The whole calendar is read and compared here, so the source never learns which crops a player holds."""
    lookup = await catalogue.fetch("/datasets/calendar")
    raw = lookup.get("data")
    weeks = raw.get("market") if lookup["status"] == "ok" and isinstance(raw, dict) else None
    if not isinstance(weeks, list):
        return {}
    clock = CLOCKS.get(region or "", UTC)
    today = (now or datetime.now(UTC)).astimezone(clock).replace(tzinfo=None)
    try:
        dated = sorted(((datetime.fromisoformat(week["start"]), datetime.fromisoformat(week["end"]),
                         {catalogue.name_key(name) for group in week["groups"] for crop in group["crops"]
                          for name in crop.values() if isinstance(name, str)}) for week in weeks), key=lambda row: row[:2])
    except (AttributeError, KeyError, TypeError, ValueError):
        return {}
    rows = []
    for label, names in crops.items():
        keys = {catalogue.name_key(form) for name in names if name
                for form in (name, *catalogue.singular_forms(name), GRADE.sub("", name.strip().casefold().replace(" ", "-")))}
        listed = [(start, end) for start, end, featured_names in dated if end >= today and keys & featured_names]
        if not listed:
            continue
        row: dict = {"crop": label}
        if listed[0][0] <= today:
            row["featured_now_until"] = listed.pop(0)[1].isoformat()
        if listed:
            start, end = listed[0]
            row["next_featured"] = {"start": start.isoformat(), "end": end.isoformat(), "days_away": (start.date() - today.date()).days}
        rows.append(row)
    if not rows:
        return {}
    rows.sort(key=lambda row: ("featured_now_until" not in row, row.get("next_featured", {}).get("days_away", 0), row["crop"]))
    return {"greenmarket_weeks": {
        "crops": rows, "meaning": MEANING, "reference": REFERENCE, "calendar_url": catalogue.SOURCE + "/calendar",
        "times": "Game server wall time." if region in CLOCKS else "Game server wall time, compared with today in UTC. Check the game date near a changeover."}}
