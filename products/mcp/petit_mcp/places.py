"""The planet I remember: a named corner of the planet through its journal pages, oldest view to newest."""

from datetime import datetime

from .ingredients import PlanetRole
from .outings import PLAYER_WORDS, _moment
from .planning import find_goals, goals_for_planet

PLACES_SHOWN = 50
PAGES_SHOWN = 20
WORDS_SHOWN = 600
COVERAGE = ("Returns recallable memory pages, saved ideas, and open goals as separate evidence. Pages kept private stay out. "
            "Memory counts and picture comparisons include memories only; neither memories nor plans verify current game state.")


def _key(name: str) -> str:
    return " ".join(name.split()).casefold()


def _by_place(rows: list[dict]) -> dict[str, list[dict]]:
    """Group recallable memory pages by place, oldest first."""
    places: dict[str, list[dict]] = {}
    for page in sorted(rows, key=lambda page: (_moment(page), page["recorded_at"])):
        if page.get("recall") and page.get("place") and not page.get("page_kind"):
            places.setdefault(_key(page["place"]), []).append(page)
    return places


def _saved_at(page: dict) -> datetime:
    return datetime.fromisoformat(str(page["recorded_at"]))


def _ideas_by_place(rows: list[dict]) -> dict[str, list[dict]]:
    """Group recallable saved ideas without treating their dates as events."""
    ideas: dict[str, list[dict]] = {}
    for page in sorted(rows, key=lambda page: (_saved_at(page), page["entry_id"])):
        if page.get("recall") and page.get("place") and page.get("page_kind"):
            ideas.setdefault(_key(page["place"]), []).append(page)
    return ideas


def _dated(page: dict) -> dict:
    told = page.get("happened_at")
    return {"date": told or page["recorded_at"], "date_is": "when it happened" if told else "when it was saved"}


def _summary(pages: list[dict]) -> dict:
    return {"place": pages[-1]["place"], "pages": len(pages), "pictures": sum(bool(page["image_format"]) for page in pages),
            "first": _dated(pages[0]), "latest": _dated(pages[-1])}


def _memory(page: dict) -> dict:
    """The player's correction replaces their earlier words, as everywhere else in the journal."""
    corrected = page.get("correction") is not None
    words = page["correction"] if corrected else page["player_text"]
    memory = {"entry_id": page["entry_id"], "title": page["title"], **_dated(page), "has_picture": bool(page["image_format"])}
    if words:
        memory["player_words"] = words[:WORDS_SHOWN]
    if corrected:
        memory["corrected"] = True
    if page["agent_note"]:
        memory["agent_note"] = page["agent_note"][:WORDS_SHOWN]
    return memory


def _idea(page: dict, *, include_words: bool = True) -> dict:
    words = page.get("correction") if page.get("correction") is not None else page["player_text"]
    idea = {"entry_id": page["entry_id"], "title": page["title"], "saved_at": page["recorded_at"],
            "kind": page["page_kind"], "has_picture": bool(page["image_format"])}
    if include_words and words:
        idea["player_words"] = words[:WORDS_SHOWN]
    if include_words and page.get("correction") is not None:
        idea["corrected"] = True
    if include_words and page["agent_note"]:
        idea["agent_note"] = page["agent_note"][:WORDS_SHOWN]
    return idea


def revisit(rows: list[dict], goals: list[dict], place: str | None, *, planet: PlanetRole | None, journal_scope: str,
            offset: int = 0, ideas: list[dict] | None = None) -> dict:
    """Revisit a place with memories, saved ideas, and open goals kept distinct."""
    places = _by_place(rows)
    ideas_by_place = _ideas_by_place(ideas or [])
    mine = goals_for_planet(goals, planet and planet.uid, planet and planet.server, [])
    answer = {"scope": journal_scope, "coverage": COVERAGE}
    if place is None or not place.strip():
        place_dates = {name: _saved_at(pages[-1]) for name, pages in ideas_by_place.items()}
        place_dates.update({name: _moment(pages[-1]) for name, pages in places.items()})
        listed = []
        for name in sorted(place_dates, key=lambda name: (place_dates[name], name), reverse=True):
            memories = places.get(name, [])
            saved_ideas = ideas_by_place.get(name, [])
            item = _summary(memories) if memories else {"place": saved_ideas[-1]["place"]}
            if saved_ideas:
                item["ideas"] = [_idea(idea, include_words=False) for idea in saved_ideas[:PAGES_SHOWN]]
                item["ideas_have_more"] = len(saved_ideas) > PAGES_SHOWN
            listed.append(item)
        return {**answer, "status": "places" if listed else "no_named_places", "places": listed[offset:offset + PLACES_SHOWN],
                "has_more": len(listed) > offset + PLACES_SHOWN}
    name = _key(place)
    known = set(places) | set(ideas_by_place)
    if name not in known:
        all_places = {**places, **ideas_by_place}
        close = [entries[-1]["place"] for key, entries in all_places.items() if name in key or key in name]
        if len(close) > 1:
            return {**answer, "status": "choose_place", "places": close}
        if len(close) == 1:
            name = _key(close[0])
        elif not find_goals(mine, place):
            return {**answer, "status": "place_not_found",
                    "places": [entries[-1]["place"] for entries in all_places.values()][:PLACES_SHOWN]}
    pages = places.get(name, [])
    saved_ideas = ideas_by_place.get(name, [])
    if not pages and not saved_ideas and not find_goals(mine, place):
        return {**answer, "status": "place_not_found", "places": []}
    result = {**answer, "status": "remembered" if pages else "ideas", "place": pages[-1]["place"] if pages else
              saved_ideas[-1]["place"] if saved_ideas else place}
    if pages:
        result.update(_summary(pages))
        result.update({"memories": [_memory(page) for page in pages[offset:offset + PAGES_SHOWN]],
                       "evidence": PLAYER_WORDS})
    if saved_ideas:
        result["ideas"] = [_idea(idea) for idea in saved_ideas[offset:offset + PAGES_SHOWN]]
        result["ideas_have_more"] = len(saved_ideas) > offset + PAGES_SHOWN
    result["has_more"] = len(pages) > offset + PAGES_SHOWN or len(saved_ideas) > offset + PAGES_SHOWN
    pictured = [page for page in pages if page["image_format"]]
    if len(pictured) > 1:
        result["then_and_now"] = {
            "then": {"entry_id": pictured[0]["entry_id"], **_dated(pictured[0])},
            "now": {"entry_id": pictured[-1]["entry_id"], **_dated(pictured[-1])},
            "action": "Open both with open_journal_picture and show them together. Describe only differences you can see."}
    if open_goals := find_goals(mine, result["place"]):
        result["open_goals_here"] = [{"goal_id": goal["id"], "title": goal["title"]} for goal in open_goals]
    return result
