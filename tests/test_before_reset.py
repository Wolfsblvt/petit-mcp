"""Verify that reset planning keeps game days, rotation and trades on their own clocks."""

import unittest
from datetime import UTC, datetime, timedelta
from tempfile import TemporaryDirectory
from unittest.mock import ANY, patch

from petit_mcp import before_reset, catalogue, daily_tasks, saved_tasks, server
from petit_mcp.before_reset import ClockReport, VisitClock
from petit_mcp.harvest import HarvestStack
from petit_mcp.planning import PlayPreferences


NOW = datetime(2026, 12, 27, 4, 50, tzinfo=UTC)
CALENDAR = {"seasons": [], "market": [
    {"start": "2026-12-20T06:00:00", "end": "2026-12-27T05:59:59", "groups": [{"crops": ["Potato"]}]},
    {"start": "2026-12-27T06:00:00", "end": "2027-01-03T05:59:59", "groups": [{"crops": ["Rice"]}]},
]}
REWARD = [{"qty": 1, "name": {"eng": "Snowspring Archiboo"}}]
TASKS = {"sections": [{"id": "footprints", "rows": [
    {"task": "Open catch", "goal": "Catch a fish", "reward": REWARD},
    {"task": "Old gift", "goal": "Give a gift", "reward": REWARD},
    {"task": "Unknown visit", "goal": "Visit a Neighbor", "reward": REWARD},
    {"task": "Claimed", "goal": "Water crops", "reward": REWARD},
    {"task": "Ordinary", "goal": "Check the orchard"},
]}]}


def public_reference(path, **_):
    return {"status": "ok", "data": {"/datasets/calendar": CALENDAR, "/datasets/daily-tasks": TASKS,
                                     "/search-index": [{"id": "recipe.0", "name": "Unrelated dish"}]}[path]}


class BeforeReset(unittest.IsolatedAsyncioTestCase):
    async def test_daily_reset_is_visible_when_a_timed_event_expires_later(self):
        reset = NOW + timedelta(minutes=10)
        event_close = reset + timedelta(minutes=30)
        activities = {"status": "time_checked", "activities": [{
            "status": "open", "name": "Sample event", "published_time": "Server Time",
            "action": "Check the event in game.", "ends_at_exclusive": event_close.isoformat(),
        }]}
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference), \
                patch("petit_mcp.catalogue.event_activity_opportunities", return_value=activities):
            answer = await before_reset.plan(ClockReport(game_server="europe", local_timezone="UTC"),
                                             None, None, None, None, "eng", return_at=reset, now=NOW)

        reset_action = next(action for action in answer["actions"] if action["kind"] == "reset")
        event_action = next(action for action in answer["actions"] if action["kind"] == "event_activity")
        self.assertEqual(reset_action["deadline_local"], reset.isoformat())
        self.assertTrue(reset_action["expires_before_return"])
        self.assertEqual(event_action["deadline_local"], event_close.isoformat())
        self.assertFalse(event_action["expires_before_return"])

    async def test_confirmed_daily_action_already_at_reset_avoids_a_duplicate_reminder(self):
        checklist = daily_tasks.Checklist(source="screenshot", observed_at=NOW - timedelta(minutes=5),
                                          tasks=[{"board": "footprints", "title": "Open catch", "done": False}])
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            answer = await before_reset.plan(ClockReport(game_server="europe"), None, None, checklist, None,
                                             "eng", return_at=NOW + timedelta(minutes=10), now=NOW)

        self.assertEqual(answer["actions"][0]["kind"], "footprints")
        self.assertEqual(answer["actions"][0]["deadline_local"], answer["reset"]["next_local"])
        self.assertNotIn("reset", [action["kind"] for action in answer["actions"]])

    async def test_return_time_is_separate_from_play_budget_and_includes_exact_expiry(self):
        reset = NOW + timedelta(minutes=10)
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            plan = await before_reset.plan(
                ClockReport(game_server="europe", local_timezone="UTC"), 2,
                None, None, None, "eng", return_at=reset, now=NOW)
            no_return = await before_reset.plan(
                ClockReport(game_server="europe", local_timezone="UTC"), 2,
                None, None, None, "eng", now=NOW)

        action = plan["actions"][0]
        self.assertEqual(action["kind"], "reset")
        self.assertFalse(action["deadline_within_visit"])
        self.assertTrue(action["expires_before_return"])
        self.assertEqual(plan["return_at_local"], reset.isoformat())
        self.assertNotIn("return_at_local", no_return)
        self.assertNotIn("expires_before_return", no_return["actions"][0])

    def test_the_reset_evidence_says_which_game_day_it_is_now(self):
        report = ClockReport(game_server="europe", local_timezone="Europe/Berlin")
        before = VisitClock.from_report(report, datetime(2026, 3, 1, 4, 20, tzinfo=UTC)).reset_evidence(report)
        after = VisitClock.from_report(report, datetime(2026, 3, 1, 5, 10, tzinfo=UTC)).reset_evidence(report)
        self.assertIn("It is Sun 01 Mar 05:20 (Europe/Berlin). This game day began Sat 28 Feb 06:00", before["in_words"])
        self.assertIn("next reset is Sun 01 Mar 06:00, in 0 h 40 min", before["in_words"])
        self.assertIn("This game day began Sun 01 Mar 06:00", after["in_words"])
        unknown = ClockReport()
        self.assertNotIn("in_words", VisitClock.from_report(unknown, datetime(2026, 3, 1, tzinfo=UTC)).reset_evidence(unknown))

    async def test_python_mcp_reports_deadlines_that_pass_before_return(self):
        now = NOW
        reset = now + timedelta(minutes=10)
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference), \
                patch("petit_mcp.before_reset.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = now
            _, result = await server.mcp.call_tool("plan_before_reset", {
                "clock": {"game_server": "europe", "local_timezone": "UTC", "next_reset_at": reset.isoformat()},
                "minutes": 2,
                "return_at": reset.isoformat(),
                "use_saved_plan": False,
            })

        self.assertEqual(result["return_at_local"], reset.isoformat())
        self.assertFalse(result["actions"][0]["deadline_within_visit"])
        self.assertTrue(result["actions"][0]["expires_before_return"])

    async def test_saved_plan_uses_selected_planet_and_prices_only_counted_surplus(self):
        role = {"uid": "42", "server": "garden"}
        other = {**role, "uid": "43"}
        counted = NOW - timedelta(minutes=5)
        crops = [(8, "Potato"), (9, "Rice"), (10, "Wheat"), (11, "Corn")]
        shop = {"visit": "fixture", "observed_at": counted.isoformat(), "crop_period_expired": False,
                "facts": {"crops": [{"id": item, "name": name, "unit_price": 5} for item, name in crops],
                          "crop_refresh_end_unix": int((NOW + timedelta(minutes=8)).timestamp())}}
        grades = {"sections": [{"rows": [{"item": [{"ref": f"crop.{item}", "name": {"eng": name}}]}
                                       for item, name in crops]}]}
        recipe = {"status": "ok", "requirements": [{"label": "Potato", "quantity": 2,
                                                    "alternatives": [{"id": "crop.8"}]}]}

        def public_data(path, **params):
            if path == "/datasets/crop-grades":
                return {"status": "ok", "data": grades}
            return public_reference(path, **params)

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                patch("petit_mcp.recipes.plan", return_value=recipe), \
                patch("petit_mcp.server.datetime", wraps=datetime) as planner_clock, \
                patch("petit_mcp.market.datetime", wraps=datetime) as market_clock, \
                patch.object(server, "get_market_observation", return_value=shop):
            planner_clock.now.return_value = market_clock.now.return_value = NOW
            book = server.journal()
            book.update_preferences(PlayPreferences(default_minutes=15))
            for planet, title in ((role, "Open catch"), (other, "Claimed")):
                saved_tasks.save(book, server.PlanetRole(**planet), daily_tasks.Checklist(
                    source="screenshot", observed_at=counted,
                    tasks=[{"board": "footprints", "title": title, "done": False}]), None)
            book.record_bag_counts(**role, counts={"crop.8": 6, "crop.9": 5}, observed_at=counted)
            book.record_bag_counts(**role, counts={"crop.10": 4}, observed_at=NOW + timedelta(minutes=1))
            book.record_bag_counts(**other, counts={"crop.11": 20}, observed_at=counted)
            book.save_goal("stew", "Make stew", 2, None, False, crafts={"stew": 1})
            book.save_goal("bread", "Make bread", 3, None, True, crafts={"bread": 2})
            server.record_neighbor_visit(**role, name="Rose", visited_at=counted + timedelta(minutes=1), gift="Rice")
            request = {"planet": role, "clock": {"game_server": "europe"}, "home_only": True}
            _, answer = await server.mcp.call_tool("plan_before_reset", {**request, "gift_reserves": {"crop.8": 1}})
            board = {"visit": shop["visit"], "observed_at": (NOW + timedelta(seconds=90)).isoformat(), "facts": {
                "entries": [{"id": 8, "name": "Potato", "unit_price": 9, "visit_code": "buyer", "stale_period": False}],
                "board_refresh_end_unix": int((NOW + timedelta(minutes=5)).timestamp())}}
            with patch.object(server, "get_market_observation", side_effect=lambda kind: shop if kind == "shop" else board):
                combined = {**request, "home_only": False, "gift_reserves": {"crop.8": 1}}
                _, waiting = await server.mcp.call_tool("plan_before_reset", combined)
                planner_clock.now.return_value = market_clock.now.return_value = NOW + timedelta(seconds=90)
                _, available = await server.mcp.call_tool("plan_before_reset", combined)
                planner_clock.now.return_value = market_clock.now.return_value = NOW
            _, short = await server.mcp.call_tool("plan_before_reset", {
                **request, "gift_reserves": {"crop.9": 6, "crop.10": 2, "forage.3": 1},
            })
            _, recount_only = await server.mcp.call_tool("plan_before_reset", {
                **request, "keep": {"crop.8": 6}, "gift_reserves": {"crop.8": 1},
            })
            _, explicit = await server.mcp.call_tool("plan_before_reset", {
                **request, "harvest": [{"crop": "11", "quantity": 2}],
                "checklist": {"source": "player_report", "observed_at": counted.isoformat(), "tasks": []},
            })

        self.assertEqual(answer["minutes_available"], 15)
        self.assertEqual(waiting["harvest_bid"]["buyer_comparison_status"], "board_observation_pending")
        self.assertEqual(waiting["harvest_bid"]["home"]["total_proceeds"], 15)
        self.assertEqual(waiting["harvest_bid"]["complete_trips"], [])
        self.assertIn("Check the board observation time", waiting["actions"][0]["action"])
        self.assertEqual(waiting["actions"][0]["deadline_local"], (NOW + timedelta(minutes=8)).isoformat())
        # The four Wheat also become current after the first minute and sell at home.
        self.assertEqual(available["harvest_bid"]["complete_trips"][0]["total_proceeds"], 47)
        self.assertNotIn("future_counts", available["recorded_harvest"])
        self.assertEqual(available["actions"][0]["deadline_local"], (NOW + timedelta(minutes=5)).isoformat())
        self.assertEqual(waiting["recorded_harvest"]["keep_breakdown"]["crop.8"]["keep_quantity"], 3)
        self.assertEqual(answer["saved_board"]["planet"], role)
        self.assertEqual(answer["snowfall_footprints"]["potential_archiboos"], 1)
        self.assertIn("Catch a fish", answer["actions"][1]["action"])
        bag = answer["recorded_harvest"]
        self.assertEqual(bag["recipe_reserve"]["crafts_by_recipe"], {"stew": 1})
        self.assertEqual(bag["keep_breakdown"]["crop.8"]["keep_quantity"], 3)
        short_bag = short["recorded_harvest"]
        rice = short_bag["keep_breakdown"]["crop.9"]
        self.assertEqual(rice["keep_quantity"], 5)
        self.assertEqual(rice["gift_quantity"], 5)
        self.assertIn("1 short for gifts", rice["summary"])
        self.assertEqual(rice["extra_for_minimum"], 0, rice)
        self.assertEqual(rice["unallocated"], 0)
        recount = short_bag["gift_reserve_checks"]["crop.9"].pop("recount")
        self.assertEqual(recount["gifted_at"], (counted + timedelta(minutes=1)).isoformat())
        self.assertIn("Recount Rice before relying on the 6 set aside", short["actions"][0]["action"])
        self.assertEqual(short_bag["gift_reserve_checks"], {
            "crop.9": {"requested": 6, "counted": 5, "minimum_shortfall": 1},
            "crop.10": {"requested": 2, "action": ANY},
            "forage.3": {"requested": 1, "action": ANY},
        })
        self.assertEqual(short["harvest_bid"]["home"]["total_proceeds"], 20)
        self.assertIn("1 short", short["actions"][0]["action"])
        self.assertIn("forage.3", short["actions"][0]["action"])
        self.assertNotIn("gift_reserve_checks", bag)
        self.assertEqual({row["item_id"]: row["status"] for row in bag["stacks"]},
                         {"crop.8": "priced", "crop.9": "recount_needed"})
        self.assertEqual([row["item_id"] for row in bag["future_counts"]], ["crop.10"])
        self.assertEqual(answer["harvest_bid"]["home"]["total_proceeds"], 15)
        self.assertEqual(answer["actions"][0]["kind"], "market")
        sale_action = answer["actions"][0]["action"]
        self.assertIn("priced surplus", sale_action)
        self.assertIn("Recount Rice", sale_action)
        self.assertIn("crop.10", sale_action)
        self.assertEqual(recount_only["harvest_bid"]["status"], "needs_bag_recount")
        self.assertIn("Recount Rice", recount_only["actions"][-1]["action"])
        self.assertIn("crop.10", recount_only["actions"][-1]["action"])
        self.assertEqual(explicit["harvest_bid"]["home"]["total_proceeds"], 10)
        self.assertNotIn("saved_bag_note", explicit["harvest_bid"])
        self.assertNotIn("recorded_harvest", explicit)
        self.assertNotIn("saved_board", explicit)

    def test_event_activity_clock_uses_server_wall_time_and_exclusive_cutoff(self):
        open_at_half_past = catalogue.event_activity_opportunities(
            datetime(2026, 12, 31, 23, 30, tzinfo=UTC), before_reset.timezone(timedelta(hours=1)), "eng")
        after_bazaar = catalogue.event_activity_opportunities(
            datetime(2027, 1, 1, 1, 0, tzinfo=UTC), before_reset.timezone(timedelta(hours=1)), "eng")
        names_open = [row["name"] for row in open_at_half_past["activities"] if row["status"] == "open"]
        names_later = [row["name"] for row in after_bazaar["activities"] if row["status"] == "open"]
        self.assertEqual(names_open[:2], ["Bazaar Fireworks Show", "Fireworks with Neighbors"])
        self.assertNotIn("Bazaar Fireworks Show", names_later)
        self.assertIn("Fireworks with Neighbors", names_later)
        self.assertEqual(after_bazaar["game_server_time"], "2027-01-01T02:00:00+01:00")
        unknown = catalogue.event_activity_opportunities(datetime.now(UTC), None, "eng")
        self.assertEqual(unknown["status"], "server_clock_unknown")

    def test_return_warning_distinguishes_an_activity_wholly_during_absence(self):
        now = datetime(2026, 12, 31, 20, tzinfo=UTC)  # 21:00 on Europe server
        returned = now + timedelta(hours=5)
        plan = catalogue.event_activity_opportunities(now, before_reset.timezone(timedelta(hours=1)), "eng", returned)
        by_name = {row["name"]: row for row in plan["activities"]}

        bazaar = by_name["Bazaar Fireworks Show"]
        self.assertEqual(bazaar["status"], "upcoming")
        self.assertEqual(bazaar["return_status"], "opens_and_closes_before_return")
        self.assertIn("It is not open now.", bazaar["return_warning"])
        self.assertEqual(by_name["Fireworks with Neighbors"]["status"], "open")
        self.assertNotIn("return_warning", by_name["Fireworks with Neighbors"])
        jumpstart = by_name["Jumpstart the New Year"]
        self.assertEqual(jumpstart["status"], "upcoming")
        self.assertNotIn("return_warning", jumpstart)

    def test_return_after_two_days_includes_tomorrows_workout(self):
        zone = before_reset.timezone(timedelta(hours=1))
        now = datetime(2026, 12, 31, 2, tzinfo=UTC)
        returned = datetime(2027, 1, 2, 5, tzinfo=UTC)
        plan = catalogue.event_activity_opportunities(now, zone, "deu", returned)
        workout = next(row for row in plan["activities"] if row["name"] == "Mit Schwung ins neue Jahr")
        self.assertIn("bei deiner Rückkehr vorbei", workout["return_warning"])

    def test_return_warning_for_open_activity_obeys_the_exclusive_end(self):
        zone = before_reset.timezone(timedelta(hours=1))
        now = datetime(2026, 12, 31, 23, 30, tzinfo=UTC)
        closes = datetime(2027, 1, 1, 1, tzinfo=zone).astimezone(UTC)
        before_close = catalogue.event_activity_opportunities(now, zone, "eng", closes)
        after_close = catalogue.event_activity_opportunities(now, zone, "eng", closes - timedelta(minutes=1))
        bazaar = next(row for row in before_close["activities"] if row["name"] == "Bazaar Fireworks Show")
        still_open = next(row for row in after_close["activities"] if row["name"] == "Bazaar Fireworks Show")
        self.assertEqual(bazaar["return_status"], "closes_before_return")
        self.assertNotIn("return_warning", still_open)
        self.assertNotIn("return_status", catalogue.event_activity_opportunities(now, zone, "eng")["activities"][0])

    async def test_before_reset_plan_carries_activity_windows_into_deadline_order(self):
        now = datetime(2026, 12, 31, 23, 30, tzinfo=UTC)
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            answer = await before_reset.plan(ClockReport(game_server="europe", local_timezone="Europe/Berlin"),
                                             None, None, None, None, "eng", now=now)
        self.assertEqual(answer["event_activities"]["status"], "time_checked")
        self.assertEqual(answer["actions"][0]["kind"], "event_activity")
        self.assertIn("Bazaar Fireworks Show", answer["actions"][0]["action"])
        self.assertIn("Server Time", answer["actions"][0]["action"])
        self.assertEqual(answer["event_activities"]["personal_completion_and_eligibility"], "unknown")

    async def test_mcp_return_warning_keeps_unavailable_activity_out_of_actions(self):
        now = datetime(2026, 12, 31, 20, tzinfo=UTC)
        returned = now + timedelta(hours=5)
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            answer = await before_reset.plan(ClockReport(game_server="europe"), None, None, None, None, "eng",
                                             return_at=returned, now=now)

        event_actions = [item for item in answer["actions"] if item["kind"] == "event_activity"]
        self.assertFalse(any("Bazaar Fireworks Show" in item["action"] for item in event_actions))
        bazaar = next(row for row in answer["event_activities"]["activities"] if row["name"] == "Bazaar Fireworks Show")
        self.assertEqual(bazaar["status"], "upcoming")
        self.assertEqual(bazaar["return_status"], "opens_and_closes_before_return")
        self.assertIn("It is not open now.", bazaar["return_warning"])

    async def test_event_plan_limits_current_actions_and_localizes_german(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            for server in ("europe", None):
                for date in (datetime(2026, 10, 1, tzinfo=UTC), datetime(2027, 1, 5, tzinfo=UTC)):
                    answer = await before_reset.plan(ClockReport(game_server=server),
                                                     15, None, None, None, "deu", now=date)
                    self.assertNotIn("event_activities", answer)
            now = datetime(2027, 1, 1, 1, tzinfo=UTC)
            answer = await before_reset.plan(ClockReport(game_server="europe"),
                                             15, None, None, None, "deu", now=now)
            unknown = await before_reset.plan(ClockReport(), 15, None, None, None, "deu", now=now)
        actions = [item["action"] for item in answer["actions"] if item["kind"] == "event_activity"]
        self.assertIn("Auf deinem Spielserver geöffnet · Feuerwerk mit Nachbarn", actions[0])
        self.assertNotIn("Basar", str(answer["event_activities"]))
        self.assertFalse(any("Schwung" in action for action in actions))
        self.assertTrue(any(row["status"] == "upcoming" and "Schwung" in row["name"]
                            for row in answer["event_activities"]["activities"]))
        self.assertEqual(unknown["event_activities"]["status"], "server_clock_unknown")

    async def test_snowfall_reward_takes_the_earlier_deadline_over_an_ordinary_footprint(self):
        closing = datetime(2027, 2, 21, 22, tzinfo=UTC)
        now = closing - timedelta(minutes=10)
        report = {"source": "screenshot", "observed_at": now.isoformat(), "tasks": [
            {"board": "footprints", "title": "Ordinary", "done": False},
            {"board": "footprints", "title": "Open catch", "done": False},
        ]}
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference), \
                patch("petit_mcp.before_reset.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = now
            request = {"clock": {"game_server": "europe"}, "checklist": report, "minutes": 15,
                       "snow": {"snow_on_ground": True, "built_this_game_day": 1, "free_placements": 1}}
            _, before = await server.mcp.call_tool("plan_before_reset", request)
            planner_time.now.return_value = closing
            _, after = await server.mcp.call_tool("plan_before_reset", request)

        self.assertEqual(before["snowfall_footprints"]["potential_archiboos"], 1)
        self.assertEqual(len(before["snowfall_footprints"]["activities"]), 2)
        self.assertEqual(before["actions"][0]["kind"], "footprints")
        self.assertIn("Catch a fish", before["actions"][0]["action"])
        self.assertEqual(before["actions"][0]["deadline_local"], closing.isoformat())
        self.assertTrue(before["actions"][0]["deadline_within_visit"])
        self.assertEqual(after["snowfall_footprints"]["status"], "season_inactive")
        self.assertEqual(len(after["daily_footprints"]["activities"]), 2)
        self.assertFalse(any(action["deadline_within_visit"] for action in after["actions"]))

    async def test_an_open_cooking_footprint_names_a_dish_in_any_display_language(self):
        table = {"sections": [{"id": "footprints", "rows": [
            {"task": {"eng": "Culinary Delights", "deu": "Kulinarisches"}, "goal": {"eng": "Cook a Dish", "deu": "Koche ein Gericht."}},
            {"task": {"eng": "Fish Dish", "deu": "Fischgericht"}, "goal": {"eng": "Cook with fish", "deu": "Koch mit Fisch."}}]}]}
        kitchen = dict.fromkeys(("role", "states", "cooking_reports", "records", "gift_reports"))
        named = {"status": "dish_named", "action": "Cook Sample Tart."}

        def reference(path, **params):
            return {"status": "ok", "data": table} if path == "/datasets/daily-tasks" else public_reference(path, **params)

        for title, dish in (("Kulinarisches", named), ("Fischgericht", None)):
            checklist = daily_tasks.Checklist(tasks=[{"board": "footprints", "title": title, "done": False}])
            with self.subTest(title), patch("petit_mcp.catalogue.fetch", side_effect=reference), \
                    patch("petit_mcp.cooking_progress.footprint_dish", return_value=named):
                answer = await before_reset.plan(ClockReport(game_server="europe", local_timezone="Europe/Berlin"),
                                                 10, None, checklist, None, "deu", now=NOW, kitchen=kitchen)
                self.assertEqual(answer["snowfall_footprints"]["activities"][0].get("dish_to_cook"), dish)

    async def test_open_daily_footprints_remain_useful_after_snowfall(self):
        now = datetime(2027, 2, 22, 4, 50, tzinfo=UTC)
        checklist = daily_tasks.Checklist(source="screenshot", observed_at=now,
            tasks=[{"board": "footprints", "title": "Open catch", "done": False}])
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            answer = await before_reset.plan(before_reset.ClockReport(game_server="europe"),
                                             15, None, checklist, None, "eng", now=now)
        self.assertEqual(answer["snowfall_footprints"]["status"], "season_inactive")
        self.assertNotIn("Snowspring Archiboo", str(answer["daily_footprints"]))
        self.assertEqual(answer["actions"][0]["kind"], "footprints")
        self.assertEqual(answer["actions"][0]["deadline_local"], answer["reset"]["next_local"])

    async def test_confirmed_footprint_precedes_a_snow_check_at_the_same_deadline(self):
        clock = before_reset.ClockReport(game_server="europe", local_timezone="America/New_York")
        tasks = daily_tasks.Checklist(source="screenshot", observed_at=NOW - timedelta(minutes=5),
            tasks=[{"board": "footprints", "title": "Open catch", "done": False}])
        snow = before_reset.SnowReport(snow_on_ground=True, built_this_game_day=1)
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            missing_space = await before_reset.plan(clock, 15, snow, tasks, None, "eng", now=NOW)
            ready = await before_reset.plan(clock, 15, snow.model_copy(update={"free_placements": 1}),
                                           tasks, None, "eng", now=NOW)

        self.assertEqual(missing_space["snowmen"]["status"], "needs_placement_check")
        self.assertEqual([action["kind"] for action in missing_space["actions"]], ["footprints", "snowmen"])
        self.assertEqual({action["deadline_local"] for action in missing_space["actions"]},
                         {missing_space["reset"]["next_local"]})
        self.assertEqual([action["kind"] for action in ready["actions"]], ["snowmen", "footprints"])

    async def test_mcp_combines_deadlines_and_only_current_reported_rewards(self):
        display = {"visit": "fixture", "observed_at": (NOW - timedelta(minutes=5)).isoformat()}
        shop = {**display, "crop_period_expired": False, "facts": {
            "crops": [{"id": 8, "name": "Potato", "unit_price": 5}],
            "crop_refresh_end_unix": int((NOW + timedelta(minutes=8)).timestamp()),
        }}
        board = {**display, "facts": {
            "entries": [{"id": 8, "name": "Potato", "unit_price": 9, "visit_code": "buyer", "stale_period": False}],
            "board_refresh_end_unix": int((NOW + timedelta(minutes=5)).timestamp()),
        }}
        report = {"source": "screenshot", "observed_at": "2026-12-26T20:00:00+00:00", "tasks": [
            {"board": "footprints", "title": "Open catch", "done": False},
            {"board": "footprints", "title": "Old gift", "done": False, "confirmed_at": "2026-12-26T04:55:00+00:00"},
            {"board": "footprints", "title": "Unknown visit"},
            {"board": "footprints", "title": "Claimed", "done": True},
        ]}
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference) as public, patch(
                "petit_mcp.before_reset.datetime", wraps=datetime) as clock, patch(
                "petit_mcp.market.datetime", wraps=datetime) as market_clock, patch.object(
                server, "get_market_observation", side_effect=lambda kind: shop if kind == "shop" else board):
            clock.now.return_value = market_clock.now.return_value = NOW
            request = {
                "clock": {"game_server": "europe", "local_timezone": "America/New_York"},
                "minutes": 12,
                "snow": {"snow_on_ground": True, "built_this_game_day": 1, "snowmen_placed": 7},
                "checklist": report,
                "harvest": [{"crop": "8", "quantity": 3}],
            }
            _, answer = await server.mcp.call_tool("plan_before_reset", request)
            board["facts"]["entries"][0]["unit_price"] = 4
            _, staying_home = await server.mcp.call_tool("plan_before_reset", request)
        self.assertEqual(answer["reset"]["next_local"], "2026-12-27T00:00:00-05:00")
        self.assertEqual(answer["reset"]["display_clock"], "America/New_York")
        self.assertEqual(answer["reset"]["seconds_until_reset"], int(
            (datetime(2026, 12, 27, 5, tzinfo=UTC) - NOW).total_seconds()))
        window = answer["featured_crop_rotation"]
        self.assertEqual(window["current_rotation"]["featured_crops"], ["Potato"])
        self.assertEqual(window["next_rotation"]["featured_crops"], ["Rice"])
        self.assertEqual(window["current_rotation"]["ends_exclusive_local"], answer["reset"]["next_local"])
        self.assertEqual(answer["harvest_bid"]["quote_expires_local"], "2026-12-26T23:55:00-05:00")
        self.assertEqual(answer["harvest_bid"]["complete_trips"][0]["total_proceeds"], 27)
        self.assertEqual(answer["snowmen"]["remaining_builds_today"], 2)
        self.assertEqual(answer["snowmen"]["possible_pure_snowflakes"], 1)
        self.assertEqual(answer["snowfall_footprints"]["potential_archiboos"], 1)
        self.assertEqual({row["status"] for row in answer["snowfall_footprints"]["unresolved"]},
                         {"needs_confirmation", "completion_unknown"})
        self.assertEqual([row["kind"] for row in answer["actions"]], ["market", "snowmen", "footprints"])
        current, stale = answer["actions"][-1]["footprints_at_stake"]
        self.assertEqual((current["task"], current["listed_rewards"][0]["name"]), ("Open catch", "Snowspring Archiboo"))
        self.assertEqual((stale["task"], stale["needs_recheck"]), ("Old gift", True))
        self.assertTrue(all(row["deadline_within_visit"] for row in answer["actions"]))
        home_bid = staying_home["harvest_bid"]
        self.assertEqual(home_bid["home"]["total_proceeds"], 15)
        self.assertEqual(home_bid["period_ends_unix"], board["facts"]["board_refresh_end_unix"])
        self.assertEqual(home_bid["quote_expires_local"], "2026-12-26T23:58:00-05:00")
        self.assertEqual(staying_home["actions"][0]["deadline_local"], home_bid["quote_expires_local"])
        self.assertEqual({call.args[0] for call in public.await_args_list}, {"/datasets/calendar", "/datasets/daily-tasks"})
        self.assertTrue(all("fields" not in call.kwargs and "Potato" not in str(call) for call in public.await_args_list))

    async def test_known_neighbors_without_a_gift_keep_a_place_before_reset(self):
        role = {"uid": "42", "server": "garden"}
        clock = {"game_server": "europe"}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public_reference), \
                patch("petit_mcp.server.datetime", wraps=datetime) as planner_clock, \
                patch.object(server, "get_market_observation", return_value={"status": "no_observation"}):
            planner_clock.now.return_value = NOW
            book = server.journal()
            _, unknown = await server.mcp.call_tool("plan_before_reset", {"planet": role, "clock": clock})
            book.remember({"role": role, "observed_at": (NOW - timedelta(hours=2)).isoformat(), "source": "fixture",
                           "facts": {"neighbors": {"entries": [{"name": name} for name in ("Rose", "Brook", "Cove")]}}})
            yesterday = NOW - timedelta(days=1)
            for name, stamp in (("Brook", NOW - timedelta(hours=1)), ("Rose", yesterday - timedelta(hours=1)),
                                ("Cove", NOW + timedelta(minutes=1))):
                server.record_neighbor_visit(**role, name=name, visited_at=stamp, gift="crop.8")
            _, answer = await server.mcp.call_tool("plan_before_reset", {"planet": role, "clock": clock})
            _, undated = await server.mcp.call_tool("plan_before_reset", {"planet": role})
            _, typed_only = await server.mcp.call_tool("plan_before_reset", {"planet": role, "clock": clock, "use_saved_plan": False})
            server.record_neighbor_visit(**role, name="Rose", gift="crop.8", gifted_on=(NOW - timedelta(hours=20)).date(),
                                         time_zone="UTC")
            server.record_neighbor_visit(**role, name="Cove", visited_at=NOW - timedelta(minutes=2), gift="crop.8")
            _, uncertain = await server.mcp.call_tool("plan_before_reset", {"planet": role, "clock": clock})
            round_plan = server.plan_neighbor_round(**role, gifted_since=yesterday)

        # An empty bag check has no deadline. It must leave the reset reminder in place.
        self.assertEqual([row["kind"] for row in unknown["actions"]], ["reset", "market"])
        self.assertNotIn("neighbor_visits", unknown)
        first = answer["actions"][0]
        self.assertEqual((first["kind"], first["deadline_local"]), ("visits", answer["reset"]["next_local"]))
        self.assertIn("Visit Cove, Rose.", first["action"])
        self.assertEqual(answer["neighbor_visits"]["already_gifted_count"], 1)
        for plan in (undated, typed_only):
            self.assertNotIn("neighbor_visits", plan)
        self.assertEqual(uncertain["neighbor_visits"]["check_earlier_gift"], ["Rose"])
        self.assertIn("Check whether Rose still takes a gift today", uncertain["actions"][0]["action"])
        self.assertEqual([(row["name"], row["gift"]) for row in round_plan["future_gifts"]], [("Cove", "crop.8")])

    async def test_the_only_saved_planet_brings_its_server_and_records(self):
        role = {"uid": "42", "server": "os_euro"}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **more: {"status": "unavailable"}
                      if path == "/neighbor" else public_reference(path, **more)), \
                patch("petit_mcp.server.datetime", wraps=datetime) as planner_clock, \
                patch("petit_mcp.before_reset.datetime", wraps=datetime) as reset_clock, \
                patch.object(server, "get_market_observation", return_value={"status": "no_observation"}):
            planner_clock.now.return_value = reset_clock.now.return_value = NOW
            _, nobody = await server.mcp.call_tool("plan_before_reset", {"minutes": 10})
            book = server.journal()
            book.remember({"role": role, "observed_at": (NOW - timedelta(hours=2)).isoformat(), "source": "fixture",
                           "facts": {"neighbors": {"entries": [{"name": name} for name in ("Rose", "Brook")]}}})
            server.record_neighbor_visit(**role, name="Brook", visited_at=NOW - timedelta(hours=1), gift="crop.8")
            _, answer = await server.mcp.call_tool("plan_before_reset", {"minutes": 10})
            _, abroad = await server.mcp.call_tool("plan_before_reset", {"clock": {"game_server": "asia"}})
            _, reported_only = await server.mcp.call_tool("plan_before_reset", {"use_saved_plan": False})
            gifts = await server.plan_neighbor_gift_round(**role)
            chats = server.plan_neighbor_chats(**role)
            server.remember_my_planet(server.starting.ToldPlanet(uid="43", game_server="asia"))
            _, two = await server.mcp.call_tool("plan_before_reset", {})
        self.assertEqual((nobody["reset"]["basis"], nobody["actions"][0]["kind"]), ("unknown", "reset"))
        self.assertEqual((answer["reset"]["game_server"], answer["reset"]["next_local"]), ("europe", "2026-12-27T05:00:00+00:00"))
        self.assertIn("Visit Rose.", answer["actions"][0]["action"])
        self.assertEqual(abroad["reset"]["game_server"], "asia")
        self.assertEqual(reported_only["reset"]["basis"], "unknown")
        self.assertEqual(gifts["gift_reset"]["game_server"], "europe")
        self.assertEqual(chats["reset_basis"], "published_server_schedule")
        self.assertEqual([planet["uid"] for planet in two["planets"]], ["42", "43"])
        self.assertEqual(two["reset"]["basis"], "unknown")

    async def test_snowman_limit_caps_even_a_reported_open_space(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference), patch(
                "petit_mcp.before_reset.datetime", wraps=datetime) as clock:
            clock.now.return_value = NOW
            for placed, expected in [(7, 1), (8, 0)]:
                _, plan = await server.mcp.call_tool("plan_before_reset", {
                    "clock": {"game_server": "europe"}, "minutes": 15,
                    "snow": {"snow_on_ground": True, "built_this_game_day": 1,
                             "snowmen_placed": placed, "free_placements": 2}})
                snow = plan["snowmen"]
                self.assertEqual(snow["player_report"]["free_placements"], 2)
                self.assertEqual(snow["remaining_builds_today"], 2)
                self.assertEqual(snow["free_placements"], expected)
                self.assertEqual(snow["possible_pure_snowflakes"], expected)
                self.assertEqual(snow["status"], "possible" if expected else "placement_full")
                self.assertEqual(plan["actions"][0]["deadline_local"], plan["reset"]["next_local"])
                self.assertEqual("Try building" in plan["actions"][0]["action"], expected > 0)
            _, check = await server.mcp.call_tool("plan_before_reset", {
                "clock": {"game_server": "europe"},
                "snow": {"snow_on_ground": True, "built_this_game_day": 1,
                         "snowmen_placed": 9, "free_placements": 2}})
            self.assertEqual(check["snowmen"]["status"], "needs_placement_check")
            self.assertNotIn("possible_pure_snowflakes", check["snowmen"])

    def test_snowman_placement_never_restores_a_used_build(self):
        clock = before_reset.VisitClock.from_report(before_reset.ClockReport(game_server="europe"), NOW)
        snow = before_reset.SnowReport(snow_on_ground=True, built_this_game_day=3, snowmen_placed=2)
        spent, action = before_reset.snow_opportunity(snow, clock)
        self.assertEqual((spent["status"], spent["free_placements"], spent["possible_pure_snowflakes"], action),
                         ("daily_limit_reached", 6, 0, None))
        full, action = before_reset.snow_opportunity(snow.model_copy(update={"built_this_game_day": 1, "free_placements": 0}), clock)
        self.assertEqual((full["status"], full["remaining_builds_today"], full["possible_pure_snowflakes"]),
                         ("placement_full", 2, 0))
        self.assertIn("only if", action)
        past, _ = before_reset.snow_opportunity(snow.model_copy(update={"observed_at": clock.day_start - timedelta(seconds=1)}), clock)
        self.assertEqual(past["status"], "needs_current_report")
        self.assertNotIn("remaining_builds_today", past)

    def test_fixed_region_clock_crosses_local_daylight_saving(self):
        summer = datetime(2026, 7, 1, 10, 58, tzinfo=UTC)
        report = before_reset.ClockReport(game_server="america", local_timezone="America/Los_Angeles")
        clock = before_reset.VisitClock.from_report(report, summer)
        self.assertEqual(clock.local(clock.reset), "2026-07-01T04:00:00-07:00")
        at_reset = before_reset.VisitClock.from_report(report, clock.reset)
        self.assertEqual(at_reset.local(at_reset.reset), "2026-07-02T04:00:00-07:00")
        reported_reset = summer + timedelta(minutes=17)
        reported = before_reset.VisitClock.from_report(report.model_copy(update={"next_reset_at": reported_reset}), summer)
        self.assertEqual((reported.reset, reported.reset_basis), (reported_reset, "player_report"))

    async def test_expired_quote_and_undated_screenshot_remain_checks(self):
        checklist = daily_tasks.Checklist(source="screenshot", tasks=[{"board": "footprints", "title": "Open catch", "done": False}])
        past_quote = before_reset.market_comparison([HarvestStack(crop="8", quantity=2)], {
            "observed_at": (NOW - timedelta(minutes=5)).isoformat(), "crop_period_expired": False,
            "facts": {"crops": [{"id": 8, "name": "Potato", "unit_price": 5}],
                      "crop_refresh_end_unix": int((NOW - timedelta(seconds=1)).timestamp())},
        }, {}, home_only=True)
        with patch("petit_mcp.catalogue.fetch", side_effect=public_reference):
            answer = await before_reset.plan(before_reset.ClockReport(), 5, None, checklist, past_quote, "eng", now=NOW)
        self.assertEqual(answer["reset"]["basis"], "unknown")
        self.assertEqual(answer["harvest_bid"]["status"], "needs_fresh_prices")
        self.assertIsNone(answer["snowfall_footprints"]["potential_archiboos"])
        self.assertEqual(answer["featured_crop_rotation"]["status"], "needs_game_server_or_date")
        self.assertIn("reset", [action["kind"] for action in answer["actions"]])

    def test_paired_board_without_confirmed_expiry_leaves_the_home_quote_usable(self):
        display = {"visit": "fixture", "observed_at": NOW.isoformat()}
        end = int((NOW + timedelta(minutes=5)).timestamp())
        shop = {**display, "crop_period_expired": False, "facts": {
            "crops": [{"id": 8, "name": "Potato", "unit_price": 5}], "crop_refresh_end_unix": end,
        }}
        board = {**display, "facts": {"entries": [
            {"id": 8, "name": "Potato", "unit_price": 9, "visit_code": "buyer", "stale_period": False},
        ]}}
        quote = before_reset.market_comparison([HarvestStack(crop="8", quantity=2)], shop, board, home_only=False)
        self.assertEqual((quote["status"], quote["buyer_comparison_status"]), ("compared", "board_expiry_unknown"))
        self.assertEqual(quote["home"]["total_proceeds"], 10)
        self.assertEqual(quote["period_ends_unix"], end)
        self.assertEqual(quote["complete_trips"], [])
