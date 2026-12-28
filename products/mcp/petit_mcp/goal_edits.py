"""Fields and state changes shared by the local and community goal journals."""

from datetime import UTC, datetime
from typing import Annotated, Literal, TypedDict

from pydantic import ConfigDict, Field, StrictBool, StringConstraints, with_config

from .collection import Name, Note
from .decorating import DecoratingLook
from .gathering import SavedSetup
from .planning import Minutes
from .recipes import CraftingList


@with_config(ConfigDict(extra="forbid"))
class GoalStoryEntry(TypedDict):
    """One player-reported episode, separate from a goal's note and current bookmark."""

    kind: Literal["attempt", "guess"]
    text: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=1500)]


class SavedGoalStoryEntry(GoalStoryEntry):
    """The episode with the time it was recorded in the journal."""

    saved_at: str


def append_story_entry(entries: list[SavedGoalStoryEntry], entry: GoalStoryEntry) -> list[SavedGoalStoryEntry]:
    """Keep earlier episodes. A repeat of the last report leaves the saved time alone."""
    if entries and entries[-1]["kind"] == entry["kind"] and entries[-1]["text"] == entry["text"]:
        return entries
    return [*entries, {**entry, "saved_at": datetime.now(UTC).isoformat(timespec="microseconds")}]


@with_config(ConfigDict(extra="forbid"))
class GoalEdits(TypedDict, total=False):
    """Only supplied fields change. Null clears an estimate, note, bookmark, recipe list, setup or decorating look."""

    title: Name
    priority: Annotated[int, Field(ge=1, le=5)]
    minutes: Minutes | None
    done: StrictBool
    paused: StrictBool
    note: Note | None
    bookmark: Note | None
    crafts: CraftingList | None
    setup: SavedSetup | None
    look: DecoratingLook | None
    story_entry: GoalStoryEntry


def normalize_goal_edits(changes: GoalEdits, *, completed: bool) -> GoalEdits:
    """Finish and reopen clear a pause. A pause alone never undoes a completion."""
    if not changes:
        raise ValueError("Choose at least one goal field to change.")
    if changes.get("paused") and changes.get("done", completed):
        raise ValueError("Reopen a completed goal before putting it away.")
    if "done" in changes and "paused" not in changes:
        return {**changes, "paused": False}
    return changes
