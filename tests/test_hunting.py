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
                     "spawn": [{"seasons": ["summer"], "hours": [[18, 6]]}]},
                    {"id": "critter.2", "kind": "critter", "spawn": [
                        {"seasons": ["summer"], "hours": [[6, 18]]}, {"seasons": ["fall"], "hours": [[18, 6]]}]}]
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": data}) as fetch:
                answer = await server.plan_creature_outing("42", "one", season="summer", planet_hour=22)
            args = fetch.await_args
            self.assertEqual(args.args, ("/entities",))
            self.assertEqual(set(args.kwargs["ids"].split(",")), {"critter.1", "critter.2"})
            self.assertEqual([(t["entry_id"], t["fit"]) for t in answer["targets"]],
                             [("critter.1", "matches"), ("local.secret", "unconfirmed"), ("critter.2", "outside")])
            self.assertEqual(answer["targets"][0]["habitat"], "River")
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "60"}):
                answer = await server.plan_creature_outing("42", "one", planet_hour=22)
            self.assertEqual(answer["catalogue"]["retry_after"], "60")
            self.assertTrue(all(t["fit"] == "unconfirmed" for t in answer["targets"]))
