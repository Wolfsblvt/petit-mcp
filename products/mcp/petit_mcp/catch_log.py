"""Tick off player-reported creatures in the existing collection journal."""

from datetime import UTC, datetime
from typing import Annotated, Literal
from uuid import uuid4

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field

from . import catalogue
from .collection import PlayerName
from .ingredients import ItemId, PlanetRole

DESCRIPTION = ("I caught it! Mark one or several creatures discovered by name in the player's language. "
               "Use only for catches the player asks to save. Keep existing clues. Offer the choices for unclear names. "
               "Only if the player asks to keep an unlisted name as said, include it in both names and keep_as_said. "
               "Use take_back_catch with the returned undo receipt to reverse a mistake.")
UNDO_DESCRIPTION = ("Take back a reported catch using the exact undo receipt from record_catch. "
                    "Return a wanted creature to the list or remove a newly created entry. "
                    "A later edit wins. For just one catch, keep only its row in changes.")
Names = Annotated[list[PlayerName], Field(min_length=1, max_length=50)]


class Change(BaseModel):
    """The inverse depends on whether the journal already had a wanted entry."""

    model_config = ConfigDict(extra="forbid")
    entry_id: ItemId
    previous: Literal["wanted", "new"]


class Undo(BaseModel):
    """Carry the exact planet, write time and affected entries, without copying private notes."""

    model_config = ConfigDict(extra="forbid")
    planet: PlanetRole
    recorded_at: AwareDatetime
    changes: Annotated[list[Change], Field(min_length=1, max_length=50)]


async def match(names: Names, language: str, keep_as_said: Names | None) -> dict:
    """One public language index per batch. Only a unique creature name or alias can supply a catalogue ID."""
    keep = set(keep_as_said or [])
    if not keep.issubset(names):
        raise ValueError("Include each name to keep as said in names too.")
    result = await catalogue.match_names(names, language, kind="critter", close=5, suggest_typos=True)
    if result["status"] != "ok":
        return {**result, "action": "No catches saved. Try again when the creature list is available."}
    if not all(row["id"].startswith("critter.") and catalogue.PUBLIC_ITEM.fullmatch(row["id"])
               for row in result["matched"].values()):
        return {"status": "source_schema_changed", "action": "No catches saved. Check the creature catalogue."}
    unresolved = []
    for choice in result["unresolved"]:
        if choice["reason"] == "no_exact_match" and choice["name"] in keep:
            result["matched"][choice["name"]] = {"name": choice["name"]}
        else:
            unresolved.append(choice)
            choice["action"] = ("Choose the exact creature name." if choice["reason"] == "ambiguous" else
                                "Choose a name or ask to keep yours as said.")
    result["unresolved"] = unresolved
    return result


def prepare(planet: PlanetRole, reference: dict, existing) -> dict:
    """Resolve saved names while holding the journal's write lock. Preserve earlier local clues and IDs."""
    rows = {row["entry_id"]: row for row in existing}
    local = [row for key, row in rows.items() if key.startswith("local.") and row["category"] in (None, "creatures")]
    results, changes = [], []
    now = datetime.now(UTC)
    unresolved = list(reference["unresolved"])
    for said, item in reference["matched"].items():
        canonical = item.get("id")
        aliases = {catalogue.name_key(value) for value in (said, item["name"], item.get("alt"))}
        matches = [row for row in local if catalogue.name_key(row["name"]) in aliases]
        if canonical in rows:
            matches.append(rows[canonical])
        if len(matches) > 1:
            unresolved.append({"name": said, "reason": "multiple_saved_entries",
                               "entry_ids": [row["entry_id"] for row in matches],
                               "action": "Check the saved entries and choose which one to mark."})
            continue
        previous = matches[0] if matches else None
        entry_id = previous["entry_id"] if previous else canonical or f"local.{uuid4().hex}"
        if any(row["entry_id"] == entry_id for row in results):
            continue
        name = previous["name"] if previous else item["name"]
        status = "discovered"
        if previous and previous["state"] == "discovered":
            status = "already_discovered"
        elif previous and datetime.fromisoformat(str(previous["observed_at"])) > now:
            status = "newer_entry_preserved"
        else:
            changes.append({"entry_id": entry_id, "previous": "wanted" if previous else "new"})
        results.append({"said": said, "name": name, "entry_id": entry_id, "catalogue_id": canonical,
                        "status": status, "kept_note": bool(previous and previous["note"])})
        if not canonical and not previous:
            local.append({"entry_id": entry_id, "name": name, "state": "discovered", "note": ""})

    answer = {"status": "ok", "planet": planet.model_dump(), "catches": results, "unresolved": unresolved,
              "reference": {key: value for key, value in reference.items() if key not in {"matched", "unresolved"}}}
    if changes:
        answer["undo"] = {"planet": planet.model_dump(), "recorded_at": now.isoformat(timespec="microseconds"),
                          "changes": changes}
    return answer


def undo_result(undo: Undo, changed: set[str]) -> dict:
    """A missing or later report stays untouched, including on an undo retry."""
    return {"planet": undo.planet.model_dump(), "results": [
        {"entry_id": row.entry_id, "status": ("wanted" if row.previous == "wanted" else "removed")
         if row.entry_id in changed else "missing_or_changed"} for row in undo.changes]}
