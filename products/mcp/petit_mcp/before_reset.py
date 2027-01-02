"""Rank a player's pre-reset actions from separate game, seasonal and market clocks."""

import asyncio
from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta, timezone
from typing import Literal
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import AwareDatetime, BaseModel, ConfigDict, StrictBool, field_validator

from . import bag_names, catalogue, daily_tasks, snowfall, visits
from .harvest import (ConflictingHarvest, HarvestStack, harvest_sale, harvest_suggestion, include_recorded_harvest,
                      include_visit_crafts, planet_bag_sale, visit_crafts)
from .ingredients import BagCounts, BagSource, ItemCount, PlanetRole
from .market import SaleTravel, period, unix_seconds
from .planning import goals_for_planet

RESET_GUIDE = "https://miracleparade.com/guides/daily-reset-time"
SNOWMAN_GUIDE = "https://tooltip.gg/petit-planet/guides/snowman/"
SNOWMAN_CLEANUP_GUIDE = "https://allthings.how/petit-planet-snowman/"
REFERENCE_CHECKED_ON = "2026-12-26"
GameServer = Literal["america", "europe", "asia", "tw_hk_mo", "heart_of_luca"]
SERVER_OFFSETS = {"america": -5, "europe": 1, "asia": 8, "tw_hk_mo": 8, "heart_of_luca": 8}
# HoYoLAB region IDs, as collector readings record them for each game server.
REGIONS: dict[str, str] = {"america": "os_usa", "europe": "os_euro", "asia": "os_asia", "tw_hk_mo": "os_cht"}
RESET_HOUR = 6
PRICE_UPDATE_HOURS = (12, 20)  # The reset guide lists these two; 06:00 changes shop stock and daily limits.
DAILY_SNOWMEN = 3
PLACED_SNOWMEN = 8
VISITS_SHOWN = 5
AFTER_RESET = "after the next reset. Today's gifts no longer count then. Bring these once it has passed."
DAY = timedelta(days=1)


class ClockReport(BaseModel):
    """The selected game server and the player's local clock for displaying deadlines."""

    model_config = ConfigDict(extra="forbid")
    game_server: GameServer | None = None
    local_timezone: str = "UTC"
    next_reset_at: AwareDatetime | None = None
    game_date: date | None = None

    @property
    def display_clock(self) -> str:
        """Name the fallback clock when the player's time zone was omitted."""
        return self.local_timezone if "local_timezone" in self.model_fields_set else "UTC (player time zone unknown)"

    @field_validator("local_timezone")
    @classmethod
    def known_timezone(cls, value: str) -> str:
        try:
            ZoneInfo(value)
        except (ValueError, ZoneInfoNotFoundError) as error:
            raise ValueError("Use an IANA time zone such as Europe/Berlin or UTC.") from error
        return value


class SnowReport(BaseModel):
    """The snow on the player's planet, today's builds, and available placement space."""

    model_config = ConfigDict(extra="forbid")
    source: BagSource = "player_report"
    observed_at: AwareDatetime | None = None
    snow_on_ground: StrictBool | None = None
    building_unlocked: StrictBool | None = None
    built_this_game_day: ItemCount | None = None
    snowmen_placed: ItemCount | None = None
    free_placements: ItemCount | None = None


@dataclass(frozen=True)
class VisitClock:
    now: datetime
    local_zone: ZoneInfo
    server_zone: timezone | None
    reset: datetime | None
    reset_basis: str

    @classmethod
    def from_report(cls, report: ClockReport, now: datetime) -> "VisitClock":
        zone = timezone(timedelta(hours=SERVER_OFFSETS[report.game_server])) if report.game_server else None
        reset, basis = None, "unknown"
        if report.next_reset_at is not None and now < report.next_reset_at <= now + DAY:
            reset, basis = report.next_reset_at.astimezone(UTC), "player_report"
        elif zone is not None:
            game_now = now.astimezone(zone)
            reset = next_wall_time(game_now, (RESET_HOUR,)).astimezone(UTC)
            basis = "published_server_schedule"
        return cls(now, ZoneInfo(report.local_timezone), zone, reset, basis)

    @property
    def day_start(self) -> datetime | None:
        return self.reset - DAY if self.reset else None

    def local(self, instant: datetime | None) -> str | None:
        return instant.astimezone(self.local_zone).isoformat() if instant else None

    def reset_evidence(self, report: ClockReport) -> dict:
        """Describe which reset set the game-day boundary."""
        return {"game_server": report.game_server, "basis": self.reset_basis, "reference": RESET_GUIDE,
                "reference_checked_on": REFERENCE_CHECKED_ON, "next_local": self.local(self.reset),
                "display_clock": report.display_clock,
                "seconds_until_reset": int((self.reset - self.now).total_seconds()) if self.reset else None,
                "game_day_started_local": self.local(self.day_start), "reported_next_reset_at": report.next_reset_at,
                "reported_reset_used": self.reset_basis == "player_report" if report.next_reset_at else None,
                "now_local": self.local(self.now), **({"in_words": words} if (words := self.game_day_in_words()) else {})}

    def game_day_in_words(self) -> str | None:
        """Say where the current moment falls, so an answer never guesses whether today's reset has passed."""
        if self.reset is None:
            return None
        now, start, end = (instant.astimezone(self.local_zone) for instant in (self.now, self.day_start, self.reset))
        hours, minutes = divmod(int((self.reset - self.now).total_seconds()) // 60, 60)
        return (f"It is {now:%a %d %b %H:%M} ({self.local_zone.key}). This game day began {start:%a %d %b %H:%M} and the next reset is "
                f"{end:%a %d %b %H:%M}, in {hours} h {minutes} min. Gifts, cooks and daily caps reported since it began still count for today.")


def clock_for(report: ClockReport | None, server: str | None) -> ClockReport | None:
    """A chosen planet already says which game server it lives on. What the player reported about the clock wins."""
    home = next((name for name, region in REGIONS.items() if server in (name, region)), None)
    if home is None or (report is not None and report.game_server is not None):
        return report
    return (report or ClockReport()).model_copy(update={"game_server": home})


def unchosen(choice: dict) -> dict:
    return {"planets": choice["planets"], "planet_choice": "Several planets have saved records and none was used. "
            "Ask which one, then call again with planet to use its game server, task board and bag."}


def gift_round_timing(report: ClockReport | None, gifted_since: datetime | None, visits_since: datetime | None,
                      *, for_tomorrow: bool = False) -> tuple[datetime | None, dict]:
    """Derive a gift cutoff from the game clock when requested, leaving explicit rounds intact."""
    if for_tomorrow and (gifted_since is not None or visits_since is not None):
        raise ValueError("Choose for_tomorrow or an explicit round start.")
    if report is None:
        return gifted_since, {"planned_for": {"round": AFTER_RESET}} if for_tomorrow else {}
    if gifted_since is not None or visits_since is not None:
        raise ValueError("Choose a game clock or an explicit round start.")
    clock = VisitClock.from_report(report, datetime.now(UTC))
    if clock.day_start is None:
        raise ValueError("Choose the game server or give the next reset time shown in game with its time zone offset.")
    evidence = {"gift_reset": clock.reset_evidence(report)}
    if for_tomorrow:
        return clock.reset, {**evidence, "planned_for": {"round": AFTER_RESET, "starts_local": clock.local(clock.reset)}}
    return clock.day_start, evidence


def next_wall_time(game_now: datetime, hours: tuple[int, ...]) -> datetime:
    """Game servers use fixed UTC offsets. At a boundary, advance to the following slot."""
    for hour in hours:
        candidate = datetime.combine(game_now.date(), time(hour), game_now.tzinfo)
        if game_now < candidate:
            return candidate
    return datetime.combine(game_now.date() + DAY, time(hours[0]), game_now.tzinfo)


def window_instant(value: str, server_zone: timezone) -> datetime:
    moment = datetime.fromisoformat(value)
    return moment if moment.tzinfo else moment.replace(tzinfo=server_zone)


async def rotation(clock: VisitClock, report: ClockReport, language: str) -> dict:
    """Use the game clock for calendar intervals. Keep the published rotation separate from quotes."""
    game_now = clock.now.astimezone(clock.server_zone) if clock.server_zone else None
    starting = game_now.date() if game_now else report.game_date
    if starting is None:
        return {"status": "needs_game_server_or_date", "calendar_url": catalogue.SOURCE + "/calendar"}
    calendar = await catalogue.game_calendar(starting, 3, language)
    if game_now is None:
        return calendar
    if calendar["status"] != "ok":
        return calendar
    active, upcoming = None, None
    for row in calendar["market"]:
        start = window_instant(row["start"], clock.server_zone)
        end = window_instant(row["end"], clock.server_zone) + timedelta(seconds=1)
        converted = {**row, "starts_local": clock.local(start), "ends_exclusive_local": clock.local(end)}
        if start <= game_now < end:
            active = converted
        elif game_now < start and upcoming is None:
            upcoming = converted
    return {**calendar, "current_rotation": active, "next_rotation": upcoming}


def snow_opportunity(report: SnowReport, clock: VisitClock) -> tuple[dict, str | None]:
    """A space on the planet is separate from permission to build again today."""
    evidence = {"player_report": report.model_dump(mode="json", exclude_none=True),
                "listed_daily_build_limit": DAILY_SNOWMEN, "listed_placement_limit": PLACED_SNOWMEN,
                "reference": SNOWMAN_GUIDE, "cleanup_reference": SNOWMAN_CLEANUP_GUIDE,
                "reference_checked_on": REFERENCE_CHECKED_ON}
    seen = report.observed_at
    current = (report.source == "player_report" if seen is None else
               clock.day_start is not None and clock.day_start <= seen <= clock.now)
    if not current:
        return {**evidence, "status": "needs_current_report"}, "Check today's snow, builds and free spaces on your planet."
    built = report.built_this_game_day
    left = max(0, DAILY_SNOWMEN - built) if built is not None else None
    # Open ground can be plentiful even when the planet has reached its placement limit.
    placed = report.snowmen_placed
    free = report.free_placements
    basis = "player_report" if free is not None else "unknown"
    if placed is not None:
        capacity = PLACED_SNOWMEN - placed
        if capacity < 0:
            free, basis = None, "unknown"
        elif free is None or capacity < free:
            free, basis = capacity, "published_cap_and_player_count"
    evidence.update(remaining_builds_today=left, free_placements=free, placement_basis=basis)
    if left == 0:
        return {**evidence, "status": "daily_limit_reached", "possible_pure_snowflakes": 0}, None
    if report.snow_on_ground is False:
        return {**evidence, "status": "no_snow_reported", "possible_pure_snowflakes": 0}, None
    if report.building_unlocked is False:
        return {**evidence, "status": "needs_unlock"}, "Talk to Mobai about the snow before trying to build."
    if left is None or report.snow_on_ground is None or (built == 0 and report.building_unlocked is None):
        return {**evidence, "status": "needs_conditions"}, "Check the snow, Mobai's unlock and how many snowmen you made today."
    if free is None:
        if placed is not None and placed > PLACED_SNOWMEN:
            return {**evidence, "status": "needs_placement_check"}, "Recount the snowmen on your planet. The guide lists a limit of eight at once."
        return {**evidence, "status": "needs_placement_check"}, "Check the open snowy space and how many snowmen you can place."
    possible = min(left, free)
    if not possible:
        return {**evidence, "status": "placement_full", "possible_pure_snowflakes": 0}, (
            "There are still builds available today. If you want another Pure Snowflake, make room only if you "
            "are willing to lose an old snowman. Cleaning up a snowman never restores a used build."
        )
    label = "snowman" if possible == 1 else "snowmen"
    return {**evidence, "status": "possible", "possible_pure_snowflakes": possible}, (
        f"Try building up to {possible} small {label} for Pure Snowflakes. Check that the open ground is snowy."
    )


def without_snowfall_rewards(task: dict) -> dict:
    """Keep the matched task and omit rewards from the inactive season."""
    return {key: value for key, value in task.items() if key not in {"snowfall_archiboos", "listed_rewards"}}


async def footprints_opportunity(checklist: daily_tasks.Checklist, clock: VisitClock, language: str) -> dict:
    """Keep the open daily tasks useful and count Archiboos only during Snowfall."""
    boards = daily_tasks.FOOTPRINT_BOARDS
    season_active = snowfall.START <= clock.now < snowfall.END
    report = await daily_tasks.plan(checklist, language, now=clock.now, game_day_start=clock.day_start)
    activities = []
    for group in report.get("activities", []):
        tasks = [task for task in group["tasks"] if task["board"] in boards]
        if not season_active:
            tasks = [without_snowfall_rewards(task) for task in tasks]
        if tasks:
            activities.append({"action": tasks[0]["action"], "tasks": tasks,
                               **({"any_dish_counts": True} if group.get("any_dish_counts") else {})})
    # A dated checklist needs a game-day boundary to establish it still belongs to this reset.
    clock_needed = clock.day_start is None and (
        checklist.source == "screenshot" or checklist.observed_at is not None
        or any(task.confirmed_at is not None for task in checklist.tasks if task.board in boards)
    )
    unresolved = [row for row in report.get("unresolved", []) if row["board"] in boards]
    answer = {"status": "check_game_day" if clock_needed else report["status"],
              "checklist_observation": report["checklist_observation"],
              "activities": [] if clock_needed else activities, "unresolved": unresolved}
    if season_active:
        answer.update(official_notice=snowfall.NOTICE,
                      potential_archiboos=(sum(task.get("snowfall_archiboos", 0) for group in activities for task in group["tasks"])
                                          if not clock_needed and report["status"] == "ok" else None))
    else:
        answer["unresolved"] = [{**row, "choices": [without_snowfall_rewards(choice) for choice in row["choices"]]}
                                for row in unresolved]
    return answer


def footprints_at_stake(footprints: dict) -> list[dict]:
    """Keep previously open counters useful as checks, without counting their rewards as available."""
    known = [{"task": task["title"], "listed_rewards": task.get("listed_rewards", [])}
             for group in footprints["activities"] for task in group["tasks"]]
    stale = []
    for row in footprints["unresolved"]:
        if row["status"] != "needs_confirmation" or row.get("done") is not False:
            continue
        choices = row["choices"]
        stale.append({"task": row["title"], "needs_recheck": True,
                      "listed_rewards": choices[0].get("listed_rewards", []) if len(choices) == 1 else []})
    return known + stale


def market_travel(shop: dict, board: dict, *, home_only: bool) -> tuple[SaleTravel, str | None]:
    """Choose whether a saved crop board has enough current evidence to support away bids."""
    paired = bool(shop.get("visit")) and shop["visit"] == board.get("visit")
    display = period(board, "entries")
    if not home_only and paired and display.get("observation_pending"):
        return SaleTravel(home_only=True), "board_observation_pending"
    expires = display.get("period_expired")
    travel = SaleTravel(home_only=home_only or not paired or expires is not False)
    limitation = None
    if travel.home_only and not home_only:
        limitation = "board_expired" if expires else "board_expiry_unknown" if paired else "paired_board_needed"
    return travel, limitation


def market_comparison(harvest: list[HarvestStack], shop: dict, board: dict, *, home_only: bool) -> dict:
    """Use the existing harvest comparison. Away bids need an explicit, still-current board expiry."""
    travel, limitation = market_travel(shop, board, home_only=home_only)
    comparison = harvest_sale(shop, board, harvest, 1, travel=travel)
    return {**comparison, "buyer_comparison_status": limitation} if limitation else comparison


def recorded_market(bag: dict, limitation: str | None) -> dict:
    """Keep the saved bag's sale scope and outstanding checks in the deadline order."""
    future_harvest = [row["item_id"] for row in bag.get("future_counts", [])
                      if row["quantity"] > 0 and row["item_id"].startswith(("crop.", "forage."))]
    recount = [row["name"] for row in bag.get("stacks", []) if row["status"] == "recount_needed"]
    checks = []
    if recount:
        checks.append(f"Recount {', '.join(recount)} after the reported gift before selling those crops.")
    if future_harvest:
        checks.append(f"Check {', '.join(future_harvest)} again. The saved counts are dated after this plan.")
    quote = bag.get("home_estimate") or bag.get("sale")
    if quote:
        comparison = {**quote, "saved_bag_note": " ".join(["The quote uses your dated counts after reserves.", *checks])}
        if limitation:
            comparison["buyer_comparison_status"] = limitation
        return comparison
    advice, = include_recorded_harvest([], bag)
    if bag["status"] != "check_recipe_before_sale" and checks:
        return {"status": "needs_bag_recount", "action": " ".join(checks)}
    return {"status": bag["status"], "action": advice["action"]}


async def saved_harvest(planet: PlanetRole, records: list[dict], goals: list[dict], reports: visits.GiftReports,
                        shop: dict, board: dict, *, keep: BagCounts | None, gift_reserves: BagCounts | None,
                        home_only: bool, language: str, now: datetime) -> tuple[dict, dict]:
    """Produce one reserve calculation and its deadline-ready quote from a selected planet's records."""
    role = planet.model_dump()
    records, names = await bag_names.labelled(records, language)
    active = goals_for_planet(goals, planet.uid, planet.server, [role])
    linked = {goal["id"]: goal["crafts"] for goal in active if goal.get("crafts")}
    try:
        batches, choices = visit_crafts(active, [], None, linked, list(linked))
    except ConflictingHarvest as conflict:
        check = {"status": "review_recipe_reserves", "action": str(conflict)}
        return {**check, "role": role}, check
    travel, limitation = market_travel(shop, board, home_only=home_only)
    bag = await planet_bag_sale(records, role, shop, board, keep, batches, language, 1, travel=travel,
                               gift_times=reports, stock_as_of=now, gift_reserves=gift_reserves)
    include_visit_crafts(bag, choices, None)
    if names:
        bag["bag_names"] = names
    return bag, recorded_market(bag, limitation)


def trade_opportunity(comparison: dict, clock: VisitClock) -> tuple[dict, str, datetime | None]:
    """Name usable proceeds only while the matching quote has a current deadline."""
    if comparison["status"] != "compared":
        warnings = comparison.get("refresh_warnings", {}).get("market", {})
        step = comparison.get("action") or warnings.get("action") or harvest_suggestion(comparison)["action"]
        return comparison, step, None
    bag_note = comparison.get("saved_bag_note")
    suggestion = harvest_suggestion(comparison, recorded_surplus=bag_note is not None)
    unix_deadline = unix_seconds(suggestion.get("expires_unix"))
    try:
        expires = datetime.fromtimestamp(unix_deadline, UTC) if unix_deadline else None
    except (OverflowError, OSError, ValueError):
        expires = None
    if expires is None or expires <= clock.now:
        return {"status": "needs_fresh_prices", "last_quote_expired_or_undated": True}, (
            "Refresh your market before using the displayed price."
        ), None
    step = suggestion["action"] + " " + suggestion["reason"]
    if comparison.get("buyer_comparison_status") == "board_observation_pending":
        step += " Check the board observation time before comparing buyers."
    if bag_note:
        step += " " + bag_note
    return {**comparison, "quote_expires_local": clock.local(expires)}, step, expires


def neighbor_visits(route: dict, clock: VisitClock) -> tuple[dict, str | None]:
    """Name the Neighbors with no gift reported since the last reset. A gift day that spans it needs a check."""
    pending = [stop["name"] for stop in route["suggestions"] if "gift_timing_uncertain" not in stop]
    uncertain = [stop["name"] for stop in route["suggestions"] if "gift_timing_uncertain" in stop]
    answer = {"no_gift_reported": pending, "check_earlier_gift": uncertain,
              "already_gifted_count": route.get("already_gifted_count", 0), "candidate_source": route["candidate_source"],
              "roster_observed_at": route["roster_observed_at"], "since_local": clock.local(clock.day_start),
              "coverage": "Dated names and gift reports. Presence and today's gift eligibility need an in-game check."}

    def listed(names: list[str]) -> str:
        shown = names[:VISITS_SHOWN]
        return ", ".join(shown) + (f" and {len(names) - len(shown)} more" if len(names) > len(shown) else "")

    if pending:
        return answer, (f"Visit {listed(pending)}. No gift is reported since the last reset. "
                        "Check who is around and still takes a gift, then plan the gift round to choose what to pack.")
    if uncertain:
        return answer, f"Check whether {listed(uncertain)} still takes a gift today. The earlier gift has only a date."
    return answer, None


async def plan(clock_report: ClockReport, minutes: int | None, snow: SnowReport | None,
               checklist: daily_tasks.Checklist | None, comparison: dict | None, language: str, *,
               return_at: datetime | None = None, now: datetime | None = None, recorded_harvest: dict | None = None,
               neighbor_route: dict | None = None, kitchen: dict | None = None) -> dict:
    """Build one short action order and retain the evidence behind each kind of deadline.

    A kitchen (role, recipe states, cooking reports, records and gift reports) lets an open cooking Footprint
    name a learned dish from the stock left after the saved plan's reserves."""
    clock = VisitClock.from_report(clock_report, now or datetime.now(UTC))
    if return_at is not None and return_at.tzinfo is None:
        raise ValueError("Give the return time with a time zone offset.")
    if return_at is not None and return_at <= clock.now:
        raise ValueError("Choose a return time in the future.")
    if checklist is None:
        calendar, footprints = await rotation(clock, clock_report, language), None
    else:
        calendar, footprints = await asyncio.gather(rotation(clock, clock_report, language),
                                                   footprints_opportunity(checklist, clock, language))
    actions: list[tuple[str, str, datetime | None, bool]] = []
    answer = {"as_of_local": clock.local(clock.now), "local_timezone": clock_report.local_timezone,
              "minutes_available": minutes,
              "reset": clock.reset_evidence(clock_report),
              "featured_crop_rotation": calendar}
    if return_at is not None:
        answer["return_at_local"] = clock.local(return_at)
    if recorded_harvest is not None:
        answer["recorded_harvest"] = recorded_harvest
    activities = catalogue.event_activity_opportunities(clock.now, clock.server_zone, language, return_at)
    if clock.server_zone is None:
        if any(catalogue.event_activity_opportunities(clock.now, timezone(timedelta(hours=offset)), language)["activities"]
               for offset in set(SERVER_OFFSETS.values())):
            answer["event_activities"] = activities
    elif activities["activities"]:
        answer["event_activities"] = activities
        for activity in activities["activities"]:
            if activity["status"] != "open":
                continue
            status = "Auf deinem Spielserver geöffnet" if language == "deu" else "Open on your game server"
            step = f"{status} · {activity['name']} · {activity['published_time']} · {activity['action']}"
            deadline = window_instant(activity["ends_at_exclusive"], clock.server_zone).astimezone(UTC)
            actions.append(("event_activity", step, deadline, False))
    if clock.server_zone:
        next_refresh = next_wall_time(clock.now.astimezone(clock.server_zone), PRICE_UPDATE_HOURS)
        answer["next_listed_price_update_local"] = clock.local(next_refresh)
    if snow is not None:
        answer["snowmen"], step = snow_opportunity(snow, clock)
        if step:
            needs_check = answer["snowmen"]["status"] != "possible"
            actions.append(("snowmen", step, clock.reset, needs_check))
    if footprints is not None:
        seasonal = "potential_archiboos" in footprints
        answer["snowfall_footprints"] = footprints if seasonal else {"status": "season_inactive", "official_notice": snowfall.NOTICE}
        if not seasonal:
            answer["daily_footprints"] = footprints
        season_end = min(clock.reset or snowfall.END, snowfall.END) if seasonal else clock.reset
        if footprints["activities"]:
            cooking = next((group for group in footprints["activities"] if group.get("any_dish_counts")), None)
            if cooking is not None and kitchen is not None:
                # Imported here because the cooking planner reads this module's clock.
                from .cooking_progress import footprint_dish
                cooking["dish_to_cook"] = await footprint_dish(kitchen["role"], kitchen["states"], kitchen["cooking_reports"],
                                                               kitchen["records"], kitchen["gift_reports"], recorded_harvest,
                                                               clock, language)
            # A seasonal reward can expire before an ordinary task on the same board.
            rewarded = next((group for group in footprints["activities"]
                             if any(task.get("snowfall_archiboos", 0) > 0 for task in group["tasks"])), None)
            activity = rewarded or footprints["activities"][0]
            end = season_end if rewarded else clock.reset
            step = f"Do this confirmed open Footprint: {activity['action']}"
            if dish := activity.get("dish_to_cook"):
                step += f". {dish['action']}"
            if rewarded and end == snowfall.END:
                step += " The Snowfall reward closes at this deadline."
            actions.append(("footprints", step, end, False))
        elif footprints["status"] != "ok" or footprints["unresolved"]:
            actions.append(("footprints", "Recheck the open Footprints and their rewards in game.", season_end, True))
    if neighbor_route is not None and clock.reset is not None and neighbor_route["status"] == "planned":
        answer["neighbor_visits"], step = neighbor_visits(neighbor_route, clock)
        if step:
            actions.append(("visits", step, clock.reset, True))
    if comparison is not None:
        answer["harvest_bid"], step, expires = trade_opportunity(comparison, clock)
        for item, check in (recorded_harvest or {}).get("gift_reserve_checks", {}).items():
            if "recount" in check:
                step += f" {check['recount']['action']}"
            elif "shortfall" in check:
                step += f" Check gifts for {item}: {check['shortfall']} short on the last count."
            else:
                step += f" Check {item} before packing {check['requested']} for gifts. No count available for this visit."
        actions.append(("market", step, expires, expires is None))
    if clock.reset is None:
        actions.append(("reset", "Check your game server or give the next reset time shown in game.", None, True))
    elif (all(deadline is None for _, _, deadline, _ in actions)
          or (return_at is not None and clock.reset <= return_at
              and not any(kind in {"footprints", "snowmen"} and deadline == clock.reset and not needs_check
                          for kind, _, deadline, needs_check in actions))):
        # An undated check never replaces the reminder that the day itself ends.
        actions.append(("reset", "Check unfinished Daily Footprints and unclaimed daily rewards before reset.", clock.reset, True))
    ordered = sorted(actions, key=lambda row: (row[2] is None, row[2] or clock.now, row[3]))
    at_stake = footprints_at_stake(footprints) if footprints is not None else []
    answer["actions"] = [
        {"kind": kind, "action": action, "deadline_local": clock.local(deadline),
         **({"footprints_at_stake": at_stake,
             "board_observation": footprints["checklist_observation"]}
            if kind == "footprints" and at_stake else {}),
         "deadline_within_visit": (deadline <= clock.now + timedelta(minutes=minutes)
                                   if deadline and minutes is not None else None),
         **({"expires_before_return": clock.now < deadline <= return_at} if deadline and return_at else {})}
        for kind, action, deadline, _ in ordered
    ]
    answer["coverage"] = (f"Deadlines use {clock_report.display_clock}. Published rotation windows describe "
                          "featured crops. They do not predict prices. Use the actual observed bid and expiry to trade. "
                          "Task durations and in-game completion are unconfirmed.")
    return answer
