"""Exercise saved crop watches, provider receipts and repeated collector passes."""

import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import httpx

from petit_mcp.alerts import Destination, dispatch
from petit_mcp.connect import save
from petit_mcp.journal import Journal


class CropAlerts(unittest.TestCase):
    def setUp(self):
        state = TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.directory = Path(state.name)
        self.book = Journal(self.directory / "companion.sqlite3")
        self.book.watch_crop("Wheat", 7)
        self.dest = Destination(httpx.URL("https://ntfy.example.test"), "fixture")
        self.observation()

    def observation(self, deadline=4102444800, price=8):
        save(self.directory / "shop.json", {"source": "Starmigo", "kind": "shop", "visit": "fixture",
             "observed_at": "2026-03-01T10:00:00+00:00",
             "facts": {"crop_refresh_end_unix": deadline, "crops": [{"id": 8, "name": "Wheat", "unit_price": price}]}})

    def client(self, responder):
        factory = httpx.Client
        return patch("petit_mcp.alerts.httpx.Client",
                     side_effect=lambda **kw: factory(transport=httpx.MockTransport(responder), **kw))

    def test_expired_below_target_and_repeated_periods(self):
        calls = []

        def receive(request):
            payload = json.loads(request.content)
            calls.append(payload)
            self.assertEqual(set(payload), {"title", "topic", "message"})
            return httpx.Response(200, json={**payload, "event": "message", "id": "test"})

        with self.client(receive):
            self.observation(deadline=100)
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
            self.observation(price=6)
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
            self.observation()
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"][0]["status"], "accepted")
            self.observation(price=12)
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
            self.observation(deadline=4102448400)
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"][0]["status"], "accepted")
        self.assertEqual(len(calls), 2)
        self.assertIn("Observed 2026-03-01", calls[0]["message"])
        self.assertEqual(len(self.book.alert_history(10)), 2)

    def test_retry_after_a_refusal_but_keep_ambiguous_delivery_visible(self):
        responses = iter([httpx.Response(403), httpx.Response(200, json={"event": "unknown"})])
        with self.client(lambda request: next(responses)):
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"][0]["status"], "rejected")
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"][0]["status"], "unconfirmed")
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
        self.assertEqual(self.book.alert_history(1)[0]["status"], "unconfirmed")

    def test_conflicting_buyer_does_not_consume_a_notification_for_the_period(self):
        self.observation(price=5)
        rows = [{"id": 8, "unit_price": p, "visit_code": "Hill", "stale_period": False} for p in (6, 12)]
        board = {"source": "Starmigo", "kind": "crop_list", "visit": "fixture",
                 "observed_at": "2026-03-01T10:00:00Z", "facts": {"entries": rows}}
        save(self.directory / "crop_list.json", board)
        with self.client(lambda request: self.fail("An uncertain bid triggered a delivery")):
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
        self.assertEqual(self.book.alert_history(5), [])
        rows.pop(0)
        save(self.directory / "crop_list.json", board)
        def accepted(request):
            return httpx.Response(200, json={**json.loads(request.content), "event": "message", "id": "test"})
        with self.client(accepted):
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"][0]["status"], "accepted")

    def test_rate_limit_defers_repeat_and_destination_is_local_configuration(self):
        with self.client(lambda _: httpx.Response(429, headers={"Retry-After": "900"})):
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"][0]["status"], "rejected")
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
        for value in ("http://elsewhere.test", "https://user@example.test", "https://example.test/other"):
            with patch.dict(os.environ, {"PETIT_NTFY_SERVER": value, "PETIT_NTFY_TOPIC": "fixture"}):
                with self.assertRaises(ValueError):
                    Destination.configured()

    def test_timeout_after_send_preserves_uncertainty_across_two_collectors(self):
        def delayed_receipt(request):
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
            raise httpx.ReadTimeout("receiver stopped responding")

        with self.client(delayed_receipt):
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"][0]["status"], "unconfirmed")
            self.assertEqual(dispatch(self.directory, self.dest)["attempts"], [])
