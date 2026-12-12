import unittest
from unittest.mock import patch

from petit_mcp.server import plan_memo


TABLE = {"sections": [
    {"id": "neighbor-memos", "rows": [
        {"memo": {"eng": "Mira's Shop", "deu": "Miras Laden"}, "neighbor": [
            {"ref": "neighbor.1", "name": {"eng": "Mira", "deu": "Miri"}}], "unlock": {"eng": "Visit the port"}},
        {"memo": {"eng": "Shop errands"}, "neighbor": [{"ref": "neighbor.1", "name": {"eng": "Mira"}}]}]},
    {"id": "planet-memos", "rows": [{"memo": {"eng": "Mira's Shop", "deu": "Miras Laden"},
                                     "description": {"eng": "Meet at the docks.", "deu": "Am Hafen treffen."}},
                                      {"memo": {"eng": "Shop"}}]},
    {"id": "feature-unlocks", "rows": [
        {"feature": {"eng": "Ferry", "deu": "Fähre"}, "unlock": {"eng": 'Finish the memo "Mira\'s Shop"'}},
        {"feature": {"eng": "Cooking"}, "unlock": {"eng": "Reach Chef Level 3"}}]}]}


class MemoLookup(unittest.IsolatedAsyncioTestCase):
    async def test_bidirectional_links_keep_ambiguous_memos_and_non_memo_requirements(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": TABLE}) as fetch:
            answer = await plan_memo("Fähre", language="deu")
            fetch.assert_awaited_once_with("/datasets/quests", langs="deu,eng")
            feature, = answer["entries"]
            self.assertEqual(feature["title"], "Fähre")
            self.assertEqual([m["instruction"] for m in feature["required_memo_entries"]], ["Visit the port", None])
            self.assertEqual([m["description"] for m in feature["required_memo_entries"]], [None, "Am Hafen treffen."])
            self.assertEqual((await plan_memo("Mira’s Shop"))["entries"][1]["description"], "Meet at the docks.")
            self.assertEqual([m["title"] for m in feature["required_memo_entries"]], ["Miras Laden"] * 2)
            reverse = await plan_memo("Mira’s Shop", neighbor="neighbor.1", language="deu")
            memo, = reverse["entries"]
            self.assertEqual((memo["unlocks_features"], memo["neighbors"][0]["name"]), (["Fähre"], "Miri"))
            self.assertEqual((await plan_memo("Cooking"))["entries"][0]["required_memo_entries"], [])
            self.assertEqual([r["kind"] for r in (await plan_memo())["entries"]], ["feature", "feature"])

    async def test_filter_pagination_exact_title_and_missing_instruction(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": TABLE}) as fetch:
            first = await plan_memo("shop", limit=1)
            self.assertEqual((first["total_matches"], first["next_offset"], first["entries"][0]["title"]), (4, 1, "Shop"))
            second = await plan_memo("shop", offset=first["next_offset"])
            self.assertEqual([r["title"] for r in second["entries"]], ["Mira's Shop", "Shop errands", "Mira's Shop"])
            self.assertIsNone(second["next_offset"])
            local = await plan_memo(neighbor="Miri", language="deu")
            self.assertEqual(local["total_matches"], 1)
            self.assertEqual((await plan_memo("a player's private note"))["status"], "no_matches")
            self.assertTrue(all(call.args == ("/datasets/quests",) for call in fetch.await_args_list))
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "11"}):
            self.assertEqual((await plan_memo("ferry"))["retry_after"], "11")
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": {}}):
            self.assertEqual((await plan_memo())["status"], "source_schema_changed")
