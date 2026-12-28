"""Compare spare stock, catch windows, gathering clues and one-dish alternatives on this host."""

import asyncio
from collections import Counter
from datetime import UTC, datetime

from . import catalogue, catching, cooking_progress, cooking_value, farming, galaxy, harvest, ingredient_groups, neighbors, recipe_book, redeem_codes, spare, starting
from .ingredients import PlanetRole, compare_stock
from .visits import GiftReports

DESCRIPTION = (
    "How do I earn the most Dough tonight? What sells best right now? Compare the spare bag, catches, "
    "gathering and cooking. Pass minutes, known game conditions, language and said_counts by name for this "
    "answer only. Season defaults to the current calendar. Use year for all seasons. Keep collection needs. "
    "Use galaxy for a one-question choice or region for an islet. Explain galaxy_basis. "
    "Use planet_hour=now to use the selected planet's server clock, or game_server when no planet is selected. "
    "The result states the server hour and the next hour boundary; if unknown, ask which server before assuming an hour. "
    "Use keep_in_bag for extra holds by ID, including gifts. "
    "codes lists redeem codes that pay Dough, the quickest start with none. "
    "Give dated prices per item, not an hourly rate or evening total. Use missing_dough to estimate a date from saved balance changes. "
    "Use cooking_sale for a successful cook estimate. "
    "For furniture worth crafting to sell, use find_crafts_from_my_bag with for_dough. "
    "Only cook_instead beats the raw sale across the estimate; cooking_comparisons may be uncertain or pay less."
)
SHORTLIST = 3


def collection_needs(marks: list[dict]) -> list[str]:
    kinds = {mark["kind"] for mark in marks}
    if "donated" in kinds:
        return []
    needs = []
    if "wanted" in kinds and "discovered" not in kinds:
        needs.append("Omnidex")
    if "not_donated" in kinds:
        needs.append("Omni-Gallery")
    return needs


def outings(items: dict, asked: dict, language: str, collection: list | None, donations: list | None, home: galaxy.Home = galaxy.Home()) -> tuple[dict, dict]:
    """Keep the first needed specimen even when it is off-season or outside this shortlist."""
    creatures = [item for item in items.values() if item["kind"] == "critter"]
    marks, unmatched = catching.player_marks(creatures, language, collection or [], donations or [])
    holds = {key: needs for key, evidence in marks.items() if (needs := collection_needs(evidence))}
    result = catching.from_table(creatures, {}, asked, language, limit=len(creatures), best_paid_first=True, home=home,
                                 collection=collection, donations=donations)
    catches = []
    for row in result["creatures"]:
        if not row.get("sell_price") or not row["kind"]:
            continue
        key = row["id"]
        rules = items[key].get("spawn") or []
        windows = catching.listed_windows([rule for rule in rules if isinstance(rule, dict) and
                                           catching.rule_fit(rule, asked["region"], asked["season"],
                                                             asked["planet_hour"], asked["weather"])])
        entry = {"item_id": key, "name": row["name"] or key, "action": "catch", "kind": row["kind"],
                 "habitat": row["habitat"], "one_star_dough": row["sell_price"], "windows": windows,
                 "fit": row.get("fit", "check_conditions"), "collection": row.get("you", {}).get("status", "unknown")}
        if row.get("unconfirmed_conditions"):
            entry["unconfirmed_conditions"] = row["unconfirmed_conditions"]
        if row["clues"].get("islets"):
            entry["islets"] = row["clues"]["islets"]
        if key in holds:
            entry.update(keep_first_for=holds[key], evidence=marks[key])
        catches.append(entry)

    gathering, away = [], []
    trees = {catalogue.name_key(catalogue.localized(item.get("name"), "eng")): item
             for item in items.values() if item["kind"] == "forage"}
    region = asked["region"]
    for key, item in items.items():
        if item["kind"] != "forage" or not (price := starting.normal_unit_price(item)):
            continue
        fact = ingredient_groups.recipe_fact
        # The forage list also includes crops, planted flowers, wardrobe rewards and shop items.
        if any(fact(item, field) for field in ("Crop", "Grown from", "Growth")):
            continue
        clue = next((fact(item, field, language) for field in
                     ("Grows on", "Found in", "Picked from", "Dropped by", "Dropped when chopping")
                     if fact(item, field)), None)
        if not clue:
            continue
        seasons = catching._season_names(item.get("seasons"))
        if seasons and asked["season"] and asked["season"] not in seasons:
            continue
        name = catalogue.localized(item.get("name"), language) or key
        places = galaxy.locations(item)
        if not places:
            sources = fact(item, "Grows on") or fact(item, "Dropped when chopping") or fact(item, "Picked from")
            if sources:
                places = galaxy.tree_locations(trees, galaxy.tree_names(sources))
        if region and places and "planetoid." + region not in places:
            if home.other and places == {"planetoid." + galaxy.REGIONS[home.other]}:
                away.append(name)
            continue
        gathering.append({"item_id": key, "action": "gather", "name": name,
                          "normal_dough": price, "where": clue, "seasons": seasons, "fit": "check_access"})
    gathering.sort(key=lambda row: (-row["normal_dough"], row["item_id"]))
    result = {**{key: result[key] for key in ("other_galaxy", "islets_only") if key in result},
              "catch": catches[:SHORTLIST], "gather": gathering[:SHORTLIST],
              "keep_first": [row for row in catches[SHORTLIST:] if "keep_first_for" in row][:SHORTLIST]}
    if away:
        result["other_galaxy_gathering"] = home.elsewhere(away)
    if unmatched:
        result["unmatched_creature_notes"] = unmatched
    return result, holds


def sale_route(quote: dict) -> tuple[dict, dict]:
    """Use one feasible trip, or fresh home bids when the board needs a refresh."""
    sale = quote.get("home_estimate") or quote.get("sale", {})
    if sale.get("status") != "compared":
        return {"status": quote["status"]}, {}
    home = sale["home"]
    trips = sale["complete_trips"] or sale["partial_trips"]
    best = max([home, *trips], key=lambda route: (-route["unpriced_stacks"], route["known_proceeds"]))
    prices = {line["crop"]: line for line in best["lines"] if line["unit_bid"] is not None}
    evidence = {key: sale[key] for key in ("source", "home_observed_at", "board_observed_at", "period_ends_unix")}
    return {**evidence, "visit_code": best["visit_code"], "unpriced_stacks": best["unpriced_stacks"],
            "status": "home_only" if "home_estimate" in quote else "compared"}, prices


def cooking(bag: spare.Allocation, stock: dict, items: dict, table: dict, states: dict,
            reports: list, language: str, named: set[str] = frozenset()) -> tuple[list, list]:
    """Compare one feasible allocation per dish with selling those same units on the chosen route.

    Dishes that use an item the player named come first."""
    menu = {ref["ref"]: row for row in farming.rows(table, "dishes") for ref in row.get("dish") or []
            if isinstance(ref, dict) and isinstance(ref.get("ref"), str)}
    view = cooking_progress.report_view(reports, None)
    level = cooking_progress.value(view["facts"], "chef_level")
    reference = cooking_value.SaleReference(table)
    choices = []
    for key, (slots, basis) in bag.slots.items():
        if not slots or basis not in ("card", "ingredient_line"):
            continue
        state = recipe_book.state_of(states.get(key, "unrecorded"))
        if state in ("locked", "pending", "conflicting"):
            continue
        dish = menu.get(key, {})
        terms = reference.terms(key, dish, view["dishes"].get(key, {}))
        # A Feast is an occasional outcome, never an alternative to plan on cooking.
        if "fixed_dough" in terms or catalogue.localized(dish.get("category"), "eng") == "Miracle Feast":
            continue
        required = dish.get("chef")
        station = catalogue.localized(dish.get("cookware"), "eng")
        if level and type(required) is int and required > level:
            continue
        if cooking_progress.cookware_check(station, view["cookware"].get(catalogue.name_key(station))):
            continue
        allocation = compare_stock(slots, bag.spare)
        if allocation["status"] != "covered_by_recorded_counts":
            continue
        used = Counter()
        for slot in allocation["slots"]:
            used.update(slot["use"])
        ingredients = []
        for item, amount in used.items():
            reference_item = items.get(item, {})
            normal = starting.normal_unit_price(reference_item)
            raw_sale = stock.get(item) or {"item_id": item, "unit_dough": normal,
                                           "name": catalogue.localized(reference_item.get("name"), language) or item}
            ingredients.append({**raw_sale, "quantity": amount, "normal_unit_dough": normal})
        normal = _ingredient_total(ingredients, "normal_unit_dough")
        raw = _ingredient_total(ingredients, "unit_dough")
        sale = cooking_value.comparison(terms, normal, raw)
        check = basis == "ingredient_line" or any(slot.get("grade") or slot.get("options_partial") for slot in slots)
        choices.append({"recipe_id": key, "name": catalogue.localized(bag.cards[key].get("name"), language) or key,
                        "ingredients": ingredients, "raw_dough": raw, "cooking_sale": sale,
                        "listed_min_sell_price": ingredient_groups.listed_price(dish.get("priceLow")),
                        "listed_max_sell_price": ingredient_groups.listed_price(dish.get("priceHigh")),
                        "check_card": check, "unlock": state, "chef_level": required,
                        "cookware": catalogue.localized(dish.get("cookware"), language)})

    def rank(row):
        difference = row["cooking_sale"].get("difference_dough")
        low, high = difference if difference else (float("-inf"), float("-inf"))
        about = named.isdisjoint(ingredient["item_id"] for ingredient in row["ingredients"])
        return bool(named) and about, low <= 0, row["unlock"] != "discovered", row["check_card"], -high, -low, row["recipe_id"]

    choices.sort(key=rank)
    better = [row for row in choices if row["cooking_sale"].get("difference_dough", [0])[0] > 0]
    comparisons = [row for row in choices if row["cooking_sale"].get("difference_dough", [0])[0] <= 0]
    return better[:SHORTLIST], comparisons[:SHORTLIST - min(len(better), SHORTLIST)]


def _ingredient_total(ingredients: list[dict], price_field: str) -> float | None:
    if any(row[price_field] is None for row in ingredients):
        return None
    return sum(row[price_field] * row["quantity"] for row in ingredients)


async def plan(planet: PlanetRole | None, records: list, goals: list, states: dict, gifts: GiftReports,
               collection: list | None, donations: list | None, reports: list, *, language: str,
               said_counts, keep: dict | None, shop: dict, board: dict, minutes: int | None,
               season: str | None, planet_hour: int | None, weather: str | None, region: str | None,
               home: galaxy.Home = galaxy.Home()) -> dict:
    """Read only fixed public tables. Counts, reservations, marks and the comparison stay local."""
    now = datetime.now(UTC)
    records, uncertain, said = await spare.chat_counts(records, said_counts, language, now)
    season, basis = await catching.resolve_season(season)
    home = galaxy.for_region(region, home)
    region = region or home.region
    asked = {"season": season, "planet_hour": planet_hour, "weather": weather, "region": region}
    checks = {"season": "Which catches and forage are in season?", "planet_hour": "Which windows are open now?",
              "weather": "Rain, snow or dry can change what appears.", "region": "Unlocked regions and islets limit where you can go."}
    answer = {"source": "Miracle Parade", "currency": "Dough", "minutes": minutes, "conditions": asked,
              "season_basis": basis,
              "check": [hint for key, hint in checks.items() if asked[key] is None and (key != "season" or basis != "whole year")],
              "coverage": "Prices per item. No catch or gathering rates or session total. Confirm unlocked places, grades and bids. "
                          "Keep the first needed catch and check unmarked ones. Each dish replaces selling its ingredients.",
              "sell": [], "cook_instead": []}
    if region != "starsea":
        answer["galaxy_basis"] = home.note()
    if planet:
        answer["role"] = planet.model_dump()
    named = set(said.get("named", []))
    if said:
        answer["said_counts"] = {"saved": False, "status": said["status"], "unresolved": said.get("unresolved", [])}
    langs = language if language == "eng" else f"{language},eng"
    if records:
        (items, sources), menu = await asyncio.gather(neighbors.public_gift_corpus(language),
                                                       catalogue.fetch("/datasets/cooking", langs=langs))
        sources.append({"kind": "cooking", "status": menu["status"]})
    else:
        items, sources = await neighbors.public_gift_corpus(language, kinds=("critter", "forage"))
    answer["unavailable"] = [s["kind"] for s in sources if s["status"] != "ok"]
    if answer["unavailable"]:
        answer = {"incomplete": "Some Miracle Parade tables did not load, so prices or whole choices are missing here. "
                                "Missing is not zero. Ask again in a moment before deciding.", **answer}
    answer["codes"] = await redeem_codes.for_dough()
    outside, holds = outings(items, asked, language, collection, donations, home)
    answer.update(outside)
    if not records:
        answer["bag"] = ("Tell me your counted stacks and any gifts to keep. With an empty bag, the codes come first. The best-paid catches "
                         "may be rare. Any catch sells, and the first of each kind is worth giving to Mors before that.")
        return answer

    reserve = Counter(keep or {})
    reserve.update({row["item_id"]: 1 for row in records if row["item_id"] in holds})
    bag = spare.allocate(planet, records, goals, states, gifts, language, reserve, items, uncertain, now)
    answer["check_plans"] = bag.unchecked + bag.gaps
    answer["future_counts"] = bag.future
    answer["recount"] = bag.recount
    answer["held"] = [{"item_id": key, "name": catalogue.localized(items.get(key, {}).get("name"), language) or key,
                       "observed_at": row["observed_at"], "for": bag.reasons[key],
                       **({"collection": holds[key]} if key in holds else {})}
                      for row in records if (key := row["item_id"]) in bag.reasons and bag.reasons[key]]
    stock = {}
    if any(bag.spare.values()):
        eligible = [row for row in records if bag.spare.get(row["item_id"])]
        reserved = {key: sum(r["quantity"] for r in reasons) for key, reasons in bag.reasons.items()}
        quote = await harvest.recorded_sale(eligible, shop, board, reserved, language, 1)
        answer["market"], bids = sale_route(quote)
        for row in eligible:
            key = row["item_id"]
            item = items.get(key, {})
            bid = bids.get(key.split(".", 1)[1]) if key.startswith(("crop.", "forage.")) else None
            price = bid["unit_bid"] if bid else starting.normal_unit_price(item)
            if price is None:
                answer.setdefault("unpriced", []).append(key)
                continue
            stock[key] = {"item_id": key, "name": catalogue.localized(item.get("name"), language) or row.get("name") or key,
                          "quantity": bag.spare[key], "unit_dough": price, "price": bid["sell_at"] if bid else "normal",
                          "observed_at": row["observed_at"], "source": row.get("source")}
    answer["sell"] = sorted((row for row in stock.values() if row["unit_dough"] > 0),
                            key=lambda row: (row["item_id"] not in named, -row["unit_dough"], row["item_id"]))[:max(SHORTLIST, len(named))]
    if any(row["price"] == "normal" for row in stock.values()):
        answer["normal_price_note"] = starting.NORMAL_PRICE_CAVEAT
    if any(row["item_id"].startswith("critter.") for row in stock.values()):
        answer["catch_price_note"] = "One-star prices. Check the actual stars and any unmarked discoveries or donations."
    better, comparisons = cooking(bag, stock, items, menu.get("data"), states, reports, language, named)
    answer["cook_instead"] = better
    if comparisons:
        answer["cooking_comparisons"] = comparisons
    if better or comparisons:
        answer["cooking_note"] = "Dough per successful dish, estimated from normal ingredient prices and proficiency. Raw uses the quoted bid where available. Miracle Feasts are occasional and excluded."
    return answer
