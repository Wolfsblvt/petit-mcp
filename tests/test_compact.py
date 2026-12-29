import json
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

from petit_mcp import server
from petit_mcp.compact import money_names, plain_schema
from petit_mcp.ingredients import reserve_checks


class CompactAnswerTests(unittest.IsolatedAsyncioTestCase):
    async def test_everyday_tools_open_readable_app_resources(self):
        tools = {tool.name: tool for tool in await server.mcp.list_tools()}
        names = ("find_what_to_catch", "browse_shops", "plan_earn_dough", "plan_before_reset")
        uris = {tools[name].meta["ui"]["resourceUri"] for name in names}
        self.assertEqual(len(uris), len(names))
        for name in names:
            with self.subTest(name=name):
                uri = tools[name].meta["ui"]["resourceUri"]
                card, = await server.mcp.read_resource(uri)
                self.assertEqual(card.mime_type, "text/html;profile=mcp-app")
                self.assertIn(f'const toolName = "{name}"', card.content)
                self.assertIn("ui/initialize", card.content)

    async def test_harvest_sales_share_a_card_and_keep_the_single_crop_quote(self):
        tools = {tool.name: tool for tool in await server.mcp.list_tools()}
        sale_uri = "ui://petit-planet/harvest-sale-v1.html"
        for name in ("plan_harvest_sale", "plan_recorded_harvest_sale"):
            self.assertEqual(tools[name].meta["ui"]["resourceUri"], sale_uri)
        self.assertEqual(tools["find_crop_buyers"].meta["ui"]["resourceUri"], "ui://petit-planet/crop-quote-v1.html")
        sale, = await server.mcp.read_resource(sale_uri)
        self.assertEqual(sale.mime_type, "text/html;profile=mcp-app")
        self.assertIn("Where to sell", sale.content)
        self.assertIn("function appendSlots", sale.content)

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

    async def test_the_tool_list_drops_filler_and_keeps_every_field(self):
        listed = {tool.name: tool.inputSchema for tool in await server.mcp.list_tools()}
        for tool in server.mcp._tool_manager.list_tools():
            shown = listed[tool.name]
            self.assertEqual(shown["properties"].keys(), tool.parameters["properties"].keys(), tool.name)
            self.assertEqual(shown.get("required"), tool.parameters.get("required"), tool.name)
            self.assertNotIn("title", shown)
        page = listed["remember_journal_page"]["properties"]
        self.assertEqual(page["title"], {"default": "", "type": "string"})
        self.assertEqual(page["image_base64"], {"type": "string"})
        with tempfile.TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            found, _ = await server.mcp.call_tool("search_journal_pages", {"query": "river", "since": None})
        self.assertEqual(json.loads(found[0].text)["pages"], [])

    def test_a_field_that_must_be_given_may_still_be_null(self):
        choice = {"anyOf": [{"type": "integer"}, {"type": "null"}], "title": "Level"}
        self.assertEqual(plain_schema(choice), {"anyOf": [{"type": "integer"}, {"type": "null"}]})
        either = {"anyOf": [{"type": "integer"}, {"type": "string"}, {"type": "null"}], "default": None}
        self.assertEqual(plain_schema(either), {"anyOf": [{"type": "integer"}, {"type": "string"}]})
        self.assertEqual(plain_schema({**either, "title": "Level"}, answer=True), either)
        described = {"anyOf": [{"$ref": "#/$defs/Look"}, {"type": "null"}], "default": None, "description": "A look."}
        self.assertEqual(plain_schema(described), {"$ref": "#/$defs/Look", "description": "A look."})

    async def test_an_amount_in_dough_says_what_the_player_calls_it(self):
        plan = {"total_dough": 540, "note": "Ask for Omni-Vouchers too."}
        with patch.object(server, "compare_harvest_sale", return_value=plan):
            german = await server.mcp.call_tool("plan_harvest_sale", {"harvest": [
                {"crop": "Weizen", "quantity": 2}], "language": "deu"})
            english = await server.mcp.call_tool("plan_harvest_sale", {"harvest": [{"crop": "Wheat", "quantity": 2}]})
        names = {"Dough": "Moneten", "Omni-Voucher": "Omni-Gutschein"}
        answer = json.loads(german[0].text)
        answer.pop("price_updates")
        self.assertEqual(answer, {**plan, "money_names": names})
        self.assertEqual(next(iter(json.loads(german[0].text))), "money_names")
        self.assertNotIn("money_names", json.loads(english[0].text))

    async def test_every_spelling_of_a_language_names_the_money(self):
        for spelling in ("deu", "de", "de-DE", "German"):
            with self.subTest(language=spelling), \
                    patch.object(server, "compare_harvest_sale", return_value={"total_dough": 540}):
                answer = await server.mcp.call_tool("plan_harvest_sale", {"harvest": [
                    {"crop": "Weizen", "quantity": 2}], "language": spelling})
                self.assertEqual(json.loads(answer[0].text)["money_names"], {"Dough": "Moneten"})

    async def test_a_crop_price_says_what_the_player_calls_the_money(self):
        price = {"published_price": {"normal_price": 24, "currency": "Dough"}}
        with patch.object(server.market_weeks, "featured", AsyncMock(return_value={})), \
                patch.object(server.crop_prices, "published", AsyncMock(return_value=price)), \
                patch.object(server.crop_prices, "market_name", AsyncMock(return_value="Strawberry")), \
                patch.object(server, "_market_rows", return_value=[]), \
                patch.object(server, "find_crop_buyers", return_value={}):
            text, card = await server.mcp.call_tool("find_crop_buyers", {"crop": "Erdbeere", "language": "de"})
        self.assertEqual(json.loads(text[0].text)["money_names"], {"Dough": "Moneten"})
        self.assertEqual(card["published_price"], price["published_price"])  # The price card draws from this copy.

    async def test_structured_answers_carry_the_same_names_as_their_text(self):
        with patch.object(server.shopping, "browse", AsyncMock(return_value={"price_dough": 5})), \
                patch.object(server, "get_market_observation", return_value=None):
            text, structured = await server.mcp.call_tool("browse_shops", {"shop": "Glenn", "language": "fra"})
        self.assertEqual(structured, {"price_dough": 5, "money_names": {"Dough": "Sous"}})
        self.assertEqual(json.loads(text[0].text), structured)

    def test_money_already_in_the_players_words_needs_no_second_name(self):
        self.assertEqual(money_names({"currency": "Moneten", "price_dough": 5}, "deu"), {})
        self.assertEqual(money_names({"cost": "50 Moneten", "note": "normal Dough, not live bids"}, "deu"), {"Dough": "Moneten"})
        self.assertEqual(money_names({"note": "Sourdough and doughnuts"}, "deu"), {})
        self.assertEqual(money_names({"price_dough": 5}, "eng"), {})
        self.assertEqual(money_names({"creatures": [{"sell_price": 220}]}, "fra"), {"Dough": "Sous"})
        self.assertEqual(money_names([{"price_dough": 5}], "deu"), {})

    def test_an_unknown_id_says_nothing_was_set_aside(self):
        checks = reserve_checks([{"item_id": "crop.1", "quantity": 9, "observed_at": "2026-12-27T20:00:00+00:00"}],
                                {"crop.1": 3, "forage.99": 3})
        self.assertEqual(list(checks), ["forage.99"])
        self.assertIn("nothing is set aside", checks["forage.99"]["action"])


if __name__ == "__main__":
    unittest.main()
