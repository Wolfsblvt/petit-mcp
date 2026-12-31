"""Verify that shopping budgets, dated seed sightings and visit options stay distinct."""

from contextlib import redirect_stdout
from datetime import UTC, datetime, timedelta
from io import StringIO
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import market, play, seed_shopping, server


class SeedShopping(unittest.IsolatedAsyncioTestCase):
    async def test_planting_prices_only_checked_shortages_and_keeps_unknown_stacks_out(self):
        rows = [{"crop": name, "seed_price": price} for name, price in [("Wheat", 2), ("Rice", 3), ("Mint", 8)]]
        table = {"sections": [{"id": "crops", "rows": rows}]}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}) as fetch:
            _, answer = await server.mcp.call_tool("plan_seed_planting", {
                "targets": {"Wheat": 5, "Rice": 1, "Mint": 4, "Peas": 2},
                "seed_counts": {"wheat": 3, "Rice": 0, "Mint": 4}, "available_dough": 10,
            })
            _, covered = await server.mcp.call_tool("plan_seed_planting", {
                "targets": {"Mint": 4, "Peas": 2}, "seed_counts": {"Mint": 4},
            })
        self.assertEqual(answer["purchase_quantities"], {"Wheat": 2, "Rice": 1})
        self.assertEqual([row["seeds_to_buy"] for row in answer["targets"]], [2, 1, 0, None])
        self.assertEqual(answer["shopping"]["estimated_total_dough"], 7)
        self.assertEqual(covered["purchase_quantities"], {})
        self.assertIsNone(covered["shopping"])
        self.assertEqual([call.args[0] for call in fetch.await_args_list], ["/datasets/crop-grades", "/datasets/shops"])

    async def test_the_plan_names_the_shelves_that_sell_each_seed(self):
        seed = lambda name, german=None: {"eng": name, **({"deu": german} if german else {})}
        crops = [{"crop": seed("Wheat", "Weizen"), "seed": [{"name": seed("Wheat Seeds", "Weizensamen")}], "seed_price": 2},
                 {"crop": seed("Moonberry"), "seed": [{"name": seed("Moonberry Seeds")}]}]
        row = {"item": [{"name": seed("Wheat Seeds")}], "price": 2, "currency": seed("Dough")}
        shelves = [{"id": "glenn-crop-seeds", "title": seed("Glenn's Goods: Crop seeds"),
                    "rows": [{**row, "restocks": seed("Always in stock once unlocked")}]},
                   {"id": "glenn-crop-seeds-daily", "title": seed("Glenn's Goods: Daily picks"),
                    "rows": [{**row, "restocks": seed("Daily rotation, 3 a day")}]}]
        tables = {"/datasets/crop-grades": {"sections": [{"id": "crops", "rows": crops}]}, "/datasets/shops": {"sections": shelves}}

        def fetch(path, **_):
            return {"status": "ok", "data": tables[path]} if path in tables else {"status": "unavailable"}

        with patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            plan = await seed_shopping.plan({"Weizen": 2, "Moonberry": 1, "Private crop": 1}, {}, {}, "deu")
            self.assertEqual([(shelf["shelf"], shelf["restocks"], shelf["crops"]) for shelf in plan["sold_at"]], [
                ("Glenn's Goods: Crop seeds", "Always in stock once unlocked", ["Weizen"]),
                ("Glenn's Goods: Daily picks", "Daily rotation, 3 a day", ["Weizen"])])
            self.assertEqual(plan["on_no_published_shelf"], ["Moonberry"])
            del tables["/datasets/shops"]
            alone = await seed_shopping.plan({"Weizen": 2}, {}, {}, "deu")
        self.assertNotIn("sold_at", alone)
        self.assertEqual(alone["estimated_total_dough"], 4)

    async def test_flower_seed_shop_offer_can_join_a_crop_order(self):
        crops = [{"crop": {"eng": "Wheat", "deu": "Weizen"},
                  "seed": [{"name": {"eng": "Wheat Seeds", "deu": "Weizensamen"}}],
                  "seed_price": 2, "limit": 20}]
        shops = [{"id": "glenn-crop-seeds", "title": {"eng": "Glenn's Goods: Crop seeds", "deu": "Glenns Waren"},
                  "rows": [{"item": [{"ref": "seed.flower.001",
                                       "name": {"eng": "Blue Mooncycle Rose Seeds", "deu": "Blaue Mondrose-Samen"}}],
                            "price": 2, "currency": {"eng": "Dough", "deu": "Teig"},
                            "limit": 10, "restocks": {"eng": "Always in stock once unlocked", "deu": "Nach Freischaltung"}}]}]
        tables = {"/datasets/crop-grades": {"sections": [{"id": "crops", "rows": crops}]},
                  "/datasets/shops": {"sections": shops}}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {
                    "status": "ok", "data": tables[path]}):
            _, plan = await server.mcp.call_tool("plan_seed_shopping", {
                "crops": {"Weizen": 3, "Blue Mooncycle Rose Seeds": 2}, "language": "deu", "available_dough": 7})
        self.assertEqual(plan["estimated_total_dough"], 10)
        self.assertEqual(plan["budget"]["short_by_at_least_dough"], 3)
        wheat, flower = plan["seeds"]
        self.assertEqual(flower["seeds"], [{"name": "Blaue Mondrose-Samen"}])
        self.assertEqual((wheat["reference_unit_price_dough"], wheat["crop"]), (2, "Weizen"))
        self.assertEqual((flower["reference_unit_price_dough"], flower["listed_purchase_limit"]), (2, 10))
        self.assertEqual(plan["sold_at"][0]["crops"], ["Blaue Mondrose-Samen"])

    async def test_unlisted_seed_stays_unpriced_and_does_not_match_a_shelf(self):
        tables = {
            "/datasets/crop-grades": {"sections": [{"id": "crops", "rows": [
                {"crop": {"eng": "Wheat"}, "seed": [{"name": {"eng": "Wheat Seeds"}}], "seed_price": 2}]}]},
            "/datasets/shops": {"sections": [{"id": "seed-shelf", "rows": [
                {"item": [{"ref": "seed.wheat", "name": {"eng": "Wheat Seeds"}}],
                 "price": 2, "currency": {"eng": "Dough"}}]}]},
        }

        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {
                "status": "ok", "data": tables[path]}):
            plan = await seed_shopping.plan({"Unknown Bellflower Seeds": 1}, {}, {}, "eng", available_dough=10)

        seed = plan["seeds"][0]
        self.assertEqual(seed["reference_match"], "unmatched")
        self.assertIsNone(seed["reference_cost_dough"])
        self.assertIsNone(plan["estimated_total_dough"])
        self.assertEqual(plan["budget"]["status"], "incomplete_prices")
        self.assertNotIn("sold_at", plan)
        self.assertEqual(plan["listed_stops"], [])
        self.assertEqual(plan["suggested_route"]["unlocated"], ["Unknown Bellflower Seeds"])

    async def test_filtered_board_preserves_home_and_seen_rows_without_claiming_unchecked_stock(self):
        shelf = {"facts": {"seeds": [{"name": "Mint", "id": "42"}, {"name": "Rice", "id": "042"}]}}
        board = {"facts": {"filter_item_id": "042", "entries": [
            {"name": "Peas", "id": "61", "visit_code": "Hill", "stale_period": False}]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            plan = await seed_shopping.plan(dict.fromkeys(("Mint", "Rice", "Peas", "Beans"), 1), shelf, board, "eng")
        mint, rice, peas, beans = plan["seeds"]
        self.assertEqual(mint["board"]["status"], "unchecked_board_filter")
        self.assertEqual(mint["board"]["board_filtered_to_item_id"], "042")
        self.assertEqual(rice["board"]["status"], "not_seen_on_board")
        self.assertEqual(peas["board"]["status"], "listed")
        self.assertEqual(beans["board"]["status"], "unchecked_board_filter")
        self.assertEqual(plan["suggested_route"], {
            "check_home": ["Mint", "Rice"],
            "visits": [{"visit_code": "Hill", "requests": ["Peas"]}],
            "unlocated": ["Beans"],
        })

    async def test_expired_shelf_does_not_hide_a_current_board_or_send_a_player_to_an_old_code(self):
        shelf = {"facts": {"seed_refresh_end_unix": 1, "seeds": [{"name": "Mint"}]}}
        board = {"facts": {"board_refresh_end_unix": 4102444800, "entries": [
            {"name": "Mint", "visit_code": "Hill", "stale_period": False}]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            plan = await seed_shopping.plan({"Mint": 1}, shelf, board, "eng")
            self.assertEqual(plan["suggested_route"]["visits"][0]["visit_code"], "Hill")
            self.assertEqual(plan["seeds"][0]["home"]["status"], "period_expired")
            board["facts"]["board_refresh_end_unix"] = 1
            plan = await seed_shopping.plan({"Mint": 1}, shelf, board, "eng")
            self.assertEqual(plan["suggested_route"]["unlocated"], ["Mint"])
            self.assertEqual(plan["listed_stops"], [])

    async def test_future_seed_board_keeps_the_home_stop_and_hides_the_visit_code(self):
        shelf = {"facts": {"seeds": [{"name": "Mint"}]}}
        board = {"observed_at": (datetime.now(UTC) + timedelta(minutes=2)).isoformat(),
                 "facts": {"board_refresh_end_unix": 4102444800, "entries": [
                     {"name": "Mint", "visit_code": "Hill", "stale_period": False}]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            plan = await seed_shopping.plan({"Mint": 1}, shelf, board, "eng")
        self.assertEqual(plan["seeds"][0]["board"]["status"], "observation_pending")
        self.assertEqual(plan["suggested_route"]["check_home"], ["Mint"])
        self.assertEqual(plan["listed_stops"], [])
        self.assertEqual(market.stock_matches(board, "entries", "mint", 5)["matches"], [])

    async def test_single_changes_keep_other_seeds_and_respect_their_limits(self):
        rows = [{"crop": {"eng": name}, "seed_price": price, "limit": limit} for name, price, limit in
                [("Wheat", 2, 4), ("Rice", 3, 5), ("Mint", 0, 1)]]

        async def options(crops, funds):
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok",
                       "data": {"sections": [{"id": "crops", "rows": rows}]}}):
                result = await seed_shopping.plan(crops, {}, {}, "eng", available_dough=funds)
            return result["single_change_options"]

        self.assertEqual(await options({"Wheat": 3, "Rice": 2}, 9), [
            {"request": "Wheat", "quantity": 1, "estimated_total_dough": 8, "estimated_remaining_dough": 1},
            {"request": "Rice", "quantity": 1, "estimated_total_dough": 9, "estimated_remaining_dough": 0}])
        self.assertEqual(await options({"Wheat": 5, "Rice": 1}, 12), [
            {"request": "Wheat", "quantity": 4, "estimated_total_dough": 11, "estimated_remaining_dough": 1}])
        self.assertEqual(await options({"Wheat": 1, "Rice": 1}, 2), [
            {"request": "Rice", "quantity": 0, "estimated_total_dough": 2, "estimated_remaining_dough": 0}])
        self.assertEqual(await options({"Mint": 2}, 0), [
            {"request": "Mint", "quantity": 1, "estimated_total_dough": 0, "estimated_remaining_dough": 0}])
        for order, funds in [({"Wheat": 1}, 0), ({"Wheat": 1}, 2), ({"Wheat": 5}, None),
                             ({"Wheat": 5, "Rice": 6}, 20), ({"Wheat": 3, "Rice": 3}, 5),
                             ({"Wheat": 5, "Unknown": 1}, 8)]:
            with self.subTest(order=order, funds=funds):
                self.assertEqual(await options(order, funds), [])

    async def test_variety_estimate_when_no_one_quantity_can_fix_the_list(self):
        rows = [{"crop": {"eng": name}, "seed_price": price, "limit": limit} for name, price, limit in
                [("Wheat", 2, 4), ("Rice", 3, None), ("Mint", 0, 2), ("Peas", 1, 0), ("Tea", 9, 2)]]
        async def estimate(crops, funds):
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok",
                       "data": {"sections": [{"id": "crops", "rows": rows}]}}):
                return await seed_shopping.plan(crops, {}, {}, "eng", available_dough=funds)

        order = {"Rice": 3, "Wheat": 5, "Mint": 4, "Peas": 1, "Tea": 1}
        result = await estimate(order, 8)
        self.assertEqual(result["single_change_options"], [])
        self.assertEqual(result["variety_option"], {
            "crops": {"Mint": 2, "Wheat": 2, "Rice": 1}, "skipped": ["Peas", "Tea"],
            "estimated_total_dough": 7, "estimated_remaining_dough": 1})
        self.assertEqual({row["request"]: row["quantity"] for row in result["seeds"]}, order)
        with redirect_stdout(StringIO()) as output:
            play.show_seed_trip(result, None)
        self.assertIn("2 x Mint, 2 x Wheat, 1 x Rice", output.getvalue())
        self.assertIn("Skip Peas, Tea", output.getvalue())
        self.assertIn("7 Dough total | 1 left", output.getvalue())
        self.assertEqual((await estimate(order, 0))["variety_option"]["crops"], {"Mint": 2})
        for crops, funds in [({"Wheat": 3, "Rice": 3}, 0), (order, None), ({**order, "Unknown": 1}, 10),
                             ({"Wheat": 2, "Rice": 2}, 10), ({"Wheat": 4, "Rice": 2}, 12)]:
            with self.subTest(crops=crops, funds=funds):
                self.assertNotIn("variety_option", await estimate(crops, funds))

    async def test_each_stop_adds_the_most_names_still_missing_after_home(self):
        shelf = {"facts": {"seeds": [{"name": "Wheat"}, {"name": "Rice"},
                                     {"name": "Corn", "stale_period": True}]}}
        board = {"facts": {"entries": [
            {"name": name, "visit_code": code, "stale_period": False}
            for code, seeds in [("Hill", ["Wheat", "Rice", "Corn"]), ("Lake", ["Corn", "Peas"]),
                                ("Garden", ["Peas", "Beans"]), ("Field", ["Beans"])] for name in seeds]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
            result = await seed_shopping.plan(dict.fromkeys(["Wheat", "Rice", "Corn", "Peas", "Beans", "Mint"], 2),
                                              shelf, board, "eng")
        self.assertEqual(result["listed_stops"][0]["visit_code"], "Hill")
        self.assertEqual(result["suggested_route"], {
            "check_home": ["Wheat", "Rice"],
            "visits": [{"visit_code": "Garden", "requests": ["Peas", "Beans"]},
                       {"visit_code": "Hill", "requests": ["Corn"]}],
            "unlocated": ["Mint"]})

    async def test_budget_and_stops_use_distinct_evidence(self):
        wheat = {"id": 41, "name": "Wheat Seeds"}
        rice = {"id": 42, "name": "Rice Seeds"}
        table = [{"crop": {"eng": "Wheat", "deu": "Weizen"}, "seed": [{"name": {"eng": "Wheat Seeds", "deu": "Weizen-Samen"}}],
                  "seed_price": 2, "limit": 20},
                 {"crop": {"eng": "Rice"}, "seed": [{"name": {"eng": "Rice Seeds"}}], "seed_price": 3}]
        home = {"observed_at": "2026-03-01T10:00:00Z", "facts": {"seeds": [wheat], "crop_refresh_end_unix": 1}}
        board = {"observed_at": "2026-03-02T10:00:00Z", "facts": {"entries": [
            {**wheat, "stale_period": False, "visit_code": "Garden"}, {**rice, "stale_period": False, "visit_code": "Garden"},
            {**rice, "stale_period": False, "visit_code": "Hill"}, {**rice, "stale_period": False, "visit_code": None},
            {**wheat, "stale_period": True, "visit_code": "Old"}, {**rice, "stale_period": None, "visit_code": "Unknown"}]}}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok",
                   "data": {"sections": [{"id": "crops", "rows": table}]}}) as fetch:
            answer = await seed_shopping.plan({"Weizen": 21, "Rice Seeds": 2}, home, board, "deu")
            # Two fixed public tables, and never the player's list.
            self.assertEqual([call.args for call in fetch.await_args_list], [("/datasets/crop-grades",), ("/datasets/shops",)])
            self.assertEqual({call.kwargs["langs"] for call in fetch.await_args_list}, {"deu,eng"})
            self.assertEqual(answer["estimated_total_dough"], 48)
            self.assertEqual(answer["listed_stops"], [{"visit_code": "Garden", "requests": ["Weizen", "Rice Seeds"]},
                                                      {"visit_code": "Hill", "requests": ["Rice Seeds"]}])
            first, second = answer["seeds"]
            self.assertTrue(first["exceeds_listed_limit"])
            self.assertEqual(first["home"]["status"], "on_home_shelf")
            self.assertEqual(first["board"]["stale_rows_excluded"], 1)
            self.assertEqual(second["board"]["listings_without_code"], 1)
            self.assertEqual(second["board"]["unknown_period_rows"], 1)
            self.assertNotEqual(first["home"]["observed_at"], first["board"]["observed_at"])
            missing = await seed_shopping.plan({"Wheat": 2, "Unknown seed": 3}, home, board, "eng")
            self.assertIsNone(missing["estimated_total_dough"])
            self.assertEqual((missing["priced_lines"], missing["known_subtotal_dough"]), (1, 4))
            duplicate = await seed_shopping.plan({"Wheat": 1, "Wheat Seeds": 2}, home, board, "eng")
            self.assertEqual(duplicate["status"], "duplicate_crop")

    async def test_public_failure_keeps_local_observations_and_ambiguous_names_off_the_itinerary(self):
        name = "Marsh Seeds"
        home = {"observed_at": "2026-03-01T10:00:00Z", "facts": {"seeds": [{"name": name, "id": 21}]}}
        board = {"observed_at": "2026-03-01T10:01:00Z", "facts": {"entries": [
            {"id": 22, "name": name, "visit_code": "Hill", "stale_period": False}]}}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "30"}):
            result = await seed_shopping.plan({name: 2}, home, board, "eng")
        self.assertIsNone(result["estimated_total_dough"])
        self.assertEqual(result["reference"]["status"], "rate_limited")
        line, = result["seeds"]
        self.assertEqual(line["home"]["status"], "on_home_shelf")
        self.assertEqual(line["item_identity"], "check_matching_display_names")
        self.assertEqual(result["listed_stops"], [])
        self.assertEqual(result["suggested_route"], {"check_home": [], "visits": [], "unlocated": [name]})
