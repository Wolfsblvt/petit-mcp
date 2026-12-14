"""Fields and state changes shared by the local and community goal journals."""

from typing import Annotated, TypedDict

from pydantic import ConfigDict, Field, StrictBool, with_config

from .collection import Name, Note
from .planning import Minutes
from .recipes import CraftingList


@with_config(ConfigDict(extra="forbid"))
class GoalEdits(TypedDict, total=False):
    """Only supplied fields change. Null clears an estimate, note, bookmark or recipe list."""

    title: Name
    priority: Annotated[int, Field(ge=1, le=5)]
    minutes: Minutes | None
    done: StrictBool
    paused: StrictBool
    note: Note | None
    bookmark: Note | None
    crafts: CraftingList | None


def normalize_goal_edits(changes: GoalEdits, *, completed: bool) -> GoalEdits:
    """Finish and reopen clear a pause. A pause alone never undoes a completion."""
    if not changes:
        raise ValueError("Choose at least one goal field to change.")
    if changes.get("paused") and changes.get("done", completed):
        raise ValueError("Reopen a completed goal before putting it away.")
    if "done" in changes and "paused" not in changes:
        return {**changes, "paused": False}
    return changes
