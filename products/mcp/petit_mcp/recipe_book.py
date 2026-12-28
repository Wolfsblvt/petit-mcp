"""Dated player observations of the recipe book, independent of collection goals."""

from datetime import UTC, datetime
from typing import Annotated, Literal

from pydantic import AwareDatetime, ConfigDict, Field, field_validator

from .collection import Name
from .ingredients import PlanetRole, check_observation_time

RecipeId = Annotated[str, Field(pattern=r"^recipe\.[0-9]+$")]
Mark = Literal["learned", "locked"]


class RecipeBookEntry(PlanetRole):
    model_config = ConfigDict(extra="forbid")

    recipe_id: RecipeId
    name: Name
    mark: Mark
    observed_at: AwareDatetime

    @field_validator("observed_at", mode="before")
    @classmethod
    def offset_time(cls, value):
        if isinstance(value, str):
            value = datetime.fromisoformat(value)
        if not isinstance(value, datetime):
            raise ValueError("Give an observation date and time with a timezone offset.")
        return value

    def values(self) -> tuple:
        return (self.uid, self.server, self.recipe_id, self.name, self.mark,
                self.observed_at.astimezone(UTC).isoformat(timespec="microseconds"))


class ReportedMark(RecipeBookEntry):
    """A mark the player tells an assistant about. Stored marks and backups always carry their own time."""

    observed_at: AwareDatetime = Field(default_factory=lambda: datetime.now(UTC),
                                       description="Omit for a mark the player reports now. A screenshot needs its capture time.")


Entries = Annotated[list[ReportedMark], Field(min_length=1, max_length=200)]


def validate_batch(entries: Entries) -> None:
    """Validate new observations together before either journal changes storage."""
    if not entries or len({(entry.uid, entry.server) for entry in entries}) != 1:
        raise ValueError("Select one planet for this recipe-book observation.")
    if len({entry.recipe_id for entry in entries}) != len(entries):
        raise ValueError("Resolve duplicate recipe marks before saving.")
    for entry in entries:
        check_observation_time(entry.observed_at)


def instant(value: str | datetime) -> datetime:
    return datetime.fromisoformat(value) if isinstance(value, str) else value


def rows_for_transfer(rows) -> list[dict]:
    return [RecipeBookEntry.model_validate(dict(row)).model_dump(mode="json") for row in rows]


def receipt(entry: RecipeBookEntry, changed: bool, previous=None) -> dict:
    if changed:
        return {"recipe_id": entry.recipe_id, "status": "recorded"}
    status = "newer_entry_preserved"
    if instant(previous["observed_at"]) == entry.observed_at:
        status = "confirmation_required"
    return {"recipe_id": entry.recipe_id, "status": status,
            "previous": rows_for_transfer([previous])[0]}


def planning_evidence(rows) -> dict[str, dict]:
    """Keep both observations and derive availability without rewriting the collection."""
    evidence = {}
    now = datetime.now(UTC)
    for row in rows:
        fact = evidence.setdefault(row["recipe_id"], {})
        field = "state" if row["source"] == "collection" else "mark"
        fact[row["source"]] = {"name": row["name"], field: row["mark"],
                               "observed_at": instant(row["observed_at"]).isoformat()}
    for fact in evidence.values():
        book = fact.get("recipe_book")
        collection = fact.get("collection")
        # A later observation cannot establish an unlock or displace an independent earlier one.
        future = [source for source, row in fact.items() if instant(row["observed_at"]) > now]
        if future:
            fact["future_sources"] = future
            if "recipe_book" in future:
                book = None
            if "collection" in future:
                collection = None
        state = collection["state"] if collection else "unrecorded"
        if book:
            if book["mark"] == "learned":
                state = "discovered"
            elif state == "discovered":
                book_at = instant(book["observed_at"])
                collection_at = instant(collection["observed_at"])
                if book_at >= collection_at:
                    state = "locked" if book_at > collection_at else "conflicting"
            else:
                state = "locked"
        fact["state"] = "pending" if future and state in {"unrecorded", "wanted"} else state
    return evidence


def future_recipe_marks(states) -> list[dict]:
    """Explain a missing learned dish even when the learned-only filter has hidden its row."""
    return [{"recipe_id": key, "name": fact[source]["name"], "source": source, "observed_at": fact[source]["observed_at"]}
            for key, fact in states.items() if isinstance(fact, dict)
            for source in fact.get("future_sources", ())]


def state_of(value: str | dict) -> str:
    return value["state"] if isinstance(value, dict) else value
