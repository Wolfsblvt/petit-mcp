"""Use player-counted game currency for a dated wallet and seed shopping estimates."""

from . import catalogue

DOUGH = "currency.200002"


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
