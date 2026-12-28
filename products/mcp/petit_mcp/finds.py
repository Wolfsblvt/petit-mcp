"""Name something the player found from how it looks, using the public descriptions."""

import asyncio
import math
import re
from collections import Counter
from typing import Annotated, Any, Literal

from pydantic import BeforeValidator, Field, StringConstraints

from . import catalogue, catching, hunting, ingredient_groups

TITLE = "What did I find?"
DESCRIPTION = (
    "What is this thing I found, saw or caught, and is it worth keeping? Use when the player describes how something looks "
    "or shares a picture and wants its name. Pass looks as single English words in any chat language: colors, shape, pattern, "
    "size, and your own guesses at what it is, such as anemone or mushroom. Give kind when sure: fish, bug, shore for a creature "
    "on the beach, or plant for flowers, crops, shells and other gathered things. Add habitat when they said where a creature was. "
    "Compare the returned descriptions with what they told you, name the best one or two as a possibility, and ask for one "
    "detail that separates them. rarity, sells_for, dishes, exhibit and you help decide what to keep. For who wants it, use "
    "find_who_likes_item. If they want a hint or like keeping the mystery, use narrow_creature_sighting instead."
)
Look = Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=40)]
Looks = Annotated[list[Look], Field(min_length=1, max_length=16)]
PLANT_WORDS = dict.fromkeys(("plant", "plants", "flower", "flowers", "crop", "crops", "mushroom", "mushrooms", "fruit", "fruits",
                             "shell", "shells", "forage", "tree", "trees"), "plant")
FoundKind = Annotated[Literal["fish", "bug", "shore", "plant"], BeforeValidator(
    lambda value: PLANT_WORDS.get(value.strip().casefold(), catching.kind_word(value)) if isinstance(value, str) else value)]
TABLES = ("/critter", "/forage", "/crop")
LISTED = 6
NAME_WEIGHT = 2
FILLER = {"the", "and", "with", "like", "looks", "looking", "very", "that", "this", "thing", "something", "kind", "has", "its", "for", "from",
          "are", "was", "not", "but", "some", "maybe"}


def stem(word: str) -> str:
    """Fold simple English endings, so striped, stripes and stripe agree."""
    for ending in ("ing", "ed", "es", "s", "y", "e"):
        if word.endswith(ending) and len(word) - len(ending) >= 3:
            word = word[:-len(ending)]
            break
    return word[:-1] if len(word) > 3 and word[-1] == word[-2] else word


def words(text: str) -> set[str]:
    return {stem(word) for word in re.findall(r"[a-z]{3,}", text.lower()) if word not in FILLER}


def _facts(row: dict) -> str:
    kinds = [catalogue.localized(group.get("name"), "eng") for group in row.get("countsAs") or [] if isinstance(group, dict)]
    return " ".join(filter(None, [catalogue.localized(row.get("creatureClass"), "eng"),
                                  ingredient_groups.recipe_fact(row, "Type", "eng"), *kinds]))


def _grade_of(row: dict) -> str | None:
    """One crop has up to four grades with near-identical looks. Only its ordinary grade is compared."""
    crop = ingredient_groups.recipe_fact(row, "Crop", "eng")
    return crop if crop and ingredient_groups.recipe_fact(row, "Rank", "eng") != "Normal" else None


def rank(rows: list[dict], looks: list[str]) -> list[tuple[dict, list[str]]]:
    """Rare words count more, and a word in the name counts double."""
    asked = {stem(word): word for look in looks for word in re.findall(r"[a-z]{3,}", look.lower()) if word not in FILLER}
    described = [(row, words(catalogue.localized(row.get("name"), "eng") or ""),
                  words(f"{catalogue.localized(row.get('description'), 'eng') or ''} {_facts(row)}")) for row in rows]
    seen = Counter(word for _, name, text in described for word in name | text)
    scored = []
    for row, name, text in described:
        matched = [word for word in asked if word in name or word in text]
        if matched:
            score = sum(math.log(1 + len(rows) / seen[word]) * (NAME_WEIGHT if word in name else 1) for word in matched)
            scored.append((score, len(matched), row, [asked[word] for word in matched]))
    scored.sort(key=lambda entry: (-entry[0], -entry[1], entry[2]["id"]))
    return [(row, matched) for _, _, row, matched in scored]


def _kind(row: dict) -> str | None:
    return catching.CATEGORY_KIND.get(row.get("category")) if row["kind"] == "critter" else "plant"


def _answer(row: dict, matched: list[str], language: str, marks: dict | None) -> dict:
    creature = row["kind"] == "critter"
    answer = {"id": row["id"], "name": catalogue.localized(row.get("name"), language), "matched": matched,
              "description": catalogue.localized(row.get("description"), "eng"), "picture": row.get("icon"),
              "kind": _kind(row)}
    if creature:
        answer["habitat"] = hunting.place_name(row, language)
        answer["rarity"] = ingredient_groups.creature_rarity(row)
        if lives := ingredient_groups.recipe_fact(row, "Distribution", language):
            answer["distribution"] = lives
        answer["windows"] = catching.listed_windows(row["spawn"] if isinstance(row.get("spawn"), list) else [])
        if exhibit := ingredient_groups.recipe_fact(row, "Exhibit", language):
            answer["exhibit"] = exhibit
        if marks is not None:
            answer["you"] = catching.mark_status(marks.get(row["id"]))
    elif found := ingredient_groups.recipe_fact(row, "Obtained from", language):
        answer["obtained_from"] = found
    if (price := ingredient_groups.listed_price(row.get("sellPrice"))) is not None:
        answer["sells_for"] = price
    if dishes := row.get("cooksInto"):
        answer["dishes"] = len(dishes)
    return answer


async def identify(looks: list[str], kind: str | None, habitat: hunting.Habitat | None, language: str,
                   collection: list[dict] | None = None, donations: list[dict] | None = None) -> dict[str, Any]:
    """Only whole public tables are requested. The player's words and marks are compared on this host."""
    langs = "eng" if language == "eng" else f"{language},eng"
    sources = await asyncio.gather(*(catalogue.fetch(path, langs=langs) for path in TABLES))
    rows = [row for source in sources if source["status"] == "ok" and isinstance(source["data"], list) for row in source["data"]
            if isinstance(row, dict) and isinstance(row.get("id"), str) and isinstance(row.get("kind"), str)]
    missing = [path[1:] for path, source in zip(TABLES, sources) if source["status"] != "ok"]
    if not rows:
        return {**sources[0], "status": "unavailable", "looks": looks}
    pool = [row for row in rows if not _grade_of(row) and (kind is None or _kind(row) == kind)
            and not (habitat and row["kind"] == "critter" and row.get("habitat") != habitat)]
    marks = None
    if collection is not None or donations is not None:
        marks, _ = catching.player_marks([row for row in rows if row["kind"] == "critter"], language, collection or [], donations or [])
    ranked = rank(pool, looks)
    return {"status": "ok" if ranked else "no_match", "looks": looks, "kind": kind, "habitat": habitat, "compared": len(pool),
            "possible": [_answer(row, matched, language, marks) for row, matched in ranked[:LISTED]],
            "others": max(0, len(ranked) - LISTED),
            **({"incomplete": f"These public tables did not load: {', '.join(missing)}."} if missing else {}),
            "coverage": "Descriptions cover catchable creatures, gathered things and crops, and some never mention a color. "
                        "A match is a possibility, not proof. A picture or one more detail helps. "
                        + ("Try other words for the same look, or drop the kind and habitat. " if not ranked else "")
                        + "Everyday creatures have no listed rarity. The stars on one catch show its size instead. "
                        + "Without a saved mark, whether the player already has it is unknown.",
            "source": "https://miracleparade.com"}
