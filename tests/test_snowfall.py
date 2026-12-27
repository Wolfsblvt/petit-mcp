import unittest
from datetime import UTC, datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from petit_mcp import daily_tasks, snowfall
from petit_mcp import server
from petit_mcp.server import plan_snowfall_keepsake


def entry(stage, track, title, *, cost=None):
    row = {"neighbor": [{"name": {"eng": "Gale"}, "ref": "neighbor.7"}], "stage": stage,
           "track": {"eng": track}, "reward": [{"name": {"eng": title}}]}
    if cost is not None:
        row["cost"] = cost
    return row


TRACK = [entry(1, "Free", "Blue scarf", cost=6), entry(1, "Travel Pass", "Winter tools"),
         entry(2, "Free", "Pillar", cost=8), entry(2, "Travel Pass", "Windswept lantern"),
         entry(3, "Travel Pass", "Bell", cost=11)]


class SnowfallPlanner(unittest.IsolatedAsyncioTestCase):
    async def test_first_move_for_invitation_does_not_count_journaled_visits_as_starsea_encounters(self):
        during = snowfall.START + timedelta(days=1)
        with TemporaryDirectory() as state, patch.object(server, "private_dir", return_value=Path(state)), patch.object(
                server, "datetime", wraps=datetime) as clock:
            clock.now.return_value = during
            server.record_neighbor_visit("1", "test", "Rebella", during - timedelta(hours=2))
            server.record_neighbor_visit("1", "test", "Rebella", during - timedelta(hours=1))
            for encounters, level, status in [(None, 2, "check_progress"), (1, 2, "seek_encounter"),
                                             (2, 1, "raise_bond"), (2, 2, "requirements_reported_met")]:
                target = snowfall.Invitation(neighbor="Rebella", starsea_encounters=encounters, bond_level=level)
                plan = await server.what_should_i_do_next(snowfall_invitation=target)
                move = plan["recommendations"][0]
                self.assertIn("Rebella", move["action"])
                self.assertEqual(move["snowfall_invitation"]["status"], status)
                self.assertEqual(move["snowfall_invitation"]["encounters_missing_at_reading"],
                                 None if encounters is None else 2 - encounters)

    def test_postseason_invitation_requires_evidence_from_the_season(self):
        target = snowfall.Invitation(neighbor="Heyu", starsea_encounters=2, bond_level=4)
        for at, now, status in [(None, snowfall.START - timedelta(seconds=1), "upcoming"),
                                (None, snowfall.START, "requirements_reported_met"),
                                (None, snowfall.END, "season_ended"),
                                (snowfall.START, snowfall.END, "requirements_reported_met"),
                                (snowfall.START - timedelta(seconds=1), snowfall.START, "check_progress")]:
            move = snowfall.invitation_move(target.model_copy(update={"observed_at": at}), now)
            self.assertEqual(move["snowfall_invitation"]["status"], status)
        with self.assertRaises(ValueError):
            snowfall.Invitation(neighbor="Heyu", observed_at=datetime.now(UTC) + timedelta(days=1))

    async def test_pass_rows_share_stage_cost_and_earnings_remain_conditional(self):
        footprints = {"task": {"eng": "Catch", "deu": "Fang"}, "goal": {"eng": "Catch fish"},
                      "reward": [{"qty": 1, "name": {"eng": "Snowspring Archiboo", "deu": "Schneefigur"}}]}
        tables = {"/datasets/season-of-snowfall": {"sections": [{"id": "neighbor-keepsakes", "rows": TRACK}]},
                  "/datasets/daily-tasks": {"sections": [{"id": "footprints", "rows": [
                      {**footprints, "set": 1}, {**footprints, "set": 3}]},
                      {"id": "mingle", "rows": [{"task": {"eng": "Visit"}, "reward": [{"name": {"eng": "Jelly"}, "qty": 10}]}]}]}}
        report = daily_tasks.Checklist(tasks=[{"board": "footprints", "title": "Fang"}, {"board": "mingle", "title": "Visit"}])
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "data": tables[path]}) as fetch, patch(
                "petit_mcp.snowfall.datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime(2026, 12, 12, tzinfo=UTC)
            answer = await plan_snowfall_keepsake("neighbor.7", "Windswept lantern", 0, 3, 5, False, "deu", report)
            match, = answer["matches"]
            self.assertEqual(match["access"], "pass_required")
            self.assertEqual(match["budget"], {"status": "calculated", "archiboos_to_reach_stage": 11,
                             "additional_archiboos_needed": 6, "shortfall_if_listed_rewards_collected": 5})
            self.assertEqual(answer["footprints_outlook"]["potential_archiboos"], 1)
            self.assertEqual([c.args[0] for c in fetch.await_args_list], list(tables))
            self.assertTrue(all(c.kwargs == {"langs": "deu,eng"} for c in fetch.await_args_list))
            # A title and a numbered objective could refer to the same reward. Ask before adding another.
            selection = daily_tasks.Checklist(tasks=[report.tasks[0],
                {"board": "footprints", "title": "Catch fish", "set_number": 3}])
            for number, expected in [(None, 1), (3, 1), (1, 2)]:
                selection.tasks[0].set_number = number
                estimate = await plan_snowfall_keepsake("Gale", "Windswept lantern", 0, 3, 5, False, "deu", selection)
                outlook = estimate["footprints_outlook"]
                self.assertEqual(outlook["potential_archiboos"], expected)
                if number is None:
                    pending, = outlook["unresolved_tasks"]
                    self.assertEqual(pending["status"], "choose_set")
                    self.assertEqual([item["listed_sets"] for item in pending["choices"]], [[1], [3]])
                else:
                    self.assertFalse(outlook["unresolved_tasks"])
            done = daily_tasks.Checklist(tasks=[report.tasks[0].model_copy(update={"done": True})])
            checked = await plan_snowfall_keepsake("Gale", "Windswept lantern", 0, 3, 5, False, "deu", done)
            self.assertEqual(checked["footprints_outlook"]["potential_archiboos"], 0)
            self.assertEqual(checked["footprints_outlook"]["completed_footprints"][0]["report_indices"], [0])
            uncertain = await plan_snowfall_keepsake("neighbor.7", "Windswept lantern", 0, None, 5, False, "deu", report)
            budget = uncertain["matches"][0]["budget"]
            self.assertEqual(budget["shortfall_range_if_listed_rewards_collected"], {"minimum": 2, "maximum": 8})
            self.assertNotIn("shortfall_if_listed_rewards_collected", budget)
            clock.now.return_value = snowfall.PASS_SALES_END
            late = await plan_snowfall_keepsake("Gale", "Windswept lantern", 0, 3, 5, True)
            self.assertEqual(late["pass_sales_period"], "ended")
            self.assertEqual(late["pass_sales_end_exclusive_utc"], "2027-02-21T19:00:00+00:00")
            self.assertEqual(late["pass_period"], "active")
            self.assertEqual(late["ends_exclusive_utc"], "2027-02-21T22:00:00+00:00")
            clock.now.return_value = snowfall.END
            ended = await plan_snowfall_keepsake("Gale", "Bell", 2, 11, 0, True, checklist=report)
            self.assertEqual(ended["pass_period"], "ended")
            self.assertIsNone(ended["earning_activity"])
            self.assertNotIn("footprints_outlook", ended)
            self.assertEqual(ended["matches"][0]["budget"]["archiboos_to_reach_stage"], 11)

    def test_missing_progress_or_conflicting_costs_never_become_an_exact_shortfall(self):
        self.assertEqual(snowfall.stage_budget(TRACK, 3, None, None, 1)["archiboos_from_start"], 25)
        unknown = snowfall.stage_budget(TRACK, 3, 1, None, 1)
        self.assertEqual(unknown["archiboos_from_stage_boundary"], 19)
        self.assertEqual((unknown["additional_archiboos_at_least"], unknown["additional_archiboos_at_most"]), (10, 18))
        self.assertNotIn("additional_archiboos_needed", unknown)
        self.assertEqual(snowfall.stage_budget(TRACK, 2, 1, 9, 0)["status"], "check_next_stage_amount")
        for incomplete in ([TRACK[0], TRACK[-1]], [*TRACK, entry(2, "Travel Pass", "Other", cost=9)]):
            self.assertEqual(snowfall.stage_budget(incomplete, 3, 1, 0, 4), {"status": "stage_cost_unconfirmed", "stage": 2})
        self.assertEqual(snowfall.stage_budget(TRACK, 1, 2, None, None)["status"], "stage_already_reached")

    async def test_progress_requires_a_named_neighbor_and_source_failure_keeps_the_report(self):
        with self.assertRaises(ValueError):
            await plan_snowfall_keepsake(reward="Pillar", completed_stage=2)
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "3"}):
            result = await plan_snowfall_keepsake("Gale", "Pillar", 0, 6, 2)
        self.assertEqual((result["reference"]["retry_after"], result["player_report"]["available_archiboos"]), ("3", 2))
