from datetime import UTC, datetime
from pathlib import Path
import json
import tempfile
import unittest

from petit_mcp.journal import Journal
from petit_mcp.market import latest_market
from petit_mcp.planning import PlayPreferences
from petit_mcp.transfer import export_player, ingest_readings, restore_player


class PlayerTransfer(unittest.TestCase):
    def test_preferences_belong_to_full_backup_and_stay_local_during_refresh(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source, receiver = root / "source", root / "receiver"
            original = Journal(source / "companion.sqlite3")
            choices = original.update_preferences(PlayPreferences(default_minutes=15, collection_focus="least_complete"))
            full, readings = root / "full.json", root / "readings.json"
            counts = export_player(source, full)
            export_player(source, readings, readings_only=True)
            self.assertNotIn("play_preferences", json.loads(readings.read_text()))
            self.assertEqual(restore_player(full, root / "restored"), counts)
            self.assertEqual(Journal(root / "restored" / "companion.sqlite3").play_preferences(), choices)
            target = Journal(receiver / "companion.sqlite3")
            target.update_preferences(PlayPreferences(default_minutes=30))
            ingest_readings(full, receiver)
            self.assertEqual(target.play_preferences(), {"default_minutes": 30})
            backup = json.loads(full.read_text())
            self.assertEqual(backup["format"], "petit-player-v6")
            backup["play_preferences"]["default_minutes"] = -1
            full.write_text(json.dumps(backup))
            with self.assertRaises(ValueError):
                restore_player(full, root / "invalid")
            self.assertFalse((root / "invalid").exists())

    def test_move_player_context_without_browser_session(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            before = root / "before"
            book = Journal(before / "companion.sqlite3")
            book.save_goal("garden", "Plan garden", 4, 10, False)
            book.watch_crop("Wheat", 22)
            book.record_ingredient("1", "fixture", "wood.7", 9, datetime(2026, 12, 10, tzinfo=UTC))
            snap = {"role": {"uid": "1", "server": "fixture"}, "observed_at": "2026-12-10T00:00:00+00:00",
                    "source": "HoYoLAB Planet Card", "facts": {"profile": {"level": 4}}}
            book.remember(snap)
            (before / "browser").mkdir()
            (before / "browser" / "session").write_text("do-not-export")
            export = root / "player.json"
            expected = {"goals": 1, "crop_watches": 1, "observations": 1, "markets": 0, "ingredient_counts": 1}
            self.assertEqual(export_player(before, export), expected)
            self.assertNotIn("do-not-export", export.read_text())
            with self.assertRaises(FileExistsError):
                export_player(before, export)
            after = root / "after"
            self.assertEqual(restore_player(export, after), expected)
            restored = Journal(after / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), book.list_goals())
            self.assertEqual(restored.crop_watches(), book.crop_watches())
            self.assertEqual(restored.ingredient_counts("1", "fixture"), book.ingredient_counts("1", "fixture"))
            packet = root / "readings.json"
            export_player(before, packet, readings_only=True)
            self.assertNotIn("ingredient_counts", json.loads(packet.read_text()))
            self.assertEqual(restored.latest("1", "fixture"), snap)
            self.assertFalse((after / "browser").exists())
            with self.assertRaises(ValueError):
                restore_player(export, after)

    def test_repeatable_observation_ingest_preserves_server_goals_and_newer_market(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            collector, server = root / "collector", root / "server"
            source, target = Journal(collector / "companion.sqlite3"), Journal(server / "companion.sqlite3")
            source.save_goal("garden", "Private collector plan", 1, 5, False)
            target.save_goal("garden", "My server plan", 5, 15, False)
            at = "2026-12-10T12:00:00+00:00"
            source.remember({"role": {"uid": "1", "server": "test"}, "observed_at": at,
                             "facts": {"profile": {"level": 2}}})
            shop = {"source": "Starmigo", "kind": "shop", "observed_at": at, "facts": {"crops": []}}
            (collector / "shop.json").write_text(json.dumps(shop))
            packet = root / "readings.json"
            export_player(collector, packet, readings_only=True)
            self.assertNotIn("goals", json.loads(packet.read_text()))
            self.assertEqual(ingest_readings(packet, server)["observations_added_or_extended"], 1)
            self.assertEqual(ingest_readings(packet, server), {"observations_added_or_extended": 0, "market_imports_updated": 0})
            self.assertEqual(target.list_goals()[0]["title"], "My server plan")
            self.assertEqual(target.imported_market("shop"), shop)
            later = {**shop, "observed_at": "2026-12-11T12:00:00+00:00"}
            (server / "shop.json").write_text(json.dumps(later))
            self.assertEqual(latest_market(server, "shop", target.imported_market("shop")), later)
            backup = root / "server.json"
            export_player(server, backup)
            self.assertEqual(json.loads(backup.read_text())["markets"]["shop"], later)

            body = json.loads(packet.read_text())
            body["observations"].insert(0, {**body["observations"][0], "role": {"uid": "2", "server": "test"}})
            body["observations"][1]["facts"]["profile"]["level"] = 9
            packet.write_text(json.dumps(body))
            with self.assertRaises(ValueError):
                ingest_readings(packet, server)
            self.assertIsNone(target.latest("2", "test"))
