"""Confirmed Neighbor chats and requests shared by the private, hosted and portable journals."""

from collections.abc import Iterable
from datetime import UTC, date, datetime
from typing import Annotated, Literal
from uuid import UUID

from pydantic import AfterValidator, BaseModel, ConfigDict, Field, model_validator

from .before_reset import ClockReport, RESET_GUIDE, VisitClock
from .collection import Name
from .ingredients import BagSource, PlanetRole, check_observation_time
from .visits import local_day_bounds, roster_names


def dated_observation(value: str) -> str:
    """Validate the observation while retaining the player's original offset and precision."""
    instant = datetime.fromisoformat(value)
    if instant.utcoffset() is None:
        raise ValueError("Give the confirmed time with its UTC offset.")
    check_observation_time(instant)
    return value


ObservationTime = Annotated[str, Field(strict=True,
    pattern=r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$"), AfterValidator(dated_observation)]
ReportKind = Literal["chat", "request"]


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


Report = Annotated[Chat | Request, Field(discriminator="type")]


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
            "action": "Check the conversation and any Bond or task credit in game." if selected else
                      "Give the names you confirmed or use a saved roster."}
