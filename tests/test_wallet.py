"""Verify that seed budgets retain the source and uncertainty of game-currency counts."""

from datetime import UTC, datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import server, transfer, wallet
from petit_mcp.harvest import HarvestStack
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal
from petit_mcp.seed_shopping import Order

HOUSES = {"sections": [{"id": "my-house", "rows": [
    {"house": {"eng": "Small Cottage"}, "cost": [{"name": {"eng": "Dough"}, "qty": 150}]},
    {"house": {"eng": "Charming Cottage"}, "unlock": {"eng": "Reach a Home Rating of 350"}, "cost": [{"name": {"eng": "Dough"}, "qty": 400}]}]}]}


class PlayerWallet(unittest.IsolatedAsyncioTestCase):
    async def test_history_reaches_wallet_and_seed_plan_and_survives_transfer(self):
        role = PlanetRole(uid="42", server="garden")
        planet = role.model_dump()
        latest = datetime.now(UTC) - timedelta(minutes=5)
        first = latest - timedelta(days=2)
        too_close = latest - timedelta(minutes=3)
        table = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Wheat"}, "seed_price": 300}]}]}
        tables = {"/currency": [{"id": wallet.DOUGH, "name": {"eng": "Dough"}}], "/datasets/crop-grades": table,
                  "/datasets/upgrades": HOUSES,
                  "/datasets/shops": {"sections": [{"id": "seed-shelf", "rows": [
                      {"item": [{"ref": "seed.wheat", "name": {"eng": "Wheat Seeds"}}],
                       "price": 2, "currency": {"eng": "Dough"}}]}]}}
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "source"
            with patch("petit_mcp.server.private_dir", return_value=source), \
                    patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"data": tables[path], "status": "ok"}):
                crops = {"Wheat": 1}
                server.record_bag_counts(**planet, counts={wallet.DOUGH: 100, "crop.1": 4}, observed_at=first)
                self.assertEqual(transfer.player_packet(source, readings_only=False)[0]["format"], "petit-player-v21")
                server.record_bag_counts(**planet, counts={wallet.DOUGH: 200, "crop.1": 9}, observed_at=latest)
                server.record_bag_counts(**planet, counts={wallet.DOUGH: 190, "crop.1": 6}, observed_at=too_close)
                result = await server.get_recorded_wallet(**planet, target_dough=300)
                outlook = result["dough_outlook"]
                self.assertEqual([row["quantity"] for row in result["dough_counts"]], [200, 190, 100])
                self.assertEqual(outlook["earlier_count"]["quantity"], 100)
                self.assertEqual(outlook["net_dough_per_day"], 50)
                self.assertEqual(datetime.fromisoformat(outlook["estimated_at"]), latest + timedelta(days=2))
                small, large = result["houses"]
                self.assertEqual((small["house"], small["status"]), ("Small Cottage", "covered_at_last_count"))
                self.assertEqual((large["dough"], large["home_rating"], large["missing_dough"]), (400, 350, 200))
                self.assertEqual(datetime.fromisoformat(large["estimated_at"]), latest + timedelta(days=4))
                seeds = await server.plan_seed_shopping(crops, planet=role)
                self.assertEqual(seeds["budget"]["dough_outlook"], outlook)
                trip = await server.plan_seed_shopping(crops, planet=role, available_dough=0)
                self.assertNotIn("dough_outlook", trip["budget"])
                self.assertEqual([row["quantity"] for row in server.journal().ingredient_counts(**planet)], [9, 200])
                backup = root / "player.json"
                transfer.export_player(source, backup)
                self.assertEqual(transfer.player_packet(source, readings_only=False)[0]["format"], "petit-player-v34")
                self.assertNotIn("dough_history", transfer.player_packet(source, readings_only=True)[0])
                transfer.restore_player(backup, root / "restored")
                with patch("petit_mcp.server.private_dir", return_value=root / "restored"):
                    self.assertEqual(server.journal().dough_counts(**planet), result["dough_counts"])
                    server.record_ingredient_count(**planet, item_id=wallet.DOUGH, quantity=90, observed_at=first)
                    self.assertEqual(server.journal().dough_counts(**planet)[-1]["quantity"], 90)
                    server.forget_ingredient_count(**planet, item_id=wallet.DOUGH, observed_at=latest)
                    self.assertEqual(server.journal().ingredient_counts(**planet)[-1]["quantity"], 190)
                    self.assertEqual(len(server.journal().dough_counts(**planet)), 2)

    def test_outlook_uses_elapsed_time_and_never_promises_a_date_for_flat_or_falling_balances(self):
        now = datetime(2026, 12, 28, 12, tzinfo=UTC)
        def count(quantity, age):
            return {"quantity": quantity, "observed_at": (now - age).isoformat()}

        latest = count(100, timedelta())
        minute = count(99, timedelta(minutes=1))
        self.assertEqual(wallet.dough_outlook([latest], at=now)["status"], "need_two_counts")
        self.assertEqual(wallet.dough_outlook([latest, minute], at=now)["status"], "counts_too_close")
        for earlier, status in [(100, "flat"), (200, "shrinking")]:
            outlook = wallet.dough_outlook([latest, count(earlier, timedelta(days=1))], missing=20, at=now)
            self.assertEqual(outlook["status"], status)
            self.assertNotIn("estimated_at", outlook)
        outlook = wallet.dough_outlook([latest, count(20, timedelta(days=1, hours=12))], missing=81, at=now)
        self.assertEqual(outlook["days_from_latest_count"], 2)

    def test_taking_back_a_bag_change_preserves_a_correction_to_its_earlier_dough_count(self):
        role = ("42", "garden")
        previous = datetime.now(UTC) - timedelta(days=2)
        change = uuid4()
        with TemporaryDirectory() as tmp:
            journal = Journal(Path(tmp) / "companion.sqlite3")
            journal.record_ingredient(*role, wallet.DOUGH, 100, previous)
            journal.change_bag(*role, change, "dough spent", [{"item_id": wallet.DOUGH, "name": "Dough", "net": -10}], [])
            self.assertEqual([row["quantity"] for row in journal.dough_counts(*role)], [90, 100])
            journal.record_ingredient(*role, wallet.DOUGH, 110, previous)
            self.assertEqual(journal.take_back_bag_change(*role, change)["status"], "nothing_taken_back")
            self.assertEqual([row["quantity"] for row in journal.dough_counts(*role)], [90, 110])

    async def test_future_balance_cannot_fund_the_seed_order_or_trigger_a_sale(self):
        role = PlanetRole(uid="42", server="garden")
        order = Order(crops={"Wheat": 3})
        table = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Wheat"}, "seed_price": 2}]}]}
        later = datetime.now(UTC) + timedelta(seconds=90)
        with TemporaryDirectory() as tmp, patch("petit_mcp.server.private_dir", return_value=Path(tmp)), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"data": table, "status": "ok"}):
            server.record_bag_counts(**role.model_dump(), counts={wallet.DOUGH: 2}, observed_at=later)
            direct = await server.plan_seed_shopping(order.crops, planet=role)
            visit = await server.what_should_i_do_next(**role.model_dump(), seed_order=order)
            override = await server.plan_seed_shopping(order.crops, planet=role, available_dough=0)
            self.assertEqual(server.dated_ingredient_counts(**role.model_dump())["counts"][0]["quantity"], 2)

        budget = direct["budget"]
        self.assertEqual(budget["status"], "balance_unknown")
        self.assertEqual(budget, visit["seed_plan"]["budget"])
        self.assertEqual(budget["future_counts"][0]["item_id"], wallet.DOUGH)
        self.assertNotIn("short_by_at_least_dough", budget)
        self.assertNotIn("after_sale", visit["seed_plan"])
        self.assertEqual(direct["single_change_options"], [])
        self.assertIn("Dough", visit["recommendations"][0]["action"])
        self.assertEqual(override["budget"]["short_by_at_least_dough"], 6)
        self.assertNotIn("future_counts", override["budget"])

    async def test_saved_zero_dated_funds_and_session_budget(self):
        date = datetime(2026, 3, 5, tzinfo=UTC)
        first, second = (PlanetRole(uid="42", server=region) for region in ("one", "two"))
        currencies = [{"id": wallet.DOUGH, "name": {"eng": "Dough"}}, {"id": "currency.200005", "name": {"eng": "Omni-Voucher"}}]
        crops = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Wheat"}, "seed_price": 2}]}]}
        tables = {"/currency": currencies, "/datasets/crop-grades": crops, "/datasets/upgrades": HOUSES,
                  "/datasets/shops": {"sections": [{"id": "seed-shelf", "rows": [
                      {"item": [{"ref": "seed.wheat", "name": {"eng": "Wheat Seeds"}}],
                       "price": 2, "currency": {"eng": "Dough"}}]}]}}
        with TemporaryDirectory() as tmp, patch("petit_mcp.server.private_dir", return_value=Path(tmp)), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"data": tables[path], "status": "ok"}) as fetch:
            server.record_bag_counts(**first.model_dump(), counts={wallet.DOUGH: 0, "crop.1": 10}, observed_at=date)
            server.record_bag_counts(**second.model_dump(), counts={wallet.DOUGH: 12}, observed_at=date)
            funds = await server.get_recorded_wallet(**first.model_dump())
            self.assertEqual([(r["name"], r["quantity"]) for r in funds["balances"]], [("Dough", 0)])
            self.assertEqual([(row["dough"], row["status"]) for row in funds["houses"]], [(150, "need_two_counts"), (400, "need_two_counts")])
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

    async def test_seed_order_uses_only_priced_surplus_without_changing_the_wallet(self):
        shop = {"status": "ok", "visit": "one", "observed_at": "2026-03-01T10:00:00Z", "crop_period_expired": False,
                "facts": {"crop_refresh_end_unix": 4102444800, "crops": [{"id": 1, "name": "Wheat", "unit_price": 5}]}}
        board = {"visit": "one", "observed_at": "2026-03-01T10:01:00Z", "facts": {"entries": [
            {"id": 1, "name": "Wheat", "unit_price": 9, "stale_period": False, "visit_code": "Garden"}]}}
        markets = {"shop": shop, "crop_list": board, "seed_list": {}}
        rows = [{"crop": {"eng": "Rice"}, "seed_price": 4, "limit": 6},
                {"item": [{"ref": "crop.1", "name": {"eng": "Wheat"}}], "grade": {"eng": "Regular"}}]
        data = {"sections": [{"id": "crops", "rows": rows}]}
        role = {"uid": "42", "server": "test"}
        with TemporaryDirectory() as tmp, patch("petit_mcp.server.private_dir", return_value=Path(tmp)), \
                patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": markets[kind]), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"data": data, "status": "ok"}):
            server.record_bag_counts(**role, counts={wallet.DOUGH: 2, "crop.1": 5})

            async def visit(crops, available=None, reserve=2):
                order = Order(crops=crops, available_dough=available)
                return await server.what_should_i_do_next(**role, seed_order=order, keep_in_bag={"crop.1": reserve})

            plan = await visit({"Rice": 3})
            self.assertIn("no planet ID", plan["market_scope"])
            seeds = plan["seed_plan"]
            self.assertEqual(seeds["budget"]["available_dough"], 2)
            sale = seeds["after_sale"]
            self.assertEqual((sale["projected_proceeds_dough"], sale["estimated_remaining_dough"]), (27, 17))
            option = sale["one_stack_option"]
            self.assertEqual((option["quantity"], option["visit_code"], option["proceeds_dough"]), (2, None, 10))
            self.assertIn("2 × Wheat at home", plan["recommendations"][0]["action"])
            self.assertFalse(any(row.get("market_status") == "compared" for row in plan["recommendations"]))
            self.assertIn("bag", seeds["whole_harvest_alternative"]["source"])
            travel = (await visit({"Rice": 4}))["seed_plan"]["after_sale"]["one_stack_option"]
            self.assertEqual((travel["quantity"], travel["visit_code"]), (2, "Garden"))
            gap = (await visit({"Rice": 4}, 0, reserve=4))["seed_plan"]["after_sale"]
            self.assertEqual(gap["short_by_dough"], 7)
            self.assertNotIn("one_stack_option", gap)
            self.assertIsNone(gap["estimated_remaining_dough"])
            self.assertNotIn("after_sale", (await visit({"Rice": 4}, reserve=5))["seed_plan"])
            self.assertNotIn("after_sale", (await visit({"Rice": 3, "Mystery": 1}))["seed_plan"])
            self.assertNotIn("after_sale", (await visit({"Rice": 4}, 16))["seed_plan"])
            excessive = await visit({"Rice": 7})
            self.assertIn("purchase limits", excessive["recommendations"][0]["action"])
            self.assertNotIn("to_cover_gap", excessive["seed_plan"])
            self.assertNotIn("after_sale", excessive["seed_plan"])
            self.assertIn("whole_harvest_alternative", excessive["seed_plan"])
            self.assertFalse(any(row.get("market_status") == "compared" for row in excessive["recommendations"]))
            # One stack can be named either way in a private assistant conversation.
            for rice in (3, 4, 7):
                seeds = Order(crops={"Rice": rice}, available_dough=2)
                one = await server.what_should_i_do_next(seed_order=seeds, crop="Wheat", quantity=5)
                stack = await server.what_should_i_do_next(seed_order=seeds, harvest=[HarvestStack(crop="Wheat", quantity=5)])
                self.assertEqual(one["recommendations"], stack["recommendations"])
                self.assertEqual(one["seed_plan"], stack["seed_plan"])
                self.assertEqual(one["harvest_comparison"], stack["harvest_comparison"])
            shop["facts"]["crops"].append({"id": 2, "name": "Corn", "unit_price": 3})
            board["facts"]["entries"].append({"id": 2, "name": "Corn", "unit_price": 7,
                                              "stale_period": False, "visit_code": "Hill"})
            stacks = [HarvestStack(crop="Wheat", quantity=2), HarvestStack(crop="Corn", quantity=6)]
            order = Order(crops={"Rice": 4}, available_dough=0)
            combined = await server.what_should_i_do_next(seed_order=order, harvest=stacks)
            self.assertEqual(combined["seed_plan"]["after_sale"]["visit_code"], "Hill")
            target = combined["seed_plan"]["to_cover_gap"]
            self.assertEqual((target["visit_code"], target["units"]), ("Garden", 2))
            backup = target["backup_buyer"]
            self.assertEqual((backup["visit_code"], backup["units"], backup["proceeds_dough"]), ("Hill", 3, 21))
            self.assertEqual([(line["crop"], line["quantity"]) for line in backup["lines"]], [("Corn", 3)])
            self.assertIn("buyer Garden", combined["recommendations"][0]["action"])
            self.assertEqual(combined["seed_plan"]["whole_harvest_alternative"]["visit_code"], "Hill")
            self.assertNotIn("Hill", str(combined["recommendations"]))
            direct = await server.what_should_i_do_next(harvest=stacks, target_dough=16)
            self.assertEqual(direct["harvest_comparison"]["target_sale"], target)
            self.assertEqual(direct["harvest_comparison"]["whole_harvest_alternative"]["visit_code"], "Hill")
            self.assertEqual(direct["recommendations"][0]["visit_code"], "Garden")
            self.assertNotIn("Hill", str(direct["recommendations"]))
            home = await server.what_should_i_do_next(crop="Wheat", quantity=5, target_dough=10)
            self.assertIsNone(home["recommendations"][0]["visit_code"])
            self.assertIn("2 × Wheat at home", home["recommendations"][0]["action"])
            with self.assertRaises(ValueError):
                await server.what_should_i_do_next(target_dough=10)
            with self.assertRaises(ValueError):
                await server.what_should_i_do_next(seed_order=order, harvest=stacks, target_dough=10)
            # A missing stack does not erase the confirmed units or invent a whole-harvest price.
            stacks.append(HarvestStack(crop="Mystery", quantity=1))
            partial = await server.what_should_i_do_next(seed_order=order, harvest=stacks)
            self.assertNotIn("after_sale", partial["seed_plan"])
            self.assertEqual(partial["seed_plan"]["to_cover_gap"], {
                **target, "home_alternative": {**target["home_alternative"], "unpriced_crops": ["Mystery"]}})
            self.assertEqual(partial["seed_plan"]["whole_harvest_alternative"]["unpriced_crops"], ["Mystery"])
            shop["crop_period_expired"] = True
            stale = (await visit({"Rice": 3}))["seed_plan"]
            self.assertNotIn("after_sale", stale)
            self.assertEqual(stale["budget"]["available_dough"], 2)
