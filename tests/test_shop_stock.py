import json
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import shop_stock
from petit_mcp.journal import Journal
from petit_mcp.server import get_shop_stock_changes
from petit_mcp.transfer import export_player, ingest_readings, restore_player


def visit(day, **facts):
    return {"source": "Starmigo", "kind": "shop", "observed_at": f"2026-03-{day:02d}T12:00:00Z", "facts": facts}


class ShelfChanges(unittest.TestCase):
    def test_comparison_survives_partial_visits_restore_and_readings_import(self):
        red, blue = {"id": 13, "name": "Red seed"}, {"id": 12, "name": "Blue seed"}
        with TemporaryDirectory() as temp:
            root = Path(temp)
            source, restored, receiver = (root / name for name in ("source", "restored", "receiver"))
            book = Journal(source / "companion.sqlite3")
            with book.open() as db:
                for record in [visit(1, seeds=[red], goods=[]), visit(2, seeds=[], goods=None),
                               visit(3, seeds=None, goods=[blue])]:
                    shop_stock.remember(db, shop_stock.from_shop(record))
            (source / "shop.json").write_text(json.dumps(visit(4, seeds=[blue])))
            full, packet = root / "full.json", root / "readings.json"
            report = export_player(source, full)
            self.assertEqual(report["home_stock_readings"], 5)
            self.assertEqual(restore_player(full, restored), report)
            export_player(restored, packet, readings_only=True)
            data = json.loads(packet.read_text())
            self.assertEqual(data["format"], "petit-readings-v4")
            self.assertNotIn("goals", data)
            self.assertEqual(ingest_readings(packet, receiver)["stock_readings_added"], 5)
            self.assertEqual(ingest_readings(packet, receiver)["stock_readings_added"], 0)
            for path in (source, restored, receiver):
                with patch("petit_mcp.server.private_dir", return_value=path):
                    seed = get_shop_stock_changes("seeds")
                    self.assertEqual(seed["newly_listed"], [{"id": "12", "name": "Blue seed"}])
                    self.assertEqual(seed["no_longer_listed"], [])
                    earlier = get_shop_stock_changes("seeds", datetime.fromisoformat("2026-03-01T22:00:00+09:00"))
                    self.assertEqual(earlier["no_longer_listed"][0]["id"], "13")
                    goods = get_shop_stock_changes("goods")
                    self.assertTrue(goods["observed_at"].startswith("2026-03-03"))
                    self.assertTrue(goods["compared_with"].startswith("2026-03-01"))
            data["home_stock_history"] = [shop_stock.reading("seeds", "2026-03-05T00:00:00Z", []),
                                          shop_stock.reading("seeds", visit(1)["observed_at"], [])]
            packet.write_text(json.dumps(data))
            with self.assertRaisesRegex(ValueError, "Conflicting"):
                ingest_readings(packet, receiver)
            with Journal(receiver / "companion.sqlite3").open() as db:
                self.assertEqual(len(shop_stock.saved(db)), 5)

    def test_missing_ids_and_partial_displays_preserve_uncertainty(self):
        first = visit(1, seeds=[{"name": "unidentified"}, {"id": "1", "name": "old name"}])
        latest = visit(3, seeds=[{"id": 1, "name": "new name"}, {"id": 2, "name": "new seed"}])
        rows = shop_stock.combine([], latest, first, visit(4, goods=[]))
        compared = shop_stock.changes(rows, "seeds", None)
        self.assertEqual(compared["newly_listed"], [])
        self.assertEqual([r["id"] for r in compared["unconfirmed_additions"]], ["2"])
        self.assertEqual(compared["no_longer_listed"], [])
        self.assertEqual(shop_stock.changes(rows, "goods", None)["status"], "needs_earlier_reading")
        self.assertEqual(shop_stock.changes(rows, "seeds", datetime.fromisoformat(latest["observed_at"]))["status"],
                         "no_newer_reading")
