"""Public news, events and codes for a returning player, independent of saved readings."""

import asyncio
from datetime import date, datetime, timedelta
from typing import Annotated

from pydantic import Field

from . import catalogue, redeem_codes

AwayDays = Annotated[int, Field(ge=1, le=36500, description="Days away, e.g. 14 for two weeks. Includes game news.")]
DESCRIPTION = (
    "What did I miss? I'm back after two weeks. What should I do first? Pass away_days=14, or "
    "include_game=true with since for a dated visit or without it for recent news. Pass language and "
    "the current game_date if known. Lead with first_check, then explain announcements, ended and "
    "running events, deadlines and codes to try separately from the player's saved changes. "
    "Even without old readings, check the game. With saved_bag, plan the first session with "
    "what_should_i_do_next. Keep dates and offsets, check eligibility and claims in game. For my readings alone, "
    "omit away_days, game_date and include_game. Keep since for collection paging. "
    "Examples: Was habe ich in den letzten zwei Wochen verpasst? ¿Qué me perdí mientras no jugaba?"
)


def visit_start(since: datetime | None, away_days: int | None, now: datetime) -> datetime | None:
    """Keep the same comparison point for the player's readings and the public recap."""
    if since is not None and away_days is not None:
        raise ValueError("Give either the date of your last visit or the number of days away.")
    return now - timedelta(days=away_days) if away_days else since


async def _news(since: date | None, today: date, language: str) -> dict:
    # Even the query string must be identical for two players with different last visits.
    limit = catalogue.SEARCH_LIMIT
    result = await catalogue.fetch("/news", limit=limit)
    if result["status"] != "ok":
        return result
    raw = result.pop("data")
    if not isinstance(raw, list):
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    news = catalogue.announcement_list(result, raw, since, limit, language, through=today)
    if news["status"] == "ok":
        news["latest_page_limit"] = limit
        news["may_miss_older_notices"] = len(raw) >= limit
    return news


async def _events(since: date | None, today: date, language: str, now: datetime) -> dict:
    result = await catalogue.event_windows(language)
    if result["status"] != "ok":
        return result
    ended, running, ending_soon, check_in_game = [], [], [], []
    for event in result.pop("events"):
        start_time = datetime.fromisoformat(event["starts"])
        start = start_time.date()
        if start > today:
            continue
        if start == today and start_time.tzinfo and start_time > now:
            continue
        if not event["ends"]:
            check_in_game.append(event)
            continue
        end_time = datetime.fromisoformat(event["ends"])
        end = end_time.date()
        if end < today or (end == today and end_time.tzinfo and end_time <= now):
            if since and end >= since:
                ended.append(event)
        elif (end - today).days < 7:
            ending_soon.append(event)
        else:
            running.append(event)
    ended.sort(key=lambda event: event["ends"], reverse=True)
    for group in (ending_soon, running):
        group.sort(key=lambda event: event["ends"])
    return {**result, "ended_since_visit": ended, "ending_soon": ending_soon, "running": running,
            "check_in_game": check_in_game,
            "timing": "Ending soon includes today's closing dates and the next six game days. "
                      "Check today's openings and cutoffs against the game clock. Open-ended or "
                      "until-claimed listings require a personal check."}


def _first_check(events: dict, codes: dict, news: dict, now: datetime) -> dict:
    """Give an actual first stop without assuming a player can still claim anything."""
    expiring = [entry for entry in codes.get("entries", []) if entry["expires_at"]
                and datetime.fromisoformat(entry["expires_at"]) - now <= timedelta(days=1)]
    if expiring:
        code = min(expiring, key=lambda entry: datetime.fromisoformat(entry["expires_at"]))
        return {"action": "Check this code before it expires", "code": code["code"], "expires_at": code["expires_at"]}
    for group in ("ending_soon", "running", "check_in_game"):
        if entries := events.get(group):
            event = entries[0]
            return {"action": "Check the Event Center for eligibility and remaining rewards",
                    "name": event["name"], "ends": event["ends"]}
    if entries := codes.get("entries"):
        return {"action": "Try this code in game if you haven't used it", "code": entries[0]["code"]}
    if notices := news.get("announcements"):
        return {"action": "Read the latest official notice", "title": notices[0]["title"],
                "official_url": notices[0]["official_url"]}
    return {"action": "Check the in-game Event Center and mail for current deadlines and rewards."}


async def game(since: datetime | None, game_date: date | None, language: str, now: datetime) -> dict:
    """Use only the public language and fixed tables on the wire. Each section can fail independently."""
    today = game_date or (now.astimezone(since.tzinfo).date() if since else now.date())
    start = since.date() if since else None
    if start and start > today:
        raise ValueError("The last visit must be on or before the current game date.")
    news, events, codes = await asyncio.gather(
        _news(start, today, language), _events(start, today, language, now),
        redeem_codes.list_codes(None, False, language, at=now))
    return {"first_check": _first_check(events, codes, news, now),
            "since_date": start.isoformat() if start else None, "game_date": today.isoformat(),
            "date_basis": "player's game date" if game_date else "today in the visit offset, UTC if omitted",
            "announcements": news, "events": events, "codes_to_try": codes,
            "coverage": "Public listings only. Without a last visit date, news is recent and past events "
                        "are omitted. A code is a lead to try. Check participation and claims in game."}
