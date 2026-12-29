"""What did I do on my planet? One true account of a stretch of time, built from what the journal actually holds."""

from collections import Counter
from datetime import UTC, date, datetime, timedelta
from functools import wraps
from inspect import isawaitable, iscoroutinefunction, signature
from typing import Literal

from .ingredients import PlanetRole
from .visits import local_day_bounds

Section = Literal["pages", "gifts_and_visits", "cooking", "donations", "discoveries", "goals_finished", "profile"]
SECTIONS: tuple[str, ...] = ("pages", "gifts_and_visits", "cooking", "donations", "discoveries", "goals_finished", "profile")
PERSONAL = ("pages", "goals_finished")
PREVIEW = 6
PAGE_WORDS = 240
NOTE_WORDS = 160
NAMES_SHOWN = 8
HAPPENED = "when it happened"
WRITTEN = "when it was only written down"

READING = ("Each entry says whether its date is when it happened (the player said so) or only when it was written down "
           "(a saved page, mark or reading, which says nothing about when the thing itself took place). "
           "Nothing saved for a stretch does not mean nothing happened. Say what is missing in plain words and never fill it in.")
SPREAD = ("{shown} of {total}, picked from across the whole stretch. Tell the player so. These can't show what came most often, "
          "first or last, or how things changed. Read all of them with see_more before saying that.")
EMPTY = {
    "pages": "No journal pages are saved for these days.",
    "gifts_and_visits": "No gifts or Neighbor visits were saved for these days.",
    "cooking": "No cooking progress or learned recipes were saved for these days.",
    "donations": "No museum donations were saved for these days.",
    "discoveries": "No newly discovered entries were saved for these days.",
    "goals_finished": "No goals were marked finished on these days.",
}
PROFILE_NOTES = {
    "needs_baseline": "No profile reading is saved yet, so there is nothing to compare.",
    "first_observation": "Only one profile reading is saved, so there is nothing to compare it with.",
    "no_baseline_at_requested_time": "No profile reading was saved from before this stretch began, so its start cannot be compared.",
    "no_later_observation": "No newer profile reading was saved during this stretch, so nothing can be compared.",
    "no_reading_by_end": "No profile reading is saved yet, or none by the end of this stretch, so there is nothing to compare.",
}


def _trim(text: str, limit: int) -> tuple[str, bool]:
    text = " ".join(text.split())
    return (text, False) if len(text) <= limit else (text[:limit].rstrip() + "…", True)


def _moment(stamp: str) -> datetime:
    return datetime.fromisoformat(stamp).astimezone(UTC)


def _within(stamp: str, since: datetime, before: datetime) -> bool:
    return since <= _moment(stamp) < before


def _event(kind: str, when: str, when_is: str, **facts) -> dict:
    return {"kind": kind, "when": when, "when_is": when_is, **{key: value for key, value in facts.items() if value not in (None, "")}}


def page_events(journals: list[tuple[str, list[dict]]], since: datetime, before: datetime) -> list[dict]:
    """Recallable pages only, from the planet's journal and the personal one. A correction replaces the first words."""
    events = []
    for journal_scope, rows in journals:
        for page in rows:
            told = page.get("happened_at")
            moment = told or page["recorded_at"]
            if not page.get("recall", True) or not _within(moment, since, before):
                continue
            corrected = page.get("correction") is not None
            words, shortened = _trim(page["correction"] if corrected else page["player_text"], PAGE_WORDS)
            note, _ = _trim(page.get("agent_note") or "", NOTE_WORDS)
            events.append(_event("page", moment, HAPPENED if told else WRITTEN, title=page["title"], place=page.get("place"),
                                 player_words=words, words_shortened=shortened or None, corrected=corrected or None,
                                 agent_note=note, has_picture=bool(page.get("image_format")) or None,
                                 saved_at=page["recorded_at"] if told else None, entry_id=page["entry_id"],
                                 journal=journal_scope))
    return sorted(events, key=lambda event: (_moment(event["when"]), event["journal"], event["entry_id"]))


THEN_AND_NOW = (
    "What did my planet look like a year ago compared to now? Walk the saved readings from the first one, or from a chosen "
    "time with since. When no reading reaches back that far, pages_from_then holds the player's own pages from around "
    "then. Continue with next_since as since and the same source.")
PAGES_FROM_THEN = 4
PICTURES_FROM_THEN = 2


def with_pages_from_then(timeline: dict, journals: list[tuple[str, list[dict]]], since: datetime | None) -> dict:
    """Saved readings often start long after the journal does. Then the player's own pages tell how it was."""
    if timeline["baseline_at"]:
        return timeline
    first_reading = _moment(timeline["readings"][0]["observed_at"]) if timeline["readings"] else datetime.now(UTC)
    events = page_events(journals, datetime.min.replace(tzinfo=UTC), first_reading)
    if not events:
        return timeline
    near = sorted(events, key=lambda event: abs(_moment(event["when"]) - since)) if since else events
    pictured = [event for event in near if event.get("has_picture")][:PICTURES_FROM_THEN]
    chosen = (pictured + [event for event in near if event not in pictured])[:PAGES_FROM_THEN]
    return {**timeline, "pages_from_then": {
        "pages": sorted(chosen, key=lambda event: _moment(event["when"])), "pages_before_first_reading": len(events),
        "use": "Say that readings don't reach back that far, then tell how it was from these pages, in the player's words and "
               "with their dates. They are a few of the nearest, not everything. Offer a picture with open_journal_picture and "
               "the pages around it with what_did_i_do."}}


def place_summary(events: list[dict]) -> list[dict]:
    """The named corners these pages mention, however the name was capitalized."""
    named: dict[str, dict] = {}
    for event in events:
        if place := event.get("place"):
            key = " ".join(place.split()).casefold()
            row = named.setdefault(key, {"place": place, "pages": 0, "latest": event["when"]})
            row["pages"] += 1
            row["latest"] = max(row["latest"], event["when"], key=_moment)
    return sorted(named.values(), key=lambda row: (-row["pages"], row["place"]))


def visit_events(visits: list[dict], day_gifts: list[dict], since: datetime, before: datetime) -> list[dict]:
    """Exact visits and gifts known only by day, in order. A day gift counts when any part of its day is in the stretch."""
    dated = []
    for visit in visits:
        if not _within(visit["visited_at"], since, before):
            continue
        note, _ = _trim(visit.get("note") or "", NOTE_WORDS)
        dated.append((_moment(visit["visited_at"]), _event("gift" if visit.get("gift") else "visit", visit["visited_at"], HAPPENED,
                                                           neighbor=visit["name"], gift=visit.get("gift"), note=note)))
    for report in day_gifts:
        day = date.fromisoformat(str(report["gifted_on"]))
        start, end = local_day_bounds(day, report["time_zone"])
        if not (start < before and end > since):
            continue
        note, _ = _trim(report.get("note") or "", NOTE_WORDS)
        dated.append((start.astimezone(UTC), _event("gift", day.isoformat(), HAPPENED, neighbor=report["name"],
                                                   gift=report["gift"], precision="day", time_zone=report["time_zone"], note=note)))
    return [event for _, event in sorted(dated, key=lambda row: (row[0], row[1]["neighbor"]))]


def _batches(rows: list[dict], kind: str, verb: str) -> list[dict]:
    """One screen or import marks many entries at once, so each saved moment is one entry with its names."""
    by_moment: dict[str, list[str]] = {}
    for row in rows:
        by_moment.setdefault(row["observed_at"], []).append(row["name"])
    events = []
    for stamp, names in by_moment.items():
        names = sorted(names, key=str.casefold)
        events.append(_event(kind, stamp, WRITTEN, count=len(names), names=names[:NAMES_SHOWN],
                             more_names=len(names) - NAMES_SHOWN if len(names) > NAMES_SHOWN else None, verb=verb))
    return sorted(events, key=lambda event: _moment(event["when"]))


def cooking_events(reports: list[dict], learned: list[dict], since: datetime, before: datetime) -> list[dict]:
    events = []
    for report in reports:
        if not _within(report["observed_at"], since, before):
            continue
        facts = {key: report[key] for key in ("chef_level", "chef_xp", "learned_total", "cooked_total", "proficient_total",
                                              "game_day", "milestone_notes") if report.get(key) is not None}
        if dishes := len(report.get("dishes") or {}):
            facts["dishes_with_progress"] = dishes
        events.append(_event("cooking_report", report["observed_at"], WRITTEN, **facts))
    events += _batches([row for row in learned if _within(row["observed_at"], since, before)], "recipes_learned", "marked learned")
    return sorted(events, key=lambda event: _moment(event["when"]))


def goal_events(goals: list[dict], since: datetime, before: datetime) -> list[dict]:
    return sorted((_event("goal_finished", goal["finished_at"], WRITTEN, goal_id=goal["id"], title=goal["title"])
                   for goal in goals if _within(goal["finished_at"], since, before)), key=lambda event: _moment(event["when"]))


def profile_view(change: dict, since: datetime, before: datetime) -> dict:
    """How the profile moved between the last readings at each end of the stretch, without inventing the days between."""
    if change.get("status") != "ok":
        return {"status": change.get("status", "unavailable"),
                "note": PROFILE_NOTES.get(change.get("status"), "The profile could not be compared for these days.")}
    moved = [row for row in change["changes"] if row["delta"] or row["from"] != row["to"]]
    view = {"status": "compared", "from_reading": change["since"], "to_reading": change["until"],
            "changes": moved[:20], "more_changes": max(0, len(moved) - 20) or None,
            "unchanged_comparable": max(0, len(change["compared_fields"]) - len(moved)),
            "note": "Two saved readings, not a day-by-day record. Totals can differ between sources, "
                    "and what happened between the readings is unknown."}
    for key in ("profile_label_changes", "record_card_omnidex_progress", "comparison_note"):
        if key in change:
            view[key] = change[key]
    return {key: value for key, value in view.items() if value is not None}


NO_BAG_YET = {
    "status": "no_saved_planet",
    "action": "No planet records are saved yet. If the player already named foods or kinds of food, such as some fish and vegetables, "
              "call again now with those words as said_counts, without amounts they didn't give. Otherwise ask what they have, or connect a planet.",
}


def resolve_planet(requested: PlanetRole | None, roles: list[dict]) -> tuple[PlanetRole | None, dict | None]:
    """The planet asked for, or the player's only one. With several, the player chooses; nothing is guessed."""
    if requested:
        return requested, None
    known = [{"uid": row["uid"], "server": row["server"]} for row in roles]
    if len(known) == 1:
        return PlanetRole(**known[0]), None
    if len(known) > 1:
        return None, {"status": "choose_planet", "planets": known[:20],
                      "action": "Several planets have saved records. Ask which one, then call again with planet."}
    return None, None


def default_planet(uid: str | None, server: str | None, roles: list[dict]) -> tuple[str | None, str | None, dict]:
    """Fill in the player's only planet and say so. With several, name them and leave their records out."""
    if (uid is None) != (server is None):
        raise ValueError("Give both uid and server for a planet, or neither.")
    if uid is not None:
        return uid, server, {}
    planet, ask = resolve_planet(None, roles)
    if planet:
        return planet.uid, planet.server, {
            "planet_used": f"The player's only saved planet: UID {planet.uid}, game server {planet.server}. "
            "Its dated counts, marks and levels are included."
        }
    if ask:
        return None, None, {"planets": ask["planets"], "planet_choice": "Several planets have saved records and none was used. "
                            "Ask which one, then call again with its uid and server to include its bag, marks and levels."}
    return None, None, {}


def optional_read_planet(uid: str | None, server: str | None, roles: list[dict]) -> tuple[str | None, str | None, dict]:
    """Resolve an optional read scope without guessing among saved planets."""
    uid, server, used = default_planet(uid, server, roles)
    if uid is not None:
        return uid, server, used
    if used:
        return None, None, {"status": "choose_planet", **used}
    return None, None, {
        "status": "no_saved_planet",
        "action": "No planet records are saved yet. Connect a planet or tell me its UID and game server, then try again. "
                  "If the player already said what they have, pass it as said_counts to a tool that takes it.",
    }


def optional_planet_tool(roles):
    """Resolve an omitted read scope at the tool boundary and name the planet in the result."""
    def decorate(handler):
        handler_signature = signature(handler)
        original_doc = handler.__doc__ or ""
        guidance = "Leave out uid and server to use the only saved planet. With several, the result lists them to ask about."

        def bind_planet(args, kwargs):
            bound = handler_signature.bind(*args, **kwargs)
            bound.apply_defaults()
            uid = bound.arguments.get("uid")
            server = bound.arguments.get("server")
            if uid is not None and server is not None:
                return bound, None, False
            if uid is not None or server is not None:
                raise ValueError("Give both uid and server for a planet, or neither.")
            return bound, None, True

        def apply_planet(bound, planet_roles):
            uid, server, context = optional_read_planet(bound.arguments.get("uid"), bound.arguments.get("server"), planet_roles)
            if uid is None:
                return None, context
            bound.arguments["uid"] = uid
            bound.arguments["server"] = server
            return bound, context

        if iscoroutinefunction(handler):
            @wraps(handler)
            async def resolved(*args, **kwargs):
                bound, context, needs_planet = bind_planet(args, kwargs)
                if needs_planet:
                    bound, context = apply_planet(bound, await _resolve_roles(roles))
                if bound is None:
                    return context
                result = await handler(*bound.args, **bound.kwargs)
                return {**result, **context} if context else result
        else:
            @wraps(handler)
            def resolved(*args, **kwargs):
                bound, context, needs_planet = bind_planet(args, kwargs)
                if needs_planet:
                    bound, context = apply_planet(bound, roles())
                if isawaitable(context):
                    raise TypeError("Synchronous planet tools require synchronous saved-planet lookup.")
                if bound is None:
                    return context
                result = handler(*bound.args, **bound.kwargs)
                return {**result, **context} if context else result

        resolved.__doc__ = f"{original_doc}\n\n{guidance}".strip()
        return resolved

    return decorate


async def _resolve_roles(roles):
    result = roles()
    return await result if isawaitable(result) else result


def check_stretch(since: datetime | None, before: datetime | None) -> tuple[datetime, datetime]:
    """The end defaults to now and the start to seven days before it. A stretch must run forward."""
    end = before or datetime.now(UTC)
    start = since or end - timedelta(days=7)
    if start >= end:
        raise ValueError("Choose a since time earlier than before.")
    return start, end


def _slice(events: list[dict], section: str, offset: int, limit: int) -> dict:
    shown = events[offset:offset + limit]
    result = {"total": len(events), "events": shown}
    if offset + limit < len(events):
        result["more"] = len(events) - offset - limit
        result["see_more"] = {"section": section, "offset": offset + limit}
    return result


def _overview(events: list[dict], section: str, limit: int) -> dict:
    """A busy section opens with entries from its first to its last, so a season isn't told from its first weeks."""
    if len(events) <= limit:
        return _slice(events, section, 0, limit)
    last = len(events) - 1
    chosen = [events[round(step * last / (limit - 1))] for step in range(limit)] if limit > 1 else [events[last]]
    result = {"total": len(events), "events": chosen, "more": len(events) - limit, "shown": SPREAD.format(shown=limit, total=len(events)),
              "see_more": {"section": section, "offset": 0}}
    months = Counter(event["when"][:7] for event in events)
    if len(months) > 1:
        result["by_month"] = dict(sorted(months.items()))
    return result


def build(records: dict, pages: list[dict], since: datetime, before: datetime, *, planet: PlanetRole | None,
          section: str | None, offset: int, limit: int | None) -> dict:
    """Join every source into one account. A source with nothing says so; nothing is invented to fill it."""
    cutoff = dict(since=since, before=before)
    events = {
        "pages": pages,
        "gifts_and_visits": visit_events(records["visits"], records["day_gifts"], **cutoff),
        "cooking": cooking_events(records["cooking_reports"], records["recipe_marks"], **cutoff),
        "donations": _batches([row for row in records["donations"] if _within(row["observed_at"], since, before)],
                              "museum_donations", "marked donated"),
        "discoveries": _batches([row for row in records["discoveries"] if _within(row["observed_at"], since, before)],
                                "discoveries", "marked discovered"),
        "goals_finished": goal_events(records["goals"], **cutoff),
    }
    # Without a planet only the personal journal and goals can speak; the planet's own records are not asked.
    wanted = [name for name in ([section] if section else SECTIONS) if planet or name in PERSONAL]
    answer = {"status": "week", "window": {"since": since.isoformat(), "before": before.isoformat()},
              "planet": planet.model_dump() if planet else None, "reading_the_dates": READING, "sections": {}}
    shown_limit = limit or (PREVIEW if section is None else 10)
    for name in wanted:
        if name == "profile":
            if planet:
                view = profile_view(records["profile"], since, before)
                if section or view["status"] == "compared":  # Otherwise nothing_saved says it once.
                    answer["sections"]["profile"] = view
            continue
        if section is None and not events[name] and not (name == "goals_finished" and records.get("goals_undated")):
            continue  # An empty section is said once, in nothing_saved.
        part = _slice(events[name], name, offset, shown_limit) if section else _overview(events[name], name, shown_limit)
        if name == "pages":
            part["places"] = place_summary(events["pages"])[:10]
        if name == "goals_finished" and records.get("goals_undated"):
            part["undated"] = (f"{records['goals_undated']} finished goal(s) have no saved finish date, "
                               "so they cannot be placed in any stretch.")
        answer["sections"][name] = part
    if section and section not in wanted:
        answer["planet_note"] = "That section belongs to one planet. Ask which planet, then call again with planet."
    if section is None:
        answer["at_a_glance"] = {name: len(events[name]) for name in wanted if name != "profile" and events[name]}
        if planet:
            answer["at_a_glance"]["profile_compared"] = "profile" in answer["sections"]
        answer["nothing_saved"] = [EMPTY[name] for name in wanted if name != "profile" and not events[name]]
        if planet and (view := profile_view(records["profile"], since, before))["status"] != "compared":
            answer["nothing_saved"].append(view["note"])
        if not planet:
            answer["planet_note"] = ("No planet was chosen, so only personal pages and goals are included. "
                                     "Planet records such as visits, cooking and donations are not.")
    return answer


TOOL = (
    "Tell the player what they did over any stretch they name, in one answer: pages and places, gifts and visits, cooking, "
    "donations, discoveries, finished goals, and how their profile moved between saved readings. Use it for “what did I do "
    "last week?”, “recap my month”, “was habe ich diese Woche gemacht?”. Give since (start; default seven days before the end) "
    "and before (end, not included; default now) with the player's UTC offset. Each entry says whether its date is when it happened or only when it was "
    "written down. nothing_saved names what was never recorded: say so plainly and never fill it in. Pages kept private are "
    "left out and not counted. A busy section shows a few entries from across the stretch, with by_month counts. "
    "Follow see_more with section and offset to read them all in order. "
    "The player's only planet is used when planet is omitted. With several, ask which.")
