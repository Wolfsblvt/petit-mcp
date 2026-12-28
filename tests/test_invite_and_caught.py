"""Player-facing invitation and discovery questions, with synthetic public tables."""

from datetime import UTC, datetime
import os
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import server
from petit_mcp.community import CommunityJournal, READ, WRITE
import test_community
from test_personal_answers import call

ROLE = {"uid": "42", "server": "garden"}
INVITE = "plan_neighbor_invitation"
CATCH = "record_catch"
UNDO = "take_back_catch"
STAMP = "2025-03-01T10:00:00+00:00"


def neighbor(number, name, galaxy, skill):
    return {"id": f"neighbor.{number}", "role": "neighbor", "name": name, "galaxy": {"value": galaxy},
            "unlock": {"value": {"eng": f"Meet {name} on the island."}},
            "extra": [{"label": {"eng": "Voyage skills"}, "value": {"eng": skill}}]}


def section(key, *rows):
    return {"id": key, "rows": list(rows)}


class InvitationsAndCatches(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.requests = []
        person = [{"ref": "neighbor.1", "name": "Vale"}]
        vale = neighbor(1, "Vale", "hexia", "Fishing")
        vale["name"] = {"eng": "Vale", "deu": "Tal"}
        vale["houseRequest"] = {"value": {"category": {"prepare": "Small table"},
                                          "buy": {"entity": {"id": "furniture.1"}}}}
        self.tables = {
            "/neighbor": [vale, neighbor(2, "Fern", "taffeh", "Mining"),
                          neighbor(3, "Heyu", "hexia", "Harvesting"),
                          {"role": "npc", "id": "neighbor.4", "name": "Shopkeeper"}],
            "/datasets/friendship": {"sections": [
                section("perks", {"neighbor": person, "level": 4, "perk": "Concert", "effect": "Sing together"}),
                section("co-build", {"neighbor": person, "step": 1, "house": 1, "action": "Furnish",
                                     "cost": [{"qty": 2, "name": "Wood"}]})]},
            "/datasets/bond-levels": {"sections": [
                section("bond-memos", {"level": 3, "neighbor": person, "memo": "First song"})]},
            "/datasets/shops": {"sections": [section("glenn-home", {"item": [{"ref": "furniture.1", "name": "Tea table"}],
                                                                     "price": 120, "currency": "Dough"})]},
            "/search-index": [
                {"id": "critter.1", "kind": "critter", "name": "Mondfisch", "alt": "Moonfish"},
                {"id": "critter.2", "kind": "critter", "name": "Sternfisch"},
                {"id": "critter.3", "kind": "critter", "name": "Falter"},
                {"id": "critter.4", "kind": "critter", "name": "Falter"},
                {"id": "item.5", "kind": "item", "name": "Mondfisch"}],
        }

        async def fetch(path, **params):
            self.requests.append((path, params))
            return {"status": "ok", "source": "fixture", "data": self.tables[path]}

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=fetch))

    async def test_saved_map_and_a_favorite_away_from_home(self):
        server.journal().tell_planet(**ROLE, name=None, galaxy="Hexia")
        answer = await call(INVITE, {})
        self.assertEqual(answer["suggestion"]["names"], ["Vale"])
        self.assertIn("saved from you", answer["galaxy_basis"])
        self.assertIn("Fern", answer["other_galaxy"])
        favorite = await call(INVITE, {"favorite": "Fern"})
        self.assertEqual(favorite["suggestion"]["name"], "Fern")
        visit = await call(INVITE, {"galaxy": "Taffeh"})
        self.assertEqual(visit["suggestion"]["names"], ["Fern"])
        self.assertIn("this question", visit["galaxy_basis"])

    async def test_no_planet_perk_and_house_costs(self):
        answer = await call(INVITE, {"perk": "concert", "language": "de"})
        self.assertIn("permanent", answer["warning"])
        self.assertEqual(answer["suggestion"]["names"], ["Tal"])
        self.assertEqual([row["name"] for row in answer["neighbors"]], ["Tal", "Fern", "Heyu"])
        vale, _, seasonal = answer["neighbors"]
        self.assertEqual(vale["residency"], "unknown")
        self.assertEqual(vale["house"]["example_purchase"]["price"], 120)
        self.assertEqual(vale["house"]["co_build"][0]["cost"], ["2 × Wood"])
        self.assertEqual(vale["brings"]["perks"][0]["level"], 4)
        self.assertEqual(vale["bond_memos"]["3"], "First song")
        self.assertEqual(seasonal["seasonal_gate"]["season"], "Season of Snowfall")
        self.assertEqual({path for path, _ in self.requests}, set(self.tables) - {"/search-index"})
        self.assertTrue(all(params == {"langs": "deu,eng"} for _, params in self.requests))

    async def test_favorite_after_first_row_and_first_move_without_bond(self):
        self.tables["/neighbor"][1]["unlock"] = {"value": {"eng": "A PuffPost letter starts a Memo."}}
        first = await call(INVITE, {})
        self.assertEqual(first["suggestion"]["names"], ["Fern"])
        self.assertIsNone(first["neighbors"][1]["bond_levels_missing"])
        favorite = await call(INVITE, {"favorite": "Heyu"})
        self.assertEqual(favorite["suggestion"]["name"], "Heyu")
        self.assertTrue(favorite["neighbors"][2]["favorite"])
        self.assertEqual((await call(INVITE, {"favorite": "Unknown"}))["status"], "ok")

    async def test_card_favor_is_not_bond_and_a_missed_name_is_unknown(self):
        roster = {"status": "observed", "observed_at": STAMP, "entries": [{"npc_name": "Vale", "favor_level": 5}],
                  "returned_count": 2}
        with patch("petit_mcp.server._planning_roster", return_value=roster):
            answer = await call(INVITE, {"planet": ROLE, "progress": [{"neighbor": "Fern", "bond_level": 2}]})
            vale, fern, _ = answer["neighbors"]
            self.assertEqual(vale["card_favor"], 5)
            self.assertIsNone(vale["bond_levels_missing"])
            self.assertEqual(answer["roster"]["unnamed_rows"], 1)
            self.assertEqual(fern["residency"], "not_seen")
            self.assertEqual(fern["bond_levels_missing"], 1)
            self.assertEqual(answer["suggestion"]["names"], ["Fern"])
            favorite = await call(INVITE, {"planet": ROLE, "favorite": "Vale"})
            self.assertEqual(favorite["suggestion"]["name"], "Vale")
            self.assertIn("Starcove", favorite["suggestion"]["reason"])

    async def test_one_batch_keeps_clues_retries_and_undo_respects_later_edits(self):
        server.record_collection_entry(**ROLE, entry_id="critter.1", name="Moonfish", category="creatures",
                                       state="wanted", note="Beside the bridge")
        args = {"names": ["Mondfisch", "Moonfish", "Sternfisch", "Falter", "Mondfich"], "language": "de"}
        saved = await call(CATCH, args)
        self.assertEqual(self.requests, [("/search-index", {"lang": "deu"})])
        self.assertEqual([row["entry_id"] for row in saved["catches"]], ["critter.1", "critter.2"])
        self.assertEqual([row["reason"] for row in saved["unresolved"]], ["ambiguous", "no_exact_match"])
        self.assertEqual(saved["unresolved"][1]["candidates"][0]["id"], "critter.1")
        before = server.list_collection_entries(**ROLE)["entries"]
        self.assertEqual(len(before), 2)
        self.assertNotIn("undo", await call(CATCH, args))
        self.assertEqual(server.list_collection_entries(**ROLE)["entries"], before)
        server.record_collection_entry(**ROLE, entry_id="critter.2", name="Sternfisch", category="creatures",
                                       state="discovered", note="A new clue")
        result = await call(UNDO, {"undo": saved["undo"]})
        self.assertEqual([row["status"] for row in result["results"]], ["wanted", "missing_or_changed"])
        entries = {row["entry_id"]: row for row in server.list_collection_entries(**ROLE)["entries"]}
        self.assertEqual(entries["critter.1"]["note"], "Beside the bridge")
        self.assertEqual(entries["critter.2"]["note"], "A new clue")

    async def test_keep_only_when_requested_and_remove_only_the_new_entry(self):
        args = {"planet": ROLE, "names": ["Little star", "Falter", "Mondfisch"], "language": "de",
                "keep_as_said": ["Little star", "Falter"]}
        saved = await call(CATCH, args)
        self.assertEqual(saved["unresolved"][0]["reason"], "ambiguous")
        local = next(row for row in saved["catches"] if row["name"] == "Little star")
        self.assertTrue(local["entry_id"].startswith("local."))
        self.assertIsNone(local["catalogue_id"])
        self.assertNotIn("undo", await call(CATCH, args))
        await call(UNDO, {"undo": saved["undo"]})
        self.assertEqual(server.list_collection_entries(**ROLE)["entries"], [])

    async def test_local_wanted_entry_and_planet_selection(self):
        server.record_collection_entry(**ROLE, entry_id="local.fish", name="Moonfish", category="creatures",
                                       state="wanted", note="A clue")
        server.journal().tell_planet("43", "garden", None)
        self.assertEqual((await call(CATCH, {"names": ["Mondfisch"]}))["status"], "choose_planet")
        self.assertEqual(self.requests, [])
        result = await call(CATCH, {"planet": ROLE, "names": ["Mondfisch"], "language": "de"})
        self.assertEqual(result["catches"][0]["entry_id"], "local.fish")
        self.assertEqual(result["catches"][0]["catalogue_id"], "critter.1")
        self.assertEqual(server.list_collection_entries(**ROLE)["entries"][0]["note"], "A clue")

    async def test_missing_table_cannot_authorize_an_unlisted_save(self):
        self.tables["/search-index"] = []
        result = await call(CATCH, {"planet": ROLE, "names": ["Unknown"], "keep_as_said": ["Unknown"]})
        self.assertEqual(result["status"], "source_schema_changed")
        self.assertEqual(server.list_collection_entries(**ROLE)["entries"], [])
        self.tables["/neighbor"] = None
        answer = await call(INVITE, {})
        self.assertEqual(answer["status"], "move_in_list_unavailable")
        self.assertIn("permanent", answer["warning"])

    async def test_hosted_scope_and_roster(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)
        reader = hosted.token("reader", READ)
        writer = hosted.token("writer", f"{READ} {WRITE}")

        async def roster(journal, player, uid, server):
            self.assertEqual((player, uid, server), ("reader", "42", "garden"))
            return {"status": "observed", "observed_at": STAMP, "entries": [{"name": "Vale"}]}

        async def reports(journal, player, uid, server):
            self.assertEqual((player, uid, server), ("reader", "42", "garden"))
            return [{"report": {"type": "bond", "neighbor": "Vale", "bond_level": 2, "source": "screenshot",
                                "observed_at": STAMP}}]

        from petit_mcp.galaxy import Home

        with patch.object(CommunityJournal, "home", return_value=Home()), \
                patch.object(CommunityJournal, "list_neighbor_reports", reports), \
                patch.object(CommunityJournal, "roster", roster), patch.object(CommunityJournal, "record_catch",
                return_value={"status": "ok"}) as save:
            async with hosted.running():
                answer = await hosted.call(reader, INVITE, {"planet": ROLE})
                self.assertEqual(answer["structuredContent"]["neighbors"][0]["residency"], "seen_on_card")
                self.assertEqual(answer["structuredContent"]["neighbors"][0]["reported_bond"], 2)
                args = {"planet": ROLE, "names": ["Moonfish"]}
                self.assertTrue((await hosted.call(reader, CATCH, args))["isError"])
                save.assert_not_called()
                self.assertFalse((await hosted.call(writer, CATCH, args)).get("isError"))
                self.assertEqual(save.call_args.args[0], "writer")
                self.assertEqual(save.call_args.args[2]["matched"]["Moonfish"]["id"], "critter.1")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_save_and_undo_are_scoped_to_the_current_player(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)
        writer, other = (hosted.token(str(uuid4()), f"{READ} {WRITE}") for _ in range(2))
        async with hosted.running():
            args = {"planet": ROLE, "names": ["Mondfisch"], "language": "de"}
            saved = (await hosted.call(writer, CATCH, args))["structuredContent"]
            undo = {"undo": saved["undo"]}
            denied = (await hosted.call(other, UNDO, undo))["structuredContent"]
            self.assertEqual(denied["results"][0]["status"], "missing_or_changed")
            self.assertNotIn("undo", (await hosted.call(writer, CATCH, args))["structuredContent"])
            restored = (await hosted.call(writer, UNDO, undo))["structuredContent"]
            self.assertEqual(restored["results"][0]["status"], "removed")
