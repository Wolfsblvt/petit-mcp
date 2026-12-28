"""A bigger aim over several days: what the saved evidence says is reachable, split into fair shares."""

import asyncio
import re
from datetime import date, timedelta
from typing import Annotated, Literal, get_args

from pydantic import Field

from . import achievements, catalogue, omnidex_rewards
from .ingredients import ItemCount

TITLE = "Something bigger to work towards"
DESCRIPTION = (
    "I have a few days off, what's a nice bigger thing to work towards, and how do I split it? Use for a weekend, a holiday "
    "or any aim over several days, not for tonight. Call it right away. days is how many days they have, likes what they "
    "enjoy, and starting their first free day as a date when it is not today. It compares open goals, Home Rating, Omnidex "
    "rewards, recipes and museum donations with what is saved, then splits the gap per day. Recommend projects[0] in the "
    "player's words with its days, and name the others in one line. A share is arithmetic, not a promise. With basis "
    "no_count_yet, ask for that one number and call again with it in said, which saves nothing."
)
Days = Annotated[int, Field(ge=2, le=14, strict=True)]
Likes = Literal["home", "collecting", "cooking", "museum"]
Said = dict[Literal["home_rating", "recipes", "fish", "insects", "shore-dwellers", "crops", "flowers",
                    "donated_fish", "donated_insects", "donated_shore"], ItemCount]
SAID_GOALS = {"home_rating": achievements.HOME, "recipes": achievements.RECIPES, "donated_fish": achievements.DONATIONS["fish"],
              "donated_insects": achievements.DONATIONS["bug"], "donated_shore": achievements.DONATIONS["shore"]}
LISTED = 3
SMALL_GOAL_MINUTES = 60
SOON = 7
GATE = re.compile(r"Home Rating of ([\d,]+)")
TRACK_HELP = {"fish": ("find_what_to_catch", "Catch fish you have not registered yet."),
              "insects": ("find_what_to_catch", "Catch insects you have not registered yet."),
              "shore-dwellers": ("find_what_to_catch", "Pick up shore finds you have not registered yet."),
              "dishes": ("plan_dish_discoveries", "Cook dishes you have not made yet."),
              "crops": ("compare_crops_to_plant", "Grow crops you have not harvested yet. Plant on day 1, since growing hours are unknown."),
              "flowers": ("plan_flower_breeding", "Grow flowers you have not registered yet. Plant on day 1, since growing hours are unknown."),
              "furniture": ("browse_shops", "Craft or buy furniture you have not owned yet."),
              "clothing": ("browse_shops", "Get clothes you have not owned yet.")}
IDEAS = {
    "home": {"title": "A bigger house", "tool": "plan_decorating", "ask": "What Home Rating does the game show, and which house do you live in?",
             "first": "The first upgrade, Small Cottage, needs no Home Rating."},
    "collecting": {"title": "The next Omnidex reward", "tool": "plan_omnidex_rewards",
                   "ask": "How many fish, insects or shore finds does your Omnidex show?"},
    "cooking": {"title": "More recipes", "tool": "plan_cooking_progress", "ask": "How many recipes have you learned?"},
    "museum": {"title": "A museum wing", "tool": "find_what_to_catch", "ask": "How many fish, insects or shore finds have you donated?"},
}


def shares(remaining: int, days: int) -> list[int]:
    """Put the larger shares first, so a missed evening leaves room at the end."""
    each, extra = divmod(remaining, days)
    return [each + (day < extra) for day in range(days)]


def split(remaining: int, days: int, starting: date) -> list[dict]:
    return [{"day": index + 1, "date": (starting + timedelta(days=index)).isoformat(), "aim": share}
            for index, share in enumerate(shares(remaining, days)) if share]


def own_goals(goals: list[dict], days: int, minutes: int | None) -> tuple[list, list]:
    """A saved wish comes first. One that fits a single evening is no project, but it fits beside one."""
    large, small = [], []
    for goal in sorted(goals, key=lambda goal: (-(goal.get("priority") or 0), goal["id"])):
        line = {"goal_id": goal["id"], "title": goal["title"], **({"minutes": goal["minutes"]} if goal.get("minutes") else {})}
        tool = "plan_crafting_session" if goal.get("crafts") else "plan_saved_setup_goal" if goal.get("setup") else None
        if goal.get("minutes") and goal["minutes"] <= (minutes or SMALL_GOAL_MINUTES):
            small.append(line)
            continue
        project = {"kind": "own_goal", "basis": "saved_goal", "why": "You saved this yourself.", **line, "tool": tool or "list_goals"}
        if goal.get("minutes"):
            project["minutes_per_day"] = -(-goal["minutes"] // days)
            if minutes:
                project["needs_days"] = -(-goal["minutes"] // minutes)
        large.append(project)
    return large, small


def houses(table: object, language: str) -> list[dict]:
    rows = []
    for section in (table.get("sections") if isinstance(table, dict) else None) or []:
        for row in section.get("rows", []) if section.get("id") == "my-house" else []:
            gate = GATE.search(catalogue.localized(row.get("unlock"), "eng") or "")
            cost = [{"name": catalogue.localized(part.get("name"), language), "quantity": part.get("qty")} for part in row.get("cost") or []]
            if gate:
                rows.append({"house": catalogue.localized(row.get("house"), language), "home_rating": int(gate[1].replace(",", "")),
                             "cost": cost, "build_days": row.get("days"), "interior": catalogue.localized(row.get("interior"), language),
                             "storage": row.get("storage")})
    return sorted(rows, key=lambda row: row["home_rating"])


def home_project(rating: dict | None, table: object, days: int, starting: date, language: str) -> dict | None:
    if not rating:
        return None
    upcoming = next((row for row in houses(table, language) if row["home_rating"] > rating["count"]), None)
    if not upcoming:
        return None
    remaining = upcoming["home_rating"] - rating["count"]
    build = upcoming["build_days"] if type(upcoming["build_days"]) is int else 0
    return {"kind": "home", "basis": "dated_count", "title": upcoming["house"], "evidence": rating, "remaining": remaining,
            "unit": "Home Rating points", "unlocks": upcoming, "days": split(remaining, max(1, days - build), starting),
            **({"order_by": (starting + timedelta(days=max(0, days - 1 - build))).isoformat()} if build else {}),
            "tool": "plan_decorating", "do": "Add and vary furniture inside your home, then ask for a new Home Rating.",
            "check": "Which house the player lives in and their Dough are not recorded here. Ask before promising the upgrade."}


def collection_project(rewards: dict, days: int, starting: date) -> tuple[dict | None, list]:
    """The nearest reward that still leaves something to do on every day. Nearer ones fit beside it."""
    rows = [row for row in rewards.get("collection_tracks", []) if row["next_threshold"]]
    small = [{"track": row["track"], "remaining": row["next_threshold"]["remaining"], "rewards": row["next_threshold"]["rewards"]}
             for row in rows if row["next_threshold"]["remaining"] < days]
    row = min((row for row in rows if row["next_threshold"]["remaining"] >= days),
              key=lambda row: (row["next_threshold"]["remaining"], row["track"]), default=None)
    if not row:
        return None, small
    tool, action = TRACK_HELP.get(row["track"], ("plan_omnidex_rewards", "Register entries you have not discovered yet."))
    remaining = row["next_threshold"]["remaining"]
    return {"kind": "collecting", "basis": "dated_count", "title": f"{row['next_threshold']['threshold']} {row['track']}",
            "evidence": {"count": row["current"], "source": row["count_source"], "observed_at": row["count_observed_at"]},
            "remaining": remaining, "unit": f"new {row['track']}", "rewards": row["next_threshold"]["rewards"],
            "days": split(remaining, days, starting), "tool": tool, "do": action}, small


def tier_project(kind: str, goals: list[str], groups: dict, counts: dict, days: int, starting: date, language: str) -> dict | None:
    """Saved marks give a minimum, so the real gap can only be smaller."""
    best = None
    for (_, goal), rows in groups.items():
        if goal not in goals or goal not in counts:
            continue
        line = achievements.compare(rows, counts[goal], language)
        gap = line.get("remaining", line.get("at_most_remaining"))
        if gap and gap >= days and (best is None or gap < best["remaining"]):
            exact = "remaining" in line
            best = {"kind": kind, "basis": "dated_count" if exact else "saved_marks", "title": line["name"], "goal": line["goal"],
                    "evidence": counts[goal], "remaining": gap, **({} if exact else {"at_most": True}), "next": line["next"],
                    "days": split(gap, days, starting), "tool": IDEAS[kind]["tool"], "check": achievements.COVERAGE}
    return best


def deadlines(events: dict, starting: date, days: int) -> dict:
    last = starting + timedelta(days=days - 1)
    ending, begins = [], []
    for event in events.get("events", []):
        line = {key: event.get(key) for key in ("name", "starts", "ends", "rewards", "announcement_url")}
        ends = date.fromisoformat(event["ends"][:10]) if event.get("ends") else None
        if ends and starting <= ends <= last + timedelta(days=SOON) and event.get("window") == "listed_current":
            ending.append(line)
        elif event.get("window") == "upcoming" and event.get("starts") and date.fromisoformat(event["starts"][:10]) <= last:
            begins.append(line)
    return {"ending_soon": ending[:LISTED], "starting_meanwhile": begins[:LISTED]}


async def plan(days: int, starting: date, minutes: int | None, likes: Likes | None, goals: list[dict], card: tuple[dict, dict],
               reports: list[dict], readings: list[dict], recipes: dict, donations: list[dict], language: str,
               said: Said | None = None) -> dict:
    """Only public tables are fetched. Goals, counts and marks are compared on this host."""
    said = said or {}
    langs = "eng" if language == "eng" else f"{language},eng"
    rewards, tiers, upgrades, events = await asyncio.gather(
        omnidex_rewards.plan(*card, {key: said[key] for key in get_args(omnidex_rewards.Subgroup) if key in said}, language, reports),
        catalogue.fetch(achievements.PATH, langs=langs),
        catalogue.fetch("/datasets/upgrades", langs=langs), catalogue.event_calendar(starting, 30, language))
    counts = {**achievements.observed_counts(readings, recipes), **await achievements.donation_counts(donations)}
    counts.update({goal: {"count": said[key], "source": "Player report for this answer"}
                   for key, goal in SAID_GOALS.items() if key in said})
    try:
        groups = achievements.ladders(tiers.get("data"))
    except (KeyError, TypeError, ValueError, AttributeError):
        groups = {}
    large, small = own_goals(goals, days, minutes)
    collecting, near = collection_project(rewards, days, starting)
    known = [project for project in (
        home_project(counts.get(achievements.HOME), upgrades.get("data"), days, starting, language), collecting,
        tier_project("cooking", [achievements.RECIPES], groups, counts, days, starting, language),
        tier_project("museum", list(achievements.DONATIONS.values()), groups, counts, days, starting, language)) if project]
    known.sort(key=lambda project: project["kind"] != likes)
    seen = {project["kind"] for project in known}
    ideas = [{"kind": kind, "basis": "no_count_yet", **idea} for kind, idea in IDEAS.items() if kind not in seen]
    ideas.sort(key=lambda idea: idea["kind"] != likes)
    wanted_unknown = [idea for idea in ideas if idea["kind"] == likes]
    projects = [*large[:1], *wanted_unknown, *known, *[idea for idea in ideas if idea["kind"] != likes], *large[1:]]
    unavailable = [name for name, source in (("Omnidex rewards", rewards), ("achievements", tiers), ("house upgrades", upgrades),
                                             ("events", events)) if source.get("status") != "ok"]
    return {"status": "ok", "days": days, "starting": starting.isoformat(), "projects": projects[:LISTED],
            "fits_beside": {"goals": small[:LISTED], "rewards": near[:LISTED]}, **deadlines(events, starting, days),
            "each_day": "Do the daily things first. plan_before_reset lists them with their real deadline.",
            "keep_it": "On request, save the chosen project with save_goal, so the next visit can pick it up.",
            **({"incomplete": f"These public tables did not load: {', '.join(unavailable)}. Missing is not zero."} if unavailable else {}),
            "sources": ["https://miracleparade.com/data/omnidex", "https://miracleparade.com/data/achievements",
                        "https://miracleparade.com/data/upgrades", "https://miracleparade.com/data/events"]}
