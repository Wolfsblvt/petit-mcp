"""Verify that public rewards remain useful when personal check-in data is unavailable."""

from datetime import UTC, datetime
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

from genshin.models.genshin.daily import DailyRewardInfo

from petit_mcp.checkin import INFO, PAGE, event_status, overview, personal_info_response, today_from_page


class CheckIn(unittest.IsolatedAsyncioTestCase):
    async def test_quiet_event_uses_only_the_fixed_status_get(self):
        page = MagicMock(url=PAGE, goto=AsyncMock())
        page.expect_response.return_value.__aexit__.side_effect = TimeoutError
        get = page.request.get = AsyncMock()
        get.return_value = SimpleNamespace(status=200, json=AsyncMock(return_value={
            "retcode": 0, "data": {"is_sign": False, "total_sign_day": 0}}))
        self.assertEqual((await event_status(page, TimeoutError))["today"], {"checked_in": False, "days_claimed": 0})
        get.assert_awaited_once_with(INFO, params={"act_id": "e202611201450041", "lang": "en-us"},
                                     headers={"x-rpc-signgame": "hyg"}, max_redirects=0, timeout=8000)
        get.return_value = SimpleNamespace(status=401)
        self.assertEqual((await event_status(page, TimeoutError))["status"], "sign_in_required")
        get.return_value = SimpleNamespace(status=302)
        self.assertEqual((await event_status(page, TimeoutError))["status"], "personal_read_unavailable")
        # A page that has not opened yet still leaves the same signed-in status read.
        page.url = "about:blank"
        get.return_value = SimpleNamespace(status=200, json=AsyncMock(return_value={
            "retcode": 0, "data": {"is_sign": True, "total_sign_day": 5}}))
        self.assertEqual((await event_status(page, TimeoutError))["today"], {"checked_in": True, "days_claimed": 5})
        page.url = "https://example.org/"
        get.reset_mock()
        with self.assertRaises(TimeoutError):
            await event_status(page, TimeoutError)
        get.assert_not_awaited()

    def test_browser_status_needs_the_expected_event_read_and_typed_personal_fields(self):
        response = SimpleNamespace(url=INFO + "?act_id=e202611201450041", request=SimpleNamespace(method="GET"))
        self.assertTrue(personal_info_response(response))
        response.request.method = "POST"
        self.assertFalse(personal_info_response(response))
        response.request.method = "GET"
        response.url = INFO + "?act_id=other"
        self.assertFalse(personal_info_response(response))
        self.assertEqual(today_from_page({"retcode": -100})["status"], "sign_in_required")
        for data in ({}, {"is_sign": "false", "total_sign_day": 0}, {"is_sign": False, "total_sign_day": -1}):
            self.assertIsNone(today_from_page({"retcode": 0, "data": data})["today"])
        self.assertEqual(today_from_page({"retcode": 0, "data": {"is_sign": False, "total_sign_day": 0}})["today"],
                         {"checked_in": False, "days_claimed": 0})

    async def test_signed_out_calendar_preserves_unknown_personal_status(self):
        public = SimpleNamespace(request_daily_reward=AsyncMock(return_value={"awards": [{"name": "Tea", "cnt": 2}]}))
        with patch("petit_mcp.checkin.genshin.Client", return_value=public):
            result = await overview(None, 3)
        self.assertEqual(result["calendar"], [{"claim_number": 1, "name": "Tea", "amount": 2}])
        self.assertIsNone(result["today"])
        self.assertEqual(result["history_status"], "not_connected")
        self.assertEqual(result["next_reward"]["status"], "needs_count")

    async def test_signed_out_calendar_recovers_after_one_timeout(self):
        public = SimpleNamespace(request_daily_reward=AsyncMock(side_effect=[
            TimeoutError(), {"month": 12, "awards": [{"name": "Tea", "cnt": 2}]},
        ]))
        with patch("petit_mcp.checkin.genshin.Client", return_value=public):
            result = await overview(None, 0, days_claimed=0)
        self.assertEqual(public.request_daily_reward.await_count, 2)
        self.assertEqual(result["calendar_month"], 12)
        self.assertEqual(result["next_reward"]["reward"], {"claim_number": 1, "name": "Tea", "amount": 2})
        self.assertIsNone(result["today"])

    async def test_next_reward_uses_the_sequence_without_inventing_a_claim_today(self):
        tea = {"name": "Tea", "cnt": 2}
        public = SimpleNamespace(request_daily_reward=AsyncMock(return_value={"awards": [tea, {"name": "Stone", "cnt": 5}, tea]}))
        private = SimpleNamespace(get_reward_info=AsyncMock(return_value=DailyRewardInfo(True, 1)))
        with patch("petit_mcp.checkin.genshin.Client", return_value=public):
            live = await overview(private, 0)
            trial = await overview(private, 0, days_claimed=0)
            repeated = await overview(None, 0, days_claimed=2)
            full = await overview(None, 0, days_claimed=3)
            invalid = await overview(None, 0, days_claimed=4)
        self.assertEqual(live["next_reward"], {"status": "next_in_sequence", "days_claimed": 1,
                         "count_source": "live_status", "reward": {"claim_number": 2, "name": "Stone", "amount": 5}})
        self.assertEqual(trial["today"], {"checked_in": True, "days_claimed": 1})
        self.assertEqual(trial["next_reward"]["count_source"], "player")
        self.assertEqual(trial["next_reward"]["reward"]["claim_number"], 1)
        self.assertEqual(repeated["next_reward"]["reward"], {"claim_number": 3, "name": "Tea", "amount": 2})
        self.assertIsNone(repeated["today"])
        self.assertEqual(full["next_reward"]["status"], "sequence_complete")
        self.assertEqual(invalid["next_reward"]["status"], "check_count")
        public.request_daily_reward.assert_called_with("home")

    async def test_saved_count_is_dated_and_only_used_for_the_matching_event_month(self):
        response = {"month": 3, "awards": [{"name": "Tea", "cnt": 2}, {"name": "Stone", "cnt": 1}]}
        public = SimpleNamespace(request_daily_reward=AsyncMock(return_value=response))
        saved = {"observed_at": "2026-03-04T15:00:00Z", "days_claimed": 1, "checked_in": True}
        private = SimpleNamespace(get_reward_info=AsyncMock(return_value=DailyRewardInfo(False, 0)))
        with patch("petit_mcp.checkin.account.now", return_value="2026-03-06T10:00:00Z"), \
                patch("petit_mcp.checkin.genshin.Client", return_value=public):
            estimate = await overview(None, 0, browser=saved)
            self.assertIsNone(estimate["today"])
            self.assertEqual(estimate["next_reward"], {"status": "next_in_sequence", "days_claimed": 1,
                "count_source": "saved_browser", "count_observed_at": saved["observed_at"], "estimate": True,
                "reward": {"claim_number": 2, "name": "Stone", "amount": 1}})
            self.assertEqual((await overview(private, 0, browser=saved))["next_reward"]["count_source"], "live_status")
            self.assertEqual((await overview(private, 0, 0, browser=saved))["next_reward"]["count_source"], "player")
            for stamp in ("2026-02-20T10:00:00Z", "2025-03-04T10:00:00Z", "2026-03-01T04:30:00Z", "2026-03-07T10:00:00Z"):
                result = await overview(None, 0, browser={**saved, "observed_at": stamp})
                self.assertEqual(result["next_reward"]["status"], "needs_count")
            for month in (2, None):
                response["month"] = month
                self.assertEqual((await overview(None, 0, browser=saved))["next_reward"]["status"], "needs_count")

    async def test_named_reward_keeps_the_count_source_and_finds_the_next_matching_claim(self):
        stone = {"name": "Stone", "cnt": 5}
        public = SimpleNamespace(request_daily_reward=AsyncMock(return_value={
            "month": 12, "awards": [stone, {"name": "Tea", "cnt": 2}, stone],
        }))
        saved = {"observed_at": "2026-12-17T10:00:00Z", "days_claimed": 1, "checked_in": True}
        with patch("petit_mcp.checkin.account.now", return_value="2026-12-21T10:00:00Z"), \
                patch("petit_mcp.checkin.genshin.Client", return_value=public):
            result = await overview(None, 0, browser=saved, reward="stone")
            self.assertEqual(result["next_reward"]["reward"]["name"], "Tea")
            self.assertIsNone(result["today"])
            self.assertEqual(result["reward_target"], {"name": "stone", "status": "upcoming", "days_claimed": 1,
                "count_source": "saved_browser", "count_observed_at": saved["observed_at"], "estimate": True,
                "reward": {"claim_number": 3, "name": "Stone", "amount": 5}, "check_ins_needed": 2})
            first = (await overview(None, 0, reward="Stone"))["reward_target"]
            self.assertEqual(first["status"], "first_appearance")
            self.assertEqual(first["reward"]["claim_number"], 1)
            self.assertNotIn("check_ins_needed", first)
            for count, name, status in [(3, "Stone", "none_remaining"), (0, "Wood", "not_listed"),
                                        (4, "Stone", "check_count")]:
                target = (await overview(None, 0, count, reward=name))["reward_target"]
                self.assertEqual(target["status"], status)
                self.assertNotIn("check_ins_needed", target)

    async def test_personal_status_and_claimed_history_survive_calendar_failure(self):
        public = SimpleNamespace(request_daily_reward=AsyncMock(side_effect=TimeoutError()))
        when = datetime(2026, 12, 1, tzinfo=UTC)
        private = SimpleNamespace(get_reward_info=AsyncMock(return_value=DailyRewardInfo(False, 2)),
            claimed_rewards=AsyncMock(return_value=[SimpleNamespace(name="Tea", amount=1, time=when)]))
        with patch("petit_mcp.checkin.genshin.Client", return_value=public):
            result = await overview(private, 1)
        self.assertEqual(public.request_daily_reward.await_count, 2)
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["today"], {"checked_in": False, "days_claimed": 2})
        self.assertEqual(result["history"][0]["claimed_at"], when.isoformat())
        self.assertIsNone(result["calendar"])
        self.assertEqual(result["next_reward"]["status"], "calendar_unavailable")
