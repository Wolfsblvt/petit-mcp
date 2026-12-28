"""Help me decorate: ideas for a mood, one look with what is missing, and a look kept with the goals. Synthetic data only."""

import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import decorating, server
from petit_mcp.journal import Journal
from petit_mcp.transfer import export_player, restore_player


def furniture(number, name, *, theme=None, kind="Seating", category="basic", slot="furniture:basic-furniture",
              colors=(), materials=(), size=(1, 1), sources=("Glenn's Goods",), recipe=False, buy=None, german=None):
    row = {"id": f"furniture.{number}", "slug": name.lower().replace(" ", "-"), "kind": "furniture",
           "name": {"eng": name, **({"deu": german} if german else {})},
           "description": {"eng": f"Furniture from the {theme} collection." if theme else "A fixture piece."},
           "setTheme": {"value": theme}, "category": category, "subCategory": kind, "slot": {"value": slot},
           "colors": {"value": [f"color:{c}" for c in colors]}, "materials": {"value": [f"material:{m}" for m in materials]},
           "footprint": {"value": {"w": size[0], "h": size[1]}}, "buyPrice": {"value": buy},
           "sources": {"value": [{"type": "shop", "label": {"eng": label}} for label in sources]}, "extra": []}
    if recipe:
        row["recipe"] = {"id": f"recipe.{number}", "kind": "recipe"}
    return row


HEARTH = dict(theme="Hearthside", colors=("yellow", "brown"), materials=("wood", "fabric"))
LOFT = dict(theme="Steel Loft", colors=("gray", "black"), materials=("metal", "glass"))
FURNITURE = [
    furniture(1, "Hearthside Bed", kind="Beds", size=(2, 3), german="Kaminbett", **HEARTH),
    furniture(2, "Hearthside Chair", **HEARTH),
    furniture(3, "Hearthside Table", kind="Tables", size=(2, 2), **HEARTH),
    furniture(4, "Hearthside Lamp", kind="Lighting", category="functional", slot="furniture:functional",
              sources=("Memo Task Reward",), recipe=True, buy=90, **HEARTH),
    furniture(5, "Hearthside Rug", kind="Rugs", category="decor", slot="furniture:decor", size=(2, 1), **HEARTH),
    furniture(6, "Hearthside Garden Bench", kind="Street Decor", category="decor", slot="furniture:decor", size=(2, 1),
              **HEARTH),
    furniture(11, "Steel Loft Sofa", size=(3, 1), **LOFT),
    furniture(12, "Steel Loft Shelf", kind="Racks & Shelves", **LOFT),
    furniture(13, "Steel Loft Lamp", kind="Lighting", category="functional", slot="furniture:functional", **LOFT),
    furniture(21, "Mossy Stone Lantern", kind="Street Decor", category="decor", slot="furniture:decor",
              colors=("green", "gray"), materials=("stone",)),
    furniture(22, "Wicker Armchair", colors=("brown",), materials=("natural-fiber", "wood"), sources=("Loomix Mart",)),
    furniture(23, "Garden Pond", kind="Water Features", category="outdoor", slot="furniture:outdoor-feature",
              colors=("blue",), materials=("stone",), size=(3, 3)),
]
PRICES = {1: (900, "Dough"), 2: (300, "Dough"), 3: (500, "Dough"), 5: (250, "Dough"), 6: (400, "Dough"),
          11: (1200, "Dough"), 12: (600, "Dough"), 13: (450, "Dough"), 21: (350, "Dough"), 22: (700, "Footprint"),
          23: (2000, "Dough")}


def shop_row(number, price, currency):
    return {"item": [{"ref": f"furniture.{number}", "name": {"eng": "ignored"}}], "price": price,
            "currency": {"eng": currency}, "restocks": {"eng": "Daily rotation"}, "level": 1}


SHOPS = {"sections": [
    {"id": "glenn-furniture", "title": {"eng": "Glenn's Goods: Furniture"},
     "rows": [shop_row(n, p, c) for n, (p, c) in PRICES.items() if c == "Dough"]},
    {"id": "loomix-trendy-picks", "title": {"eng": "Loomix Mart: Trendy Picks"},
     "rows": [shop_row(n, p, c) for n, (p, c) in PRICES.items() if c == "Footprint"]},
    {"id": "glenn-offers", "title": {"eng": "Glenn's Goods: Temporary half-price offers"}, "rows": [shop_row(1, 450, "Dough")]},
]}
SETS = {"sections": [{"id": "sets", "rows": [
    {"set": {"eng": "Hearthside", "deu": "Kaminecke"}, "count": 6, "pieces": []},
    {"set": {"eng": "Steel Loft"}, "count": 3, "pieces": []}]}]}


def criterion(name, check, points, cap):
    return {"criterion": {"eng": name}, "check": {"eng": check}, "points": points, "cap": cap}


RATING = {"sections": [
    {"id": "criteria", "rows": [
        criterion("Pieces from one set", "3 or more pieces from the same furniture set.", 20, 80),
        criterion("Pieces from one set", "6 or more pieces from the same furniture set.", 50, 80),
        criterion("Variety of sets", "Use furniture from 3 or more different sets.", 20, 85),
        criterion("Matching colors", "4 or more pieces share the same color.", 30, 120),
        criterion("Matching style", "4 or more pieces share the same style.", 30, 120),
        criterion("Matching material", "4 or more pieces share the same material.", 30, 120)]},
    {"id": "star-levels", "rows": [{"rank": {"eng": "Decor ★2"}, "score": 350, "unlocks": {"eng": "Bigger houses"}}]}]}

UPGRADES = {"sections": [{"id": "my-house", "rows": [
    {"house": {"eng": "Moss Hut"}, "unlock": {"eng": "Your starter home"}, "storage": 50},
    {"house": {"eng": "Fern Cabin"}, "unlock": {"eng": "No Home Rating needed"}, "storage": 100, "days": 1,
     "interior": {"eng": "8 x 8 tiles"}, "cost": [{"name": {"eng": "Dough"}, "qty": 1200}]},
    {"house": {"eng": "Cloud Villa"}, "unlock": {"eng": "Reach a Home Rating of 1,350"}, "storage": 300, "days": 1,
     "interior": {"eng": "3 Rooms"}, "cost": [{"name": {"eng": "Dough"}, "qty": 150000}]}]}]}


def design(number, makes, *materials):
    return {"id": f"recipe.{number}", "kind": "recipe", "output": {"id": f"furniture.{makes}", "kind": "furniture"},
            "materials": [{"qty": qty, "item": {"id": item}} for item, qty in materials]}


DESIGNS = [design(4, 4, ("forage.1", 6), ("critter.1", 1)), design(11, 11, ("forage.1", 2), ("forage.2", 3))]
FORAGE = [{"id": "forage.1", "name": {"eng": "Timber", "deu": "Holz"}}, {"id": "forage.2", "name": {"eng": "Ore"}}]
CRITTERS = [{"id": "critter.1", "name": {"eng": "Glow Bug"}}]


class Catalogue:
    """A public catalogue that records exactly what the companion asked it."""

    def __init__(self):
        self.calls = []

    async def fetch(self, path, **params):
        self.calls.append((path, params))
        data = {"/furniture": FURNITURE, "/datasets/shops": SHOPS, "/datasets/furniture-sets": SETS,
                "/datasets/home-rating": RATING, "/datasets/upgrades": UPGRADES,
                "/recipe": DESIGNS, "/forage": FORAGE, "/critter": CRITTERS}.get(path)
        if data is None:
            raise AssertionError(path)
        return {"status": "ok", "source": "fixture", "observed_at": "2026-12-01T00:00:00Z",
                "data": list(data) if isinstance(data, list) else dict(data)}


class Decorating(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.state = TemporaryDirectory()
        self.addCleanup(self.state.cleanup)
        environment = patch.dict("os.environ", {"PETIT_STATE_DIR": self.state.name})
        environment.start()
        self.addCleanup(environment.stop)
        self.catalogue = Catalogue()
        patcher = patch("petit_mcp.catalogue.fetch", side_effect=self.catalogue.fetch)
        patcher.start()
        self.addCleanup(patcher.stop)

    async def call(self, name, arguments):
        result = await server.mcp.call_tool(name, arguments)
        return result[1] if isinstance(result, tuple) else result

    async def test_moods_match_whole_words_and_the_players_own_words_find_a_piece(self):
        extra = [furniture(31, "Fresh Start Seat", colors=("teal",)), furniture(32, "Starry Lamp", kind="Lighting"),
                 furniture(33, "Snowdrift Rug", kind="Rugs"), furniture(34, "Bow-Tied Cat", kind="Home Goods"),
                 furniture(35, "Beach Chair")]
        with patch(f"{__name__}.FURNITURE", FURNITURE + extra):
            beach = await self.call("plan_decorating", {"feel": "a beach house"})
            starry = await self.call("plan_decorating", {"feel": "starry night"})
            snowy = await self.call("plan_decorating", {"feel": "snowy"})
            cats = await self.call("plan_decorating", {"feel": "my room with cats"})
            nothing = await self.call("plan_decorating", {"feel": "a room with dragons"})
        why = {row["name"]: row["suggested_because"] for row in beach["pieces"]}
        self.assertIn({"basis": "name", "detail": "its name or description suggests beach"}, why["Beach Chair"])
        # Teal is a beach colour, but a seat is not the sea and a fresh start is not a star.
        self.assertEqual([row["basis"] for row in why["Fresh Start Seat"]], ["colour"])
        self.assertIn("Starry Lamp", [row["name"] for row in starry["pieces"]])
        self.assertNotIn("Fresh Start Seat", [row["name"] for row in starry["pieces"]])
        self.assertIn({"basis": "name", "detail": "its name or description suggests snow"},
                      next(row for row in snowy["pieces"] if row["name"] == "Snowdrift Rug")["suggested_because"])
        self.assertEqual([(row["name"], row["suggested_because"]) for row in cats["pieces"]],
                         [("Bow-Tied Cat", [{"basis": "your words", "detail": "its name has “cat”"}])])
        self.assertEqual(cats["sets"], [])
        self.assertEqual(nothing["status"], "tell_me_more")

    async def test_a_mood_gets_sets_and_pieces_with_the_suggestion_kept_apart_from_the_catalogue(self):
        result = await self.call("plan_decorating", {"feel": "I want to decorate my house in a cozy cottage style"})
        self.assertEqual(result["status"], "ok")
        self.assertIn("cozy", result["read_as"]["moods"])
        self.assertIn("not a catalogue fact", result["read_as"]["note"])
        first = result["sets"][0]
        self.assertEqual(first["set"], "Hearthside")
        self.assertIn({"basis": "material", "detail": "6 of 6 pieces are wood"}, first["suggested_because"])
        self.assertEqual(first["catalogue"]["materials"][0], "wood (6)")
        # The lamp is a reward with a buy value but no shop listing, so it has no price and no guessed currency.
        self.assertEqual(first["catalogue"]["shop_prices_total"], {"Dough": 2350})
        self.assertEqual(first["catalogue"]["pieces_without_shop_price"], 1)
        self.assertNotIn("Steel Loft", [row["set"] for row in result["sets"]])
        armchair = next(p for p in result["pieces"] if p["name"] == "Wicker Armchair")
        self.assertEqual(armchair["prices"], [{"shop": "Loomix Mart: Trendy Picks", "price": 700, "currency": "Footprint",
                                               "restocks": "Daily rotation"}])
        self.assertTrue(armchair["suggested_because"])
        self.assertIn("suggestion", result["coverage"])

    async def test_place_kind_size_and_budget_are_respected(self):
        garden = await self.call("plan_decorating", {"feel": "cozy", "place": "garden"})
        hearth = garden["sets"][0]
        self.assertEqual(hearth["fitting_pieces"], 4)
        self.assertIn({"basis": "place", "detail": "4 of 6 pieces suit a garden"}, hearth["suggested_because"])
        self.assertTrue(all(p["suits"] in ("garden", "either") for p in garden["pieces"]))

        beds = await self.call("plan_decorating", {"feel": "modern", "kinds": ["bed"]})
        self.assertEqual(beds["sets"], [])
        self.assertEqual([p["name"] for p in beds["pieces"]], ["Hearthside Bed"])
        self.assertEqual(beds["pieces"][0]["suggested_because"], [{"basis": "your words", "detail": "its name has “bed”"}])
        plain = await self.call("plan_decorating", {"feel": "pink", "kinds": ["seating"]})
        self.assertIn("nothing in the catalogue ties it to the mood", plain["pieces"][0]["suggested_because"][0]["detail"])
        kinds = {"Seating": {"Seating", "Stuhl"}, "Lighting": {"Lighting"}, "Racks & Shelves": {"Racks & Shelves"},
                 "Street Decor": {"Street Decor", "Straßendeko"}}
        for said, kind in (("sofa", "Seating"), ("lamps", "Lighting"), ("bookshelf", "Racks & Shelves"), ("Stuhl", "Seating"),
                           ("Deko", "Street Decor")):
            self.assertEqual(decorating.typed(said, kinds), {kind})
        self.assertEqual(decorating.typed("tree", kinds), set())
        unknown = await self.call("plan_decorating", {"feel": "cozy", "kinds": ["fountain"]})
        self.assertEqual(unknown["kinds_not_found"]["said"], ["fountain"])
        self.assertIn("Water Features", unknown["kinds_not_found"]["known_kinds"])

    async def test_every_piece_the_player_names_gets_an_answer(self):
        result = await self.call("plan_decorating", {"feel": "green", "kinds": ["reading chair", "bookshelf", "lantern", "tree", "pond"]})
        # "tree" is not Street Decor, and "pond" is no kind but a piece's name.
        self.assertEqual(result["kinds_not_found"]["said"], ["tree"])
        self.assertEqual([p["name"] for p in result["pieces"][:4]],
                         ["Wicker Armchair", "Steel Loft Shelf", "Mossy Stone Lantern", "Garden Pond"])
        self.assertIn({"basis": "your words", "detail": "its name has “pond”"}, result["pieces"][3]["suggested_because"])

        room = await self.call("plan_decorating", {"feel": "cozy", "place": "room", "kinds": ["chair", "pond"]})
        self.assertEqual(room["nothing_fits_for"]["said"], ["pond"])
        self.assertIn({"basis": "kind", "detail": "includes Hearthside Chair"}, room["sets"][0]["suggested_because"])

    async def test_size_and_budget_limit_one_look(self):
        small = await self.call("plan_decorating", {"set_name": "Hearthside", "max_size": "1x1"})
        self.assertEqual({row["name"] for row in small["left_out"]},
                         {"Hearthside Bed", "Hearthside Table", "Hearthside Rug", "Hearthside Garden Bench"})
        budget = await self.call("plan_decorating", {"set_name": "hearthside", "budget": {"amount": 1000, "currency": "dough"}})
        covered = budget["within_budget"]
        self.assertEqual(covered["covers"], ["Hearthside Rug", "Hearthside Chair", "Hearthside Garden Bench"])
        self.assertEqual((covered["spent"], covered["left"]), (950, 50))
        self.assertEqual(covered["beyond_budget"], ["Hearthside Table", "Hearthside Bed"])
        self.assertEqual(covered["not_priced_in_this_currency"], ["Hearthside Lamp"])

    async def test_a_small_budget_starts_with_what_it_can_buy(self):
        words = {"feel": "gray metal, a little brown"}
        self.assertEqual([row["set"] for row in (await self.call("plan_decorating", words))["sets"]], ["Steel Loft", "Hearthside"])
        cheap = await self.call("plan_decorating", {**words, "budget": {"amount": 360, "currency": "Dough"}})
        self.assertEqual([(row["set"], row["budget_covers"]["pieces"]) for row in cheap["sets"]], [("Hearthside", 1), ("Steel Loft", 0)])
        # Broke and no mood yet: still name pieces, only ones with a price they can pay.
        for budget, expected in (({"amount": 360, "currency": "Dough"}, ["Mossy Stone Lantern"]),
                                 ({"amount": 800, "currency": "Footprint"}, ["Wicker Armchair"])):
            result = await self.call("plan_decorating", {"budget": budget})
            self.assertEqual([row["name"] for row in result["pieces"]], expected)

    async def test_saying_what_they_have_shrinks_the_look_to_what_is_missing(self):
        result = await self.call("plan_decorating", {"set_name": "Hearthside",
                                                     "have": ["Hearthside Bed", "hearthside chair", "Lamp", "Steel Loft Sofa"]})
        self.assertEqual(result["missing"], 4)
        self.assertEqual(result["have"], ["Hearthside Bed", "Hearthside Chair"])
        self.assertEqual(result["have_outside_this_look"], ["Steel Loft Sofa"])
        unclear, = result["unclear_names"]
        self.assertEqual(unclear["said"], "Lamp")
        self.assertEqual({c["name"] for c in unclear["candidates"]}, {"Hearthside Lamp", "Steel Loft Lamp"})
        self.assertEqual(result["missing_shop_prices_total"], {"Dough": 1150})
        self.assertEqual(result["missing_without_shop_price"], ["Hearthside Lamp"])
        bed = next(p for p in result["pieces"] if p["name"] == "Hearthside Bed")
        self.assertTrue(bed["have"])
        # The temporary half-price offer is shown with the piece but never counted as its price.
        self.assertIn({"shop": "Glenn's Goods: Temporary half-price offers", "price": 450, "currency": "Dough",
                       "temporary": True, "restocks": "Daily rotation"}, bed["prices"])
        lamp = next(p for p in result["pieces"] if p["name"] == "Hearthside Lamp")
        self.assertNotIn("prices", lamp)
        self.assertTrue(lamp["craftable"])
        self.assertEqual(result["look_draft"]["have"], ["furniture.1", "furniture.2"])
        self.assertNotIn("home_rating", result)

    async def test_a_look_adds_up_the_materials_of_the_craftable_pieces_still_missing(self):
        look = await decorating.decorate(pieces=["Hearthside Lamp", "Hearthside Chair"], language="deu")
        rows = {row["name"]: row for row in look["pieces"]}
        self.assertEqual(rows["Hearthside Lamp"]["craft_from"], ["6 Holz", "1 Glow Bug"])
        self.assertNotIn("craft_from", rows["Hearthside Chair"])
        cost = look["missing_crafting_materials"]
        self.assertEqual((cost["pieces"], [(row["name"], row["quantity"]) for row in cost["total"]]),
                         (1, [("Holz", 6), ("Glow Bug", 1)]))
        # Only whole public tables are read, so the player's look stays private.
        self.assertTrue(all(set(params) == {"langs"} for _, params in self.catalogue.calls))
        self.catalogue.calls.clear()
        owned = await decorating.decorate(pieces=["Hearthside Lamp"], have=["Hearthside Lamp"])
        self.assertNotIn("missing_crafting_materials", owned)
        self.assertNotIn("/recipe", [path for path, _ in self.catalogue.calls])
        with patch.object(sys.modules[__name__], "DESIGNS", []):
            unknown = await decorating.decorate(pieces=["Hearthside Lamp"])
        self.assertEqual(unknown["materials_not_listed"], ["Hearthside Lamp"])

    async def test_home_rating_comes_only_when_asked_and_leaves_style_uncounted(self):
        result = await self.call("plan_decorating", {"pieces": ["Hearthside Bed", "Hearthside Chair", "Hearthside Table",
                                                                "Hearthside Rug", "Steel Loft Sofa"], "home_rating": True})
        rating = {row["criterion"]: row for row in result["home_rating"]["criteria"]}
        self.assertEqual(rating["Pieces from one set"], {"criterion": "Pieces from one set", "this_look": 4, "points": 20,
                                                         "most": 80, "next": {"needs": 6, "points": 50}})
        self.assertEqual(rating["Variety of sets"], {"criterion": "Variety of sets", "this_look": 2, "points": 0,
                                                     "most": 85, "next": {"needs": 3, "points": 20}})
        self.assertEqual(rating["Matching material"]["points"], 30)
        self.assertNotIn("Matching style", rating)
        self.assertTrue(any("style" in line for line in result["home_rating"]["not_counted"]))
        rules = await self.call("plan_decorating", {"feel": "Wie bekomme ich mehr Sterne?", "home_rating": True})
        self.assertEqual(rules["status"], "rating_rules")
        criteria = {row["criterion"]: row for row in rules["home_rating"]["criteria"]}
        self.assertEqual((criteria["Matching style"]["cap"], criteria["Matching style"]["tiers"][0]["points"]), (120, 30))
        self.assertEqual(rules["home_rating"]["star_levels"], [{"level": "Decor ★2", "needs": 350, "unlocks": "Bigger houses"}])
        self.assertEqual([(row["house"], row["home_rating"], row["cost"][0]["quantity"]) for row in rules["home_rating"]["houses"]],
                         [("Fern Cabin", 0, 1200), ("Cloud Villa", 1350, 150000)])
        ideas = await self.call("plan_decorating", {"feel": "cozy", "home_rating": True})
        self.assertEqual(ideas["home_rating"]["criteria"], rules["home_rating"]["criteria"])

    async def test_a_better_rating_never_suggests_or_counts_garden_pieces(self):
        rated = await self.call("plan_decorating", {"feel": "cozy", "home_rating": True})
        self.assertTrue(rated["pieces"])
        self.assertTrue(all(p["suits"] != "garden" for p in rated["pieces"]))
        look = await self.call("plan_decorating", {"pieces": ["Hearthside Bed", "Garden Pond"], "home_rating": True})
        self.assertEqual(look["home_rating"]["garden_pieces_not_counted"], 1)
        self.assertEqual({row["criterion"]: row["this_look"] for row in look["home_rating"]["criteria"]}["Pieces from one set"], 1)

    async def test_the_players_words_work_in_another_language_and_stay_off_the_source(self):
        result = await self.call("plan_decorating", {"feel": "Mein Zimmer soll wie die Kaminecke aussehen", "language": "deu"})
        self.assertEqual(result["sets"][0]["set"], "Kaminecke")
        self.assertIn({"basis": "named", "detail": "you named this set"}, result["sets"][0]["suggested_because"])
        look = await self.call("plan_decorating", {"set_name": "Kaminecke", "have": ["Kaminbett"], "language": "deu"})
        self.assertEqual(look["have"], ["Kaminbett"])
        sent = json.dumps(self.catalogue.calls, ensure_ascii=False)
        for private in ("Zimmer", "Kaminecke", "Kaminbett", "cozy"):
            self.assertNotIn(private, sent)
        self.assertEqual({path for path, _ in self.catalogue.calls},
                         {"/furniture", "/datasets/shops", "/datasets/furniture-sets", "/recipe", "/forage", "/critter"})

    async def test_words_it_cannot_read_ask_for_more_instead_of_guessing(self):
        result = await self.call("plan_decorating", {"feel": "something nice"})
        self.assertEqual(result["status"], "tell_me_more")
        self.assertIn("cozy", result["known_moods"])
        unclear = await self.call("plan_decorating", {"set_name": "Loft"})
        self.assertEqual(unclear["status"], "ok")
        self.assertEqual(unclear["look"]["set"], "Steel Loft")
        missing = await self.call("plan_decorating", {"set_name": "Castle"})
        self.assertEqual(missing["status"], "set_not_found")

    async def test_a_chosen_look_is_kept_with_the_goals_and_picked_up_again(self):
        first = await self.call("plan_decorating", {"feel": "cozy cottage", "set_name": "Hearthside", "have": ["Hearthside Bed"],
                                                    "place": "room"})
        draft = first["look_draft"]
        self.assertEqual(draft["set"], "Hearthside")
        await self.call("save_goal", {"id": "cozy-bedroom", "title": "Cozy bedroom", "look": draft})
        found = await self.call("list_goals", {"query": "cottage"})
        self.assertEqual([goal["id"] for goal in found["goals"]], ["cozy-bedroom"])
        self.assertEqual(found["goals"][0]["look"]["pieces"], draft["pieces"])

        again = await self.call("plan_decorating", {"goal_id": "cozy-bedroom", "have": ["Hearthside Chair"]})
        self.assertEqual(again["goal_id"], "cozy-bedroom")
        self.assertEqual(again["your_words"], "cozy cottage")
        self.assertEqual(again["have"], ["Hearthside Bed", "Hearthside Chair"])
        self.assertEqual({row["name"] for row in again["left_out"]}, {"Hearthside Garden Bench"})
        await self.call("edit_goal", {"id": "cozy-bedroom", "changes": {"look": again["look_draft"]}})
        saved = Journal(Path(self.state.name) / "companion.sqlite3").list_goals()[0]
        self.assertEqual(saved["look"]["have"], ["furniture.1", "furniture.2"])
        self.assertEqual(saved["title"], "Cozy bedroom")

        await self.call("save_goal", {"id": "cozy-bedroom", "title": "Cozier bedroom"})
        self.assertIn("look", Journal(Path(self.state.name) / "companion.sqlite3").list_goals()[0])
        none = await self.call("plan_decorating", {"goal_id": "no-such-goal"})
        self.assertEqual(none["status"], "not_found")
        await self.call("edit_goal", {"id": "cozy-bedroom", "changes": {"look": None}})
        self.assertNotIn("look", Journal(Path(self.state.name) / "companion.sqlite3").list_goals()[0])


class KeptLooks(unittest.TestCase):
    def test_a_look_travels_in_a_full_backup_and_leaves_with_its_goal(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            book = Journal(root / "source" / "companion.sqlite3")
            look = decorating.DecoratingLook.model_validate({"feel": "cozy", "set": "Hearthside",
                                                             "pieces": ["furniture.1", "furniture.2"], "have": ["furniture.1"]})
            book.save_goal("plain", "Water the orchard", 3, None, False)
            plain = root / "plain.json"
            export_player(book.path.parent, plain)
            self.assertEqual(json.loads(plain.read_text())["format"], "petit-player-v21")
            book.save_goal("bedroom", "Cozy bedroom", 3, None, False, look=look)
            full = root / "player.json"
            export_player(book.path.parent, full)
            packet = json.loads(full.read_text())
            self.assertEqual(packet["format"], "petit-player-v29")
            restore_player(full, root / "restored")
            restored = Journal(root / "restored" / "companion.sqlite3")
            self.assertEqual(restored.list_goals(), book.list_goals())
            receipt = restored.delete_goal("bedroom")
            restored.undo_goal_deletion("bedroom", receipt["undo_id"])
            self.assertEqual(restored.list_goals(), book.list_goals())
            receipt = restored.delete_goal("bedroom")
            restored.save_goal("bedroom", "Something else", 3, None, False)
            self.assertEqual(restored.undo_goal_deletion("bedroom", receipt["undo_id"])["status"], "not_undoable")
            self.assertNotIn("look", next(g for g in restored.list_goals() if g["id"] == "bedroom"))
            packet["format"] = "petit-player-v28"
            full.write_text(json.dumps(packet))
            with self.assertRaises(ValueError):
                restore_player(full, root / "older")


class FindingItFromTheirWords(unittest.IsolatedAsyncioTestCase):
    async def test_decorating_their_home_reaches_the_tool_in_a_shortened_introduction(self):
        self.assertIn("plan_decorating", server.instructions[:2000])
        self.assertIn('"my house"', server.instructions[:2000])
        tool = next(tool for tool in await server.mcp.list_tools() if tool.name == "plan_decorating")
        for cue in ("my house", "my garden", "cozy cottage", "gemütlich", "庭"):
            self.assertIn(cue, tool.description)
        self.assertTrue(tool.annotations.readOnlyHint)


if __name__ == "__main__":
    unittest.main()
