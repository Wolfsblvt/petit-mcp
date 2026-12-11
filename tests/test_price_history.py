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
                points = get_crop_price_history("wheat", 2)["timeline"]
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
