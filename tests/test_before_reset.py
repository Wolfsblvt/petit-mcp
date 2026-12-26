"""Verify that reset planning keeps game days, rotation and trades on their own clocks."""

import unittest
from datetime import UTC, datetime, timedelta
from unittest.mock import patch

from petit_mcp import before_reset, daily_tasks, server
from petit_mcp.harvest import HarvestStack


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
]}]}


def public_reference(path, **_):
    return {"status": "ok", "data": {"/datasets/calendar": CALENDAR, "/datasets/daily-tasks": TASKS}[path]}


class BeforeReset(unittest.IsolatedAsyncioTestCase):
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
            _, answer = await server.mcp.call_tool("plan_before_reset", {
                "clock": {"game_server": "europe", "local_timezone": "America/New_York"},
                "minutes": 12,
                "snow": {"snow_on_ground": True, "built_this_game_day": 1, "snowmen_placed": 7},
                "checklist": report,
                "harvest": [{"crop": "8", "quantity": 3}],
            })
        self.assertEqual(answer["reset"]["next_local"], "2026-12-27T00:00:00-05:00")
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
        self.assertTrue(all(row["deadline_within_visit"] for row in answer["actions"]))
        self.assertEqual({call.args[0] for call in public.await_args_list}, {"/datasets/calendar", "/datasets/daily-tasks"})
        self.assertTrue(all("fields" not in call.kwargs and "Potato" not in str(call) for call in public.await_args_list))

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
        past_quote = {"status": "compared", "period_ends_unix": int((NOW - timedelta(seconds=1)).timestamp())}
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
