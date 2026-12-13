"""Use the player's priorities and estimates to fit goals into one play session."""

from typing import Annotated, Any, NotRequired, TypedDict

from pydantic import BaseModel, ConfigDict, Field, StrictBool, with_config

from .collection import Name, Note

from .progress import CollectionFocus

MAX_MINUTES = 1440
Minutes = Annotated[int, Field(ge=1, le=MAX_MINUTES)]


@with_config(ConfigDict(extra="forbid"))
class GoalEdits(TypedDict, total=False):
    """Only supplied fields change. Null clears the estimate or the note."""

    title: Name
    priority: Annotated[int, Field(ge=1, le=5)]
    minutes: Minutes | None
    done: StrictBool
    note: Note | None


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
    coverage: str


class SessionSettings(TypedDict):
    minutes: int | None
    minutes_source: str
    collection_focus: CollectionFocus
    collection_focus_source: str
    prioritize_reward: bool
    prioritize_reward_source: str


class PlayPlan(TypedDict):
    """Common first-move result for an MCP client."""

    recommendations: list[Recommendation]
    session_plan: SessionBudget | None
    session_settings: SessionSettings
    open_goals: int
    skipped_goals: list[dict[str, str]]
    visit_estimates: dict[str, int]
    matching_planets: list[dict[str, Any]]
    coverage: str
    reward_status: NotRequired[str | None]
    reward_message: NotRequired[str | None]
    seed_plan: NotRequired[dict[str, Any] | None]
    harvest_comparison: NotRequired[dict[str, Any] | None]
    daily_plan: NotRequired[dict[str, Any] | None]
    plot_plan: NotRequired[dict[str, Any] | None]
    outing_plan: NotRequired[dict[str, Any] | None]
    birthday_plan: NotRequired[dict[str, Any] | None]
    neighbor_round: NotRequired[dict[str, Any] | None]


class PrivatePlayPlan(PlayPlan):
    market_status: str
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


def _next_added_goal(ranked: list[dict], scheduled: set[str]) -> AddedGoal | None:
    """Work backward so a higher-ranked goal cannot silently displace an existing pick."""
    required = 0
    addition = None
    for goal in reversed(ranked):
        duration = goal["minutes"]
        if duration is None:
            continue
        if goal["id"] in scheduled:
            required += duration
        # If this goal fits the longer suffix, the planner will take it first.
        # Budget for it instead of the later addition, keeping every scheduled minute.
        elif addition is None or duration <= required + addition["minutes"]:
            addition = goal
    if not addition or required + addition["minutes"] > MAX_MINUTES:
        return None
    return {"goal_id": addition["id"], "title": addition["title"], "estimated_minutes": addition["minutes"],
            "visit_minutes": required + addition["minutes"]}


def plan_goals(active: list[dict], minutes: int | None, skip_goal_ids: list[str] | None = None,
               visit_estimates: dict[str, int] | None = None
               ) -> tuple[list[dict], dict | None, list[dict[str, str]], dict[str, int]]:
    """Return recommended goals in play order and account for the shared time budget."""
    excluded = set(skip_goal_ids or ())
    # Keep estimates for a skipped goal so bringing it back restores the same visit.
    estimates = {g["id"]: visit_estimates[g["id"]] for g in active if visit_estimates and g["id"] in visit_estimates}
    skipped = [{"goal_id": g["id"], "title": g["title"]} for g in active if g["id"] in excluded]
    eligible = [{**g, "minutes": estimates.get(g["id"], g["minutes"])} for g in active if g["id"] not in excluded]
    remaining = minutes
    unknown = []
    outside_budget = []
    next_first = None
    selected = []
    if minutes is None:
        ranked = sorted(eligible, key=lambda g: (-g["priority"], g["id"]))[:3]
    else:
        # Within a priority, shorter tasks leave room for another goal.
        ranked = sorted(eligible, key=lambda g: (-g["priority"], g["minutes"] is None, g["minutes"] or 0, g["id"]))
    for goal in ranked:
        duration = goal["minutes"]
        if remaining is not None:
            if duration is None:
                unknown.append({"goal_id": goal["id"], "title": goal["title"]})
                continue
            if duration > remaining:
                deferred = {"goal_id": goal["id"], "title": goal["title"], "estimated_minutes": duration}
                outside_budget.append(deferred)
                # Only goals passed over before the first pick can displace it. Keep rank order on ties.
                if not selected and (next_first is None or duration < next_first["estimated_minutes"]):
                    next_first = deferred
                continue
            remaining -= duration
        move = {"action": goal["title"], "source": "player goal", "goal_id": goal["id"],
                "reason": f"Player priority {goal['priority']}/5.", "estimated_minutes": duration}
        if goal["id"] in estimates:
            move["reason"] += " Using your estimate for this visit."
        if goal.get("note"):
            move["note"] = goal["note"]
        selected.append(move)
    if minutes is None:
        return selected, None, skipped, estimates
    ordered = [s["goal_id"] for s in selected]
    addition = _next_added_goal(ranked, set(ordered)) if ordered and outside_budget else None
    return selected, {"available_minutes": minutes, "planned_minutes": minutes - remaining,
                      "remaining_minutes": remaining, "ordered_goal_ids": ordered,
                      "goals_without_estimates": unknown, "goals_outside_budget": len(outside_budget),
                      "goals_that_did_not_fit": outside_budget,
                      **({"next_first_goal": next_first} if next_first else {}),
                      **({"next_added_goal": addition} if addition else {}),
                      "coverage": "Player-estimated goal time. Market visits, collection suggestions and travel have no time allocated."}, skipped, estimates
