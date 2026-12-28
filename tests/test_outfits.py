"""Exercise player outfits with synthetic public tables through the private MCP."""

from datetime import UTC, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import outfits, server
from test_shopping import PLANET, listing, shelf


def clothing(number, name, slot, color, style="cool", kind=None):
    return {"id": f"clothing.{number}", "name": {"eng": name}, "slot": {"value": "clothing:" + slot},
            "subType": {"value": "clothing:" + kind if kind else None}, "colors": {"value": ["color:" + color]},
            "styles": {"value": ["style:" + style]}, "materials": {"value": ["material:denim"]},
            "sources": {"value": [{"label": {"eng": "Sample shop"}}]}}


def public_tables(path, **params):
    assert params in ({"langs": "eng"}, {"langs": "deu,eng"})
    jeans = clothing(1, "Lake Jeans", "bottoms", "blue")
    jeans["name"]["deu"] = "Seejeans"
    coat = clothing(2, "Lake Coat", "top", "blue", kind="outerwear")
    boots = clothing(3, "Snow Boots", "footwear", "blue", "youthful", "boots")
    skirt = clothing(4, "Lake Skirt", "bottoms", "pink", "romantic")
    dress = clothing(5, "Berry Dress", "one-piece", "purple")
    hat = clothing(6, "Lake Hat", "headwear", "blue")
    jeans_offer = listing("Lake Jeans", 100, "clothing.1", "Dough")
    jeans_offer["currency"]["deu"] = "Moneten"
    coat_offer = listing("Lake Coat", 200, "clothing.2", "Dough")
    coat_offer["currency"]["deu"] = "Moneten"
    boots_offer = listing("Snow Boots", 150, "clothing.3", "Dough", level=2)
    boots_offer["currency"]["deu"] = "Moneten"
    shops = {"sections": [
        shelf("glenn", "Sample shop", jeans_offer, coat_offer, boots_offer, listing("Lake Skirt", 80, "clothing.4", "Dough")),
        shelf("loomix", "Sample shelf", listing("Lake Hat", 90, "clothing.6")),
        shelf("wardrobe", "Neighbor Wardrobe", listing("Lake Coat", 10, "clothing.2", "Neighbor Outfit Token")),
        shelf("glenn-offers", "Special", listing("Lake Coat", 20, "clothing.2", "Dough")),
        shelf("box-contents", "Gift box", listing("Berry Dress", 1, "clothing.5", "Dough"))]}
    sets = {"sections": [{"id": "sets", "rows": [
        {"set": {"eng": "Lake", "deu": "See"}, "count": 4,
         "pieces": [{"ref": p["id"]} for p in (jeans, coat, boots, skirt)]}]}]}
    data = {"/clothing": [jeans, coat, boots, skirt, dress, hat], "/datasets/shops": shops, "/datasets/outfit-sets": sets}
    return {"status": "ok", "source": "fixture", "data": data[path]}


class Outfits(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = TemporaryDirectory()
        self.addCleanup(state.cleanup)
        for setting in (patch("petit_mcp.server.private_dir", return_value=Path(state.name)),
                        patch("petit_mcp.catalogue.fetch", side_effect=public_tables)):
            setting.start()
            self.addCleanup(setting.stop)

    async def ask(self, **args):
        _, answer = await server.mcp.call_tool("plan_outfit", args)
        return answer

    async def test_winter_suggestion_distinguishes_style_and_chooses_one_bottom(self):
        self.assertIn("plan_outfit", server.instructions[:2000])
        answer = await self.ask(feel="a cool winter outfit in blue")
        first = answer["sets"][0]
        self.assertEqual(first["published_set"], "Lake")
        self.assertEqual(first["missing_shop_totals"], {"Dough": 450})
        self.assertEqual(first["missing"], ["Lake Jeans", "Lake Coat", "Snow Boots"])
        self.assertEqual(answer["mix"]["missing_shop_totals"], {"Dough": 450, "Footprint": 90})
        boots = first["pieces"][-1]
        self.assertEqual(boots["catalogue"]["styles"], ["youthful"])
        self.assertTrue(any("Winter" in reason for reason in boots["suggested_because"]))
        self.assertEqual(boots["shop_prices"][0]["shop_level"], 2)

    def test_shorts_without_a_listed_kind_are_no_winter_pick(self):
        piece = outfits._piece(clothing(7, "Cuffed Lake Shorts", "bottoms", "blue"), "eng", [])
        self.assertLessEqual(outfits._fit(piece, {"winter", "blue"}, [])[0], 0)

    async def test_anchors_and_budget_keep_temporary_and_neighbor_prices_out(self):
        answer = await self.ask(wearing=["Lake Jeans"], budget={"currency": "Dough", "amount": 350})
        first, = answer["sets"]
        self.assertTrue(first["within_budget"])
        self.assertEqual(first["missing"], ["Lake Coat", "Snow Boots"])
        self.assertEqual([o["price"] for o in first["pieces"][1]["shop_prices"]], [200, 20])
        self.assertEqual(answer["mix"]["missing_shop_totals"], {"Dough": 350})
        cheaper = await self.ask(wearing=["Lake Jeans"], budget={"currency": "Dough", "amount": 200})
        self.assertEqual(cheaper["sets"], [])
        self.assertEqual(cheaper["set_to_check"]["at_least_short"], 150)
        self.assertNotIn("within_budget", cheaper["mix"])
        self.assertEqual(cheaper["mix"]["open_slots"], ["footwear"])
        self.assertEqual(cheaper["mix"]["listed_piece_subtotals"], {"Dough": 200})
        self.assertNotIn("missing_shop_totals", cheaper["mix"])

    async def test_winter_mix_fills_bottoms_without_a_winter_tag(self):
        answer = await self.ask(feel="winter festival")
        self.assertEqual({row["slot"] for row in answer["mix"]["pieces"]} & set(outfits.CORE), set(outfits.CORE))
        self.assertNotIn("open_slots", answer["mix"])

    async def test_localized_names_and_currency_preserve_the_same_choices(self):
        en = await self.ask(wearing=["Lake Jeans"], feel="cool winter in blue")
        de = await self.ask(wearing=["Seejeans"], feel="cooler Winter in Blau", styles=["cool"], language="de-DE")
        self.assertEqual(de["sets"][0]["published_set"], "See")
        self.assertEqual(de["sets"][0]["missing_shop_totals"], {"Moneten": 350})
        self.assertEqual([p["id"] for p in en["mix"]["pieces"]], [p["id"] for p in de["mix"]["pieces"]])
        quote = await self.ask(set_name="Lake", language="de", have=["Seejeans"], budget={"currency": "Moneten", "amount": 350})
        self.assertEqual(len(quote["sets"]), 2)
        self.assertTrue(quote["sets"][0]["within_budget"])

    async def test_ambiguous_names_and_unpriced_pieces_never_become_free(self):
        answer = await self.ask(have=["Lake"], set_name="Lake")
        self.assertEqual(answer["status"], "choose_pieces")
        self.assertEqual((await self.ask(pieces=["Berry Dress", "Lake Jeans"]))["status"], "slot_conflict")
        answer = await self.ask(pieces=["Berry Dress", "Snow Boots"], budget={"amount": 200, "currency": "Dough"})
        self.assertFalse(answer["outfit"]["within_budget"])
        self.assertEqual(answer["outfit"]["unpriced"], ["Berry Dress"])
        self.assertEqual(answer["outfit"]["missing_shop_totals"], {"Dough": 150})

    async def test_saved_count_is_planet_specific_and_a_later_gift_needs_checking(self):
        server.record_ingredient_count(**PLANET, item_id="clothing.1", quantity=1, observed_at=datetime(2026, 1, 1, tzinfo=UTC))
        server.record_ingredient_count(**PLANET, item_id="clothing.2", quantity=0)
        mine = await self.ask(planet=PLANET, pieces=["Lake Jeans", "Lake Coat"])
        self.assertEqual(mine["outfit"]["missing"], ["Lake Coat"])
        self.assertIn("observed_at", mine["outfit"]["pieces"][0]["ownership"])
        other = await self.ask(planet={**PLANET, "uid": "99"}, pieces=["Lake Jeans"])
        self.assertEqual(other["outfit"]["missing"], ["Lake Jeans"])
        server.record_neighbor_visit(**PLANET, name="Cove", gift="Lake Jeans", visited_at=datetime(2026, 1, 2, tzinfo=UTC))
        again = await self.ask(planet=PLANET, pieces=["Lake Jeans"])
        self.assertFalse(again["outfit"]["pieces"][0]["have"])
        self.assertIn("recheck_after_gift", again["outfit"]["pieces"][0]["ownership"])

    async def test_unavailable_tables_keep_other_evidence(self):
        def partial(path, **params):
            if path == "/clothing":
                return public_tables(path, **params)
            return {"status": "rate_limited"}

        with patch("petit_mcp.catalogue.fetch", side_effect=partial):
            result = await self.ask(feel="winter blue")
            self.assertEqual(result["sets_unavailable"], "rate_limited")
            self.assertEqual(result["prices_unavailable"], "rate_limited")
            self.assertEqual(result["mix"]["unpriced"], result["mix"]["missing"])
            self.assertEqual((await self.ask(set_name="Lake"))["status"], "sets_unavailable")
