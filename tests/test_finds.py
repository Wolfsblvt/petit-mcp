"""What did I find? Naming something from its looks, through both servers with synthetic tables."""

from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import finds, server
from petit_mcp.community import CommunityJournal, READ
import test_community
from test_personal_answers import call
from test_spare_and_catch_up import ROLE, STAMP

TOOL = "identify_what_i_found"


def thing(key, name, looks, **more):
    return {"id": key, "kind": key.split(".")[0], "name": {"eng": name, **more.pop("names", {})}, "description": {"eng": looks},
            "icon": f"https://example.test/{key}.webp", "extra": [
                {"label": {"eng": label}, "value": {"eng": value}} for label, value in more.pop("facts", {}).items()], **more}


CREATURES = [
    thing("critter.1", "Bubble Anemone", "A dark red sea anemone with rounded tentacles.", category="critter", habitat="IntertidalZone",
          sellPrice={"value": 40}, rarity={"value": 3}, cooksInto=[{"id": "recipe.1"}],
          facts={"Exhibit": "Tide Hall", "Distribution": "Hexia"}, names={"deu": "Blasenanemone"}),
    thing("critter.2", "Striped Crab", "A small red crab with white stripes.", category="critter", habitat="IntertidalZone"),
    thing("critter.3", "Red Perch", "A red river fish.", category="fish", habitat="InlandRiver")]
GATHERED = [
    thing("forage.1", "Red Mushroom", "A red cap on a pale stem.", facts={"Obtained from": "Forest floor"}),
    *(thing(f"forage.1{grade}", f"{rank} Tomato", "A red fruit.", facts={"Crop": "Tomato", "Rank": rank})
      for grade, rank in enumerate(("Normal", "Large", "Crown")))]
PUBLIC = {"/critter": CREATURES, "/forage": GATHERED, "/crop": []}


class PublicTables(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.requests, self.missing = [], set()

        async def public(path, **params):
            self.requests.append((path, params))
            if path in self.missing:
                return {"status": "unavailable", "source": "fixture"}
            return {"status": "ok", "source": "fixture", "data": PUBLIC[path]}

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=public))


class WhatDidIFind(PublicTables):
    def setUp(self):
        super().setUp()
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": self.enterContext(TemporaryDirectory())}))

    async def test_looks_name_the_likeliest_thing_and_never_leave_this_host(self):
        answer = await call(TOOL, {"looks": ["dark red", "mushroom", "anemones"], "habitat": "shore", "language": "deu"})

        first = answer["possible"][0]
        self.assertEqual((first["name"], first["matched"]), ("Blasenanemone", ["dark", "red", "anemones"]))
        self.assertEqual((first["sells_for"], first["dishes"], first["exhibit"], first["habitat"]), (40, 1, "Tide Hall", "Intertidal zone"))
        self.assertEqual((first["rarity"], first["distribution"]), ("rare", "Hexia"))
        self.assertIn("none listed", [row.get("rarity") for row in answer["possible"]])
        # A place for a creature rules out other creatures, while gathered things stay possible.
        self.assertNotIn("Red Perch", [row["name"] for row in answer["possible"]])
        self.assertIn("Red Mushroom", [row["name"] for row in answer["possible"]])
        self.assertEqual(self.requests, [(path, {"langs": "deu,eng"}) for path in finds.TABLES])

    async def test_word_endings_agree_and_a_kind_narrows(self):
        crab = await call(TOOL, {"looks": ["striped"], "kind": "crab"})
        self.assertEqual([row["name"] for row in crab["possible"]], ["Striped Crab"])

        plants = await call(TOOL, {"looks": ["red"], "kind": "flower"})
        # One crop's grades look alike, so only its ordinary grade is a possibility.
        self.assertCountEqual([row["name"] for row in plants["possible"]], ["Red Mushroom", "Normal Tomato"])

    async def test_saved_marks_say_what_is_new(self):
        await call("record_museum_donations", {"entries": [
            {**ROLE, "creature_id": "critter.2", "name": "Striped Crab", "mark": "donated", "observed_at": STAMP, "source": "player_report"}]})

        rows = (await call(TOOL, {"looks": ["red"], "kind": "shore", "planet": ROLE}))["possible"]

        self.assertEqual({row["name"]: row["you"] for row in rows}, {"Bubble Anemone": "unknown", "Striped Crab": "donated"})

    async def test_no_match_and_a_missing_table_are_said(self):
        self.missing = {"/critter"}
        answer = await call(TOOL, {"looks": ["turquoise"]})
        self.assertEqual((answer["status"], answer["possible"]), ("no_match", []))
        self.assertIn("critter", answer["incomplete"])

        self.missing = set(finds.TABLES)
        self.assertEqual((await call(TOOL, {"looks": ["red"]}))["status"], "unavailable")


class HostedFinds(PublicTables):
    async def test_each_player_sees_only_their_own_mark(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)

        async def donations(journal, player, uid, server):
            return {"entries": [{"creature_id": "critter.2", "mark": "donated", "observed_at": STAMP}] if player == "one" else []}

        with (patch.object(CommunityJournal, "collection_entries", return_value={"entries": []}),
              patch.object(CommunityJournal, "list_museum_donations", donations)):
            async with hosted.running():
                async def ask(player):
                    result = await hosted.call(hosted.token(player, READ), TOOL, {"looks": ["striped"], "planet": ROLE})
                    self.assertFalse(result["isError"], result)
                    return result["structuredContent"]["possible"][0]

                one, two = await ask("one"), await ask("two")

        self.assertEqual((one["name"], one["you"], two["you"]), ("Striped Crab", "donated", "unknown"))


if __name__ == "__main__":
    unittest.main()
