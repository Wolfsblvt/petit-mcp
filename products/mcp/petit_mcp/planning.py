"""Use the player's priorities and estimates to fit goals into one play session."""

from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, StrictBool

from .progress import CollectionFocus

Minutes = Annotated[int, Field(ge=1, le=1440)]


class PlayPreferences(BaseModel):
    """Omit a preference to preserve it, or send null to clear it."""

    model_config = ConfigDict(extra="forbid")
    default_minutes: Minutes | None = None
    collection_focus: CollectionFocus | None = None
    prioritize_reward: StrictBool | None = None


def session_settings(saved: dict, minutes: int | None, focus: CollectionFocus | None, prioritize_reward: bool | None = None) -> dict:
    """Identify both the effective settings and where this play session got them."""
    settings = {"minutes": saved.get("default_minutes"),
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


def plan_goals(active: list[dict], minutes: int | None) -> tuple[list[dict], dict | None]:
    """Return recommended goals in play order and account for the shared time budget."""
    remaining = minutes
    unknown = []
    selected = []
    if minutes is None:
        ranked = sorted(active, key=lambda g: (-g["priority"], g["id"]))[:3]
    else:
        # Within a priority, shorter tasks leave room for another goal.
        ranked = sorted(active, key=lambda g: (-g["priority"], g["minutes"] is None, g["minutes"] or 0, g["id"]))
    for goal in ranked:
        duration = goal["minutes"]
        if remaining is not None:
            if duration is None:
                unknown.append({"goal_id": goal["id"], "title": goal["title"]})
                continue
            if duration > remaining:
                continue
            remaining -= duration
        selected.append({"action": goal["title"], "source": "player goal", "goal_id": goal["id"],
                         "reason": f"Player priority {goal['priority']}/5.", "estimated_minutes": duration})
    if minutes is None:
        return selected, None
    return selected, {"available_minutes": minutes, "planned_minutes": minutes - remaining,
                      "remaining_minutes": remaining, "ordered_goal_ids": [s["goal_id"] for s in selected],
                      "goals_without_estimates": unknown, "goals_outside_budget": len(active) - len(selected) - len(unknown),
                      "coverage": "Player-estimated goal time. Market visits, collection suggestions and travel have no time allocated."}
