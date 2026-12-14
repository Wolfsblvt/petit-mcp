"""Player-recorded collection targets and discoveries, independent of the Planet Card totals."""

from datetime import UTC, datetime
from typing import Annotated, Literal
from uuid import uuid4

from pydantic import AwareDatetime, BaseModel, Field, StringConstraints

from .catalogue import name_key
from .ingredients import ItemId, PlanetRole, PlanetUid, Region

EntryState = Literal["wanted", "discovered"]
Category = Literal["creatures", "plants", "dishes", "furniture", "clothing", "miscellaneous"]
Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=300)]
Note = Annotated[str, StringConstraints(strip_whitespace=True, max_length=1500)]
EntryNames = Annotated[dict[ItemId, Name], Field(min_length=1, max_length=500)]
PlayerName = Annotated[Name, Field(pattern=r"^[^\r\n\x00]+$")]
PlayerNames = Annotated[list[PlayerName], Field(min_length=1, max_length=500)]


class CollectionAdditions(PlanetRole):
    """Names transcribed without IDs. Only add previously unseen names in this category."""

    category: Category
    state: EntryState
    names: PlayerNames
    observed_at: AwareDatetime

    def prepare(self, existing) -> dict:
        """Allocate IDs in player order so tied observations suggest the first new target first."""
        known = {name_key(row["name"]) for row in existing}
        seen = set()
        kept = []
        added = {}
        batch = uuid4().hex
        for name in self.names:
            key = name_key(name)
            if key in seen:
                continue
            seen.add(key)
            if key in known:
                kept.append(name)
            else:
                added[f"local.{batch}.{len(added):03d}"] = name
        return {"role": {"uid": self.uid, "server": self.server}, "category": self.category, "state": self.state,
                "observed_at": self.observed_at.astimezone(UTC).isoformat(timespec="microseconds") if added else None,
                "added": added, "existing_names_unchanged": kept}


class CollectionPage(BaseModel):
    """Named entries the player reports together, from one category on one planet."""

    uid: PlanetUid
    server: Region
    category: Category
    state: EntryState
    entries: EntryNames
    observed_at: AwareDatetime

    @property
    def stamp(self) -> str:
        return self.observed_at.astimezone(UTC).isoformat(timespec="microseconds")

    def receipt(self, recorded: set[str]) -> dict:
        return {"role": {"uid": self.uid, "server": self.server}, "category": self.category, "state": self.state,
                "observed_at": self.stamp, "recorded": sorted(recorded),
                "newer_entries_preserved": sorted(self.entries.keys() - recorded)}


class CollectionEntry(BaseModel):
    """The latest statement the player made about one named entry on one planet."""

    uid: PlanetUid
    server: Region
    entry_id: ItemId
    name: Name
    state: EntryState
    category: Category | None = None
    note: Note = ""
    observed_at: AwareDatetime

    def values(self) -> tuple:
        return (self.uid, self.server, self.entry_id, self.name, self.state, self.category, self.note,
                self.observed_at.astimezone(UTC).isoformat(timespec="microseconds"))


REPORT_PAGE_SIZE = 25
ReportOffset = Annotated[int, Field(ge=0)]


def collection_search_role(uid: str | None, server: str | None, query: str | None) -> dict | None:
    """Only a clue search can span planets. Never drop an incomplete planet selection."""
    if uid is None and server is None:
        if not query or not query.strip():
            raise ValueError("Enter a name, category or clue to search across planets, or give both uid and server.")
        return None
    if uid is None or server is None:
        raise ValueError("Give both uid and server for one planet, or omit both to search across planets.")
    return {"uid": uid, "server": server}


def collection_results(rows: list, role: dict | None, limit: int, offset: int) -> dict:
    """Keep the planet next to each match when a page can contain several journals."""
    entries = []
    for row in rows[:limit]:
        entry = dict(row)
        planet = {"uid": entry.pop("uid"), "server": entry.pop("server")}
        if role is None:
            entry["role"] = planet
        if isinstance(entry["observed_at"], datetime):
            entry["observed_at"] = entry["observed_at"].isoformat()
        entries.append(entry)
    return {"source": "player collection journal", "role": role, "entries": entries,
            "next_offset": offset + limit if len(rows) > limit else None}


def recent_reports(page: dict, offset: int) -> dict:
    """Keep the player's own reports separate from counters and leave notes in the journal."""
    fields = ("entry_id", "name", "state", "category", "observed_at")
    return {"source": page["source"], "offset": offset, "next_offset": page["next_offset"],
            "previous_offset": max(0, offset - REPORT_PAGE_SIZE) if offset else None,
            "entries": [{**{field: row[field] for field in fields}, "has_note": bool(row.get("note"))}
                        for row in page["entries"]],
            "coverage": "Latest player report per item after the requested time. A report can be a correction "
                        "or a note edit. It does not establish a first discovery."}


def target_suggestion(entry: dict, preferred: str | None) -> dict:
    """Use a player's stated target without claiming that the game has verified ownership."""
    reason = "You marked this entry as wanted."
    if preferred:
        if preferred == entry["category"]:
            reason = f"This is your latest wanted entry in {preferred}, the suggested Omnidex category."
        else:
            reason = f"You have no wanted entries labeled {preferred}. This is your most recent wanted entry."
    return {"action": f"Look for {entry['name']}.", "source": "player collection journal",
            "reason": reason, "entry_id": entry["entry_id"],
            "category": entry["category"], "note": entry["note"], "observed_at": entry["observed_at"]}
