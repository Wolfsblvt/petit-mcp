"""Check recommendations against the facts available for this play session."""

from collections import OrderedDict
from datetime import UTC, datetime, timedelta
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

from mcp.shared.memory import create_connected_server_and_client_session

from petit_mcp.connect import save
from petit_mcp import checkin, server
from petit_mcp.journal import Journal
from petit_mcp.harvest import HarvestStack
from petit_mcp.planning import PlayPreferences
from petit_mcp.server import find_shop_stock, get_collection_progress
from petit_mcp.server import find_crop_buyers, forget_crop_watch, get_connection_status, list_crop_watches, watch_crop_price, what_should_i_do_next


class Recommendations(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.root = Path(state.name)
        env = patch("petit_mcp.server.private_dir", return_value=self.root)
        env.start()
        self.addCleanup(env.stop)

    def market(self, visit="single-read", end="4102444800"):
        common = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "visit": "single-read"}
        save(self.root / "shop.json", {**common, "kind": "shop", "facts": {
            "crop_refresh_end_unix": end, "crops": [{"id": 14, "name": "Test crop", "unit_price": 10}]}})
        rows = [{"id": 14, "unit_price": 20, "stale_period": False},
                {"id": 14, "unit_price": 50, "stale_period": True},
                {"id": 30, "unit_price": 90, "stale_period": False}]
        save(self.root / "crop_list.json", {**common, "visit": visit, "kind": "crop_list", "facts": {"entries": rows}})

    async def test_failed_refresh_follows_saved_answers_until_recovery(self):
        self.market()
        book = Journal(self.root / "companion.sqlite3")
        role = {"uid": "42", "server": "test"}
        book.remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": "2026-01-02T00:00:00Z",
                       "facts": {"profile": {"level": 7}}})
        book.finish_refresh("market", "sign_in_required")
        book.finish_refresh("planet_card", "sign_in_required")
        saved = server.get_saved_planet()
        self.assertEqual(saved["facts"]["profile"]["level"], 7)
        self.assertIn("HoYoLAB", saved["refresh_warnings"]["planet_card"]["action"])
        self.assertIn("petit-connect --planet-card --state-dir", saved["refresh_warnings"]["planet_card"]["action"])
        for result in (server.get_market_observation(), find_shop_stock("pepper"),
                       find_crop_buyers("Test crop"), server.compare_harvest_sale([HarvestStack(crop="14", quantity=2)])):
            self.assertIn("no planet ID", result["market_scope"])
            warning = result["refresh_warnings"]["market"]
            self.assertEqual(warning["status"], "sign_in_required")
            self.assertIn("Starmigo", warning["action"])
            self.assertIn("petit-connect --state-dir", warning["action"])
        visit = await what_should_i_do_next()
        self.assertEqual(set(visit["refresh_warnings"]), {"planet_card", "market"})
        book.finish_refresh("market", "refreshed")
        self.assertNotIn("refresh_warnings", server.get_market_observation())
        self.assertEqual(set((await what_should_i_do_next())["refresh_warnings"]), {"planet_card"})
        book.remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": "2099-01-02T00:00:00Z",
                       "facts": {"profile": {"level": 8}}})
        self.assertNotIn("refresh_warnings", server.get_saved_planet())

    async def test_visit_exposes_the_saved_home_crop_period_without_a_sale(self):
        empty = await what_should_i_do_next(minutes=15)
        self.assertNotIn("home_crop_period", empty)
        self.assertFalse(empty["market_refresh_available"])
        self.assertFalse(empty["planet_card_refresh_available"])
        (self.root / "browser").mkdir()
        observed = "2026-01-02T00:00:00+00:00"
        self.market(end="")
        unknown = await what_should_i_do_next(minutes=15)
        self.assertEqual(unknown["home_crop_period"], {"observed_at": observed})
        self.market(end="1767312000")
        stale = await what_should_i_do_next(minutes=15)
        self.assertEqual(stale["market_status"], "saved_observation")
        self.assertEqual(stale["home_crop_period"], {
            "observed_at": observed, "period_ends_unix": 1767312000, "period_expired": True})
        self.assertFalse(any(move.get("source") == "Starmigo shop" for move in stale["recommendations"]))
        self.market()
        current = await what_should_i_do_next(minutes=15)
        self.assertFalse(current["home_crop_period"]["period_expired"])
        self.assertTrue(current["market_refresh_available"])
        self.assertTrue(current["planet_card_refresh_available"])

    async def test_followups_keep_failed_card_refresh_and_date_each_section(self):
        role = {"uid": "42", "server": "test"}
        book = server.journal()
        common = {"role": role, "source": "HoYoLAB Planet Card"}
        older, newer = "2026-01-02T10:00:00Z", "2026-01-03T10:00:00Z"
        book.remember({**common, "observed_at": older, "facts": {
            "omnidex": {"categories": [{"type_id": 2, "collected": 7, "total": 10}]}}})
        book.remember({**common, "observed_at": newer, "facts": {"neighbors": {"entries": [{"name": "Vale"}]}}})
        plan = await what_should_i_do_next()
        self.assertEqual(plan["reading_times"], {"omnidex": older, "neighbors": newer})
        self.assertNotIn("saved_bag", plan)
        book.record_bag_counts(**role, counts={"crop.1": 5, "forage.1": 0}, observed_at=datetime.fromisoformat(newer))
        bag = (await what_should_i_do_next())["saved_bag"]
        self.assertEqual((bag["stacks"], datetime.fromisoformat(bag["last_counted_at"])), (2, datetime.fromisoformat(newer)))
        self.assertNotIn("refresh_warnings", plan)
        book.finish_refresh("planet_card", "sign_in_required")
        for result in (get_collection_progress(**role), server.get_observed_neighbors(**role),
                       server.plan_neighbor_round(**role), await what_should_i_do_next()):
            self.assertEqual(result["refresh_warnings"]["planet_card"]["status"], "sign_in_required")
        self.assertNotIn("refresh_warnings", server.plan_neighbor_round(**role, candidates=["Vale"]))
        book.remember({**common, "observed_at": "2099-01-02T00:00:00Z", "facts": {"profile": {"level": 8}}})
        self.assertNotIn("refresh_warnings", server.get_saved_planet(**role))
        for result, used_date in ((get_collection_progress(**role), older),
                                  (server.get_observed_neighbors(**role), newer),
                                  (server.plan_neighbor_round(**role), newer),
                                  (await what_should_i_do_next(), older)):
            self.assertEqual(result["refresh_warnings"]["planet_card"]["observed_at"], used_date)
        book.finish_refresh("planet_card", "refreshed")
        self.assertNotIn("refresh_warnings", server.get_observed_neighbors(**role))

    def test_exact_goal_follows_renames_without_substituting_a_namesake(self):
        server.save_goal("garden", "Reading corner", 5, 6, bookmark="Choose a lamp")
        server.save_goal("orchard", "Reading corner", 1, 2, bookmark="Move a bench")
        row, = server.list_goals(goal_id="garden")["goals"]
        self.assertEqual(row["bookmark"], "Choose a lamp")
        server.edit_goal("garden", {"title": "Pear tree", "paused": True})
        updated, = server.list_goals(goal_id="garden")["goals"]
        self.assertEqual(updated["title"], "Pear tree")
        self.assertTrue(updated["paused"])
        self.assertEqual(server.list_goals("bench", goal_id="garden")["goals"], [])
        server.delete_goal("garden")
        self.assertEqual(server.list_goals(goal_id="garden")["goals"], [])

    async def test_switching_planets_does_not_bind_the_shop_to_either_bag(self):
        self.assertNotIn("market_scope", await what_should_i_do_next())
        self.market()
        for region in ("one", "two"):
            server.record_bag_counts("42", region, {"crop.14": 2})
        for region in ("one", "two"):
            plan = await what_should_i_do_next(uid="42", server=region, crop="Test crop")
            self.assertEqual(plan["matching_planets"], [{"uid": "42", "server": region}])
            self.assertIn("does not switch shops", plan["market_scope"])

    async def test_put_away_excludes_an_idea_from_visits_and_saved_recipe_lookups_until_reopened(self):
        server.save_goal("garden", "Reading corner", 5, 6, bookmark="Choose a lamp", crafts={"bench": 1})
        server.save_goal("walk", "Walk", 2, 4)
        original, _ = server.list_goals()["goals"]
        server.edit_goal("garden", {"paused": True})
        server.save_goal("garden", "Reading corner", 5, 6)
        hit, = server.list_goals("lamp")["goals"]
        self.assertEqual(hit, {**original, "paused": True})
        plan = await server.what_should_i_do_next(minutes=10, first_goal_id="garden", visit_estimates={"garden": 1})
        self.assertEqual(plan["open_goals"], 1)
        self.assertEqual([row["action"] for row in plan["recommendations"]], ["Walk"])
        self.assertFalse(plan.get("bookmark_offer"))
        self.assertFalse(plan.get("saved_goal_crafts"))
        with patch("petit_mcp.recipes.plan") as recipe:
            self.assertEqual((await server.find_goals_by_ingredient("reed"))["matches"], [])
            recipe.assert_not_called()
        with self.assertRaisesRegex(ValueError, "open goals"):
            await server.plan_crafting_session(uid="42", server="fixture", goal_ids=["garden"])
        server.edit_goal("garden", {"paused": False})
        self.assertEqual(server.list_goals("lamp")["goals"], [original])
        self.assertEqual((await server.what_should_i_do_next(minutes=10))["saved_goal_crafts"], {"garden": {"bench": 1}})

    async def test_plan_prices_one_recorded_bag_after_reserving_cooking_ingredients(self):
        self.market()
        common = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "visit": "single-read"}
        save(self.root / "crop_list.json", {**common, "kind": "crop_list", "facts": {"entries": [
            {"id": 14, "unit_price": 20, "stale_period": False, "visit_code": "Garden"}]}})
        role = {"uid": "42", "server": "fixture"}
        server.record_bag_counts(**role, counts={"crop.14": 10, "crop.99": 3})
        grades = {"sections": [{"rows": [{"item": [{"ref": "crop.14", "name": {"eng": "Wheat"}}]}]}]}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": grades}):
            plan = await what_should_i_do_next(keep_in_bag={"crop.14": 4})
        move = plan["recommendations"][0]
        self.assertEqual((move["visit_code"], move["unpriced_item_ids"]), ("Garden", ["crop.99"]))
        bag = plan["recorded_harvest"]
        self.assertEqual(bag["role"], role)
        self.assertEqual(bag["sale"]["complete_trips"][0]["total_proceeds"], 120)
        self.assertEqual((bag["stacks"][0]["quantity"], bag["stacks"][0]["keep_quantity"]), (10, 4))
        server.record_bag_counts("43", "other", {"crop.14": 7})
        with patch("petit_mcp.catalogue.fetch") as fetch:
            ambiguous = await what_should_i_do_next(keep_in_bag={})
            self.assertEqual(ambiguous["recorded_harvest"]["status"], "choose_role")
            reserved = await what_should_i_do_next(**role, keep_in_bag={"crop.14": 10, "crop.99": 3})
            self.assertEqual(reserved["recorded_harvest"]["status"], "all_reserved")
            self.assertEqual(len(reserved["recorded_harvest"]["stacks"]), 2)
            fetch.assert_not_awaited()

    async def test_seed_budget_uses_home_surplus_when_the_buyer_board_is_older(self):
        self.market(visit="old-visit")
        save(self.root / "crop_list.json", {"kind": "crop_list", "source": "Starmigo", "visit": "old-visit",
             "observed_at": "2026-01-01T10:00:00Z", "facts": {"entries": [
                 {"id": 14, "unit_price": 90, "stale_period": False, "visit_code": "OldBuyer"}]}})
        role = {"uid": "42", "server": "fixture"}
        server.record_bag_counts(**role, counts={"crop.14": 5})
        table = {"sections": [{"id": "crops", "rows": [
            {"crop": {"eng": "Wheat"}, "seed_price": 7,
             "item": [{"ref": "crop.14", "name": {"eng": "Wheat"}}]}]}]}
        order = server.seed_shopping.Order(crops={"Wheat": 3}, available_dough=4)
        args = {**role, "seed_order": order, "keep_in_bag": {"crop.14": 3}}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}):
            plan = await what_should_i_do_next(**args)
            self.market(visit="old-visit", end="1")
            expired = await what_should_i_do_next(**args)

        bag = plan["recorded_harvest"]
        self.assertEqual(bag["sale"]["status"], "needs_joint_refresh")
        self.assertEqual(bag["stacks"][0]["keep_quantity"], 3)
        shopping = plan["seed_plan"]
        self.assertEqual(shopping["budget"]["available_dough"], 4)
        self.assertEqual(shopping["to_cover_gap"]["target_dough"], 17)
        self.assertEqual(shopping["to_cover_gap"]["units"], 2)
        self.assertEqual(shopping["after_sale"]["projected_proceeds_dough"], 20)
        self.assertIsNone(shopping["after_sale"]["visit_code"])
        self.assertNotIn("OldBuyer", str(shopping))
        self.assertIn("Only home bids", plan["recommendations"][0]["reason"])
        self.assertNotIn("to_cover_gap", expired["seed_plan"])

    async def test_unqualified_first_move_uses_only_one_planets_roster_or_offers_a_choice(self):
        book = Journal(self.root / "companion.sqlite3")
        role = {"uid": "42", "server": "fixture"}
        stamp = "2026-03-01T10:00:00+00:00"
        card = {"role": role, "source": "card", "observed_at": stamp,
                "facts": {"neighbors": {"entries": [{"name": "Vale"}, {"name": "Rue"}]}}}
        book.remember(card)
        server.record_neighbor_visit(**role, name="Rue", visited_at=datetime.fromisoformat(stamp), note="private note")
        visit, = (await what_should_i_do_next())["recommendations"]
        self.assertEqual((visit["neighbor"], visit["roster_observed_at"]), ("Vale", stamp))
        server.record_neighbor_visit("42", "other", "Aster", datetime.fromisoformat(stamp), note="private note")
        multiple = await what_should_i_do_next()
        self.assertEqual(len(multiple["matching_planets"]), 2)
        self.assertIn("Choose the planet", multiple["recommendations"][0]["action"])
        self.assertFalse(any("neighbor" in row for row in multiple["recommendations"]))
        other, = (await what_should_i_do_next(server="other"))["recommendations"]
        self.assertEqual(other["neighbor"], "Aster")
        self.assertIsNone(other["roster_observed_at"])
        self.assertNotIn("private note", str(other))
        book.remember({**card, "observed_at": "2026-03-02T10:00:00+00:00", "facts": {"neighbors": {"entries": []}}})
        self.assertFalse(any("neighbor" in row for row in (await what_should_i_do_next(**role))["recommendations"]))

    async def test_best_matching_current_bid_and_recorded_collection_gap(self):
        self.market()
        Journal(self.root / "companion.sqlite3").remember({
            "role": {"uid": "42", "server": "fixture"}, "observed_at": "2026-01-02T00:00:00+00:00",
            "source": "HoYoLAB Planet Card", "facts": {"omnidex": {"categories": [
                {"type_id": 1, "collected": "4", "total": "7"}, {"type_id": 2, "collected": 5, "total": 6}]}}})
        buyers = find_crop_buyers("TEST CROP", 3)
        self.assertEqual(buyers["alternatives"][0]["gain_over_home"], 30)
        self.assertEqual(buyers["matching_listings"], 1)
        ideas = (await what_should_i_do_next(crop="TEST CROP", quantity=3))["recommendations"]
        self.assertIn("30 more", ideas[0]["reason"])
        self.assertIn("plants", ideas[1]["action"])
        self.assertIn("1 remaining", ideas[1]["reason"])

    @patch("petit_mcp.catalogue._read_public_reference", new=AsyncMock(return_value={"status": "source_unavailable"}))
    async def test_first_move_prices_the_whole_harvest_and_keeps_unpriced_stacks_visible(self):
        self.market()
        common = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "visit": "single-read"}
        save(self.root / "crop_list.json", {**common, "kind": "crop_list", "facts": {"entries": [
            {"id": 15, "name": "Corn", "unit_price": 8, "stale_period": False, "visit_code": "Garden"},
            {"id": 15, "name": "Corn", "unit_price": 60, "stale_period": False}]}})
        stacks = [HarvestStack(crop="Test crop", quantity=2), HarvestStack(crop="Corn", quantity=3)]
        Journal(self.root / "companion.sqlite3").save_goal("fish", "Fish at the pond", 5, 10, False)
        result = await what_should_i_do_next(minutes=15, harvest=stacks)
        first = result["recommendations"][0]
        self.assertEqual(first["visit_code"], "Garden")
        sale, = result["harvest_comparison"]["complete_trips"]
        self.assertEqual((sale["total_proceeds"], sale["gain_over_home"]), (44, None))
        self.assertEqual([row["sell_at"] for row in sale["lines"]], ["home", "visit"])
        self.assertIn("Fish at the pond", result["recommendations"][1]["action"])
        partial = await what_should_i_do_next(minutes=15, harvest=[*stacks, HarvestStack(crop="Unknown", quantity=1)])
        self.assertIn("Fish at the pond", partial["recommendations"][0]["action"])
        self.assertIsNone(partial["harvest_comparison"]["partial_trips"][0]["total_proceeds"])
        offer = partial["recommendations"][1]
        self.assertEqual((offer["visit_code"], offer["known_proceeds"], offer["unpriced_crops"]), ("Garden", 44, ["Unknown"]))
        self.assertIn("44 Dough", offer["reason"])
        home_partial = await what_should_i_do_next(harvest=[stacks[0], HarvestStack(crop="Unknown", quantity=1)])
        home = home_partial["recommendations"][-1]
        self.assertEqual((home["known_proceeds"], home["unpriced_crops"]), (20, ["Unknown"]))
        self.assertNotIn("visit_code", home)
        self.market(end="1")
        stale = await what_should_i_do_next(harvest=stacks)
        self.assertEqual(stale["harvest_comparison"]["status"], "needs_fresh_prices")
        self.assertNotIn("visit_code", stale["recommendations"][-1])

    async def test_choose_nearest_finish_or_least_complete_from_the_same_reading(self):
        book = Journal(self.root / "companion.sqlite3")
        role = {"uid": "42", "server": "test"}
        book.remember({"role": role, "source": "synthetic Planet Card", "observed_at": "2026-03-01T12:00:00+00:00",
                       "facts": {"omnidex": {"categories": [
                           {"type_id": 2, "collected": 8, "total": 10}, {"type_id": 1, "collected": 4, "total": 100},
                           {"type_id": 3, "collected": 6, "total": 6}, {"type_id": 4, "total": 4}]}}})
        near = get_collection_progress(**role)
        self.assertEqual([r["category"] for r in near["unfinished"]], ["plants", "creatures"])
        self.assertEqual(near["complete"][0]["remaining"], 0)
        self.assertIsNone(near["unranked"][0]["collected"])
        spread = get_collection_progress(**role, focus="least_complete")
        self.assertEqual(spread["unfinished"][0]["percent_complete"], 4)
        action = (await what_should_i_do_next(**role, collection_focus="least_complete"))["recommendations"][0]
        self.assertIn("creatures", action["action"])
        self.assertEqual(action["observed_at"], near["observed_at"])
        self.assertEqual(get_collection_progress(uid="8")["status"], "role_unavailable")
        book.update_preferences(PlayPreferences(collection_focus="least_complete"))
        self.assertEqual(get_collection_progress(**role)["unfinished"][0]["category"], "creatures")
        self.assertEqual(get_collection_progress(**role, focus="nearest_finish")["unfinished"][0]["category"], "plants")

    async def test_partial_card_preserves_last_category_reading_until_an_empty_list_is_observed(self):
        book = Journal(self.root / "companion.sqlite3")
        role = {"uid": "42", "server": "test"}
        def remember(day, facts, planet=role):
            book.remember({"role": planet, "source": "synthetic Planet Card",
                           "observed_at": f"2026-03-0{day}T12:00:00+00:00", "facts": facts})
        counts = {"type_id": 1, "collected": 4, "total": 10}
        remember(1, {"omnidex": {"categories": [counts]}})
        remember(2, {"omnidex": {"categories": [{**counts, "collected": 8}]}}, {**role, "uid": "99"})
        remember(3, {"profile": {"level": 9}, "omnidex": {"score": 40}})
        report = get_collection_progress(**role)
        self.assertEqual(report["unfinished"][0]["remaining"], 6)
        self.assertLess(report["observed_at"], report["latest_card_at"])
        action, = (await what_should_i_do_next(**role))["recommendations"]
        self.assertEqual((action["observed_at"], action["latest_card_at"]), (report["observed_at"], report["latest_card_at"]))
        remember(4, {"omnidex": {"categories": []}})
        self.assertEqual(get_collection_progress(**role)["unfinished"], [])
        self.assertEqual(get_collection_progress(**role)["status"], "observed")

    async def test_first_move_uses_a_profitable_visit_even_when_top_bid_has_no_code(self):
        self.market()
        board = server.get_market_observation("crop_list")
        listings = board["facts"]["entries"]
        listings.append({**listings[0], "unit_price": 17, "visit_code": "Garden"})
        save(self.root / "crop_list.json", board)
        comparison = find_crop_buyers("Test crop", 3, limit=1)
        self.assertEqual(comparison["alternatives"][0]["proceeds"], 60)
        self.assertIsNone(comparison["alternatives"][0]["visit_code"])
        first = (await what_should_i_do_next(crop="Test crop", quantity=3))["recommendations"][0]
        self.assertEqual((first["visit_code"], first["unit_bid"]), ("Garden", 17))
        self.assertEqual(first["expires_unix"], 4102444800)
        listings[-1]["unit_price"] = 9
        save(self.root / "crop_list.json", board)
        first = (await what_should_i_do_next(crop="Test crop", quantity=3))["recommendations"][0]
        self.assertEqual((first["visit_code"], first["unit_bid"]), (None, 20))

    async def test_first_move_prices_the_stack_at_home_when_no_displayed_buyer_pays_more(self):
        self.market()
        board = server.get_market_observation("crop_list")
        for entries in ([{"id": 14, "unit_price": 10, "stale_period": False, "visit_code": "Garden"}], []):
            with self.subTest(entries=entries):
                board["facts"]["entries"] = entries
                save(self.root / "crop_list.json", board)
                first = (await what_should_i_do_next(crop="Test crop", quantity=8))["recommendations"][0]
                self.assertEqual((first["sell_at"], first["unit_bid"], first["proceeds"]), ("home", 10, 80))
                self.assertEqual(first["observed_at"], "2026-01-02T00:00:00+00:00")
                self.assertEqual(first["rows_examined"], len(entries))
                self.assertIn("80 Dough", first["action"])
                self.assertIn("displayed board", first["reason"])

    @patch("petit_mcp.catalogue._read_public_reference", new=AsyncMock(return_value={"status": "source_unavailable"}))
    async def test_unavailable_buyer_comparison_keeps_the_requested_crop_in_the_plan(self):
        for settings, reason in (({"visit": "earlier"}, "matching"), ({"end": None}, "deadline"),
                                 ({"end": "2"}, "expired")):
            self.market(**settings)
            plan = await what_should_i_do_next(crop="Test crop", quantity=3)
            move = plan["recommendations"][0]
            self.assertIn("3 Test crop", move["action"])
            self.assertIn(reason, move["reason"])
            if settings.get("visit") == "earlier":
                self.assertEqual((move["sell_at"], move["unit_bid"], move["proceeds"]), ("home", 10, 30))
            else:
                self.assertNotIn("unit_bid", move)
            self.assertNotIn("visit_code", move)
            self.assertFalse(plan["suggest_task_search"])
        Journal(self.root / "companion.sqlite3").finish_refresh("market", "sign_in_required")
        move = (await what_should_i_do_next(crop="Test crop"))["recommendations"][0]
        self.assertIn("Starmigo", move["action"])
        self.market()
        move = (await what_should_i_do_next(crop="Unknown"))["recommendations"][0]
        self.assertIn("Unknown", move["action"])
        self.assertNotIn("unit_bid", move)

    def test_comparison_requires_same_visit_and_known_active_period(self):
        self.market(visit="earlier")
        self.assertEqual(find_crop_buyers("Test crop")["status"], "needs_joint_refresh")
        for end in (None, "2"):
            self.market(end=end)
            self.assertEqual(find_crop_buyers("Test crop")["status"], "needs_fresh_prices")

    async def test_crop_board_sign_in_follows_a_newer_shop_reading(self):
        self.market(visit="earlier")
        Journal(self.root / "companion.sqlite3").finish_refresh("market", "sign_in_required")
        shop = json.loads((self.root / "shop.json").read_text(encoding="utf-8"))
        save(self.root / "shop.json", {**shop, "observed_at": datetime.now(UTC).isoformat()})

        offer = find_crop_buyers("Test crop")
        self.assertEqual(offer["status"], "needs_joint_refresh")
        action = offer["refresh_warnings"]["market"]["action"]
        self.assertIn("Starmigo", action)
        self.assertEqual(offer["action"], action)
        move = (await what_should_i_do_next(crop="Test crop"))["recommendations"][0]
        self.assertIn(action, move["action"])
        self.assertEqual(move["sell_at"], "home")
        self.assertEqual(move["proceeds"], offer["home_estimate"]["proceeds"])
        self.assertEqual(move["expires_unix"], offer["home_estimate"]["period_ends_unix"])
        self.assertNotIn("visit_code", move)

    async def test_future_home_reading_cannot_supply_a_sale_during_sign_in(self):
        self.market(visit="earlier")
        Journal(self.root / "companion.sqlite3").finish_refresh("market", "sign_in_required")
        shop = json.loads((self.root / "shop.json").read_text(encoding="utf-8"))
        later = (datetime.now(UTC) + timedelta(minutes=2)).isoformat()
        save(self.root / "shop.json", {**shop, "observed_at": later})
        offer = find_crop_buyers("Test crop")
        self.assertNotIn("home_estimate", offer)
        plan = await what_should_i_do_next(crop="Test crop")
        self.assertIn("Starmigo", plan["recommendations"][0]["action"])
        self.assertNotIn("sell_at", plan["recommendations"][0])
        self.assertIsNone(plan["home_crop_period"]["period_expired"])
        self.assertTrue(plan["home_crop_period"]["observation_pending"])

    async def test_conflicting_prices_cannot_choose_a_buyer_or_meet_a_watch(self):
        self.market()
        board = {"source": "Starmigo", "kind": "crop_list", "visit": "single-read",
                 "observed_at": "2026-01-02T00:00:00Z", "facts": {"entries": []}}
        rows = board["facts"]["entries"]
        rows.extend({"id": 18, "name": "Turnip", "unit_price": price, "stale_period": False, "visit_code": "Hill"}
                    for price in (7, 30))
        watch_crop_price("Turnip", 20)
        save(self.root / "crop_list.json", board)
        offer = find_crop_buyers("Turnip")
        self.assertEqual((offer["status"], offer["matching_listings"], offer["alternatives"]),
                         ("needs_bid_confirmation", 2, []))
        self.assertEqual(offer["conflicting_visit_bids"], {"Hill": [7, 30]})
        self.assertEqual(list_crop_watches()["watches"][0]["status"], "needs_bid_confirmation")
        move = (await what_should_i_do_next(crop="Turnip"))["recommendations"][0]
        self.assertIn("Confirm", move["action"])
        rows.append({**rows[0], "visit_code": "Lake", "unit_price": 24})
        save(self.root / "crop_list.json", board)
        offer = find_crop_buyers("Turnip", 2, 1)
        self.assertEqual(offer["matching_listings"], 3)
        self.assertEqual(offer["alternatives"][0]["proceeds"], 48)
        self.assertEqual(list_crop_watches()["watches"][0]["visit_code"], "Lake")
        self.assertEqual((await what_should_i_do_next(crop="Turnip"))["recommendations"][0]["visit_code"], "Lake")

    def test_standalone_web_reading_counts_as_a_previous_connection(self):
        book = Journal(self.root / "companion.sqlite3")
        with book.open() as db:
            checkin.remember(db, {"observed_at": "2026-03-01T10:00:00Z", "checked_in": False, "days_claimed": 4})
        status = get_connection_status()
        self.assertEqual(status["status"], "has_observations")
        self.assertEqual(status["web_check_in_observed_at"], "2026-03-01T10:00:00.000000+00:00")
        self.assertFalse(status["local_browser_profile_present"])
        self.assertEqual(status["planet_cards"], [])

    def test_connection_status_separates_profile_presence_and_saved_data(self):
        (self.root / "browser").mkdir()
        empty = get_connection_status()
        self.assertEqual(empty["status"], "no_saved_observations")
        self.assertTrue(empty["local_browser_profile_present"])
        self.assertFalse((self.root / "companion.sqlite3").exists())
        self.market(end="2")
        result = get_connection_status()
        self.assertEqual(result["status"], "has_observations")
        self.assertTrue(result["market_views"]["shop"]["crop_period_expired"])
        self.assertEqual(result["planet_cards"], [])

    async def test_timed_goals_share_one_budget_and_keep_unknown_estimates_visible(self):
        book = Journal(self.root / "companion.sqlite3")
        for key, priority, duration, done in [("garden", 5, 10, False), ("fish", 4, 8, False),
                ("gift", 3, 4, False), ("learn", 5, None, False), ("old", 5, 1, True)]:
            book.save_goal(key, key.title(), priority, duration, done)
        answer = await what_should_i_do_next(minutes=15)
        self.assertEqual([r["goal_id"] for r in answer["recommendations"]], ["garden", "gift"])
        plan = answer["session_plan"]
        self.assertEqual((plan["planned_minutes"], plan["remaining_minutes"]), (14, 1))
        self.assertEqual(plan["goals_without_estimates"], [{"goal_id": "learn", "title": "Learn"}])
        self.assertEqual(plan["goals_outside_budget"], 1)
        self.assertIsNone((await what_should_i_do_next())["session_plan"])
        book.update_preferences(PlayPreferences(collection_focus="least_complete", default_minutes=10))
        self.assertEqual((await what_should_i_do_next())["session_plan"]["ordered_goal_ids"], ["garden"])
        self.assertEqual((await what_should_i_do_next(minutes=20))["session_plan"]["ordered_goal_ids"], ["garden", "fish"])
        self.assertIsNone((await what_should_i_do_next(use_saved_preferences=False))["session_plan"])
        self.assertEqual(book.update_preferences(PlayPreferences(default_minutes=None)), {"collection_focus": "least_complete"})
        self.assertEqual(book.update_preferences(PlayPreferences(collection_focus=None)), {})
        self.assertIsNone((await what_should_i_do_next())["session_plan"])

    async def test_preview_replaces_the_current_choice_and_can_bring_back_another_goal(self):
        book = Journal(self.root / "companion.sqlite3")
        for key, priority, duration in [("garden", 5, 10), ("fish", 4, 8), ("visit", 3, 5), ("gift", 2, 3),
                                        ("learn", 1, None), ("explore", 1, 25)]:
            book.save_goal(key, key.title(), priority, duration, False)
        book.save_goal("done", "Completed goal", 5, 3, True)
        before = book.list_goals()
        options = {"minutes": 15, "visit_estimates": {"garden": 12}, "skip_goal_ids": ["gift"]}
        plan = await what_should_i_do_next(**options)
        self.assertEqual(plan["session_plan"]["ordered_goal_ids"], ["garden"])
        previews = plan["first_goal_previews"]
        self.assertEqual(set(previews), {"garden", "fish", "visit", "learn", "explore"})
        self.assertIn("“Fish”, “Visit” would replace “Garden”", previews["fish"])
        self.assertIn("2 min free instead of 3", previews["fish"])
        self.assertIn("time estimate", previews["learn"])
        self.assertIn("needs 25 min", previews["explore"])
        trial = await what_should_i_do_next(**options, first_goal_id="fish")
        self.assertEqual(trial["session_plan"]["ordered_goal_ids"], ["fish", "visit"])
        self.assertIn("“Garden” would replace “Fish”, “Visit”", trial["first_goal_previews"]["garden"])
        self.assertIn("3 min free instead of 2", trial["first_goal_previews"]["garden"])
        self.assertEqual(trial["first_goal_previews"]["visit"], "Same goals, in a different order.")
        self.assertEqual(book.list_goals(), before)

    async def test_saved_clues_offer_only_valid_conditions_without_fetching_names(self):
        book = Journal(self.root / "companion.sqlite3")
        command = "hint river small rain 0 summer hexia"
        book.save_goal("bridge", "Under the bridge", 3, 10, False, bookmark=command)
        expected = {"habitat": "InlandRiver", "shadow_size": "Small", "weather": "rain",
                    "planet_hour": 0, "season": "summer", "biome": "planetoid.hexia"}
        with patch("petit_mcp.catalogue.fetch") as fetch:
            short = await what_should_i_do_next(minutes=5)
            self.assertEqual(short["bookmark_offer"]["sighting"], expected)
            label = "Inland river · Hexia · Small shadow · summer · rain · 00:00"
            self.assertEqual(short["bookmark_offer"]["sighting_label"], label)
            visit = await what_should_i_do_next(minutes=10, first_goal_id="bridge")
            self.assertEqual(visit["recommendations"][0]["sighting"], expected)
            self.assertEqual(visit["recommendations"][0]["sighting_label"], label)
            server.edit_goal("bridge", {"paused": True})
            saved, = server.list_goals("bridge")["goals"]
            self.assertTrue(saved["paused"])
            self.assertEqual(saved["sighting"], expected)
            self.assertEqual(server.list_goals("Inland river shadow 00:00")["goals"], [saved])
            self.assertEqual(saved["bookmark"], command)
            self.assertNotIn("sighting", book.list_goals()[0])
            server.edit_goal("bridge", {"paused": False})
            for note in ("hint river 25", "hint river near my house", "hint river rain snow"):
                book.save_goal("bridge", "Under the bridge", 3, 10, False, bookmark=note)
                plan = await what_should_i_do_next(minutes=10, first_goal_id="bridge")
                move = plan["recommendations"][0]
                self.assertEqual(move["bookmark"], note)
                self.assertNotIn("sighting", move)
                self.assertNotIn("sighting", server.list_goals("bridge")["goals"][0])
            fetch.assert_not_called()

    async def test_latest_bookmark_is_an_option_until_the_player_chooses(self):
        book = Journal(self.root / "companion.sqlite3")
        book.save_goal("garden", "Garden", 5, 10, False)
        book.save_goal("lamp", "Reading corner", 3, 12, False, note="Warm light", bookmark="Choose a lamp")
        book.save_goal("done", "Finished", 5, 3, True, bookmark="Already placed")
        original = book.list_goals()
        short = await what_should_i_do_next(minutes=10)
        self.assertEqual(short["session_plan"]["ordered_goal_ids"], ["garden"])
        offer = short["bookmark_offer"]
        self.assertEqual(offer["goal_id"], "lamp")
        self.assertEqual(offer["bookmark"], "Choose a lamp")
        self.assertEqual(offer["note"], "Warm light")
        self.assertTrue(offer["needs_time"])
        preferred = await what_should_i_do_next(minutes=10, first_goal_id="lamp")
        self.assertEqual(preferred["session_plan"]["ordered_goal_ids"], ["garden"])
        self.assertEqual(preferred["first_choice"]["status"], "outside_budget")
        for field in ("note", "bookmark", "bookmarked_at"):
            self.assertEqual(preferred["first_choice"][field], offer[field])
        self.assertNotIn("bookmark_offer", preferred)
        skipped = await what_should_i_do_next(minutes=10, first_goal_id="lamp", skip_goal_ids=["lamp"])
        self.assertNotIn("bookmark", skipped["first_choice"])
        self.assertNotIn("note", skipped["first_choice"])
        options = {"minutes": 10, "visit_estimates": {"lamp": 7}}
        trial = await what_should_i_do_next(**options)
        self.assertFalse(trial["bookmark_offer"]["needs_time"])
        self.assertIn("would replace “Garden”", trial["bookmark_offer"]["preview"])
        resumed = await what_should_i_do_next(**options, first_goal_id=offer["goal_id"])
        self.assertEqual(resumed["session_plan"]["ordered_goal_ids"], ["lamp"])
        self.assertEqual(resumed["session_plan"]["remaining_minutes"], 3)
        self.assertNotIn("bookmark", resumed["first_choice"])
        self.assertEqual(resumed["recommendations"][0]["bookmark"], "Choose a lamp")
        self.assertNotIn("bookmark_offer", resumed)
        for choice in ({"skip_goal_ids": ["lamp"]}, {"first_goal_id": "garden"}, {"skip_goal_ids": ["garden"]}):
            plan = await what_should_i_do_next(**options, **choice)
            self.assertNotIn("bookmark_offer", plan)
        self.assertEqual(book.list_goals(), original)

    async def test_try_a_different_goal_first_keeps_budget_and_saved_priorities(self):
        book = Journal(self.root / "companion.sqlite3")
        for key, priority, duration in [("garden", 5, 10), ("fish", 4, 8), ("gift", 3, 4), ("learn", 1, None)]:
            book.save_goal(key, key.title(), priority, duration, False)
        book.save_goal("done", "Completed goal", 5, 3, True)
        original = book.list_goals()
        plan = await what_should_i_do_next(minutes=15, first_goal_id="fish")
        self.assertEqual(plan["first_choice"], {"goal_id": "fish", "title": "Fish", "status": "scheduled"})
        self.assertEqual(plan["session_plan"]["ordered_goal_ids"], ["fish", "gift"])
        change = plan["first_choice_effect"]
        self.assertEqual(change["added_goal_ids"], ["fish"])
        self.assertEqual(change["displaced_goal_ids"], ["garden"])
        self.assertEqual(change["remaining_minutes_change"], 2)
        self.assertIn("“Fish” takes the place of “Garden”", change["summary"])
        same = await what_should_i_do_next(minutes=15, first_goal_id="gift", skip_goal_ids=["fish"],
                                           visit_estimates={"garden": 9})
        self.assertEqual(same["first_choice_effect"]["summary"], "Same goals as usual, in a different order.")
        changed = await what_should_i_do_next(minutes=15, first_goal_id="fish", skip_goal_ids=["gift"],
                                              visit_estimates={"garden": 7})
        self.assertEqual(changed["first_choice_effect"]["remaining_minutes_change"], 0)
        self.assertEqual(changed["first_choice_effect"]["displaced_goal_ids"], [])
        self.assertEqual(plan["session_plan"]["remaining_minutes"], 3)
        self.assertNotIn("next_first_goal", plan["session_plan"])
        self.assertEqual(plan["session_plan"]["next_added_goal"]["visit_minutes"], 22)
        for goal, status in [("learn", "needs_estimate"), ("done", "not_open"), ("fish", "outside_budget")]:
            short = await what_should_i_do_next(minutes=5, first_goal_id=goal)
            self.assertEqual(short["first_choice"]["status"], status)
            self.assertEqual(short["session_plan"]["ordered_goal_ids"], ["gift"])
        trial = await what_should_i_do_next(minutes=5, first_goal_id="learn", visit_estimates={"learn": 3})
        self.assertEqual(trial["session_plan"]["ordered_goal_ids"], ["learn"])
        skipped = await what_should_i_do_next(minutes=15, first_goal_id="fish", skip_goal_ids=["fish"])
        self.assertEqual(skipped["first_choice"]["status"], "skipped")
        self.assertNotIn("first_choice_effect", skipped)
        untimed = await what_should_i_do_next(first_goal_id="learn")
        self.assertEqual(untimed["recommendations"][0]["goal_id"], "learn")
        self.assertIn("first three goals", untimed["first_choice_effect"]["summary"])
        self.assertIsNone(untimed["first_choice_effect"]["remaining_minutes_change"])
        self.assertEqual(untimed["other_open_goals"], [{"goal_id": "gift", "title": "Gift", "estimated_minutes": 4}])
        usual = await what_should_i_do_next()
        self.assertEqual([row["goal_id"] for row in usual["recommendations"]], ["garden", "fish", "gift"])
        self.assertEqual(usual["other_open_goals"], [{"goal_id": "learn", "title": "Learn", "estimated_minutes": None}])
        self.assertFalse((await what_should_i_do_next(skip_goal_ids=["learn"])).get("other_open_goals"))
        self.assertFalse(plan.get("other_open_goals"))
        self.assertEqual((await what_should_i_do_next(minutes=15))["session_plan"]["ordered_goal_ids"], ["garden", "gift"])
        self.assertEqual(book.list_goals(), original)

    async def test_shortest_longer_visit_that_changes_the_first_goal(self):
        book = Journal(self.root / "companion.sqlite3")
        for key, priority, duration in [("garden", 5, 15), ("bake", 4, 9), ("visit", 3, 8),
                                        ("water", 2, 5), ("fish", 1, 6), ("learn", 5, None)]:
            book.save_goal(key, key.title(), priority, duration, False)

        async def budget(minutes, **options):
            return (await what_should_i_do_next(minutes=minutes, **options))["session_plan"]

        self.assertEqual((await budget(4))["next_first_goal"]["goal_id"], "water")
        short = await budget(5)
        self.assertEqual(short["ordered_goal_ids"], ["water"])
        self.assertEqual(short["next_first_goal"], {"goal_id": "visit", "title": "Visit", "estimated_minutes": 8})
        self.assertEqual((await budget(7))["ordered_goal_ids"], ["water"])
        self.assertEqual((await budget(8))["ordered_goal_ids"], ["visit"])
        # Five minutes of watering plus an eight-minute visit looks like thirteen.
        # At thirteen, baking takes priority and only four minutes remain.
        self.assertEqual(short["next_added_goal"], {"goal_id": "bake", "title": "Bake",
                                                     "estimated_minutes": 9, "visit_minutes": 14})
        self.assertEqual((await budget(13))["ordered_goal_ids"], ["bake"])
        self.assertEqual((await budget(14))["ordered_goal_ids"], ["bake", "water"])
        # Visiting too requires baking, then gardening. Timing only the added task would lose watering.
        self.assertEqual(short["minutes_to_include"], {"garden": 20, "bake": 14, "visit": 37, "fish": 43})
        for goal, total in short["minutes_to_include"].items():
            self.assertTrue({"water", goal}.issubset((await budget(total))["ordered_goal_ids"]))
            self.assertFalse({"water", goal}.issubset((await budget(total - 1))["ordered_goal_ids"]))
        pinned = await budget(5, first_goal_id="visit", skip_goal_ids=["fish"], visit_estimates={"visit": 7})
        self.assertEqual(pinned["minutes_to_include"]["visit"], 12)
        self.assertNotIn("fish", pinned["minutes_to_include"])
        self.assertNotIn("next_added_goal", await budget(4))
        self.assertNotIn("next_added_goal", await budget(1440))
        self.assertNotIn("next_first_goal", await budget(15))
        revised = await budget(5, skip_goal_ids=["visit"], visit_estimates={"garden": 9})
        self.assertEqual(revised["next_first_goal"]["goal_id"], "garden")
        self.assertEqual(revised["next_added_goal"]["goal_id"], "garden")
        huge = await budget(1440, visit_estimates={"garden": 1440})
        self.assertNotIn("next_added_goal", huge)
        self.assertNotIn("minutes_to_include", huge)
        self.assertEqual(await budget(5), short)

    def test_find_stock_distinguishes_home_sections_and_dated_board(self):
        self.assertEqual(find_shop_stock("pepper")["seed_board"]["status"], "no_observation")
        # Without a saved display, an assistant would otherwise tell the player that no shop sells it.
        self.assertIn("browse_shops", find_shop_stock("pepper")["next"])
        shop = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "kind": "shop",
                "facts": {"seeds": [{"name": "Pepper Seeds", "id": 14}], "crop_refresh_end_unix": "2"}}
        save(self.root / "shop.json", shop)
        match = {"name": "Pepper Seeds", "id": 14, "visit_code": "fixture-current", "stale_period": False}
        board = {"source": "Starmigo", "observed_at": "2026-01-01T10:00:00+00:00", "kind": "seed_list",
                 "facts": {"entries": [match, {**match, "visit_code": "fixture-stale", "stale_period": True}]}}
        save(self.root / "seed_list.json", board)
        result = find_shop_stock(" PEPPer ")
        self.assertEqual(result["home_seeds"]["matches"], [{"name": "Pepper Seeds", "id": 14}])
        self.assertEqual(result["home_goods"]["status"], "section_unavailable")
        self.assertEqual(result["seed_board"]["observed_at"], board["observed_at"])
        self.assertEqual(result["seed_board"]["matches"], [match])
        self.assertEqual(result["seed_board"]["stale_matches_excluded"], 1)
        self.assertEqual(find_shop_stock("14")["seed_board"], result["seed_board"])
        self.assertEqual(find_shop_stock("honey")["home_seeds"]["matching_rows"], 0)

    def test_find_stock_keeps_seed_filter_scope_on_current_and_expired_results(self):
        matching = {"id": "014", "name": "Pepper Seeds", "visit_code": "fixture-current", "stale_period": False}
        board = {"source": "Starmigo", "observed_at": "2026-01-01T10:00:00+00:00", "kind": "seed_list",
                 "facts": {"filter_item_id": "014", "entries": [matching]}}
        path = self.root / "seed_list.json"
        save(path, board)
        filtered = find_shop_stock("14")["seed_board"]
        self.assertEqual(filtered["board_filtered_to_item_id"], "014")
        self.assertEqual(filtered["matches"], [])
        self.assertIn("filter cleared", filtered["action"])
        self.assertEqual(find_shop_stock("pepper")["seed_board"]["matches"], [matching])

        board["facts"]["board_refresh_end_unix"] = 1
        save(path, board)
        expired = find_shop_stock("014")["seed_board"]
        self.assertEqual(expired["status"], "period_expired")
        self.assertEqual(expired["board_filtered_to_item_id"], "014")
        self.assertEqual(expired["previous_matches"], [{"id": "014", "name": "Pepper Seeds"}])

    def test_find_stock_keeps_previous_matches_when_a_partial_shop_omits_the_shelf(self):
        from petit_mcp import shop_stock

        shelf_at = "2026-01-01T10:00:00.000000+00:00"
        with server.journal().open() as db:
            shop_stock.remember(db, [shop_stock.reading("seeds", shelf_at, [{"name": "Pepper Seeds", "id": 14}])])
        shop = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "kind": "shop",
                "facts": {"crops": [{"name": "Wheat", "id": 5, "unit_price": 7}]}}
        save(self.root / "shop.json", shop)
        seeds = find_shop_stock("pepper")["home_seeds"]
        self.assertEqual(seeds["status"], "historical_shelf")
        self.assertEqual(seeds["observed_at"], shelf_at)
        self.assertEqual(seeds["matches"], [])
        self.assertEqual(seeds["previous_matches"], [{"name": "Pepper Seeds", "id": "14"}])

        save(self.root / "shop.json", {**shop, "facts": {**shop["facts"], "seeds": []}})
        current = find_shop_stock("pepper")["home_seeds"]
        self.assertEqual(current["observed_at"], shop["observed_at"])
        self.assertEqual(current["matches"], [])
        self.assertNotIn("previous_matches", current)

    async def test_buyer_advice_uses_the_earlier_deadline_and_explains_expired_listings(self):
        self.market()
        board = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "visit": "single-read",
                 "kind": "crop_list", "facts": {"board_refresh_end_unix": 4102444700, "entries": [
                     {"id": 14, "name": "Test crop", "unit_price": 17, "stale_period": False, "visit_code": "Garden"}]}}
        save(self.root / "crop_list.json", board)
        planned = await what_should_i_do_next(crop="Test crop", quantity=3)
        self.assertEqual(planned["recommendations"][0]["expires_unix"], 4102444700)
        board["facts"]["board_refresh_end_unix"] = 1
        save(self.root / "crop_list.json", board)
        planned = await what_should_i_do_next(crop="Test crop", quantity=3)
        self.assertIn("expired", planned["recommendations"][0]["reason"])
        self.assertIn("expired", planned["recommendations"][0]["action"])
        self.assertIn("Refresh", planned["recommendations"][0]["action"])
        self.assertNotIn("Garden", str(planned["recommendations"]))

    async def test_board_can_supply_the_only_bid_without_inventing_home_savings(self):
        self.market()
        board = {"source": "Starmigo", "observed_at": "2026-01-02T00:00:00+00:00", "visit": "single-read",
                 "kind": "crop_list", "facts": {"entries": [
                     {"id": 18, "name": "Turnip", "unit_price": 17, "stale_period": False},
                     {"id": "18", "name": "Turnip", "unit_price": 90, "stale_period": True}]}}
        save(self.root / "crop_list.json", board)
        offers = find_crop_buyers("turnip", 3)
        self.assertEqual(offers["status"], "board_bids_only")
        self.assertEqual(offers["matching_listings"], 1)
        self.assertEqual(offers["alternatives"][0]["proceeds"], 51)
        self.assertIsNone(offers["alternatives"][0]["gain_over_home"])
        self.assertIsNone(offers["home_unit_bid"])
        watch_crop_price("Turnip", 15)
        self.assertEqual(list_crop_watches()["watches"][0]["location"], "board")
        self.assertIn("51", (await what_should_i_do_next(crop="Turnip", quantity=3))["recommendations"][0]["reason"])
        board["facts"]["entries"].append({"id": 19, "name": "Turnip", "unit_price": 22, "stale_period": False})
        save(self.root / "crop_list.json", board)
        self.assertEqual(find_crop_buyers("Turnip")["status"], "choose_crop_id")
        move = (await what_should_i_do_next(crop="Turnip"))["recommendations"][0]
        self.assertEqual({str(choice["id"]) for choice in move["choices"]}, {"18", "19"})
        self.assertNotIn("unit_bid", move)
        self.assertEqual(list_crop_watches()["watches"][0]["status"], "choose_crop_id")
        self.assertEqual(find_crop_buyers("19")["alternatives"][0]["unit_bid"], 22)

    def test_a_named_home_bid_without_an_item_id_cannot_be_joined_to_an_anonymous_listing(self):
        self.market()
        row = {"id": None, "name": "Unnamed variety", "unit_price": 4}
        common = {"source": "Starmigo", "visit": "same", "observed_at": "2026-01-02T00:00:00Z"}
        save(self.root / "shop.json", {**common, "kind": "shop", "facts": {"crop_refresh_end_unix": 4102444800, "crops": [row]}})
        save(self.root / "crop_list.json", {**common, "kind": "crop_list", "facts": {"entries": [
            {**row, "name": "Different crop", "unit_price": 100, "stale_period": False}]}})
        answer = find_crop_buyers("Unnamed variety")
        self.assertEqual(answer["home_unit_bid"], 4)
        self.assertFalse(answer["board_compared"])
        self.assertEqual(answer["alternatives"], [])

    async def test_price_watch_names_the_goal_that_would_run_past_the_deadline(self):
        self.market(end=int(datetime.now().timestamp()) + 600)
        watch_crop_price("Test Crop", 18)
        server.save_goal("water", "Water the garden", priority=5, minutes=3)
        server.save_goal("fish", "Go fishing", minutes=10)
        timed = await what_should_i_do_next(minutes=15)
        watch = timed["recommendations"][0]
        self.assertEqual(watch["check_before_goal_id"], "fish")
        self.assertIn("Check before “Go fishing”", watch["reason"])
        self.assertEqual(timed["session_plan"]["ordered_goal_ids"], ["water", "fish"])
        self.assertEqual(timed["session_plan"]["remaining_minutes"], 2)
        swapped = await what_should_i_do_next(minutes=15, first_goal_id="fish", visit_estimates={"fish": 8})
        self.assertEqual(swapped["recommendations"][0]["check_before_goal_id"], "water")
        shorter = await what_should_i_do_next(minutes=15, visit_estimates={"fish": 4})
        self.assertNotIn("check_before_goal_id", shorter["recommendations"][0])
        skipped = await what_should_i_do_next(minutes=15, skip_goal_ids=["fish"])
        self.assertNotIn("check_before_goal_id", skipped["recommendations"][0])
        untimed = await what_should_i_do_next()
        self.assertEqual(untimed["recommendations"][0]["check_before_goal_id"], "fish")
        server.save_goal("water", "Water the garden", priority=5)
        unknown = await what_should_i_do_next()
        self.assertEqual(unknown["recommendations"][0]["goal_id"], "water")
        self.assertNotIn("check_before_goal_id", next(r for r in unknown["recommendations"] if "watch" in r))

    async def test_a_crop_named_in_german_finds_its_english_reading(self):
        self.market()
        grade = lambda identity, eng, deu: {"item": [{"ref": identity, "name": {"eng": eng, "deu": deu}}], "grade": {"eng": "Regular"}, "sell": 9}
        rows = [grade("crop.14", "Test crop", "Testpflanze"), grade("crop.31", "Pond reed", "Teichrohr"),
                grade("crop.32", "Twin", "Zwilling"), grade("crop.33", "Twin two", "Zwilling")]
        asked = []

        async def public(path, params, *_):
            asked.append((path, params))
            return {"status": "ok", "data": {"sections": [{"rows": rows}]}} if path == "/datasets/crop-grades" else {"status": "source_unavailable"}

        # Another test may have kept the real table in memory.
        with patch("petit_mcp.catalogue._responses", OrderedDict()), patch("petit_mcp.catalogue._read_public_reference", public):
            history = await server.crop_price_history_and_times("Testpflanze")
            self.assertEqual((history["query"], history["item_id"], history["timeline"][0]["unit_bid"]), ("Test crop", "14", 10))
            buyers = await server.crop_buyers_and_weeks("Testpflanzen", 3)
            self.assertEqual((buyers["crop"], buyers["alternatives"][0]["unit_bid"]), ("Test crop", 20))
            sale = await server.plan_harvest_sale([HarvestStack(crop="Testpflanze", quantity=2)])
            self.assertEqual(sale["home"]["total_proceeds"], 20)
            visit = await what_should_i_do_next(crop="Testpflanze", quantity=3)
            self.assertIn("30 more", visit["recommendations"][0]["reason"])
            saved = await server.watch_crop_in_any_language("Testpflanze", 15)
            self.assertEqual(saved["crop"], "Test crop")
            self.assertEqual(list_crop_watches()["watches"][0]["status"], "target_met")
            self.assertEqual((await server.crop_watches_in_any_language("Testpflanze", 25))["preview"]["status"], "below_target")
            self.assertTrue((await server.forget_crop_in_any_language("Testpflanze"))["deleted"])
            # Two crops share this name, and nobody sells the reed today. Neither becomes the other crop.
            for unknown in ("Zwilling", "Teichrohr", "Turnip"):
                self.assertEqual((await server.crop_price_history_and_times(unknown))["status"], "no_matching_crop_in_range")
            self.assertEqual((await server.watch_crop_in_any_language("Zwilling", 15))["crop"], "Zwilling")
        self.assertNotIn("pflanze", str(asked).casefold())

    async def test_a_saved_watch_says_who_can_notify_the_player(self):
        async with create_connected_server_and_client_session(server.mcp._mcp_server) as client:
            empty = await client.call_tool("list_crop_watches")
            saved = await client.call_tool("watch_crop_price", {"crop": "Test Crop", "minimum_unit_bid": 18})
        for result in (empty, saved):
            self.assertIn("can't message the player first", result.structuredContent["notifications"])
            self.assertIn("#crop-price-notifications", result.structuredContent["notifications"])

    async def test_watch_matches_current_board_or_home_and_expires(self):
        self.market()
        watch_crop_price("Test Crop", 20)
        watch_crop_price("test crop", 18)
        hit, = list_crop_watches()["watches"]
        self.assertEqual(hit["item_id"], "14")
        trial = list_crop_watches("14", 21)
        self.assertEqual(trial["preview"]["status"], "below_target")
        self.assertNotIn("watches", trial)
        with self.assertRaises(ValueError):
            list_crop_watches("14")
        with self.assertRaises(ValueError):
            list_crop_watches(minimum_unit_bid=20)
        self.assertEqual((hit["location"], hit["unit_bid"], hit["status"]), ("board", 20, "target_met"))
        self.assertEqual((await what_should_i_do_next())["recommendations"][0]["watch"], hit)
        self.market(visit="separate")
        self.assertEqual(list_crop_watches()["watches"][0]["status"], "needs_board_read")
        watch_crop_price("test crop", 10)
        self.assertEqual(list_crop_watches()["watches"][0]["location"], "home")
        self.market(end="2")
        self.assertEqual(list_crop_watches()["watches"][0]["status"], "needs_fresh_prices")
        self.assertNotIn("watch", (await what_should_i_do_next())["recommendations"][0])
        self.assertTrue(forget_crop_watch("Test Crop")["deleted"])
        self.assertEqual(list_crop_watches()["watches"], [])
