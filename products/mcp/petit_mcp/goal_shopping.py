"""A shared shopping and gathering list for the player's open goals."""

import asyncio
from collections import Counter, defaultdict
from datetime import UTC, datetime

from . import catalogue, catching, crafting, gathering, giftarium, hunting, ingredient_groups, neighbors
from . import recipes, reference_tables, shopping, spare, wallet
from .ingredients import PlanetRole, bag_counts_at, compare_stock
from .planning import goals_for_planet
from .visits import GiftReports

DESCRIPTION = (
    "What do I still need for everything I'm planning? Make one shopping and gathering list for open goals "
    "with saved cooking, crafting or setup materials. Omit goal_ids for all open goals or pass exact IDs from "
    "list_goals. Omit planet for the only saved planet. One dated bag covers the whole list. Explain "
    "what to buy or get elsewhere, totals by currency, what still needs counting, and goals with no materials. "
    "Pass the player's language. Was fehlt mir noch für meine Ziele? Einkaufsliste für alle meine Vorhaben."
)
GATHER_FIELDS = {"Found as", "Dropped when chopping", "Dropped by", "Picked from", "Grows on", "acquisition"}


def _goal_label(goal: dict) -> dict:
    return {"goal_id": goal["id"], "goal": goal["title"]}


async def _exact_dishes(goals: list[dict], items: dict, language: str) -> dict:
    """Read the public page of each saved dish. The whole recipe table only names its ingredients, without quantities."""
    known = {item.get("slug"): item for key, item in items.items() if key.startswith("recipe.")}
    slugs = sorted({slug for goal in goals for slug in (goal.get("crafts") or {})
                    if not recipes.material_requirements(known.get(slug) or {})})
    langs = language if language == "eng" else f"{language},eng"
    pages = await asyncio.gather(*(catalogue.detail("recipe", slug, langs) for slug in slugs))
    cards = [page.get("data") for page in pages if page["status"] == "ok"]
    return {card["id"]: card for card in cards
            if isinstance(card, dict) and card.get("kind") == "recipe" and isinstance(card.get("id"), str)}


async def _requirements(goals: list[dict], items: dict, held: set[str], language: str) -> tuple[list, list, dict]:
    """Read each saved checklist with its existing rules and retain the goal beside every slot."""
    slugs = {slug for goal in goals for slug in (goal.get("crafts") or {})}
    cards, slots = spare.public_requirements(items, held, language, slugs=slugs) if slugs else ({}, {})
    by_slug = {card["slug"]: key for key, card in cards.items() if card.get("slug")}
    setups = {goal["id"]: gathering.SavedSetup.model_validate(goal["setup"]).requirements
              for goal in goals if goal.get("setup")}
    rows = [row for setup in setups.values() for row in setup]
    names = (await catalogue.match_names([row.name for row in rows], language, inventory_only=True,
                                         selected_ids={row.item_id for row in rows if row.item_id}) if rows else {})
    requirements, checks = [], []
    for goal in goals:
        owner = _goal_label(goal)
        for slug, batches in (goal.get("crafts") or {}).items():
            key = by_slug.get(slug)
            ingredients, basis = slots.get(key, ([], "unknown"))
            recipe = catalogue.localized(cards.get(key, {}).get("name"), language) or slug
            context = {**owner, "recipe": recipe, "recipe_slug": slug}
            if not ingredients:
                checks.append({**context, "reason": "recipe_requirements_unavailable"})
            for slot in ingredients:
                amount = slot["quantity"]
                options = [item for item in slot["alternatives"] if catalogue.PUBLIC_ITEM.fullmatch(item["id"])]
                if amount is None or not options:
                    checks.append({**context, "ingredient": slot["label"], "reason": "ingredient_requirements_unconfirmed"})
                    continue
                requirements.append({**slot, "quantity": amount * batches, "alternatives": options,
                                     "owner": context, "basis": basis})
        if setup := setups.get(goal["id"]):
            if names["status"] != "ok":
                checks.extend({**owner, "ingredient": row.name, "quantity": row.quantity,
                               "reason": "setup_catalogue_unavailable"} for row in setup)
                continue
            resolved, unresolved = gathering.resolve_setup_rows(setup, names)
            for key, item in resolved.items():
                row = setup[item["row_index"]]
                requirements.append({"label": item["name"], "quantity": row.quantity, "alternatives": [item],
                                     "owner": owner, "basis": "setup"})
            checks.extend({**owner, "ingredient": row["name"], "quantity": setup[row["row_index"]].quantity,
                           "reason": row["reason"], "alternatives": row["candidates"]} for row in unresolved)
    return requirements, checks, {key: value for key, value in names.items()
                                  if key not in {"matched", "unresolved", "selected"}}


def _is_provisional(requirement: dict) -> bool:
    return (requirement["basis"] == "ingredient_line" or bool(requirement.get("grade"))
            or bool(requirement.get("options_partial")))


def _gaps(requirements: list[dict], counts: dict[str, int]) -> list[dict]:
    """Allocate counted stock first, then test whether uncounted substitutes could free a counted stack."""
    ordered = sorted(requirements, key=_is_provisional)
    # Each prospective unknown stack can cover its entire demand. It is only a possibility, never recorded stock.
    unchecked = Counter()
    slots = []
    for row in ordered:
        options = row["alternatives"]
        if row.get("grade") and row["basis"] == "ingredient_line":
            # The summary names a grade but does not confirm which of its examples meet it.
            slots.append({**row, "alternatives": []})
            continue
        slots.append(row)
        for item in options:
            if item["id"] not in counts:
                unchecked[item["id"]] += row["quantity"]
    stock = compare_stock(slots, {**counts, **unchecked}, in_order=True, deferred_items=frozenset(unchecked))

    gaps = {}
    for row, slot in zip(ordered, stock["slots"], strict=True):
        unknown = sum(quantity for key, quantity in slot["use"].items() if key in unchecked)
        remaining = slot["unfilled"]
        provisional = _is_provisional(row)
        if not (remaining or unknown or provisional):
            continue
        options = row["alternatives"]
        exact = len(options) == 1 and not (row.get("other_fits") or row.get("options_partial") or row.get("grade"))
        item = options[0] if exact else None
        shown = options
        if len(options) > ingredient_groups.SMALL_GROUP:
            shown = sorted(options, key=lambda option: option["id"] not in slot["use"])[:ingredient_groups.SMALL_GROUP]
        # A provisional card can need checking even when all of its suggested ingredients fit.
        parts = ([("check_recipe", remaining + unknown)] if provisional
                 else [("missing", remaining), ("check_bag", unknown)])
        for status, amount in parts:
            if not amount and status != "check_recipe":
                continue
            key = (item["id"], status) if item and status != "check_recipe" else object()
            line = gaps.setdefault(key, {"name": (item.get("name") if item else None) or row["label"],
                                         "status": status, "quantity": 0, "goals": [],
                                         **({"item_id": item["id"]} if item else {
                                             "options": shown, "other_fits": row.get("other_fits", 0) + len(options) - len(shown)})})
            if row.get("grade"):
                line["grade"] = row["grade"]
            if status == "check_recipe":
                line.update(target=row["quantity"], basis=row["basis"], uncounted_quantity=unknown)
            line["quantity"] += amount
            previous = next((goal for goal in line["goals"] if row["owner"].items() <= goal.items()), None)
            if previous is None:
                line["goals"].append({**row["owner"], "quantity": amount})
            else:
                previous["quantity"] += amount
    return list(gaps.values())


async def _acquisition(keys: set[str], items: dict, language: str) -> tuple[dict, dict]:
    """Match only exact public IDs, using the same acquisition and shelf rules as the individual planners."""
    shop_source, listings = await reference_tables.read_shops(language)
    stores = defaultdict(list)
    for listing in listings:
        if listing.ref in keys:
            offer = {**listing.offer(), "display_currency": listing.display_currency}
            if offer.get("temporary"):
                offer["availability"] = "temporary_offer_unconfirmed"
            if listing.price == 0 and listing.restocks:
                offer["conditional"] = True
            stores[listing.ref].append(offer)
    crafted = recipes.recipes_for_outputs(items.values(), keys, language)
    details, giftarium_ids = {}, set()
    for key in sorted(keys):
        entry = items.get(key, {})
        detail, locations, glenn, giftarium_piece = gathering.acquisition_details(key, entry, language)
        if giftarium_piece:
            giftarium_ids.add(key)
        if "glenn_unit_dough" in detail and not any(
                offer["currency"] == "Dough" and not offer.get("temporary") and not offer.get("conditional")
                for offer in stores[key]):
            stores[key].append({"shop": "Glenn's Goods", "price": detail["glenn_unit_dough"], "currency": "Dough"})
        clues = crafting.acquisition_clues(entry, language)
        clues.pop("locations", None)  # Keep the location IDs alongside their names.
        if not clues and detail.get("clue"):
            clues["acquisition"] = detail["clue"]
        places = [{"id": place_id, "name": catalogue.localized(place.get("name"), language) or place_id}
                  for place_id, place in locations.items()]
        kind = key.partition(".")[0]
        ways = {"crop": "grow", "critter": "catch", "forage": "gather"}
        can_gather = kind == "forage" and (places or GATHER_FIELDS.intersection(clues))
        method = ways.get(kind) if can_gather or (kind in {"crop", "critter"} and entry) else None
        details[key] = {"item_id": key, "name": detail["name"] or key, "places": places,
                        "clues": clues, "crafting_options": crafted[key],
                        **({"method": method} if method else {})}
        if named_shops := [name for name, named in (("Glenn's Goods", glenn), ("Giftarium", giftarium_piece)) if named]:
            details[key]["shop_clues"] = named_shops
        if method == "catch":
            details[key]["catch"] = {"habitat": hunting.place_name(entry, language),
                                     "windows": catching.listed_windows(entry.get("spawn") or []),
                                     **hunting.catch_clues(entry, language)}
    for key, offer in (await giftarium.offers(giftarium_ids, language)).items():
        stores[key].append({"shop": offer["shop"], "price": offer["unit_omni_vouchers"], "currency": "Omni-Voucher",
                            "reference_url": offer["reference_url"], "observed_at": offer["observed_at"]})
    for key, detail in details.items():
        detail["shop_offers"] = stores[key]
    return details, shop_source


async def _totals(lines: list[dict], current: list[dict]) -> list[dict]:
    """Compare only fixed, priced shortages with the matching currency's dated balance."""
    costs, labels = Counter(), {}
    for line in lines:
        if not (offer := line.get("offer")):
            continue
        currency = shopping.currency_key(offer["currency"])
        costs[currency] += line["subtotal"]
        labels[currency] = offer.get("display_currency", offer["currency"])
    currency_counts = [row for row in current if row["item_id"].startswith("currency.")]
    funds = await wallet.balances(currency_counts, "eng") if costs.keys() - {"dough"} and currency_counts else {}
    totals = []
    for currency, total in costs.items():
        matches = [row for row in funds.get("balances", []) if row["name"] and shopping.currency_key(row["name"]) == currency]
        if currency == "dough":
            matches = [row for row in currency_counts if row["item_id"] == wallet.DOUGH]
        ambiguous = any(row["name"] and shopping.currency_key(row["name"]) == currency
                        for row in funds.get("uncounted_currencies", []))
        line = {"currency": labels[currency], "amount": total, "status": "balance_unknown"}
        if len(matches) == 1 and (not ambiguous or currency == "dough"):
            count = matches[0]
            line.update(currency_id=count["item_id"], available=count["quantity"], observed_at=count["observed_at"],
                        status="covers_listed_subtotal" if count["quantity"] >= total else "short_at_reference_prices",
                        short_by=max(0, total - count["quantity"]))
        totals.append(line)
    return totals


async def plan(planet: PlanetRole | None, goals: list[dict], records: list[dict],
               reports: GiftReports | None, goal_ids: list[str] | None, language: str) -> dict:
    """Return one planet's combined plan. The catalogue sees whole tables and the pages of saved dishes, never counts or goals."""
    active = goals_for_planet(goals, planet.uid if planet else None, planet.server if planet else None, [])
    if goal_ids is not None:
        requested = set(goal_ids)
        active = [goal for goal in active if goal["id"] in requested]
    omitted = sorted(set(goal_ids or []) - {goal["id"] for goal in active})
    materials = [goal for goal in active if goal.get("crafts") or goal.get("setup")]
    result = {"role": planet.model_dump() if planet else None,
              "goals_with_materials": [_goal_label(goal) for goal in materials],
              "goals_without_materials": [_goal_label(goal) for goal in active if not goal.get("crafts") and not goal.get("setup")],
              "unavailable_goal_ids": omitted, "buy": [], "get_elsewhere": [], "check": [], "shop_totals": []}
    if not materials:
        return {**result, "status": "no_saved_materials" if active else "no_open_goals",
                "action": "Save a recipe, craft or setup checklist with an open goal to make a shopping list."}

    current, _ = bag_counts_at(records, datetime.now(UTC))
    items, sources = await neighbors.public_gift_corpus(language)
    counts = {}
    for row in current:
        key = row["item_id"]
        name = items.get(key, {}).get("name")
        aliases = {text for lang in (language, "eng") if (text := catalogue.localized(name, lang))}
        if not (reports and row["quantity"] and reports.after_count(key, row.get("name"), row["observed_at"], aliases=aliases)):
            counts[key] = row["quantity"]
    items = {**items, **await _exact_dishes(materials, items, language)}
    requirements, checks, name_source = await _requirements(materials, items, set(counts), language)
    gaps = _gaps(requirements, counts)
    keys = {key for line in gaps for key in ([line["item_id"]] if "item_id" in line else [item["id"] for item in line["options"]])}
    details, shops = await _acquisition(keys, items, language) if keys else ({}, {})
    for line in gaps:
        if key := line.get("item_id"):
            detail = details[key]
            line.update({field: value for field, value in detail.items() if value and (field != "name" or value != key)})
            if line["status"] == "missing":
                offers = [offer for offer in detail["shop_offers"] if not offer.get("conditional")]
                if offer := reference_tables.regular_price(offers):
                    result["buy"].append({**line, "offer": offer, "subtotal": line["quantity"] * offer["price"]})
                elif detail["shop_offers"]:
                    line["shop_status"] = ("choose_offer" if any(not offer.get("temporary") and not offer.get("conditional")
                                                                for offer in detail["shop_offers"]) else "availability_unconfirmed")
                    result["buy"].append(line)
                elif detail.get("shop_clues"):
                    result["buy"].append({**line, "shop_status": "price_unavailable"})
                else:
                    result["get_elsewhere"].append(line)
                continue
        elif "options" in line:
            line["options"] = [{field: value for field, value in details[option["id"]].items() if value}
                               for option in line["options"]]
            if line["status"] == "missing":
                line["action"] = "Choose ingredients from the listed alternatives before pricing this slot."
        result["check"].append(line)

    result["check"].extend(checks)
    result["shop_totals"] = await _totals(result["buy"], current)
    partial = (result["check"] or result["goals_without_materials"] or omitted
               or any(row["status"] != "ok" for row in sources) or (shops and shops["status"] != "ok")
               or any("shop_status" in line for line in result["buy"]))
    return {**result, "status": "partial" if partial else "planned" if gaps else "covered_by_recorded_counts",
            "last_counted_at": max((row["observed_at"] for row in current if row["item_id"] in counts
                                    and not row["item_id"].startswith("currency.")),
                                   key=datetime.fromisoformat, default=None),
            "sources": {"items": [{key: value for key, value in source.items() if key != "trait_fields"} for source in sources],
                        "setup_names": name_source, "shops": shops},
            "coverage": "Counts are dated. Check unknown stacks and provisional cooking ingredients first. "
                        "Shop totals cover only listed prices for counted shortages. Confirm stock and purchase limits in game."}
