"""Review each counted stack against the player's plans and the public catalogue, without spending it."""

import asyncio
from collections import Counter, defaultdict
from collections.abc import Sequence
from dataclasses import dataclass
from datetime import UTC, datetime

from . import catalogue, decorating, gift_finder, ingredient_groups, neighbors, recipe_book, recipes, sample, starting
from .ingredients import PlanetRole, bag_counts_at, compare_stock
from .planning import goals_for_planet
from .visits import GiftReports

DESCRIPTION = (
    "My bag is full. What can I get rid of safely, keep, cook, gift or sell? Review every recorded stack "
    "against open goals, saved recipes, learned dishes, Neighbor favorites and normal prices. Pass the player's "
    "language. Omit planet for the only known planet. Use said_counts for counts just given in chat, even "
    "without a planet. Pass keep_in_bag for additional units to protect. Explain dates, reasons, spare quantities, "
    "possible uses and recounts. Spare means left by this plan. Unknown uses and unrecorded counts stay unknown. "
    "Check unchecked_plans and the sources. Ingredient lines are leads, and a liked trait alone is a clue. "
    "dish_options name the best few entries in dishes, and find_dishes_from_my_bag lists the rest. "
    "Never recommend throwing anything away. Nothing is saved or spent. "
    "Also for the rarest or most valuable thing they have: compare normal_unit_price. Only creatures have a listed rarity, "
    "so call anything else valuable instead of rare. "
    "Before suggesting cooking or selling a catch, explain its dated gallery mark in the player's language. "
    "Unknown is not a missing donation. If the player wants to keep one, offer the optional keep_in_bag example. "
    "For an existing exhibit, suggest comparing the catch's stars or Radiant quality with it in game. "
    "Species rarity does not tell you this catch's quality. Leave the choice to the player. "
    "For more room, more_room lists what each larger house adds to Storage. "
    "Examples: Mein Beutel ist voll, was kann ich verkaufen? ¿Qué me sobra en la mochila?"
)

DISHES_PER_STACK = 3
DISHES_PER_BAG = 45


def _dish_slots(card: dict, groups: ingredient_groups.Groups, pantry: ingredient_groups.Pantry,
                language: str, held: set[str]) -> tuple[list[dict], str]:
    """Prefer exact card slots. A summary ingredient line gives leads to check, including milk and eggs."""
    dish = card.get("dish") or {}
    if isinstance(dish, dict) and isinstance(dish.get("slots"), list) and dish["slots"]:
        slots = []
        for slot in dish["slots"]:
            if not isinstance(slot, dict) or not isinstance(slot.get("options"), list):
                return [], "unknown"
            choices = ingredient_groups.complete_slot(slot, groups, language, ingredient_groups.holding(held))
            slots.append({"label": catalogue.localized(slot.get("label"), language),
                          "quantity": recipes.quantity(slot.get("qty"), 1), "grade": slot.get("grade"), **choices})
        return slots, "card"
    line = ingredient_groups.recipe_fact(card, "Ingredients")
    if not line:
        return [], "unknown"
    slots = []
    shown = ingredient_groups.recipe_fact(card, "Ingredients", language)
    labels_here = shown.split(" + ") if shown else []
    parts = line.split(" + ")
    for index, part in enumerate(parts):
        grade = ingredient_groups.GRADED_LABEL.fullmatch(part)
        labels = (grade[1] if grade else part).split(" / ")
        options = set()
        for label in labels:
            options.update(pantry.members.get(label, ()))
            options.update(pantry.named.get(catalogue.name_key(label), ()))
        label = labels_here[index] if len(labels_here) == len(parts) else part
        slots.append({"label": label, "quantity": 1, "grade": grade[2] if grade else None,
                      "alternatives": [{"id": key} for key in sorted(options)]})
    return slots, "ingredient_line"


def _requirements(card: dict, groups: ingredient_groups.Groups, pantry: ingredient_groups.Pantry,
                  language: str, held: set[str]) -> tuple[list[dict], str]:
    if materials := recipes.material_requirements(card):
        return [{"label": key, "quantity": amount, "alternatives": [{"id": key}]}
                for key, amount in materials.items()], "materials"
    return _dish_slots(card, groups, pantry, language, held)


def commitments(goals: list[dict], states: dict, cards: dict, slots: dict, keep: dict, language: str) -> tuple[list, list]:
    """One shared allocation. A planned batch already covers the first cook of a learned dish."""
    by_slug = {card["slug"]: key for key, card in cards.items() if card.get("slug")}
    requirements, unchecked = [], []
    planned = set()

    def need(key, amount, reason):
        requirements.append({"label": key, "quantity": amount, "alternatives": [{"id": key}], "reason": reason})

    def reserve(key, batches, reason):
        ingredients, basis = slots.get(key, ([], "unknown"))
        if not ingredients or any(not row["alternatives"] or row["quantity"] is None or row.get("options_partial")
                                  for row in ingredients):
            unchecked.append({**reason, "issue": "incomplete_requirements"})
        for row in ingredients:
            quantity = row["quantity"]
            requirements.append({**row, "quantity": quantity * batches if quantity else None,
                                 "reason": {**reason, "basis": basis}})

    for goal in goals:
        reason = {"goal": goal["title"], "goal_id": goal["id"]}
        for slug, batches in (goal.get("crafts") or {}).items():
            key = by_slug.get(slug)
            planned.add(key)
            name = cards.get(key, {}).get("name")
            reserve(key, batches, {**reason, "recipe": catalogue.localized(name, language) or slug,
                                   "batches": batches})
        for row in (goal.get("setup") or {}).get("requirements", []):
            if row.get("item_id"):
                need(row["item_id"], row["quantity"], reason)
            else:
                unchecked.append({**reason, "check_item": row["name"]})
        for key in (goal.get("look") or {}).get("pieces", []):
            need(key, 1, reason)
        if not any(goal.get(field) for field in ("crafts", "setup", "look")):
            unchecked.append({**reason, "issue": "no_item_list"})
    for key, state in states.items():
        if key not in planned and recipe_book.state_of(state) == "discovered":
            name = catalogue.localized(cards.get(key, {}).get("name"), language)
            reserve(key, 1, {"learned_recipe": key, "recipe": name})
    for key, amount in keep.items():
        if amount:
            need(key, amount, {"player_minimum": amount})
    return requirements, unchecked


def _gifts(roster: dict, by_name: dict, items: dict, language: str) -> tuple[dict, list]:
    """Only dated residents qualify. Keep liked traits separate from listed favorites."""
    here, unmatched = gift_finder.on_planet(roster, by_name)
    gifts = defaultdict(list)
    for entry in gift_finder.unique_entries(by_name):
        if entry.get("id") not in here:
            continue
        name = catalogue.localized(entry.get("name"), language) or here[entry["id"]]["roster_name"]
        for key, item in items.items():
            verdict = gift_finder.reaction(entry, key, gift_finder.item_tags(item))
            if verdict["reaction"] != "unknown":
                gifts[key].append({"neighbor": name, **verdict})
    return gifts, unmatched


def _dishes(cards: dict, slots: dict, states: dict, spare: dict, language: str) -> dict:
    """Each option gets the same spare bag. Only a complete allocation can use the listed quantities."""
    options = defaultdict(list)
    for key, (requirements, basis) in slots.items():
        if basis in ("materials", "unknown"):
            continue
        matching = {item["id"] for row in requirements for item in row["alternatives"] if spare.get(item["id"])}
        if not matching:
            continue
        card = cards[key]
        state = recipe_book.state_of(states.get(key, "unrecorded"))
        allocation = compare_stock(requirements, spare)
        used = Counter()
        for slot in allocation["slots"]:
            used.update(slot["use"])
        dish = {"name": catalogue.localized(card.get("name"), language), "recipe_id": key, "unlock": state,
                "basis": basis, "stock": allocation["status"], "uses": dict(used)}
        if any(row.get("grade") for row in requirements):
            dish["check_grade"] = True
        details = card.get("dish")
        station = details.get("cookware") if isinstance(details, dict) else None
        if station or (station := ingredient_groups.recipe_fact(card, "Cooked in", language)):
            dish["cookware"] = catalogue.localized(station, language)
        if price := starting.normal_unit_price(card):
            dish["normal_unit_price"] = price
        if basis == "ingredient_line" or any(row.get("options_partial") for row in requirements):
            dish["check_card"] = True
        if missing := [row["label"] for row in allocation["slots"] if row["unfilled"]]:
            dish["check_ingredients"] = missing
        for item in matching:
            options[item].append(dish)
    for dishes in options.values():
        dishes.sort(key=lambda row: (row["stock"] != "covered_by_recorded_counts", row["unlock"] != "discovered",
                                     row["basis"] != "card", row["name"] or ""))
    return options


def public_requirements(items: dict, held: set[str], language: str, *, slugs: set[str] | None = None) -> tuple[dict, dict]:
    """Resolve recipe slots against whole public tables, including held alternatives."""
    cards = {key: item for key, item in items.items() if key.startswith("recipe.")}
    tables = {name: [row for row in items.values() if row.get("kind") == name] for name in ingredient_groups.FOOD_TABLES}
    groups = ingredient_groups.build_groups(tables, language)
    pantry = ingredient_groups.Pantry([row for rows in tables.values() for row in rows], list(cards.values()), language)
    slots = {key: _requirements(card, groups, pantry, language, held) for key, card in cards.items()
             if slugs is None or card.get("slug") in slugs}
    return cards, slots


async def chat_counts(records: list, said_counts, language: str, now: datetime) -> tuple[list, set, dict]:
    """Overlay only unambiguous counts. An unavailable index cannot validate older stock."""
    uncertain = set()
    said = {}
    if said_counts:
        said = await starting.said_counts(said_counts, language)
        said["saved"] = False
        for row in said.get("unresolved", []):
            if row.get("item_id"):
                uncertain.add(row["item_id"])
            if row["reason"] == "ambiguous":
                uncertain.update(item["id"] for item in row["candidates"])
        if said["status"] != "ok":
            uncertain.update(row["item_id"] for row in records)
        records = starting.said_records(said.get("counts", {}), records, now)
        saved = {row["item_id"] for row in records}
        said.setdefault("unresolved", []).extend({"item_id": key, "reason": "no_amount_known", "ask": "How many do you have?"}
                                                 for key in said.get("named", []) if key not in saved)
    return records, uncertain, said


@dataclass
class Allocation:
    spare: dict
    reasons: dict
    recount: dict
    cards: dict
    slots: dict
    unchecked: list
    gaps: list
    short: set
    future: list


def allocate(planet: PlanetRole | None, records: list, goals: list, states: dict, reports: GiftReports,
             language: str, keep: dict | None, items: dict, uncertain: set, now: datetime) -> Allocation:
    """Set aside all commitments once, before comparing any competing uses of the remainder."""
    current, future = bag_counts_at(records, now)
    selected = goals_for_planet(goals, planet.uid if planet else None, planet.server if planet else None, [])
    held = {row["item_id"] for row in current}
    cards, slots = public_requirements(items, held, language)
    needs, unchecked = commitments(selected, states, cards, slots, keep or {}, language)
    counts, recount = {}, {}
    for row in current:
        key = row["item_id"]
        names = items.get(key, {}).get("name")
        aliases = [name for name in (catalogue.localized(names, language), catalogue.localized(names, "eng")) if name]
        if key in uncertain:
            continue
        if row["quantity"] and (gift := reports.after_count(key, row.get("name"), row["observed_at"], aliases=aliases)):
            recount[key] = gift
        elif not key.startswith("currency."):
            counts[key] = row["quantity"]
    reasons = defaultdict(list)
    reserved = Counter()
    gaps, short = [], set()
    if needs:
        for need, slot in zip(needs, compare_stock(needs, counts)["slots"], strict=True):
            for key, amount in slot["use"].items():
                reserved[key] += amount
                # Two slots of one dish read as one reason.
                same = next((row for row in reasons[key] if need["reason"].items() <= row.items()), None)
                if same:
                    same["quantity"] += amount
                else:
                    reasons[key].append({**need["reason"], "quantity": amount})
            if slot["unfilled"] or slot["needed"] is None:
                if learned := need["reason"].get("learned_recipe"):
                    short.add(learned)
                else:
                    gaps.append({**need["reason"], "ingredient": slot["label"], "unfilled": slot["unfilled"],
                                 "unrecorded_options": len(slot["unrecorded_options"])})
    spare = {key: count - reserved[key] for key, count in counts.items()}
    return Allocation(spare, reasons, recount, cards, slots, unchecked, gaps, short, future)


async def set_aside(planet: PlanetRole, records: list, goals: list, states: dict, reports: GiftReports,
                    language: str) -> dict:
    """What one allocation keeps back, so a sale without live prices agrees with the other bag answers."""
    items, sources = await neighbors.public_gift_corpus(language)
    bag = allocate(planet, records, goals, states, reports, language, None, items, set(), datetime.now(UTC))
    keep = {}
    for key, reasons in bag.reasons.items():
        names = [f"{row['recipe']} (learned dish)" if "learned_recipe" in row else f"goal: {row['goal']}" for row in reasons]
        keep[key] = {"quantity": sum(row["quantity"] for row in reasons), "for": list(dict.fromkeys(names))}
    for key, gift in bag.recount.items():
        keep[key] = {"recount": gift}
    result = {"keep": keep,
              "learned_dishes_known": sum(recipe_book.state_of(state) == "discovered" for state in states.values())}
    if checks := bag.unchecked + bag.gaps:
        result["check_plans"] = checks
    if missing := [source["kind"] for source in sources if source["status"] != "ok"]:
        result["unavailable_tables"] = missing
        result["incomplete"] = "Some public tables did not load, so more may need keeping than listed here."
    return result


async def larger_storage(language: str) -> dict:
    """Clearing out helps once. A larger house is the only listed upgrade that adds room."""
    langs = "eng" if language == "eng" else f"{language},eng"
    table = await catalogue.fetch("/datasets/upgrades", langs=langs)
    rows = decorating.houses(table.get("data"), language) if table["status"] == "ok" else []
    houses = [{key: row[key] for key in ("house", "storage", "home_rating", "cost")} for row in rows if row["storage"]]
    if not houses:
        return {"status": "unavailable", "action": "The house table did not load, so what each house adds to Storage is unknown."}
    return {"status": "ok", "houses": houses, "reference_url": catalogue.SOURCE + "/data/upgrades",
            "coverage": "Order from Housing Services on Loomix Mart. No listed upgrade enlarges the bag itself. Ask which house they live in."}


async def review(planet: PlanetRole | None, records: list, goals: list, states: dict, roster: dict,
                 reports: GiftReports, language: str, said_counts, keep: dict | None, *,
                 donations: Sequence[dict] = ()) -> dict:
    """Join private evidence only after reading public lists with language as the sole input."""
    now = datetime.now(UTC)
    answer = {"role": planet.model_dump() if planet else None, "language": language,
              "coverage": "Spare is what remains after this allocation, not proof of no other uses. "
                          "Check current counts, grades, unlocks and plans before using anything. "
                          "Unrecorded stacks and unlisted uses are unknown. "
                          "No source says if bag space counts items or stacks, so do not promise freed slots. Never discard on this evidence.",
              "policy": "Keep open goals and one batch per learned recipe, counting planned batches once. "
                        "A summary ingredient line suggests one per slot. Check the actual recipe and quantities. "
                        "Gifts and dishes are alternatives, not extra reservations. likely_gift_for is a trait match without a "
                        "listed reaction. Prices are normal Dough, not live bids."}
    records, uncertain, said = await chat_counts(records, said_counts, language, now)
    if said:
        answer["said_counts"] = said
    answer["more_room"] = await larger_storage(language)
    if not records:
        return {**answer, "status": "needs_bag_counts", "stacks": [],
                "action": "Tell me a few item names and counts, or choose a planet with saved counts."}
    if roster.get("observed_at") and datetime.fromisoformat(roster["observed_at"]) > now:
        roster = {"status": "roster_observation_pending", "observed_at": roster["observed_at"]}
    if sample.sample_active.get():
        items, sources = {}, []
        reference, by_name, _ = await neighbors.neighbor_index(language)
    else:
        (items, sources), (reference, by_name, _) = await asyncio.gather(
            neighbors.public_gift_corpus(language), neighbors.neighbor_index(language))
    bag = allocate(planet, records, goals, states, reports, language, keep, items, uncertain, now)
    spare, reasons, recount = bag.spare, bag.reasons, bag.recount
    gifts, unmatched = _gifts(roster, by_name, {row["item_id"]: items.get(row["item_id"], {}) for row in records}, language)
    dishes = _dishes(bag.cards, bag.slots, states, spare, language)
    # A full bag has to fit in one reply, so more stacks share fewer suggestions each.
    per_stack = max(1, min(DISHES_PER_STACK, DISHES_PER_BAG // max(1, sum(bool(spare.get(key)) for key in dishes))))
    shown = {}
    dates = Counter((row["observed_at"], row.get("source")) for row in records)
    usual = dates.most_common(1)[0][0]
    stacks = []
    gallery = {row["creature_id"]: row for row in donations}
    for row in records:
        key = row["item_id"]
        item = items.get(key, {})
        stack = {"item_id": key, "name": catalogue.localized(item.get("name"), language) or row.get("name"),
                 "quantity": row["quantity"], "spare": spare.get(key)}
        if (row["observed_at"], row.get("source")) != usual:
            stack.update(observed_at=row["observed_at"], source=row.get("source"))
        if price := starting.normal_unit_price(item):
            stack["normal_unit_price"] = price
        if key.startswith("critter."):
            stack["rarity"] = ingredient_groups.creature_rarity(item)
            if mark := gallery.get(key):
                advice = {"status": mark["mark"], "observed_at": mark["observed_at"], "source": mark["source"]}
            else:
                advice = {"status": "unknown"}
            if advice["status"] == "donated":
                advice["compare_exhibit_in_game"] = ["stars", "radiant"]
            elif spare.get(key) and not (keep or {}).get(key):
                advice["optional_reserve"] = {"keep_in_bag": {**(keep or {}), key: 1}}
            stack["gallery"] = advice
        if reasons[key]:
            stack["keep_for"] = reasons[key]
        if key in uncertain:
            stack["check_count"] = "Clarify the counts given in chat before using this stack."
        if key in recount:
            stack["recount_before_use"] = recount[key]
        if key in gifts:
            stack["neighbor_preferences"] = gifts[key]
            if spare.get(key):
                wanted = {"gift_options": [], "likely_gift_for": []}
                for gift in gifts[key]:
                    if gift["reaction"] in ("loved", "liked"):
                        listed = any(reason["basis"] in ("listed_loved", "listed_liked") for reason in gift["why"])
                        wanted["gift_options" if listed else "likely_gift_for"].append(gift["neighbor"])
                stack.update({field: names for field, names in wanted.items() if names})
        if spare.get(key):
            options = list(dishes[key])
            linked = {entry.get("id") for entry in item.get("cooksInto") or [] if isinstance(entry, dict)}
            for recipe in sorted(linked.intersection(bag.cards) - {dish["recipe_id"] for dish in options}):
                options.append({"recipe_id": recipe, "name": catalogue.localized(bag.cards[recipe].get("name"), language),
                                "basis": "catalogue_link", "stock": "unknown", "check_card": True})
            if options:
                best = options[:per_stack]
                stack["dish_options"] = [dish["recipe_id"] for dish in best]
                for dish in best:
                    shown.setdefault(dish["recipe_id"], dish)
                if len(options) > len(best):
                    stack["more_dishes"] = len(options) - len(best)
            if price:
                stack["dough_for_spare"] = spare[key] * price
        stacks.append(stack)
    partial = bool(bag.unchecked or any(source["status"] != "ok" for source in sources))
    return {**answer, "status": "ok", "counted_at": usual[0], "count_source": usual[1], "stacks": stacks,
            "dishes": list(shown.values()), "learned_dishes_missing_ingredients": len(bag.short), "future_counts": bag.future, "unchecked_plans": bag.unchecked,
            "allocation_scope": "known requirements only" if partial else "listed requirements",
            "unfilled_needs": bag.gaps, "future_recipe_marks": recipe_book.future_recipe_marks(states),
            "roster": {"status": roster.get("status"), "observed_at": roster.get("observed_at"),
                       "unmatched_neighbors": unmatched}, "gift_reference": reference, "catalogue": sources}
