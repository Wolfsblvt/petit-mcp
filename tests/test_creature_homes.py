"""Creature advice goes through the tool and shares only whole public tables."""

from datetime import UTC, datetime
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.ingredients import PlanetRole

TABLES = json.loads((Path(__file__).parent.parent /
                     "products/ios/Tests/PlanetCoreTests/Fixtures/creature-homes.json").read_text())


class CreatureHomesTests(unittest.IsolatedAsyncioTestCase):
    async def test_localized_name_type_and_saved_shortfall(self):
        async def public_table(path, **params):
            self.assertEqual(params, {"langs": "deu,eng"})
            return {"status": "ok", "data": TABLES[path]}

        with patch("petit_mcp.catalogue.fetch", side_effect=public_table), patch.object(server, "journal") as journal:
            journal.return_value.collection_entries.return_value = {"entries": [
                {"entry_id": "critter.1", "category": "creatures", "state": "discovered"}]}
            journal.return_value.ingredient_counts.return_value = [
                {"item_id": "forage.1", "quantity": 2, "observed_at": datetime(2026, 1, 1, tzinfo=UTC).isoformat()}]
            journal.return_value.gift_reports.return_value = None
            answer = await server.find_creature_homes(
                creature="Testforelle", planet=PlanetRole(uid="42", server="fixture"), language="deu")

        tank, general = answer["homes"]
        self.assertEqual((tank["name"], tank["made_for"], tank["size"]), ("Glasteich", "fish", (1, 1)))
        self.assertEqual(tank["how_to_get"], ["Memo-Belohnung"])
        self.assertEqual(tank["prices"][0]["price"], 80)
        material, = tank["recipe"]["materials"]
        self.assertEqual((material["name"], material["required"], material["quantity"], material["missing"]),
                         ("Kiesel", 3, 2, 1))
        self.assertIsNone(general["made_for"])
        self.assertEqual(answer["catch"]["you"]["status"], "discovered")
        self.assertIn("Present bag ownership stays unknown", answer["catch_note"])
        setup, = answer["vignettes"]["setups"]
        self.assertEqual((setup["name"], setup["creatures"]), ("Testteich", ["Testforelle"]))

    async def test_dog_reply_keeps_alternatives_and_unknowns(self):
        async def public_table(path, **params):
            self.assertEqual(params, {"langs": "eng"})
            return {"status": "ok", "data": TABLES[path]}

        with patch("petit_mcp.catalogue.fetch", side_effect=public_table), patch.object(server, "journal") as journal:
            journal.return_value.path.is_file.return_value = False
            answer = await server.find_creature_homes(creature="dog")

        self.assertIn("pets that follow you", answer["pet_note"])
        self.assertIn("whether you can take a creature out", answer["limits"])
        self.assertEqual({row["made_for"] for row in answer["homes"]}, {None, "fish", "bug"})
        self.assertEqual(len(answer["vignettes"]["setups"]), 2)
