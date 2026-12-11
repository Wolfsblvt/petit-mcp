"""Verify that seed budgets retain the source and uncertainty of game-currency counts."""

from datetime import UTC, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server, wallet
from petit_mcp.ingredients import PlanetRole


class PlayerWallet(unittest.IsolatedAsyncioTestCase):
    async def test_saved_zero_dated_funds_and_session_budget(self):
        date = datetime(2026, 3, 5, tzinfo=UTC)
        first, second = (PlanetRole(uid="42", server=region) for region in ("one", "two"))
        currencies = [{"id": wallet.DOUGH, "name": {"eng": "Dough"}}, {"id": "currency.200005", "name": {"eng": "Omni-Voucher"}}]
        crops = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Wheat"}, "seed_price": 2}]}]}
        tables = {"/currency": currencies, "/datasets/crop-grades": crops}
        with TemporaryDirectory() as tmp, patch("petit_mcp.server.private_dir", return_value=Path(tmp)), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"data": tables[path], "status": "ok"}) as fetch:
            server.record_bag_counts(**first.model_dump(), counts={wallet.DOUGH: 0, "crop.1": 10}, observed_at=date)
            server.record_bag_counts(**second.model_dump(), counts={wallet.DOUGH: 12}, observed_at=date)
            funds = await server.get_recorded_wallet(**first.model_dump())
            self.assertEqual([(r["name"], r["quantity"]) for r in funds["balances"]], [("Dough", 0)])
            self.assertEqual(funds["uncounted_currencies"], [{"item_id": "currency.200005", "name": "Omni-Voucher"}])
            short = (await server.plan_seed_shopping({"Wheat": 3, "Mystery": 1}, planet=first))["budget"]
            self.assertEqual((short["status"], short["short_by_at_least_dough"]), ("short_at_reference_prices", 6))
            self.assertEqual(short["observed_at"], date.isoformat(timespec="microseconds"))
            partial = (await server.plan_seed_shopping({"Wheat": 3, "Mystery": 1}, planet=second))["budget"]
            self.assertEqual(partial["status"], "incomplete_prices")
            self.assertIsNone(partial["estimated_remaining_dough"])
            exact = (await server.plan_seed_shopping({"Wheat": 3}, planet=second))["budget"]
            self.assertEqual((exact["status"], exact["estimated_remaining_dough"]), ("covers_reference_total", 6))
            override = (await server.plan_seed_shopping({"Wheat": 3}, available_dough=6, planet=first))["budget"]
            self.assertEqual((override["source"], override["estimated_remaining_dough"]), ("supplied for this trip", 0))
            self.assertEqual((await server.get_recorded_wallet(**first.model_dump()))["balances"][0]["quantity"], 0)
            self.assertEqual((await server.plan_seed_shopping({"Wheat": 3}))["budget"]["status"], "balance_unknown")
            self.assertTrue(all(call.kwargs == {"langs": "eng"} for call in fetch.await_args_list))

    async def test_unavailable_catalogue_preserves_count_and_time(self):
        count = {"item_id": wallet.DOUGH, "quantity": 3, "observed_at": "2026-03-05T00:00:00Z"}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            funds = await wallet.balances([count], "eng")
        self.assertEqual(funds["balances"], [{**count, "name": None}])
        self.assertEqual(funds["reference"]["status"], "rate_limited")
