"""Use the tasks a player identifies on their boards to choose an activity for this session."""

from datetime import UTC, datetime
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, ValidationError

from . import catalogue
from .collection import Name
from .farming import named, rows
from .omnidex_rewards import thresholds

FIRST_VISIT = "Look for one activity on two task boards."

Board = Literal["footprints", "footprints-starter", "mingle", "bazaar-first-tasks"]
BOARD_NAMES = {"footprints": "Footprints", "footprints-starter": "Starter Footprints",
               "mingle": "Mingle", "bazaar-first-tasks": "First Bazaar"}
FOOTPRINT_BOARDS = ("footprints", "footprints-starter")
COOK_A_DISH = "cook a dish"
NEIGHBOR_TASK_FOLLOW_UP = {
    "give gifts to neighbors": {
        "tool": "plan_neighbor_gift_round",
        "guidance": "Use the selected planet and the player's game server or exact reset in clock to skip reported gifts. "
                    "Use gifted_since for an explicit custom round start. "
                    "Confirm the current counter in game.",
    },
    "chat with neighbors": {
        "tool": "plan_neighbor_round",
        "guidance": "Use the selected planet to find whom to visit. "
                    "Ask which chats counted on the current board before treating them as done.",
    },
}


class VisibleTask(BaseModel):
    """One displayed task. A set number can distinguish similar Footprints objectives."""

    model_config = ConfigDict(extra="forbid")
    board: Board
    title: Name
    set_number: Annotated[int, Field(ge=1)] | None = None
    done: StrictBool = False
    confirmed_at: AwareDatetime | None = Field(default=None, description="When the player rechecked this counter in game.")


class Checklist(BaseModel):
    """The player's current selection and optional total from the one-time Bazaar milestone screen."""

    model_config = ConfigDict(extra="forbid")
    tasks: Annotated[list[VisibleTask], Field(max_length=100)] = Field(default_factory=list)
    bazaar_first_completed: Annotated[int, Field(ge=0)] | None = None
    skip_guide: StrictBool = Field(default=False, description="Plan from the reported counters without looking up task objectives or rewards.")
    source: Literal["player_report", "screenshot"] = Field(
        default="player_report", description="How the player supplied the checklist. Use screenshot for visible counters.")
    observed_at: AwareDatetime | None = Field(
        default=None, description="When the player saw these counters or took the screenshot. Omit if unknown.")

    def observation(self) -> dict:
        """Dates and origin travel with the result even when the guide is unavailable."""
        return self.model_dump(mode="json", include={"source", "observed_at"}, exclude_none=True)

    def completion(self, task: VisibleTask) -> bool | None:
        """An unread screenshot checkmark supplies neither an open nor a completed counter."""
        return None if self.source == "screenshot" and "done" not in task.model_fields_set else task.done

    def player_report(self) -> dict:
        return self.model_dump(mode="json", exclude_none=True, exclude_unset=self.source == "screenshot")

    def evidence_note(self) -> str:
        if self.observed_at:
            origin = "Screenshot taken" if self.source == "screenshot" else "Board reported"
            return f" {origin} {self.observed_at.isoformat()}. Check the current counters in game."
        if self.source == "screenshot":
            return " Screenshot date unknown. Check the current counters in game."
        return ""

    def needs_current_board(self, task: VisibleTask, now: datetime, game_day_start: datetime | None = None) -> bool:
        """Use the game-day boundary when known, or use the evidence date as a prompt to check."""
        if self.source != "screenshot" and self.observed_at is None and task.confirmed_at is None:
            return False
        seen = task.confirmed_at or self.observed_at
        if seen is None:
            return True
        if game_day_start is not None and task.board in FOOTPRINT_BOARDS:
            return seen > now or seen < game_day_start
        return seen > now or seen.date() != now.astimezone(seen.tzinfo).date()


def _entries(table: dict, board: Board, language: str, set_number: int | None = None, exact: str | None = None):
    """Keep translated and English names together when identical counters occur in several sets."""
    options = []
    for row in rows(table, board):
        if set_number is not None and set_number != row.get("set"):
            continue
        title = catalogue.localized(row.get("task"), language)
        if not isinstance(title, str) or not title.strip():
            continue
        objective = row.get("goal") or (row["task"] if board == "mingle" else None)
        aliases = catalogue.title_keys(row["task"], language) | catalogue.title_keys(objective, language)
        if exact and exact not in aliases:
            continue
        record = {"board": board, "title": title, "action": catalogue.localized(objective, language),
                  "note": catalogue.localized(row.get("note"), language), "listed_rewards": named(row.get("reward"), language)}
        if board in FOOTPRINT_BOARDS:
            amounts = [r.get("qty") for r in named(row.get("reward"), "eng") if r["name"] == "Snowspring Archiboo"]
            if len(amounts) == 1 and type(amounts[0]) is int and amounts[0] > 0:
                record["snowfall_archiboos"] = amounts[0]
        if not isinstance(record["action"], str) or not record["action"].strip():
            continue
        canonical = catalogue.name_key(catalogue.localized(objective, "eng"))
        matching = next((sets for action, entry, keys, sets in options
                         if action == canonical and entry == record and aliases == keys), None)
        if matching is None:
            matching = []
            options.append((canonical, record, aliases, matching))
        if type(row.get("set")) is int and row["set"] > 0 and row["set"] not in matching:
            matching.append(row["set"])
    for action, entry, aliases, sets in options:
        if sets:
            entry["listed_sets"] = sets
        yield action, entry, aliases


def matches(task: VisibleTask, table: dict, language: str):
    query = catalogue.name_key(task.title)
    return [(action, entry) for action, entry, _ in _entries(table, task.board, language, task.set_number, query)]


async def _load(language: str) -> tuple[dict, dict]:
    reference = await catalogue.fetch("/datasets/daily-tasks", langs="eng" if language == "eng" else f"{language},eng")
    table = reference.pop("data", {})
    if reference["status"] == "ok" and not any(rows(table, section) for section in (*BOARD_NAMES, "bazaar-first-rewards")):
        reference["status"] = "source_schema_changed"
    return reference, table


def _selection(entry: dict, entries: list, requested_set: int | None = None) -> dict | None:
    """Prefer a name, then a set-specific name or exact objective if two counters share a title."""
    for title in dict.fromkeys((entry["title"], entry["action"])):
        try:
            task = VisibleTask(board=entry["board"], title=title)
        except ValidationError:
            continue
        key = catalogue.name_key(task.title)
        variants = [other for _, other, keys in entries if key in keys]
        if requested_set is None and len(variants) == 1:
            return task.model_dump(exclude_defaults=True)
        for number in [requested_set] if requested_set else entry.get("listed_sets", []):
            if sum(number in other.get("listed_sets", []) for other in variants) == 1:
                return {"board": task.board, "title": task.title, "set_number": number}
    return None


async def search(query: str | None, language: str, board: Board | None = None, *, shared_only: bool = False) -> dict:
    """Search the guide locally. Offer a checklist input only when the planner can identify that counter."""
    key = catalogue.name_key(query)
    if not key and not shared_only:
        raise ValueError("Give a search word or request shared objectives.")
    reference, table = await _load(language)
    if reference["status"] != "ok":
        return reference
    matches = []
    groups = {}
    matching = set()
    for name in BOARD_NAMES:
        if board and board != name and not shared_only:
            continue
        entries = list(_entries(table, name, language))
        for action, entry, aliases in entries:
            set_match = next((n for n in entry.get("listed_sets", []) if key == f"set {n}"), None)
            hit = not key or set_match or any(key in field for field in (*aliases, name, BOARD_NAMES[name].casefold()))
            if not shared_only and not hit:
                continue
            if selection := _selection(entry, entries, set_match):
                entry["checklist_task"] = selection
            if set_match:
                entry = {**entry, "listed_sets": [set_match]}
            elif entry.get("listed_sets"):
                # Keep the grouped result for an unnumbered report. Offer only unambiguous numbered inputs.
                entry["set_choices"] = [choice for n in entry["listed_sets"]
                                        if (choice := _selection(entry, entries, n))]
            if not shared_only:
                matches.append(entry)
            elif action:
                # The matching title can be unique to one board. Return the other counters alongside it.
                groups.setdefault(action, []).append(entry)
                if hit and (board is None or board == name):
                    matching.add(action)
    if shared_only:
        def board_count(group):
            return len({entry["board"] for entry in group})

        candidates = (group for action, group in groups.items() if action in matching)
        for group in sorted(candidates, key=board_count, reverse=True):
            if board_count(group) > 1:
                matches.extend(group)
    return {**reference, "matches": matches,
            "coverage": "Reference tasks only. Confirm the board and objective before using checklist_task. "
                        "For a numbered counter use its set_choices entry instead of checklist_task. "
                        "Check seasonal rewards in game."}


async def plan(report: Checklist, language, *, now: datetime | None = None, game_day_start: datetime | None = None):
    """Resolve the reported board entries and group open tasks by their underlying activity."""
    observation = report.observation()
    at = now if now is not None else datetime.now(UTC)
    recheck = {i for i, task in enumerate(report.tasks) if report.needs_current_board(task, at, game_day_start)}
    evidence = {"checklist_observation": observation, **({"recheck_indices": sorted(recheck)} if recheck else {})}
    if report.skip_guide:
        return {"status": "guide_skipped", "player_report": report.player_report(),
                **evidence}
    reference, table = await _load(language)
    if reference["status"] != "ok":
        return {**reference, "player_report": report.player_report(),
                **evidence}
    resolved = {}
    unresolved = []
    for index, task in enumerate(report.tasks):
        if report.completion(task) is None:
            unresolved.append({**task.model_dump(mode="json", exclude_none=True), "done": None, "report_indices": [index],
                               "status": "completion_unknown", "choices": []})
            continue
        options = matches(task, table, language)
        if index in recheck:
            unresolved.append({**task.model_dump(mode="json", exclude_none=True), "report_indices": [index],
                               "status": "needs_confirmation", "choices": [entry for _, entry in options]})
            continue
        if len(options) != 1:
            unresolved.append({**task.model_dump(mode="json", exclude_none=True), "report_indices": [index],
                               "status": "choose_objective" if options else "no_match",
                               "choices": [entry for _, entry in options]})
            continue
        objective, entry = options[0]
        # A title and its objective can name the same counter, but different sets tick independently.
        identity = (task.board, entry["title"], objective, tuple(entry.get("listed_sets", ())))
        current = resolved.setdefault(identity, {**entry, "done": False, "report_indices": []})
        current["report_indices"].append(index)
        current["done"] |= task.done

    groups = {}
    completed = []
    for (board, title, objective, sets), entry in resolved.items():
        # A name alone is not evidence of an extra counter alongside a numbered report.
        if len(sets) > 1 and any((board, title, objective, (n,)) in resolved for n in sets):
            task = report.tasks[entry["report_indices"][0]]
            unresolved.append({**task.model_dump(mode="json", exclude_none=True), "done": entry["done"], "report_indices": entry["report_indices"],
                               "status": "choose_set", "choices": [{**entry, "listed_sets": [n]} for n in sets]})
        elif entry["done"]:
            completed.append(entry)
        else:
            group = groups.setdefault(objective or (board, title), {"action": entry["action"], "tasks": []})
            group["tasks"].append(entry)
            if follow_up := NEIGHBOR_TASK_FOLLOW_UP.get(objective):
                group["follow_up"] = follow_up
            if objective == COOK_A_DISH:
                group["any_dish_counts"] = True
    activities = sorted(groups.values(), key=lambda group: -len(group["tasks"]))
    result = {**reference, "activities": activities, "reported_done": completed, **evidence,
              "unresolved": unresolved, "coverage": "Current session only. Tasks and completion come from the player. "
                  "Footprints rewards shown for Season of Snowfall depend on the active season. Task durations are unknown."}
    if report.bazaar_first_completed is not None:
        milestones = [row for row in rows(table, "bazaar-first-rewards") if type(row.get("count")) is int]
        result["one_time_bazaar_milestones"] = thresholds(milestones, report.bazaar_first_completed, "count", language)
    return result


async def include(suggestions, report: Checklist, language, *, game_day_start: datetime | None = None):
    """Add the best action from the reported checklist to a play plan."""
    result = await plan(report, language, game_day_start=game_day_start)
    source = "screenshot checklist" if report.source == "screenshot" else "player checklist"
    evidence = report.evidence_note()
    recheck = set(result.get("recheck_indices", ()))
    pending = next((task for i, task in enumerate(report.tasks)
                    if i not in recheck and report.completion(task) is False), None)
    if recheck and any(report.completion(report.tasks[i]) is not None for i in recheck):
        reason = "Confirm today’s task board before choosing an activity."
        if game_day_start is not None and any(report.tasks[i].board in FOOTPRINT_BOARDS for i in recheck):
            reason = f"Check your Footprints counters for the game day that started {game_day_start.isoformat(timespec='seconds')}."
        suggestions.append({"action": "Check which screenshot tasks are still open." if report.source == "screenshot"
                            else "Check which saved tasks are still open.",
                            "reason": reason + evidence,
                            "source": source})
    elif pending is None and (unknown := next((task for task in report.tasks if report.completion(task) is None), None)):
        board = BOARD_NAMES[unknown.board]
        where = f"{board} · Set {unknown.set_number}" if unknown.set_number else board
        suggestions.append({"action": f"Check whether “{unknown.title}” is complete.",
                            "reason": f"The screenshot didn’t establish completion. Check {where} in game.",
                            "source": source})
    if result["status"] != "ok":
        if pending:
            board = BOARD_NAMES[pending.board]
            where = f"{board} · Set {pending.set_number}" if pending.set_number else board
            reported = ("This task was open in your screenshot." if report.source == "screenshot" and not pending.confirmed_at
                        else "You marked this task open.")
            reason = reported + (" Check the objective in game." if report.skip_guide else
                                 " The guide is unavailable, so check the objective in game.")
            suggestions.append({"action": f"Check “{pending.title}” on {where}.",
                                "reason": reason + evidence,
                                "source": source})
        return result
    activities = result.get("activities", [])
    if activities:
        first = activities[0]
        reason = ("Several open tasks you reported list this activity. Check each counter after doing it."
                  if len(first["tasks"]) > 1 else "This is the first open task you reported with a confirmed objective.")
        if any(report.tasks[i].confirmed_at for task in first["tasks"] for i in task["report_indices"]):
            reason += " Includes counters you rechecked in game."
        suggestion = {"action": first["action"], "reason": reason + evidence, "source": source + " and Miracle Parade",
                      "daily_tasks": first["tasks"]}
        if follow_up := first.get("follow_up"):
            suggestion["follow_up"] = follow_up
        suggestions.insert(0, suggestion)
    elif pending := next((r for r in result.get("unresolved", [])
                          if r["done"] is False and r["status"] != "needs_confirmation"), None):
        if pending["status"] == "choose_set":
            suggestions.insert(0, {"action": f"Check the set number for {pending['title']}.",
                                   "reason": "This may be the same counter as a numbered task on your checklist." + evidence,
                                   "source": source + " and Miracle Parade", "task_to_check": pending})
            return result
        reason = ("This task title has more than one listed objective." if pending["choices"]
                  else "The public table has no confirmed objective for this selection.")
        suggestions.insert(0, {"action": f"Check the objective shown for {pending['title']}.",
                               "reason": reason + evidence,
                               "source": source + " and Miracle Parade", "task_to_check": pending})
    return result
