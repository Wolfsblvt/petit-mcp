import json
import tempfile
import unittest
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.ingredients import reserve_checks


class CompactAnswerTests(unittest.IsolatedAsyncioTestCase):
    async def test_the_text_answer_carries_the_same_facts_without_indentation(self):
        with tempfile.TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            content = await server.mcp.call_tool("remember_my_planet", {"planet": {
                "uid": "100000042", "game_server": "europe", "name": "Süßer Garten"}})
            listed = await server.mcp.call_tool("list_planets", {})
        text = content[0].text
        self.assertNotIn("\n", text)
        self.assertIn("Süßer Garten", text)
        self.assertEqual(json.loads(text)["planet"]["uid"], "100000042")
        for block in listed[0] if isinstance(listed, tuple) else listed:
            self.assertNotIn("\n", block.text)

    async def test_words_a_player_wrote_keep_their_line_breaks(self):
        with tempfile.TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            content, _ = await server.mcp.call_tool("remember_journal_page", {
                "entry_id": "5b2e2b1e-1f0a-4a53-9a0b-0f8f1b7f2f10", "title": "Bench", "player_text": "By the river.\nSunset!"})
            found, _ = await server.mcp.call_tool("search_journal_pages", {"query": "river"})
        self.assertNotIn("\n", content[0].text)
        self.assertIn("By the river.\nSunset!", json.dumps(json.loads(found[0].text), ensure_ascii=False).replace("\\n", "\n"))

    def test_an_unknown_id_says_nothing_was_set_aside(self):
        checks = reserve_checks([{"item_id": "crop.1", "quantity": 9, "observed_at": "2026-12-27T20:00:00+00:00"}],
                                {"crop.1": 3, "forage.99": 3})
        self.assertEqual(list(checks), ["forage.99"])
        self.assertIn("nothing is set aside", checks["forage.99"]["action"])


if __name__ == "__main__":
    unittest.main()
