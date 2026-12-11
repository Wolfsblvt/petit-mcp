"""Verify that public rewards remain useful when personal check-in data is unavailable."""

from datetime import UTC, datetime
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, patch

from genshin.models.genshin.daily import DailyRewardInfo

from petit_mcp.checkin import INFO, overview, personal_info_response, today_from_page


class CheckIn(unittest.IsolatedAsyncioTestCase):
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
        public = SimpleNamespace(get_monthly_rewards=AsyncMock(return_value=[SimpleNamespace(name="Tea", amount=2)]))
        with patch("petit_mcp.checkin.genshin.Client", return_value=public):
            result = await overview(None, 3)
        self.assertEqual(result["calendar"], [{"claim_number": 1, "name": "Tea", "amount": 2}])
        self.assertIsNone(result["today"])
        self.assertEqual(result["history_status"], "not_connected")

    async def test_personal_status_and_claimed_history_survive_calendar_failure(self):
        public = SimpleNamespace(get_monthly_rewards=AsyncMock(side_effect=TimeoutError()))
        when = datetime(2026, 12, 1, tzinfo=UTC)
        private = SimpleNamespace(get_reward_info=AsyncMock(return_value=DailyRewardInfo(False, 2)),
            claimed_rewards=AsyncMock(return_value=[SimpleNamespace(name="Tea", amount=1, time=when)]))
        with patch("petit_mcp.checkin.genshin.Client", return_value=public):
            result = await overview(private, 1)
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["today"], {"checked_in": False, "days_claimed": 2})
        self.assertEqual(result["history"][0]["claimed_at"], when.isoformat())
        self.assertIsNone(result["calendar"])
