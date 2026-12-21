"""Use dated, player-reported visits to plan a round of Neighbor visits."""

from collections.abc import Iterable
from datetime import UTC, datetime
from typing import Annotated

from pydantic import AwareDatetime, BaseModel, Field

from .collection import Name, Note
from .ingredients import PlanetUid, Region
from .progress import count

Candidates = Annotated[list[Name], Field(max_length=100)]


class GiftReports:
    """Compare bag counts to gift reports without assuming an exact grade or quantity was given."""

    def __init__(self, times: dict[str, datetime]):
        self.latest: dict[str, datetime] = {}
        for label, at in times.items():
            key = label.strip().casefold()
            if key not in self.latest or at > self.latest[key]:
                self.latest[key] = at

    def after_count(self, item_id: str, name: str | None, counted_at: str, *, aliases: Iterable[str] = ()) -> str | None:
        """Use the latest gift matching the exact ID or an available name of that item."""
        keys = {item_id.casefold(), (name or "").strip().casefold(), *(alias.strip().casefold() for alias in aliases)}
        gifted = max((self.latest[key] for key in keys if key in self.latest), default=None)
        if gifted and gifted > datetime.fromisoformat(counted_at):
            return gifted.isoformat()
        return None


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
         gifted_since: datetime | None = None, gift_reports: dict[str, str] | None = None) -> dict:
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
        if gift_time := gift_reports.get(key):
            already_gifted.append({"name": name, "last_reported_gift_at": gift_time})
        elif last and since is not None and datetime.fromisoformat(last["visited_at"]) >= since:
            already_visited.append(row)
        else:
            options.append(row)
    if candidates is None or not keep_order:
        options.sort(key=lambda row: ((row["last_reported_visit"] or {}).get("visited_at", ""), row["name"].casefold()))
    if lowest_favor_first:
        # Stable sort retains the usual visit order within a level and among unknowns.
        options.sort(key=lambda row: ("favor_level" not in row, row.get("favor_level", 0)))
    already_visited.sort(key=lambda row: row["name"].casefold())
    already_gifted.sort(key=lambda row: row["name"].casefold())
    return {"status": "planned" if by_name else "no_named_candidates", "candidate_source": source,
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
            gift_reports: dict[str, str] | None = None) -> dict | None:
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
    return {"since": itinerary["since"], "candidate_source": itinerary["candidate_source"],
            **({"gifted_since": itinerary["gifted_since"]} if gifted_since is not None else {}),
            **({"lowest_favor_first": True} if lowest_favor_first else {}),
            **({"favor_levels": levels} if levels else {}),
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
    purpose = "a gift" if itinerary.get("gifted_since") else "a Neighbor visit"
    return {"action": f"Look for {stop['name']} for {purpose}.", "reason": reason,
            "source": itinerary["candidate_source"], "neighbor": stop["name"],
            "roster_observed_at": itinerary["roster_observed_at"], "last_reported_visit_at": stamp}
