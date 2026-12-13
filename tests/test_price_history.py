"""Observed bids, gaps and recoverable price history for one private collector."""

import json
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import price_history
from petit_mcp.journal import Journal
from petit_mcp.server import get_crop_price_history
from petit_mcp.transfer import export_player, ingest_readings, restore_player


def shop(day, crops):
    return {"source": "Starmigo", "kind": "shop", "observed_at": f"2026-03-{day:02d}T12:00:00Z",
            "facts": {"crops": crops, "goods": [{"name": "unrelated-fixture-good"}]},
            "visit": "fixture-local-visit"}


def wheat(bid):
    return {"id": 42, "name": "Wheat", "unit_price": bid}


class HomeBidHistory(unittest.TestCase):
    def test_compare_each_consistent_price_period_once(self):
        displays = []
        for day, bid, end in [(1, 25, 4), (2, 25, 4), (3, 25, 4), (4, 0, 5), (5, 12, 6),
                              (6, 8, 8), (7, 9, 8), (8, None, 9), (9, 14, None), (10, 16, 10),
                              (11, 12, 13), (12, 12, 13)]:
            display = shop(day, [wheat(bid)])
            if end:
                date = datetime.fromisoformat(f"2026-03-{end:02d}T12:00:00Z")
                display["facts"]["crop_refresh_end_unix"] = str(int(date.timestamp()))
            displays.append(display)
        report = price_history.crop_timeline(price_history.combine([], *displays), "42")
        self.assertEqual(report["price_periods"], {
            "observed_periods": 6, "confirmed_periods": 4, "displays_without_valid_period": 2,
            "newest_vs_earlier": {"earlier_lower": 1, "earlier_equal": 1, "earlier_higher": 1}})
        self.assertEqual(report["observed_range"]["newest_vs_earlier"]["earlier_higher"], 5)
        history = price_history.combine([], *displays)
        for minimum, hits, last_day, price in [(12, 3, 12, 12), (25, 1, 3, 25), (26, 0, None, None)]:
            trial = price_history.crop_timeline(history, "42", minimum)
            self.assertEqual(trial["price_periods"]["target"], {
                "minimum_unit_bid": minimum, "periods_met": hits, "last_unit_bid": price,
                "last_observed_at": history[last_day - 1]["observed_at"] if last_day else None})
        for bid in (None, 20):
            displays[-1]["facts"]["crops"] = [wheat(bid)]
            current = price_history.crop_timeline(price_history.combine([], *displays), "42")
            self.assertNotIn("newest_vs_earlier", current["price_periods"])
        expired = price_history.crop_timeline(price_history.combine([], *displays[:-2]), "42")
        self.assertNotIn("newest_vs_earlier", expired["price_periods"])

    def test_trial_skips_a_late_repeat_of_a_confirmed_period(self):
        on_time, late = shop(1, [wheat(25)]), shop(2, [wheat(40)])
        for display in (on_time, late):
            display["facts"]["crop_refresh_end_unix"] = int(datetime.fromisoformat(late["observed_at"]).timestamp())
        history = price_history.combine([], on_time, late)
        target = price_history.crop_timeline(history, "42", 25)["price_periods"]["target"]
        self.assertEqual(target["last_observed_at"], history[0]["observed_at"])
        self.assertEqual(target["last_unit_bid"], 25)
        self.assertEqual(price_history.crop_timeline(history, "42", 26)["price_periods"]["target"]["periods_met"], 0)

    def test_exact_grade_ids_do_not_collapse_to_lowercase(self):
        readings = price_history.combine([], shop(1, [{"id": "CropA", "unit_price": 17},
                                                       {"id": "cropa", "unit_price": 9}]))
        self.assertEqual(price_history.crop_timeline(readings, " CropA ")["observed_range"]["highest_unit_bid"], 17)

    def test_range_counts_each_display_once_and_never_ranks_an_unknown_last_bid(self):
        displays = [shop(1, [wheat(0)]), shop(2, [wheat(-1)]), shop(3, [wheat(18), wheat(18)]),
                    shop(4, [wheat(30)]), shop(5, [wheat(24), wheat(8)]), shop(6, [wheat(18)])]
        history = price_history.combine([], *displays)
        report = price_history.crop_timeline(history, "Wheat")
        self.assertEqual(report["readings_examined"], 6)
        self.assertEqual(report["observed_range"], {
            "confirmed_readings": 4, "lowest_unit_bid": 0, "highest_unit_bid": 30,
            "newest_vs_earlier": {"earlier_lower": 1, "earlier_equal": 1, "earlier_higher": 1}})
        self.assertNotIn("delta", report["timeline"][-1])
        self.assertEqual(price_history.bid_changes(history[:2], None)["incomparable_ids"], ["42"])
        self.assertNotIn("newest_vs_earlier", price_history.crop_timeline(history[:-1], "42")["observed_range"])
        self.assertEqual(price_history.crop_timeline(history[1:2], "42")["observed_range"],
                         {"confirmed_readings": 0, "lowest_unit_bid": None, "highest_unit_bid": None})

    def test_conflicting_bids_do_not_create_a_price_trend(self):
        displays = [shop(1, [wheat(8)]), shop(2, [wheat(9), wheat(16)]),
                    shop(3, [wheat(13), wheat(13)]), shop(4, [wheat(12)])]
        for rows in ([wheat(9), wheat(16)], [wheat(16), wheat(9)]):
            displays[1] = shop(2, rows)
            points = price_history.crop_timeline(price_history.combine([], *displays), "42")["timeline"]
            self.assertEqual(points[1]["status"], "conflicting_observed_bids")
            self.assertIsNone(points[1]["unit_bid"])
            self.assertNotIn("delta", points[1])
            self.assertNotIn("delta", points[2])
            self.assertEqual(points[2]["unit_bid"], 13)
            self.assertEqual(points[3]["delta"], -1)
        incomplete = price_history.combine([], shop(1, [wheat(8), wheat(None)]))
        point, = price_history.crop_timeline(incomplete, "42")["timeline"]
        self.assertEqual(point["status"], "bid_unknown")
        self.assertIsNone(point["unit_bid"])

    def test_partial_read_absent_crop_and_new_name(self):
        readings = [shop(1, [wheat(7)]), shop(2, None), shop(3, [wheat(12)]), shop(4, []),
                    shop(5, [{**wheat(11), "name": "Blé"}]), shop(6, [wheat(None)])]
        records = price_history.combine([], *reversed(readings))
        timeline = price_history.crop_timeline(records, "wHeAt")["timeline"]
        self.assertEqual([p["status"] for p in timeline],
                         ["observed_bid", "observed_bid", "not_listed", "observed_bid", "bid_unknown"])
        self.assertEqual(timeline[1]["delta"], 5)
        self.assertEqual(timeline[1]["compared_with"], timeline[0]["observed_at"])
        self.assertNotIn("delta", timeline[3])
        self.assertEqual(price_history.crop_timeline(records, "42")["timeline"], timeline)
        ambiguous = price_history.combine(records, shop(7, [{**wheat(5), "id": 43}]))
        self.assertEqual(price_history.crop_timeline(ambiguous, "wheat")["matching_ids"], ["42", "43"])

    def test_old_local_and_imported_prices_survive_export_restore_and_retry(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            source, restored, receiver = root / "source", root / "restored", root / "receiver"
            journal = Journal(source / "companion.sqlite3")
            latest = shop(3, [wheat(12)])
            old = shop(1, [wheat(7)])
            with journal.open() as db:
                db.execute("INSERT INTO market_imports VALUES (?,?,?)", ("shop", old["observed_at"], json.dumps(old)))
                price_history.remember(db, shop(2, [wheat(9)]))
            (source / "shop.json").write_text(json.dumps(latest))
            backup = root / "backup.json"
            report = export_player(source, backup)
            self.assertEqual(report["home_price_readings"], 3)
            self.assertEqual(restore_player(backup, restored), report)
            packet = root / "readings.json"
            export_player(restored, packet, readings_only=True)
            payload = json.loads(packet.read_text())
            self.assertNotIn("fixture-local-visit", json.dumps(payload["home_price_history"]))
            self.assertNotIn("unrelated-fixture-good", json.dumps(payload["home_price_history"]))
            self.assertNotIn("goals", payload)
            self.assertEqual(ingest_readings(packet, receiver)["historical_readings_added"], 3)
            self.assertEqual(ingest_readings(packet, receiver)["historical_readings_added"], 0)
            with patch("petit_mcp.server.private_dir", return_value=receiver):
                page = get_crop_price_history("wheat", 2)
                self.assertEqual(page["observed_range"]["lowest_unit_bid"], 9)
                points = page["timeline"]
                self.assertEqual([p["unit_bid"] for p in points], [9, 12])
                self.assertEqual(points[-1]["delta"], 3)
                previous = get_crop_price_history("wheat", before=datetime.fromisoformat(points[0]["observed_at"]))
                self.assertEqual([p["unit_bid"] for p in previous["timeline"]], [7])
            payload["home_price_history"] = [shop(4, [wheat(20)]), shop(1, [wheat(99)])]
            packet.write_text(json.dumps(payload))
            with self.assertRaisesRegex(ValueError, "Conflicting"):
                ingest_readings(packet, receiver)
            with Journal(receiver / "companion.sqlite3").open() as db:
                self.assertEqual(len(price_history.saved(db)), 3)
