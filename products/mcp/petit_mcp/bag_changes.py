"""Keep the saved bag in step with what a player just did, by the names they use for items."""

import json
from datetime import datetime
from hashlib import sha256
from typing import Annotated, Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field

from . import catalogue
from .collection import Name
from .ingredients import ItemCount
from .visits import GiftReports

MAX_CHANGES = 50


class Change(BaseModel):
    """One item the player gained or used, in the player's own words and amount."""

    model_config = ConfigDict(extra="forbid")
    name: Name
    direction: Annotated[Literal["gained", "used"], Field(description=(
        "used: the game bag holds fewer now, because the player ate, cooked, sold, gave away or lost it, also by accident. "
        "gained: the game bag holds more now."))]
    quantity: Annotated[int, Field(ge=1, le=2**62, strict=True)]


Changes = Annotated[list[Change], Field(min_length=1, max_length=MAX_CHANGES)]


def fingerprint(changes: list[Change]) -> str:
    """Identify what was asked, so a retry is recognised and a reused ID with other content is not."""
    asked = sorted((catalogue.name_key(change.name), change.direction, change.quantity) for change in changes)
    return sha256(json.dumps(asked).encode()).hexdigest()


def _spellings(name: str) -> list[str]:
    """The name as said, then its other English number: players say "3 strawberries" for the item "Strawberry"."""
    said = " ".join(name.split())
    forms = [said, *catalogue.singular_forms(said)]
    if said.casefold().endswith("y") and len(said) > 2:
        forms.append(said[:-1] + "ies")
    if not said.casefold().endswith("s"):
        forms.append(said + "s")
    return list(dict.fromkeys(forms))


async def resolve(changes: list[Change], language: str) -> dict:
    """Match each said name to one public item. Only an exact name or its other number counts; a guess never does."""
    spellings = {change.name: _spellings(change.name) for change in changes}
    reference = await catalogue.match_names(sorted({form for forms in spellings.values() for form in forms}), language,
                                            inventory_only=True, close=5)
    if reference["status"] != "ok":
        return reference
    matched = reference["matched"]
    undecided = {row["name"]: row for row in reference["unresolved"]}
    items: dict[str, dict] = {}
    unresolved = []
    for change in changes:
        # A name that fits several items stays a question even when its other number happens to fit one.
        ambiguous = undecided.get(change.name, {}).get("reason") == "ambiguous"
        found = None if ambiguous else next((matched[form] for form in spellings[change.name] if form in matched), None)
        if found is None:
            first = undecided.get(change.name, {"name": change.name, "reason": "no_exact_match", "candidates": []})
            unresolved.append({**first, "name": change.name, "direction": change.direction, "quantity": change.quantity})
            continue
        item = items.setdefault(found["id"], {"item_id": found["id"], "name": found["name"], "net": 0, "said": []})
        item["net"] += change.quantity if change.direction == "gained" else -change.quantity
        item["said"].append(change.name)
    return {"status": "ok", "source": reference.get("source"), "items": list(items.values()), "unresolved": unresolved}


def _words(item: dict, change: int) -> str:
    return f"{item['name']} {'+' if change > 0 else '-'}{abs(change)}"


def settle(records: list[dict], items: list[dict], reports: GiftReports | None = None) -> tuple[dict[str, int], list[dict]]:
    """Decide each stack from its saved count alone. Returns the counts to write and one outcome per stack.

    A stack without a count stays unknown, and a use larger than the count is never saved."""
    rows = {row["item_id"]: row for row in records}
    writes: dict[str, int] = {}
    outcomes = []
    for item in items:
        net, row = item["net"], rows.get(item["item_id"])
        base = {"item_id": item["item_id"], "name": item["name"], "change": net}
        if row is None:
            outcomes.append({**base, "status": "count_needed",
                             "action": f"No count is saved for {item['name']}, so its new total is unknown. Ask how many "
                                       "the player has now and save that with record_named_bag_counts. Nothing was changed."})
            continue
        counted = row["quantity"]
        if net == 0:
            outcomes.append({**base, "status": "unchanged", "now": counted, "counted_at": row["observed_at"]})
        elif counted + net < 0:
            outcomes.append({**base, "status": "not_saved", "reason": "would_go_below_zero", "counted": counted,
                             "counted_at": row["observed_at"],
                             "action": f"The saved count of {item['name']} is {counted}, so using {-net} does not fit. "
                                       "Nothing was changed. Ask how many are in the bag now and save that number. It already "
                                       "includes this use, so do not subtract it again."})
        elif counted + net > 2**63 - 1:
            outcomes.append({**base, "status": "not_saved", "reason": "too_large", "counted": counted,
                             "action": "That total is larger than the bag can hold. Ask the player to check the count."})
        else:
            writes[item["item_id"]] = counted + net
            outcome = {**base, "status": "saved", "was": counted, "now": counted + net, "counted_at": row["observed_at"],
                       "line": f"{item['name']}: {counted} → {counted + net}"}
            if reports and (gifted := reports.after_count(item["item_id"], item["name"], row["observed_at"])):
                outcome["recount"] = {**gifted, "action": f"A gift of {item['name']} was reported after that count and may "
                                      "already have used some. Offer to recount it in game."}
            outcomes.append(outcome)
    return writes, outcomes


def dated(outcome: dict, counted_at: str, now: datetime) -> datetime:
    """The date a changed stack carries. It is now, and never before the count it started from.

    A gain says nothing about a gift that may still need subtracting. That stack keeps its count's date,
    so every later plan still asks for the recount."""
    counted = datetime.fromisoformat(counted_at)
    return counted if outcome["change"] > 0 and "recount" in outcome else max(now, counted)


def receipt(change_id: UUID, saved_at: str, outcomes: list[dict], unresolved: list[dict]) -> dict:
    """What happened to every stack, in order, so the player hears what each one is now."""
    saved = [row for row in outcomes if row["status"] == "saved"]
    held = [row for row in outcomes if row["status"] in ("count_needed", "not_saved")]
    if saved:
        status = "partly_saved" if held or unresolved else "saved"
    else:
        status = "nothing_saved" if held or unresolved else "no_change"
    answer = {"status": status, "change_id": str(change_id), "saved_at": saved_at, "stacks": outcomes}
    if unresolved:
        answer["unmatched_names"] = unresolved
        answer["unmatched_action"] = ("These names did not match one item, so nothing was changed for them. Offer the "
                                      "candidates, or ask for the name shown in the bag.")
    if saved:
        answer["take_back"] = "If this was a mistake, call undo_bag_change with this change_id."
    return answer


def replay(stored: dict | None, request: str) -> dict | None:
    """A repeated call returns what the first one did instead of changing the bag again."""
    if stored is None:
        return None
    if stored["fingerprint"] != request:
        return {"status": "change_id_in_use", "change_id": stored["change_id"],
                "action": "That change_id already belongs to a different change. Use a new UUID for a new change."}
    if stored["status"] == "taken_back":
        return {"status": "taken_back", "change_id": stored["change_id"],
                "action": "This change was taken back, so it was not applied again. Use a new UUID to make it once more."}
    return {**stored["receipt"], "status": "already_applied", "first_status": stored["receipt"]["status"],
            "note": "This exact change was already saved, so the bag did not change again."}


def restorable(stored_stacks: list[dict], current: dict[str, dict], *,
               dough_history: dict | None = None) -> tuple[list[dict], list[dict]]:
    """Split a change's stacks into those still as it left them and those touched since."""
    restore, kept = [], []
    for stack in stored_stacks:
        row = current.get(stack["item_id"])
        baseline_changed = (stack.get("archived_dough") and
                            (not dough_history or dough_history["quantity"] != stack["was"]
                             or dough_history["source"] != stack["was_source"]
                             or datetime.fromisoformat(dough_history["observed_at"]) != datetime.fromisoformat(stack["was_counted_at"])))
        if not baseline_changed and row and row["quantity"] == stack["now"] and datetime.fromisoformat(row["observed_at"]) == datetime.fromisoformat(stack["written_at"]):
            restore.append(stack)
        else:
            kept.append({"item_id": stack["item_id"], "name": stack["name"], "status": "changed_since",
                         **({"counted": row["quantity"], "counted_at": row["observed_at"]} if row else {"counted": None}),
                         "action": f"{stack['name']} has a changed count or baseline, so it was left alone. "
                                   "Ask the player for the real count if it matters."})
    return restore, kept


def take_back_receipt(change_id: UUID, restored: list[dict], kept: list[dict]) -> dict:
    status = "taken_back" if not kept else ("partly_taken_back" if restored else "nothing_taken_back")
    return {"status": status, "change_id": str(change_id),
            "restored": [{"item_id": s["item_id"], "name": s["name"], "now": s["was"], "line": f"{s['name']}: {s['now']} → {s['was']}"}
                         for s in restored],
            "left_alone": kept}


def stored_stack(outcome: dict, written_at: str, before: dict) -> dict:
    """Everything needed to put one stack back exactly as it was, including its earlier date and source."""
    return {"item_id": outcome["item_id"], "name": outcome["name"], "was": outcome["was"], "now": outcome["now"],
            "written_at": written_at, "was_counted_at": before["observed_at"], "was_source": before.get("source", "player_report")}


CHANGE_TOOL = (
    "Keep the saved bag in step with what the player just did, without asking for totals. Use it for “my friend gave me "
    "3 strawberries, add that to my stuff”, “I picked 12 wheat”, “I used two eggs”, “ich habe 5 Eier verbraucht”. List every item "
    "said in changes, each with the name as the player says it, gained or used, and the amount. The saved bag "
    "only mirrors the game and can't bring a sold item back: “I accidentally sold 20 wheat, fix my bag” is used 20. Give a new UUID as change_id "
    "for each new request and the same one for a retry, so repeating the call never changes the bag twice. Each saved stack "
    "answers with what it is now; tell the player. A stack with no saved count stays unknown (count_needed): ask how many they "
    "have and save that count. A use larger than the saved count is not saved. A name that fits no single item comes back in "
    "unmatched_names. A gift to a Neighbor is saved with record_neighbor_visit, which leaves the bag alone: save the visit "
    "first, then use this for the bag. To take back a mistake call undo_bag_change with the same change_id.")
UNDO_TOOL = (
    "Take back a bag change the player says was a mistake, using the change_id given to change_bag_by_name. Each stack "
    "goes back to its earlier count and date, unless it was counted or changed since; those are left alone and listed in "
    "left_alone. A change can be taken back once, and the same change_id then never applies again.")
