"""Show a first move from the same private play plan an assistant can read."""

import argparse
import asyncio
from datetime import datetime
import logging
import os
from pathlib import Path

from .server import what_should_i_do_next


def plain(value: str) -> str:
    """Keep player and catalogue text on its own printable terminal line."""
    return " ".join("".join(c if c.isprintable() else " " for c in value).split())


def observation_time(value: str) -> str:
    """Display an observation in this computer's timezone when the reading specifies an offset."""
    try:
        stamp = datetime.fromisoformat(value)
    except ValueError:
        return plain(value)
    return stamp.astimezone().strftime("%Y-%m-%d %H:%M %z") if stamp.utcoffset() is not None else plain(value)


def display(plan: dict) -> str:
    """Render the recommended actions with their evidence and any player-estimated budget."""
    lines = ["Your Petit Planet play plan"]
    budget = plan["session_plan"]
    if budget:
        lines.append(f"Your session: {budget['available_minutes']} minutes. Recorded goals use {budget['planned_minutes']} minutes.")
    for index, rec in enumerate(plan["recommendations"], 1):
        lines.extend(["", f"{index}. {plain(rec['action'])}", "   " + plain(rec["reason"])])
        evidence = plain(rec["source"])
        if rec.get("observed_at"):
            evidence += " | observed " + observation_time(rec["observed_at"])
        lines.append("   " + evidence)
        for mark in rec.get("milestones", []):
            rewards = ", ".join(f"{plain(r['name'])} x {r['quantity']}" for r in mark["rewards"]
                                if r.get("quantity") is not None and r.get("name"))
            detail = f"   {plain(mark['track'])}: {mark['count']} recorded, next reward at {mark['threshold']}"
            if rewards:
                detail += f" for {rewards}"
            if mark.get("observed_at"):
                detail += " | observed " + observation_time(mark["observed_at"])
            lines.append(detail)
        dish = rec.get("dish_to_check") or {}
        if dish.get("status") == "candidate":
            details = [plain(dish["name"] or dish["recipe_id"])]
            if dish.get("chef_level") is not None:
                details.append(f"Chef Level {dish['chef_level']}")
            if dish.get("cookware"):
                details.append(plain(dish["cookware"]))
            lines.extend(["   Try " + " | ".join(details), "   " + dish["check"]])
            names = {row["item_id"]: row.get("name") or row["item_id"] for row in dish.get("counts_used", [])}
            for slot_index, slot in enumerate(dish.get("slots", []), 1):
                if not dish.get("counts_used") and slot.get("needed") is not None:
                    lines.append(f"   Recipe slot {slot_index}: {slot['needed']} x {plain(slot['ingredient'] or 'unspecified ingredient')}")
                    continue
                for item_id, quantity in slot["use"].items():
                    lines.append(f"   {plain(slot['ingredient'] or 'Ingredient')}: {quantity} x {plain(names.get(item_id, item_id))}")
                if slot["unfilled"]:
                    lines.append(f"   {plain(slot['ingredient'] or 'Ingredient slot')}: {slot['unfilled']} still to account for.")
            for grade in dish.get("check_grades_for", []):
                lines.append(f"   Check {plain(grade['ingredient'] or 'ingredient')} grade: {plain(str(grade['grade']))}.")
        if rec.get("note"):
            lines.append("   " + plain(rec["note"]))
    if len(plan["matching_planets"]) > 1:
        lines.append("\nChoose a planet with --uid and --server for its collection suggestions.")
    elif not plan["matching_planets"] and plan["market_status"] != "saved_observation":
        lines.append("\nConnect your Planet Card or home shop to include its readings in your plan.")
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, help="The same private folder used by petit-connect")
    parser.add_argument("--minutes", type=int, help="Available time for this session, from 1 to 1440 minutes")
    parser.add_argument("--reward", action=argparse.BooleanOptionalAction, default=None, help="Override the saved reward priority for this session")
    parser.add_argument("--uid", help="Select a saved planet by UID")
    parser.add_argument("--server", help="Select a saved planet's server")
    args = parser.parse_args(argv)
    if args.minutes is not None and not 1 <= args.minutes <= 1440:
        parser.error("--minutes must be between 1 and 1440")
    if args.state_dir:
        os.environ["PETIT_STATE_DIR"] = str(args.state_dir.resolve())
    logging.getLogger("httpx").setLevel(logging.WARNING)
    result = asyncio.run(what_should_i_do_next(minutes=args.minutes, prioritize_reward=args.reward, uid=args.uid, server=args.server))
    print(display(result))


if __name__ == "__main__":
    main()
