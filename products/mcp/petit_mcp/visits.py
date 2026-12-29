"""Use dated, player-reported visits to plan a round of Neighbor visits."""

from collections.abc import Iterable
from datetime import UTC, date, datetime, time, timedelta
from typing import Annotated
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import AwareDatetime, BaseModel, Field, model_validator

from .collection import Name, Note
from .ingredients import BagSource, PlanetRole, PlanetUid, Region, check_observation_time
from .progress import count

Candidates = Annotated[list[Name], Field(max_length=100)]


def local_day_bounds(day: date, time_zone: str) -> tuple[datetime, datetime]:
    """Return the earliest possible instant and exclusive end of a reported local day."""
    try:
        zone = ZoneInfo(time_zone)
    except (ValueError, ZoneInfoNotFoundError) as error:
        raise ValueError("Use an IANA time zone such as Europe/Berlin or UTC.") from error
    try:
        start = datetime.combine(day, time.min, zone).astimezone(UTC)
        end = datetime.combine(day + timedelta(days=1), time.min, zone).astimezone(UTC)
    except (ValueError, OverflowError) as error:
        raise ValueError("Give a valid local date.") from error
    if start >= end:
        raise ValueError("The local date does not exist in this time zone.")
    return start, end


class DayGift(PlanetRole):
    """An actual gift whose local date is known but whose time is not."""

    name: Name
    gift: Name
    gifted_on: date
    time_zone: Name
    source: BagSource = "player_report"
    note: Note = ""

    @model_validator(mode="after")
    def valid_day(self):
        start, _ = self.bounds()
        check_observation_time(start)
        return self

    def bounds(self) -> tuple[datetime, datetime]:
        """Return the earliest possible instant and the exclusive end of the reported day."""
        return local_day_bounds(self.gifted_on, self.time_zone)

    def evidence(self) -> dict:
        return {"gifted_on": self.gifted_on.isoformat(), "time_zone": self.time_zone, "precision": "day"}

    def values(self) -> tuple:
        return (self.uid, self.server, self.name.casefold(), self.gifted_on.isoformat(), self.time_zone,
                self.name, self.gift, self.source, self.note)


class GiftReports:
    """Compare bag counts to gift reports without assuming an exact grade or quantity was given."""

    def __init__(self, times: dict[str, datetime], days: Iterable[DayGift] = ()):
        self.latest: dict[str, datetime] = {}
        for label, at in times.items():
            key = label.strip().casefold()
            if key not in self.latest or at > self.latest[key]:
                self.latest[key] = at
        self.days: dict[str, list[DayGift]] = {}
        for report in days:
            self.days.setdefault(report.gift.strip().casefold(), []).append(report)

    @classmethod
    def for_times(cls, times: "GiftTimes") -> "GiftReports":
        return times if isinstance(times, cls) else cls(times)

    def after_count(self, item_id: str, name: str | None, counted_at: str, *, aliases: Iterable[str] = ()) -> dict | None:
        """Find evidence that a gift may have used this counted item."""
        keys = {item_id.casefold(), (name or "").strip().casefold(), *(alias.strip().casefold() for alias in aliases)}
        counted = datetime.fromisoformat(counted_at)
        gifted = max((self.latest[key] for key in keys if key in self.latest), default=None)
        if gifted and gifted > counted:
            return {"gifted_at": gifted.isoformat()}
        applicable = []
        for key in keys:
            for report in self.days.get(key, ()):
                start, end = report.bounds()
                if end > counted:
                    applicable.append((start, end, report))
        if applicable:
            start, _, report = max(applicable, key=lambda row: row[:2])
            return {**report.evidence(), "order_uncertain": start <= counted}
        return None


GiftTimes = GiftReports | dict[str, datetime]


class Visit(BaseModel):
    """One visit the player reports, identified by planet, Neighbor name and instant."""

    uid: PlanetUid
    server: Region
    name: Name
    visited_at: AwareDatetime
    gift: Name | None = None
    note: Note = ""

    def values(self) -> tuple:
        return (self.uid, self.server, self.name.casefold(), self.visited_at.astimezone(UTC).isoformat(timespec="microseconds"),
                self.name, self.gift, self.note)


def reported_visit(uid: PlanetUid, server: Region, name: Name, visited_at: datetime | None, gift: Name | None,
                   note: Note, *, gifted_on: date | None, time_zone: Name | None, gift_source: BagSource) -> Visit | DayGift:
    """Validate the player report without inventing a time for a date-only gift."""
    if gifted_on is not None:
        if visited_at is not None or time_zone is None or gift is None:
            raise ValueError("Give the actual gift, its local date and time zone for a day-only report.")
        return DayGift(uid=uid, server=server, name=name, gift=gift, gifted_on=gifted_on,
                       time_zone=time_zone, source=gift_source, note=note)
    if time_zone is not None or (visited_at is None and gift_source == "screenshot"):
        raise ValueError("Give visited_at with a timezone offset, or use gifted_on and time_zone for a date-only gift.")
    return Visit(uid=uid, server=server, name=name, visited_at=visited_at or datetime.now(UTC), gift=gift, note=note)


def days_begun(days: list[DayGift], at: datetime) -> list[DayGift]:
    """Leave out gift days that have not started yet, so a later-dated report waits for its day."""
    return [report for report in days if report.bounds()[0] <= at]


def later_days(days: list[DayGift], at: datetime) -> list[dict]:
    """Show the gift days that have not started yet."""
    return [{"name": report.name, "gift": report.gift, **report.evidence()} for report in days if report.bounds()[0] > at]


def latest_gifts(exact: dict[str, dict], days: list[DayGift], at: datetime) -> dict[str, dict]:
    """Keep every possible last gift when the recorded times overlap."""
    history = exact.copy()
    by_name: dict[str, list[DayGift]] = {}
    for report in days_begun(days, at):
        by_name.setdefault(report.name.casefold(), []).append(report)
    for name_key, reports in by_name.items():
        dated = [(report, *report.bounds()) for report in reports]
        at = datetime.fromisoformat(exact[name_key]["visited_at"]) if name_key in exact else None
        latest_start = max(start for _, start, _ in dated)
        if at is not None:
            latest_start = max(latest_start, at)
        choices = [exact[name_key]] if at == latest_start else []
        choices.extend({"name": report.name, "gift": report.gift, **report.evidence(), "source": report.source}
                       for report, _, end in dated if end > latest_start)
        history[name_key] = choices[0] if len(choices) == 1 else {"possible_gifts": choices, "order_uncertain": True}
    return history


GiftCutoffs = dict[str, str | dict]


def gifts_since(exact: GiftCutoffs, days: list[DayGift], since: datetime, at: datetime) -> GiftCutoffs:
    """Distinguish a definite gift after the cutoff from one on a day that straddles it."""
    result = exact.copy()
    for report in days_begun(days, at):
        key = report.name.casefold()
        if key in exact:
            continue
        start, end = report.bounds()
        if end <= since:
            continue
        uncertain = start < since
        previous = result.get(key)
        if previous is None or (not uncertain and previous.get("cutoff_uncertain")):
            result[key] = {**report.evidence(), "gift_day_start": start.isoformat(), "cutoff_uncertain": uncertain}
    return result


def since_reset(latest: list[dict], roster: dict, day_start: datetime, gifts: GiftCutoffs) -> dict:
    """Keep the whole known round, so the reset plan can say how many Neighbors remain."""
    return plan(latest, roster, None, None, None, gifted_since=day_start, gift_reports=gifts)


def roster_names(roster: dict) -> tuple[dict[str, str], int]:
    """Index the reported names without equating an unidentified row with a new Neighbor."""
    names = {}
    entries = roster["entries"]
    unnamed = max(0, (count(roster.get("returned_count")) or 0) - len(entries))
    for row in entries:
        name = (row.get("npc_name") or row.get("name")) if isinstance(row, dict) else None
        if isinstance(name, str) and name.strip():
            names.setdefault(name.strip().casefold(), name.strip())
        else:
            unnamed += 1
    # Shared rosters carry the unnamed rows separately from the list of named entries.
    return names, max(unnamed, count(roster.get("unnamed_rows")) or 0)


def favor_levels(roster: dict) -> dict[str, int]:
    """Keep only unambiguous names with a reported Planet Card favor level."""
    levels = {}
    seen = set()
    for row in roster.get("entries", []):
        if not isinstance(row, dict):
            continue
        name = row.get("npc_name") or row.get("name")
        if not isinstance(name, str) or not name.strip():
            continue
        key = name.strip().casefold()
        level = row.get("favor_level")
        if key in seen:
            levels.pop(key, None)
        elif type(level) is int and level >= 0:
            levels[key] = level
        seen.add(key)
    return levels


def compare_rosters(earlier: dict, latest: dict) -> dict:
    """Compare displayed names independently of rows whose identity the card omitted."""
    before, old_unnamed = roster_names(earlier["facts"]["neighbors"])
    after, new_unnamed = roster_names(latest["facts"]["neighbors"])
    old_levels = favor_levels(earlier["facts"]["neighbors"])
    new_levels = favor_levels(latest["facts"]["neighbors"])
    return {"status": "compared", "compared_with": earlier["observed_at"], "observed_at": latest["observed_at"],
            "newly_listed": [after[k] for k in sorted(after.keys() - before.keys())],
            "no_longer_listed": [before[k] for k in sorted(before.keys() - after.keys())],
            "earlier_unnamed_rows": old_unnamed, "latest_unnamed_rows": new_unnamed,
            "favor_level_changes": [{"name": after[k], "before": old_levels[k], "after": new_levels[k]}
                                    for k in sorted(old_levels.keys() & new_levels.keys()) if old_levels[k] != new_levels[k]],
            "coverage": "Favor changes require levels on both cards for the same name. Actual move dates are unknown."}


def plan(latest: list[dict], roster: dict, candidates: list[str] | None, since: datetime | None,
         limit: int | None, *, keep_order: bool = False, lowest_favor_first: bool = False,
         gifted_since: datetime | None = None, gift_reports: GiftCutoffs | None = None) -> dict:
    """Choose visit order before applying the stop limit or allocating gifts."""
    if lowest_favor_first and keep_order:
        raise ValueError("Choose either lowest_favor_first or keep_order for this round.")
    if since is not None and gifted_since is not None:
        raise ValueError("Choose either since for visits or gifted_since for gifts.")
    records = {row["name"].casefold(): row for row in latest}
    if candidates is not None:
        names, source = candidates, "player-selected names"
    elif roster.get("status") == "observed":
        names = roster_names(roster)[0].values()
        source = "named entries on the dated Planet Card"
    elif roster.get("status") == "roster_observation_pending":
        names, source = [], "roster observation awaiting a time check"
    else:
        names, source = [r["name"] for r in latest], "names in the player's visit journal"
    by_name = {}
    for name in names:
        if isinstance(name, str) and name.strip():
            by_name.setdefault(name.strip().casefold(), name.strip())
    options = []
    already_visited = []
    already_gifted = []
    gift_reports = gift_reports or {}
    levels = favor_levels(roster) if candidates is None or lowest_favor_first else {}
    for key, name in by_name.items():
        last = records.get(key)
        row = {"name": name, "last_reported_visit": last}
        if key in levels:
            row["favor_level"] = levels[key]
        gift_time = gift_reports.get(key)
        if isinstance(gift_time, dict) and gift_time.get("cutoff_uncertain"):
            row["gift_timing_uncertain"] = gift_time
            gift_time = None
        if gift_time:
            evidence = gift_time if isinstance(gift_time, dict) else {"last_reported_gift_at": gift_time}
            already_gifted.append({"name": name, **evidence})
        elif last and since is not None and datetime.fromisoformat(last["visited_at"]) >= since:
            already_visited.append(row)
        else:
            options.append(row)
    if candidates is None or not keep_order:
        options.sort(key=lambda row: ((row["last_reported_visit"] or {}).get("visited_at", ""), row["name"].casefold()))
    if lowest_favor_first:
        # Stable sort retains the usual visit order within a level and among unknowns.
        options.sort(key=lambda row: ("favor_level" not in row, row.get("favor_level", 0)))
    if gifted_since is not None and not keep_order:
        options.sort(key=lambda row: "gift_timing_uncertain" in row)
    already_visited.sort(key=lambda row: row["name"].casefold())
    already_gifted.sort(key=lambda row: row["name"].casefold())
    return {"status": "planned" if by_name else "no_named_candidates", "candidate_source": source,
            **({"pending_roster_at": roster["pending_roster_at"]} if roster.get("pending_roster_at") else {}),
            **({"action": roster["action"]} if roster.get("status") == "roster_observation_pending" else {}),
            "roster_observed_at": roster.get("observed_at") if roster.get("status") == "observed" else None,
            **({"order": "Lowest reported favor first, unknown levels last. Ties follow visit history."}
               if lowest_favor_first else {}),
            "since": since.isoformat() if since else None, "suggestions": options[:limit], "eligible_count": len(options),
            "already_visited_since": already_visited[:limit], "already_visited_count": len(already_visited),
            **({"gifted_since": gifted_since.isoformat(), "already_gifted_since": already_gifted[:limit],
                "already_gifted_count": len(already_gifted)} if gifted_since is not None else {}),
            "coverage": "Visits are player reports matched by name on this planet. Check presence in game. "
                        "Favor levels are dated Planet Card readings. Today's visits, gift eligibility and encounters require confirmation."}


def round_names(itinerary: dict, birthdays: dict | None) -> tuple[list[str], list[str]]:
    """Keep the round’s current membership and promote birthdays on the same roster."""
    names = [row["name"] for row in itinerary["suggestions"]]
    if not birthdays or birthdays.get("roster_observed_at") != itinerary["roster_observed_at"]:
        return names, []
    special = [stop["name"] for stop in birthdays.get("suggestions", []) if stop["name"] in names]
    return special + [name for name in names if name not in special], special


def include(suggestions: list[dict], latest: list[dict], roster: dict, since: datetime | None,
            birthdays: dict | None, *, lowest_favor_first: bool = False, gifted_since: datetime | None = None,
            gift_reports: GiftCutoffs | None = None) -> dict | None:
    """Keep the one-stop default. A dated round shows names without private visit notes."""
    start = since or gifted_since
    itinerary = plan(latest, roster, None, since, None if start else 1, lowest_favor_first=lowest_favor_first,
                     gifted_since=gifted_since, gift_reports=gift_reports)
    if not (birthdays or {}).get("suggestions") and (visit := first_visit(itinerary)):
        suggestions.append(visit)
    if start is None:
        return None
    remaining, birthday_names = round_names(itinerary, birthdays)
    levels = {row["name"]: row["favor_level"] for row in itinerary["suggestions"] if "favor_level" in row}
    uncertain = {row["name"]: row["gift_timing_uncertain"] for row in itinerary["suggestions"]
                 if "gift_timing_uncertain" in row}
    return {"since": itinerary["since"], "candidate_source": itinerary["candidate_source"],
            **({"gifted_since": itinerary["gifted_since"]} if gifted_since is not None else {}),
            **({"lowest_favor_first": True} if lowest_favor_first else {}),
            **({"favor_levels": levels} if levels else {}),
            **({"gift_timing_uncertain": uncertain} if uncertain else {}),
            "roster_observed_at": itinerary["roster_observed_at"],
            "unnamed_rows": roster_names(roster)[1] if roster.get("status") == "observed" else 0,
            "birthdays": birthday_names, "remaining": remaining,
            "reported": [row["name"] for row in (
                itinerary["already_gifted_since"] if gifted_since is not None else itinerary["already_visited_since"])]}


def first_visit(itinerary: dict) -> dict | None:
    """Offer one stop in a general play plan using only the facts needed for that suggestion."""
    if not itinerary["suggestions"] and itinerary.get("already_gifted_count"):
        return {"action": "Check the gift task in Footprints.", "source": "player visit journal",
                "reason": f"Every named candidate has a gift recorded since {itinerary['gifted_since']}."}
    if not itinerary["suggestions"] and itinerary["already_visited_count"]:
        return {"action": "Wrap up your Neighbor round.", "source": "player visit journal",
                "reason": f"Every named candidate has a visit recorded since {itinerary['since']}."}
    if not itinerary["suggestions"]:
        return None
    stop = itinerary["suggestions"][0]
    stamp = (stop["last_reported_visit"] or {}).get("visited_at")
    reason = (f"The last visit you recorded for {stop['name']} was {stamp}."
              if stamp else f"Your dated roster includes {stop['name']}, and your journal has no visit recorded for them.")
    if "favor_level" in stop:
        reason += f" The Planet Card reported favor level {stop['favor_level']}."
    action = f"Look for {stop['name']} for " + ("a gift." if itinerary.get("gifted_since") else "a Neighbor visit.")
    if stop.get("gift_timing_uncertain"):
        reason += " A date-only report may fall within this round. Check whether they already received a gift."
        action = f"Check whether {stop['name']} already got a gift."
    return {"action": action, "reason": reason,
            "source": itinerary["candidate_source"], "neighbor": stop["name"],
            # Glenn and other planet staff are on the roster but have no gift tastes.
            "gift_tastes": "Not checked. Suggest the visit without a gift. Some characters have none, so use "
                           "plan_neighbor_visit before naming a gift or choosing them for a gift task.",
            "roster_observed_at": itinerary["roster_observed_at"], "last_reported_visit_at": stamp}
