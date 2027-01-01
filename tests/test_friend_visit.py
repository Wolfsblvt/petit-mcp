"""A friend's visit and what is special about a planet, through both MCP servers with synthetic journals."""

from datetime import UTC, datetime, timedelta
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import community_pages, galaxy, pages, server
from petit_mcp.community import CommunityJournal, READ
from petit_mcp.ingredients import PlanetRole
from petit_mcp.visits import GiftReports
import test_community
from test_catch_and_give import CREATURES, extra
from test_personal_answers import call
from test_spare_and_catch_up import ROLE, STAMP, TABLES

VISIT, SPECIAL = "plan_friend_visit", "find_what_is_special"
PUBLIC = {
    **TABLES,
    "/furniture": [], "/clothing": [], "/item": [], "/critter": CREATURES,
    "/datasets/calendar": {"seasons": [], "market": []},
    "/search-index": [{"id": "forage.50000", "name": "Unkraut", "kind": "forage"},
                      {"id": "forage.9", "name": "Veilchen", "kind": "forage"}],
    "/forage": [
        {"id": "forage.3", "kind": "forage", "name": {"eng": "Wheat", "deu": "Weizen"}, "sellPrice": {"value": 12},
         "extra": extra(Crop="Wheat", Grown_from="Seed")},
        {"id": "forage.5", "kind": "forage", "name": {"eng": "Ore", "deu": "Erz"}, "sellPrice": {"value": 40}},
        {"id": "forage.9", "kind": "forage", "name": {"eng": "Violet", "deu": "Veilchen"}, "extra": extra(Type="Flower")},
        {"id": "forage.50000", "kind": "forage", "name": {"eng": "Wildgrass", "deu": "Unkraut"}},
        {"id": "forage.30050", "kind": "forage", "name": {"eng": "Broken Seashell", "deu": "Zerbrochene Muschel"}},
    ],
}


class JournalFixture(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": state}))
        self.requests = []

        async def public(path, **params):
            self.requests.append((path, params))
            data = PUBLIC[path]
            return {"status": "ok", "source": "fixture", "data": [dict(row) for row in data] if isinstance(data, list) else data}

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=public))
        self.book = server.journal()

    def count(self, counts):
        self.book.record_bag_counts(**ROLE, counts=counts, observed_at=datetime.fromisoformat(STAMP))

    async def page(self, words, *, planet=ROLE, **fields):
        entry = str(uuid4())
        await call("remember_journal_page", {"entry_id": entry, "player_text": words, "planet": planet, **fields})
        return entry

    async def test_friend_visit_now_uses_the_named_server_clock(self):
        current = {"game_server": "europe", "planet_hour": 12, "server_time": "2026-12-28T12:15+01:00", "holds_until": "2026-12-28T18:00+01:00"}
        with patch("petit_mcp.catching.server_clock", return_value=current):
            answer = await call(VISIT, {"part": "visiting", "planet_hour": "now", "game_server": "europe"})
        self.assertEqual(answer["server_clock"], current)


class SpecialThings(JournalFixture):
    async def test_the_players_own_places_come_before_a_profile_number(self):
        roster = {"status": "observed", "observed_at": STAMP, "unnamed_rows": 0,
                  "entries": [{"name": "Vale", "favor_level": 6}, {"name": "Other", "favor_level": 2}]}
        self.book.remember({"role": ROLE, "source": "fixture", "observed_at": STAMP, "facts": {"neighbors": roster}})

        numbers = await call(SPECIAL, {})
        self.assertEqual(numbers["status"], "readings_only")
        self.assertIn("Ask what they love", numbers["action"])
        self.assertEqual((numbers["readings"][0]["names"], numbers["readings"][0]["favor_level"]), (["Vale"], 6))
        self.assertIn("2025-01-02", numbers["readings"][0]["observed_at"])

        await self.page("Lanterns and snow.", title="First lanterns", place="Old Dock", happened_at="2025-01-01T10:00:00Z")
        await self.page("Now with a bench.", title="A bench", place="old dock", happened_at="2025-02-01T10:00:00Z")
        await self.page("The whole hill turned blue.", title="Blue hill")
        await self.page("Another planet's garden.", planet=None, title="Elsewhere", place="Garden")
        await call("save_goal", {"id": "path", "title": "Stone path", "done": True})
        found = await call(SPECIAL, {})

        self.assertEqual(found["status"], "remembered")
        self.assertNotIn("action", found)
        self.assertEqual([(row["kind"], row["name"]) for row in found["treasures"]],
                         [("place", "old dock"), ("page", "Blue hill"), ("goal", "Stone path"), ("place", "Garden")])
        dock = found["treasures"][0]
        self.assertEqual((dock["pages"], dock["memory"]["player_words"]), (2, "Now with a bench."))
        self.assertTrue(dock["since"]["date"].startswith("2025-01-01"))
        self.assertEqual(found["treasures"][3]["journal"], "personal")
        self.assertEqual(self.requests, [])

    async def test_private_pages_stay_out_and_a_correction_replaces_the_words(self):
        hidden = await self.page("My secret spot.", title="Hidden", place="Secret cove")
        pages.set_recall(self.book, PlanetRole(**ROLE), hidden, False)
        kept = await self.page("Pink roses.", title="Roses", place="Rose arch")
        await call("correct_journal_page", {"entry_id": kept, "player_correction": "They are peonies.", "planet": ROLE})
        for name in (SPECIAL, VISIT):
            answer = str(await call(name, {}))
            self.assertIn("They are peonies.", answer)
            for private in ("Pink roses", "secret", "Secret cove", hidden):
                self.assertNotIn(private, answer)

    async def test_nothing_saved_asks_instead_of_inventing(self):
        answer = await call(SPECIAL, {})
        self.assertEqual((answer["status"], answer["treasures"], answer["readings"]), ("nothing_saved", [], []))
        self.assertIn("Ask what they love", answer["action"])
        visit = await call(VISIT, {})
        self.assertEqual(visit["show"], [])
        self.assertIn("Which corner", visit["ask"])
        self.assertEqual(visit["gift"]["status"], "check_counts")

    async def test_a_counted_bag_is_named_without_being_judged(self):
        self.assertNotIn("bag", await call(SPECIAL, {"planet": ROLE}))
        self.count({"forage.3": 5, "forage.5": 1})
        answer = await call(SPECIAL, {})
        self.assertEqual((answer["status"], answer["bag"]["counted_items"]), ("nothing_saved", 2))
        self.assertTrue(answer["bag"]["last_counted_at"].startswith("2025-01-02"))
        self.assertIn("review_bag_space", answer["bag"]["note"])

    async def test_a_later_reading_from_a_wrong_clock_is_not_used(self):
        later = (datetime.now(UTC) + timedelta(days=1)).isoformat()
        self.book.remember({"role": ROLE, "source": "fixture", "observed_at": later, "facts": {"neighbors": {
            "status": "observed", "observed_at": later, "unnamed_rows": 0, "entries": [{"name": "Vale", "favor_level": 6}]}}})
        self.assertEqual((await call(SPECIAL, {}))["status"], "nothing_saved")


class FriendVisits(JournalFixture):
    async def test_hosting_offers_only_what_plans_and_wanted_finds_leave_over(self):
        self.count({"crop.1": 9, "forage.5": 2, "forage.9": 1, "critter.3": 2, "critter.4": 1,
                    "forage.50000": 11, "forage.30050": 5})
        await call("save_goal", {"id": "pie", "title": "Private picnic", "crafts": {"berry-pie": 2}})
        await call("record_collection_entry", {**ROLE, "entry_id": "critter.4", "name": "Summer Carp", "state": "wanted",
                                               "category": "creatures"})
        await self.page("Snow on the roof.", title="Snow", place="Bakery corner")
        answer = await call(VISIT, {"season": "winter", "galaxy": "Hexia", "keep_in_bag": {"critter.3": 1}})

        self.assertEqual({row["name"]: row["spare"] for row in answer["offer"]}, {"Ore": 2, "Berry": 5, "River Minnow": 1})
        self.assertEqual(answer["flowers"][0]["name"], "Violet")
        self.assertEqual({row["name"]: row["quantity"] for row in answer["kept_for_plans"]},
                         {"Berry": 4, "River Minnow": 1, "Summer Carp": 1})
        self.assertEqual((answer["gift"]["status"], answer["gift"]["boxes"]), ("materials_ready", 2))
        self.assertEqual(answer["show"][0]["name"], "Bakery corner")
        self.assertIn("this question", answer["catch_together"]["galaxy_basis"])
        self.assertIn("The friend's own needs are unknown", answer["catch_together"]["note"])
        said = str(answer["steps"])
        for fact in ("Star Code", "Trading Rack", "Glenn's Goods", "water your flowers", "Agree what they may gather", "permission"):
            self.assertIn(fact, said)
        sent = str(self.requests)
        for private in ("picnic", "Snow", "Bakery", ROLE["uid"]):
            self.assertNotIn(private, sent)
        self.assertTrue(all(set(params) <= {"langs", "lang"} for _, params in self.requests))

    async def test_visiting_brings_a_gift_and_only_crops_for_the_friends_market(self):
        self.count({"forage.3": 8, "forage.5": 4, "forage.50000": 2})
        answer = await call(VISIT, {"part": "visiting", "language": "de", "season": "winter",
                                    "said_counts": [{"name": "Unkraut", "quantity": 4}, {"name": "Veilchen", "quantity": 3}]})
        self.assertEqual([(row["name"], row["kind"]) for row in answer["offer"]], [("Weizen", "crop")])
        self.assertIn("denselben Server", answer["same_server"])
        self.assertEqual([(row["name"], row["spare"]) for row in answer["flowers"]], [("Veilchen", 3)])
        gift = answer["gift"]
        self.assertEqual(gift["status"], "short")
        self.assertEqual([(row["name"], row["needed"], row["spare"]) for row in gift["materials"]],
                         [("Unkraut", 5, 4), ("Zerbrochene Muschel", 2, None)])
        self.assertNotIn("boxes", gift)
        self.assertNotIn("show", answer)
        self.assertIn("friend's galaxy is unknown", answer["catch_together"]["galaxy_basis"])
        self.assertIn("Höhe unbekannt", str(answer["steps"]))
        visiting = str(answer["steps"])
        for fact in ("Gieße die Blumen", "Rucksack", "Vereinbart", "Handelsregal", "Glenn’s Goods",
                     "Freundschafts-Überraschungspaket", "zufällig", "Geschenketisch", "Willkommensgeschenk-Ständer",
                     "Geschenkpapier für Nachbarn"):
            self.assertIn(fact, visiting)
        hosting = str((await call(VISIT, {"language": "de", "season": "winter"}))["steps"])
        for fact in ("deine Blumen gießen", "Werkzeugfreigabe", "Handelsregal", "Geschenketisch", "zufällig"):
            self.assertIn(fact, hosting)
        self.assertIn("https://gamenavi.net/petit-planet/guides/friendship-surprise-box/", answer["sources"])
        self.assertIn("https://petitplanet-guide.com/friend-gifts/", answer["sources"])
        self.assertFalse(answer["said_counts"]["saved"])
        saved = {row["item_id"]: row["quantity"] for row in self.book.ingredient_counts(**ROLE)}
        self.assertEqual(saved, {"forage.3": 8, "forage.5": 4, "forage.50000": 2})

    async def test_hosting_uses_the_saved_galaxy_and_a_visit_does_not(self):
        self.book.tell_planet(**ROLE, name=None, galaxy="Hexia")
        host = await call(VISIT, {"season": "winter"})
        self.assertIn("saved from you", host["catch_together"]["galaxy_basis"])
        self.assertEqual(host["catch_together"]["regions"], ["Hexia"])
        away = await call(VISIT, {"part": "visiting", "season": "winter", "galaxy": "Taffeh"})
        self.assertEqual(away["catch_together"]["regions"], ["Taffeh"])

    async def test_a_missing_table_is_named_and_the_steps_still_help(self):
        self.count({"crop.1": 3})
        with patch.dict(PUBLIC, {"/critter": None}):
            answer = await call(VISIT, {})
        self.assertIn("critter", answer["incomplete"])
        self.assertNotIn("catch_together", answer)
        self.assertEqual(answer["offer"][0]["name"], "Berry")
        self.assertTrue(answer["steps"])

    async def test_hosted_answers_stay_in_each_players_workspace(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)
        page = {"entry_id": str(uuid4()), "title": "Lanterns", "place": "Lake dock", "recorded_at": STAMP, "happened_at": None,
                "player_text": "We watched the lanterns.", "agent_note": "", "correction": None, "image_format": None, "recall": True}

        async def records(conn, owner, scope):
            return [page] if owner[1] == "one" and scope != "personal" else []

        async def counts(journal, player, uid, server):
            return [{"item_id": "crop.1", "quantity": 5, "observed_at": STAMP}] if player == "one" else []

        class Connection:
            async def __aenter__(self):
                return self

            async def __aexit__(self, *_):
                return None

        with (patch.object(community_pages, "records", records), patch.object(CommunityJournal, "connect", lambda _: Connection()),
              patch.object(CommunityJournal, "ingredient_counts", counts),
              patch.object(CommunityJournal, "home", return_value=galaxy.Home()),
              patch.object(CommunityJournal, "list", return_value=[]),
              patch.object(CommunityJournal, "roster", return_value={}),
              patch.object(CommunityJournal, "recipe_planning_evidence", return_value={}),
              patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})),
              patch.object(CommunityJournal, "collection_entries", return_value={"entries": []}),
              patch.object(CommunityJournal, "list_museum_donations", return_value={"entries": []})):
            async with hosted.running():
                async def ask(player, name, **arguments):
                    result = await hosted.call(hosted.token(player, READ), name, {"planet": ROLE, **arguments})
                    self.assertFalse(result["isError"], result)
                    return result["structuredContent"]

                self.assertEqual((await ask("one", SPECIAL))["treasures"][0]["name"], "Lake dock")
                self.assertEqual((await ask("two", SPECIAL))["status"], "nothing_saved")
                mine, other = await ask("one", VISIT), await ask("two", VISIT)
                self.assertEqual((mine["show"][0]["name"], mine["offer"][0]["spare"]), ("Lake dock", 5))
                self.assertNotIn("Lake dock", str(other))
                self.assertNotIn("offer", other)


if __name__ == "__main__":
    unittest.main()
