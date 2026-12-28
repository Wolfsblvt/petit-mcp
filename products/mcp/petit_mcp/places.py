"""The planet I remember: a named corner of the planet through its journal pages, oldest view to newest."""

from .ingredients import PlanetRole
from .outings import PLAYER_WORDS, _moment
from .planning import find_goals, goals_for_planet

PLACES_SHOWN = 50
PAGES_SHOWN = 20
WORDS_SHOWN = 600
COVERAGE = ("Uses recallable pages in this journal that carry a place name. Pages kept private stay out and are not counted. "
            "A page shows how the player saw the place then, not how it looks in game now.")


def _key(name: str) -> str:
    return " ".join(name.split()).casefold()


def _by_place(rows: list[dict]) -> dict[str, list[dict]]:
    """Group pages by place, oldest first, however the name was capitalized."""
    places: dict[str, list[dict]] = {}
    for page in sorted(rows, key=lambda page: (_moment(page), page["recorded_at"])):
        if page.get("recall") and page.get("place"):
            places.setdefault(_key(page["place"]), []).append(page)
    return places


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


def revisit(rows: list[dict], goals: list[dict], place: str | None, *, planet: PlanetRole | None, journal_scope: str,
            offset: int = 0) -> dict:
    """Without a place, list the named corners. With one, tell its story and pair its first and latest pictures."""
    places = _by_place(rows)
    answer = {"scope": journal_scope, "coverage": COVERAGE}
    if place is None or not place.strip():
        listed = [_summary(pages) for pages in sorted(places.values(), key=lambda pages: _moment(pages[-1]), reverse=True)]
        return {**answer, "status": "places" if listed else "no_named_places", "places": listed[offset:offset + PLACES_SHOWN],
                "has_more": len(listed) > offset + PLACES_SHOWN}
    name = _key(place)
    if name not in places:
        close = [pages[-1]["place"] for key, pages in places.items() if name in key or key in name]
        if len(close) != 1:
            return {**answer, "status": "choose_place" if close else "place_not_found",
                    "places": close or [pages[-1]["place"] for pages in places.values()][:PLACES_SHOWN]}
        name = _key(close[0])
    pages = places[name]
    pictured = [page for page in pages if page["image_format"]]
    result = {**answer, "status": "remembered", **_summary(pages),
              "memories": [_memory(page) for page in pages[offset:offset + PAGES_SHOWN]],
              "has_more": len(pages) > offset + PAGES_SHOWN, "evidence": PLAYER_WORDS}
    if len(pictured) > 1:
        result["then_and_now"] = {
            "then": {"entry_id": pictured[0]["entry_id"], **_dated(pictured[0])},
            "now": {"entry_id": pictured[-1]["entry_id"], **_dated(pictured[-1])},
            "action": "Open both with open_journal_picture and show them together. Describe only differences you can see."}
    mine = goals_for_planet(goals, planet and planet.uid, planet and planet.server, [])
    if ideas := find_goals(mine, pages[-1]["place"]):
        result["open_goals_here"] = [{"goal_id": goal["id"], "title": goal["title"]} for goal in ideas]
    return result
