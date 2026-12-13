"""Price a seed shopping list from public reference data and locate dated market sightings."""

from typing import Annotated

from pydantic import Field, StringConstraints

from . import catalogue, farming, wallet

SeedName = Annotated[str, StringConstraints(min_length=1, max_length=100)]
ShoppingList = Annotated[dict[SeedName, Annotated[int, Field(gt=0, strict=True)]], Field(min_length=1, max_length=100)]


def names(label, language: str) -> set[str]:
    return {name.strip().casefold() for lang in (language, "eng")
            if isinstance(name := catalogue.localized(label, lang), str) and name.strip()}


def sightings(record: dict, section: str, labels: set[str]) -> dict:
    """Keep unknown periods and missing visit codes out of a suggested shopping stop."""
    rows = (record.get("facts") or {}).get(section)
    date = record.get("observed_at")
    if not isinstance(rows, list):
        return {"status": "section_unavailable" if "facts" in record else record.get("status", "no_observation"),
                "observed_at": date}
    matching = [r for r in rows if isinstance(r, dict) and isinstance(r.get("name"), str)
                and r["name"].strip().casefold() in labels]
    stale = sum(r.get("stale_period") is True for r in matching)
    current = [r for r in matching if r.get("stale_period") is not True]
    ids = sorted({str(r["id"]) for r in current if type(r.get("id")) in (str, int)})
    result = {"observed_at": date, "matching_rows": len(current), "item_ids": ids}
    if len(ids) > 1:
        return {**result, "status": "ambiguous_item_ids"}
    if section == "seeds":
        return {**result, "status": "on_home_shelf" if current else "not_seen_on_home_shelf"}
    confirmed = [r for r in current if r.get("stale_period") is False]
    codes = [r["visit_code"].strip() for r in confirmed if isinstance(r.get("visit_code"), str) and r["visit_code"].strip()]
    return {**result, "status": "listed" if confirmed else "unconfirmed_period" if current else "not_seen_on_board",
            "visit_codes": sorted(set(codes)), "unknown_period_rows": len(current) - len(confirmed), "stale_rows_excluded": stale,
            "listings_without_code": len(confirmed) - len(codes)}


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


async def plan(requests: dict[str, int], shop: dict, board: dict, language: str, *, available_dough: int | None = None,
               records: list[dict] | None = None) -> dict:
    """Only the fixed public table and its requested languages leave the installation."""
    reference = await catalogue.fetch("/datasets/crop-grades", langs="eng" if language == "eng" else f"{language},eng")
    table = farming.rows(reference.pop("data", {}), "crops")
    if not table and reference["status"] == "ok":
        reference["status"] = "source_schema_changed"
    options = []
    for row in table:
        seeds = farming.named(row.get("seed"), language)
        seed_labels = set()
        if isinstance(row.get("seed"), list):
            for item in row["seed"]:
                if isinstance(item, dict):
                    seed_labels.update(names(item.get("name"), language))
        options.append((row, seeds, seed_labels, names(row.get("crop"), language) | seed_labels))
    lines, stops, used = [], {}, set()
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
        else:
            # Preserve exact seed-name sightings even if the public table is unavailable.
            labels = {key}
            line.update(reference_match="ambiguous" if matches else "unmatched" if table else "reference_unavailable",
                        reference_cost_dough=None)
        line["home"] = sightings(shop, "seeds", labels)
        line["board"] = sightings(board, "entries", labels)
        ids = set(line["home"].get("item_ids", [])) | set(line["board"].get("item_ids", []))
        if len(ids) > 1:
            line["item_identity"] = "check_matching_display_names"
        else:
            for code in line["board"].get("visit_codes", []):
                stops.setdefault(code, []).append(query)
        lines.append(line)
    priced = sum(line["reference_cost_dough"] is not None for line in lines)
    total = subtotal if priced == len(lines) else None
    budget = wallet.seed_budget(subtotal, total, available_dough, records or [])
    return {"status": "planned", "reference": reference, "seeds": lines, "known_subtotal_dough": subtotal,
            "priced_lines": priced, "estimated_total_dough": total,
            "budget": budget, "single_change_options": smaller_lists(lines, total, budget),
            "suggested_route": shopping_route(lines, stops),
            "listed_stops": [{"visit_code": code, "requests": items} for code, items in
                             sorted(stops.items(), key=lambda pair: (-len(pair[1]), pair[0]))],
            "coverage": "Costs and purchase limits are catalogue references for the requested quantities. "
                        "Each single change keeps other quantities fixed. Zero means omit this crop. "
                        "Shelf and board sightings match exact display names at their own observation times. "
                        "The route checks home first, then the most remaining names at each step. "
                        "Confirm stock, price, remaining purchase allowance and access in game."}
