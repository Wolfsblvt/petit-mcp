"""Use the player's priorities and estimates to fit goals into one play session."""

from collections.abc import Iterable
from itertools import islice
from typing import Annotated, Any, Literal, NotRequired, TypedDict

from pydantic import BaseModel, ConfigDict, Field, StrictBool, with_config

from .catalogue import name_key
from .hunting import sighting_filters, sighting_label
from .progress import CollectionFocus

MAX_MINUTES = 1440
OTHER_GOALS_SHOWN = 12
Minutes = Annotated[int, Field(ge=1, le=MAX_MINUTES)]


def is_open_goal(goal: dict) -> bool:
    """Only active ideas belong in visit suggestions and ingredient reservations."""
    return not goal["done"] and not goal.get("paused")


def goals_for_planet(goals: list[dict], uid: str | None, server: str | None, roles: list[dict]) -> list[dict]:
    """A setup belongs to its observed planet, even when general goals are shared."""
    selected = None
    if uid is not None and server is not None:
        selected = {"uid": uid, "server": server}
    elif len(roles) == 1:
        selected = {"uid": roles[0]["uid"], "server": roles[0]["server"]}
    return [goal for goal in goals if is_open_goal(goal) and
            (not goal.get("setup") or goal["setup"]["planet"] == selected)]


def known_planets(observed: list[dict], saved: list[dict]) -> list[dict]:
    """Add planets the player only told us about. They carry no reading date, because nothing was observed."""
    seen = {(role["uid"], role["server"]) for role in observed}
    return [*observed, *({"uid": role["uid"], "server": role["server"], "last_seen": None, "source": "player_records"}
                         for role in saved if (role["uid"], role["server"]) not in seen)]


def journal_page_hint(goal_id: str | None) -> dict:
    """Wishes also live in journal pages. Say so with a list of goals, not with one goal opened by ID."""
    return {} if goal_id else {"also_check": "A wish or promise may sit in a journal page instead of a goal. Before saying nothing else "
                                             "was saved, look with search_journal_pages: once with each planet, once without for personal pages."}


def goal_list(goals: list[dict], query: str | None, goal_id: str | None = None) -> dict:
    """The player's goals that hold these words. When none do, name the open ones: a goal keeps the words and language it was saved in."""
    found = find_goals(goals, query, goal_id)
    answer = {"source": "player journal", "query": query, "goals": found}
    others = [goal for goal in goals if is_open_goal(goal)] if query and goal_id is None and not found else []
    if others:
        answer["other_open_goals"] = [{"id": goal["id"], "title": goal["title"]} for goal in others[:OTHER_GOALS_SHOWN]]
        answer["other_open_goals_total"] = len(others)
        answer["other_open_goals_note"] = ("None holds these words. One may mean the same thing in another language or under a nickname. "
                                           "Use it when the meaning is plain and say which one, or ask. Never treat a merely similar goal as theirs.")
    return {**answer, **journal_page_hint(goal_id)}


def find_goals(goals: list[dict], query: str | None, goal_id: str | None = None) -> list[dict]:
    """Recall recent stopping points without changing the order used to plan a visit."""
    if goal_id is not None:
        goals = [goal for goal in goals if goal["id"] == goal_id]
    words = name_key(query or "").split()
    goals = [{**goal, **bookmark_fields(goal)} if goal.get("bookmark") else goal for goal in goals]
    if words:
        def matches(goal: dict) -> bool:
            labels = [goal.get(key, "") for key in ("title", "note", "bookmark", "sighting_label")]
            labels.extend(goal.get("crafts", {}))
            labels.extend(entry["text"] for entry in goal.get("story_entries", []))
            if setup := goal.get("setup"):
                labels.append(setup.get("name", ""))
                labels.extend(row["name"] for row in setup["requirements"])
            if look := goal.get("look"):
                labels.extend([look.get("feel", ""), look.get("set", ""), look.get("place", "")])
            text = name_key(" ".join(labels))
            return all(word in text for word in words)

        goals = [goal for goal in goals if matches(goal)]
    return sorted(goals, key=lambda goal: goal.get("bookmarked_at", ""), reverse=True)


@with_config(ConfigDict(extra="allow"))
class Recommendation(TypedDict):
    """A first move can carry additional evidence specific to a goal, market or collection."""

    action: str
    reason: str
    source: str | None


class DeferredGoal(TypedDict):
    goal_id: str
    title: str
    estimated_minutes: int


class AddedGoal(DeferredGoal):
    """The shortest visit that keeps all scheduled goals and fits one more."""

    visit_minutes: int


class SessionBudget(TypedDict):
    """Time assigned to goals, including work that still needs a player estimate."""

    available_minutes: int
    planned_minutes: int
    remaining_minutes: int
    ordered_goal_ids: list[str]
    goals_without_estimates: list[dict[str, str]]
    goals_outside_budget: int
    goals_that_did_not_fit: list[DeferredGoal]
    next_first_goal: NotRequired[DeferredGoal]
    next_added_goal: NotRequired[AddedGoal]
    minutes_to_include: NotRequired[dict[str, int]]
    coverage: str


class SessionSettings(TypedDict):
    minutes: int | None
    minutes_source: str
    collection_focus: CollectionFocus
    collection_focus_source: str
    prioritize_reward: bool
    prioritize_reward_source: str


class FirstChoice(TypedDict):
    """Keep the chosen goal's context here only when timing keeps it out of the moves."""

    goal_id: str
    title: NotRequired[str]
    status: Literal["scheduled", "skipped", "needs_estimate", "outside_budget", "not_open"]
    note: NotRequired[str]
    bookmark: NotRequired[str]
    bookmarked_at: NotRequired[str]
    sighting: NotRequired[dict]
    sighting_label: NotRequired[str]


class FirstChoiceEffect(TypedDict):
    """Compare two orders for the same visit, including the same skips and time estimates."""

    added_goal_ids: list[str]
    displaced_goal_ids: list[str]
    remaining_minutes_change: int | None
    summary: str


class OtherGoal(TypedDict):
    """An eligible alternative outside an untimed visit's three recommendations."""

    goal_id: str
    title: str
    estimated_minutes: int | None


class BookmarkOffer(TypedDict):
    """A possible first move, separate from the goals already using the player's time."""

    goal_id: str
    title: str
    bookmark: str
    bookmarked_at: str
    note: NotRequired[str]
    preview: str
    needs_time: bool
    sighting: NotRequired[dict]
    sighting_label: NotRequired[str]


def bookmark_fields(goal: dict) -> dict:
    """A plain note stays readable even when its text resembles an incomplete clue."""
    fields = {"bookmark": goal["bookmark"], "bookmarked_at": goal["bookmarked_at"]}
    command, _, query = goal["bookmark"].lower().partition(" ")
    if command == "hint":
        try:
            fields["sighting"] = sighting_filters(query)
            fields["sighting_label"] = sighting_label(fields["sighting"])
        except ValueError:
            return fields
    return fields


class GoalPlan(TypedDict):
    """One visit's goal choices and time budget, shared by both servers."""

    session_plan: SessionBudget | None
    open_goals: int
    skipped_goals: list[dict[str, str]]
    visit_estimates: dict[str, int]
    first_choice: NotRequired[FirstChoice | None]
    first_choice_effect: NotRequired[FirstChoiceEffect | None]
    first_goal_previews: NotRequired[dict[str, str] | None]
    bookmark_offer: NotRequired[BookmarkOffer | None]
    saved_goal_crafts: NotRequired[dict[str, dict[str, int]] | None]
    saved_goal_setups: NotRequired[dict[str, dict[str, Any]] | None]
    other_open_goals: NotRequired[list[OtherGoal] | None]


class PlayPlan(GoalPlan):
    """Common first-move result for an MCP client."""

    recommendations: list[Recommendation]
    first_days: NotRequired[dict[str, Any] | None]
    write_allowed: bool
    session_settings: SessionSettings
    matching_planets: list[dict[str, Any]]
    coverage: str
    reward_status: NotRequired[str | None]
    reward_message: NotRequired[str | None]
    seed_plan: NotRequired[dict[str, Any] | None]
    target_dough: NotRequired[int | None]
    home_only: NotRequired[bool | None]
    skip_buyer_codes: NotRequired[list[str] | None]
    crafts_before_sale: NotRequired[dict[str, int] | None]
    harvest_comparison: NotRequired[dict[str, Any] | None]
    daily_plan: NotRequired[dict[str, Any] | None]
    suggest_task_search: NotRequired[bool]
    plot_plan: NotRequired[dict[str, Any] | None]
    outing_plan: NotRequired[dict[str, Any] | None]
    birthday_plan: NotRequired[dict[str, Any] | None]
    neighbor_round: NotRequired[dict[str, Any] | None]
    saved_bag: NotRequired[dict[str, Any] | None]


class HomeCropPeriod(TypedDict):
    observed_at: str
    period_ends_unix: NotRequired[int]
    period_expired: NotRequired[bool]


class PrivatePlayPlan(PlayPlan):
    market_status: str
    market_refresh_available: NotRequired[bool]
    planet_card_refresh_available: NotRequired[bool]
    home_crop_period: NotRequired[HomeCropPeriod | None]
    reading_times: NotRequired[dict[str, str] | None]
    market_scope: NotRequired[str | None]
    refresh_warnings: NotRequired[dict[str, Any] | None]
    recorded_harvest: NotRequired[dict[str, Any] | None]


def choose_planet_move(roles: list[dict]) -> Recommendation:
    """Keep useful general plans while asking which planet to use for personal suggestions."""
    return {"action": "Choose the planet you want to play on.",
            "reason": f"{len(roles)} planets match. Select one to use its collections and Neighbor history.",
            "source": "saved planet records"}


class PlayPreferences(BaseModel):
    """Omit a preference to preserve it, or send null to clear it."""

    model_config = ConfigDict(extra="forbid")
    default_minutes: Minutes | None = None
    collection_focus: CollectionFocus | None = None
    prioritize_reward: StrictBool | None = None


def session_settings(saved: dict, minutes: int | None, focus: CollectionFocus | None, prioritize_reward: bool | None = None) -> SessionSettings:
    """Identify both the effective settings and where this play session got them."""
    settings: SessionSettings = {"minutes": saved.get("default_minutes"),
                "minutes_source": "saved" if "default_minutes" in saved else "unspecified",
                "collection_focus": saved.get("collection_focus", "nearest_finish"),
                "collection_focus_source": "saved" if "collection_focus" in saved else "default",
                "prioritize_reward": saved.get("prioritize_reward", False),
                "prioritize_reward_source": "saved" if "prioritize_reward" in saved else "default"}
    if minutes is not None:
        settings.update(minutes=minutes, minutes_source="session")
    if focus is not None:
        settings.update(collection_focus=focus, collection_focus_source="session")
    if prioritize_reward is not None:
        settings.update(prioritize_reward=prioritize_reward, prioritize_reward_source="session")
    return settings


def _minutes_to_include(ranked: list[dict], scheduled: set[str], target: str) -> int | None:
    """Shortest visit for this goal and all scheduled ones, without changing rank order."""
    required = 0
    for goal in reversed(ranked):
        duration = goal["minutes"]
        if duration is None:
            continue
        # The suffix needs at least 'required' minutes. An earlier goal that fits
        # that much time will always be taken, so budget for it too.
        if goal["id"] == target or goal["id"] in scheduled or duration <= required:
            required += duration
            if required > MAX_MINUTES:
                return None
    return required


def _put_first(usual: list[dict], first: dict | None) -> Iterable[dict]:
    # A preview can stop as soon as the visit fills.
    if first is not None:
        yield first
    yield from (goal for goal in usual if goal is not first)


def _fit(ranked: Iterable[dict], minutes: int | None) -> list[dict]:
    """Use one selection rule for the actual schedule and its alternatives."""
    if minutes is None:
        return list(islice(ranked, 3))
    picked = []
    for goal in ranked:
        duration = goal["minutes"]
        if duration is not None and duration <= minutes:
            picked.append(goal)
            minutes -= duration
            if not minutes:
                break
    return picked


def _first_choice_effect(selected: list[dict], previous: list[dict], minutes: int | None,
                         *, preview: bool = False) -> FirstChoiceEffect:
    current = {row["id"]: row["title"] for row in selected}
    original = {row["id"]: row["title"] for row in previous}
    added = [key for key in current if key not in original]
    displaced = [key for key in original if key not in current]
    change = None
    if minutes is not None:
        change = sum(g["minutes"] for g in previous) - sum(g["minutes"] for g in selected)
    if not added and not displaced:
        if preview:
            summary = "Already first in this plan." if selected == previous else "Same goals, in a different order."
        else:
            summary = ("Already first in your usual order." if selected == previous
                       else "Same goals as usual, in a different order.")
    else:
        group = "this visit" if minutes is not None else "your first three goals"
        new = ", ".join(f"“{current[key]}”" for key in added)
        old = ", ".join(f"“{original[key]}”" for key in displaced)
        if added and displaced:
            verb = "takes" if len(added) == 1 else "take"
            action = "would replace" if preview else f"{verb} the place of"
            summary = f"For {group}, {new} {action} {old}."
        elif added:
            summary = f"You could also fit {new} into {group}." if preview else f"You can also fit {new} into {group}."
        else:
            verb = "would leave" if preview else "leaves"
            summary = f"This {verb} {old} out of {group}."
        if preview and change:
            before = minutes - sum(g["minutes"] for g in previous)
            summary += f" You’d have {before + change} min free instead of {before}."
        elif change:
            direction = "more" if change > 0 else "fewer"
            unit = "minute" if abs(change) == 1 else "minutes"
            summary += f" That leaves {abs(change)} {direction} {unit} free."
    return {"added_goal_ids": added, "displaced_goal_ids": displaced, "remaining_minutes_change": change,
            "summary": summary}


def _preview_first(goal: dict, usual: list[dict], picked: list[dict], minutes: int | None) -> str:
    """Compare with the displayed plan, even if it already has a first choice."""
    duration = goal["minutes"]
    if minutes is not None:
        if duration is None:
            return "Give this goal a time estimate to fit it into your visit."
        if duration > minutes:
            return f"This goal needs {duration} min. Your visit allows {minutes} min."
    trial = _fit(_put_first(usual, goal), minutes)
    return _first_choice_effect(trial, picked, minutes, preview=True)["summary"]


def _goal_notes(goal: dict) -> dict:
    """Carry the player's own words when a goal moves into or out of today's budget."""
    fields = bookmark_fields(goal) if goal.get("bookmark") else {}
    if goal.get("note"):
        fields["note"] = goal["note"]
    return fields


def plan_goals(active: list[dict], minutes: int | None, skip_goal_ids: list[str] | None = None,
               visit_estimates: dict[str, int] | None = None, first_goal_id: str | None = None
               ) -> tuple[list[dict], GoalPlan]:
    """Return recommended goals in play order and account for the shared time budget."""
    excluded = set(skip_goal_ids or ())
    # Keep estimates for a skipped goal so bringing it back restores the same visit.
    estimates = {g["id"]: visit_estimates[g["id"]] for g in active if visit_estimates and g["id"] in visit_estimates}
    skipped = [{"goal_id": g["id"], "title": g["title"]} for g in active if g["id"] in excluded]
    eligible = [{**g, "minutes": estimates.get(g["id"], g["minutes"])} for g in active if g["id"] not in excluded]
    details: GoalPlan = {"session_plan": None, "open_goals": len(active), "skipped_goals": skipped,
                         "visit_estimates": estimates}
    # A saved project is not a request to price a harvest or contact the catalogue.
    saved = {g["id"]: g["crafts"] for g in active if g.get("crafts")}
    if saved:
        details["saved_goal_crafts"] = saved
    setups = {g["id"]: g["setup"] for g in active if g.get("setup")}
    if setups:
        details["saved_goal_setups"] = setups
    if minutes is None:
        usual = sorted(eligible, key=lambda g: -g["priority"])
    else:
        # Within a priority, shorter tasks leave room for another goal. Equal ones keep the order they were added in.
        usual = sorted(eligible, key=lambda g: (-g["priority"], g["minutes"] is None, g["minutes"] or 0))
    preferred = next((g for g in usual if g["id"] == first_goal_id), None)
    ranked = list(_put_first(usual, preferred)) if preferred else usual
    picked = _fit(ranked, minutes)
    if first_goal_id is not None and picked and picked[0]["id"] == first_goal_id:
        details["first_choice_effect"] = _first_choice_effect(picked, _fit(usual, minutes), minutes)
    if len(usual) > 1:
        details["first_goal_previews"] = {g["id"]: _preview_first(g, usual, picked, minutes) for g in usual}

    # A skip is intentional. Don't substitute a different bookmark when the latest one is skipped.
    recent = max((g for g in active if g.get("bookmark")), key=lambda g: g["bookmarked_at"], default=None)
    if (recent and first_goal_id is None and recent["id"] not in excluded
            and (not picked or picked[0]["id"] != recent["id"])):
        key = recent["id"]
        goal = next(g for g in eligible if g["id"] == key)
        preview = (details.get("first_goal_previews") or {}).get(key) or _preview_first(goal, usual, picked, minutes)
        details["bookmark_offer"] = {
            "goal_id": key, "title": goal["title"], **_goal_notes(goal), "preview": preview,
            "needs_time": minutes is not None and (goal["minutes"] is None or goal["minutes"] > minutes),
        }

    if minutes is None and len(ranked) > len(picked):
        details["other_open_goals"] = [
            {"goal_id": g["id"], "title": g["title"], "estimated_minutes": g["minutes"]}
            for g in ranked[len(picked):]
        ]
    remaining = minutes
    unknown = []
    outside_budget = []
    next_first = None
    selected = []
    scheduled = {g["id"] for g in picked}
    for goal in ranked if minutes is not None else picked:
        duration = goal["minutes"]
        if goal["id"] not in scheduled:
            if duration is None:
                unknown.append({"goal_id": goal["id"], "title": goal["title"]})
                continue
            deferred = {"goal_id": goal["id"], "title": goal["title"], "estimated_minutes": duration}
            outside_budget.append(deferred)
            # Only goals passed over before the first pick can displace it. Keep rank order on ties.
            if not selected and (next_first is None or duration < next_first["estimated_minutes"]):
                next_first = deferred
            continue
        if remaining is not None:
            remaining -= duration
        move = {"action": goal["title"], "source": "player goal", "goal_id": goal["id"],
                "reason": f"Player priority {goal['priority']}/5.", "estimated_minutes": duration}
        if goal["id"] == first_goal_id:
            move["reason"] = "Your first choice for this visit. " + move["reason"]
        if goal["id"] in estimates:
            move["reason"] += " Using your estimate for this visit."
        if goal.get("setup"):
            move["reason"] += " Recheck the saved setup checklist against this planet’s dated bag."
        move.update(_goal_notes(goal))
        selected.append(move)
    if first_goal_id is not None:
        # A requested goal goes to the front of its group, even when it did not fit.
        choice: FirstChoice = {"goal_id": first_goal_id, "status": "not_open"}
        if selected and selected[0]["goal_id"] == first_goal_id:
            choice.update(title=selected[0]["action"], status="scheduled")
        elif preferred:
            choice.update(title=preferred["title"], **_goal_notes(preferred))
            choice["status"] = "needs_estimate" if preferred["minutes"] is None else "outside_budget"
        elif omitted := next((g for g in skipped if g["goal_id"] == first_goal_id), None):
            choice.update(title=omitted["title"], status="skipped")
        details["first_choice"] = choice
    if minutes is None:
        return selected, details
    ordered = [s["goal_id"] for s in selected]
    extensions = {}
    addition = None
    for goal in outside_budget:
        total = _minutes_to_include(ranked, scheduled, goal["goal_id"])
        if total is None:
            continue
        extensions[goal["goal_id"]] = total
        if ordered and (addition is None or total < addition["visit_minutes"]):
            addition = {**goal, "visit_minutes": total}
    details["session_plan"] = {
        "available_minutes": minutes, "planned_minutes": minutes - remaining,
        "remaining_minutes": remaining, "ordered_goal_ids": ordered,
        "goals_without_estimates": unknown, "goals_outside_budget": len(outside_budget),
        "goals_that_did_not_fit": outside_budget,
        **({"next_first_goal": next_first} if next_first else {}),
        **({"minutes_to_include": extensions} if extensions else {}),
        **({"next_added_goal": addition} if addition else {}),
        "coverage": "Player-estimated goal time. Market visits, collection suggestions and travel have no time allocated."}
    return selected, details
