from datetime import UTC, datetime
from pathlib import Path
import io
import json
import tempfile
import unittest
from unittest.mock import patch

from petit_mcp.journal import Journal
from petit_mcp.gathering import SavedSetup
from petit_mcp.connection_status import refresh_warnings
from petit_mcp import checkin
from petit_mcp.market import latest_market
from petit_mcp.planning import PlayPreferences, find_goals
from petit_mcp.transfer import export_player, ingest_readings, main, player_packet, restore_player


class PlayerTransfer(unittest.TestCase):
    def test_backup_omits_deleted_words_and_receipts_without_consuming_undo(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "companion.sqlite3")
            book.save_goal("bench", "Bench", 3, 10, True, note="Hidden behind the mill", bookmark="Check at dusk")
            book.save_goal("stay", "Keep this", 2, None, False)
            before, _ = player_packet(root, readings_only=False)
            receipt = book.delete_goal("bench")
            backup = root / "backup" / "companion.sqlite3"
            backup.parent.mkdir()
            main(["backup-journal", "--state-dir", str(root), "--file", str(backup)])
            packet = root / "player.json"
            export_player(root, packet)
            for path in (backup, packet):
                for text in ("Hidden behind the mill", "Check at dusk", receipt["undo_id"]):
                    self.assertNotIn(text.encode(), path.read_bytes())
            copy = Journal(backup)
            self.assertEqual(copy.list_goals(), book.list_goals())
            self.assertEqual(copy.undo_goal_deletion("bench", receipt["undo_id"])["status"], "not_undoable")
            self.assertEqual(book.undo_goal_deletion("bench", receipt["undo_id"])["status"], "restored")
            after, _ = player_packet(root, readings_only=False)
            self.assertEqual(after["goals"], before["goals"])

    def test_goals_keep_the_order_they_were_added_in(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            for key, priority in (("first", 1), ("second", 2), ("last", 1)):
                book.save_goal(key, key.title(), priority, None, False)

            def order(journal):
                return [goal["id"] for goal in journal.list_goals()]

            # The last goal's place is free again after its deletion, and a new goal takes it before the undo.
            last = book.delete_goal("last")["undo_id"]
            book.save_goal("new", "New", 1, None, False)
            first = book.delete_goal("first")["undo_id"]
            self.assertEqual(book.undo_goal_deletion("first", first)["status"], "restored")
            self.assertEqual(book.undo_goal_deletion("last", last)["status"], "restored")
            self.assertEqual(order(book), ["second", "first", "last", "new"])

            file = root / "player.json"
            export_player(book.path.parent, file)
            target = root / "target"
            restore_player(file, target)
            restored = Journal(target / "companion.sqlite3")
            self.assertEqual(order(restored), order(book))
            for journal in (book, restored):
                journal.save_goal("second", "Second", 1, None, False)
                self.assertEqual(order(journal), ["first", "second", "last", "new"])

    def test_finish_date_survives_restore_for_the_original_week(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            book.save_goal("bench", "Move the bench", 3, 10, True)
            book.save_goal("old", "Old garden", 2, None, True)
            book.save_goal("open", "Water the orchard", 3, None, False)
            stamp = "2026-03-01T00:15:00.123456+01:00"
            with book.open() as db:
                db.execute("UPDATE goal_finished SET finished_at=? WHERE id='bench'", (stamp,))
                db.execute("DELETE FROM goal_finished WHERE id='old'")
            file = root / "player.json"
            export_player(book.path.parent, file)
            packet = json.loads(file.read_text())
            self.assertEqual(packet["format"], "petit-player-v29")
            goals = {goal["id"]: goal for goal in packet["goals"]}
            self.assertEqual(goals["bench"]["finished_at"], stamp)
            self.assertNotIn("finished_at", goals["old"])
            self.assertNotIn("finished_at", goals["open"])
            restore_player(file, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            week = restored.week_records(None, None, datetime(2026, 2, 22, tzinfo=UTC), datetime(2026, 3, 1, tzinfo=UTC))
            self.assertEqual(week["goals"], [{"id": "bench", "title": "Move the bench", "finished_at": stamp}])
            self.assertEqual(week["goals_undated"], 1)
            restored.edit_goal("bench", {"done": False})
            export_player(restored.path.parent, root / "reopened.json")
            self.assertEqual(json.loads((root / "reopened.json").read_text())["format"], "petit-player-v21")

            for version, done, date in [(28, True, stamp), (29, False, stamp), (29, True, None),
                                        (29, True, "2026-03-01T00:15:00"), (29, True, "invalid")]:
                with self.subTest(version=version, done=done, date=date):
                    packet["format"] = f"petit-player-v{version}"
                    goals["bench"].update(done=done, finished_at=date)
                    file.write_text(json.dumps(packet))
                    with self.assertRaises(ValueError):
                        restore_player(file, root / "invalid")
                    self.assertFalse((root / "invalid").exists())

    def test_saved_setup_round_trips_in_full_backup_and_is_removed_with_goal(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            setup = SavedSetup.model_validate({"planet": {"uid": "42", "server": "one"},
                "captured_at": "2026-12-17T09:00:00+00:00", "requirements": [{"name": "Bench", "quantity": 2}]})
            book.save_goal("park", "Build the park", 3, 15, False, setup=setup)
            book.save_goal("park", "Finish the park", 4, 10, False)
            file = root / "backup.json"
            export_player(book.path.parent, file)
            self.assertEqual(json.loads(file.read_text(encoding="utf-8"))["format"], "petit-player-v21")
            restore_player(file, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), book.list_goals())
            restored.delete_goal("park")
            restored.save_goal("park", "Another park", 3, None, False)
            self.assertNotIn("setup", restored.list_goals()[0])

    def test_goal_stories_survive_backup_and_follow_only_the_original_goal(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            book.save_goal("bridge", "Shadow at the bridge", 3, 10, False, bookmark="Check the bridge")
            attempt = {"kind": "attempt", "text": "Waited through dusk and saw nothing."}
            guess = {"kind": "guess", "text": "Maybe an old boot."}
            book.edit_goal("bridge", {"story_entry": attempt})
            book.edit_goal("bridge", {"story_entry": guess})
            original, = book.list_goals()
            book.edit_goal("bridge", {"story_entry": guess})
            self.assertEqual(book.list_goals(), [original])
            book.finish_goal("bridge")
            book.edit_goal("bridge", {"done": False, "note": "Try again in the rain."})
            expected, = find_goals(book.list_goals(), "dusk boot")
            self.assertEqual(expected["story_entries"], original["story_entries"])
            self.assertEqual(expected["bookmark"], "Check the bridge")

            file = root / "story.json"
            export_player(book.path.parent, file)
            packet = json.loads(file.read_text(encoding="utf-8"))
            self.assertEqual(packet["format"], "petit-player-v21")
            restore_player(file, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), book.list_goals())
            restored.delete_goal("bridge")
            restored.save_goal("bridge", "Other bridge", 3, None, False)
            self.assertNotIn("story_entries", restored.list_goals()[0])

            packet["goals"][0]["story_entries"][0]["saved_at"] = "2026-01-01"
            file.write_text(json.dumps(packet), encoding="utf-8")
            with self.assertRaises(ValueError):
                restore_player(file, root / "invalid")
            self.assertFalse((root / "invalid").exists())

    def test_one_planet_export_preserves_its_history_and_leaves_other_player_data_behind(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "collector" / "companion.sqlite3")
            for uid, server, at, level in [
                ("42", "east", "2026-03-01T04:00:00-05:00", 6),
                ("42", "east", "2026-03-01T15:00:00+09:00", 5),
                ("42", "west", "2026-03-01T09:00:00Z", 22),
                ("24", "east", "2026-03-01T09:00:00Z", 44),
            ]:
                book.remember({"role": {"uid": uid, "server": server}, "source": "card", "observed_at": at,
                               "facts": {"profile": {"level": level}}})
            book.save_goal("garden", "Garden notes", 3, 10, False)
            with book.open() as db:
                checkin.remember(db, {"observed_at": "2026-03-01T09:00:00Z", "days_claimed": 2, "checked_in": True})

            args = ["petit-data", "export-readings", "--state-dir", str(book.path.parent)]
            selected = ["--uid", "42", "--server", "east"]
            archive = root / "east.json"
            with patch("sys.argv", args + selected + ["--file", str(archive)]), patch("sys.stdout", io.StringIO()):
                main()
            packet = json.loads(archive.read_text())
            self.assertEqual(set(packet), {"format", "exported_at", "observations", "markets"})
            self.assertEqual((packet["format"], packet["markets"]), ("petit-readings-v1", {}))
            self.assertEqual([o["facts"]["profile"]["level"] for o in packet["observations"]], [5, 6])
            self.assertEqual(ingest_readings(archive, root / "receiver")["observations_added_or_extended"], 2)
            output = io.StringIO()
            with patch("sys.argv", args + selected + ["--stdout"]), patch("sys.stdout", output):
                main()
            self.assertEqual(json.loads(output.getvalue())["observations"], packet["observations"])
            for wrong in [["--uid", "42"], ["--uid", "42", "--server", "unknown"]]:
                missing = root / "missing.json"
                with patch("sys.argv", args + wrong + ["--file", str(missing)]), patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit):
                    main()
                self.assertFalse(missing.exists())

    def test_paused_goal_survives_full_transfer_and_does_not_follow_a_reused_id(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            book.save_goal("park", "Swing", 2, None, False)
            book.edit_goal("park", {"paused": True})
            full = root / "player.json"
            export_player(book.path.parent, full)
            packet = json.loads(full.read_text())
            self.assertEqual(packet["format"], "petit-player-v21")
            restore_player(full, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), book.list_goals())
            restored.finish_goal("park")
            self.assertNotIn("paused", restored.list_goals()[0])
            with self.assertRaisesRegex(ValueError, "Reopen"):
                restored.edit_goal("park", {"title": "Changed", "paused": True})
            self.assertEqual(restored.list_goals()[0]["title"], "Swing")
            book.delete_goal("park")
            book.save_goal("park", "Sky", 2, None, False)
            self.assertNotIn("paused", book.list_goals()[0])
            packet["goals"][0]["done"] = True
            full.write_text(json.dumps(packet))
            with self.assertRaises(ValueError):
                restore_player(full, root / "invalid")
            self.assertFalse((root / "invalid").exists())

    def test_saved_recipes_travel_with_goals_and_disappear_when_the_goal_is_deleted(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            book.save_goal("garden", "Reading corner", 3, 5, False, crafts={"garden-bench": 2})
            book.save_goal("garden", "By the pond", 5, 6, False)
            original, = book.list_goals()
            self.assertEqual(original["crafts"], {"garden-bench": 2})
            full, readings = root / "player.json", root / "readings.json"
            export_player(book.path.parent, full)
            export_player(book.path.parent, readings, readings_only=True)
            packet = json.loads(full.read_text())
            self.assertEqual(packet["format"], "petit-player-v21")
            self.assertNotIn("garden-bench", readings.read_text())
            restore_player(full, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), [original])
            restored.delete_goal("garden")
            restored.save_goal("garden", "Other idea", 3, None, False)
            self.assertNotIn("crafts", restored.list_goals()[0])
            packet["goals"][0]["crafts"]["garden-bench"] = 0
            full.write_text(json.dumps(packet))
            with self.assertRaises(ValueError):
                restore_player(full, root / "bad")
            self.assertFalse((root / "bad").exists())

    def test_bookmark_timestamp_survives_repeated_saves_and_full_restore_only(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            book.save_goal("garden", "Reading corner", 3, None, False, bookmark="  Choose a lamp  ")
            original, = book.list_goals()
            self.assertEqual(original["bookmark"], "Choose a lamp")
            self.assertIsNotNone(datetime.fromisoformat(original["bookmarked_at"]).utcoffset())
            book.save_goal("garden", "Reading corner", 3, None, False)
            book.edit_goal("garden", {"bookmark": "Choose a lamp"})
            self.assertEqual(book.list_goals(), [original])
            full, readings = root / "player.json", root / "readings.json"
            export_player(book.path.parent, full)
            export_player(book.path.parent, readings, readings_only=True)
            packet = json.loads(full.read_text())
            self.assertEqual(packet["format"], "petit-player-v21")
            self.assertNotIn("Choose a lamp", readings.read_text())
            restore_player(full, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), [original])
            restored.delete_goal("garden")
            restored.save_goal("garden", "A different goal", 3, None, False)
            self.assertNotIn("bookmark", restored.list_goals()[0])
            packet["goals"][0]["bookmarked_at"] = "2026-01-01"
            full.write_text(json.dumps(packet))
            with self.assertRaises(ValueError):
                restore_player(full, root / "bad")
            self.assertFalse((root / "bad").exists())

    def test_goal_notes_travel_only_in_full_backups(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            book.save_goal("garden", "Water flowers", 4, 10, False, "East path\nBring seeds")
            full, readings = root / "player.json", root / "readings.json"
            export_player(book.path.parent, full)
            export_player(book.path.parent, readings, readings_only=True)
            self.assertEqual(json.loads(full.read_text())["format"], "petit-player-v21")
            self.assertNotIn("East path", readings.read_text())
            restore_player(full, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_goals()[0]["note"], "East path\nBring seeds")
            restored.delete_goal("garden")
            restored.save_goal("garden", "A different goal", 3, None, False)
            self.assertNotIn("note", restored.list_goals()[0])

    def test_piped_readings_preserve_display_names_and_leave_goals_on_their_own_device(self):
        with tempfile.TemporaryDirectory() as temp:
            collector, server = Path(temp) / "collector", Path(temp) / "server"
            source = Journal(collector / "companion.sqlite3")
            receiver = Journal(server / "companion.sqlite3")
            source.save_goal("garden", "Collector goal", 3, 5, False)
            source.finish_refresh("planet_card", "refreshed")
            failure = source.finish_refresh("planet_card", "sign_in_required")
            receiver.save_goal("garden", "Server goal", 5, 15, False)
            role = {"uid": "42", "server": "test"}
            source.remember({"role": role, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                             "facts": {"neighbors": {"entries": [{"name": "Étoile 星"}]}}})
            output = io.StringIO()
            export_args = ["petit-data", "export-readings", "--state-dir", str(collector), "--stdout"]
            with patch("sys.stdout", output), patch("sys.argv", export_args):
                main()
            packet = output.getvalue().encode("ascii")
            self.assertNotIn("goals", json.loads(packet))

            def receive(data):
                stdout = io.StringIO()
                args = ["petit-data", "ingest-readings", "--state-dir", str(server), "--stdin"]
                with io.TextIOWrapper(io.BytesIO(data)) as stdin:
                    with patch("sys.stdin", stdin), patch("sys.stdout", stdout), patch("sys.argv", args):
                        main()
                return json.loads(stdout.getvalue())

            with patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit):
                receive(packet[:-1])
            self.assertIsNone(receiver.latest(**role))
            self.assertEqual(receive(packet)["observations_added_or_extended"], 1)
            self.assertEqual(receive(packet)["observations_added_or_extended"], 0)
            self.assertEqual(receiver.observed_neighbors(**role)["entries"], [{"name": "Étoile 星"}])
            self.assertEqual(receiver.list_goals()[0]["title"], "Server goal")
            self.assertEqual(receiver.refresh_status(), {})
            imported = receiver.refresh_status(imported=True)["planet_card"]
            self.assertEqual(imported["status"], "sign_in_required")
            self.assertEqual(imported["last_success_at"], failure["last_success_at"])
            earlier = json.loads(packet)
            earlier["collector_refresh"]["planet_card"].update(status="refreshed", finished_at="2025-01-01T00:00:00Z")
            receive(json.dumps(earlier).encode())
            self.assertEqual(receiver.refresh_status(imported=True)["planet_card"], imported)
            warnings = refresh_warnings(receiver, planet_card="2026-03-01T10:00:00Z")
            self.assertEqual(warnings["refresh_warnings"]["planet_card"]["status"], "sign_in_required")
            receiver.finish_refresh("planet_card", "refreshed")
            self.assertEqual(refresh_warnings(receiver, planet_card="2026-03-01T10:00:00Z"), {})

    def test_restored_planet_uses_capture_instants_for_card_categories_and_roster(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source, restored = root / "source", root / "restored"
            original = Journal(source / "companion.sqlite3")
            role = {"uid": "1", "server": "test"}
            early, cleared, latest = ("2026-03-01T22:00:00+09:00", "2026-03-01T09:00:00-05:00",
                                      "2026-03-01T07:00:00-08:00")
            for at, facts in ((early, {"omnidex": {"categories": [{"type_id": 1}]}, "neighbors": {"entries": [{"name": "Vale"}]}}),
                              (cleared, {"omnidex": {"categories": []}, "neighbors": {"entries": []}}),
                              (latest, {"profile": {"level": 5}})):
                original.remember({"role": role, "source": "card", "observed_at": at, "facts": facts})
            archive = root / "player.json"
            export_player(source, archive)
            restore_player(archive, restored)
            journal = Journal(restored / "companion.sqlite3")
            card = journal.latest(**role)
            self.assertEqual(card["observed_at"], latest)
            self.assertEqual(journal.saved_roles()[0]["last_seen"], latest)
            categories = journal.collection_card(card)
            self.assertEqual((categories["observed_at"], categories["facts"]["omnidex"]["categories"]), (cleared, []))
            roster = journal.observed_neighbors(**role)
            self.assertEqual((roster["latest_card_at"], roster["observed_at"], roster["entries"]), (latest, cleared, []))
            packet = json.loads(archive.read_text())
            packet["observations"][0]["observed_at"] = "2026-03-01T22:00:00"
            archive.write_text(json.dumps(packet))
            with self.assertRaisesRegex(ValueError, "timezone"):
                restore_player(archive, root / "invalid")
            self.assertFalse((root / "invalid").exists())

    def test_check_in_reading_transfers_privately_and_older_imports_preserve_newer_status(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source, remote = root / "source", root / "remote"
            original = Journal(source / "companion.sqlite3")
            record = {"observed_at": "2026-03-01T10:00:00Z", "days_claimed": 2, "checked_in": False}
            with original.open() as db:
                checkin.remember(db, record)
            full, packet = root / "full.json", root / "packet.json"
            counts = export_player(source, full)
            self.assertEqual(restore_player(full, root / "restore"), counts)
            target = Journal(remote / "companion.sqlite3")
            export_player(source, packet, readings_only=True)
            body = json.loads(packet.read_text())
            self.assertEqual(body["format"], "petit-readings-v3")
            self.assertEqual(set(body["web_check_in"]), set(record))
            self.assertEqual(ingest_readings(packet, remote)["web_check_in_updated"], 1)
            self.assertEqual(ingest_readings(packet, remote)["web_check_in_updated"], 0)
            with target.open() as db:
                self.assertIs(checkin.saved(db)["checked_in"], False)
            body["web_check_in"]["checked_in"] = True
            packet.write_text(json.dumps(body))
            with self.assertRaises(ValueError):
                ingest_readings(packet, remote)
            with target.open() as db:
                checkin.remember(db, {**record, "observed_at": "2026-03-02T10:00:00Z", "days_claimed": 3, "checked_in": True})
            self.assertEqual(ingest_readings(full, remote)["web_check_in_updated"], 0)
            with target.open() as db:
                self.assertEqual(checkin.saved(db)["days_claimed"], 3)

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
            self.assertEqual(backup["format"], "petit-player-v21")
            backup["play_preferences"]["default_minutes"] = -1
            full.write_text(json.dumps(backup))
            with self.assertRaises(ValueError):
                restore_player(full, root / "invalid")
            self.assertFalse((root / "invalid").exists())

            choices = original.update_preferences(PlayPreferences(prioritize_reward=False))
            new_full = root / "reward-preferences.json"
            counts = export_player(source, new_full)
            self.assertEqual(json.loads(new_full.read_text())["format"], "petit-player-v21")
            self.assertEqual(restore_player(new_full, root / "reward-restored"), counts)
            self.assertEqual(Journal(root / "reward-restored" / "companion.sqlite3").play_preferences(), choices)
            ingest_readings(new_full, receiver)
            self.assertEqual(target.play_preferences(), {"default_minutes": 30})

    def test_full_backup_keeps_screenshot_evidence_and_readings_only_omits_it(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "before" / "companion.sqlite3")
            book.record_bag_counts("1", "fixture", {"wood.8": 0}, datetime(2026, 12, 9, tzinfo=UTC), "screenshot")
            full = root / "player.json"
            receipt = export_player(book.path.parent, full)
            self.assertEqual(json.loads(full.read_text())["format"], "petit-player-v21")
            restored = root / "after"
            self.assertEqual(restore_player(full, restored), receipt)
            self.assertEqual(Journal(restored / "companion.sqlite3").ingredient_counts("1", "fixture"),
                             book.ingredient_counts("1", "fixture"))
            packet = root / "readings.json"
            export_player(book.path.parent, packet, readings_only=True)
            self.assertNotIn("ingredient_counts", json.loads(packet.read_text()))
            receiver = root / "receiver"
            ingest_readings(full, receiver)
            self.assertEqual(Journal(receiver / "companion.sqlite3").ingredient_counts("1", "fixture"), [])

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
