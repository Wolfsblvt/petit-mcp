"""What is special about this planet: the player's own places, words and finds first, dated readings after."""

from datetime import UTC, datetime

from .places import _by_place, _dated, _memory

TITLE = "What is special about my planet?"
DESCRIPTION = (
    "What's the most special thing about my planet? What could I show a friend? Look in the player's recallable journal "
    "pages first, then in stories they kept, creatures they wrote about and goals they finished. A Neighbor's level or "
    "a profile number is only a reading. Omit planet for the only known planet. "
    "Offer the first treasure with its why, quote player_words as theirs, and let the player decide what is most special. "
    "Private pages stay out. With nothing saved, ask what they love there and add nothing yourself. "
    "The rarest or most valuable thing in their bag is a question for review_bag_space."
)
SHOWN = 5
WORDS = 240
COVERAGE = ("Recallable pages, stories, notes and finished goals in this journal. Private pages are left out and not counted. "
            "A page shows the past. Only the player knows what matters most.")


def _short(memory: dict) -> dict:
    """One line of the player's words is enough to recognize a page. The entry ID opens the rest."""
    memory.pop("agent_note", None)
    if len(memory.get("player_words", "")) > WORDS:
        memory["player_words"] = memory["player_words"][:WORDS].rstrip() + "…"
    return memory


def _told(page: dict) -> str:
    """A correction replaces the first words, also when it clears them."""
    return page["correction"] if page["correction"] is not None else page["player_text"]


def _places(rows: list[dict], journal: str) -> list[dict]:
    found = []
    for visits in _by_place(rows).values():
        told = [page for page in visits if _told(page)]
        latest = (told or visits)[-1]
        why = f"The player saved {len(visits)} pages here." if len(visits) > 1 else "The player named this place."
        found.append({"kind": "place", "name": visits[-1]["place"], "why": why, "pages": len(visits), "since": _dated(visits[0]),
                      "memory": _short(_memory(latest)), "journal": journal})
    return found


def _pages(rows: list[dict], journal: str) -> list[dict]:
    return [{"kind": "page", "name": page["title"], "why": "The player kept this memory in their own words.",
             "memory": _short(_memory(page)), "journal": journal}
            for page in rows if page.get("recall", True) and not page.get("place") and _told(page)]


def find(journals: list[tuple[str, list[dict]]], goals: list[dict], creatures: list[dict]) -> list[dict]:
    """Places come before single pages, and what the player returned to most comes first."""
    places, pages = [], []
    for journal, rows in journals:
        places += _places(rows, journal)
        pages += _pages(rows, journal)
    # The planet's own journal is listed before the personal one, which can also hold other planets.
    own = journals[0][0] if journals else None
    places.sort(key=lambda row: (row["journal"] != own, -row["pages"], not row["memory"]["has_picture"], row["name"].casefold()))
    pages.sort(key=lambda row: (row["journal"] != own, not row["memory"]["has_picture"], row["memory"]["date"], row["name"]))
    stories = [{"kind": "story", "name": goal["title"], "why": f"The player added {len(goal['story_entries'])} entries to this story.",
                "goal_id": goal["id"], "finished": bool(goal["done"])}
               for goal in goals if len(goal.get("story_entries") or []) > 1]
    noted = [{"kind": "creature", "name": row["name"], "why": "The player wrote a note about this find.",
              "player_words": row["note"][:WORDS], "date": row["observed_at"], "date_is": "when it was saved"}
             for row in creatures if row["state"] == "discovered" and row["note"].strip()]
    finished = [{"kind": "goal", "name": goal["title"], "why": "The player set this goal and finished it.", "goal_id": goal["id"]}
                for goal in goals if goal["done"] and len(goal.get("story_entries") or []) < 2]
    # One of each first, so a planet with many pages still shows its other sides.
    rounds, kinds = [], [places, pages, stories, noted, finished]
    while any(kinds) and len(rounds) < SHOWN:
        rounds += [kind.pop(0) for kind in kinds if kind]
    return rounds[:SHOWN]


def readings(roster: dict) -> list[dict]:
    """A dated level is a fact about the profile. It says nothing about what the player loves."""
    levels = [(entry["favor_level"], entry["name"]) for entry in roster.get("entries") or []
              if type(entry.get("favor_level")) is int]
    if roster.get("status") != "observed" or not levels:
        return []
    if datetime.fromisoformat(roster["observed_at"]) > datetime.now(UTC):
        return []
    top = max(level for level, _ in levels)
    return [{"kind": "closest_neighbor", "names": sorted(name for level, name in levels if level == top), "favor_level": top,
             "observed_at": roster["observed_at"], "source": roster.get("source")}]


def answer(planet, journals: list[tuple[str, list[dict]]], goals: list[dict], creatures: list[dict], roster: dict,
           counts: list[dict]) -> dict:
    treasures, dated = find(journals, goals, creatures), readings(roster)
    result = {"status": "remembered" if treasures else "readings_only" if dated else "nothing_saved",
              "role": planet.model_dump() if planet else None, "treasures": treasures, "readings": dated, "coverage": COVERAGE}
    if counts:
        result["bag"] = {"counted_items": len(counts), "last_counted_at": max(row["observed_at"] for row in counts),
                         "note": "Counts are saved but not judged here. review_bag_space lists each item with its price."}
    if not treasures:
        result["action"] = ("Nothing the player wrote is saved for this planet. Ask what they love there or would show a friend "
                            "first. Offer to keep the answer with remember_journal_page.")
    return result
