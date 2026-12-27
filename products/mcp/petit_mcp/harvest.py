"""Compare keeping a harvest at home with adding one visit to a listed buyer."""

from collections import Counter, defaultdict
from datetime import datetime
from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from .market import SaleTravel, comparison_deadline, crop_quotes, observation_pending, period
from .ingredients import bag_counts_at
from . import catalogue, crop_prices, recipes, visits


class HarvestStack(BaseModel):
    """A player-supplied quantity of one crop to sell."""

    model_config = ConfigDict(extra="forbid")
    crop: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
    quantity: Annotated[int, Field(gt=0)]


BuyerCodes = list[Annotated[str, StringConstraints(strip_whitespace=True, min_length=1)]]
DoughTarget = Annotated[int, Field(gt=0, strict=True)]
Harvest = Annotated[list[HarvestStack], Field(min_length=1, max_length=100)]


class ConflictingHarvest(ValueError):
    """The requested sale inputs cannot describe one visit."""


def visit_crafts(active: list[dict], selected: list[dict], always: recipes.CraftingList | None,
                 by_goal: dict[str, recipes.CraftingList] | None,
                 reserve_goal_ids: list[str] | None = None) -> tuple[dict | None, list[dict]]:
    """Pack each linked goal once if scheduled or explicitly protected for later."""
    reserved = set(reserve_goal_ids or ())
    if reserved.difference(by_goal or {}):
        raise ConflictingHarvest("Choose goals linked to recipes in crafts_by_goal before setting ingredients aside.")
    if not by_goal:
        return always, []
    titles = {goal["id"]: goal["title"] for goal in active}
    if by_goal.keys() - titles.keys():
        raise ConflictingHarvest("A linked goal is missing, finished or put away. Check the open goals and choose which dishes to keep.")
    planned = {move["goal_id"] for move in selected}
    crafts = dict(always or {})
    choices = []
    for goal_id, batches in by_goal.items():
        included = goal_id in planned or goal_id in reserved
        choices.append({"goal_id": goal_id, "title": titles[goal_id], "crafts": batches, "included": included,
                        "in_visit": goal_id in planned, "reserve_for_later": goal_id in reserved})
        if included:
            for slug, count in batches.items():
                crafts[slug] = crafts.get(slug, 0) + count
    if len(crafts) > recipes.MAX_RECIPES:
        raise ConflictingHarvest(f"Choose up to {recipes.MAX_RECIPES} different recipes across the visit before pricing your bag.")
    return crafts or None, choices


def include_visit_crafts(bag: dict, goals: list[dict], extras: recipes.CraftingList | None) -> None:
    """Translate a smaller combined batch into choices that change just one visit reservation."""
    if goals:
        bag["goal_crafts"] = goals
    plan = bag.get("crafting_plan") or {}
    options = plan.get("stock_comparison", {}).get("smaller_batches")
    if not options:
        return
    dishes = {dish["slug"]: dish for dish in plan["recipes"]}
    sources = [(None, "extra crafts", extras or {})]
    for goal in goals:
        if goal["included"]:
            sources.append((goal["goal_id"], goal["title"], goal["crafts"]))
    changes = []
    for option in options:
        slug = option["slug"]
        dish = dishes[slug]
        reduction = dish["crafts"] - option["crafts"]
        for goal_id, title, batches in sources:
            current = batches.get(slug, 0)
            if current <= reduction:
                # Dropping a dish from a goal or splitting the cut needs a separate choice.
                continue
            amount = current - reduction
            changes.append({"goal_id": goal_id, "slug": slug, "previous": current, "crafts": amount,
                            "action": f"{title} · {dish.get('name') or slug} from {current} to {amount}"})
    if changes:
        bag["batch_changes"] = changes


def harvest_suggestion(comparison: dict, *, recorded_surplus: bool = False) -> dict:
    """Turn a one-visit calculation into the first actionable step of a play plan."""
    status = comparison["status"]
    source = comparison.get("source", "Starmigo Greenmarket")
    if status != "compared":
        actions = {"needs_fresh_prices": "Refresh the shop and crop board before selling.",
                   "choose_crop_id": "Choose the crop variety you harvested."}
        return {"action": comparison.get("action") or actions.get(status, "Check the market reading before selling."),
                "source": source, "reason": "A complete sale comparison needs this information.", "market_status": status}
    evidence = {"source": source, "observed_at": comparison["board_observed_at"] or comparison["home_observed_at"],
                "expires_unix": comparison["period_ends_unix"], "market_status": status}
    harvest = "the priced surplus" if recorded_surplus else "your harvest"
    if comparison["complete_trips"]:
        trip = comparison["complete_trips"][0]
        reason = f"Selling the indicated stacks at home or on one visit would bring {trip['total_proceeds']} Dough."
        if trip["gain_over_home"] is not None:
            reason += f" That is {trip['gain_over_home']} Dough more than selling everything at home."
        return {**evidence, "action": f"Check the listed buyer before selling {harvest}.", "reason": reason,
                "visit_code": trip["visit_code"]}
    home = comparison["home"]
    home_evidence = {**evidence, "observed_at": comparison["home_observed_at"],
                     "expires_unix": comparison.get("home_period_ends_unix", comparison["period_ends_unix"])}
    total = home["total_proceeds"]
    if total is not None:
        why = ""
        if not comparison.get("buyer_comparison_status"):
            why = " You chose to stay home." if comparison.get("home_only") else " No eligible buyer improves that total."
        return {**home_evidence, "action": f"Check the home bid for {harvest}.",
                "reason": f"Home would pay {total} Dough.{why}"}
    partial = comparison["partial_trips"][0] if comparison["partial_trips"] else home
    missing = [line["crop"] for line in partial["lines"] if line["proceeds"] is None]
    if len(missing) == len(partial["lines"]):
        return {**evidence, "action": "Check the missing crop bids before choosing a buyer.",
                "reason": "None of the supplied stacks has a confirmed sale price.", "unpriced_crops": missing}
    code = partial["visit_code"]
    action = f"Check buyer {code} for the priced part of your harvest." if code else "Check the priced stacks at home."
    where = "at home or on this visit" if code else "at home"
    subtotal = partial["known_proceeds"]
    return {**(evidence if code else home_evidence), **({"visit_code": code} if code else {}), "action": action,
            "reason": f"The priced stacks would earn {subtotal} Dough {where}. Still unpriced: {', '.join(missing)}.",
            "known_proceeds": subtotal, "unpriced_crops": missing}


def check_sale_target(target: int | None, *, selling: bool, buying_seeds: bool) -> None:
    """Keep the visit's sale and its funding purpose unambiguous."""
    if target is None:
        return
    if buying_seeds:
        raise ConflictingHarvest("A seed order already calculates its own shortfall. Choose one sale target for this visit.")
    if not selling:
        raise ConflictingHarvest("Supply a harvest or select recorded bag surplus to raise Dough.")


def target_move(target: dict, reason: str, *, for_seeds: bool = False) -> tuple[str, str]:
    """Describe only the units needed for the target, even if a different route maximizes the full sale."""
    if not target["lines"]:
        return "Check the crop bids before selling.", reason + " No confirmed bid raises Dough from these stacks."
    if target["short_by_dough"]:
        return (f"Allow for a {target['short_by_dough']} Dough gap even after selling.",
                reason + f" The most the confirmed bids could bring in on one trip is {target['proceeds_dough']} Dough.")
    lines = target["lines"]
    if len(lines) == 1:
        line = lines[0]
        where = f"at buyer {line['visit_code']}" if line["visit_code"] else "at home"
        action = f"Check the bid for {line['quantity']} × {line['crop']} {where}."
    else:
        purpose = "before buying seeds" if for_seeds else "before selling"
        action = f"Check the bids for {target['units']} units {purpose}."
        reason += " Check " + ", ".join(f"{r['quantity']} × {r['crop']} at {r['visit_code'] or 'home'}" for r in lines) + "."
    if not for_seeds:
        return action, reason + f" No smaller sale meets it at the confirmed bids. This one could raise {target['proceeds_dough']} Dough."
    return action, reason + f" That sale could bring in {target['proceeds_dough']} Dough and cover the {target['target_dough']} Dough gap."


def prioritize_target(suggestions: list[dict], sale: dict | None) -> None:
    """Replace the full sale with the requested amount. Both routes use the same crop stacks."""
    if not sale or not (target := sale.get("target_sale")):
        return
    for index, row in enumerate(suggestions):
        if row.get("market_status") != "compared":
            continue
        sale["whole_harvest_alternative"] = {k: v for k, v in row.items() if k != "action"}
        reason = f"Your target is {target['target_dough']} Dough."
        if "unpriced_item_ids" in row:
            reason += " Only priced surplus from your dated bag counts is included."
        action, reason = target_move(target, reason)
        if sale.get("buyer_comparison_status"):
            reason += " " + sale["coverage"]
        suggestions.pop(index)
        row.update(action=action, reason=reason, visit_code=target["visit_code"])
        suggestions.insert(0, row)
        return


def include_harvest(suggestions: list[dict], comparison: dict) -> list[dict]:
    """Lead with an identified buyer. Keep a price-check step behind the player's own goals."""
    move = harvest_suggestion(comparison)
    if comparison.get("complete_trips"):
        return [move, *suggestions]
    return [*suggestions, move]


def recipe_check(crafting: dict) -> tuple[str, str]:
    """Choose one concrete bag or catalogue check from the shared crafting allocation."""
    if slug := crafting.get("failed_recipe"):
        return (f"Check the recipe for {slug} before selling.",
                "The catalogue could not supply this recipe. Its ingredients have not been set aside.")
    if checks := crafting["stock_comparison"].get("recount_before_cooking"):
        return checks[0]["action"], "A reported gift may have used ingredients reserved for these recipes."
    for recipe in crafting["recipes"]:
        title = recipe.get("name") or recipe["slug"]
        if not recipe["requirements"]:
            return f"Open the {title} recipe in game.", "The catalogue supplied no ingredients for this recipe."
        for requirement in recipe["requirements"]:
            stock = requirement["stock"]
            label = requirement.get("label") or "ingredient"
            choices = requirement["alternatives"]
            missing = stock["unfilled"]
            if missing is None or not choices:
                return (f"Check the {label} requirement for {title} in game.",
                        "The catalogue is missing the required quantity or the list of eligible items.")
            if not missing:
                continue
            if swap := stock.get("swap_to_check"):
                return (swap["instruction"],
                        f"That could free {swap['quantity']} × {label} for {title}. Check grades before selling.")
            unchecked = set(stock["unrecorded_options"])
            examples = [item["name"] for item in choices if item.get("name") and
                        (not unchecked or item["id"] in unchecked)]
            reason = f"The recorded bag leaves {missing} unfilled for this slot after reservations."
            if examples and examples != [label]:
                reason += " Check " + " or ".join(examples[:3]) + "."
            return f"Check your bag for {missing} × {label} for {title} before selling.", reason
    return "Check the recipes before selling.", "The recorded bag does not cover the full crafting list."


def include_recorded_harvest(suggestions: list[dict], result: dict) -> list[dict]:
    """Keep bag provenance and unpriced surplus visible when a sale becomes a first move."""
    future = ", ".join(row["item_id"] for row in result.get("future_counts", []))
    future_note = f" These counts are dated after this plan: {future}. Check their observation times." if future else ""
    if result["status"] == "check_recipe_before_sale":
        action, reason = recipe_check(result["crafting_plan"])
        return [*suggestions, {"action": action, "reason": reason + future_note,
                               "source": result["source"], "bag_sale_status": result["status"]}]
    if sale := result.get("sale"):
        estimate = result.get("home_estimate", sale)
        move = harvest_suggestion(estimate, recorded_surplus=True)
        move["source"] = result["source"]
        move["reason"] += " This estimate covers only the priced surplus from your dated bag counts."
        move["reason"] += future_note
        if estimate.get("buyer_comparison_status"):
            move["reason"] += " " + estimate["coverage"]
        move["unpriced_item_ids"] = result["unmatched_crop_ids"] + [
            row["item_id"] for row in result["stacks"] if row["available_to_sell"] and row["status"] != "priced"]
        return [move, *suggestions] if sale.get("complete_trips") else [*suggestions, move]
    actions = {
        "needs_fresh_prices": "Refresh the shop and board before pricing your recorded harvest.",
        "no_positive_crop_or_forage_counts": "Record the crop quantities in your bag.",
        "all_reserved": "Keep your recorded harvest for later.",
        "no_priced_surplus": "Check the grades and missing bids for your surplus.",
    }
    reason = ("Your keep quantities cover every recorded crop and forage stack." if result["status"] == "all_reserved"
              else "Your recorded bag has no confirmed sale estimate.")
    action = actions.get(result["status"], "Check the crop grade catalogue before selling.")
    if future and result["status"] == "no_positive_crop_or_forage_counts":
        action = "Check your crop counts and their observation times before choosing a sale."
    return [*suggestions, {"action": action, "source": result["source"], "reason": reason + future_note,
                          "bag_sale_status": result["status"]}]


def sale_option(stacks: list[dict], visit_code: str | None, bids: dict) -> dict:
    lines = []
    subtotal = 0
    unpriced = 0
    for stack in stacks:
        index = stack["crop"]
        home = stack["home_unit_bid"]
        prices = bids.get(index, set())
        # Contradictory rows for the same destination cannot establish its actual price.
        away = next(iter(prices)) if len(prices) == 1 else None
        location, price = "home", home
        if away is not None and (home is None or away > home):
            location, price = "visit", away
        proceeds = None if price is None else price * stack["quantity"]
        if proceeds is None:
            unpriced += 1
        else:
            subtotal += proceeds
        lines.append({**stack, "sell_at": location if price is not None else None, "unit_bid": price,
                      "proceeds": proceeds, "conflicting_visit_bids": len(prices) > 1})
    return {"visit_code": visit_code, "lines": lines, "known_proceeds": subtotal,
            "total_proceeds": subtotal if not unpriced else None, "unpriced_stacks": unpriced}


def target_sale(home: dict, trips: list[dict], target: int) -> dict:
    """Choose the fewest confirmed units across home and each single-buyer route."""
    def price(route: dict) -> dict:
        # The highest n bids give an upper bound on the proceeds of any n units on this route.
        proceeds = units = 0
        lines = []
        unsold = []
        for line in sorted(route["lines"], key=lambda row: row["unit_bid"] or 0, reverse=True):
            bid = line["unit_bid"]
            if not bid:
                break
            gap = max(0, target - proceeds)
            quantity = min(line["quantity"], (gap + bid - 1) // bid)
            if quantity < line["quantity"]:
                unsold.append({"crop": line["display_name"], "item_id": line["item_id"], "quantity": line["quantity"] - quantity})
            if not quantity:
                continue
            proceeds += bid * quantity
            units += quantity
            lines.append({"crop": line["display_name"], "item_id": line["item_id"], "quantity": quantity,
                          "visit_code": route["visit_code"] if line["sell_at"] == "visit" else None,
                          "unit_bid": bid, "proceeds_dough": bid * quantity})
        code = route["visit_code"] if any(line["visit_code"] for line in lines) else None
        return {"target_dough": target, "visit_code": code, "lines": lines, "units": units,
                "unsold_priced_stacks": unsold,
                "proceeds_dough": proceeds, "short_by_dough": max(0, target - proceeds)}

    def rank(row: dict) -> tuple[int, int, str]:
        return row["short_by_dough"], row["units"], row["visit_code"] or ""

    at_home = price(home)
    best = backup = at_home
    for trip in trips:
        candidate = price(trip)
        if rank(candidate) < rank(best):
            best, backup = candidate, best
        elif rank(candidate) < rank(backup):
            backup = candidate
    if best["visit_code"]:
        # If home ranks second, another trip would save neither crops nor a shortfall.
        if backup["visit_code"]:
            best["backup_buyer"] = backup
        # A buyer code may stop working. Reuse the same post-packing quantities and price window.
        missing = [line["display_name"] for line in home["lines"] if line["unit_bid"] is None]
        best["home_alternative"] = {**at_home, "unpriced_crops": missing}
    return best


def harvest_sale(shop: dict, board: dict, harvest: list[HarvestStack], limit: int, *, target_dough: int | None = None,
                 travel: SaleTravel = SaleTravel()) -> dict:
    """A buyer trip needs a paired board. Staying home only requires a fresh shop."""
    if not travel.home_only and (not shop.get("visit") or shop["visit"] != board.get("visit")):
        return {"status": "needs_joint_refresh", "action": "Refresh the shop and crop board in one connector session."}
    display = {} if travel.home_only else period(board, "entries")
    if display.get("observation_pending"):
        return {"status": "needs_fresh_prices", "observed_at": board["observed_at"],
                "action": "Check the board observation time before choosing a buyer. You can compare home bids separately."}
    if display.get("period_expired"):
        return {"status": "needs_fresh_prices", "observed_at": board["observed_at"], "board_display": display,
                "action": "Refresh the expired crop board and shop together or compare home only."}
    if observation_pending(shop):
        return {"status": "needs_fresh_prices", "observed_at": shop["observed_at"],
                "action": "Check the home shop observation time before using these prices."}
    if shop.get("crop_period_expired") is not False:
        return {"status": "needs_fresh_prices", "observed_at": shop.get("observed_at"),
                **({"action": "Refresh your home shop before selling."} if travel.home_only else {})}
    stacks = []
    destinations = {}
    outside_board_filter = []
    seen = set()
    for stack in harvest:
        quote = crop_quotes(shop, board, stack.crop, travel)
        if quote["status"] == "choose_crop_id":
            return {**quote, "crop": stack.crop}
        item_id = quote.get("item_id")
        key = ("id", item_id) if item_id is not None else ("name", stack.crop.casefold())
        if key in seen:
            return {"status": "duplicate_crop", "crop": stack.crop, "action": "Combine both quantities into one stack."}
        seen.add(key)
        display_name = quote.get("crop") or stack.crop
        if quote.get("board_filtered_to_item_id"):
            outside_board_filter.append(display_name)
        stacks.append({"crop": stack.crop, "display_name": display_name,
                       "item_id": item_id, "quantity": stack.quantity,
                       "home_unit_bid": quote.get("home_unit_bid"),
                       "conflicting_home_bids": quote.get("conflicting_home_bids", [])})
        for code, prices in quote.get("visit_prices", {}).items():
            destinations.setdefault(code, {})[stack.crop] = prices

    home = sale_option(stacks, None, {})
    complete, partial = [], []
    for code, bids in destinations.items():
        option = sale_option(stacks, code, bids)
        if not any(row["sell_at"] == "visit" for row in option["lines"]):
            continue
        option["gain_over_home"] = None
        if option["total_proceeds"] is None:
            partial.append(option)
        else:
            if home["total_proceeds"] is not None:
                option["gain_over_home"] = option["total_proceeds"] - home["total_proceeds"]
            complete.append(option)
    complete.sort(key=lambda o: (-o["total_proceeds"], o["visit_code"]))
    partial.sort(key=lambda o: (o["unpriced_stacks"], -o["known_proceeds"], o["visit_code"]))
    target = target_sale(home, [*complete, *partial], target_dough) if target_dough else None
    return {"status": "compared", **travel.choices(), **({"target_sale": target} if target else {}),
            "home": home, "complete_trips": complete[:limit], "partial_trips": partial[:limit],
            "complete_trip_count": len(complete), "partial_trip_count": len(partial),
            "source": "Starmigo Greenmarket", "home_observed_at": shop["observed_at"],
            "board_observed_at": None if travel.home_only else board["observed_at"],
            "home_period_ends_unix": comparison_deadline(shop, {}),
            "period_ends_unix": comparison_deadline(shop, {} if travel.home_only else board),
            **({"board_display": display} if display else {}),
            **({"crops_outside_board_filter": outside_board_filter} if outside_board_filter else {}),
            "board_rows_seen": 0 if travel.home_only else len(board["facts"]["entries"]),
            "coverage": "Only home bids for this comparison." if travel.home_only else
                        "Sell at home and visit at most one eligible buyer. Only the displayed board is covered. "
                        "A partial trip leaves crops unpriced. Confirm the visit code and bids before selling."}


def gift_recount(stacks: list[dict], gift_times: visits.GiftTimes) -> dict | None:
    """A gift label can match several grades. Ask for a recount without guessing which was given."""
    reports = visits.GiftReports.for_times(gift_times)
    checks = []
    for stack in stacks:
        if stack["status"] != "priced":
            continue
        item = stack["item_id"]
        if gifted := reports.after_count(item, stack.get("name"), stack["observed_at"]):
            checks.append({"item_id": item, "name": stack.get("name"), "grade": stack.get("grade"),
                           "counted_at": stack["observed_at"], **gifted})
    if not checks:
        return None
    first = checks[0]
    label = " ".join(filter(None, [first["grade"], first["name"] or first["item_id"]]))
    action = f"Recount {label} before selling." if len(checks) == 1 else f"Recount {len(checks)} stacks before selling."
    return {"action": action,
            "reason": "A reported gift may have used a counted item. The estimate uses the recorded bag count.",
            "source": "player bag and visit journals", "gift_matches": checks}


def include_gift_check(suggestions: list[dict], bag_sale: dict | None, shopping: dict | None) -> None:
    """Put the count check just before the sale, including a sale folded into seed shopping."""
    if not (check := (bag_sale or {}).get("recount_before_sale")):
        return
    folded_into_seeds = "whole_harvest_alternative" in (shopping or {})
    for index, move in enumerate(suggestions):
        if move.get("market_status") == "compared" or (folded_into_seeds and move.get("seed_shopping")):
            suggestions.insert(index, check)
            return


def packed_gift_counts(gift_plan: dict) -> Counter:
    """Direct gifts and the ingredients for cooked gifts both use the same bag."""
    packed = Counter({item["id"]: item["pack_quantity"] for item in gift_plan.get("packing_list", [])})
    packed.update(gift_plan.get("cooking_ingredients_reserved", {}))
    return packed


def reward_reserves(bag: dict | None, keep: dict | None, gifts: dict | None) -> dict:
    """Use the visit’s allocation once. A minimum may already include a gift or recipe."""
    reserved = dict(keep or {})
    for item, detail in (bag or {}).get("keep_breakdown", {}).items():
        reserved[item] = max(reserved.get(item, 0), detail["keep_quantity"])
    # A hosted visit can have a gift round without a shared shop to price its surplus.
    for item, quantity in packed_gift_counts(gifts or {}).items():
        reserved[item] = max(reserved.get(item, 0), quantity)
    return reserved


def keep_breakdown(records: list[dict], reserves: dict, minimums: dict, dishes: list[dict],
                   gifts: dict, gift_plan: dict) -> dict:
    """Explain the actual allocation, including repeated slots and overlapping minimums."""
    recipes_by_item = defaultdict(list)
    for dish in dishes:
        used = Counter()
        for slot in dish["requirements"]:
            used.update(slot["stock"]["use"])
        for item, amount in used.items():
            recipes_by_item[item].append({"slug": dish["slug"], "name": dish.get("name") or dish["slug"],
                                          "quantity": amount})
    recipients = defaultdict(list)
    cooked_gifts = defaultdict(list)
    for stop in gift_plan.get("gift_stops", gift_plan.get("suggestions", [])):
        if gift := stop.get("gift"):
            recipients[gift["id"]].append(stop["name"])
        elif dish := stop.get("cooking_gift"):
            for item, amount in dish["ingredients_used"].items():
                cooked_gifts[item].append({"quantity": amount, "dish": dish.get("name") or dish["id"],
                                           "neighbor": stop["name"]})

    details = {}
    for row in records:
        item = row["item_id"]
        if not reserves.get(item):
            continue
        kept = min(reserves[item], row["quantity"])
        dishes_used = recipes_by_item[item]
        parts = [f"{dish['quantity']} for {dish['name']}" for dish in dishes_used]
        gift_count = min(gifts.get(item, 0), kept)
        names = recipients[item]
        cooked = cooked_gifts[item]
        ready_count = gift_count - sum(row["quantity"] for row in cooked)
        if ready_count:
            parts.append(f"{ready_count} for " + (", ".join(names) if len(names) == ready_count else "gifts"))
        parts.extend(f"{row['quantity']} to cook {row['dish']} for {row['neighbor']}" for row in cooked)
        if gift_count < gifts.get(item, 0):
            parts.append(f"{gifts[item] - gift_count} short for gifts")
        minimum = minimums.get(item, 0)
        extra = max(0, kept - gift_count - sum(dish["quantity"] for dish in dishes_used))
        if minimum > row["quantity"]:
            if extra and parts:
                parts.append(f"{extra} extra kept")
            parts.append(f"{minimum - kept} short of your minimum of {minimum}")
        elif extra:
            parts.append(f"{extra} extra to reach your minimum of {minimum}" if parts else f"Your minimum of {minimum}")
        elif minimum:
            parts.append(f"Already covers your minimum of {minimum}")
        details[item] = {"counted_at": row["observed_at"], "keep_quantity": kept, "unallocated": row["quantity"] - kept,
                         "recipes": dishes_used, "gift_recipients": [*names, *(row["neighbor"] for row in cooked)], "minimum": minimum,
                         **({"gift_quantity": gift_count} if gift_count else {}),
                         "extra_for_minimum": extra, "summary": " · ".join(parts)}
    return details


def gift_reserve_checks(records: list[dict], requested: dict[str, int]) -> dict:
    """Compare promised gifts with usable counts. An absent count leaves the shortfall unknown."""
    counts = {row["item_id"]: row["quantity"] for row in records}
    checks = {}
    for item, amount in requested.items():
        if not amount:
            continue
        if item not in counts:
            checks[item] = {"requested": amount}
        elif counts[item] < amount:
            checks[item] = {"requested": amount, "counted": counts[item], "shortfall": amount - counts[item]}
    return checks


async def planet_bag_sale(records: list[dict], role: dict, shop: dict, board: dict, keep: dict | None,
                          crafts_by_recipe: recipes.CraftingList | None, language: str, limit: int, *,
                          gift_times: visits.GiftTimes, gift_plan: dict | None = None, target_dough: int | None = None,
                          travel: SaleTravel = SaleTravel(), stock_as_of: datetime | None = None,
                          gift_reserves: dict[str, int] | None = None) -> dict:
    """Reserve from the same bag snapshot used to price this planet’s remaining stacks."""
    context = {"role": role}
    reserves = dict(keep or {})
    dishes = []
    gift_plan = gift_plan or {}
    packing = gift_plan.get("packing_list", [])
    gifts = Counter(gift_reserves) if gift_reserves else packed_gift_counts(gift_plan)
    if gifts:
        if gift_reserves:
            context["gift_reserve"] = gift_reserves
        else:
            context["round_reserve" if "gift_stops" in gift_plan else "birthday_reserve"] = packing
        for item, amount in gifts.items():
            reserves[item] = max(reserves.get(item, 0), amount)
    if stock_as_of is not None:
        records, future = bag_counts_at(records, stock_as_of)
        if future:
            context["future_counts"] = future
    if gift_reserves and (checks := gift_reserve_checks(records, gift_reserves)):
        context["gift_reserve_checks"] = checks
    reports = visits.GiftReports.for_times(gift_times)
    if crafts_by_recipe:
        crafting = await recipes.plan_session(crafts_by_recipe, language, role["uid"], role["server"], records,
                                               set_aside=gifts, reports=reports)
        stock = crafting.get("stock_comparison", {})
        if stock.get("status") != "covered_by_recorded_counts" or (stock_as_of is not None and stock.get("recount_before_cooking")):
            if gift_plan.get("cooking_ingredients_reserved"):
                context["keep_breakdown"] = keep_breakdown(records, reserves, keep or {}, dishes, gifts, gift_plan)
            return {**context, "status": "check_recipe_before_sale", "crafting_plan": crafting,
                    "source": "player-recorded bag and Miracle Parade recipes"}
        dishes = crafting["recipes"]
        ingredients = stock["allocated_counts"]
        context["recipe_reserve"] = {"crafts_by_recipe": crafts_by_recipe, "quantities": ingredients,
                                     "source": crafting["source"], "records_used": stock["records_used"]}
        if checks := stock.get("recount_before_cooking"):
            context["recipe_reserve"]["recount_before_cooking"] = checks
        for item, amount in ingredients.items():
            reserves[item] = max(reserves.get(item, 0), gifts.get(item, 0) + amount)
    if reserves:
        context["keep_breakdown"] = keep_breakdown(records, reserves, keep or {}, dishes, gifts, gift_plan)
    result = await recorded_sale(records, shop, board, reserves, language, limit, target_dough=target_dough, travel=travel,
                                 confirmed_reports=reports if stock_as_of is not None else None)
    if result.get("sale") and (check := gift_recount(result["stacks"], gift_times)):
        context["recount_before_sale"] = check
    return {**result, **context}


async def recorded_sale(records: list[dict], shop: dict, board: dict, keep: dict, language: str, limit: int, *,
                        target_dough: int | None = None, travel: SaleTravel = SaleTravel(),
                        confirmed_reports: visits.GiftReports | None = None) -> dict:
    """Match recorded quantities to the exact published harvest grade before pricing the surplus."""
    candidates = []
    for record in records:
        if not record["item_id"].startswith(("crop.", "forage.")) or record["quantity"] <= 0:
            continue
        reserved = min(keep.get(record["item_id"], 0), record["quantity"])
        surplus = record["quantity"] - reserved
        candidates.append({**record, "keep_quantity": reserved, "available_to_sell": surplus,
                           "status": "unpriced" if surplus else "reserved"})
    result = {"source": "player-recorded bag and Starmigo Greenmarket", "stacks": [], "currency": "Dough",
              "unmatched_crop_ids": [],
              "coverage": "Only recorded stacks above your keep quantity are considered. "
                          "Check the dated counts before selling. The journal is unchanged."}
    if not candidates:
        return {**result, "status": "no_positive_crop_or_forage_counts"}
    if not any(row["available_to_sell"] for row in candidates):
        return {**result, "status": "all_reserved", "stacks": candidates}
    if shop.get("crop_period_expired") is not False or observation_pending(shop):
        return {**result, "status": "needs_fresh_prices", "stacks": candidates, "shop_observed_at": shop.get("observed_at")}
    reference = await catalogue.fetch("/datasets/crop-grades", langs=language)
    grades = crop_prices.grade_index(reference.pop("data", None), language)
    result.update(catalogue=reference, shop_observed_at=shop["observed_at"])
    if reference["status"] != "ok" or not grades:
        status = reference["status"] if reference["status"] != "ok" else "source_schema_changed"
        return {**result, "status": status, "stacks": candidates}
    offered = []
    for row in candidates:
        identity = row["item_id"]
        quantity = row["available_to_sell"]
        item_id = identity.split(".", 1)[1]
        variants = grades.get(item_id, [])
        if not any(v["catalogue_id"] == identity for v in variants):
            if identity.startswith("crop.") and quantity:
                result["unmatched_crop_ids"].append(identity)
            continue
        result["stacks"].append(row)
        if len(variants) != 1:
            row["status"] = "ambiguous_market_id"
            continue
        row.update(name=variants[0]["name"], grade=variants[0]["grade"])
        if quantity == 0:
            continue
        if confirmed_reports is not None and (gift := confirmed_reports.after_count(identity, row["name"], row["observed_at"])):
            row.update(status="recount_needed", gift_after_count=gift)
            continue
        quote = crop_quotes(shop, board, item_id, travel)
        home = quote.get("home_unit_bid")
        row.update(home_unit_bid=home, home_proceeds=home * quantity if home is not None else None,
                   conflicting_home_bids=quote.get("conflicting_home_bids", []))
        if home is None and not any(len(prices) == 1 and None not in prices for prices in quote.get("visit_prices", {}).values()):
            row["status"] = "no_confirmed_destination"
            continue
        row["status"] = "priced"
        offered.append(HarvestStack(crop=item_id, quantity=quantity))
    if not offered:
        return {**result, "status": "no_priced_surplus"}
    sale = harvest_sale(shop, board, offered, limit, target_dough=target_dough, travel=travel)
    result.update(status="priced_surplus", sale=sale)
    if not travel.home_only and sale["status"] in {"needs_joint_refresh", "needs_fresh_prices"}:
        # The shop period was verified above. Preserve the requested trip result beside a home-only estimate.
        home = harvest_sale(shop, {}, offered, limit, target_dough=target_dough, travel=SaleTravel(home_only=True))
        result["home_estimate"] = {**home, "buyer_comparison_status": sale["status"],
                                   "coverage": "Only home bids are included. Refresh the shop and board together to compare buyers."}
    return result
