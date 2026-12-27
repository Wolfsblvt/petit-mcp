"""Use prices from one visit to price several stacks without inventing a buyer."""

from datetime import UTC, datetime, timedelta
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import play, server
from petit_mcp.harvest import HarvestStack, harvest_sale, recorded_sale
from petit_mcp.market import SaleTravel, watch_result


class HarvestSales(unittest.TestCase):
    def setUp(self):
        self.shop = {"visit": "same-read", "observed_at": "2026-03-01T12:00:00Z", "crop_period_expired": False,
                     "facts": {"crop_refresh_end_unix": 1772409600, "crops": [
                         {"id": 1, "name": "Wheat", "unit_price": 5}, {"id": 2, "name": "Corn", "unit_price": 10}]}}
        self.board = {"visit": "same-read", "observed_at": "2026-03-01T12:01:00Z", "facts": {"entries": []}}
        self.offer("Garden", 1, 8)
        self.offer("Garden", 2, 9)
        self.offer("Hill", 2, 15)
        self.offer("Hill", 1, 7)
        self.offer("Old", 1, 1000, stale=True)
        self.offer(None, 1, 2000)

    def offer(self, code, item_id, price, *, stale=False, name=None):
        self.board["facts"]["entries"].append({"id": item_id, "name": name, "unit_price": price,
                                              "visit_code": code, "stale_period": stale})

    def plan(self, *stacks):
        return harvest_sale(self.shop, self.board, [HarvestStack(crop=k, quantity=v) for k, v in stacks], 5)

    def test_future_market_observations_cannot_price_a_sale_or_trigger_a_watch(self):
        self.shop["facts"]["crop_refresh_end_unix"] = 4102444800
        self.board["facts"]["board_refresh_end_unix"] = 4102444700
        later = (datetime.now(UTC) + timedelta(seconds=90)).isoformat()
        self.board["observed_at"] = later
        watch = {"crop": "Wheat", "minimum_unit_bid": 6}
        self.assertEqual(watch_result(watch, self.shop, self.board)["status"], "needs_board_read")
        comparison = server.buyer_comparison(self.shop, self.board, "Wheat", 2, 5)
        self.assertEqual(comparison["home_estimate"]["proceeds"], 10)
        self.assertNotIn("alternatives", comparison)
        self.assertEqual(self.plan(("Wheat", 2))["status"], "needs_fresh_prices")
        self.shop["observed_at"] = later
        self.assertEqual(watch_result(watch, self.shop, self.board)["status"], "needs_fresh_prices")
        self.assertNotIn("home_estimate", server.buyer_comparison(self.shop, self.board, "Wheat", 2, 5))

    def test_board_expiry_keeps_home_available_and_outdated_buyers_out_of_alerts(self):
        self.shop["facts"]["crop_refresh_end_unix"] = 4102444800
        self.board["facts"].update(board_refresh_end_unix=4102444700, filter_item_id="1")
        self.assertEqual(self.plan(("Wheat", 2))["period_ends_unix"], 4102444700)
        self.board["facts"]["board_refresh_end_unix"] = 1
        self.assertEqual(self.plan(("Wheat", 2))["status"], "needs_fresh_prices")
        watch = watch_result({"crop": "Wheat", "minimum_unit_bid": 6}, self.shop, self.board)
        self.assertEqual(watch["location"], "home")
        self.assertFalse(watch["board_compared"])
        with patch("petit_mcp.server.get_market_observation", side_effect=[self.shop, self.board]):
            comparison = server.find_crop_buyers("Wheat", 2)
        self.assertEqual(comparison["status"], "needs_fresh_prices")
        self.assertEqual(comparison["home_estimate"], {
            "crop": "Wheat", "item_id": "1", "quantity": 2, "unit_bid": 5, "proceeds": 10,
            "currency": "Dough", "source": "Starmigo home shop", "observed_at": self.shop["observed_at"],
            "period_ends_unix": 4102444800,
        })
        self.assertNotIn("alternatives", comparison)
        alone = harvest_sale(self.shop, self.board, [HarvestStack(crop="Wheat", quantity=2)], 1, travel=SaleTravel(home_only=True))
        self.assertEqual(alone["home"]["total_proceeds"], 10)

    def test_unmatched_board_preserves_only_a_current_unambiguous_home_price(self):
        self.shop["facts"]["crop_refresh_end_unix"] = 4102444800
        self.board["visit"] = "earlier"
        self.shop["facts"]["crops"][0]["unit_price"] = 0
        result = server.buyer_comparison(self.shop, self.board, "Wheat", 2, 5)
        self.assertEqual(result["status"], "needs_joint_refresh")
        self.assertEqual(result["home_estimate"]["proceeds"], 0)
        self.shop["facts"]["crops"].append({"id": 7, "name": "Wheat", "unit_price": 25})
        result = server.buyer_comparison(self.shop, self.board, "Wheat", 2, 5)
        self.assertEqual([row["id"] for row in result["home_crop_choices"]], ["1", "7"])
        self.assertNotIn("home_estimate", result)
        self.shop["facts"]["crop_refresh_end_unix"] = 1
        result = server.buyer_comparison(self.shop, self.board, "1", 2, 5)
        self.assertNotIn("home_estimate", result)

    def test_filtered_board_preserves_home_quotes_and_explains_unchecked_crops(self):
        self.board["facts"]["filter_item_id"] = "2"
        self.board["facts"]["entries"] = [row for row in self.board["facts"]["entries"] if row["id"] == 2]
        watch = {"crop": "Wheat", "minimum_unit_bid": 6}
        result = watch_result(watch, self.shop, self.board)
        self.assertEqual((result["status"], result["unit_bid"]), ("needs_board_read", 5))
        self.assertEqual(result["board_filtered_to_item_id"], "2")
        self.assertFalse(result["board_compared"])
        comparison = server.buyer_comparison(self.shop, self.board, "Wheat", 2, 5)
        self.assertEqual(comparison["home_proceeds"], 10)
        self.assertEqual(comparison["board_filtered_to_item_id"], "2")
        self.assertFalse(comparison["board_compared"])
        plan = self.plan(("Wheat", 2), ("Corn", 3))
        self.assertEqual(plan["crops_outside_board_filter"], ["Wheat"])
        self.assertEqual(plan["home"]["total_proceeds"], 40)

        self.board["facts"]["filter_item_id"] = "0"
        self.assertEqual(watch_result(watch, self.shop, self.board)["status"], "below_target")
        self.board["facts"]["filter_item_id"] = "2"
        self.offer("Garden", 1, 8)
        checked = watch_result(watch, self.shop, self.board)
        self.assertEqual((checked["status"], checked["unit_bid"]), ("target_met", 8))
        self.assertNotIn("board_filtered_to_item_id", checked)

        self.board["facts"]["filter_item_id"] = "042"
        self.shop["facts"]["crops"].append({"id": "042", "name": "Premium Wheat", "unit_price": 12})
        exact_grade = watch_result({"crop": "042", "minimum_unit_bid": 20}, self.shop, self.board)
        self.assertEqual(exact_grade["status"], "below_target")
        self.assertTrue(exact_grade["board_compared"])

    def test_home_and_skipped_buyers_apply_to_sales_and_watches_without_changing_the_board(self):
        stacks = [HarvestStack(crop="Wheat", quantity=6)]
        watch = {"crop": "Wheat", "minimum_unit_bid": 6}
        skipped = SaleTravel(skipped=frozenset({"Garden"}))
        # Uncoded listings are only useful to price watches. Exercise the reachable buyers here.
        self.board["facts"]["entries"] = [row for row in self.board["facts"]["entries"] if row["visit_code"]]
        result = harvest_sale(self.shop, self.board, stacks, 1, target_dough=16, travel=skipped)
        self.assertEqual(result["target_sale"]["visit_code"], "Hill")
        self.assertEqual(watch_result(watch, self.shop, self.board, skipped)["visit_code"], "Hill")
        self.assertEqual(watch_result(watch, self.shop, self.board)["visit_code"], "Garden")
        home = SaleTravel(home_only=True)
        at_home = watch_result(watch, self.shop, self.board, home)
        self.assertEqual((at_home["status"], at_home["unit_bid"]), ("below_target", 5))
        self.assertFalse(at_home["board_compared"])
        alone = harvest_sale(self.shop, {}, stacks, 1, target_dough=16, travel=home)
        self.assertEqual(alone["target_sale"]["units"], 4)
        self.assertIsNone(alone["board_observed_at"])
        self.assertEqual(alone["complete_trips"], [])
        self.offer("Garden", 3, 10, name="Wheat")
        self.assertEqual(harvest_sale(self.shop, self.board, stacks, 1, travel=skipped)["status"], "choose_crop_id")
        self.assertEqual(harvest_sale(self.shop, self.board, stacks, 1, travel=home)["home"]["total_proceeds"], 30)
        self.shop["crop_period_expired"] = True
        self.assertEqual(harvest_sale(self.shop, {}, stacks, 1, travel=home)["status"], "needs_fresh_prices")

    def test_compare_one_real_destination_at_a_time_and_sell_remainder_at_home(self):
        plan = self.plan(("Wheat", 2), ("Corn", 3))
        self.assertEqual(plan["home"]["total_proceeds"], 40)
        hill, garden = plan["complete_trips"]
        self.assertEqual((hill["visit_code"], hill["total_proceeds"], hill["gain_over_home"]), ("Hill", 59, 19))
        self.assertEqual((garden["total_proceeds"], garden["lines"][1]["sell_at"]), (46, "home"))
        self.assertEqual(plan["partial_trips"], [])

    def test_target_uses_the_fewest_units_even_outside_the_top_full_trip(self):
        stacks = [HarvestStack(crop="Wheat", quantity=2), HarvestStack(crop="Corn", quantity=3)]
        self.offer("Orchard", 1, 21)

        def compare(target):
            return harvest_sale(self.shop, self.board, stacks, limit=1, target_dough=target)

        sale = compare(21)
        self.assertEqual(sale["complete_trips"][0]["visit_code"], "Orchard")
        self.assertEqual(sale["target_sale"]["units"], 1)
        home = sale["target_sale"]["home_alternative"]
        self.assertEqual((home["units"], home["proceeds_dough"], home["short_by_dough"]), (3, 30, 0))
        self.assertEqual([(r["crop"], r["quantity"], r["visit_code"]) for r in home["lines"]], [("Corn", 3, None)])
        self.assertNotIn("home_alternative", compare(10)["target_sale"])
        self.assertIsNone(compare(10)["target_sale"]["visit_code"])
        # Hill pays 15 for Corn against 10 at home, while Orchard pays more for the whole lot.
        target = compare(43)["target_sale"]
        self.assertEqual((target["visit_code"], target["units"], target["proceeds_dough"]), ("Hill", 3, 45))
        self.assertEqual(target["home_alternative"]["short_by_dough"], 3)
        self.assertEqual([line["crop"] for line in target["lines"]], ["Corn"])
        self.assertEqual([(r["crop"], r["quantity"]) for r in target["unsold_priced_stacks"]], [("Wheat", 2)])
        mixed = compare(60)["target_sale"]
        self.assertEqual([(r["crop"], r["quantity"]) for r in mixed["unsold_priced_stacks"]], [("Corn", 1)])
        self.assertEqual([(r["quantity"], r["visit_code"]) for r in mixed["lines"]], [(2, "Orchard"), (2, None)])
        self.assertEqual(compare(75)["target_sale"]["short_by_dough"], 3)
        stacks.append(HarvestStack(crop="Missing", quantity=4))
        partial = compare(40)
        self.assertFalse(partial["complete_trips"])
        self.assertEqual(partial["target_sale"]["units"], 2)
        self.assertEqual(partial["target_sale"]["home_alternative"]["unpriced_crops"], ["Missing"])

    def test_backup_is_the_best_sale_without_the_chosen_buyer_before_limiting_trips(self):
        wheat = [HarvestStack(crop="Wheat", quantity=3)]

        def compare(amount):
            return harvest_sale(self.shop, self.board, wheat, 1, target_dough=amount)["target_sale"]

        self.assertNotIn("backup_buyer", compare(5))  # home wins
        self.assertNotIn("backup_buyer", compare(8))  # Hill ties home on units
        self.assertNotIn("backup_buyer", compare(15))  # Hill still needs three
        self.assertEqual(compare(14)["backup_buyer"]["visit_code"], "Hill")
        # A late, better offer displaces the old winner. None of the three plans share proceeds.
        self.offer("Orchard", 1, 25)
        best = compare(25)
        self.assertEqual((best["visit_code"], best["units"]), ("Orchard", 1))
        backup = best["backup_buyer"]
        self.assertEqual((backup["visit_code"], backup["units"], backup["short_by_dough"]), ("Garden", 3, 1))
        self.assertEqual(best["home_alternative"]["short_by_dough"], 10)
        self.offer("Garden", 1, 40)
        self.assertEqual(compare(25)["backup_buyer"]["visit_code"], "Hill")

    def test_buyer_only_crop_does_not_invent_a_home_bid(self):
        self.offer("Garden", 3, 11, name="Turnip")
        sale = harvest_sale(self.shop, self.board, [HarvestStack(crop="Turnip", quantity=2)], 1, target_dough=10)
        home = sale["target_sale"]["home_alternative"]
        self.assertEqual((home["lines"], home["short_by_dough"], home["unpriced_crops"]), ([], 10, ["Turnip"]))
        self.assertIn("No confirmed positive home bids", " ".join(play.harvest_lines(sale)))

    def test_board_only_or_unobserved_stacks_make_unknowns_visible(self):
        self.offer("Garden", 3, 11, name="Turnip")
        known = self.plan(("Turnip", 3), ("Wheat", 2))
        self.assertIsNone(known["home"]["total_proceeds"])
        self.assertIsNone(known["complete_trips"][0]["gain_over_home"])
        self.assertEqual(known["complete_trips"][0]["total_proceeds"], 49)
        self.assertEqual(known["partial_trips"][0]["known_proceeds"], 14)
        incomplete = self.plan(("Turnip", 3), ("Unknown", 2))
        self.assertEqual(incomplete["complete_trips"], [])
        self.assertIsNone(incomplete["partial_trips"][0]["total_proceeds"])
        self.assertEqual(incomplete["partial_trips"][0]["unpriced_stacks"], 1)

    def test_conflicting_home_rows_do_not_set_proceeds_or_trigger_a_price_watch(self):
        self.shop["facts"]["crops"].append({"id": 1, "name": "Wheat", "unit_price": 99})
        plan = self.plan(("Wheat", 2))
        self.assertIsNone(plan["home"]["total_proceeds"])
        self.assertEqual(plan["home"]["lines"][0]["conflicting_home_bids"], [5, 99])
        self.assertIsNone(plan["complete_trips"][0]["gain_over_home"])
        result = watch_result({"crop": "Wheat", "minimum_unit_bid": 50}, self.shop, {})
        self.assertEqual(result["status"], "needs_bid_confirmation")
        self.assertEqual(result["observed_at"], self.shop["observed_at"])

    def test_require_one_identity_and_one_consistent_price_per_destination(self):
        self.assertEqual(self.plan(("Wheat", 1), ("1", 1))["status"], "duplicate_crop")
        self.offer("Confused", 4, 90, name="Wheat")
        self.assertEqual(self.plan(("Wheat", 1))["status"], "choose_crop_id")
        self.offer("Hill", 1, 300)
        plan = self.plan(("1", 2), ("Corn", 3))
        hill = plan["complete_trips"][0]
        self.assertEqual((hill["visit_code"], hill["total_proceeds"]), ("Hill", 55))
        self.assertTrue(hill["lines"][0]["conflicting_visit_bids"])
        self.shop["crop_period_expired"] = True
        self.assertEqual(self.plan(("Corn", 1))["status"], "needs_fresh_prices")
        self.board["visit"] = "different"
        self.assertEqual(self.plan(("Corn", 1))["status"], "needs_joint_refresh")

    def test_backup_watch_bid_must_beat_home_and_meet_the_same_target(self):
        def watch(target):
            return watch_result({"crop": "Wheat", "minimum_unit_bid": target}, self.shop, self.board)

        # A visible top price without a code still needs a reachable alternative.
        anonymous = watch(7)
        self.assertIsNone(anonymous["visit_code"])
        self.assertEqual(anonymous["backup_buyer"], {"visit_code": "Garden", "unit_bid": 8})
        self.board["facts"]["entries"] = []
        self.offer("Garden", 1, 21)
        self.offer(" Garden ", 1, 21)
        self.offer("Disputed", 1, 25)
        self.offer("Disputed", 1, None)
        self.offer("Above", 2, 99)
        self.offer("Hill", 1, 17)
        self.offer("Elsewhere", 1, 50, stale=True)
        hit = watch(17)
        self.assertEqual((hit["visit_code"], hit["unit_bid"], hit["home_unit_bid"]), ("Garden", 21, 5))
        self.assertEqual(hit["home_observed_at"], self.shop["observed_at"])
        self.assertEqual(hit["backup_buyer"], {"visit_code": "Hill", "unit_bid": 17})
        self.assertNotIn("backup_buyer", watch(18))
        self.shop["facts"]["crops"][0]["unit_price"] = 17
        self.assertNotIn("backup_buyer", watch(16))
        self.shop["crop_period_expired"] = True
        self.assertNotIn("visit_code", watch(17))
        self.assertNotIn("backup_buyer", watch(17))

    def test_incomplete_duplicate_cannot_confirm_a_sale_or_trigger_a_watch(self):
        self.board["facts"]["entries"] = []
        self.offer("Garden", 1, 21)
        self.offer("Garden ", 1, None)
        self.offer("Hill", 1, 8)
        self.shop["facts"]["crops"].append({"id": 1, "name": "Wheat", "unit_price": None})
        plan = self.plan(("Wheat", 2))
        self.assertIsNone(plan["home"]["total_proceeds"])
        self.assertEqual([(t["visit_code"], t["total_proceeds"]) for t in plan["complete_trips"]], [("Hill", 16)])
        watch = watch_result({"crop": "Wheat", "minimum_unit_bid": 20}, self.shop, self.board)
        self.assertEqual(watch["status"], "needs_bid_confirmation")
        self.assertEqual(watch["conflicting_visit_bids"], {"Garden": [21]})


class RecordedHarvest(unittest.IsolatedAsyncioTestCase):
    async def test_partial_refresh_prices_reserved_surplus_at_home_without_an_older_buyer(self):
        role = {"uid": "42", "server": "garden"}
        counted = datetime.fromisoformat("2026-03-01T10:00:00Z")
        shop = {"status": "ok", "visit": "new", "observed_at": "2026-03-01T10:15:00Z", "crop_period_expired": False,
                "facts": {"crop_refresh_end_unix": 4102444800,
                          "crops": [{"id": 1, "name": "Wheat", "unit_price": 7}]}}
        board = {"visit": "old", "observed_at": "2026-03-01T09:00:00Z", "facts": {"entries": [
            {"id": 1, "name": "Wheat", "unit_price": 99, "stale_period": False, "visit_code": "OldBuyer"}]}}
        rows = [{"item": [{"ref": "crop.1", "name": {"eng": "Wheat"}}], "grade": {"eng": "Regular"}}]
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": shop if kind == "shop" else board), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": {"sections": [{"rows": rows}]}}):
            server.record_bag_counts(**role, counts={"crop.1": 5}, observed_at=counted)
            sale = await server.plan_recorded_harvest_sale(**role, keep={"crop.1": 2}, target_dough=10)
            self.assertEqual(sale["sale"]["status"], "needs_joint_refresh")
            home = sale["home_estimate"]
            self.assertEqual(home["home"]["total_proceeds"], 21)
            self.assertEqual(home["home_observed_at"], shop["observed_at"])
            self.assertEqual(home["period_ends_unix"], 4102444800)
            self.assertIsNone(home["board_observed_at"])
            self.assertEqual(home["complete_trips"], [])
            self.assertEqual(home["target_sale"]["proceeds_dough"], 14)
            self.assertNotIn("OldBuyer", str(sale))

            plan = await server.what_should_i_do_next(**role, keep_in_bag={"crop.1": 2}, target_dough=10)
            move = plan["recommendations"][0]
            self.assertIn("14 Dough", move["reason"])
            self.assertIn("Only home bids", move["reason"])
            self.assertEqual(move["expires_unix"], 4102444800)
            self.assertIsNone(move["visit_code"])
            self.assertNotIn("OldBuyer", str(plan))

            direct = await server.plan_recorded_harvest_sale(**role, home_only=True)
            self.assertNotIn("home_estimate", direct)
            self.assertEqual(direct["sale"]["home"]["total_proceeds"], 35)

            board["visit"] = shop["visit"]
            board["facts"]["board_refresh_end_unix"] = 1
            expired = await server.plan_recorded_harvest_sale(**role, keep={"crop.1": 2})
            self.assertEqual(expired["sale"]["status"], "needs_fresh_prices")
            self.assertEqual(expired["home_estimate"]["home"]["total_proceeds"], 21)
            self.assertNotIn("OldBuyer", str(expired))

    async def test_gift_after_count_prompts_recount_until_corrected_or_counted_again(self):
        role = {"uid": "42", "server": "garden"}
        counted = datetime.fromisoformat("2026-03-01T10:00:00Z")
        gifted = datetime.fromisoformat("2026-03-01T12:15:00+02:00")
        later = datetime.fromisoformat("2026-03-01T10:20:00Z")
        shop = {"status": "ok", "visit": "fixture", "observed_at": counted.isoformat(), "crop_period_expired": False,
                "facts": {"crop_refresh_end_unix": 4102444800, "crops": [
                    {"id": 1, "name": "Wheat", "unit_price": 5}, {"id": 2, "name": "Wheat", "unit_price": 7}]}}
        board = {"visit": "fixture", "observed_at": counted.isoformat(), "facts": {"entries": []}}
        rows = [{"item": [{"ref": key, "name": {"eng": "Wheat"}}], "grade": {"eng": grade}}
                for key, grade in [("crop.1", "Regular"), ("crop.2", "Plump")]]
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": shop if kind == "shop" else board), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": {"sections": [{"rows": rows}]}}):
            server.record_bag_counts(**role, counts={"crop.1": 4, "crop.2": 1}, observed_at=counted)
            server.record_neighbor_visit("42", "hill", "Rose", later, gift="Wheat")
            server.record_neighbor_visit(**role, name="Rose", visited_at=counted, gift="Wheat")
            self.assertNotIn("recount_before_sale", await server.plan_recorded_harvest_sale(**role))
            visit = {**role, "name": "Rose", "visited_at": gifted}
            server.record_neighbor_visit(**visit, gift="wHEat", note="private note")
            server.record_neighbor_visit(**role, name="Rose", visited_at=later)
            sale = await server.plan_recorded_harvest_sale(**role)
            self.assertEqual(sale["sale"]["home"]["total_proceeds"], 27)
            matches = sale["recount_before_sale"]["gift_matches"]
            self.assertEqual([row["grade"] for row in matches], ["Regular", "Plump"])
            self.assertNotIn("private note", str(sale))
            plan = await server.what_should_i_do_next(**role, keep_in_bag={"crop.2": 1})
            self.assertIn("Recount Regular Wheat", plan["recommendations"][0]["action"])
            self.assertIn("gift reported", play.display(plan))
            server.record_neighbor_visit(**visit, gift="Wheat Cake")
            self.assertNotIn("recount_before_sale", await server.plan_recorded_harvest_sale(**role))
            server.record_neighbor_visit(**visit, gift="crop.1")
            check = (await server.plan_recorded_harvest_sale(**role))["recount_before_sale"]
            self.assertEqual([row["item_id"] for row in check["gift_matches"]], ["crop.1"])
            server.record_bag_counts(**role, counts={"crop.1": 3}, observed_at=later)
            self.assertNotIn("recount_before_sale", await server.plan_recorded_harvest_sale(**role))

    async def test_reserve_and_grade_filter_survive_a_shared_display_name(self):
        ids = ["crop.1", "crop.2", "crop.3", "forage.3"]
        rows = [{"item": [{"ref": key, "name": {"eng": "Wheat"}}],
                 "grade": {"eng": "Plump" if key.endswith(".2") else "Regular"}} for key in ids]
        records = [{"item_id": key, "source": "player", "observed_at": "2026-03-01T10:00:00Z", "quantity": qty}
                   for key, qty in [("crop.1", 10), ("crop.2", 7), ("crop.3", 5), ("crop.9", 2), ("item.1", 30)]]
        shop = {"observed_at": "2026-03-01T11:00:00Z", "visit": "fixture", "crop_period_expired": False,
                "facts": {"crop_refresh_end_unix": 4102444800, "crops": [{"id": 1, "name": "Wheat", "unit_price": 7}]}}
        board = {"visit": "fixture", "observed_at": shop["observed_at"], "facts": {"entries": [
            {"id": 1, "name": "Wheat", "unit_price": 9, "stale_period": False, "visit_code": "Garden"}]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": {"sections": [{"rows": rows}]}}) as fetch:
            answer = await recorded_sale(records, shop, board, {"crop.1": 4, "crop.2": 7}, "eng", 5)
        fetch.assert_awaited_once_with("/datasets/crop-grades", langs="eng")
        self.assertEqual([r["status"] for r in answer["stacks"]], ["priced", "reserved", "ambiguous_market_id"])
        self.assertEqual(answer["unmatched_crop_ids"], ["crop.9"])
        self.assertEqual(answer["stacks"][0]["observed_at"], records[0]["observed_at"])
        self.assertEqual(answer["sale"]["home"]["total_proceeds"], 42)
        self.assertEqual(answer["sale"]["complete_trips"][0]["total_proceeds"], 54)

    async def test_no_bag_or_expired_market_skips_public_lookup(self):
        with patch("petit_mcp.catalogue.fetch") as fetch:
            self.assertEqual((await recorded_sale([], {}, {}, {}, "eng", 5))["status"], "no_positive_crop_or_forage_counts")
            row = {"item_id": "crop.1", "quantity": 3, "observed_at": "2026-03-01T10:00:00Z"}
            answer = await recorded_sale([row], {"crop_period_expired": True}, {}, {}, "eng", 5)
            self.assertEqual(answer["status"], "needs_fresh_prices")
            self.assertEqual(answer["stacks"], [{**row, "keep_quantity": 0, "available_to_sell": 3, "status": "unpriced"}])
            self.assertNotIn("sale", answer)
            fetch.assert_not_called()

    async def test_unavailable_grades_preserve_dated_counts_and_reservations_without_a_quote(self):
        shop = {"crop_period_expired": False, "observed_at": "2026-03-01T11:00:00Z"}
        records = [{"item_id": key, "quantity": 5, "observed_at": "2026-03-01T10:00:00Z"}
                   for key in ("crop.1", "forage.1", "item.1")]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": {}}):
            answer = await recorded_sale(records, shop, {}, {"crop.1": 2, "forage.1": 7}, "eng", 5)
        self.assertEqual(answer["status"], "source_schema_changed")
        self.assertNotIn("sale", answer)
        self.assertEqual(answer["stacks"], [
            {**records[0], "keep_quantity": 2, "available_to_sell": 3, "status": "unpriced"},
            {**records[1], "keep_quantity": 5, "available_to_sell": 0, "status": "reserved"},
        ])
