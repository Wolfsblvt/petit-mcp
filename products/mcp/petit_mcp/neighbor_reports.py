"""Confirmed Neighbor chats, requests, Bond levels and Snowfall progress."""

from collections.abc import Iterable
from datetime import UTC, date, datetime
from typing import Annotated, Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, StrictBool, model_validator

from . import catalogue, snowfall
from .before_reset import ClockReport, RESET_GUIDE, VisitClock
from .collection import Name
from .ingredients import BagSource, ItemCount, ObservationTime, PlanetRole, check_observation_time
from .visits import local_day_bounds, roster_names


ReportKind = Literal["chat", "request", "snowfall", "bond"]


class Chat(BaseModel):
    model_config = ConfigDict(extra="forbid")
    type: Literal["chat"]
    name: Name
    source: BagSource
    chatted_at: ObservationTime | None = None
    chatted_on: date | None = None
    time_zone: Name | None = None

    @model_validator(mode="after")
    def valid_time(self):
        if self.chatted_on is not None and self.time_zone and self.chatted_at is None:
            check_observation_time(local_day_bounds(self.chatted_on, self.time_zone)[0])
        elif self.chatted_at is None or self.chatted_on is not None or self.time_zone is not None:
            raise ValueError("Use an exact chat time or a date with its time zone.")
        return self

    def bounds(self) -> tuple[datetime, datetime]:
        """The two bounds coincide for an exact chat and the upper bound is exclusive for a date."""
        if self.chatted_at is not None:
            at = datetime.fromisoformat(self.chatted_at)
            return at, at
        return local_day_bounds(self.chatted_on, self.time_zone)


class Request(BaseModel):
    model_config = ConfigDict(extra="forbid")
    type: Literal["request"]
    neighbor: Name
    title: Name | None = None
    objective: Annotated[str, Field(min_length=1, max_length=1500)]
    kind: Literal["request", "bond_memo"]
    status: Literal["open", "completed"]
    source: BagSource
    observed_at: ObservationTime | None = None

    @model_validator(mode="after")
    def valid_objective(self):
        if not self.objective.strip():
            raise ValueError("Give the objective confirmed in game.")
        return self


class Snowfall(BaseModel):
    """Keep unknown progress and observation time distinct from reported zero or false."""

    model_config = ConfigDict(extra="forbid")
    type: Literal["snowfall"]
    neighbor: snowfall.Neighbor
    source: BagSource
    observed_at: ObservationTime | None = None
    completed_stage: ItemCount | None = None
    remaining_for_next_stage: ItemCount | None = None
    available_archiboos: ItemCount | None = None
    has_travel_pass: StrictBool | None = None
    starsea_encounters: ItemCount | None = None
    bond_level: ItemCount | None = None

    @model_validator(mode="after")
    def valid_progress(self):
        if self.remaining_for_next_stage is not None and self.completed_stage is None:
            raise ValueError("Include the last completed stage. Use zero before stage one.")
        if all(value is None for value in (self.completed_stage, self.remaining_for_next_stage,
                                          self.available_archiboos, self.has_travel_pass,
                                          self.starsea_encounters, self.bond_level)):
            raise ValueError("Include at least one confirmed Snowfall observation.")
        return self


class Bond(BaseModel):
    """A player's dated reading for any Neighbor, independent of Card favor."""

    model_config = ConfigDict(extra="forbid")
    type: Literal["bond"]
    neighbor: Name
    bond_level: ItemCount
    source: BagSource
    observed_at: ObservationTime


Report = Annotated[Chat | Request | Snowfall | Bond, Field(discriminator="type")]


class ToldBond(Bond):
    """A level the player reads out now. An assistant without a clock would otherwise invent a time of day."""

    observed_at: ObservationTime | None = Field(default=None, description="Omit for right now")


Told = Annotated[Chat | Request | Snowfall | ToldBond, Field(discriminator="type")]


def seen(report: Told, report_id: UUID, entries: Iterable[dict]) -> Report:
    """Date a reading given now. A retry keeps the time from its first attempt."""
    if not isinstance(report, ToldBond):
        return report
    facts = report.model_dump(exclude={"observed_at"})
    at = report.observed_at or next(
        (row["report"]["observed_at"] for row in choose(entries, "bond", report_id)
         if {key: row["report"][key] for key in facts} == facts), datetime.now(UTC).isoformat(timespec="seconds"))
    return Bond(**facts, observed_at=at)


def bond_reports(entries: Iterable[dict]) -> list[dict]:
    return [entry["report"] for entry in entries if entry["report"]["type"] in ("bond", "snowfall")
            and entry["report"].get("bond_level") is not None]


def bond_reading(keys: set[str], saved: Iterable[dict], now: datetime,
                 *, level: int | None = None, observed_at: datetime | None = None) -> dict:
    """Pick the latest known reading without giving undated evidence a made-up time."""
    if level is not None and observed_at is None:
        return {"bond_level": level, "bond_source": "Player report for this answer"}
    readings = [(observed_at, level, "Player report for this answer")] if level is not None else []
    for report in saved:
        if catalogue.name_key(report["neighbor"]) not in keys:
            continue
        at = datetime.fromisoformat(report["observed_at"]) if report.get("observed_at") else None
        if at is None or at <= now:
            kind = "Snowfall report" if report["type"] == "snowfall" else "Bond report"
            readings.append((at, report["bond_level"], f"Saved {kind} ({report['source'].replace('_', ' ')})"))
    if not readings:
        return {"bond_level": None}
    latest = max((at for at, _, _ in readings if at is not None), default=None)
    current = [(value, source) for at, value, source in readings if at == latest]
    if len({value for value, _ in current}) > 1:
        return {"bond_level": None, "bond_source": "Conflicting reports. Check Bond in game."}
    value, source = current[0]
    return {"bond_level": value, "bond_source": source, "bond_observed_at": latest.isoformat() if latest else None,
            "bond_age_days": (now - latest).days if latest else None}


class Entry(PlanetRole):
    """The role-bound identity and evidence that move together in a player backup."""

    model_config = ConfigDict(extra="forbid")
    report_id: UUID
    report: Report

    def key(self) -> tuple[str, str, str, str]:
        return self.uid, self.server, self.report.type, str(self.report_id)

    def values(self) -> tuple[str, str, str, str, str]:
        return (*self.key(), self.model_dump_json(exclude_none=True))

    def replacing(self, previous: Report) -> str:
        if previous.type != self.report.type:
            raise ValueError("A correction must use the same report type.")
        if isinstance(self.report, Snowfall) and isinstance(previous, Snowfall) and previous.neighbor != self.report.neighbor:
            raise ValueError("Keep the Snowfall Neighbor when correcting a saved report.")
        return self.model_copy(update={"report": previous}).model_dump_json(exclude_none=True)


def choose(entries: Iterable[dict], report_type: ReportKind | None = None, report_id: UUID | None = None,
           name: str | None = None) -> list[dict]:
    wanted = name.strip().casefold() if name else None
    return [entry for entry in entries if (report_type is None or entry["report"]["type"] == report_type)
            and (report_id is None or entry["report_id"] == str(report_id))
            and (wanted is None or (entry["report"].get("name") or entry["report"]["neighbor"]).casefold() == wanted)]


def open_requests(entries: Iterable[dict]) -> list[dict]:
    """Keep the last reported open objectives visible even if a visit was already logged."""
    return [entry for entry in choose(entries, "request") if entry["report"]["status"] == "open"]


def snowfall_plan_scope(planet: PlanetRole | None) -> PlanetRole:
    if planet is None:
        raise ValueError("Select the planet that owns the saved Snowfall report.")
    return planet


def saved_snowfall(entries: Iterable[dict], report_id: UUID, neighbor: str | None, *manual_fields: object) -> tuple[dict, Snowfall]:
    if any(value is not None for value in manual_fields):
        raise ValueError("Choose a saved Snowfall report or enter observations for this estimate.")
    rows = choose(entries, "snowfall", report_id, neighbor)
    if not rows:
        raise ValueError("No matching Snowfall report on this planet. Check the report ID and Neighbor.")
    return rows[0], Snowfall.model_validate(rows[0]["report"])


async def keepsake_from_saved(entries, report_id, neighbor, reward, stage, remaining, balance, pass_owned, language,
                              checklist, *, game_day_start: datetime | None = None) -> snowfall.KeepsakePlan:
    entry, report = saved_snowfall(entries, report_id, neighbor, stage, remaining, balance, pass_owned)
    if all(value is None for value in (report.completed_stage, report.available_archiboos, report.has_travel_pass)):
        raise ValueError("Choose a Snowfall report with Keepsake progress, balance or Travel Pass access.")
    plan = await snowfall.plan(report.neighbor, reward, report.completed_stage, report.remaining_for_next_stage,
                               report.available_archiboos, report.has_travel_pass, language, checklist,
                               game_day_start=game_day_start)
    return {**plan, "saved_report": entry,
            "report_action": "Recheck the saved stage, Archiboo balance and Travel Pass access in game."}


def plan_invitation(neighbor, encounters, bond, observed_at, saved_report_id=None, entries=(), *, now=None) -> dict:
    instant = now or datetime.now(UTC)
    if saved_report_id is None:
        if neighbor is None:
            raise ValueError("Choose Heyu, Medowlyn or Rebella.")
        return snowfall.invitation_move(snowfall.Invitation(neighbor=neighbor, starsea_encounters=encounters,
                                        bond_level=bond, observed_at=observed_at), instant)
    entry, report = saved_snowfall(entries, saved_report_id, neighbor, encounters, bond, observed_at)
    if report.starsea_encounters is None and report.bond_level is None:
        raise ValueError("Choose a Snowfall report with Starsea encounters or Bond progress.")
    progress = snowfall.Invitation(neighbor=report.neighbor, starsea_encounters=report.starsea_encounters,
                                  bond_level=report.bond_level)
    if report.observed_at is not None:
        # A saved clock reading carries its own time and can include small device clock skew.
        progress = progress.model_copy(update={"observed_at": datetime.fromisoformat(report.observed_at)})
    return {**snowfall.invitation_move(progress, instant, live_report=False), "saved_report": entry}


def chats_for_round(entries: Iterable[dict], roster: dict, candidates: list[str] | None,
                    clock_report: ClockReport, *, now: datetime | None = None) -> dict:
    """Separate saved conversation evidence from current reset and the dated list of residents."""
    instant = now or datetime.now(UTC)
    clock = VisitClock.from_report(clock_report, instant)
    names, unnamed = roster_names(roster) if roster.get("status") == "observed" else ({}, 0)
    selected = {name.casefold(): name for name in candidates} if candidates is not None else names
    known: dict[str, list[tuple[dict, datetime, datetime]]] = {}
    for row in choose(entries, "chat"):
        chat = Chat.model_validate(row["report"])
        start, end = chat.bounds()
        if start <= instant:
            known.setdefault(chat.name.casefold(), []).append((row, start, end))
    stops = []
    for key, name in selected.items():
        saved = sorted(known.get(key, ()), key=lambda row: row[1], reverse=True)
        current = [row for row in saved if clock.day_start is not None and row[1] >= clock.day_start]
        overlaps = clock.day_start is not None and any(row[1] < clock.day_start < row[2] for row in saved)
        status = ("reset_unknown" if clock.day_start is None else
                  "reported_since_reset" if current else "check_time" if overlaps else "unreported")
        evidence = current or saved
        stops.append({"name": name, "status": status, "last_report": evidence[0][0] if evidence else None})
    return {"stops": stops, "next_reset_at": clock.local(clock.reset), "game_day_start": clock.local(clock.day_start),
            "reset_basis": clock.reset_basis, "reset_reference": RESET_GUIDE,
            "roster_observed_at": roster.get("observed_at") if candidates is None else None,
            "unnamed_rows": unnamed if candidates is None else 0,
            "action": ("Tap a Neighbor’s portrait on the in-game map to check today’s chat and gift. "
                       "Check Bond and task credit separately.") if selected else
                      "Give the names you confirmed or use a saved roster."}
