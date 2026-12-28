"""Verify the farming tool's geometry, evidence, and whole-plant handling."""

from datetime import UTC, datetime, timedelta
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client
from pydantic import ValidationError

from petit_mcp import crop_breeding, pages, server
from petit_mcp.journal import Journal
from petit_mcp.transfer import crop_field_packet, export_player, import_crop_field_reports, restore_player


def tile(row, column, state, crop=None, grade=None):
    return {"row": row, "column": column, "state": state, "crop": crop, "grade": grade}


def reference(path, **_):
    if path == "/datasets/farming":
        sections = [
            {"id": "grades", "rows": [{"grade": "Dreamcrown", "level": 6}, {"grade": "Radiant Crown", "level": 12}]},
            {"id": "care", "rows": [{"check": "The plot is watered", "effect": "Water helps."},
                                     {"check": "Pests are on the plant", "effect": "Pests reduce quality."}]},
        ]
    else:
        sections = [{"id": "crops", "rows": [{"crop": {"eng": "Wheat", "deu": "Weizen"}}]}]
    return {"status": "ok", "data": {"sections": sections}}


class CropBreeding(unittest.IsolatedAsyncioTestCase):
    async def test_a_player_without_a_field_map_learns_the_route_and_what_to_keep(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=reference):
            _, open_question = await server.mcp.call_tool("plan_crop_breeding", {})
            _, wheat = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "target_grade": "radiant_crown"})
            with self.assertRaisesRegex(ValueError, "Name the base crop"):
                await crop_breeding.plan_current(None, crop_breeding.FieldReport(tiles=[tile(0, 0, "empty")]), None, "eng")
        self.assertEqual((open_question["crop"], open_question["target_grade"]), (None, "dreamcrown"))
        self.assertEqual([row["grade"] for row in open_question["grow_both_parents_first"]], ["plump", "strange"])
        self.assertIn("Leave one ripe Plump and one ripe Strange", open_question["what_to_harvest"])
        self.assertNotIn("candidate_tiles", open_question)
        self.assertEqual(wheat["care_reference"]["crop"]["name"], "Wheat")
        self.assertEqual(wheat["care_reference"]["target"]["required_skill"], 12)

    async def test_future_field_waits_before_advising_a_parent_move(self):
        role = {"uid": "42", "server": "garden"}
        now = datetime.now(UTC)
        later = now + timedelta(seconds=90)
        field = {"source": "screenshot", "observed_at": later.isoformat(), "farming_skill": 7, "seeds_on_hand": 1,
                 "tiles": [tile(0, 0, "ripe", "Wheat", "plump"), tile(0, 1, "empty"),
                           tile(1, 0, "empty"), tile(1, 1, "empty"), tile(5, 5, "ripe", "Wheat", "strange")]}
        report = {"report_id": str(uuid4()), "name": "North orchard", "crop": "Wheat", "target_grade": "dreamcrown", "field": field}
        selection = {"planet": role, "saved_report_id": report["report_id"]}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=reference) as lookup:
            await server.mcp.call_tool("record_crop_field_report", {**role, "report": report})
            with patch.object(crop_breeding, "datetime", wraps=datetime) as planner_time:
                planner_time.now.return_value = now
                _, saved = await server.mcp.call_tool("plan_crop_breeding", selection)
                _, direct = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": field})
                lookup.assert_not_awaited()
                planner_time.now.return_value = later
                _, ready = await server.mcp.call_tool("plan_crop_breeding", selection)
        for result in (direct, saved):
            self.assertEqual(result["status"], "check_observation_time")
            self.assertIn("Check the capture time", result["next_step"])
            self.assertEqual(datetime.fromisoformat(result["observation"]["observed_at"]), later)
            self.assertNotIn("replanting_option", result)
            self.assertNotIn("care_reference", result)
        self.assertEqual(ready["saved_report"], saved["saved_report"])
        self.assertEqual(ready["replanting_option"]["place_whole_plants"][0]["from_tile"], [5, 5])
        self.assertEqual(ready["seed_budget"]["covered_by_reported_seeds"], 1)

    async def test_saved_field_reopens_on_its_planet_and_never_replaces_a_correction_on_import(self):
        role = {"uid": "42", "server": "garden"}
        field = {"source": "screenshot", "observed_at": "2026-03-08T06:00:05.123456789-04:00",
                 "seeds_on_hand": 0, "harvested_produce": {"strange": 3},
                 "tiles": [{"row": -1, "column": 0, "state": "empty"},
                           {"row": -1, "column": 1, "state": "unknown"}]}
        report = {"report_id": str(uuid4()), "name": "Orchard edge", "crop": "Wheat", "target_grade": "dreamcrown", "field": field}
        entry = {**role, **report}
        with TemporaryDirectory() as temp:
            path = Path(temp) / "player.json"
            state = Path(temp) / "state"
            packet = crop_field_packet([entry, {**entry, "uid": "43"}])
            path.write_text(json.dumps(packet), encoding="utf-8")
            self.assertEqual(import_crop_field_reports(path, state, ("42", "garden")),
                             {"added": 1, "already_present": 0, "conflicts": [], "other_planet_reports": 1})
            retry = import_crop_field_reports(path, state, ("42", "garden"))
            self.assertEqual(retry["already_present"], 1)
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": str(state)})
            async with stdio_client(params) as pipes, ClientSession(*pipes) as session:
                await session.initialize()
                selection = {"planet": role, "saved_report_id": report["report_id"]}
                # The subprocess read works without the live catalogue or a gameplay account.
                listed = await session.call_tool("list_crop_field_reports", {**role, "report_id": report["report_id"]})
                self.assertFalse(listed.isError, listed.content)
                self.assertEqual(json.loads(listed.content[0].text)["reports"], [report])
                for args in ({**selection, "planet": {**role, "uid": "43"}}, {**selection, "field": field}):
                    self.assertTrue((await session.call_tool("plan_crop_breeding", args)).isError)
                changed = {**report, "name": "Lower orchard"}
                update = await session.call_tool("record_crop_field_report", {**role, "report": changed, "replacing": report})
                self.assertFalse(update.isError, update.content)
                self.assertEqual(json.loads(update.content[0].text)["status"], "recorded")
                remove = await session.call_tool("forget_crop_field_report", {**role, "report": report})
                self.assertFalse(json.loads(remove.content[0].text)["removed"])
            conflict = import_crop_field_reports(path, state, ("42", "garden"))
            self.assertEqual(conflict["conflicts"], [report["report_id"]])
            final = Path(temp) / "final.json"
            export_player(state, final)
            restored = Path(temp) / "restored"
            self.assertEqual(restore_player(final, restored)["crop_field_reports"], 1)
            journal = Journal(restored / "companion.sqlite3")
            self.assertEqual(journal.crop_fields(**role), [{**role, **changed}])
            self.assertEqual(journal.crop_fields(uid="43", server="garden"), [])
            older = Path(temp) / "mislabeled.json"
            older.write_text(json.dumps({**packet, "format": "petit-player-v26"}), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "version 27"):
                restore_player(older, Path(temp) / "reject-old")

    async def test_a_page_with_two_pictures_does_not_block_adding_a_saved_bed(self):
        from test_journal_pages import GREEN_PNG, PNG
        planet = ("42", "garden")
        bed = {"report_id": str(uuid4()), "name": "Orchard edge", "crop": "Wheat", "target_grade": "dreamcrown",
               "field": {"source": "screenshot", "observed_at": "2026-03-08T06:00:05-04:00", "seeds_on_hand": 0,
                         "tiles": [{"row": 0, "column": 0, "state": "empty"}]}}
        already = {**bed, "report_id": str(uuid4()), "name": "River bed"}
        with TemporaryDirectory() as temp:
            sender, receiver, first, full = (Path(temp) / name for name in ("sender", "receiver", "first.json", "full.json"))
            first.write_text(json.dumps(crop_field_packet([{"uid": "42", "server": "garden", **bed}])), encoding="utf-8")
            import_crop_field_reports(first, sender, planet)
            first.write_text(json.dumps(crop_field_packet([{"uid": "42", "server": "garden", **already}])), encoding="utf-8")
            import_crop_field_reports(first, receiver, planet)
            pages.save(Journal(sender / "companion.sqlite3"), None, uuid4(), "Two views", "", "", None, None,
                       pictures_base64=[PNG, GREEN_PNG])
            export_player(sender, full)
            self.assertEqual(json.loads(full.read_text(encoding="utf-8"))["format"], "petit-player-v30")
            self.assertEqual(import_crop_field_reports(full, receiver, planet),
                             {"added": 1, "already_present": 0, "conflicts": [], "other_planet_reports": 0})
            saved = Journal(receiver / "companion.sqlite3").crop_fields(uid="42", server="garden")
            self.assertEqual({entry["name"] for entry in saved}, {"Orchard edge", "River bed"})

    async def test_diagonal_pair_uses_two_candidate_tiles_and_keeps_harvests_separate(self):
        field = {
            "source": "screenshot", "observed_at": "2026-03-08T06:00:00+00:00", "farming_skill": 7,
            "watered_this_stage": False, "pests_present": True, "seeds_on_hand": 1,
            "tiles": [
                tile(0, 0, "ripe", "Wheat", "plump"), tile(1, 1, "ripe", "Weizen", "strange"),
                tile(0, 1, "empty"), tile(1, 0, "growing", "Wheat"),
                tile(0, 2, "ripe", "Wheat", "regular"), tile(1, 2, "ripe", "Rice", "plump"),
                tile(2, 1, "ripe", "Wheat", "dreamcrown"),
            ],
        }
        with patch("petit_mcp.catalogue.fetch", side_effect=reference) as lookup:
            _, answer = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Weizen", "field": field, "language": "deu"})
        self.assertEqual(answer["protect_ripe_parents"], {"plump": [[0, 0]], "strange": [[1, 1]]})
        self.assertEqual([(row["tile"], row["action"]) for row in answer["candidate_tiles"]],
                         [([0, 1], "sow"), ([1, 0], "keep_growing")])
        self.assertEqual(answer["harvestable_without_using_a_parent"], [[0, 2]])
        self.assertEqual(answer["ripe_crown_crops"], [{"tile": [2, 1], "grade": "dreamcrown"}])
        self.assertEqual(answer["seed_budget"], {"candidate_spaces": 1, "covered_by_reported_seeds": 1})
        self.assertEqual(answer["care_reference"]["target"]["skill_status"], "level_met")
        self.assertEqual([step["condition"] for step in answer["care_reference"]["care_now"]],
                         ["watered_this_stage", "pests_present"])
        self.assertEqual(answer["observation"]["source"], "screenshot")
        self.assertEqual([(call.args, call.kwargs) for call in lookup.await_args_list],
                         [(("/datasets/farming",), {"langs": "deu,eng"}), (("/datasets/crop-grades",), {"langs": "deu,eng"})])

    async def test_harvested_produce_cannot_fill_a_parent_slot_but_dug_up_plant_can(self):
        field = {"tiles": [tile(0, 0, "ripe", "Wheat", "plump"), tile(0, 1, "empty"),
                           tile(1, 0, "empty"), tile(1, 1, "empty")],
                 "farming_skill": 6, "harvested_produce": {"strange": 3}}
        with patch("petit_mcp.catalogue.fetch", side_effect=reference):
            _, harvested = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": field})
            field["dug_up_plants"] = {"strange": 1}
            _, dug_up = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": field})
            field["dug_up_plants"] = {"strange": 0}
            field["tiles"].append(tile(5, 5, "ripe", "Wheat", "strange"))
            _, move = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": field})
        self.assertIsNone(harvested["replanting_option"])
        self.assertEqual(harvested["candidate_tiles"], [])
        placement, = dug_up["replanting_option"]["place_whole_plants"]
        self.assertEqual(placement, {"grade": "strange", "from": "dug_up", "to": [0, 1]})
        self.assertEqual(dug_up["replanting_option"]["candidate_sow_tiles"], [[1, 0], [1, 1]])
        self.assertEqual(dug_up["candidate_tiles"], [])
        self.assertIsNone(dug_up["seed_budget"]["covered_by_reported_seeds"])
        self.assertEqual(move["replanting_option"]["place_whole_plants"],
                         [{"grade": "strange", "from": "standing", "from_tile": [5, 5], "to": [0, 1]}])

    async def test_one_dug_up_parent_opens_both_confirmed_squares(self):
        fixed = [tile(1, 0, "ripe", "Wheat", "plump"), tile(1, 1, "empty"),
                 tile(0, 0, "empty"), tile(2, 0, "empty"), tile(2, 1, "empty")]
        field = {"farming_skill": 7, "seeds_on_hand": 3, "dug_up_plants": {"strange": 1}}
        with patch("petit_mcp.catalogue.fetch", side_effect=reference):
            _, confirmed = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": {
                **field, "tiles": fixed + [tile(0, 1, "empty")],
            }})
            _, uncertain = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": {
                **field, "tiles": fixed + [tile(0, 1, "unknown")],
            }})
        option = confirmed["replanting_option"]
        self.assertEqual(option["place_whole_plants"], [{"grade": "strange", "from": "dug_up", "to": [1, 1]}])
        self.assertEqual(option["candidate_sow_tiles"], [[0, 0], [0, 1], [2, 0], [2, 1]])
        self.assertEqual(len(option["shared_squares"]), 2)
        self.assertEqual(confirmed["protect_ripe_parents"]["plump"], [[1, 0]])
        self.assertEqual(confirmed["seed_budget"], {"candidate_spaces": 4, "covered_by_reported_seeds": 3})
        self.assertEqual(uncertain["replanting_option"]["candidate_sow_tiles"], [[2, 0], [2, 1]])
        self.assertEqual(len(uncertain["replanting_option"]["shared_squares"]), 1)

    async def test_seed_count_changes_the_next_step_without_hiding_replanting(self):
        field = {"farming_skill": 7, "tiles": [tile(0, 0, "ripe", "Wheat", "plump"), tile(0, 1, "empty"),
                  tile(1, 0, "empty"), tile(1, 1, "empty"), tile(5, 5, "ripe", "Wheat", "strange")]}
        with patch("petit_mcp.catalogue.fetch", side_effect=reference):
            _, unknown = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": field})
            _, empty = await server.mcp.call_tool("plan_crop_breeding", {
                "crop": "Wheat", "field": {**field, "seeds_on_hand": 0},
            })
            _, stocked = await server.mcp.call_tool("plan_crop_breeding", {
                "crop": "Wheat", "field": {**field, "seeds_on_hand": 1},
            })
            _, locked = await server.mcp.call_tool("plan_crop_breeding", {
                "crop": "Wheat", "target_grade": "radiant_crown", "field": {**field, "seeds_on_hand": 1},
            })
            _, unchecked = await server.mcp.call_tool("plan_crop_breeding", {
                "crop": "Wheat", "field": {**field, "seeds_on_hand": 1, "farming_skill": None},
            })

        self.assertIn("Check how many seeds", unknown["next_step"])
        self.assertIn("Get more seeds", empty["next_step"])
        self.assertIn("Prepare the suggested bed", stocked["next_step"])
        self.assertIn("Keep the parent plants", locked["next_step"])
        self.assertIn("Check the Farming Skill", unchecked["next_step"])
        for result, budget in [(unknown, None), (empty, 0), (stocked, 1), (locked, 1), (unchecked, 1)]:
            self.assertEqual(result["replanting_option"]["place_whole_plants"], [
                {"grade": "strange", "from": "standing", "from_tile": [5, 5], "to": [0, 1]},
            ])
            self.assertEqual(result["replanting_option"]["candidate_sow_tiles"], [[1, 0], [1, 1]])
            self.assertEqual(result["seed_budget"], {"candidate_spaces": 2, "covered_by_reported_seeds": budget})
            self.assertEqual(result["replanting_option"]["move_after"], result["next_step"])

    async def test_sparse_and_mixed_crop_reports_keep_unseen_tiles_unknown(self):
        field = crop_breeding.FieldReport(source="screenshot", tiles=[
            tile(0, 0, "ripe", "Wheat", "plump"), tile(0, 1, "ripe", "Wheat", "strange"), tile(1, 0, "empty"),
            tile(-1, 0, "growing", "Corn"), tile(-1, 1, "ripe", "Corn", "strange"),
            tile(0, 2, "empty"), tile(1, 2, "empty"),
        ])
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
            answer = await crop_breeding.plan("Wheat", field, "dreamcrown", "eng")
        self.assertEqual(answer["candidate_tiles"], [])
        self.assertEqual(answer["check_tiles"], [(1, 1)])
        self.assertEqual(answer["protect_ripe_parents"], {"plump": [(0, 0)], "strange": [(0, 1)]})
        self.assertIsNone(answer["observation"]["observed_at"])
        self.assertEqual(answer["care_reference"]["target"]["skill_status"], "unknown")

    async def test_check_existing_pair_before_moving_whole_parents(self):
        fixed_tiles = [
            tile(0, 0, "ripe", "Wheat", "plump"), tile(0, 1, "ripe", "Wheat", "strange"),
            tile(1, 0, "empty"), tile(-1, 0, "untilled"),
            tile(0, 3, "empty"), tile(0, 4, "empty"), tile(1, 3, "empty"), tile(1, 4, "empty"),
        ]
        with patch("petit_mcp.catalogue.fetch", side_effect=reference):
            unknown_field = {"tiles": [*fixed_tiles, tile(1, 1, "unknown")], "farming_skill": 6, "seeds_on_hand": 2}
            _, unknown = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": unknown_field})
            cleared_field = {**unknown_field, "tiles": [*fixed_tiles, tile(1, 1, "empty")]}
            _, cleared = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": cleared_field})
            blocked_field = {**unknown_field, "tiles": [*fixed_tiles, tile(1, 1, "untilled")]}
            _, blocked = await server.mcp.call_tool("plan_crop_breeding", {"crop": "Wheat", "field": blocked_field})

        self.assertEqual(unknown["check_tiles"], [[1, 1]])
        self.assertEqual(unknown["protect_ripe_parents"], {"plump": [[0, 0]], "strange": [[0, 1]]})
        self.assertIsNone(unknown["replanting_option"])
        self.assertEqual(unknown["seed_budget"]["candidate_spaces"], 0)
        self.assertEqual([row["tile"] for row in cleared["candidate_tiles"]], [[1, 0], [1, 1]])
        self.assertIsNone(cleared["replanting_option"])
        self.assertEqual(blocked["check_tiles"], [])
        self.assertEqual(
            {tuple(move["from_tile"]) for move in blocked["replanting_option"]["place_whole_plants"]},
            {(0, 0), (0, 1)},
        )

    async def test_ordinary_ripe_crop_is_a_possible_planting_tile_after_harvest(self):
        field = crop_breeding.FieldReport(farming_skill=7, seeds_on_hand=2, tiles=[
            tile(0, 0, "ripe", "Wheat", "plump"), tile(0, 1, "ripe", "Wheat", "strange"),
            tile(1, 0, "ripe", "Wheat", "regular"), tile(1, 1, "ripe", "Wheat", None),
        ])
        with patch("petit_mcp.catalogue.fetch", side_effect=reference):
            answer = await crop_breeding.plan("Wheat", field, "dreamcrown", "eng")
        harvest, = answer["candidate_tiles"]
        self.assertEqual((harvest["tile"], harvest["action"]), ((1, 0), "harvest_then_check"))
        self.assertEqual(answer["harvestable_without_using_a_parent"], [(1, 0)])
        self.assertEqual(answer["seed_budget"], {"candidate_spaces": 0, "covered_by_reported_seeds": 0})

    def test_duplicates_cannot_overwrite_field_evidence(self):
        with self.assertRaisesRegex(ValidationError, "Report a tile only once"):
            crop_breeding.FieldReport(tiles=[tile(0, 0, "ripe", "Wheat", "strange"), tile(0, 0, "empty")])
