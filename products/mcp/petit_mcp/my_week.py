"""A short list for the coming days from published deadlines, dated residents and open goals, ticked off as goals."""

import hashlib
import re
from datetime import UTC, date, datetime, timedelta

from . import catalogue, neighbors

TITLE = "My week"
DESCRIPTION = (
    "Can you make me a checklist for this week that I can tick off? What should I not miss in the next days? Call it right "
    "away, without asking what belongs on it. It lists event deadlines and starts, residents' birthdays and open goals. "
    "Use by_utc to say a deadline in the player's own time zone. Show items as a short checklist in the player's language, soonest first, with done ones ticked. Offer to keep it. "
    "On a yes, save each chosen item that is not saved yet with save_goal, using its id and a short title with the date. "
    "Tick with finish_goal, and call this again to show what is left. A line of the player's own is a goal too. "
    "For today alone use plan_before_reset, and for one bigger aim plan_bigger_project."
)
GOALS = 3
LONGER = 3
DATED = re.compile(r"^week-.*-(\d{4}-\d{2}-\d{2})$")


def item_id(kind: str, name: str, day: str | None) -> str:
    """The same event or birthday keeps its ID all week, so its tick is found again on another day."""
    words = re.sub(r"[^a-z0-9]+", "-", name.casefold()).strip("-")[:32].strip("-")
    if not words or not name.isascii():
        words = hashlib.sha256(name.casefold().encode()).hexdigest()[:12]
    return "-".join(part for part in ("week", kind, words, (day or "")[:10]) if part)


def exact(end: str) -> dict:
    """A deadline in the game's zone can fall on the day before for the player, so give the instant as well."""
    moment = datetime.fromisoformat(end)
    return {"by_utc": moment.astimezone(UTC).isoformat()} if moment.tzinfo else {}


def earlier(goals: list[dict], starting: date) -> tuple[set[str], list[dict]]:
    """Kept items whose own day has passed. They are no longer open wishes, but this week's ticks stay visible."""
    passed, recent = set(), []
    for goal in goals:
        found = DATED.match(goal["id"])
        try:
            day = date.fromisoformat(found[1]) if found else None
        except ValueError:
            day = None
        if day and day < starting:
            passed.add(goal["id"])
            if (starting - day).days < 7:
                recent.append({"id": goal["id"], "title": goal["title"], "day": day.isoformat(), "done": bool(goal.get("done"))})
    return passed, sorted(recent, key=lambda row: (row["day"], row["id"]))


def event_items(events: list[dict], starting: date, last: date) -> tuple[list[dict], list[dict]]:
    items, longer = [], []
    for event in events:
        key = event.get("event_id") or event["name"]
        starts, ends = date.fromisoformat(event["starts"][:10]), date.fromisoformat(event["ends"][:10]) if event.get("ends") else None
        same = {"id": item_id("event", key, event.get("ends") or event["starts"])}
        about = {field: event[field] for field in ("name", "rewards", "action", "when", "announcement_url") if event.get(field)}
        if starting < starts <= last:
            items.append({**same, "kind": "event_starts", "on": event["starts"],
                          **({"ends": event["ends"]} if ends else {}), **about,
                          **({"_event_time": event["starts_at"]} if event.get("starts_at") else {})})
        elif starts <= starting and ends and starting <= ends <= last:
            items.append({**same, "kind": "event_ends", "by": event["ends"], **exact(event["ends"]), **about,
                          **({"_event_time": event["ends_at_exclusive"]} if event.get("ends_at_exclusive") else {})})
        elif starts <= starting and event.get("until_claimed"):
            items.append({"id": item_id("event", key, None), "kind": "claim_rewards", "by": None, **about})
        elif starts <= starting and ends and ends > last:
            longer.append({"name": event["name"], "ends": event["ends"]})
    return items, longer


async def birthday_items(roster: dict, starting: date, days: int, language: str) -> tuple[list[dict], str | None]:
    """A missing or unreadable roster is an unknown, never a week without birthdays."""
    if roster.get("status") != "observed":
        return [], "Birthdays are unknown, because no roster of this planet's residents is saved."
    found = await neighbors.birthdays(roster, [], starting, days, language, {},
                                      calendar_only=await neighbors.neighbor_index(language))
    if found["status"] not in ("planned", "no_named_residents"):
        return [], "The birthday calendar did not load, so birthdays are unknown."
    items = [{"id": item_id("birthday", row["name"], row["birthday_on"]), "kind": "birthday", "on": row["birthday_on"],
              "name": row["name"], "roster_observed_at": roster["observed_at"], "tool": "plan_resident_birthdays"}
             for row in found["suggestions"]]
    unread = len(found["unresolved"]) + found["unnamed_roster_rows"]
    return items, f"Resident birthdays that could not be checked: {unread}." if unread else None


async def plan(starting: date, days: int, goals: list[dict], open_goals: list[dict], roster: dict | None, language: str) -> dict:
    """Only public tables are fetched. Residents and goals are compared on this host."""
    last = starting + timedelta(days=days - 1)
    calendar = await catalogue.event_calendar(starting, 100, language)
    unknown = []
    if calendar["status"] == "ok":
        items, longer = event_items(calendar["events"], starting, last)
    else:
        items, longer = [], []
        unknown.append("The event calendar did not load, so event dates are unknown.")
    birthdays, gap = await birthday_items(roster or {}, starting, days, language)
    items += birthdays
    if gap:
        unknown.append(gap)
    saved = {goal["id"]: goal for goal in goals}
    for item in items:
        goal = saved.get(item["id"])
        item.update(saved=goal is not None, done=bool(goal and goal.get("done")))
    items.sort(key=lambda item: (item.get("on") or item.get("by") or "9999", item.get("_event_time", ""), item["id"]))
    for item in items:
        item.pop("_event_time", None)
    passed, recent = earlier(goals, starting)
    shown = {item["id"] for item in items} | passed
    own = sorted((goal for goal in open_goals if goal["id"] not in shown), key=lambda goal: -(goal.get("priority") or 0))
    items += [{"id": goal["id"], "kind": "own_goal", "title": goal["title"], "saved": True, "done": False,
               **({"minutes": goal["minutes"]} if goal.get("minutes") else {})} for goal in own[:GOALS]]
    return {"status": "ok", "starting": starting.isoformat(), "until": last.isoformat(), "items": items,
            **({"more_open_goals": len(own) - GOALS} if len(own) > GOALS else {}),
            **({"day_has_passed": recent} if recent else {}), "running_longer": longer[:LONGER], **({"unknown": unknown} if unknown else {}),
            "each_day": "Daily things have their own deadline. plan_before_reset lists them.",
            "coverage": "A tick is the player's own mark. Published dates do not show what they already did or claimed in game.",
            "sources": ["https://miracleparade.com/data/events", "https://miracleparade.com/neighbors"]}
