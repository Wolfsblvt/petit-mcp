"""Verify reward thresholds against dated, uneven player readings."""

import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import AsyncMock, patch

from petit_mcp import omnidex_rewards, transfer
from petit_mcp.journal import Journal
from petit_mcp.planning import PlayPreferences
from petit_mcp.collection import CollectionPage
from petit_mcp.server import (get_collection_progress, list_omnidex_counts, plan_omnidex_rewards,
                              record_omnidex_count, what_should_i_do_next)


class OmnidexRewards(unittest.IsolatedAsyncioTestCase):
    async def test_player_count_survives_transfer_and_yields_to_an_official_track(self):
        role = {"uid": "42", "server": "test"}
        sections = [{"id": "collection-milestones", "rows": [{"category": {"eng": "Fish"}, "count": 65}]},
                    {"id": "archivist-ranks", "rows": [{"score": 30}]}]
        reference = {"status": "ok", "data": {"sections": sections}}
        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: reference.copy()):
            report = dict(role, track="fish", collected=62, total=120, observed_at="2025-01-03T10:00:00+02:00")
            self.assertEqual(record_omnidex_count(omnidex_rewards.CountReport(**report))["status"], "recorded")
            older = dict(report, collected=10, observed_at="2025-01-01T10:00:00Z")
            self.assertEqual(record_omnidex_count(omnidex_rewards.CountReport(**older))["status"], "newer_report_kept")
            self.assertFalse(list_omnidex_counts("43", "test")["reports"])
            with self.assertRaises(ValueError):
                omnidex_rewards.CountReport(**dict(report, collected=121))
            with self.assertRaises(ValueError):
                omnidex_rewards.CountReport(**dict(report, observed_at="2025-01-01T12:00:00"))
            self.assertEqual((await plan_omnidex_rewards())["collection_tracks"][0]["current"], 62)
            self.assertEqual(get_collection_progress()["player_reports"][0]["collected"], 62)
            plan = await what_should_i_do_next(prioritize_reward=True)
            milestone = plan["recommendations"][0]["milestones"][0]
            self.assertEqual((milestone["count"], milestone["remaining"], milestone["count_source"]), (62, 3, "player report"))
            packet, _ = transfer.player_packet(Path(state), readings_only=False)
            self.assertEqual(packet["format"], "petit-player-v32")
            backup = Path(state) / "player.json"
            backup.write_text(json.dumps(packet))
            transfer.restore_player(backup, Path(state) / "restored")
            restored = Journal(Path(state) / "restored" / "companion.sqlite3")
            self.assertEqual(restored.omnidex_counts(**role), list_omnidex_counts(**role)["reports"])
            book = Journal(Path(state) / "companion.sqlite3")
            book.remember({"role": role, "source": "card", "observed_at": "2025-01-02T10:00:00Z",
                           "facts": {"omnidex": {"categories": [{"type": "fish", "collected": 63, "total": 120}]}}})
            rewards = await plan_omnidex_rewards(**role, subgroup_counts={"fish": 64})
            self.assertEqual(rewards["collection_tracks"][0]["current"], 63)
            self.assertEqual(rewards["player_reports"][0]["collected"], 62)
            self.assertEqual(rewards["player_reports"][0]["observed_at"], "2025-01-03T08:00:00.000000+00:00")
            self.assertEqual(get_collection_progress(**role)["player_reports"], rewards["player_reports"])

    async def test_conflicting_dish_counts_cannot_drive_the_first_move_or_reward(self):
        role = {"uid": "42", "server": "test"}
        sections = [{"id": "collection-milestones", "rows": [
            {"category": {"eng": key}, "count": 10} for key in ("Dishes", "Clothing")]},
            {"id": "archivist-ranks", "rows": [{"score": 30}]}]
        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "source": "Table", "data": {"sections": sections}}):
            book = Journal(Path(state) / "companion.sqlite3")
            book.remember({"role": role, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                           "facts": {"omnidex": {"categories": [
                               {"type_id": 3, "collected": 3, "total": 10},
                               {"type": "dishes", "collected": 9, "total": 10},
                               {"type_id": 5, "collected": 6, "total": 10}]}}})
            progress = get_collection_progress(**role)
            self.assertEqual([r["collected"] for r in progress["unranked"]], [3, 9])
            self.assertEqual({r["reason"] for r in progress["unranked"]}, {"duplicate_category"})
            plan = await what_should_i_do_next(**role)
            self.assertEqual(plan["recommendations"][0]["category"], "clothing")
            rewards = await plan_omnidex_rewards(**role)
            self.assertEqual(rewards["nearest_known_collection_rewards"], ["clothing"])
            self.assertIsNone(next(r["current"] for r in rewards["collection_tracks"] if r["track"] == "dishes"))

    async def test_reported_counts_are_a_session_choice_with_or_without_a_card(self):
        sections = [{"id": "collection-milestones", "rows": [
            {"category": {"eng": key}, "count": 10} for key in ("Flowers", "Clothing")]},
            {"id": "archivist-ranks", "rows": [{"score": 30}]}]
        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "source": "Table", "data": {"sections": sections}}):
            book = Journal(Path(state) / "companion.sqlite3")
            book.update_preferences(PlayPreferences(prioritize_reward=False))
            counts = {"flowers": 9}
            report = await plan_omnidex_rewards(subgroup_counts=counts)
            self.assertIsNone(report["role"])
            self.assertIsNone(report["latest_card_at"])
            self.assertEqual(report["nearest_known_collection_rewards"], ["flowers"])
            with self.assertRaises(ValueError):
                await what_should_i_do_next(subgroup_counts=counts, prioritize_reward=False)
            book.remember({"role": {"uid": "1", "server": "test"}, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                           "facts": {"omnidex": {"categories": [{"type_id": 5, "collected": 9, "total": 25}]}}})
            result = await what_should_i_do_next(subgroup_counts=counts)
            self.assertEqual(result["session_settings"]["prioritize_reward_source"], "session")
            self.assertEqual([m["track"] for m in result["recommendations"][0]["milestones"]], ["clothing", "flowers"])
            self.assertNotIn("reward_status", await what_should_i_do_next())

    async def test_saved_reward_plan_offers_a_wanted_dish_and_honors_one_session_overrides(self):
        role = {"uid": "42", "server": "test"}
        sections = [{"id": "collection-milestones", "rows": [{"category": {"eng": "Dishes"}, "count": 10}]},
                    {"id": "archivist-ranks", "rows": [{"rank": 1, "score": 0}]}]
        dishes = [{"id": "dishes", "rows": [{"chef": 1, "cookware": {"eng": "Pot"},
                  "dish": [{"ref": f"recipe.{i}", "name": {"eng": name}} for i, name in enumerate(("Broth", "Pie", "Tea"))]}]}]
        data = {"/datasets/omnidex": {"sections": sections}, "/datasets/cooking": {"sections": dishes}, "/entities": []}
        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", new_callable=AsyncMock) as fetch:
            fetch.side_effect = lambda path, **params: {"status": "ok", "source": "public fixture", "data": data[path]}
            journal = Journal(Path(state) / "companion.sqlite3")
            journal.remember({"role": {**role, "nickname": "private fixture"}, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                              "facts": {"omnidex": {"categories": [{"type_id": 3, "collected": 0, "total": 25}]}}})
            journal.record_collection_page(CollectionPage(**role, observed_at="2026-03-01T10:00:00Z", category="dishes",
                                                         state="wanted", entries={"recipe.2": "Tea"}))
            journal.update_preferences(PlayPreferences(prioritize_reward=True))
            result = await what_should_i_do_next()
            self.assertEqual(result["session_settings"]["prioritize_reward_source"], "saved")
            choice = result["recommendations"][0]["dish_to_check"]
            self.assertIn("whether Tea is undiscovered", result["recommendations"][0]["action"])
            self.assertIn("your Pot", result["recommendations"][0]["action"])
            self.assertIn("10 new discoveries", result["recommendations"][0]["reason"])
            self.assertEqual((choice["name"], choice["chef_level"], choice["cookware"], choice["journal_state"]), ("Tea", 1, "Pot", "wanted"))
            fetch.reset_mock()
            for args in ({"prioritize_reward": False}, {"use_saved_preferences": False}):
                ordinary = await what_should_i_do_next(**args)
                self.assertNotIn("reward_status", ordinary)
                self.assertFalse(ordinary["session_settings"]["prioritize_reward"])
            fetch.assert_not_awaited()
            fetch.side_effect = lambda path, **params: ({"status": "ok", "data": data[path], "source": "table"}
                if path == "/datasets/omnidex" else {"status": "rate_limited", "source": "table"})
            unavailable = (await what_should_i_do_next())["recommendations"][0]
            self.assertEqual(unavailable["milestones"][0]["remaining"], 10)
            self.assertEqual(unavailable["dish_to_check"]["status"], "rate_limited")
            self.assertIn("Open Dishes in your Omnidex", unavailable["action"])

    async def test_reward_dish_uses_only_free_ingredients_in_this_visit(self):
        from petit_mcp import server
        from datetime import UTC, datetime, timedelta

        role = {"uid": "42", "server": "test"}
        stamp = "2026-03-01T10:00:00Z"
        data = {
            "/search-index": [{"id": "recipe.0", "name": "Unrelated dish"}],
            "/datasets/omnidex": {"sections": [
                {"id": "collection-milestones", "rows": [{"category": {"eng": "Dishes"}, "count": 10}]},
                {"id": "archivist-ranks", "rows": [{"score": 30}]}]},
            "/datasets/cooking": {"sections": [{"id": "dishes", "rows": [
                {"chef": 1, "cookware": {"eng": "Pot"}, "dish": [{"ref": "recipe.1", "name": {"eng": "Broth"}}]},
                {"chef": 1, "cookware": {"eng": "Blender"}, "dish": [{"ref": "recipe.2", "name": {"eng": "Juice"}}]}]}]},
            "/entities": [{"id": "recipe.1", "slug": "broth"}, {"id": "recipe.2", "slug": "juice"}],
        }
        for key, slug, item in [("recipe.1", "broth", "crop.1"), ("recipe.2", "juice", "crop.2")]:
            data[f"/recipe/{slug}"] = {"id": key, "kind": "recipe", "dish": {"slots": [
                {"qty": 1, "label": "Produce", "options": [{"fits": [{"id": item, "name": slug.title() + " crop"}]}]}]}}

        async def first(**inputs):
            _, result = await server.mcp.call_tool("what_should_i_do_next", {
                **role, "minutes": 10, "prioritize_reward": True, **inputs})
            return result["recommendations"][0]["dish_to_check"]

        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "source": "fixture", "data": data[path]}):
            book = Journal(Path(state) / "companion.sqlite3")
            book.remember({"role": role, "source": "card", "observed_at": stamp,
                           "facts": {"omnidex": {"categories": [{"type_id": 3, "collected": 9, "total": 25}]}}})
            book.save_goal("garden", "Garden", 1, 5, False)
            await server.mcp.call_tool("record_bag_counts", {**role, "counts": {"crop.1": 1, "crop.2": 1}, "observed_at": stamp})
            self.assertEqual((await first())["name"], "Broth")
            spare = await first(keep_in_bag={"crop.1": 1})
            self.assertEqual((spare["name"], spare["stock_status"]), ("Juice", "covered_by_recorded_counts"))
            self.assertEqual((await first(crafts_before_sale={"broth": 1}))["name"], "Juice")
            self.assertEqual((await first(crafts_before_sale={"broth": 2}))["status"], "check_reservations")
            await server.mcp.call_tool("record_cooking_report", {"report": {
                **role, "observed_at": stamp, "report_id": "equipment", "locked_cookware": ["Blender"]}})
            blocked = await first(keep_in_bag={"crop.1": 1})
            self.assertEqual(blocked["stock_status"], "need_more_ingredients")
            self.assertEqual(blocked["slots"][0]["use"], {})
            self.assertIn("reserved", blocked["check"])
            self.assertIn("Blender", blocked["check"])
            _, follow_up = await server.mcp.call_tool("plan_recipe_from_journal", {
                **role, "slug": blocked["slug"], "set_aside": blocked["set_aside"]})
            self.assertEqual(follow_up["stock_comparison"]["slots"][0]["use"], {})
            self.assertEqual(follow_up["stock_comparison"]["set_aside"], {"crop.1": 1})
            later = datetime.now(UTC) + timedelta(seconds=90)
            await server.mcp.call_tool("record_bag_counts", {**role, "counts": {"crop.1": 5}, "observed_at": later.isoformat()})
            future = await first()
            self.assertEqual([row["item_id"] for row in future["future_counts"]], ["crop.1"])
            self.assertNotEqual(future["stock_status"], "covered_by_recorded_counts")
            self.assertEqual({row["item_id"]: row["quantity"] for row in book.ingredient_counts(**role)},
                             {"crop.1": 5, "crop.2": 1})

    async def test_thresholds_use_their_own_measure_and_day(self):
        role = {"uid": "1", "server": "test"}
        sections = [{"id": "collection-milestones", "rows": [
            {"category": {"eng": track}, "count": n, "reward": [{"name": {"eng": "Token", "deu": "Marke"}, "qty": 2}]}
            for track, n in [("Dishes", 20), ("Dishes", 10), ("Fish", 15), ("Clothing", 5), ("Crops", 10)]
        ]}, {"id": "archivist-ranks", "rows": [{"rank": 2, "score": 200}, {"rank": 1, "score": 0}]}]
        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", new_callable=AsyncMock) as fetch:
            fetch.side_effect = lambda *a, **k: {"status": "ok", "source": "public fixture", "data": {"sections": sections}}
            newcomer = await plan_omnidex_rewards()
            self.assertEqual((newcomer["status"], newcomer["planet"]), ("ok", "not_connected"))
            dishes = next(row for row in newcomer["collection_tracks"] if row["track"] == "dishes")
            self.assertIsNone(dishes["current"])
            self.assertEqual([row["count"] for row in dishes["published_milestones"]], [10, 20])
            self.assertEqual(dishes["published_milestones"][0]["rewards"][0], {"name": "Token", "quantity": 2, "item_id": None})
            self.assertFalse(newcomer["nearest_known_collection_rewards"])
            fetch.reset_mock()
            book = Journal(Path(state) / "companion.sqlite3")
            book.remember({"role": role, "source": "fixture", "observed_at": "2026-03-01T10:00:00Z",
                           "facts": {"omnidex": {"score": 30, "categories": [
                               {"type_id": 1, "collected": 100, "total": 120},
                               {"type_id": 3, "collected": 10, "total": 20},
                               {"type_id": 5, "collected": 4}]}}})
            book.remember({"role": role, "source": "fixture", "observed_at": "2026-03-02T10:00:00Z",
                           "facts": {"omnidex": {"score": 175, "recent_score": 2200}}})
            answer = await plan_omnidex_rewards(**role, subgroup_counts={"crops": 0}, language="deu")
            fetch.assert_awaited_once_with("/datasets/omnidex", langs="deu")
            tracks = {row["track"]: row for row in answer["collection_tracks"]}
            self.assertEqual(answer["collection_tracks"][0]["track"], "clothing")
            self.assertEqual(answer["nearest_known_collection_rewards"], ["clothing"])
            self.assertEqual(tracks["dishes"]["recipe_lookup"], "plan_dish_discoveries")
            self.assertEqual(tracks["dishes"]["last_threshold_reached"]["threshold"], 10)
            self.assertEqual(tracks["dishes"]["next_threshold"]["remaining"], 10)
            self.assertEqual(tracks["dishes"]["next_threshold"]["rewards"][0]["name"], "Marke")
            self.assertIsNone(tracks["fish"]["current"])
            self.assertEqual(tracks["crops"]["current"], 0)
            self.assertIsNone(tracks["crops"]["count_observed_at"])
            self.assertIn("player", tracks["crops"]["count_source"])
            self.assertEqual(answer["archivist_score"]["next_threshold"]["remaining"], 25)
            self.assertLess(answer["category_card_at"], answer["archivist_score"]["score_observed_at"])
            self.assertEqual(tracks["dishes"]["count_observed_at"], answer["category_card_at"])
            result = await plan_omnidex_rewards(**role, subgroup_counts={"fish": 15})
            fish = next(row for row in result["collection_tracks"] if row["track"] == "fish")
            self.assertEqual(fish["last_threshold_reached"]["threshold"], 15)
            self.assertIsNone(fish["next_threshold"])

    async def test_reward_first_move_preserves_ties_goals_and_catalogue_failures(self):
        role = {"uid": "1", "server": "test"}
        sections = [{"id": "collection-milestones", "rows": [
            {"category": {"eng": track}, "count": 10, "reward": [{"name": {"eng": "Token"}, "qty": 2}]}
            for track in ("Dishes", "Clothing")]}, {"id": "archivist-ranks", "rows": [{"score": 50}]}]
        with TemporaryDirectory() as state, patch("petit_mcp.server.private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", new_callable=AsyncMock) as fetch:
            book = Journal(Path(state) / "companion.sqlite3")
            book.save_goal("garden", "Garden", 1, 5, False)
            book.remember({"role": role, "source": "card", "observed_at": "2026-03-01T10:00:00Z",
                           "facts": {"omnidex": {"categories": [
                               {"type_id": kind, "collected": 9, "total": 25} for kind in (3, 5)]}}})
            ordinary = await what_should_i_do_next(minutes=10)
            fetch.assert_not_awaited()
            fetch.return_value = {"status": "ok", "source": "public table", "data": {"sections": sections}}
            result = await what_should_i_do_next(minutes=10, prioritize_reward=True)
            self.assertEqual(result["session_plan"], ordinary["session_plan"])
            options = result["recommendations"][0]["milestones"]
            self.assertEqual([(o["track"], o["remaining"]) for o in options], [("clothing", 1), ("dishes", 1)])
            self.assertEqual(options[1]["rewards"][0]["quantity"], 2)
            self.assertEqual(options[1]["recipe_lookup"], "plan_dish_discoveries")
            fetch.return_value = {"status": "rate_limited"}
            unavailable = await what_should_i_do_next(minutes=10, prioritize_reward=True)
            self.assertEqual(unavailable["reward_status"], "rate_limited")
            self.assertIn("limiting requests", unavailable["reward_message"])
            self.assertEqual(unavailable["recommendations"], ordinary["recommendations"])
