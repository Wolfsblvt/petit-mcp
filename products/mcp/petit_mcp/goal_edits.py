"""Fields and state changes shared by the local and community goal journals."""

from datetime import UTC, datetime
from typing import Annotated, Literal, TypedDict
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, StrictBool, StringConstraints, with_config

from .collection import Name, Note
from .decorating import DecoratingLook
from .gathering import SavedSetup
from .planning import Minutes
from .recipes import CraftingList

EDIT_GOAL_DESCRIPTION = """Change only supplied fields. Append one report in the player's words under changes.story_entry.
For example, to record a failed attempt on a goal with ID bridge, pass
{"id": "bridge", "changes": {"story_entry": {"kind": "attempt", "text": "No luck at dusk."}}}
Use kind "guess" for a theory. Null clears minutes, note, bookmark, crafts, setup or look.
Set paused to true to put an unfinished goal away until paused is false. This releases its time and linked supplies
without changing counts. Use skip_goal_ids for just one visit. Set done to false to reopen.
Use add_journal_page to add a later page to the story, journal_page to set the original, or remove_journal_page to unlink one.
Pass only scope and entry_id from search_journal_pages. Unlinking keeps the page."""


class GoalPage(BaseModel):
    """The exact scope and entry_id returned by search_journal_pages."""

    model_config = ConfigDict(extra="forbid")
    scope: Annotated[str, Field(pattern=r"^(personal|[a-zA-Z0-9_-]{1,80}/[0-9]{1,24})$")]
    entry_id: UUID

    @property
    def key(self) -> tuple[str, str]:
        return self.scope, str(self.entry_id)


def attach_goal_pages(goals: list[dict], rows, *, recall: bool = False) -> None:
    """Project ordered links from the current page rows. Only a recall request needs the words."""
    by_id = {goal["id"]: goal for goal in goals}
    for row in rows:
        goal = by_id[row["goal_id"]]
        page = {"scope": row["scope"], "entry_id": row["entry_id"]}
        if recall:
            page.update(title=row["title"], recorded_at=row["recorded_at"], happened_at=row["happened_at"],
                        player_text=row["player_text"], agent_note=row["agent_note"], correction=row["correction"])
            if "page_kind" in row.keys() and row["page_kind"]:
                page["page_kind"] = row["page_kind"]
        if row["position"] == 0:
            goal["journal_page"] = page
        else:
            goal.setdefault("supporting_journal_pages", []).append(page)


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
    journal_page: GoalPage | None
    add_journal_page: GoalPage
    remove_journal_page: GoalPage


def normalize_goal_edits(changes: GoalEdits, *, completed: bool) -> GoalEdits:
    """Finish and reopen clear a pause. A pause alone never undoes a completion."""
    if not changes:
        raise ValueError("Choose at least one goal field to change.")
    if len(changes.keys() & {"journal_page", "add_journal_page", "remove_journal_page"}) > 1:
        raise ValueError("Make one journal page change at a time.")
    if changes.get("paused") and changes.get("done", completed):
        raise ValueError("Reopen a completed goal before putting it away.")
    if "done" in changes and "paused" not in changes:
        return {**changes, "paused": False}
    return changes
