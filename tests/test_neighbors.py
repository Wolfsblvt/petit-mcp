from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import neighbors
from petit_mcp.journal import Journal


class VisitPlanning(unittest.IsolatedAsyncioTestCase):
    def test_roster_reading_survives_partial_card_and_is_scoped_to_role(self):
        with TemporaryDirectory() as temp:
            journal = Journal(Path(temp) / "player.sqlite3")
            role = {"uid": "1", "server": "test"}
            early = {"role": role, "source": "HoYoLAB Planet Card", "observed_at": "2026-03-01T10:00:00+00:00",
                     "facts": {"neighbors": {"returned_count": 1, "entries": [{"npc_name": "Fixture"}]}}}
            later = {**early, "observed_at": "2026-03-02T10:00:00+00:00", "facts": {"profile": {"level": 7}}}
            journal.remember(early)
            journal.remember(later)
            seen = journal.observed_neighbors("1", "test")
            self.assertEqual(seen["entries"], early["facts"]["neighbors"]["entries"])
            self.assertEqual((seen["observed_at"], seen["latest_card_at"]), (early["observed_at"], later["observed_at"]))
            self.assertEqual(journal.observed_neighbors("1", "another")["status"], "no_neighbor_observation")
            journal.remember({**later, "facts": {"neighbors": {"returned_count": 0, "entries": []}}})
            self.assertEqual(journal.observed_neighbors("1", "test")["returned_count"], 0)

    async def plan(self, candidate_ids, *, loves=(), likes=(), dislikes=(), names_available=True):
        def refs(ids):
            return [{"id": key, "kind": "furniture"} for key in ids]
        person = {"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Fixture"},
                  "birthday": {"value": {"month": 2, "day": 22}},
                  "lovedGifts": refs(loves), "likedGifts": refs(likes), "dislikedGifts": refs(dislikes)}
        names = {"status": "ok", "data": [{"id": "furniture.1", "name": {"eng": "Test gift"}}]} if names_available else {"status": "rate_limited"}
        with patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": person}), patch(
                "petit_mcp.catalogue.fetch", return_value=names):
            return await neighbors.visit("fixture", "eng", candidate_ids)

    async def test_only_offer_a_positive_match_from_supplied_items(self):
        result = await self.plan(["furniture.2", "furniture.9", "furniture.1"], loves=["furniture.1", "furniture.3"],
                                 likes=["furniture.2"], dislikes=["furniture.4"])
        self.assertEqual(result["suggestion"]["name"], "Test gift")
        self.assertEqual(result["birthday"]["month"], 2)
        self.assertEqual(result["gifts"]["unlisted"], [{"id": "furniture.9"}])
        self.assertEqual([row["id"] for row in result["gifts"]["loved"]], ["furniture.1"])
        empty = await self.plan([], loves=["furniture.1"])
        self.assertIsNone(empty["suggestion"])

    async def test_dislikes_conflicts_and_missing_names(self):
        result = await self.plan(None, loves=["furniture.1"], dislikes=["furniture.1", "furniture.2"], names_available=False)
        self.assertIsNone(result["suggestion"])
        self.assertEqual(result["gifts"]["conflicting"][0]["id"], "furniture.1")
        self.assertEqual(result["gifts"]["disliked"][0]["id"], "furniture.2")
        empty = await self.plan(["furniture.8"])
        self.assertIsNone(empty["suggestion"])
        self.assertEqual(empty["gifts"]["unlisted"][0]["id"], "furniture.8")
