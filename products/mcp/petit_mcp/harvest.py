"""Compare keeping a harvest at home with adding one visit to a listed buyer."""

from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from .market import crop_quotes, unix_seconds


class HarvestStack(BaseModel):
    """A player-supplied quantity of one crop to sell."""

    model_config = ConfigDict(extra="forbid")
    crop: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
    quantity: Annotated[int, Field(gt=0)]


Harvest = Annotated[list[HarvestStack], Field(min_length=1, max_length=100)]


def harvest_suggestion(comparison: dict) -> dict:
    """Turn a one-visit calculation into the first actionable step of a play plan."""
    status = comparison["status"]
    source = comparison.get("source", "Starmigo Greenmarket")
    if status != "compared":
        actions = {"needs_fresh_prices": "Refresh the shop and crop board before selling.",
                   "choose_crop_id": "Choose the crop variety you harvested."}
        return {"action": comparison.get("action") or actions.get(status, "Check the market reading before selling."),
                "source": source, "reason": "A complete sale comparison needs this information.", "market_status": status}
    evidence = {"source": source, "observed_at": comparison["board_observed_at"],
                "expires_unix": comparison["period_ends_unix"], "market_status": status}
    if comparison["complete_trips"]:
        trip = comparison["complete_trips"][0]
        reason = f"Selling the indicated stacks at home or on one visit would bring {trip['total_proceeds']}."
        if trip["gain_over_home"] is not None:
            reason += f" That is {trip['gain_over_home']} more than selling everything at home."
        return {**evidence, "action": "Check the listed buyer before selling your harvest.", "reason": reason,
                "visit_code": trip["visit_code"]}
    total = comparison["home"]["total_proceeds"]
    if total is not None:
        return {**evidence, "action": "Check the home bid for your harvest.",
                "reason": f"Home would pay {total}. No confirmed buyer on this board improves that total."}
    return {**evidence, "action": "Check the missing crop bids before choosing a buyer.",
            "reason": "No single confirmed destination prices the entire harvest."}


def include_harvest(suggestions: list[dict], comparison: dict) -> list[dict]:
    """Lead with an identified buyer. Keep a price-check step behind the player's own goals."""
    move = harvest_suggestion(comparison)
    if comparison.get("complete_trips"):
        return [move, *suggestions]
    return [*suggestions, move]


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


def harvest_sale(shop: dict, board: dict, harvest: list[HarvestStack], limit: int) -> dict:
    """Price a supplied harvest using only one fresh shop and its matching board visit."""
    if not shop.get("visit") or shop["visit"] != board.get("visit"):
        return {"status": "needs_joint_refresh", "action": "Refresh the shop and crop board in one connector session."}
    if shop.get("crop_period_expired") is not False:
        return {"status": "needs_fresh_prices", "observed_at": shop.get("observed_at")}
    stacks = []
    destinations = {}
    seen = set()
    for stack in harvest:
        quote = crop_quotes(shop, board, stack.crop)
        if quote["status"] == "choose_crop_id":
            return {**quote, "crop": stack.crop}
        item_id = quote.get("item_id")
        key = ("id", item_id) if item_id is not None else ("name", stack.crop.casefold())
        if key in seen:
            return {"status": "duplicate_crop", "crop": stack.crop, "action": "Combine both quantities into one stack."}
        seen.add(key)
        stacks.append({"crop": stack.crop, "item_id": item_id, "quantity": stack.quantity,
                       "home_unit_bid": quote.get("home_unit_bid")})
        for row in quote.get("board_bids", []):
            code = row.get("visit_code")
            if isinstance(code, str) and code.strip():
                destinations.setdefault(code, {}).setdefault(stack.crop, set()).add(row["unit_price"])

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
    return {"status": "compared", "home": home, "complete_trips": complete[:limit], "partial_trips": partial[:limit],
            "complete_trip_count": len(complete), "partial_trip_count": len(partial),
            "source": "Starmigo Greenmarket", "home_observed_at": shop["observed_at"], "board_observed_at": board["observed_at"],
            "period_ends_unix": unix_seconds(shop["facts"]["crop_refresh_end_unix"]),
            "board_rows_seen": len(board["facts"]["entries"]),
            "coverage": "Sell at home and visit at most one listed buyer. Only the displayed board is covered. "
                        "A partial trip leaves crops unpriced. Confirm the visit code and bids before selling."}
