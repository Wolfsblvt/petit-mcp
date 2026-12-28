import unittest
from datetime import datetime
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from uuid import UUID

from petit_mcp import daily_tasks, server, transfer
from petit_mcp.ingredients import PlanetRole


def row(title, goal, set_number=None):
    return {"task": {"eng": title}, "goal": {"eng": goal},
            **({"set": set_number} if set_number is not None else {})}


TABLE = {"sections": [
    {"id": "footprints", "rows": [row("Pond", "Catch fish", 1), row("Wheel", "Play the wheel", 1),
                                  row("Wheel", "Play the wheel", 3)]},
    {"id": "footprints-starter", "rows": [row("Sell Creatures", "Sell fish", 1), row("Sell Creatures", "Sell insects", 2)]},
    {"id": "bazaar-first-tasks", "rows": [row("A Bazaar ride", "Play the wheel")]},
    {"id": "mingle", "rows": [{"task": {"eng": "Visit the port", "deu": "Besuche den Hafen"},
                                "reward": [{"name": {"eng": "Jelly", "deu": "Gelee"}, "qty": 5}]}]},
    {"id": "bazaar-first-rewards", "rows": [{"count": 3, "reward": [{"name": {"eng": "Ticket"}, "qty": 2}]}]}]}


def task(board, title, **fields):
    return {"board": board, "title": title, **fields}


class DailyTaskPlan(unittest.IsolatedAsyncioTestCase):
    async def test_open_neighbor_tasks_offer_the_correct_planner_in_the_display_language(self):
        labels = [
            ("Gifts", "Give gifts to Neighbors", "Geschenke", "Nachbarn beschenken", "plan_neighbor_gift_round"),
            ("Chat", "Chat with Neighbors", "Plaudern", "Mit Nachbarn plaudern", "plan_neighbor_round"),
        ]
        table = {"sections": [{"id": "footprints", "rows": [
            {"set": 1, "task": {"eng": title, "deu": translated}, "goal": {"eng": action, "deu": localized}}
            for title, action, translated, localized, _ in labels
        ]}]}
        with TemporaryDirectory() as state, patch.object(server, "private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}):
            for _, _, title, action, tool in labels:
                checklist = daily_tasks.Checklist(tasks=[task("footprints", title, set_number=1, done=False)])
                report = await server.what_should_i_do_next(checklist=checklist, language="deu")
                first = report["recommendations"][0]
                self.assertEqual(first["action"], action)
                self.assertEqual(first["follow_up"]["tool"], tool)
                self.assertEqual(first["follow_up"], report["daily_plan"]["activities"][0]["follow_up"])
                self.assertEqual("gifted_since" in first["follow_up"]["guidance"], tool == "plan_neighbor_gift_round")

            completed = daily_tasks.Checklist(tasks=[task("footprints", "Plaudern", done=True)])
            report = await server.what_should_i_do_next(checklist=completed, language="deu")
            self.assertNotIn("follow_up", report["daily_plan"]["reported_done"][0])

    async def test_gift_clock_checks_footprints_against_the_game_day(self):
        table = {"sections": [{"id": "footprints", "rows": [
            row("Gifts", "Give gifts to Neighbors", 1), row("Wheel", "Play the wheel", 1)]}]}
        role = {"uid": "1", "server": "fixture"}
        board = {"source": "screenshot", "observed_at": "2026-03-01T04:55:00Z", "tasks": [
            task("footprints", "Gifts", set_number=1, done=False),
            task("footprints", "Wheel", set_number=1, done=True)]}
        clock = {"game_server": "europe", "local_timezone": "UTC"}

        async def visit(**timing):
            _, result = await server.mcp.call_tool("what_should_i_do_next", {**role, "checklist": board, **timing})
            return result

        with (TemporaryDirectory() as state, patch.object(server, "private_dir", return_value=Path(state)),
              patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}),
              patch("petit_mcp.before_reset.datetime", wraps=datetime) as reset,
              patch.object(daily_tasks, "datetime", wraps=datetime) as tasks):
            reset.now.return_value = tasks.now.return_value = datetime.fromisoformat("2026-03-01T05:05:00Z")
            stale = await visit(gift_clock=clock)
            self.assertEqual(stale["daily_plan"]["recheck_indices"], [0, 1])
            self.assertEqual(stale["daily_plan"]["activities"], [])
            self.assertEqual(stale["daily_plan"]["reported_done"], [])
            self.assertFalse(any("follow_up" in r for r in stale["recommendations"]))
            self.assertIn("2026-03-01T05:00:00+00:00", stale["recommendations"][0]["reason"])
            custom = await visit(gifted_since="2026-03-01T05:00:00Z")
            self.assertEqual(custom["daily_plan"]["activities"][0]["action"], "Give gifts to Neighbors")
            board["tasks"][0]["confirmed_at"] = "2026-03-01T05:00:00Z"
            fresh = await visit(gift_clock=clock)
            self.assertEqual(fresh["daily_plan"]["recheck_indices"], [1])
            self.assertEqual(fresh["recommendations"][0]["follow_up"]["tool"], "plan_neighbor_gift_round")
            reset.now.return_value = tasks.now.return_value = datetime.fromisoformat("2026-03-02T00:05:00Z")
            overnight = await visit(gift_clock=clock)
            self.assertEqual(overnight["daily_plan"]["activities"][0]["action"], "Give gifts to Neighbors")

    async def test_saved_board_is_reused_and_restored_without_confirming_other_rows(self):
        board = daily_tasks.Checklist(source="screenshot", observed_at="2026-12-12T18:00:00+01:00", tasks=[
            task("footprints", "Wheel", set_number=3, done=False), task("footprints", "Pond", set_number=1)])
        planet = PlanetRole(uid="1", server="fixture")
        with (TemporaryDirectory() as directory, patch.object(daily_tasks, "datetime", wraps=datetime) as clock,
              patch("petit_mcp.catalogue.fetch", side_effect=lambda *_args, **_kwargs: {"status": "ok", "data": TABLE})):
            root = Path(directory)
            source, restored = root / "source", root / "restored"
            clock.now.return_value = datetime.fromisoformat("2026-12-13T18:05:00+01:00")
            with patch.object(server, "private_dir", return_value=source):
                saved = server.save_task_checklist(board, planet)["board"]
                revision = UUID(saved["revision"])
                self.assertEqual(server.save_task_checklist(board, planet)["board"], saved)
                self.assertEqual(server.get_saved_task_checklist()["status"], "missing")
                self.assertEqual(server.get_saved_task_checklist(PlanetRole(uid="2", server="fixture"))["status"], "missing")
                self.assertIn("daily_plan", await server.what_should_i_do_next())
                other = {"uid": "2", "server": "fixture"}
                server.journal().record_bag_counts(**other, counts={"forage.1": 1}, observed_at=board.observed_at)
                self.assertNotIn("daily_plan", await server.what_should_i_do_next())
                plan = await server.what_should_i_do_next(uid="1", server="fixture")
                self.assertEqual(plan["daily_plan"]["activities"], [])
                changed = server.set_saved_task_done(revision, 0, False, planet, clock.now.return_value)["board"]
                with self.assertRaises(ValueError):
                    server.set_saved_task_done(revision, 1, True, planet)
                self.assertNotIn("done", changed["checklist"]["tasks"][1])
                backup = root / "backup.json"
                receipts = transfer.export_player(source, backup)
                self.assertEqual(json.loads(backup.read_text(encoding="utf-8"))["format"], "petit-player-v21")
                self.assertEqual(transfer.restore_player(backup, restored), receipts)
                readings, _ = transfer.player_packet(source, readings_only=True)
                self.assertNotIn("saved_task_boards", readings)
            with patch.object(server, "private_dir", return_value=restored):
                self.assertEqual(server.get_saved_task_checklist(planet)["board"], changed)
                plan = await server.what_should_i_do_next(uid="1", server="fixture")
                self.assertEqual(plan["recommendations"][0]["action"], "Play the wheel")
                self.assertEqual(plan["daily_plan"]["saved_board"]["revision"], changed["revision"])
                self.assertEqual(plan["daily_plan"]["checklist_observation"], board.observation())
                self.assertNotIn("daily_plan", await server.what_should_i_do_next(uid="1", server="fixture", use_saved_checklist=False))

    async def test_same_objective_in_different_sets_keeps_independent_checkmarks(self):
        report = daily_tasks.Checklist(tasks=[task("footprints", "Wheel", set_number=1),
                                              task("footprints", "Wheel", set_number=3, done=True),
                                              task("footprints", "Play the wheel", set_number=3)])
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": TABLE}):
            daily = await daily_tasks.plan(report, "eng")
        self.assertEqual(daily["activities"][0]["tasks"][0]["report_indices"], [0])
        self.assertEqual(daily["reported_done"][0]["report_indices"], [1, 2])

    async def test_shared_objectives_keep_other_boards_but_never_count_two_sets_as_two_boards(self):
        table = {"sections": [{"id": "footprints", "rows": [
            *TABLE["sections"][0]["rows"], row("Pond again", "Catch fish", 2)]}, *TABLE["sections"][1:]]}
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}):
            shared = await server.search_daily_tasks(shared_only=True)
            self.assertEqual([m["title"] for m in shared["matches"]], ["Wheel", "A Bazaar ride"])
            self.assertEqual(await server.search_daily_tasks("ride", "bazaar-first-tasks", shared_only=True), shared)
            self.assertEqual((await server.search_daily_tasks("ride", "footprints", shared_only=True))["matches"], [])
            self.assertEqual((await server.search_daily_tasks("fish", shared_only=True))["matches"], [])
            with self.assertRaises(ValueError):
                await server.search_daily_tasks()

    async def test_partial_names_produce_exact_localized_checklist_choices(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": TABLE}) as fetch:
            english = await server.search_daily_tasks("port", language="deu")
            fetch.assert_awaited_once_with("/datasets/daily-tasks", langs="deu,eng")
            german = await server.search_daily_tasks("HAFEN", language="deu")
            self.assertEqual(english, german)
            self.assertEqual(english["matches"][0]["checklist_task"], task("mingle", "Besuche den Hafen"))
            wheel = await server.search_daily_tasks("wheel")
            self.assertEqual([m["board"] for m in wheel["matches"]], ["footprints", "bazaar-first-tasks"])
            self.assertEqual(wheel["matches"][0]["listed_sets"], [1, 3])
            self.assertNotIn("set_number", wheel["matches"][0]["checklist_task"])
            self.assertEqual(wheel["matches"][0]["set_choices"],
                             [task("footprints", "Wheel", set_number=n) for n in (1, 3)])
            pond, = (await server.search_daily_tasks("pond"))["matches"]
            self.assertEqual(pond["checklist_task"], task("footprints", "Pond"))
            self.assertEqual(pond["set_choices"], [task("footprints", "Pond", set_number=1)])
            numbered = await daily_tasks.plan(daily_tasks.Checklist(tasks=pond["set_choices"]), "eng")
            self.assertEqual(numbered["activities"][0]["tasks"][0]["listed_sets"], [1])
            exact, = (await server.search_daily_tasks("set 3"))["matches"]
            self.assertEqual(exact["checklist_task"], task("footprints", "Wheel", set_number=3))
            self.assertEqual(exact["listed_sets"], [3])
            paired = await server.search_daily_tasks("set 3", shared_only=True)
            self.assertEqual(paired["matches"], [exact, wheel["matches"][1]])
            insects = await server.search_daily_tasks("insect", board="footprints-starter")
            self.assertEqual(len(insects["matches"]), 1)
            self.assertEqual(insects["matches"][0]["checklist_task"], task("footprints-starter", "Sell Creatures", set_number=2))
            confirmed = [m["checklist_task"] for m in wheel["matches"] + insects["matches"]]
            plan = await daily_tasks.plan(daily_tasks.Checklist(tasks=confirmed), "eng")
            self.assertEqual(plan["unresolved"], [])
            self.assertEqual([a["action"] for a in plan["activities"]], ["Play the wheel", "Sell insects"])
            self.assertEqual((await server.search_daily_tasks("wheel", board="mingle"))["matches"], [])

    async def test_no_match_is_distinct_from_an_unavailable_guide(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": {}},
                                                             {"status": "rate_limited", "retry_after": "7"}]):
            self.assertEqual((await server.search_daily_tasks("port"))["status"], "source_schema_changed")
            self.assertEqual(await server.search_daily_tasks("fish"), {"status": "rate_limited", "retry_after": "7"})

    async def test_unavailable_guide_preserves_reports_without_guessing_shared_tasks(self):
        data = daily_tasks.Checklist(tasks=[task("footprints", "Pond", done=True),
                                          task("footprints", "Wheel", set_number=3),
                                          task("bazaar-first-tasks", "A Bazaar ride")])
        with TemporaryDirectory() as state, patch.object(server, "private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
            response = await server.what_should_i_do_next(minutes=15, checklist=data)
            first = response["recommendations"][0]
            self.assertEqual(first["source"], "player checklist")
            self.assertIn("Wheel", first["action"])
            self.assertIn("Set 3", first["action"])
            self.assertNotIn("daily_tasks", first)
            self.assertEqual(response["session_plan"]["remaining_minutes"], 15)
            self.assertEqual(response["daily_plan"]["player_report"], data.model_dump(exclude_none=True))
            self.assertFalse(response["suggest_task_search"])
            for item in data.tasks:
                item.done = True
            self.assertNotIn("Wheel", (await server.what_should_i_do_next(checklist=data))["recommendations"][0]["action"])

    async def test_real_plan_groups_matching_tasks_and_excludes_completed_reports(self):
        data = daily_tasks.Checklist(tasks=[task("footprints", "Pond"), task("footprints", "Wheel"),
            task("bazaar-first-tasks", "A Bazaar ride"), task("mingle", "Visit the port", done=True),
            task("mingle", "Besuche den Hafen")], bazaar_first_completed=2)
        with TemporaryDirectory() as state, patch.object(server, "private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": TABLE}) as fetch:
            response = await server.what_should_i_do_next(minutes=15, language="deu", checklist=data)
            fetch.assert_awaited_once_with("/datasets/daily-tasks", langs="deu,eng")
            first = response["recommendations"][0]
            self.assertEqual(first["action"], "Play the wheel")
            self.assertEqual([item["title"] for item in first["daily_tasks"]], ["Wheel", "A Bazaar ride"])
            self.assertEqual(first["daily_tasks"][0]["listed_sets"], [1, 3])
            daily = response["daily_plan"]
            self.assertEqual([g["action"] for g in daily["activities"]], ["Play the wheel", "Catch fish"])
            self.assertEqual(daily["reported_done"][0]["listed_rewards"], [{"name": "Gelee", "qty": 5}])
            self.assertEqual(daily["reported_done"][0]["report_indices"], [3, 4])
            self.assertEqual([task["report_indices"] for task in first["daily_tasks"]], [[1], [2]])
            self.assertEqual(daily["one_time_bazaar_milestones"]["next_threshold"]["remaining"], 1)
            self.assertEqual(response["session_plan"]["remaining_minutes"], 15)
            self.assertNotIn("daily_plan", await server.what_should_i_do_next())
            self.assertEqual(fetch.await_count, 1)

    async def test_screenshot_checklist_keeps_its_date_in_plan_and_recommendation(self):
        data = daily_tasks.Checklist(tasks=[task("footprints", "Pond"), task("footprints", "Wheel", set_number=3, done=False)],
                                     source="screenshot",
                                     observed_at="2026-12-12T18:20:00+01:00")
        with TemporaryDirectory() as state, patch.object(server, "private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=[
                    {"status": "ok", "data": TABLE}, {"status": "source_unavailable"}
                ]), patch.object(daily_tasks, "datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromisoformat("2026-12-12T19:00:00+01:00")
            for expected in ["screenshot checklist and Miracle Parade", "screenshot checklist"]:
                response = await server.what_should_i_do_next(minutes=15, checklist=data)
                self.assertEqual(response["daily_plan"]["checklist_observation"], {
                    "source": "screenshot", "observed_at": "2026-12-12T18:20:00+01:00"
                })
                first = response["recommendations"][0]
                self.assertEqual(first["source"], expected)
                self.assertIn("wheel", first["action"].lower())
                self.assertIn("2026-12-12T18:20:00+01:00", first["reason"])
                self.assertIn("Check the current counters in game", first["reason"])
                if expected.endswith("Miracle Parade"):
                    unknown, = response["daily_plan"]["unresolved"]
                    self.assertEqual(unknown["status"], "completion_unknown")
                    self.assertIsNone(unknown["done"])
                else:
                    self.assertNotIn("done", response["daily_plan"]["player_report"]["tasks"][0])

    async def test_older_undated_and_future_screenshots_ask_for_the_current_board(self):
        with (
            patch("petit_mcp.catalogue.fetch", side_effect=lambda *_args, **_kwargs: {"status": "ok", "data": TABLE}),
            patch.object(daily_tasks, "datetime", wraps=datetime) as clock,
        ):
            clock.now.return_value = datetime.fromisoformat("2026-12-13T00:05:00+01:00")
            for captured in ("2026-12-12T23:55:00+01:00", None, "2026-12-13T00:10:00+01:00"):
                with self.subTest(captured=captured):
                    checklist = daily_tasks.Checklist(source="screenshot", observed_at=captured,
                        tasks=[task("footprints", "Wheel", set_number=3, done=False)])
                    suggestions = []
                    daily = await daily_tasks.include(suggestions, checklist, "eng")
                    self.assertEqual(daily["activities"], [])
                    pending, = daily["unresolved"]
                    self.assertEqual(pending["status"], "needs_confirmation")
                    self.assertEqual(pending["choices"][0]["action"], "Play the wheel")
                    self.assertEqual(daily["checklist_observation"], checklist.observation())
                    recommendation, = suggestions
                    self.assertEqual(recommendation["action"], "Check which screenshot tasks are still open.")
                    self.assertIn(captured or "Screenshot date unknown", recommendation["reason"])

    async def test_unread_neighbor_counter_gets_a_concrete_check_from_the_play_plan(self):
        snapshot = daily_tasks.Checklist(source="screenshot", tasks=[
            task("footprints", "Gifts for Neighbors", set_number=2),
        ])
        for guide in ({"status": "ok", "data": TABLE}, {"status": "source_unavailable"}):
            with (self.subTest(guide=guide["status"]), TemporaryDirectory() as state,
                  patch.object(server, "private_dir", return_value=Path(state)),
                  patch("petit_mcp.catalogue.fetch", return_value=guide.copy())):
                report = await server.what_should_i_do_next(minutes=15, checklist=snapshot)
            first = report["recommendations"][0]
            self.assertEqual(first["action"], "Check whether “Gifts for Neighbors” is complete.")
            self.assertEqual(first["source"], "screenshot checklist")
            self.assertIn("Footprints · Set 2", first["reason"])
            self.assertNotIn("done", snapshot.player_report()["tasks"][0])

    async def test_confirming_one_counter_keeps_other_screenshot_rows_dated(self):
        checklist = daily_tasks.Checklist(source="screenshot", observed_at="2026-12-12T23:55:00+01:00", tasks=[
            task("footprints", "Wheel", set_number=3, done=False, confirmed_at="2026-12-13T00:02:00+01:00"),
            task("bazaar-first-tasks", "A Bazaar ride", done=False),
        ])
        with (
            patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": TABLE}),
            patch.object(daily_tasks, "datetime", wraps=datetime) as clock,
        ):
            clock.now.return_value = datetime.fromisoformat("2026-12-13T00:05:00+01:00")
            suggestions = []
            daily = await daily_tasks.include(suggestions, checklist, "eng")
            self.assertEqual(daily["checklist_observation"], checklist.observation())
            self.assertEqual(daily["recheck_indices"], [1])
            first, later = suggestions
            self.assertEqual(first["action"], "Play the wheel")
            self.assertEqual([counter["title"] for counter in first["daily_tasks"]], ["Wheel"])
            self.assertIn("rechecked in game", first["reason"])
            self.assertEqual(later["action"], "Check which screenshot tasks are still open.")

    async def test_uncertain_tasks_require_a_visible_variant_and_unknowns_stay_unknown(self):
        selections = [task("footprints-starter", "Sell Creatures"), task("mingle", "private handwritten title")]
        suggestions = []
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": TABLE}):
            daily = await daily_tasks.include(suggestions, daily_tasks.Checklist(tasks=selections), "eng")
            self.assertEqual(suggestions[0]["task_to_check"]["status"], "choose_objective")
            self.assertEqual([r["status"] for r in daily["unresolved"]], ["choose_objective", "no_match"])
            self.assertEqual([r["report_indices"] for r in daily["unresolved"]], [[0], [1]])
            self.assertEqual([c["listed_sets"] for c in daily["unresolved"][0]["choices"]], [[1], [2]])
            selections[0]["set_number"] = 2
            await daily_tasks.include(suggestions, daily_tasks.Checklist(tasks=selections), "eng")
            self.assertEqual(suggestions[0]["action"], "Sell insects")
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "7"}):
            daily = await daily_tasks.include([], daily_tasks.Checklist(tasks=selections), "eng")
            self.assertEqual(daily["retry_after"], "7")
            self.assertEqual(daily["player_report"]["tasks"][0]["set_number"], 2)
