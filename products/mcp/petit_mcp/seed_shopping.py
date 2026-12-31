"""Price a seed shopping list from public reference data and locate dated market sightings."""

from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from . import catalogue, farming, reference_tables, wallet
from .harvest import target_move
from .ingredients import ItemCount
from .market import board_item_filter, period

SeedName = Annotated[str, StringConstraints(min_length=1, max_length=100)]
ShoppingList = Annotated[dict[SeedName, Annotated[int, Field(gt=0, strict=True)]], Field(min_length=1, max_length=100)]
SeedCounts = Annotated[dict[SeedName, ItemCount], Field(max_length=100)]


def planting_review(targets: ShoppingList, seed_counts: SeedCounts) -> tuple[dict, dict[str, int]]:
    """Subtract player-confirmed quantities for the same crop and keep absent counts unknown."""
    counts = {}
    for name, quantity in seed_counts.items():
        key = catalogue.name_key(name)
        if not key or key in counts:
            raise ValueError("Give one checked count for each named crop.")
        counts[key] = quantity
    keys = [catalogue.name_key(name) for name in targets]
    if not all(keys) or len(set(keys)) != len(keys):
        raise ValueError("Combine planting targets that use the same crop name.")
    rows = []
    purchases = {}
    for name, target in targets.items():
        count = counts.get(catalogue.name_key(name))
        missing = max(0, target - count) if count is not None else None
        rows.append({"crop": name, "target_seeds": target, "counted_seeds": count, "seeds_to_buy": missing})
        if missing:
            purchases[name] = missing
    return {"targets": rows,
            "coverage": "Only counts reported for this plan reduce the order. The shopping estimate covers known shortages. "
                        "Check uncounted seeds before buying. The plan does not consume stock or save counts."}, purchases


class Order(BaseModel):
    """Seed quantities by crop or seed name, with an optional budget just for this visit."""

    model_config = ConfigDict(extra="forbid")
    crops: ShoppingList
    available_dough: ItemCount | None = None


def names(label, language: str) -> set[str]:
    return {name.strip().casefold() for lang in (language, "eng")
            if isinstance(name := catalogue.localized(label, lang), str) and name.strip()}


def published_seed_options(listings: list[reference_tables.ShopListing], language: str,
                           existing: set[str]) -> list[tuple[dict, list[dict], set[str], set[str]]]:
    """Add exact, non-temporary seed offers not already represented as crops."""
    grouped = {}
    for listing in listings:
        if ("seed" not in listing.section.casefold() or listing.currency.casefold() != "dough"
                or listing.temporary):
            continue
        key = catalogue.name_key(listing.english_name)
        if not key or key in existing:
            continue
        grouped.setdefault(key, []).append(listing)
    options = []
    for matches in grouped.values():
        first = matches[0]
        aliases = {name.casefold() for item in matches for name in (item.name, item.english_name) if name}
        price = first.price if len({item.price for item in matches}) == 1 else None
        row = {"crop": {"eng": first.english_name, language: first.name},
               "seed": [{"name": {"eng": first.english_name, language: first.name}}],
               "seed_price": price,
               "limit": first.limit if all(item.limit == first.limit for item in matches) else None}
        options.append((row, farming.named(row["seed"], language), aliases, aliases))
    return options


def sightings(record: dict, section: str, labels: set[str]) -> dict:
    """Keep unknown periods and missing visit codes out of a suggested shopping stop."""
    rows = (record.get("facts") or {}).get(section)
    date = record.get("observed_at")
    if not isinstance(rows, list):
        return {"status": "section_unavailable" if "facts" in record else record.get("status", "no_observation"),
                "observed_at": date}
    timing = period(record, section)
    if timing.get("observation_pending"):
        return {**timing, "status": "observation_pending", "observed_at": date,
                "action": "Check the market observation time before looking for seeds here."}
    if timing.get("period_expired"):
        return {**timing, "status": "period_expired", "observed_at": date,
                "action": "Refresh this market reading to locate seeds."}
    matching = [r for r in rows if isinstance(r, dict) and isinstance(r.get("name"), str)
                and r["name"].strip().casefold() in labels]
    stale = sum(r.get("stale_period") is True for r in matching)
    current = [r for r in matching if r.get("stale_period") is not True]
    ids = sorted({str(r["id"]) for r in current if type(r.get("id")) in (str, int)})
    result = {**timing, "observed_at": date, "matching_rows": len(current), "item_ids": ids}
    if len(ids) > 1:
        return {**result, "status": "ambiguous_item_ids"}
    if section == "seeds":
        return {**result, "status": "on_home_shelf" if current else "not_seen_on_home_shelf"}
    confirmed = [r for r in current if r.get("stale_period") is False]
    codes = [r["visit_code"].strip() for r in confirmed if isinstance(r.get("visit_code"), str) and r["visit_code"].strip()]
    return {**result, "status": "listed" if confirmed else "unconfirmed_period" if current else "not_seen_on_board",
            "visit_codes": sorted(set(codes)), "unknown_period_rows": len(current) - len(confirmed), "stale_rows_excluded": stale,
            "listings_without_code": len(confirmed) - len(codes)}


async def published_shelves(lines: list[dict], seed_names: list[set[str]], language: str,
                            shops: tuple[dict, list[reference_tables.ShopListing]] | None = None) -> dict:
    """Name the shelves the public table sells these seeds on. A listing is where to look, not today's stock."""
    if not any(seed_names):
        return {}
    source, listings = shops if shops is not None else await reference_tables.read_shops(language)
    if source["status"] != "ok":
        return {}
    shelves, unlisted = {}, []
    for line, labels in zip(lines, seed_names, strict=True):
        if not labels:
            continue
        found = [item for item in listings if labels & {item.name.casefold(), item.english_name.casefold()}]
        for item in found:
            shelf = shelves.setdefault(item.section, {"shelf": item.title, "restocks": item.restocks, "crops": []})
            shelf["crops"].append(line["crop"])
        if not found:
            unlisted.append(line["crop"])
    return {"sold_at": list(shelves.values()), **({"on_no_published_shelf": unlisted} if unlisted else {}),
            "shelves_url": source["url"]}


def shopping_route(lines: list[dict], stops: dict[str, list[str]]) -> dict:
    """Check home first, then each code covering the most still-unlocated seed names."""
    home = [line["request"] for line in lines if line["home"]["status"] == "on_home_shelf"
            and not line.get("item_identity") and line["reference_match"] != "ambiguous"]
    remaining = {line["request"] for line in lines if line["reference_match"] != "ambiguous"} - set(home)
    visits = []
    while remaining:
        options = [(code, [name for name in names if name in remaining]) for code, names in stops.items()]
        if not options:
            break
        code, found = min(options, key=lambda pair: (-len(pair[1]), pair[0]))
        if not found:
            break
        visits.append({"visit_code": code, "requests": found})
        remaining.difference_update(found)
    unresolved = [line["request"] for line in lines if line["request"] in remaining or line["reference_match"] == "ambiguous"]
    return {"check_home": home, "visits": visits, "unlocated": unresolved}


def smaller_lists(lines: list[dict], total: int | None, budget: dict) -> list[dict]:
    """Keep every other quantity fixed and trim just enough of one crop to fit."""
    funds = budget.get("available_dough")
    if total is None or funds is None:
        return []
    over_limit = sum(bool(line["exceeds_listed_limit"]) for line in lines)
    if over_limit > 1 or (not over_limit and total <= funds):
        return []
    options = []
    for line in lines:
        if over_limit and not line["exceeds_listed_limit"]:
            continue
        other_cost = total - line["reference_cost_dough"]
        if other_cost > funds:
            continue
        price = line["reference_unit_price_dough"]
        count = line["quantity"]
        if price:
            count = min(count, (funds - other_cost) // price)
        if line["listed_purchase_limit"] is not None:
            count = min(count, line["listed_purchase_limit"])
        if count == 0 and len(lines) == 1:
            continue
        cost = other_cost + count * price
        options.append({"request": line["request"], "quantity": count, "estimated_total_dough": cost,
                        "estimated_remaining_dough": funds - cost})
    return options


def variety_option(lines: list[dict], total: int | None, budget: dict) -> dict | None:
    """Keep the most crop types, then the most units, within the player's order and listed limits."""
    funds = budget.get("available_dough")
    if total is None or funds is None or (total <= funds and not any(row["exceeds_listed_limit"] for row in lines)):
        return None
    remaining = funds
    crops = {}
    # One of each first. A cheaper first unit leaves at least as much for the rest.
    by_price = sorted(lines, key=lambda row: row["reference_unit_price_dough"])
    for row in by_price:
        price = row["reference_unit_price_dough"]
        if row["listed_purchase_limit"] != 0 and price <= remaining:
            crops[row["request"]] = 1
            remaining -= price
    if not crops:
        return None
    for row in by_price:
        name = row["request"]
        if name not in crops:
            continue
        price, limit = row["reference_unit_price_dough"], row["listed_purchase_limit"]
        extra = row["quantity"] - 1
        if limit is not None:
            extra = min(extra, limit - 1)
        if price:
            extra = min(extra, remaining // price)
        crops[name] += extra
        remaining -= price * extra
    return {"crops": crops, "skipped": [row["request"] for row in lines if row["request"] not in crops],
            "estimated_total_dough": funds - remaining, "estimated_remaining_dough": remaining}


async def plan(requests: dict[str, int], shop: dict, board: dict, language: str, *, available_dough: int | None = None,
               records: list[dict] | None = None, future_counts: list[dict] | None = None,
               dough_counts: list[dict] | None = None) -> dict:
    """Only the fixed public table and its requested languages leave the installation."""
    reference = await catalogue.fetch("/datasets/crop-grades", langs="eng" if language == "eng" else f"{language},eng")
    table = farming.rows(reference.pop("data", {}), "crops")
    if not table and reference["status"] == "ok":
        reference["status"] = "source_schema_changed"
    shop_reference, listings = await reference_tables.read_shops(language)
    options = []
    crop_aliases = set()
    for row in table:
        seeds = farming.named(row.get("seed"), language)
        seed_labels = set()
        if isinstance(row.get("seed"), list):
            for item in row["seed"]:
                if isinstance(item, dict):
                    seed_labels.update(names(item.get("name"), language))
        aliases = names(row.get("crop"), language) | seed_labels
        crop_aliases.update(aliases)
        options.append((row, seeds, seed_labels, aliases))
    if shop_reference["status"] == "ok":
        options.extend(published_seed_options(listings, language, crop_aliases))
    lines, seed_names, stops, used = [], [], {}, set()
    filtered_to = board_item_filter(board)
    subtotal = 0
    for query, quantity in requests.items():
        key = query.strip().casefold()
        if not key:
            raise ValueError("Give each crop or seed a name.")
        matches = [(index, row, seeds, labels) for index, (row, seeds, labels, aliases) in enumerate(options) if key in aliases]
        line = {"request": query, "quantity": quantity}
        if len(matches) == 1:
            index, row, seeds, labels = matches[0]
            if index in used:
                return {"status": "duplicate_crop", "request": query, "action": "Combine quantities for the same crop."}
            used.add(index)
            price, limit = row.get("seed_price"), row.get("limit")
            price = price if type(price) is int and price >= 0 else None
            limit = limit if type(limit) is int and limit >= 0 else None
            line.update(reference_match="matched", crop=catalogue.localized(row.get("crop"), language), seeds=seeds,
                        reference_unit_price_dough=price, reference_cost_dough=quantity * price if price is not None else None,
                        listed_purchase_limit=limit, exceeds_listed_limit=quantity > limit if limit is not None else None)
            subtotal += line["reference_cost_dough"] or 0
            seed_names.append(labels)
        else:
            # Preserve exact seed-name sightings even if the public table is unavailable.
            labels = {key}
            seed_names.append(set())
            line.update(reference_match="ambiguous" if matches else
                        "reference_unavailable" if not table or shop_reference["status"] != "ok" else "unmatched",
                        reference_cost_dough=None)
        line["home"] = sightings(shop, "seeds", labels)
        line["board"] = sightings(board, "entries", labels)
        home_ids = line["home"].get("item_ids", [])
        if (line["board"]["status"] == "not_seen_on_board" and filtered_to
                and home_ids != [filtered_to]):
            line["board"].update(status="unchecked_board_filter", board_filtered_to_item_id=filtered_to,
                                 action="Check the seed board with this item selected or with its filter cleared.")
        ids = set(line["home"].get("item_ids", [])) | set(line["board"].get("item_ids", []))
        if len(ids) > 1:
            line["item_identity"] = "check_matching_display_names"
        else:
            for code in line["board"].get("visit_codes", []):
                stops.setdefault(code, []).append(query)
        lines.append(line)
    priced = sum(line["reference_cost_dough"] is not None for line in lines)
    total = subtotal if priced == len(lines) else None
    budget = wallet.seed_budget(subtotal, total, available_dough, records or [], future_counts=future_counts)
    if available_dough is None and dough_counts and budget.get("short_by_at_least_dough"):
        budget["dough_outlook"] = wallet.dough_outlook(dough_counts, target=total if total is not None else subtotal)
        if total is None:
            budget["dough_outlook"]["target_is_known_subtotal"] = True
    changes = smaller_lists(lines, total, budget)
    mixed = None if changes else variety_option(lines, total, budget)
    shelves = await published_shelves(lines, seed_names, language, (shop_reference, listings))
    return {"status": "planned", "reference": reference, "shops_reference": shop_reference, "seeds": lines,
            **shelves, "known_subtotal_dough": subtotal,
            "priced_lines": priced, "estimated_total_dough": total,
            "budget": budget, "single_change_options": changes, **({"variety_option": mixed} if mixed else {}),
            "suggested_route": shopping_route(lines, stops),
            "listed_stops": [{"visit_code": code, "requests": items} for code, items in
                             sorted(stops.items(), key=lambda pair: (-len(pair[1]), pair[0]))],
            "coverage": "Costs and purchase limits are catalogue references for the requested quantities. "
                        "Each single change keeps other quantities fixed. Zero means omit this crop. "
                        "A variety option keeps the most crop types first, then adds the cheapest remaining units. "
                        "sold_at names the published shelves, not today's stock. "
                        "Shelf and board sightings match exact display names at their own observation times. "
                        "An item-filtered display leaves other seed listings unchecked. "
                        "The route checks home first, then the most remaining names at each step. "
            "Published shelves and prices do not confirm today's stock or your unlocks. Check availability, unlocks and purchase limits in game."}


def exceeds_limit(shopping: dict) -> bool:
    """Keep the original order visible but don't fund quantities above the listed allowance."""
    return any(line.get("exceeds_listed_limit") for line in shopping["seeds"])


def funding_gap(shopping: dict | None) -> int | None:
    """Ask for a sale only for a priced order within the listed limits and with a known budget."""
    if not shopping or shopping.get("estimated_total_dough") is None or exceeds_limit(shopping):
        return None
    return shopping["budget"].get("short_by_at_least_dough") or None


def sale_projection(sale: dict) -> dict | None:
    """Compare the priced stacks on one route. Keep any smaller sale separate from its full proceeds."""
    target = sale["target_sale"]
    short = target["target_dough"]
    trip = sale["complete_trips"][0] if sale["complete_trips"] else sale["home"]
    proceeds = trip["total_proceeds"]
    if proceeds is None:
        return None
    result = {"projected_proceeds_dough": proceeds, "visit_code": trip["visit_code"],
              "estimated_remaining_dough": proceeds - short if proceeds >= short else None,
              "short_by_dough": max(0, short - proceeds), "period_ends_unix": sale["period_ends_unix"],
              "home_observed_at": sale["home_observed_at"], "board_observed_at": sale["board_observed_at"]}
    if not target["short_by_dough"] and len(target["lines"]) == 1:
        result["one_stack_option"] = target["lines"][0]
    return result


def seed_move(shopping: dict) -> tuple[str, str]:
    """Explain the trip budget first, then distinguish a smaller sale from selling every priced stack."""
    total = shopping["estimated_total_dough"]
    budget = shopping["budget"]
    short = budget.get("short_by_at_least_dough")
    if total is None:
        reason = f"The known part of the list costs {shopping['known_subtotal_dough']} Dough at reference prices."
        if short:
            reason += f" You need at least {short} more."
        return "Check the missing seed prices before budgeting.", reason
    if short is None:
        return "Check your Dough balance for the seed trip.", f"The seed list comes to about {total} Dough."
    reason = f"Estimated cost {total} Dough. The trip budget is {budget['available_dough']} Dough."
    if not short:
        return ("Check seed stock and prices. Your budget covers the estimate.",
                reason + f" That leaves about {budget['estimated_remaining_dough']} Dough without selling.")
    if target := shopping.get("to_cover_gap"):
        return target_move(target, reason, for_seeds=True)
    return f"Find {short} more Dough or trim the seed list.", reason


def include(suggestions: list[dict], shopping: dict, sale: dict | None) -> None:
    """Give the player a first check without treating a potential sale as money already held."""
    move = {"source": "Miracle Parade seed prices", "seed_shopping": True}
    if shopping["status"] != "planned":
        move.update(action=shopping["action"], reason="Two names refer to the same seed.")
    else:
        budget = shopping["budget"]
        if "source" in budget:
            move["source"] += " · " + budget["source"]
            move["observed_at"] = budget["observed_at"]
        over_limit = exceeds_limit(shopping)
        if sale and sale["status"] == "compared" and (over_limit or sale.get("target_sale")):
            # The target and the full harvest spend the same stacks. Keep the second route
            # for comparison without sending the player to a second buyer in this visit.
            for index, row in enumerate(suggestions):
                if row.get("market_status") == "compared":
                    suggestions.pop(index)
                    shopping["whole_harvest_alternative"] = {k: v for k, v in row.items() if k != "action"}
                    break
        if sale and (target := sale.get("target_sale")):
            shopping["to_cover_gap"] = target
            move["source"] += " · " + shopping.get("whole_harvest_alternative", {}).get("source", "Starmigo bids")
            move["expires_unix"] = sale["period_ends_unix"]
            if projection := sale_projection(sale):
                shopping["after_sale"] = projection
        if over_limit:
            move.update(action="Reduce quantities above the listed seed purchase limits.",
                        reason="Check how many you can buy before selling crops to pay for seeds.")
        else:
            action, reason = seed_move(shopping)
            if shopping.get("to_cover_gap") and sale and sale.get("buyer_comparison_status"):
                reason += " " + sale["coverage"]
            move.update(action=action, reason=reason)
        if budget.get("future_counts"):
            move["reason"] = budget["action"] + " " + move["reason"]
    suggestions.insert(0, move)
