"""Curated, offline first-pick gift advice for a typical Neighbor visit."""

from collections.abc import Iterable
from datetime import date, datetime
from typing import Annotated
from zoneinfo import ZoneInfo

from pydantic import BaseModel, Field, StringConstraints

from . import catalogue, shared_files, visits

GUIDE_SOURCE = "https://www.reddit.com/r/PetitPlanet/comments/1yw91oq/loweffort_gifts_for_each_neighbor/"
CATALOGUE_SOURCE = "https://api.miracleparade.com/v1/neighbor?langs=eng,deu"
_GUIDE = shared_files.read("easy-gifts.json")


def guide() -> dict:
    """Return the shared public choices for item-to-Neighbor lookup."""
    return _GUIDE


GiftChoiceID = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]


class SelectedGift(BaseModel):
    """One exact item choice and how many servings the player plans to give."""

    id: GiftChoiceID
    quantity: int = Field(ge=1, le=99)


def _localized(value, language: str):
    if isinstance(value, dict):
        return value.get(language, value.get("eng", ""))
    return value


def _choice(choice: dict, language: str) -> dict:
    result = {key: value for key, value in choice.items()
              if key not in {"item", "how", "why", "unlock", "inputs", "matching_ids"}}
    for field in ("item", "how", "why"):
        result[field] = _localized(choice[field], language)
    if "unlock" in choice:
        result["unlock"] = _localized(choice["unlock"], language)
    if "inputs" in choice:
        result["inputs"] = [{"item": _localized(row["item"], language), "quantity": row["quantity"]}
                            for row in choice["inputs"]]
    if "sale_value" in choice:
        result["sale_currency"] = "Dough" if language == "eng" else "Moneten"
        result["sale_value_basis"] = "normal_item_sale"
    return result


def _preparation(selected_gifts: Iterable[SelectedGift], language: str) -> list[dict]:
    choices = {choice["id"]: choice for row in _GUIDE.values()
               for choice in (row["first"], *row["alternatives"])}
    totals: dict[str, int] = {}
    for selected in selected_gifts:
        if selected.id not in choices:
            raise ValueError(f"Choose a gift item ID returned by this lookup: {selected.id}.")
        totals[selected.id] = totals.get(selected.id, 0) + selected.quantity

    result = []
    for item_id, quantity in totals.items():
        choice = choices[item_id]
        inputs = [{"item": _localized(row["item"], language), "quantity": row["quantity"] * quantity}
                  for row in choice.get("inputs", [])]
        row = {"id": item_id, "item": _localized(choice["item"], language), "quantity": quantity,
               "station": choice.get("station"), "inputs": inputs}
        if "unlock" in choice:
            row["unlock"] = _localized(choice["unlock"], language)
        if not choice.get("inputs"):
            row["note"] = ("No recipe or material list is published for this gift." if language == "eng"
                           else "Für dieses Geschenk ist keine Rezept- oder Materialliste angegeben.")
        result.append(row)
    return result


def with_visit_note(answer: dict, history: dict, local_timezone: ZoneInfo | None) -> dict:
    """Show every note that could be newest within the scoped visit history."""
    visit = next(iter(history["visits"]), None)
    timed = datetime.fromisoformat(visit["visited_at"]) if visit else None
    days = [(row, *visits.local_day_bounds(date.fromisoformat(row["gifted_on"]), row["time_zone"]))
            for row in history.get("gift_days", [])]
    starts = [start for _, start, _ in days]
    if timed is not None:
        starts.append(timed)
    if not starts:
        return answer

    latest_start = max(starts)
    choices = []
    if timed == latest_start:
        note = {"note": visit["note"], "visited_at": visit["visited_at"], "source": "player-reported visit"}
        if local_timezone:
            local = timed.astimezone(local_timezone)
            note.update(local_date=local.date().isoformat(), local_timezone=local_timezone.key)
        choices.append(note)
    # A recorded day can be newest only if it extends past every other note's earliest possible time.
    choices.extend({key: row[key] for key in ("note", "gifted_on", "time_zone", "precision", "source")}
                   for row, _, end in days if end > latest_start)
    if len(choices) == 1:
        return {**answer, "last_visit_note": choices[0]}
    return {**answer, "possible_last_visit_notes": choices}


def lookup(name: str, language: str = "eng", *,
           selected_gifts: Iterable[SelectedGift] | None = None) -> dict:
    """Return one Neighbor's practical gift guide without reading catalogue or account data."""
    normalized = catalogue.name_key(name)
    matches = []
    for slug, row in _GUIDE.items():
        labels = {row["names"].get("eng", ""), row["names"].get("deu", ""), *row["aliases"]}
        if normalized and any(catalogue.name_key(label) == normalized for label in labels):
            matches.append((slug, row))

    if len(matches) != 1:
        names = [row["names"].get(language, row["names"]["eng"]) for row in _GUIDE.values()]
        return {"status": "not_found" if not matches else "ambiguous", "matches": names if matches else [],
                "known_neighbors": names}

    slug, row = matches[0]
    result = {
        "status": "ok", "neighbor": row["names"].get(language, row["names"]["eng"]), "slug": slug,
        "first_pick": _choice(row["first"], language),
        "alternatives": [_choice(item, language) for item in row["alternatives"]],
        "other_neighbors": [
            {"neighbor": other["names"].get(language, other["names"]["eng"]),
             "first_pick": _localized(other["first"]["item"], language)}
            for other_slug, other in _GUIDE.items() if other_slug != slug
        ],
        "sources": [GUIDE_SOURCE, CATALOGUE_SOURCE],
        "note": ({
            "eng": ("Check your bag and today’s gift status in game. Sale values are for the gift itself. "
                    "Ingredient prices show what you’d give up to make it."),
            "deu": ("Schau im Spiel in deinen Rucksack und prüfe, ob du heute noch etwas schenken kannst. "
                    "Der Verkaufswert gilt fürs Geschenk. Die Zutatenpreise zeigen, was du fürs Kochen aufgibst."),
        }.get(language, "Typical-visit guidance only. Check availability, unlocks and gift eligibility in game.")),
    }
    if selected_gifts:
        result["combined_preparation"] = _preparation(selected_gifts, language)
    return result
