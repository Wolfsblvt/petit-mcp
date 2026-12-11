from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import hunting, server


class CreatureOuting(unittest.IsolatedAsyncioTestCase):
    def test_hours_cross_midnight_and_boundaries_remain_unknown(self):
        for hour in (23, 1, 0):
            self.assertTrue(hunting.hour_matches([[18, 6]], hour))
        self.assertFalse(hunting.hour_matches([[18, 6]], 14))
        self.assertIsNone(hunting.hour_matches([[18, 6]], 6))
        self.assertIsNone(hunting.hour_matches([[3]], 14))
        self.assertTrue(hunting.hour_matches([[18, 6], [3, 10]], 6))

    async def test_one_outing_joins_only_this_planets_wanted_public_creature_ids(self):
        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}):
            for entry_id, cat in (("critter.1", None), ("critter.2", "creatures"), ("local.secret", "creatures"),
                                  ("local.chair", "furniture")):
                server.record_collection_entry("42", "one", entry_id, "Fixture", "wanted", cat, "private note")
            server.record_collection_entry("42", "two", "critter.3", "Other planet", "wanted")
            server.record_collection_entry("42", "one", "critter.4", "Found already", "discovered")
            data = [{"id": "critter.1", "slug": "one", "kind": "critter", "habitat": "River",
                     "spawn": [{"biomes": [{"id": hunting.STARSEA_ISLETS}], "seasons": ["summer"], "hours": [[18, 6]]}]},
                    {"id": "critter.2", "kind": "critter", "spawn": [
                        {"seasons": ["summer"], "hours": [[6, 18]]}, {"seasons": ["fall"], "hours": [[18, 6]]}]}]
            data[0]["extra"] = [{"label": {"eng": "Shadow size", "deu": "Schattengröße"},
                                 "value": {"eng": "Large", "deu": "Groß"}}]
            islets = [{"kind": "islet", "id": "islet.lake", "name": {"deu": "Seeinsel"},
                       "creatures": [{"id": "critter.1"}, {"id": "critter.2"}, {"id": "critter.3"}]}]
            def public(path, **params):
                return {"status": "ok", "data": {"/entities": data, "/islet": islets}[path]}
            with patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
                answer = await server.plan_creature_outing("42", "one", season="summer", planet_hour=22, language="deu")
            args, places = fetch.await_args_list
            self.assertEqual(args.args, ("/entities",))
            self.assertEqual(set(args.kwargs["ids"].split(",")), {"critter.1", "critter.2"})
            self.assertEqual(places.args, ("/islet",))
            self.assertEqual(places.kwargs, {"langs": "deu"})
            self.assertEqual([(t["entry_id"], t["fit"]) for t in answer["targets"]],
                             [("critter.1", "matches"), ("local.secret", "unconfirmed"), ("critter.2", "outside")])
            self.assertEqual(answer["targets"][0]["habitat"], "River")
            self.assertEqual(answer["targets"][0]["catch_clues"], {"shadow_size": "Groß"})
            stop, = answer["islet_stops"]["stops"]
            self.assertEqual((stop["name"], stop["targets"], stop["matching_conditions"]), ("Seeinsel", ["critter.1"], ["critter.1"]))
            with patch("petit_mcp.catalogue.fetch", side_effect=public):
                open_trip = await server.plan_creature_outing("42", "one")
            self.assertEqual(open_trip["islet_stops"]["stops"][0]["targets"], ["critter.1", "critter.2"])
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "60"}):
                answer = await server.plan_creature_outing("42", "one", planet_hour=22)
            self.assertEqual(answer["catalogue"]["retry_after"], "60")
            self.assertEqual(answer["islet_stops"]["status"], "rate_limited")
            self.assertTrue(all(t["fit"] == "unconfirmed" for t in answer["targets"]))

    async def test_mainland_daytime_rule_does_not_send_the_player_to_a_nighttime_islet_catch(self):
        rules = [{"biomes": [{"id": "planetoid.hexia"}], "hours": [[6, 18]]},
                 {"biomes": [{"id": hunting.STARSEA_ISLETS}], "hours": [[18, 6]]}]
        target = {"entry_id": "critter.1", "fit": "matches", "spawn": rules}
        with patch("petit_mcp.catalogue.fetch") as directory:
            for biome in (None, "planetoid.hexia"):
                result = await hunting.islet_stops([target], biome, None, 12, "eng")
                self.assertEqual(result["stops"], [])
            directory.assert_not_awaited()
