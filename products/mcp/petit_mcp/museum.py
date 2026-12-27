"""Dated Omni-Gallery marks, independent of discovery and collection goals."""

from datetime import UTC, datetime
from typing import Annotated, Literal

from pydantic import AwareDatetime, ConfigDict, Field, field_validator, model_validator

from .collection import Name
from .ingredients import PlanetRole, check_observation_time, observation_time

CreatureId = Annotated[str, Field(pattern=r"^critter\.[0-9]{1,20}$")]
Mark = Literal["donated", "not_donated"]
DonationSource = Literal["player_report", "screenshot"]


class MuseumDonation(PlanetRole):
    model_config = ConfigDict(extra="forbid")

    creature_id: CreatureId
    name: Name
    mark: Mark
    source: DonationSource
    observed_at: AwareDatetime

    @field_validator("observed_at", mode="before")
    @classmethod
    def offset_time(cls, value):
        if isinstance(value, str):
            value = datetime.fromisoformat(value)
        if value is not None and not isinstance(value, datetime):
            raise ValueError("Give an observation date and time with a timezone offset.")
        return value

    def values(self) -> tuple:
        return (self.uid, self.server, self.creature_id, self.name, self.mark, self.source,
                self.observed_at.astimezone(UTC).isoformat(timespec="microseconds"))


class ReportedDonation(MuseumDonation):
    """A donation the player tells an assistant about. Stored marks and backups always carry their own time."""

    observed_at: AwareDatetime | None = Field(
        None, description="Omit for a mark the player reports now. A screenshot needs its capture time.")

    @model_validator(mode="after")
    def reported_time(self):
        self.observed_at = observation_time(self.source, self.observed_at)
        return self


Entries = Annotated[list[ReportedDonation], Field(min_length=1, max_length=500)]


def validate_batch(entries: Entries) -> None:
    """Reject mixed planets, duplicate marks and implausible future observations before writing."""
    if not entries or len({(entry.uid, entry.server) for entry in entries}) != 1:
        raise ValueError("Select one planet for this Omni-Gallery observation.")
    if len({entry.creature_id for entry in entries}) != len(entries):
        raise ValueError("Resolve duplicate donation marks before saving.")
    for entry in entries:
        check_observation_time(entry.observed_at)


def rows_for_transfer(rows) -> list[dict]:
    return [MuseumDonation.model_validate(dict(row)).model_dump(mode="json") for row in rows]


def receipt(entry: MuseumDonation, changed: bool, previous=None) -> dict:
    if changed:
        return {"creature_id": entry.creature_id, "status": "recorded"}
    observed_at = MuseumDonation.model_validate(dict(previous)).observed_at
    status = "confirmation_required" if observed_at == entry.observed_at else "newer_entry_preserved"
    return {"creature_id": entry.creature_id, "status": status,
            "previous": rows_for_transfer([previous])[0]}
