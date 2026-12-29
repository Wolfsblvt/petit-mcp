"""Allocate recorded items across recipe slots without spending a stack twice."""

from collections import defaultdict, deque
from datetime import UTC, datetime, timedelta
from typing import TYPE_CHECKING, Annotated, Literal

from pydantic import AfterValidator, AwareDatetime, BaseModel, Field

if TYPE_CHECKING:
    from .visits import GiftReports

ItemId = Annotated[str, Field(pattern=r"^[a-zA-Z0-9_-]+\.[a-zA-Z0-9_.-]+$", max_length=160)]
ItemCount = Annotated[int, Field(ge=0, le=2**63 - 1, strict=True)]
BagCounts = Annotated[dict[ItemId, ItemCount], Field(min_length=1, max_length=500)]
BagItemIDs = Annotated[list[ItemId], Field(min_length=1, max_length=500)]
PlanetUid = Annotated[str, Field(pattern=r"^[0-9]{1,24}$")]
Region = Annotated[str, Field(pattern=r"^[a-zA-Z0-9_-]{1,80}$")]
BagSource = Literal["player_report", "screenshot"]


class PlanetRole(BaseModel):
    """Identify the planet and region that own a set of player records."""

    uid: PlanetUid
    server: Region


class RecordedIngredient(BaseModel):
    """Portable player-recorded count for one stack on one planet."""

    uid: PlanetUid
    server: Region
    item_id: ItemId
    quantity: ItemCount
    observed_at: AwareDatetime
    source: BagSource = "player_report"


def observation_time(source: BagSource, supplied: datetime | None) -> datetime:
    """A screenshot depicts its capture time, which can differ from the time of upload."""
    if source == "screenshot" and supplied is None:
        raise ValueError("Supply the capture time with timezone for a reading from a screenshot.")
    return supplied or datetime.now(UTC)


def check_observation_time(stamp: datetime) -> None:
    """Allow small clock differences without letting a future reading outrank subsequent observations."""
    if stamp > datetime.now(UTC) + timedelta(minutes=2):
        raise ValueError("Check your device clock. A reading cannot be more than two minutes in the future.")


def dated_observation(value: str) -> str:
    """Validate an observation while retaining the original offset and precision for transfer."""
    instant = datetime.fromisoformat(value)
    if instant.utcoffset() is None:
        raise ValueError("Give the confirmed time with its UTC offset.")
    check_observation_time(instant)
    return value


ObservationTime = Annotated[str, Field(strict=True,
    pattern=r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$"), AfterValidator(dated_observation)]


def bag_receipt(counts: dict[str, int], recorded: set[str], stamp: str, *, same_time: set[str] | None = None) -> dict:
    """Report exactly which stacks accepted this observation, including partial stale batches."""
    same_time = same_time or set()
    result = {"observed_at": stamp, "recorded": sorted(recorded),
              "newer_counts_preserved": sorted(counts.keys() - recorded - same_time)}
    if same_time:
        result["same_time_counts_preserved"] = sorted(same_time)
    return result


def reserve_checks(records: list[dict], requested: dict[str, int] | None, reports: "GiftReports | None" = None,
                   names: dict[str, str] | None = None) -> dict:
    """Compare explicit holds with usable counts. An absent count or a later gift leaves the shortfall unknown.

    Gifts can be reported by title, so names let a held stack match them before its own recipe or price is known.
    """
    rows = {row["item_id"]: row for row in records}
    checks = {}
    for item, amount in (requested or {}).items():
        if not amount:
            continue
        if item not in rows:
            checks[item] = {"requested": amount,
                            "action": f"No counted stack has the ID {item}, so nothing is set aside from this bag. "
                                      "Match the ID to a counted stack, or ask for a count."}
            continue
        row = rows[item]
        counted = row["quantity"]
        name = row.get("name") or (names or {}).get(item)
        gifted = reports.after_count(item, name, row["observed_at"]) if reports and counted and "observed_at" in row else None
        if gifted:
            # A gift can only lower the stack, so a counted gap is the least the player is missing.
            gap = amount - counted
            checks[item] = {"requested": amount, "counted": counted, **({"minimum_shortfall": gap} if gap > 0 else {}), "recount": {
                **gifted, "counted_at": row["observed_at"],
                "action": f"Recount {name or item} before relying on the {amount} set aside. "
                          + (f"The last count was already {gap} short, and a" if gap > 0 else "A")
                          + " reported gift may have used that stack."}}
        elif counted < amount:
            checks[item] = {"requested": amount, "counted": counted, "shortfall": amount - counted}
    return checks


def available_counts(records: list[dict], set_aside: dict[str, int] | None) -> dict[str, int]:
    """Keep counted zeroes distinct from uncounted stacks after reserving gifts."""
    reserved = set_aside or {}
    return {row["item_id"]: max(0, row["quantity"] - reserved.get(row["item_id"], 0)) for row in records}


def bag_counts_at(records: list[dict], at: datetime) -> tuple[list[dict], list[dict]]:
    """Keep later observations visible while excluding them from this plan's usable bag."""
    current, future = [], []
    for row in records:
        if datetime.fromisoformat(row["observed_at"]) > at:
            future.append(row)
        else:
            current.append(row)
    return current, future


def saved_bag(records: list[dict]) -> dict:
    """Say that a plan's planet has bag counts, so nobody asks the player to list them again."""
    if not records:
        return {}
    newest = max((row["observed_at"] for row in records), key=datetime.fromisoformat)
    return {"saved_bag": {"stacks": len(records), "last_counted_at": newest,
                          "use": "Cook with find_dishes_from_my_bag, craft with find_crafts_from_my_bag (for_dough to compare "
                                 "listed furniture and material prices) or choose gifts "
                                 "with plan_neighbor_gift_round."}}


def bag_observation(uid: str, server: str, records: list[dict], item_ids: list[str] | None = None,
                    *, reports: "GiftReports | None" = None) -> dict:
    """Report dated counts for a whole bag or the exact items in a player's question."""
    requested = set(item_ids) if item_ids is not None else None
    counts = []
    for row in records:
        item = row["item_id"]
        if requested is not None and item not in requested:
            continue
        gift = reports.after_count(item, None, row["observed_at"]) if reports and row["quantity"] else None
        if gift:
            row = {**row, "recount": {**gift, "action": "A reported gift may have used this counted item. Check what is left."}}
        counts.append(row)
    result = {"source": "player-recorded counts", "role": {"uid": uid, "server": server}, "counts": counts,
              "coverage": "Counts reflect the last observation of each stack. An unrecorded stack has unknown quantity."}
    if requested is not None:
        result["unrecorded_item_ids"] = sorted(requested - {row["item_id"] for row in counts})
        if others := len(records) - len(counts):
            result["other_counted_items"] = others
    return result


def plan_from_records(recipe: dict, uid: str, server: str, records: list[dict], *,
                      set_aside: dict[str, int] | None = None, batch_size: int | None = None,
                      reports: "GiftReports | None" = None, counts_for_this_check: dict[str, int] | None = None,
                      deferred_items: frozenset[str] = frozenset()) -> dict:
    """Compare relevant dated records and optional one-off counts without saving them."""
    slots = recipe["requirements"]
    relevant = {}
    for slot in slots:
        for item in slot["alternatives"]:
            item_id = item["id"]
            relevant[item_id] = item.get("name") or relevant.get(item_id)
    for row in records:
        if row["item_id"] in relevant and not relevant[row["item_id"]] and row.get("name"):
            relevant[row["item_id"]] = row["name"]
    # A count supplied for this answer replaces the saved observation, even if it is zero.
    saved = [row for row in records if row["item_id"] in relevant and row["item_id"] not in (counts_for_this_check or {})]
    current, future_counts = bag_counts_at(saved, datetime.now(UTC))
    selected_by_item = {row["item_id"]: row for row in current}
    for item_id, quantity in (counts_for_this_check or {}).items():
        if item_id in relevant:
            selected_by_item[item_id] = {"item_id": item_id, "quantity": quantity, "source": "this_check"}
    selected = [{**row, "name": relevant[item_id]} if relevant[item_id] else row
                for item_id, row in selected_by_item.items()]
    counts = available_counts(selected, set_aside)
    comparison = compare_stock(slots, counts, batch_size=batch_size, deferred_items=deferred_items)
    if set_aside:
        comparison["set_aside"] = {key: value for key, value in set_aside.items() if key in relevant}
        if checks := reserve_checks(selected, comparison["set_aside"], reports):
            comparison["reserve_checks"] = checks
    if future_counts:
        comparison["future_counts"] = future_counts
    if reports:
        # A single-dish capacity can use alternatives outside the first batch's allocation.
        used = {item for slot in comparison["slots"] for item in slot["use"]}
        checks = []
        for row in selected:
            item = row["item_id"]
            if row.get("source") == "this_check" or not counts[item] or (item not in used and not comparison.get("batch_capacity")):
                continue
            if gifted := reports.after_count(item, row.get("name"), row["observed_at"]):
                label = f"{row['name']} [{item}]" if row.get("name") else item
                checks.append({"item_id": item, **gifted, "counted_at": row["observed_at"],
                               "action": f"Recount {label} before cooking. A reported gift may have used this stack."})
        if checks:
            comparison["recount_before_cooking"] = checks
    has_temporary_count = any(row.get("source") == "this_check" for row in selected)
    source = "includes one-off player counts" if has_temporary_count else "player-recorded counts"
    return {**recipe, "stock_comparison": {"source": source, "role": {"uid": uid, "server": server},
            "records_used": selected, **comparison}}


def compare_stock(requirements: list[dict], counts: dict[str, int], *,
                  batch_size: int | None = None, in_order: bool = False,
                  deferred_items: frozenset[str] = frozenset()) -> dict:
    """Find a maximum allocation, adding deferred stock after allocating the other stacks."""
    residual = defaultdict(dict)
    origin, finish = "bag", "recipe"

    def connect(left, right, amount):
        residual[left][right] = amount
        residual[right][left] = 0

    def connect_options(index, options, quantity):
        for item in options:
            if item in counts:
                connect(item, index, quantity)
                if item not in residual[origin]:
                    connect(origin, item, counts[item])

    choices = []
    deferred_slots = []
    for index, slot in enumerate(requirements):
        options = list(dict.fromkeys(item["id"] for item in slot["alternatives"] if item.get("id")))
        choices.append(options)
        quantity = slot["quantity"]
        if quantity is None:
            continue
        connect(index, finish, quantity)
        connect_options(index, (item for item in options if item not in deferred_items), quantity)
        if deferred := [item for item in options if item in deferred_items and item in counts]:
            deferred_slots.append((index, deferred, quantity))
        # Fill each prefix of the route before admitting another stop. Later
        # stops can still swap earlier gifts, but cannot leave a filled stop empty.
        if in_order:
            _fill_available(residual, origin, finish)
    if not in_order:
        _fill_available(residual, origin, finish)

    # Fallbacks can open another stop by moving a confirmed gift between stops.
    # The existing flow stays in the network, so this cannot spend fewer confirmed units.
    for index, options, quantity in deferred_slots:
        connect_options(index, options, quantity)
        if in_order:
            _fill_available(residual, origin, finish)
    if deferred_slots and not in_order:
        _fill_available(residual, origin, finish)

    slots = []
    incomplete = not requirements
    remaining = 0
    known_shortage = False
    for index, (slot, options) in enumerate(zip(requirements, choices)):
        needed = slot["quantity"]
        allocated = {item: residual[index][item] for item in options if residual[index].get(item, 0) > 0}
        missing = None if needed is None else needed - sum(allocated.values())
        unrecorded = [item for item in options if item not in counts]
        minimum_short = None
        # Fits a requirement summarizes without listing are unrecorded by construction.
        unlisted = slot.get("other_fits") or 0
        if needed is not None and options and not unrecorded and not unlisted and not slot.get("options_partial"):
            minimum_short = max(0, needed - sum(counts[item] for item in options))
            known_shortage |= minimum_short > 0
        slots.append({"label": slot["label"], "needed": needed, "use": allocated,
                      "unfilled": missing, "unrecorded_options": unrecorded,
                      "minimum_short_from_recorded_counts": minimum_short,
                      "options_partial": bool(slot.get("options_partial")),
                      **({"other_fits": unlisted} if unlisted else {})})
        incomplete |= needed is None or not options
        remaining += missing or 0

    if incomplete:
        status = "incomplete_recipe"
    elif remaining == 0:
        status = "covered_by_recorded_counts"
    else:
        unchecked = _trace_substitutes(requirements, slots)
        status = "check_unrecorded_counts" if unchecked and not known_shortage else "need_more_ingredients"
    result = {"status": status, "slots": slots,
              "coverage": "One allocation against the recorded counts. Unfilled quantities may be in unrecorded stacks. Planning does not consume stock."}
    if batch_size is not None:
        result["batch_capacity"] = None if incomplete else _batch_capacity(requirements, counts, batch_size)
    return result


def _fill_available(residual: dict, origin: str, finish: str) -> None:
    # Reverse edges allow a later, more specific slot to reclaim a suitable
    # ingredient when an earlier slot could use another item instead.
    while True:
        parent = {origin: None}
        queue = deque([origin])
        while queue and finish not in parent:
            node = queue.popleft()
            for other, capacity in residual[node].items():
                if capacity > 0 and other not in parent:
                    parent[other] = node
                    queue.append(other)
        if finish not in parent:
            break
        path = []
        node = finish
        while node != origin:
            prior = parent[node]
            path.append((prior, node))
            node = prior
        usable = min(residual[a][b] for a, b in path)
        for a, b in path:
            residual[a][b] -= usable
            residual[b][a] += usable


def _trace_substitutes(requirements: list[dict], slots: list[dict]) -> bool:
    """Trace gaps backwards to stacks that could help. Offer one swap so hints never spend the same unit twice."""
    consumers = defaultdict(list)
    for index, slot in enumerate(slots):
        for key in slot["use"]:
            consumers[key].append(index)
    queue = deque(i for i, slot in enumerate(slots) if slot["unfilled"])
    parent = dict.fromkeys(queue)
    unchecked = False
    while queue:
        index = queue.popleft()
        slot = slots[index]
        unchecked |= bool(slot["unrecorded_options"] or slot["options_partial"] or slot.get("other_fits"))
        if parent[index] is not None and slot["unrecorded_options"]:
            key = slot["unrecorded_options"][0]
            names = {item["id"]: item.get("name") or item["id"] for row in requirements
                     for item in row["alternatives"] if item.get("id")}
            steps = []
            limit = None
            incoming = key
            while parent[index] is not None:
                target, freed = parent[index]
                amount = slots[index]["use"][freed]
                limit = min(limit, amount) if limit is not None else amount
                steps.append(f"use {names[incoming]} for {slots[index]['label']} to free {names[freed]}")
                incoming, index = freed, target
            quantity = min(limit, slots[index]["unfilled"])
            slots[index]["swap_to_check"] = {
                "item_id": key, "name": names[key], "quantity": quantity,
                "instruction": f"Look for {quantity} × {names[key]}. If available, " + ", then ".join(steps) + ".",
            }
            return True
        # A counted stack can move here only if a different slot releases some of it.
        for item in requirements[index]["alternatives"]:
            key = item.get("id")
            for other in consumers.pop(key, ()):
                if other not in parent:
                    parent[other] = index, key
                    queue.append(other)
    return unchecked


def _scaled(requirements: list[dict], batch_size: int, crafts: int) -> list[dict]:
    return [{**slot, "quantity": slot["quantity"] // batch_size * crafts} for slot in requirements]


def largest_batch(requirements: list[dict], counts: dict[str, int], batch_size: int,
                  *, upper: int, alongside: list[dict] | None = None) -> int:
    """Vary one recipe while letting all recipes exchange substitutes on every attempt."""
    lower = 0
    while lower < upper:
        candidate = (lower + upper + 1) // 2
        slots = _scaled(requirements, batch_size, candidate) + (alongside or [])
        if compare_stock(slots, counts)["status"] == "covered_by_recorded_counts":
            lower = candidate
        else:
            upper = candidate - 1
    return lower


def _batch_capacity(requirements: list[dict], counts: dict[str, int], batch_size: int) -> dict:
    upper = min(sum(counts.get(item, 0) for item in {option["id"] for option in slot["alternatives"]})
                // slot["quantity"] for slot in _scaled(requirements, batch_size, 1))
    lower = largest_batch(requirements, counts, batch_size, upper=upper)
    next_batch = compare_stock(_scaled(requirements, batch_size, lower + 1), counts)
    return {"crafts_from_counted_stacks": lower, "next_batch_status": next_batch["status"],
            "next_batch_shortages": [{**slot, "slot_index": index} for index, slot in enumerate(next_batch["slots"])
                                     if slot["unfilled"]],
            "check_grades_for": [{"ingredient": slot["label"], "grade": slot["grade"]}
                                 for slot in requirements if slot.get("grade")],
            "coverage": "Uses counted quantities and listed alternatives. Check required grades, unlocks and equipment in game."}
