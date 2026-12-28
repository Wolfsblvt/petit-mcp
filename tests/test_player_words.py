"""The words players and assistants really use: a language by its usual name, and part of an item's name."""

import json
import unittest
from unittest.mock import AsyncMock, patch

from petit_mcp import catalogue, server, starting
from petit_mcp.bag_names import StackReading

NAMES = {"eng": {"furniture.1": "Teak Garden Bridge", "furniture.2": "Simple Bridge", "crop.1": "Potato"},
         "deu": {"furniture.1": "Teakholzbrücke", "furniture.2": "Einfache Brücke", "crop.1": "Kartoffel"}}


async def index(path, **params):
    """The real source falls back to English for a language code it does not know."""
    if path == "/datasets/furniture-dyeing":
        return {"status": "source_unavailable"}
    assert path == "/search-index", path
    names = NAMES.get(params["lang"], NAMES["eng"])
    return {"status": "ok", "data": [{"id": key, "kind": key.split(".")[0], "name": name, "slug": key} for key, name in names.items()]}


class PlayerWords(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.fetch = patch("petit_mcp.catalogue.fetch", AsyncMock(side_effect=index))
        self.fetch.start()
        self.addCleanup(self.fetch.stop)

    async def ask(self, tool, **arguments):
        answer = await server.mcp.call_tool(tool, arguments)
        return json.loads((answer[0] if isinstance(answer, tuple) else answer)[0].text)

    async def test_the_usual_names_of_a_language_all_reach_its_item_names(self):
        for language in ("deu", "ger", "de", "German", "de-DE", "de_AT"):
            with self.subTest(language=language):
                answer = await self.ask("match_catalogue_names", names=["Kartoffel"], language=language)
                self.assertEqual(answer["entries"], {"crop.1": "Kartoffel"})
        for said, code in {"zh-TW": "cht", "zh-Hant-TW": "cht", "zh-Hans-CN": "chs", "fre": "fra", "pt-BR": "por", "pl": "eng", "": "eng"}.items():
            self.assertEqual(catalogue.language_code(said), code, said)

    async def test_part_of_a_furniture_name_lists_the_pieces_to_choose_from(self):
        answer = await self.ask("plan_furniture", item="bridge")
        self.assertEqual(answer["status"], "choose_furniture")
        self.assertEqual([row["name"] for row in answer["unresolved"][0]["candidates"]], ["Simple Bridge", "Teak Garden Bridge"])
        german = await self.ask("plan_furniture", item="Brücke", language="de")
        self.assertEqual({row["id"] for row in german["unresolved"][0]["candidates"]}, {"furniture.1", "furniture.2"})
        unknown = await self.ask("plan_furniture", item="spaceship")
        self.assertEqual(unknown["unresolved"][0]["candidates"], [])

    async def test_a_german_plural_is_offered_but_never_counted_by_itself(self):
        said = await starting.said_counts([StackReading(name="Kartoffeln", quantity=5)], "deu")
        self.assertEqual(said["counts"], {})
        self.assertEqual([row["name"] for row in said["unresolved"][0]["candidates"]], ["Kartoffel"])

    async def test_a_long_list_says_how_many_more_there_are(self):
        rows = [{"id": f"furniture.{n}", "kind": "furniture", "name": f"Bridge {n:02}"} for n in range(20)]
        with patch("petit_mcp.catalogue.fetch", AsyncMock(return_value={"status": "ok", "data": rows})):
            answer = await self.ask("plan_furniture", item="bridge")
        self.assertEqual((len(answer["unresolved"][0]["candidates"]), answer["unresolved"][0]["more_close_names"]), (12, 8))


if __name__ == "__main__":
    unittest.main()
