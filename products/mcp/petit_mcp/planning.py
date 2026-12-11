"""Use the player's priorities and estimates to fit goals into one play session."""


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
