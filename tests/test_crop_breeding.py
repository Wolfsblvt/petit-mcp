"""Verify the farming tool's geometry, evidence, and whole-plant handling."""

import unittest
from unittest.mock import patch

from pydantic import ValidationError

from petit_mcp import crop_breeding, server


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
