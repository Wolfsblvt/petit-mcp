"""An islet choice uses the chart, the player's own marks and whole public tables."""

from datetime import UTC, datetime
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server, voyage
from petit_mcp.collection import CollectionEntry
from petit_mcp.museum import ReportedDonation

FIXTURES = Path(__file__).resolve().parents[1] / "products/ios/Tests/PlanetCoreTests/Fixtures"
PLANET = {"uid": "42", "server": "sample"}
DATE = datetime(2026, 3, 1, tzinfo=UTC)
CHART = {"voyage_unlocked": True, "anchors": 1, "dockable_islets": ["Moon Ore Islet", "Pebble Pond Islet"]}


def tables(path, **params):
    if path == "/datasets/calendar":
        return {"status": "ok", "data": {"seasons": [], "market": []}}
    assert set(params) == {"langs"} and params["langs"] in {"eng", "deu,eng"}, params
    if path == "/recipe":
        return {"status": "ok", "data": [
            {"slug": "sample-shelf", "name": {"eng": "Inspo Card: Ember Shelf"}, "materials": [{"item": {"id": "forage.111"}, "qty": 4}]},
            {"slug": "sample-lamp", "name": {"eng": "Lamp"}, "materials": [{"item": {"id": "forage.100"}, "qty": 2}]},
            {"slug": "sample-broth", "name": {"eng": "Broth"}, "dish": {"slots": [
                {"label": {"eng": "Fish"}, "qty": 1, "options": [{"fits": [{"id": "critter.1"}]}]}]}}]}
    if path == "/forage":
        def dropped(key, name, trees):
            return {"id": key, "name": name, "extra": [{"label": {"eng": "Dropped when chopping"}, "value": trees}]}
        return {"status": "ok", "data": [
            dropped("forage.110", {"eng": "Willow Wood", "deu": "Weidenholz"}, {"eng": "Sample Willow 27%", "deu": "Probeweide 27%"}),
            dropped("forage.111", {"eng": "Emberwood"}, {"eng": "Ember Tree 27%"}),
            {"id": "forage.112", "name": {"eng": "Ember Tree"}, "locations": [{"id": "planetoid.tafa"}]}]}
    if path == "/islet":
        return {"status": "ok", "data": [{"kind": "islet", "name": {"eng": "Moon Ore Islet"},
                                         "creatures": [{"id": "critter.3"}]}]}
    fixture = {"/datasets/islets": "sample-voyage-islets", "/datasets/voyage-companions": "sample-voyage-companions",
               "/critter": "sample-outing"}[path]
    data = json.loads((FIXTURES / f"{fixture}.json").read_text())
    return {"status": "ok", "data": data["creatures"] if path == "/critter" else data}


class VoyageChoice(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = self.enterContext(TemporaryDirectory())
        self.enterContext(patch.dict("os.environ", PETIT_STATE_DIR=state))
        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=tables))

    async def ask(self, **report):
        _, answer = await server.mcp.call_tool("plan_starsea_voyage", {"report": report})
        return answer

    def test_h84_remains_a_chart_qualified_voyage_after_snowfall(self):
        data = {
            "sections": [{"id": "season-of-snowfall-h84", "title": "Season of Snowfall - Hexia Zone H84",
                          "english": "Season of Snowfall - Hexia Zone H84"}],
            "entries": [
                {"section": "season-of-snowfall-h84", "fields": {"islet": "Winterglass Islet", "kind": "Ore",
                                                                     "unlock": "From the start", "specialties": [
                                                                         {"ref": "forage.84", "name": "H84 quartz"}]}},
                {"section": "encounters", "fields": {"islet": "Encounter: Lantern Bay",
                                                         "zone": "Season of Snowfall - Hexia Zone H84",
                                                         "neighbor": ["Sample Lantern"]}},
            ],
        }
        report = voyage.Report(destination="Winterglass Islet")
        before = datetime(2026, 12, 10, 21, 59, tzinfo=UTC)
        during = datetime(2027, 1, 1, tzinfo=UTC)
        after = voyage.snowfall.END
        self.assertEqual(voyage._islets(data, report, before)[0]["access"], "season_upcoming")

        for now in (during, after):
            with self.subTest(now=now):
                destinations = voyage._islets(data, report, now)
                self.assertEqual(len(destinations), 1)
                self.assertEqual(destinations[0]["access"], "check_chart")
                self.assertIsNone(destinations[0]["season_ends_at"])
                self.assertEqual(destinations[0]["snowfall_collection_title_ends_at"], after.isoformat())
                checks = voyage._departure(report, 0, destinations[0])
                self.assertIn("check_chart", [check["status"] for check in checks])
                self.assertNotIn("season_ended", [check["status"] for check in checks])
                recommendation = voyage._rank(destinations, report, voyage.Journal([], [], [], []), {}, [],
                                              "eng", [], set())
                self.assertEqual(recommendation["first"]["leads"][0]["name"], "H84 quartz")

        encounter = voyage.Report(destination="Encounter: Lantern Bay")
        for now, expected in ((before, "season_upcoming"), (during, "check_encounter"),
                              (after, "season_ended")):
            with self.subTest(encounter_at=now):
                destinations = voyage._islets(data, encounter, now)
                self.assertEqual(destinations[0]["access"], expected)

    async def test_now_uses_the_reported_game_server(self):
        current = {"game_server": "europe", "planet_hour": 22, "server_time": "2026-12-28T22:15+01:00", "holds_until": "2026-12-29T06:00+01:00"}
        with patch("petit_mcp.catching.server_clock", return_value=current):
            answer = await self.ask(**CHART, planet_hour="now", game_server="europe")
        self.assertEqual(answer["server_clock"], current)
        self.assertEqual(answer["player_report"]["planet_hour"], 22)

    async def test_the_published_season_is_assumed_and_said(self):
        def winter(path, **params):
            if path == "/datasets/calendar":
                return {"status": "ok", "data": {"market": [], "seasons": [
                    {"season": "winter", "start": "2000-01-01T06:00:00", "end": "2100-01-01T05:59:59"}]}}
            return tables(path, **params)

        with patch("petit_mcp.catalogue.fetch", side_effect=winter):
            assumed = await self.ask(**CHART, want=["Blue fin"])
            told = await self.ask(**CHART, want=["Blue fin"], season="summer")
        self.assertEqual(assumed["season"], "winter")
        self.assertIn("assumed", assumed["season_basis"])
        self.assertNotIn("season", assumed["player_report"])
        self.assertIn("Blue fin", " ".join(assumed["warnings"]))
        self.assertNotIn("first", assumed["recommendation"])
        self.assertEqual(told["season_basis"], "requested")
        self.assertEqual([lead["name"] for lead in told["recommendation"]["first"]["leads"]], ["Blue fin"])

    async def test_first_choice_uses_this_planets_marks_and_dated_material_gap(self):
        book = server.journal()
        book.record_collection(CollectionEntry(**PLANET, entry_id="local.blue", name="Blue fin", state="wanted",
                                              category="creatures", observed_at=DATE))
        book.record_museum_donations([ReportedDonation(**PLANET, creature_id="critter.2", name="Gold beetle",
                                                       mark="not_donated", source="player_report", observed_at=DATE)])
        book.save_goal("lamp", "Light the pier", 3, None, False, crafts={"sample-lamp": 2})
        book.record_ingredient("42", "sample", "forage.100", 1, DATE)
        answer = await self.ask(**CHART, planet_hour="tonight", weather="rain", season="summer")
        self.assertEqual(answer["planet"], PLANET)
        self.assertEqual(answer["checks"][0]["status"], "reported_ready")
        first = answer["recommendation"]["first"]
        self.assertEqual(first["islet"], "Pebble Pond Islet")
        self.assertIn("fishing rod", first["bring"])
        blue, gold = first["leads"]
        self.assertEqual(blue["reasons"], ["wanted"])
        self.assertEqual(blue["leaving_after"], "summer")
        self.assertEqual(gold["reasons"], ["not_donated"])
        alternative, = answer["recommendation"]["alternatives"]
        gap = alternative["leads"][0]["material_goals"][0]
        self.assertEqual(gap["unfilled"], 3)
        self.assertEqual(gap["goals"], ["Light the pier"])
        self.assertEqual(datetime.fromisoformat(gap["recorded_counts"][0]["observed_at"]), DATE)
        book.record_ingredient("43", "sample", "forage.100", 0, DATE)
        ambiguous = await self.ask(**CHART)
        self.assertEqual(ambiguous["planet_choice"]["status"], "choose_planet")
        self.assertFalse(ambiguous["recommendation"]["first"]["leads"])

    async def test_no_planet_localized_request_changes_with_chart_and_conditions(self):
        _, answer = await server.mcp.call_tool("plan_starsea_voyage", {"language": "deu", "report": {
            "want": ["Blauflosse"], "dockable_islets": ["Kieselteich"], "anchors": 1}})
        first = answer["recommendation"]["first"]
        self.assertEqual(first["islet"], "Kieselteich")
        self.assertEqual(first["leads"][0]["check"], ["in-game hour", "season", "weather"])
        self.assertEqual(answer["checks"][0]["status"], "check_voyage_unlock")
        self.assertEqual(answer["reference"]["source"], "Miracle Parade")
        for change in ({"planet_hour": 12}, {"weather": "dry"}, {"season": "winter"},
                       {"dockable_islets": []}, {"dockable_islets": ["Moon Ore Islet"]}):
            with self.subTest(change=change):
                blocked = await self.ask(**{**CHART, "want": ["Blue fin"], **change})
                self.assertNotIn("first", blocked["recommendation"])
                self.assertNotIn("reported_ready", [row["status"] for row in blocked["checks"]])

    async def test_dish_without_a_count_is_a_bag_check_and_explicit_material_wins(self):
        dish = await self.ask(**CHART, craft="Broth")
        lead, = dish["recommendation"]["first"]["leads"]
        self.assertEqual(lead["reasons"], ["check_bag"])
        self.assertEqual(lead["material_goals"][0]["recorded_counts"], [])
        pick = await self.ask(**CHART, craft="Broth", want=["Sample Quartz"])
        self.assertEqual(pick["recommendation"]["first"]["islet"], "Moon Ore Islet")
        self.assertEqual(pick["recommendation"]["first"]["leads"][0]["reasons"], ["requested"])

    async def test_no_chart_still_returns_a_conditional_choice_and_never_promises_a_find(self):
        answer = await self.ask()
        self.assertEqual(answer["recommendation"]["first"]["access"], "check_chart")
        self.assertIn("check_chart", [row["status"] for row in answer["checks"]])
        self.assertIn("leads", answer["coverage"])
        self.assertIn("unknown", answer["coverage"])
        self.assertIn(len(answer["recommendation"]["alternatives"]), (1, 2))
        self.assertIn("plan_starsea_voyage", server.instructions[:2000])
        tool, = [tool for tool in await server.mcp.list_tools() if tool.name == "plan_starsea_voyage"]
        self.assertTrue(tool.annotations.readOnlyHint)
        self.assertIn("islet", tool.description)
        self.assertIn("tonight", tool.description)

    async def test_wood_leads_to_the_islet_with_its_tree(self):
        _, answer = await server.mcp.call_tool("plan_starsea_voyage", {"language": "deu", "report": {"want": ["Weidenholz"]}})
        first = answer["recommendation"]["first"]
        self.assertEqual(first["islet"], "Monderzinsel")
        self.assertEqual(first["leads"][0]["chop"], "Probeweide")
        self.assertIn("mattock", first["bring"])
        self.assertEqual(answer["warnings"], [])
        named = await self.ask(destination="Willow Wood")
        self.assertEqual(named["recommendation"]["first"]["islet"], "Moon Ore Islet")
        unlisted = await self.ask(want=["Emberwood"])
        self.assertNotIn("first", unlisted["recommendation"])
        self.assertIn("Emberwood drops when you chop Ember Tree 27%. The catalogue places these trees in the Taffeh galaxy.", unlisted["warnings"][0])
        self.assertEqual(len(unlisted["warnings"]), 1)
        for galaxy, hint in (("Taffeh", "at home"), ("Hexia", "friends’ planets")):
            _, answer = await server.mcp.call_tool("plan_starsea_voyage", {"galaxy": galaxy, "report": {"want": ["Emberwood"]}})
            self.assertIn(hint, answer["warnings"][0])
            self.assertIn("this question", answer["galaxy_basis"])
        shelf = await self.ask(craft="ember shelf")
        self.assertIn("Emberwood drops when you chop", shelf["warnings"][0])
        self.assertEqual(len(shelf["warnings"]), 1)
