"""Use player-counted game currency for a dated wallet and seed shopping estimates."""

import asyncio
from datetime import UTC, datetime, timedelta
from math import ceil

from . import catalogue, decorating

DOUGH = "currency.200002"
PACE_INTERVAL = timedelta(days=1)


def dough_outlook(counts: list[dict], *, target: int | None = None, missing: int | None = None,
                 at: datetime | None = None) -> dict:
    """Project net balance change from the newest count and nearest count at least 24 hours older."""
    at = at or datetime.now(UTC)
    dated = [(datetime.fromisoformat(row["observed_at"]), row) for row in counts]
    dated = sorted((entry for entry in dated if entry[0] <= at), key=lambda entry: entry[0])
    result = {"status": "no_count", "basis": "Net balance change, including spending. It is not income per hour."}
    if target is not None:
        result["target_dough"] = target
    elif missing is not None:
        result["missing_dough"] = missing
    if not dated:
        return result
    latest, end = dated[-1]
    gap = missing if target is None else max(0, target - end["quantity"])
    result |= {"latest_count": end, "status": "need_two_counts",
               **({"missing_dough": gap} if gap is not None else {})}
    previous = next(((stamp, row) for stamp, row in reversed(dated[:-1]) if latest - stamp >= PACE_INTERVAL), None)
    if not previous:
        if gap == 0:
            result["status"] = "covered_at_last_count"
        elif len(dated) > 1:
            result["status"] = "counts_too_close"
        result["action"] = "Save two Dough counts at least 24 hours apart to estimate a pace."
        return result
    start, earlier = previous
    days = (latest - start) / PACE_INTERVAL
    change = end["quantity"] - earlier["quantity"]
    result |= {"earlier_count": earlier, "elapsed_days": days, "net_change_dough": change,
               "net_dough_per_day": change / days, "status": "growing" if change > 0 else "flat" if change == 0 else "shrinking"}
    if gap == 0:
        result["status"] = "covered_at_last_count"
    elif gap is not None and change > 0:
        # Round up to whole days, and keep estimates within the representable date range.
        days_to_target = ceil(gap * days / change)
        if days_to_target > (datetime.max.replace(tzinfo=UTC) - latest).days:
            result["status"] = "date_out_of_range"
        else:
            estimate = latest + timedelta(days=days_to_target)
            if estimate <= at:
                result.update(status="recount_needed", action="That pace would have reached the target by now. Count again to check.")
            else:
                result.update(status="estimated", estimated_at=estimate.isoformat(), days_from_latest_count=days_to_target)
    return result


async def balances(records: list[dict], language: str) -> dict:
    """Look up the public currency list without sending any player's holdings."""
    reference = await catalogue.fetch("/currency", langs=language)
    rows = reference.pop("data", None)
    if not isinstance(rows, list):
        if reference["status"] == "ok":
            reference["status"] = "source_schema_changed"
        rows = []
    currencies = {row["id"]: catalogue.localized(row.get("name"), language) for row in rows
                  if isinstance(row, dict) and isinstance(row.get("id"), str)}
    counted = [{**r, "name": currencies.get(r["item_id"])} for r in records
               if r["item_id"].startswith("currency.") and catalogue.PUBLIC_ITEM.fullmatch(r["item_id"])]
    seen = {r["item_id"] for r in counted}
    return {"source": "player-recorded balances", "balances": counted, "reference": reference,
            **({} if counted else {"next": "No balance is saved for this planet. Ask what the wallet shows. To earn Dough, use plan_earn_dough."}),
            "uncounted_currencies": [{"item_id": key, "name": name} for key, name in currencies.items() if key not in seen],
            "coverage": "Each balance is the amount the player counted at its observation time. "
                        "A currency without a recorded count has an unknown balance."}


async def house_outlook(counts: list[dict], language: str) -> dict:
    """What each larger house costs and when the saved pace would reach its price."""
    table = await catalogue.fetch("/datasets/upgrades", langs="eng" if language == "eng" else f"{language},eng")
    rows = []
    for row in decorating.houses(table.get("data"), language) if table["status"] == "ok" else []:
        if len(row["cost"]) != 1 or type(price := row["cost"][0]["quantity"]) is not int:
            continue
        pace = dough_outlook(counts, target=price)
        rows.append({"house": row["house"], "dough": price, "home_rating": row["home_rating"], "status": pace["status"],
                     **{key: pace[key] for key in ("missing_dough", "estimated_at") if key in pace}})
    return {"houses": rows, "house_note": decorating.HOUSE_NOTE, "houses_url": catalogue.SOURCE + "/data/upgrades"} if rows else {}


async def recorded_wallet(records: list[dict], counts: list[dict], language: str, target: int | None) -> dict:
    """Keep the displayed Dough balance and dated outlook on the same saved history."""
    latest = [row for row in records if row["item_id"] != DOUGH] + counts[:1]
    funds, houses = await asyncio.gather(balances(sorted(latest, key=lambda row: row["item_id"]), language),
                                         house_outlook(counts, language))
    return {**funds, "dough_counts": counts, "dough_outlook": dough_outlook(counts, target=target), **houses}


def seed_budget(known_cost: int, total: int | None, available: int | None, records: list[dict], *,
                future_counts: list[dict] | None = None) -> dict:
    """An incomplete list can prove a shortfall but cannot establish full affordability."""
    observed_at = None
    source = "supplied for this trip"
    if available is None:
        dough = next((r for r in records if r["item_id"] == DOUGH), None)
        if dough is None:
            result = {"status": "balance_unknown", "currency_id": DOUGH}
            if later := [row for row in future_counts or [] if row["item_id"] == DOUGH]:
                result["future_counts"] = later
                result["action"] = "Your saved Dough count is dated after this plan. Check its time or give a budget for this trip."
            return result
        available, observed_at = dough["quantity"], dough["observed_at"]
        source = "screenshot" if dough.get("source") == "screenshot" else "player-recorded balance"
    short = max(0, known_cost - available)
    status = "short_at_reference_prices" if short else "incomplete_prices" if total is None else "covers_reference_total"
    return {"status": status, "currency_id": DOUGH, "available_dough": available, "source": source, "observed_at": observed_at,
            "short_by_at_least_dough": short, "estimated_remaining_dough": available - total if total is not None and not short else None}
