"""Read Petit Planet's HoYoLAB web check-in calendar and optional account status."""

import asyncio
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import genshin
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool

from . import account

EVENT_ID = "e202611201450041"
PAGE = ("https://act.hoyolab.com/planet/mx-community/signin/index.html"
        f"#/pages/index?act_id={EVENT_ID}&biz=planet")
INFO = "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info"
# Leave time for browser startup and the fallback within a 25-second agent refresh.
EVENT_TIMEOUT_MS = 8000
LOGIN_ACTION = ("Sign back in to HoYoLAB on the collector. Use its reconnect launcher or run petit-connect "
                "--planet-card --state-dir PATH with its existing private state directory, then refresh web_check_in. "
                "On Linux, open the check-in page directly with petit-connect --web-check-in --state-dir PATH "
                "--sign-in-browser /usr/bin/google-chrome (or the installed Chrome path). Close Chrome before "
                "refreshing. The saved count may be out of date.")


class AccountReading(BaseModel):
    """Only these account-level display facts travel with a private player readings packet."""

    model_config = ConfigDict(extra="forbid")
    observed_at: AwareDatetime
    checked_in: StrictBool
    days_claimed: int = Field(strict=True, ge=0, le=2**63 - 1)


def saved(db) -> dict | None:
    row = db.execute("SELECT observed_at,checked_in,days_claimed FROM web_check_in WHERE slot=1").fetchone()
    return {**dict(row), "checked_in": bool(row["checked_in"])} if row else None


def remember(db, record: dict) -> int:
    reading = AccountReading.model_validate(record)
    at = reading.observed_at.astimezone(UTC).isoformat(timespec="microseconds")
    previous = saved(db)
    if previous and previous["observed_at"] == at:
        if (previous["checked_in"], previous["days_claimed"]) != (reading.checked_in, reading.days_claimed):
            raise ValueError("Conflicting web check-in readings for the same observation time.")
        return 0
    update = db.execute("""INSERT INTO web_check_in VALUES (1,?,?,?) ON CONFLICT(slot) DO UPDATE SET
        observed_at=excluded.observed_at, checked_in=excluded.checked_in, days_claimed=excluded.days_claimed
        WHERE excluded.observed_at > web_check_in.observed_at""", (at, reading.checked_in, reading.days_claimed))
    return update.rowcount


def personal_info_response(response) -> bool:
    url = urlsplit(response.url)
    return (response.request.method == "GET" and url._replace(query="", fragment="").geturl() == INFO
            and parse_qs(url.query).get("act_id") == [EVENT_ID])


def today_from_page(envelope) -> dict:
    """Personal status requires a successful, typed response specific to this game's event."""
    if not isinstance(envelope, dict) or type(envelope.get("retcode")) is not int:
        return {"status": "source_schema_changed", "today": None}
    if envelope["retcode"] != 0:
        return {"status": "sign_in_required" if envelope["retcode"] == -100 else "personal_read_unavailable", "today": None}
    data = envelope.get("data")
    if not isinstance(data, dict) or type(data.get("is_sign")) is not bool:
        return {"status": "source_schema_changed", "today": None}
    if type(data.get("total_sign_day")) is not int or not 0 <= data["total_sign_day"] < 2**63:
        return {"status": "source_schema_changed", "today": None}
    return {"status": "ok", "today": {"checked_in": data["is_sign"], "days_claimed": data["total_sign_day"]}}


async def event_status(page, timeout_error) -> dict:
    """Prefer the event's own response, then ask only for status if no reply arrived."""
    timeout_ms = EVENT_TIMEOUT_MS
    try:
        async with page.expect_response(personal_info_response, timeout=timeout_ms) as found:
            await page.goto(PAGE, wait_until="domcontentloaded", timeout=timeout_ms)
        response = await found.value
    except timeout_error:
        # The event shell sometimes renders without requesting personal data, and on a slow
        # computer or network it may not have opened yet. Stay in the same browser profile and
        # never follow a redirect to another host or action.
        opened = urlsplit(page.url).scheme in {"http", "https"}
        if opened and page.url.split("#")[0] != PAGE.split("#")[0]:
            raise
        response = await page.request.get(
            INFO, params={"act_id": EVENT_ID, "lang": "en-us"},
            headers={"x-rpc-signgame": "hyg"}, max_redirects=0, timeout=timeout_ms,
        )
    if response.status == 401:
        return {"status": "sign_in_required", "today": None}
    if response.status != 200:
        return {"status": "personal_read_unavailable", "today": None}
    return today_from_page(await response.json())


async def browser_status(directory: Path, channel: str, *, fixture=None) -> dict:
    """Read account status in the dedicated profile without submitting a reward claim."""
    source = {"source": "HoYoLAB Petit Planet web check-in", "page": PAGE, "today": None}
    if not (directory / "browser").is_dir():
        return {**source, "status": "not_connected", "action": "Sign in through the dedicated Planet Card collector."}
    try:
        from playwright.async_api import Error, TimeoutError as BrowserTimeout, async_playwright
    except ImportError:
        return {**source, "status": "browser_extra_required", "action": "Install the browser extra on the collector host."}
    from .connect import CollectorBrowserError, open_profile

    async def read_only(route):
        if route.request.method in {"GET", "HEAD", "OPTIONS"}:
            await route.fallback()
        else:
            await route.abort()

    try:
        async with async_playwright() as driver:
            async with open_profile(driver, directory, channel, headless=True, block_workers=True) as context:
                page = context.pages[0] if context.pages else await context.new_page()
                if fixture:
                    await fixture(page)
                await context.route("**/*", read_only)
                reading = await event_status(page, BrowserTimeout)
                if reading["status"] == "sign_in_required":
                    reading["action"] = LOGIN_ACTION
                return {**source, **reading, "observed_at": account.now()}
    except CollectorBrowserError as error:
        return {**source, "status": error.status, "action": str(error)}
    except BrowserTimeout:
        return {**source, "status": "no_personal_reading", "action": "Check the dedicated HoYoLAB sign-in on this host."}
    except (Error, OSError):
        return {**source, "status": "browser_unavailable", "action": "Retry the web check-in reader on the collector host."}
    except ValueError:
        return {**source, "status": "source_schema_changed"}


def next_reward(calendar: list[dict] | None, today: dict | None, days_claimed: int | None,
                saved_count: dict | None = None) -> dict:
    """Prefer a player scenario, then live status, then a dated same-month estimate."""
    if days_claimed is not None:
        source = "player"
    elif today is not None:
        days_claimed = today["days_claimed"]
        source = "live_status"
    elif saved_count is not None:
        days_claimed = saved_count["days_claimed"]
        source = "saved_browser"
    else:
        return {"status": "needs_count" if calendar else "calendar_unavailable"}
    basis = {"days_claimed": days_claimed, "count_source": source}
    if source == "saved_browser":
        basis.update(count_observed_at=saved_count["observed_at"], estimate=True)
    if not calendar:
        return {**basis, "status": "calendar_unavailable"}
    if not 0 <= days_claimed <= len(calendar):
        return {**basis, "status": "check_count"}
    if days_claimed == len(calendar):
        return {**basis, "status": "sequence_complete"}
    return {**basis, "status": "next_in_sequence", "reward": calendar[days_claimed]}


def reward_target(calendar: list[dict] | None, name: str, next_step: dict) -> dict:
    """Find a named reward using the same count and provenance as the next ordinary claim."""
    name = name.strip()
    basis = {key: value for key, value in next_step.items() if key not in {"status", "reward"}}
    result = {"name": name, **basis}
    if not calendar:
        return {**result, "status": "calendar_unavailable"}
    if next_step["status"] == "check_count":
        return {**result, "status": "check_count"}
    matches = [item for item in calendar if item["name"].casefold() == name.casefold()]
    if not matches:
        return {**result, "status": "not_listed"}
    count = basis.get("days_claimed")
    if count is None:
        return {**result, "status": "first_appearance", "reward": matches[0]}
    match = next((item for item in matches if item["claim_number"] > count), None)
    if match is None:
        return {**result, "status": "none_remaining"}
    return {**result, "status": "upcoming", "reward": match, "check_ins_needed": match["claim_number"] - count}


class CalendarReward(BaseModel):
    name: str
    amount: int = Field(alias="cnt", ge=0)


class MonthlyCalendar(BaseModel):
    month: int | None = Field(default=None, ge=1, le=12)
    awards: list[CalendarReward]


async def monthly_calendar() -> MonthlyCalendar:
    """Read the same public event as the SDK helper while retaining its month."""
    client = genshin.Client(game=genshin.Game.PETIT_PLANET)
    # A stalled connection can succeed on the next request. Leave time within
    # account.read's deadline for one retry of this public, read-only request.
    try:
        async with asyncio.timeout(8):
            data = await client.request_daily_reward("home")
    except TimeoutError:
        data = await client.request_daily_reward("home")
    return MonthlyCalendar.model_validate(data)


def matches_month(saved_at: str, calendar_at: str, month: int | None) -> bool:
    """Avoid assuming a reset zone when the saved reading could belong to either month."""
    saved_time = datetime.fromisoformat(saved_at).astimezone(UTC)
    current = datetime.fromisoformat(calendar_at).astimezone(UTC)
    if not month or saved_time > current:
        return False
    earliest = saved_time - timedelta(hours=12)
    latest = saved_time + timedelta(hours=14)
    return earliest.month == latest.month == month == current.month and earliest.year == latest.year == current.year


async def overview(client, history_limit: int, days_claimed: int | None = None, *, browser: dict | None = None,
                   reward: str | None = None) -> dict:
    """Keep the public calendar available when the account session is absent or expired."""
    tasks = {"calendar": account.read(monthly_calendar())}
    if client:
        tasks["today"] = account.read(client.get_reward_info())
        if history_limit:
            tasks["history"] = account.read(client.claimed_rewards(limit=history_limit))
    sections = dict(zip(tasks, await asyncio.gather(*tasks.values()), strict=True))
    calendar_status, monthly = sections["calendar"]
    observed_at = account.now()
    month = monthly.month if monthly else None
    saved_count = browser if browser and matches_month(browser["observed_at"], observed_at, month) else None
    today_status, today = sections.get("today", ("not_connected", None))
    history_status, claimed = sections.get("history", ("not_connected" if history_limit else "not_requested", None))
    statuses = [status for status, _ in sections.values()]
    status = "ok" if all(s == "ok" for s in statuses) else "partial" if "ok" in statuses else "unavailable"
    calendar = [{"claim_number": index, "name": item.name, "amount": item.amount}
                for index, item in enumerate(monthly.awards, 1)] if monthly else None
    current = {"checked_in": today.signed_in, "days_claimed": today.claimed_rewards} if today is not None else None
    next_step = next_reward(calendar, current, days_claimed, saved_count)
    return {"status": status, "source": "HoYoLAB Petit Planet web check-in", "page": PAGE,
            "observed_at": observed_at, "calendar_status": calendar_status, "calendar_month": month,
            "calendar": calendar, "next_reward": next_step,
            **({"reward_target": reward_target(calendar, reward, next_step)} if reward and reward.strip() else {}),
            "today_status": today_status, "today": current,
            "history_status": history_status,
            "history": [{"name": item.name, "amount": item.amount, "claimed_at": item.time.isoformat()}
                        for item in claimed] if claimed is not None else None,
            "coverage": "The next reward follows the monthly web sequence. Its position does not show whether "
                        "you can claim it today. In-game daily tasks have separate progress."}
