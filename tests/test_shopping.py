"""Exercise player questions through MCP with synthetic whole tables and dated local readings."""

from datetime import UTC, datetime, timedelta
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server

PLANET = {"uid": "42", "server": "garden"}
FOOTPRINT = "currency.200003"
DATE = datetime(2026, 3, 5, tzinfo=UTC)


def listing(name, price, ref=None, currency="Footprint", **terms):
    item = {"name": {"eng": name}}
    if ref:
        item["ref"] = ref
    return {"item": [item], "price": price, "currency": {"eng": currency}, **terms}


def shelf(key, title, *rows):
    return {"id": key, "title": {"eng": title}, "rows": list(rows)}


def public_tables(path, **params):
    if path == "/search-index":
        assert params.keys() == {"lang"}
        names = {"eng": ("Star Melon Seeds", "Moss Bench"), "deu": ("Sternmelonensamen", "Moosbank")}[params["lang"]]
        return {"status": "ok", "source": "fixture", "data": [
            {"id": f"item.{number}", "kind": "item", "slug": f"item-{number}", "name": name} for number, name in enumerate(names, 70)]}
    assert params["langs"] in ("eng", "deu,eng") and len(params) == 1
    skirt = listing("Summer Skirt", 200, "clothing.1", "Dough", limit=1, level=2,
                    restocks={"eng": "Daily rotation", "deu": "Täglich"})
    skirt["item"][0]["name"]["deu"] = "Sommerrock"
    skirt["currency"]["deu"] = "Moneten"
    shops = {"sections": [
        shelf("loomix-trendy-picks", "Loomix Mart: Trendy Picks",
              listing("Berry Chair", 800, "furniture.1"), listing("Berry Table", 500, "furniture.2"),
              listing("Berry Lamp", 300, "furniture.3"), listing("No Currency", 1, currency=" ")),
        shelf("loomix-hairstyles", "Loomix Mart: Hairstyles", listing("Lake Curls", 400, limit=1)),
        shelf("loomix-event", "Loomix Mart: Festival", listing("Berry Hat", 150, "clothing.2",
              restocks={"eng": "Limited time, event tab"})),
        shelf("glenn-bottoms", "Glenn's Goods: Bottoms", skirt),
        shelf("glenn-seeds", "Glenn's Goods: Seeds", listing("Bean Seeds", 2, currency="Dough", limit=20)),
        shelf("glenn-offers", "Glenn's Goods: Special", listing("Summer Skirt", 100, "clothing.1", "Dough")),
        shelf("wardrobe", "Neighbor Wardrobe", listing("Sleepy Robe", 500, "forage.1", "Neighbor Outfit Token")),
        shelf("prize-kiosk-1", "Galactic Bazaar Prize Kiosk: Treasures", listing("Bird Box", 100, "item.1", "Bazaar Jelly")),
        shelf("box-contents", "Gift boxes", listing("Box Surprise", 0)),
    ]}
    voucher = {"eng": "Omni-Voucher", "deu": "Omni-Gutschein"}
    services = {"sections": [{"id": "trading-racks", "rows": [{"sales": 0}]},
                             {"id": "giftarium", "title": {"eng": "Giftarium souvenirs"}, "rows": [
        {"item": [{"ref": "furniture.4", "name": {"eng": "Fish Fountain", "deu": "Fischbrunnen"}}],
         "price": [{"qty": 50, "name": voucher}], "stand": {"eng": "Always on display"}},
        {"item": [{"ref": "clothing.3", "name": {"eng": "Ray Hat"}}], "price": [{"qty": 100, "name": voucher}],
         "stand": {"eng": "Rotates daily"}},
        {"item": [{"name": {"eng": "Unpriced Gift"}}], "price": []}]}]}
    furniture = [{"id": f"furniture.{n}", "subCategory": kind, "extra": [{"label": {"eng": "Type", "deu": "Typ"},
                                                                          "value": {"eng": kind, "deu": german}}]}
                 for n, kind, german in ((1, "Seating", "Stuhl"), (2, "Tables", "Tisch"), (3, "Lighting", "Beleuchtung"))]
    houses = {"sections": [{"id": "my-house", "rows": [
        {"house": {"eng": "Charming Sample"}, "cost": [{"qty": 5000, "name": {"eng": "Dough"}}], "days": 1, "storage": 100,
         "unlock": {"eng": "Reach a Home Rating of 350"}}]}]}
    data = {"/datasets/shops": shops, "/datasets/neighbor-services": services, "/currency": [{"id": FOOTPRINT, "name": {"eng": "Footprint"}}],
            "/furniture": furniture, "/datasets/upgrades": houses, "/clothing": [{"id": "clothing.1", "category": "bottom"}, {"id": "clothing.2", "category": "hat"}]}
    return {"status": "ok", "source": "fixture", "data": data[path]}


class Shopping(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.root = Path(state.name)
        for setting in (patch("petit_mcp.server.private_dir", return_value=self.root),
                        patch("petit_mcp.catalogue.fetch", side_effect=public_tables)):
            setting.start()
            self.addCleanup(setting.stop)

    async def ask(self, **args):
        _, result = await server.mcp.call_tool("browse_shops", args)
        return result

    async def test_an_item_type_finds_pieces_whose_names_leave_it_out(self):
        for kind, language, name in (("Seating", "eng", "Berry Chair"), ("table", "eng", "Berry Table"),
                                     ("lights", "eng", "Berry Lamp"), ("Beleuchtung", "deu", "Berry Lamp"),
                                     ("Lighting", "deu", "Berry Lamp"), ("chairs", "eng", "Berry Chair")):
            with self.subTest(kind=kind, language=language):
                result = await self.ask(kind=kind, language=language)
                self.assertEqual([row["name"] for row in result["entries"]], [name])
        sofas = await self.ask(kind="sofas")
        self.assertEqual([row["name"] for row in sofas["entries"]], ["Berry Chair"])
        self.assertIn("type Seating", sofas["kind_coverage"])
        for kind, name in (("hats", "Berry Hat"), ("headwear", "Berry Hat"), ("bottoms", "Summer Skirt")):
            result = await self.ask(kind=kind)
            self.assertEqual({row["name"] for row in result.get("entries", []) + result.get("conditional_offers", [])}, {name})
        by_type = await self.ask(item="headwear")
        self.assertEqual([row["name"] for row in by_type.get("entries", []) + by_type.get("conditional_offers", [])], ["Berry Hat"])
        self.assertIn("No item is called headwear", by_type["item_matched"])
        missing = await self.ask(kind="Beds")
        self.assertEqual((missing["status"], missing["furniture_kinds"]), ("no_listed_match", ["Lighting", "Seating", "Tables"]))

    async def test_asking_what_to_spend_a_currency_on_brings_its_shelf_along(self):
        def with_guides(path, **params):
            return {"status": "ok", "data": {"chunks": []}} if path == "/retrieve" else public_tables(path, **params)

        async def search(query, **args):
            return (await server.mcp.call_tool("search_game_guides", {"query": query, **args}))[1]

        with patch("petit_mcp.catalogue.fetch", side_effect=with_guides):
            vouchers = await search("Omni-Voucher what to spend on")
            german = await search("what do omni vouchers buy", language="deu")
            footprints = await search("best thing to buy with footprints")
            for query in ("how do I earn footprints", "how do I get Omni-Vouchers", "spend Omni-Vouchers or Footprints",
                          "what is my crop worth"):
                self.assertNotIn("what_it_buys", await search(query))
        shelf = vouchers["what_it_buys"]
        self.assertEqual([(row["name"], row["price"]) for row in shelf["entries"]], [("Fish Fountain", 50), ("Ray Hat", 100)])
        self.assertEqual((shelf["total_matches"], shelf["currency"]), (2, "Omni-Voucher"))
        self.assertIn("Check today's shelf", shelf["coverage"])
        self.assertEqual(german["what_it_buys"]["entries"][0]["name"], "Fischbrunnen")
        self.assertEqual({row["id"] for row in footprints["what_it_buys"]["shelves"]},
                         {"loomix-trendy-picks", "loomix-hairstyles", "loomix-event"})

    async def test_glenns_shelves_say_what_a_better_shop_adds(self):
        glenn = await self.ask(shop="Glenn's Goods")
        self.assertEqual(glenn["shop_levels"]["adds"], [
            {"level": 2, "more_items": 1, "by_shelf": {"Glenn's Goods: Bottoms": 1}, "new_shelves": ["Glenn's Goods: Bottoms"]}])
        self.assertIn("No table gives the cost", glenn["shop_levels"]["coverage"])
        self.assertNotIn("shop_levels", await self.ask(shop="Loomix Mart"))

    async def test_an_unread_furniture_table_is_not_an_empty_shop(self):
        def shops_only(path, **params):
            return {"status": "unavailable"} if path == "/furniture" else public_tables(path, **params)
        with patch("petit_mcp.catalogue.fetch", side_effect=shops_only):
            self.assertIn("could not be read", (await self.ask(kind="Seating"))["kind_coverage"])
            self.assertEqual((await self.ask(kind="chairs"))["entries"][0]["name"], "Berry Chair")

    async def test_shop_to_shelf_to_cheapest_two(self):
        self.assertIn("browse_shops", server.instructions[:2000])
        shelves = await self.ask(shop="Loomix")
        self.assertEqual([s["listings"] for s in shelves["shelves"]], [3, 1, 1])
        self.assertEqual(shelves["shelves"][0]["cheapest"], [{"name": "Berry Lamp", "price": 300, "currency": "Footprint"}])
        first = await self.ask(shop="Loomix Trendy Picks", limit=2)
        self.assertEqual([r["price"] for r in first["entries"]], [300, 500])
        second = await self.ask(shop=shelves["shelves"][0]["id"], offset=first["next_offset"])
        self.assertEqual([r["price"] for r in second["entries"]], [800])
        self.assertIsNone(second["next_offset"])
        self.assertEqual((await self.ask(shop="Prize Kiosk"))["entries"][0]["currency"], "Bazaar Jelly")
        self.assertEqual((await self.ask(shop="Glenn"))["status"], "shelves")
        self.assertEqual((await self.ask(item="Box Surprise"))["status"], "no_listed_match")
        self.assertEqual((await self.ask(item="No Currency"))["status"], "no_listed_match")

    async def test_vouchers_open_the_giftarium(self):
        for asked in ({"currency": "Omni-Vouchers"}, {"currency": "vouchers"}, {"shop": "Giftarium"}, {"shop": "Omni-Gallery"}):
            sold = await self.ask(**asked)
            self.assertEqual([(row["name"], row["price"], row["restocks"]) for row in sold["entries"]],
                             [("Fish Fountain", 50, "Always on display"), ("Ray Hat", 100, "Rotates daily")], asked)
            self.assertEqual(sold["entries"][0]["reference_url"], "https://miracleparade.com/data/neighbor-services")
        german = await self.ask(currency="Omni-Gutschein", budget=60, language="de")
        self.assertEqual([(row["name"], row["currency"]) for row in german["entries"]], [("Fischbrunnen", "Omni-Gutschein")])

        def without_vouchers(path, **params):
            return {"status": "unavailable"} if path == "/datasets/neighbor-services" else public_tables(path, **params)
        with patch("petit_mcp.catalogue.fetch", side_effect=without_vouchers):
            unread = await self.ask(currency="Omni-Voucher")
        self.assertEqual(unread["status"], "no_listed_match")
        self.assertIn("missing here, not empty", unread["unread_shelf"])

    async def test_an_unsold_item_differs_from_a_name_nobody_knows(self):
        unsold = await self.ask(item="star melon seeds", kind="seeds")
        self.assertEqual((unsold["status"], [row["name"] for row in unsold["in_catalogue"]]), ("no_listed_match", ["Star Melon Seeds"]))
        self.assertIn("exists", unsold["action"])
        self.assertEqual((await self.ask(item="item.71"))["in_catalogue"][0]["name"], "Moss Bench")
        # The English name still counts while the game runs in German.
        self.assertEqual((await self.ask(item="Star Melon Seeds", language="deu"))["in_catalogue"][0]["id"], "item.70")
        self.assertIn("one of these", (await self.ask(item="Moss"))["action"])

        unknown = await self.ask(item="pumpkin seeds")
        self.assertEqual(unknown["in_catalogue"], [])
        house = await self.ask(item="Charming Sample")
        self.assertEqual((house["houses"][0]["cost"][0]["quantity"], house["houses"][0]["home_rating"]), (5000, 350))
        self.assertIn("Housing Services", house["action"])
        self.assertIn("No published item has this name", unknown["action"])

        self.assertIn("without shop", (await self.ask(item="Berry Chair", shop="Glenn"))["action"])
        self.assertNotIn("in_catalogue", await self.ask(item="Berry Chair", currency="Dough"))

    async def test_first_page_says_what_every_currency_buys(self):
        first = await self.ask(kind="skirts", limit=1)
        self.assertNotIn("other_prices", first)
        mixed = await self.ask(kind="clothes", limit=1)
        self.assertEqual([row["currency"] for row in mixed["entries"]], ["Dough"])
        self.assertEqual(mixed["other_prices"]["cheapest_by_currency"], [
            {"name": "Ray Hat", "price": 100, "currency": "Omni-Voucher", "listings": 1},
            {"name": "Summer Skirt", "price": 200, "currency": "Dough", "listings": 1},
            {"name": "Sleepy Robe", "price": 500, "currency": "Neighbor Outfit Token", "listings": 1}])
        self.assertNotIn("other_prices", await self.ask(kind="clothes", currency="Dough"))
        self.assertNotIn("other_prices", await self.ask(kind="clothes", limit=1, offset=1))

    async def test_unavailable_table_cannot_claim_the_shop_sells_nothing(self):
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "30"}):
            result = await self.ask(shop="Loomix")
        self.assertEqual(result, {"status": "rate_limited", "retry_after": "30"})

    async def test_prices_keep_terms_and_display_language_even_without_catalogue_ids(self):
        skirt = await self.ask(item="Summer Skirt", language="de")
        row, = skirt["entries"]
        self.assertEqual((row["name"], row["price"], row["currency"]), ("Sommerrock", 200, "Moneten"))
        self.assertEqual((row["shop_level"], row["limit_per_purchase"], row["restocks"]), (2, 1, "Täglich"))
        self.assertEqual(skirt["conditional_offers"][0]["price"], 100)
        self.assertEqual((await self.ask(item="Bean Seeds"))["entries"][0]["limit_per_purchase"], 20)
        self.assertEqual((await self.ask(kind="hairstyles"))["entries"][0]["name"], "Lake Curls")
        self.assertEqual((await self.ask(kind="neighbor outfits"))["entries"][0]["name"], "Sleepy Robe")

    async def test_budget_is_per_item_and_never_borrows_a_different_currency(self):
        result = await self.ask(currency="Footprints", budget=500, kind="furniture")
        self.assertEqual([r["price"] for r in result["entries"]], [300, 500])
        clothing = await self.ask(currency="Footprints", budget=500, kind="clothes")
        self.assertEqual(clothing["entries"], [])
        self.assertEqual(clothing["conditional_offers"][0]["name"], "Berry Hat")
        self.assertEqual((await self.ask(budget=500))["status"], "choose_currency")
        self.assertEqual((await self.ask(currency="Dough", budget=0))["status"], "nothing_within_budget")

    async def test_saved_zero_future_and_manual_override(self):
        args = {"currency": "Footprints", "affordable": True}
        self.assertEqual((await self.ask(**args))["status"], "balance_unknown")
        server.record_bag_counts(**PLANET, counts={FOOTPRINT: 500}, observed_at=DATE)
        saved = await self.ask(**args)
        self.assertEqual(saved["planet"], PLANET)
        self.assertEqual(saved["budget"]["observed_at"], DATE.isoformat(timespec="microseconds"))
        self.assertEqual(saved["budget"]["amount"], 500)
        self.assertEqual((await self.ask(**args, budget=0))["status"], "nothing_within_budget")
        self.assertEqual((await self.ask(**args))["budget"]["amount"], 500)
        server.record_bag_counts(**PLANET, counts={FOOTPRINT: 0}, observed_at=DATE + timedelta(days=1))
        self.assertEqual((await self.ask(**args))["budget"]["amount"], 0)
        server.record_bag_counts(**PLANET, counts={FOOTPRINT: 900}, observed_at=datetime.now(UTC) + timedelta(days=1))
        future = await self.ask(**args)
        self.assertEqual(future["status"], "balance_unknown")
        self.assertIn("future_counts", future["budget"])

    async def test_home_display_only_supports_a_dated_sighting(self):
        reading = {"kind": "shop", "source": "Starmigo", "observed_at": DATE.isoformat(),
                   "facts": {"seeds": [{"name": "Bean Seeds", "id": 7}]}}
        path = self.root / "shop.json"
        path.write_text(json.dumps(reading))
        row = (await self.ask(item="Bean Seeds"))["entries"][0]
        self.assertEqual(row["home_sighting"]["observed_at"], DATE.isoformat())
        self.assertEqual(row["price"], 2)
        reading["facts"]["seed_refresh_end_unix"] = 1
        path.write_text(json.dumps(reading))
        self.assertNotIn("home_sighting", (await self.ask(item="Bean Seeds"))["entries"][0])
