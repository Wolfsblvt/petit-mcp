"""Pass the Bowl: a recipe that travels between friends, one changed ingredient at a time.

The card file is the phone's `planet-journal-traveling-recipe-1` format. It holds only the words chosen
for the exchange, so making or opening one never reads or changes a bag, recipe book or journal.
"""

import json
from typing import Annotated
from uuid import UUID, uuid4

from pydantic import Field

from .invitations import FRIENDS_WORDS, MAX_CARD_BYTES, InvitationProblem

FORMAT = "planet-journal-traveling-recipe-1"
# An iPhone opens this ending in Dear Little Planet. The content is JSON.
FILE_NAME = "Traveling recipe.petitrecipe"
DARE = "Change one ingredient and pass it on."
Title = Annotated[str, Field(min_length=1, max_length=200)]
Ingredient = Annotated[str, Field(min_length=1, max_length=200)]
Ingredients = Annotated[list[Ingredient], Field(min_length=1, max_length=50)]
Note = Annotated[str, Field(max_length=2000)]


def version(title: str, ingredients: list[str], note: str = "", card_id: str | None = None) -> dict:
    """Trim the words the same way the phone does. Every ingredient stays on one line."""
    name, slots = title.strip(), [ingredient.strip() for ingredient in ingredients]
    if not name or not slots or not all(slots) or any(len(slot.splitlines()) != 1 for slot in slots):
        raise InvitationProblem("A traveling recipe needs a title and at least one ingredient, each on its own line.")
    return {"id": card_id or str(uuid4()).upper(), "title": name, "ingredients": slots, "note": note.strip() or None}


def swap(versions: list[dict], ingredient_number: int, ingredient: str, title: str, note: str = "") -> list[dict]:
    """Keep every other slot, including its written quantity."""
    slots = list(versions[-1]["ingredients"])
    if not 1 <= ingredient_number <= len(slots) or ingredient.strip() == slots[ingredient_number - 1]:
        raise InvitationProblem(f"Choose one ingredient from 1 to {len(slots)} and something different to put in its place.")
    slots[ingredient_number - 1] = ingredient
    return [*versions, version(title, slots, note)]


def readable(versions: list[dict]) -> str:
    """The same words the phone shares as text."""
    entries = ["\n".join([row["title"], *(f"• {slot}" for slot in row["ingredients"]), *([row["note"]] if row["note"] else [])])
               for row in versions]
    return "\n\n".join([*entries, DARE])


def file_text(versions: list[dict]) -> str:
    rows = [{key: value for key, value in row.items() if value is not None} for row in versions]
    return json.dumps({"format": FORMAT, "versions": rows}, ensure_ascii=False)


def parse(data: str | bytes) -> list[dict]:
    """Open a card made on the phone or by a server. Each version must change exactly one ingredient."""
    if len(data.encode() if isinstance(data, str) else data) > MAX_CARD_BYTES:
        raise InvitationProblem("This file is too large to be a traveling recipe.")
    try:
        saved = json.loads(data)
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise InvitationProblem("This isn’t a traveling recipe file.") from None
    if not isinstance(saved, dict) or saved.get("format") != FORMAT:
        raise InvitationProblem("This isn’t a traveling recipe file. Open an invitation with open_traveling_invitation.")
    try:
        versions = [version(row["title"], row["ingredients"], row.get("note") or "", str(UUID(row["id"])).upper())
                    for row in saved["versions"]]
        intact = all(kept["title"] == row["title"] and kept["ingredients"] == row["ingredients"]
                     for kept, row in zip(versions, saved["versions"]))
    except (KeyError, TypeError, ValueError, AttributeError):
        raise InvitationProblem("This traveling recipe is damaged.") from None
    if not versions or not intact or len({row["id"] for row in versions}) != len(versions):
        raise InvitationProblem("This traveling recipe is damaged.")
    for earlier, later in zip(versions, versions[1:]):
        before, after = earlier["ingredients"], later["ingredients"]
        if len(before) != len(after) or sum(old != new for old, new in zip(before, after)) != 1:
            raise InvitationProblem("Every version of a traveling recipe changes exactly one ingredient. This file doesn’t.")
    return versions


def shareable(versions: list[dict]) -> dict:
    """Readable text to paste anywhere, and the file a friend can open in Pass the Bowl or a companion server."""
    current = versions[-1]
    result = {"recipe": {"title": current["title"], "ingredients": current["ingredients"], "note": current["note"]},
              "earlier_versions": [row["title"] for row in versions[:-1]],
              "readable_card": readable(versions), "file_history": "all versions"}
    card_file = file_text(versions)
    if len(card_file.encode("utf-8")) <= MAX_CARD_BYTES:
        # Keep the existing file_json path for cards the companion can accept as an attachment.
        result.update(file_name=FILE_NAME, file_json=card_file, file_status="ready")
    else:
        # Never put a smaller, history-losing file at the full-history choice's familiar key.
        result["file_status"] = "too large for chat attachment"
    return result


def opened(versions: list[dict], ingredient_number: int | None = None, new_ingredient: str = "", title: str = "",
           note: str = "") -> dict:
    """Present the friend's versions as theirs. One swap makes the player's own version to pass on."""
    answer = {"from_sender": shareable(versions), "notice": FRIENDS_WORDS,
              "numbered_ingredients": {str(number): slot for number, slot in enumerate(versions[-1]["ingredients"], 1)}}
    if ingredient_number is None:
        if new_ingredient.strip() or title.strip() or note.strip():
            raise InvitationProblem("Choose the number of the one ingredient the player changes.")
        return answer
    passed_on = swap(versions, ingredient_number, new_ingredient, title or versions[-1]["title"], note)
    latest_only = shareable(passed_on[-1:])
    latest_only["file_history"] = "this version only"
    return {**answer, "with_earlier_versions": shareable(passed_on), "this_version_only": latest_only}
