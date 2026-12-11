"""Verify bound-role selection and distinguish personal profile and record-card facts."""

from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock

import genshin

from petit_mcp import account
from petit_mcp.card import section_facts
from petit_mcp.progress import counters


class PlayerSnapshot(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        roles = [SimpleNamespace(uid=42, server=s, nickname=s, game=genshin.Game.PETIT_PLANET) for s in ("east", "west")]
        self.client = SimpleNamespace(hoyolab_id=17, get_game_accounts=AsyncMock(return_value=roles),
            request_game_record=AsyncMock(side_effect=self.game_record), get_record_cards=AsyncMock())

    async def game_record(self, endpoint, *, game, params):
        self.assertEqual(params, {"uid": 42, "region": "west"})
        self.assertEqual(game, genshin.Game.PETIT_PLANET)
        if endpoint == "role/basicInfo":
            return {"nickname": "Test", "region": "west", "level": 9, "avatar": "", "avatar_id": 1,
                    "galaxy_type": 1, "galaxy_name": "Test", "main_land_name": "Test planet",
                    "cumulative_login_days": 4, "planet_tree_level": 5, "is_online": False,
                    "register_time": 1700000000, "last_login_time": 1700000300}
        self.assertEqual(endpoint, "index")
        return {"codex": {"list": [], "total_progress": {"cur": 8, "total": 42, "percent": 19.0},
                          "codex_score": 8, "most_recent_score": 0},
                "achievement": {"most_recent_score": 2}, "background": {"list": [], "current": {"id": 1, "url": ""}}}

    async def test_exact_role_and_displayed_values_survive_conflicting_sources(self):
        selected = {"game_id": 10, "game_role_id": "42", "region": "west", "level": 8,
            "data": [{"name": "Home Rating", "value": "0"}, {"name": "Unfamiliar label", "value": "unknown"},
                     {"name": "Residents", "value": "4"}]}
        self.client.get_record_cards.return_value = {"list": [{**selected, "game_id": 2, "level": 80},
            {**selected, "region": "east", "level": 99}, selected]}
        result = await account.snapshot(self.client, "42")
        self.assertEqual(result["status"], "choose_role")
        self.client.request_game_record.assert_not_awaited()
        self.client.get_record_cards.assert_not_awaited()
        result = await account.snapshot(self.client, "42", "west")
        self.client.get_record_cards.assert_awaited_once_with(lang="en-us", raw=True)
        self.assertEqual(result["status"], "ok")
        self.assertEqual(result["facts"]["profile"]["activity"], {"online_at_observation": False,
            "registered_at": "2023-11-14T22:13:20+00:00", "last_login_at": "2023-11-14T22:18:20+00:00"})
        card = result["facts"]["record_card"]
        self.assertEqual((card["home_rating"], card["residents"]), (0, 4))
        self.assertNotIn("active_days", card)
        self.assertEqual(result["source_differences"], [{"field": "level", "profile": 9, "record_card": 8}])
        self.assertEqual(card["display_fields"][1]["label"], "Unfamiliar label")
        values = counters(result["facts"])
        self.assertEqual(values["record_card.home_rating"], 0)
        self.assertEqual(values["omnidex.recent_achievement_score"], 2)

    async def test_optional_record_card_does_not_hide_primary_readings(self):
        self.client.get_record_cards.return_value = {"list": []}
        result = await account.snapshot(self.client, None, "west")
        self.assertEqual(result["record_card_status"], "no_matching_card")
        self.assertEqual(result["status"], "ok")
        self.assertNotIn("record_card", result["facts"])
        self.client.hoyolab_id = None
        result = await account.snapshot(self.client, "42", "west")
        self.assertEqual(result["record_card_status"], "hoyolab_account_id_unavailable")
        self.assertEqual(self.client.get_record_cards.await_count, 1)

    def test_browser_reads_recent_scores_without_treating_missing_as_zero(self):
        core = {"codex": {"total_progress": {}, "most_recent_score": "0"}}
        result = section_facts("omnidex", core)
        self.assertEqual(result["recent_score"], 0)
        self.assertIsNone(result["recent_achievement_score"])
        result = section_facts("omnidex", {**core, "achievement": {"most_recent_score": "3"}})
        self.assertEqual(result["recent_achievement_score"], 3)

    def test_browser_activity_uses_only_reported_values(self):
        data = {"main_land_name": "Test", "is_online": False, "register_time": "1700000000", "last_login_time": 0}
        self.assertEqual(section_facts("profile", data)["activity"], {"online_at_observation": False,
                         "registered_at": "2023-11-14T22:13:20+00:00"})
        self.assertNotIn("activity", section_facts("profile", {"main_land_name": "Test",
                         "is_online": "unknown", "last_login_time": "1700000000000"}))
