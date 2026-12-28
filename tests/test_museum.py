"""Donation observations stay private, dated and independent of discovery."""

from datetime import UTC, datetime, timedelta
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.journal import Journal
from petit_mcp.museum import MuseumDonation
from petit_mcp.transfer import export_player, ingest_readings, restore_player


ROLE = {"uid": "42", "server": "test"}
ENTRY = {**ROLE, "creature_id": "critter.1", "name": "Fixture Fin", "mark": "not_donated",
         "source": "screenshot", "observed_at": "2026-03-02T10:00:00+02:00"}


class MuseumMemory(unittest.IsolatedAsyncioTestCase):
    async def test_missing_question_counts_each_exhibit_and_names_the_rest_only_when_asked(self):
        def creature(number, name, exhibit):
            return {"id": f"critter.{number}", "kind": "critter", "name": name,
                    "extra": [{"label": "Exhibit", "value": exhibit}]}

        refs = [creature(1, "Fixture Fin", "Water · Pond"), creature(2, "Fixture Carp", "Water · Pond"),
                creature(3, "Fixture Bug", "Meadow"), creature(4, "Fixture Eel", "Water · Reef")]

        async def progress(**options):
            _, plan = await server.mcp.call_tool("plan_saved_museum_donations", {"planet": ROLE, **options})
            gallery = plan["gallery_progress"]
            return ({row.pop("hall"): row for row in gallery["halls"]},
                    {row.pop("exhibit"): row for row in gallery["exhibits"]})

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *_, **__: {"status": "ok", "data": refs}) as fetch:
            unsaved_halls, unsaved = await progress()
            await server.mcp.call_tool("record_museum_donations", {"entries": [{**ENTRY, "mark": "donated"}]})
            halls, named = await progress(name_unmarked=True, reports=[
                {"reports": {"critter.2": "donated"}, "observed_at": ENTRY["observed_at"]},
                {"reports": {"critter.2": "not_donated"}, "observed_at": ENTRY["observed_at"]}])

        # An unmarked creature is unknown. It never becomes "not donated".
        self.assertEqual(unsaved_halls["Water"], {"published": 3, "donated": 0, "not_donated": 0, "unmarked": 3})
        self.assertNotIn("unmarked_names", unsaved["Water · Reef"])
        self.assertEqual(halls["Water"], {"published": 3, "donated": 1, "not_donated": 0, "unmarked": 1, "conflicting": 1})
        self.assertNotIn("unmarked_names", named["Water · Pond"])
        self.assertEqual(named["Water · Reef"]["unmarked_names"], ["Fixture Eel"])
        self.assertEqual(named["Meadow"]["unmarked_names"], ["Fixture Bug"])
        self.assertEqual({call.args for call in fetch.await_args_list}, {("/critter",)})

    async def test_report_save_recall_and_plan_with_public_directory(self):
        async def call(name, arguments):
            _, result = await server.mcp.call_tool(name, arguments)
            return result

        refs = [{"id": f"critter.{i}", "kind": "critter", "name": name}
                for i, name in enumerate(("Fixture Fin", "Fixture Bug", "Fixture Other"), 1)]
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}):
            report = await call("plan_museum_donations", {"planet": ROLE, "source": "screenshot",
                "observed_at": ENTRY["observed_at"], "reports": {"Fixture Fin": "not_donated",
                "Fixture Bug": "not_donated", "Unreadable": "donated"}})
            self.assertEqual(len(report["museum_donations"]), 2)
            self.assertEqual((await call("list_museum_donations", ROLE))["entries"], [])
            await call("record_museum_donations", {"entries": report["museum_donations"]})
            await call("record_collection_entry", {**ROLE, "entry_id": "critter.1", "name": "Fixture Fin",
                       "state": "discovered", "category": "creatures"})
            await call("record_bag_counts", {**ROLE, "counts": {"critter.1": 1}, "observed_at": ENTRY["observed_at"]})

            # A fresh journal and conversation need only the planet, never the old report.
            saved = Journal(Path(state) / "companion.sqlite3").list_museum_donations(**ROLE)["entries"]
            self.assertEqual(len(saved), 2)
            with patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": refs},
                    {"status": "ok", "data": []}, {"status": "ok", "data": {"sections": []}}]) as fetch:
                plan = await call("plan_saved_museum_donations", {"planet": ROLE, "islet_outing": {},
                                                                  "include_vignettes": True})
            self.assertEqual([c.args for c in fetch.await_args_list], [("/critter",), ("/islet",), ("/datasets/vignettes",)])
            self.assertTrue(all("ids" not in c.kwargs for c in fetch.await_args_list))
            self.assertEqual(plan["saved_donations"], saved)
            self.assertEqual(plan["bag"]["bring_from_saved_bag"], ["critter.1"])
            self.assertEqual(plan["islet_outing"]["targets_checked"], 1)
            self.assertNotIn("ask_instead", plan["islet_outing"])
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}):
                unmarked = await call("plan_saved_museum_donations", {"planet": {**ROLE, "uid": "77"}, "islet_outing": {"weather": "snow"}})
            self.assertIn("find_what_to_catch", unmarked["islet_outing"]["ask_instead"])
            self.assertEqual({row["catalogue_id"] for group in plan["exhibits"] for row in group["creatures"]},
                             {"critter.1", "critter.2"})
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}):
                conflict = await call("plan_saved_museum_donations", {"planet": ROLE, "reports": [
                    {"reports": {"critter.1": "donated"}, "observed_at": ENTRY["observed_at"]}]})
            self.assertEqual(conflict["unresolved"][0]["reason"], "conflicting_status")
            self.assertEqual(conflict["bag"]["bring_from_saved_bag"], [])
            self.assertEqual((await call("list_museum_donations", ROLE))["entries"], saved)
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}) as fetch:
                unavailable = await call("plan_saved_museum_donations", {"planet": ROLE})
            fetch.assert_awaited_once_with("/critter", langs="eng")
            self.assertEqual(unavailable["saved_donations"], saved)
            missing = {row["catalogue_id"]: row for group in unavailable["exhibits"] for row in group["creatures"]}
            self.assertEqual(set(missing), {"critter.1", "critter.2"})
            self.assertTrue(all(row["reference_status"] == "catalogue_unavailable" for row in missing.values()))
            self.assertEqual(unavailable["bag"]["bring_from_saved_bag"], ["critter.1"])
            self.assertEqual(unavailable["unresolved"], [])
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs[1:]}) as fetch:
                partial = await call("plan_saved_museum_donations", {"planet": ROLE, "reports": [
                    {"reports": {"critter.1": "donated"}, "observed_at": ENTRY["observed_at"]}]})
            fetch.assert_awaited_once_with("/critter", langs="eng")
            self.assertEqual(partial["unresolved"][0]["reason"], "conflicting_status")
            self.assertEqual(partial["unresolved"][0]["catalogue_id"], "critter.1")
            self.assertEqual(partial["bag"]["bring_from_saved_bag"], [])
            self.assertEqual((await call("list_museum_donations", {**ROLE, "server": "other"}))["entries"], [])
            self.assertTrue((await call("forget_museum_donation", {**ROLE, "creature_id": "critter.1"}))["removed"])
            self.assertEqual((await call("list_collection_entries", ROLE))["entries"][0]["state"], "discovered")

    async def test_a_donation_told_now_needs_no_time_but_a_screenshot_does(self):
        told = {**{key: value for key, value in ENTRY.items() if key != "observed_at"}, "mark": "donated"}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            before = datetime.now(UTC)
            await server.mcp.call_tool("record_museum_donations", {"entries": [{**told, "source": "player_report", "observed_at": None}]})
            _, saved = await server.mcp.call_tool("list_museum_donations", ROLE)
            self.assertGreaterEqual(datetime.fromisoformat(saved["entries"][0]["observed_at"]), before)
            with self.assertRaisesRegex(Exception, "capture time"):
                await server.mcp.call_tool("record_museum_donations", {"entries": [{**told, "source": "screenshot"}]})
        with self.assertRaises(ValueError):
            MuseumDonation.model_validate({**told, "source": "player_report", "observed_at": None})

    def test_write_order_future_refusal_and_full_transfer(self):
        entry = MuseumDonation.model_validate(ENTRY)
        with TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / "source"
            book = Journal(source / "companion.sqlite3")
            future = entry.model_copy(update={"observed_at": datetime.now(UTC) + timedelta(days=1),
                                              "creature_id": "critter.2"})
            with self.assertRaises(ValueError):
                book.record_museum_donations([entry, future])
            self.assertEqual(book.list_museum_donations(**ROLE)["entries"], [])
            book.record_museum_donations([entry])
            older = entry.model_copy(update={"observed_at": entry.observed_at - timedelta(days=1), "mark": "donated"})
            self.assertEqual(book.record_museum_donations([older], True)["entries"][0]["status"], "newer_entry_preserved")
            conflict = entry.model_copy(update={"mark": "donated", "source": "player_report"})
            self.assertEqual(book.record_museum_donations([conflict])["entries"][0]["status"], "confirmation_required")
            book.record_museum_donations([conflict], True)
            current = book.list_museum_donations(**ROLE)["entries"]
            self.assertEqual((current[0]["mark"], current[0]["source"]), ("donated", "player_report"))
            full, readings = root / "full.json", root / "readings.json"
            receipt = export_player(source, full)
            packet = json.loads(full.read_text(encoding="utf-8"))
            self.assertEqual(packet["format"], "petit-player-v21")
            self.assertEqual(packet["museum_donations"], current)
            self.assertEqual(restore_player(full, root / "restored"), receipt)
            self.assertEqual(Journal(root / "restored" / "companion.sqlite3").list_museum_donations(**ROLE)["entries"], current)
            export_player(source, readings, readings_only=True)
            self.assertNotIn("museum_donations", json.loads(readings.read_text(encoding="utf-8")))
            ingest_readings(full, root / "receiver")
            self.assertEqual(Journal(root / "receiver" / "companion.sqlite3").list_museum_donations(**ROLE)["entries"], [])
            packet["format"] = "petit-player-v20"
            del packet["museum_donations"]
            legacy = root / "legacy.json"
            legacy.write_text(json.dumps(packet), encoding="utf-8")
            restore_player(legacy, root / "legacy")
            self.assertEqual(Journal(root / "legacy" / "companion.sqlite3").list_museum_donations(**ROLE)["entries"], [])
