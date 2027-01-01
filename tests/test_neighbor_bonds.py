"""Exercise one read-only call across a whole synthetic roster and the named lookup."""

from datetime import UTC, datetime
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import call, patch
from uuid import uuid4

from petit_mcp import catalogue, server, transfer
from petit_mcp.journal import Journal

ROLE = {"uid": "42", "server": "one"}
ROSTER = {"status": "observed", "observed_at": "2026-01-03T10:00:00Z", "returned_count": 8,
          "entries": [{"npc_name": name, "favor_level": level} for name, level in
                      [("Vale", 8), ("Farn", 0), ("Cove", 4), ("Brook", 2),
                       ("Glenn", 7), ("Trixie", 6), ("Unknown", 3)]]}


def references(path, **params):
    names = ["Vale", "Fern", "Cove", "Brook", "Glenn", "Trixie"]
    people = [{"name": {"eng": name}, "id": f"neighbor.{i}"} for i, name in enumerate(names)]
    people[1]["name"].update(deu="Farn", jpn="シダ")
    people[4]["role"] = "npc"
    memos = [{"neighbor": [{"ref": f"neighbor.{i}"}], "level": level,
              "memo": {"eng": f"Story {i} at {level}", "deu": f"Geschichte {i} bei {level}"}}
             for i in range(4) for level in range(2, 9)]
    gifts = [{"neighbor": [{"ref": f"neighbor.{i}"}],
              "outfit": [{"ref": f"clothing.{i}", "name": {"eng": f"Coat {i}"}}],
              "recipe": [{"ref": f"recipe.{i}", "name": {"eng": f"Secret Recipe: Pie {i}", "deu": f"Kuchen {i}"}}]}
             for i in range(3)]
    data = {"/neighbor": people, "/datasets/bond-levels": {"sections": [
        {"id": "bond-memos", "rows": memos}, {"id": "bff-gifts", "rows": gifts}]},
        "/datasets/friendship": {"sections": [
            {"id": "favor-levels", "rows": [{"level": level, "stage": {"eng": f"Stage {level}"},
                                             "unlocks": {"eng": f"Ladder {level}", "deu": f"Stufe {level}"}} for level in range(1, 9)]},
            {"id": "perks", "rows": [{"neighbor": [{"ref": "neighbor.2"}], "level": level, "perk": {"eng": f"Perk {level}"},
                                      "effect": {"eng": "Sample help"}} for level in (6, 3)]}]}}
    return {"status": "ok", "source": "fixture", "data": data[path]}


class Bonds(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.enterContext(patch("petit_mcp.server._planning_roster", return_value=ROSTER))
        self.fetch = self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=references))

    async def ask(self, **args):
        _, answer = await server.mcp.call_tool("plan_neighbor_bonds", {"planet": ROLE, **args})
        return answer

    async def test_someone_without_bond_rows_still_shows_what_the_next_favor_level_unlocks(self):
        answer = await self.ask(neighbor="Glenn")
        glenn = answer["neighbors"][0]
        self.assertEqual((glenn["next_favor"]["level"], glenn["next_favor"]["unlocks"]), (8, "Ladder 8"))
        self.assertIn("staff may differ", glenn["next_favor"]["check"])
        self.assertIn("next_favor", answer["suggestion"]["reason"])
        self.assertIn("one gift a day", answer["how_it_grows"])

        def without(path, **params):
            return {"status": "unavailable"} if path == "/datasets/friendship" else references(path, **params)
        self.fetch.side_effect = without
        answer = await self.ask(neighbor="Glenn")
        self.assertNotIn("next_favor", answer["neighbors"][0])
        self.assertIn("Check in game", answer["neighbors"][0]["note"])
        self.assertEqual(answer["sources"]["favor_levels"]["status"], "unavailable")

    async def test_complete_comparison_and_one_answer_levels(self):
        tools = {t.name: t for t in await server.mcp.list_tools()}
        tool = tools["plan_neighbor_bonds"]
        self.assertTrue(tool.annotations.readOnlyHint)
        self.assertIn("raise friendship", tool.description)
        self.assertIn("Glenn next", tool.description)
        self.assertIn(tool.name, server.instructions[:2000])
        answer = await self.ask(language="deu", progress=[{"neighbor": "シダ", "bond_level": 7},
                                                           {"neighbor": "Vale", "bond_level": 2}])
        self.assertEqual(answer["catalogue"], "Miracle Parade")
        self.assertEqual(answer["unnamed_rows"], 1)
        self.assertEqual(len(answer["neighbors"]), 7)
        self.assertEqual(answer["suggestion"]["name"], "Farn")
        self.assertIn("1 left", answer["suggestion"]["reason"])
        vale, fern, cove, brook, glenn, trixie, unknown = answer["neighbors"]
        self.assertEqual((fern["favor_level"], fern["bond_level"]), (0, 7))
        self.assertEqual(fern["next_requirement"]["requirement"], "Geschichte 1 bei 8")
        self.assertEqual(fern["rewards"]["recipe"]["levels_remaining"], 1)
        self.assertEqual(vale["next_requirement"]["bond_level"], 3)
        self.assertNotIn("Geschichte 0 bei 4", str(answer))
        self.assertIsNone(cove["rewards"]["outfit"]["levels_remaining"])
        self.assertEqual(brook["rewards"]["outfit"]["status"], "not_listed")
        self.assertFalse(glenn["listed"] or trixie["listed"])
        self.assertEqual(unknown["name"], "Unknown")
        langs = ",".join(catalogue.LANGUAGES)
        self.assertEqual(self.fetch.await_args_list, [call(path, langs=langs) for path in
                                                        ("/neighbor", "/datasets/bond-levels", "/datasets/friendship")])
        self.assertEqual(fern["next_favor"], {"level": 1, "stage": "Stage 1", "unlocks": "Stufe 1"})
        self.assertEqual(cove["next_favor"]["own_perks"], [{"level": 6, "name": "Perk 6", "effect": "Sample help"}])
        self.assertIn("no level after", vale["next_favor"]["note"])
        repeat = await self.ask()
        self.assertEqual(repeat["suggestion"]["check_first"], "Vale")
        self.assertNotIn("name", repeat["suggestion"])
        self.assertIsNone(repeat["neighbors"][0]["bond_level"])
        self.assertNotIn("Story", str(repeat))

    async def test_bond_eight_offers_flower_guidance_without_inventing_progress(self):
        answer = await self.ask(neighbor="Farn", language="deu", progress=[{"neighbor": "Fern", "bond_level": 8}])
        flower = answer["neighbors"][0]["bond_8_follow_up"]
        self.assertEqual(flower["name"], "Freundschaftsblume")
        self.assertIn("aktuelle Stufe im Spiel", flower["guidance"])
        self.assertIn("verfolgt den Blütenfortschritt nicht", flower["guidance"])
        self.assertIn("keine Erinnerungen", flower["guidance"])
        self.assertIn("Tagebuch", flower["guidance"])
        self.assertNotIn("streak", flower["guidance"].lower())
        self.assertNotIn("days in a row", flower["guidance"])
        below = await self.ask(neighbor="Farn", progress=[{"neighbor": "Fern", "bond_level": 7}])
        self.assertNotIn("bond_8_follow_up", below["neighbors"][0])

    async def test_named_staff_and_explicit_spoilers(self):
        _, reply = await server.mcp.call_tool("plan_neighbor_bonds", {"neighbor": "Glenn"})
        self.assertEqual(len(reply["neighbors"]), 1)
        self.assertIn("No rows listed", reply["neighbors"][0]["note"])
        self.assertNotIn("Story", str(reply))
        answer = await self.ask(neighbor="Farn", progress=[{"neighbor": "Fern", "bond_level": 1}], later_memos=True)
        row = answer["neighbors"][0]
        self.assertEqual(row["next_requirement"]["kind"], "Starsea encounter")
        self.assertEqual([step["bond_level"] for step in row["later_requirements"]], list(range(3, 9)))
        self.assertNotIn("Story 0", str(answer))

    async def test_recorded_rewards_and_interest_change_the_choice(self):
        server.record_collection_entry(**ROLE, name="Coat 0", entry_id="clothing.0", state="discovered", category="clothing")
        server.record_collection_entry(**ROLE, name="Coat 1", entry_id="clothing.1", state="wanted", category="clothing")
        await server.mcp.call_tool("record_recipe_book", {"entries": [{**ROLE, "recipe_id": "recipe.0", "name": "Pie 0", "mark": "learned"}]})
        progress = [{"neighbor": "Vale", "bond_level": 7}, {"neighbor": "Fern", "bond_level": 3}]
        answer = await self.ask(progress=progress)
        self.assertEqual(answer["suggestion"]["name"], "Fern")
        self.assertEqual([gift["ownership"] for gift in answer["neighbors"][0]["rewards"].values()], ["owned", "owned"])
        self.assertEqual(answer["neighbors"][1]["rewards"]["outfit"]["ownership"], "unknown")
        targeted = await self.ask(reward="Kuchen 2")
        self.assertEqual(targeted["suggestion"]["name"], "Cove")
        self.assertIn("choices", (await self.ask(reward="Pie"))["suggestion"])
        self.assertIn("already recorded", (await self.ask(reward="Pie 0"))["suggestion"]["reason"])
        server.record_neighbor_visit(**ROLE, name="Vale", visited_at=datetime(2026, 1, 1, tzinfo=UTC))
        self.assertEqual((await self.ask(aim="neglected"))["suggestion"]["name"], "Fern")

    async def test_missing_roster_and_unavailable_reference(self):
        self.assertEqual((await self.ask(neighbor="Nobody"))["status"], "choose_neighbor")
        with patch("petit_mcp.server._planning_roster", return_value={}):
            everyone = await self.ask()
            self.assertEqual(everyone["status"], "no_roster")
            self.assertEqual(everyone["neighbors"][0], {"name": "Vale", "id": "neighbor.0",
                                                        "bond_8_gifts": {"outfit": "Coat 0", "recipe": "Secret Recipe: Pie 0"}})
            self.assertEqual((await self.ask(reward="Kuchen 2"))["suggestion"]["name"], "Cove")
            told = await self.ask(progress=[{"neighbor": "Vale", "bond_level": 3}, {"neighbor": "Fern", "bond_level": 6},
                                            {"neighbor": "Misspelled", "bond_level": 1}])
            self.assertEqual([row["name"] for row in told["neighbors"]], ["Vale", "Fern", "Misspelled"])
            self.assertEqual((told["status"], told["suggestion"]["name"]), ("ok", "Fern"))
        self.fetch.side_effect = None
        self.fetch.return_value = {"status": "rate_limited"}
        self.assertEqual((await self.ask(neighbor="Glenn"))["status"], "reference_unavailable")

    async def test_dated_bond_readings_and_name_only_discoveries(self):
        for day, bond in [(2, 6), (1, 3)]:
            await server.mcp.call_tool("record_neighbor_report", {
                **ROLE, "report_id": str(uuid4()), "report": {"type": "snowfall", "neighbor": "Heyu",
                "source": "player_report", "bond_level": bond, "observed_at": f"2026-01-0{day}T08:00:00Z"}})
        roster = {"entries": [{"name": "Heyu", "favor_level": 1}]}
        with patch("petit_mcp.server._planning_roster", return_value=roster):
            with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **params: {
                    "status": "ok", "data": [{"id": "neighbor.0", "name": "Heyu"}]}
                    if path == "/neighbor" else references(path, **params)):
                server.record_collection_entry(**ROLE, name="Pie 0", entry_id="local.pie", state="discovered", category="dishes")
                row = (await self.ask())["neighbors"][0]
                self.assertEqual(row["bond_level"], 6)
                self.assertEqual(row["bond_observed_at"], "2026-01-02T08:00:00+00:00")
                self.assertEqual(row["rewards"]["recipe"]["ownership"], "owned")
                self.assertEqual(row["rewards"]["outfit"]["ownership"], "unknown")
                self.assertEqual(row["next_requirement"]["bond_level"], 7)
                current = await self.ask(progress=[{"neighbor": "Heyu", "bond_level": 8}])
                self.assertNotIn("next_requirement", current["neighbors"][0])
                self.assertEqual(current["neighbors"][0]["rewards"]["outfit"]["levels_remaining"], 0)

    async def test_save_correct_transfer_and_forget_bond_outside_roster_and_catalogue(self):
        state = server.journal().path.parent
        older = {"type": "bond", "neighbor": "Maple", "bond_level": 5, "source": "player_report",
                 "observed_at": "2026-01-02T08:00:00Z"}
        newer = {**older, "bond_level": 4, "source": "screenshot", "observed_at": "2026-01-03T08:00:00Z"}
        first_id, newest_id = str(uuid4()), str(uuid4())
        for report_id, report in [(first_id, older), (newest_id, newer)]:
            await server.mcp.call_tool("record_neighbor_report", {**ROLE, "report_id": report_id, "report": report})

        answer = await self.ask()
        maple = next(row for row in answer["neighbors"] if row["name"] == "Maple")
        self.assertEqual(maple["bond_level"], 4)
        self.assertFalse(maple["listed"])
        self.assertGreaterEqual(maple["bond_age_days"], 0)
        self.assertIn("screenshot", maple["bond_source"])

        corrected = {**newer, "bond_level": 3}
        await server.mcp.call_tool("record_neighbor_report", {
            **ROLE, "report_id": newest_id, "report": corrected, "replacing": newer,
        })
        self.assertEqual((await self.ask(neighbor="Maple"))["neighbors"][0]["bond_level"], 3)
        export = state / "player.json"
        transfer.export_player(state, export)
        self.assertIn('"petit-player-v33"', export.read_text())
        target = Path(self.enterContext(TemporaryDirectory())) / "restored"
        transfer.restore_player(export, target)
        restored = Journal(target / "companion.sqlite3").list_neighbor_reports(**ROLE)
        self.assertEqual({row["report_id"]: row["report"] for row in restored}, {first_id: older, newest_id: corrected})

        await server.mcp.call_tool("forget_neighbor_report", {**ROLE, "report_type": "bond", "report_id": newest_id})
        self.assertEqual((await self.ask(neighbor="Maple"))["neighbors"][0]["bond_level"], 5)
        await server.mcp.call_tool("forget_neighbor_report", {**ROLE, "report_type": "bond", "report_id": first_id})
        self.assertIsNone((await self.ask(neighbor="Maple"))["neighbors"][0]["bond_level"])
        compatible = state / "without-bond.json"
        transfer.export_player(state, compatible)
        self.assertIn('"petit-player-v21"', compatible.read_text())

    async def test_a_level_read_out_now_takes_the_servers_time_and_survives_a_retry(self):
        async def tell(report_id, level):
            content = await server.mcp.call_tool("record_neighbor_report", {**ROLE, "report_id": report_id, "report": {
                "type": "bond", "neighbor": "Maple", "bond_level": level, "source": "player_report"}})
            return json.loads(content[0].text)

        before = datetime.now(UTC).replace(microsecond=0)
        first = str(uuid4())
        saved = await tell(first, 4)
        at = datetime.fromisoformat(saved["report"]["observed_at"])
        self.assertTrue(before <= at <= datetime.now(UTC))
        with patch("petit_mcp.neighbor_reports.datetime", wraps=datetime) as later:
            later.now.return_value = at.replace(year=at.year + 1)
            retry = await tell(first, 4)
        self.assertEqual((retry["status"], retry["report"]), ("recorded", saved["report"]))
        # A new level needs its own ID, or it would overwrite what the player said before.
        self.assertEqual((await tell(first, 5))["status"], "report_changed")
