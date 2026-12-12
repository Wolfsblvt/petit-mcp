"""Use the tasks a player identifies on their boards to choose an activity for this session."""

from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, StrictBool

from . import catalogue
from .collection import Name
from .farming import named, rows
from .omnidex_rewards import thresholds


class VisibleTask(BaseModel):
    """One displayed task. A set number can distinguish similar Footprints objectives."""

    model_config = ConfigDict(extra="forbid")
    board: Literal["footprints", "footprints-starter", "mingle", "bazaar-first-tasks"]
    title: Name
    set_number: Annotated[int, Field(ge=1)] | None = None
    done: StrictBool = False


class Checklist(BaseModel):
    """The player's current selection and optional total from the one-time Bazaar milestone screen."""

    model_config = ConfigDict(extra="forbid")
    tasks: Annotated[list[VisibleTask], Field(max_length=100)] = Field(default_factory=list)
    bazaar_first_completed: Annotated[int, Field(ge=0)] | None = None


def matches(task, table, language):
    options = []
    query = catalogue.name_key(task.title)
    for row in rows(table, task.board):
        if task.set_number is not None and task.set_number != row.get("set"):
            continue
        if query not in catalogue.title_keys(row.get("task"), language) | catalogue.title_keys(row.get("goal"), language):
            continue
        title = catalogue.localized(row.get("task"), language)
        if not title:
            continue
        objective = row.get("goal") or (row["task"] if task.board == "mingle" else None)
        record = {"board": task.board, "title": title, "action": catalogue.localized(objective, language),
                  "note": catalogue.localized(row.get("note"), language), "listed_rewards": named(row.get("reward"), language)}
        if task.board in ("footprints", "footprints-starter"):
            amounts = [r.get("qty") for r in named(row.get("reward"), "eng") if r["name"] == "Snowspring Archiboo"]
            if len(amounts) == 1 and type(amounts[0]) is int and amounts[0] > 0:
                record["snowfall_archiboos"] = amounts[0]
        if not record["action"]:
            continue
        canonical = catalogue.name_key(catalogue.localized(objective, "eng"))
        matching = next((sets for action, entry, sets in options if action == canonical and entry == record), None)
        if matching is None:
            matching = []
            options.append((canonical, record, matching))
        if type(row.get("set")) is int and row["set"] not in matching:
            matching.append(row["set"])
    return [(action, {**entry, **({"listed_sets": sets} if sets else {})}) for action, entry, sets in options]


async def plan(report: Checklist, language):
    """Resolve the reported board entries and group open tasks by their underlying activity."""
    reference = await catalogue.fetch("/datasets/daily-tasks", langs="eng" if language == "eng" else f"{language},eng")
    table = reference.pop("data", {})
    if reference["status"] != "ok":
        return {**reference, "player_report": report.model_dump(exclude_none=True)}
    if not any(rows(table, section) for section in ("footprints", "footprints-starter", "mingle", "bazaar-first-tasks", "bazaar-first-rewards")):
        return {**reference, "status": "source_schema_changed"}
    resolved = {}
    unresolved = []
    for index, task in enumerate(report.tasks):
        options = matches(task, table, language)
        if len(options) != 1:
            unresolved.append({**task.model_dump(), "report_indices": [index],
                               "status": "choose_objective" if options else "no_match",
                               "choices": [entry for _, entry in options]})
            continue
        objective, entry = options[0]
        identity = (task.board, entry["title"], objective)
        # A player can name the same task by title and by objective. Reopening must update both reports.
        current = resolved.setdefault(identity, {**entry, "done": False, "report_indices": []})
        current["report_indices"].append(index)
        current["done"] |= task.done

    groups = {}
    for (board, title, objective), entry in resolved.items():
        if not entry["done"]:
            group = groups.setdefault(objective or (board, title), {"action": entry["action"], "tasks": []})
            group["tasks"].append(entry)
    activities = sorted(groups.values(), key=lambda group: -len(group["tasks"]))
    result = {**reference, "activities": activities, "reported_done": [r for r in resolved.values() if r["done"]],
              "unresolved": unresolved, "coverage": "Current session only. Tasks and completion come from the player. "
                  "Footprints rewards shown for Season of Snowfall depend on the active season. Task durations are unknown."}
    if report.bazaar_first_completed is not None:
        milestones = [row for row in rows(table, "bazaar-first-rewards") if type(row.get("count")) is int]
        result["one_time_bazaar_milestones"] = thresholds(milestones, report.bazaar_first_completed, "count", language)
    return result


async def include(suggestions, report: Checklist, language):
    """Add the best action from the reported checklist to a play plan."""
    result = await plan(report, language)
    activities = result.get("activities", [])
    if activities:
        first = activities[0]
        reason = ("Several open tasks you reported list this activity. Check each counter after doing it."
                  if len(first["tasks"]) > 1 else "This is the first open task you reported with a confirmed objective.")
        suggestions.insert(0, {"action": first["action"], "reason": reason, "source": "player checklist and Miracle Parade",
                               "daily_tasks": first["tasks"]})
    elif pending := next((r for r in result.get("unresolved", []) if not r["done"]), None):
        suggestions.insert(0, {"action": f"Check the objective shown for {pending['title']}.",
                               "reason": "This task title has more than one listed objective." if pending["choices"]
                                         else "The public table has no confirmed objective for this selection.",
                               "source": "player checklist and Miracle Parade", "task_to_check": pending})
    return result
