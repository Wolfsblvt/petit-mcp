"""What can I catch, and who would like this? Synthetic catalogue and journals only."""

import json
from datetime import UTC, datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import catching, gift_finder, hunting, server, starting
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal

SECRET = "SECRET descriptive answer"
PLANET = {"uid": "77", "server": "fixture"}


def extra(**facts):
    return [{"label": {"eng": label.replace("_", " ")}, "value": {"eng": value}} for label, value in facts.items()]


def creature(number, name, category, habitat, window=None, german=None, **notes):
    return {"id": f"critter.{number}", "slug": name.lower().replace(" ", "-"), "kind": "critter", "name": {"eng": name, **(
            {"deu": german} if german else {})}, "category": category, "habitat": habitat,
            "description": {"eng": SECRET}, "spawn": [window] if window is not None else [],
            "extra": extra(Shadow_size=notes.get("size", "Medium"), Islets="Fixture Islet", Exhibit="Fixture Gallery")}


def biome(*regions):
    return [{"id": f"planetoid.{region}", "kind": "planetoid"} for region in regions]


CREATURES = [
    creature(1, "Frost Trout", "fish", "InlandRiver", {"biomes": biome("tafa"), "seasons": ["winter"]}, german="Frostforelle"),
    creature(2, "Winter Eel", "fish", "Sea", {"biomes": biome("hexia", "tafa"), "seasons": ["winter", "spring"],
                                              "hours": [[20, 24]]}),
    creature(3, "River Minnow", "fish", "InlandRiver", {"biomes": biome("hexia")}),
    creature(4, "Summer Carp", "fish", "InlandRiver", {"biomes": biome("hexia"), "seasons": ["summer"]}),
    creature(5, "Snow Beetle", "bug", "Trees", {"biomes": biome("hexia"), "seasons": ["winter"], "weather": ["snow"]}),
    creature(6, "Tide Crab", "critter", "IntertidalZone", {"biomes": biome("starsea"), "seasons": ["winter"], "weather": ["rain"]}),
    creature(7, "Odd Carp", "fish", "Sea", {"biomes": biome("hexia"), "seasons": "winter"}),
]
NEIGHBOR_TABLE = [
    {"id": "neighbor.1", "slug": "aster", "kind": "neighbor", "name": {"eng": "Aster", "deu": "Astra"},
     "lovedGifts": [{"id": "crop.10"}], "likedGifts": [], "dislikedGifts": [],
     "likedTags": {"value": ["color:red"]}, "dislikedTags": {"value": ["plant:pepper"]}},
    {"id": "neighbor.2", "slug": "brook", "kind": "neighbor", "name": {"eng": "Brook"}, "lovedGifts": [], "likedGifts": [],
     "dislikedGifts": [], "likedTags": {"value": ["plant:berry"]}, "dislikedTags": {"value": ["color:red"]}},
    {"id": "neighbor.3", "slug": "cove", "kind": "neighbor", "name": {"eng": "Cove"}, "lovedGifts": [], "likedGifts": [],
     "dislikedGifts": [{"id": "crop.10"}], "likedTags": {"value": None}, "dislikedTags": {"value": None}},
    {"id": "neighbor.4", "slug": "dawn", "kind": "neighbor", "name": {"eng": "Dawn"}, "lovedGifts": [], "likedGifts": [],
     "dislikedGifts": [], "likedTags": {"value": None}, "dislikedTags": {"value": None}},
    {"id": "neighbor.5", "slug": "elm", "kind": "neighbor", "name": {"eng": "Elm"}, "lovedGifts": [], "likedGifts": [],
     "dislikedGifts": [], "likedTags": {"value": ["color:blue"]}, "dislikedTags": {"value": None}},
    {"id": "neighbor.6", "slug": "fern", "kind": "neighbor", "role": "npc", "name": {"eng": "Fern the shopkeeper"},
     "lovedGifts": [], "likedGifts": [], "dislikedGifts": [], "likedTags": {"value": None}, "dislikedTags": {"value": None}},
]
BERRY = {"id": "crop.10", "slug": "sample-berry", "kind": "crop", "name": {"eng": "Sample Berry", "deu": "Probebeere"},
         "countsAs": [{"key": "berry", "name": {"eng": "Berry"}}, {"key": "red-fruit", "name": {"eng": "Red Fruit"}},
                      {"key": "fruit", "name": {"eng": "Fruit"}}], "extra": []}
INDEX = {"eng": [{"id": "crop.10", "kind": "crop", "slug": "sample-berry", "name": "Sample Berry"},
                 {"id": "crop.11", "kind": "crop", "slug": "sample-berry-seeds", "name": "Sample Berry Seeds"},
                 {"id": "critter.1", "kind": "critter", "slug": "frost-trout", "name": "Frost Trout"}],
         "deu": [{"id": "crop.10", "kind": "crop", "slug": "sample-berry", "name": "Probebeere"}]}


class Catalogue:
    """A public catalogue that records exactly what the companion asked it."""

    def __init__(self):
        self.calls = []
        self.tables = {}
        self.calendar = {"seasons": [], "market": []}

    async def fetch(self, path, **params):
        self.calls.append((path, params))
        if path == "/datasets/calendar":
            return {"status": "ok", "source": "fixture", "data": self.calendar}
        data = {"/critter": CREATURES, "/neighbor": NEIGHBOR_TABLE, "/crop": [BERRY],
                "/search-index": INDEX.get(params.get("lang"), []), **self.tables}.get(path)
        if data is None:
            raise AssertionError(path)
        return {"status": "ok", "source": "fixture", "observed_at": "2026-12-01T00:00:00Z", "data": list(data)}


class FixtureJournal(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.state = TemporaryDirectory()
        self.addCleanup(self.state.cleanup)
        environment = patch.dict("os.environ", {"PETIT_STATE_DIR": self.state.name})
        environment.start()
        self.addCleanup(environment.stop)
        self.book = Journal(Path(self.state.name) / "companion.sqlite3")
        self.catalogue = Catalogue()
        patcher = patch("petit_mcp.catalogue.fetch", side_effect=self.catalogue.fetch)
        patcher.start()
        self.addCleanup(patcher.stop)

    async def call(self, name, arguments):
        result = await server.mcp.call_tool(name, arguments)
        return result[1] if isinstance(result, tuple) else result

    def public_requests(self):
        """Everything the catalogue was ever sent: paths and parameters."""
        return json.dumps(self.catalogue.calls)


class WhatCanICatch(FixtureJournal):
    async def test_latest_exact_name_saved_preference_and_one_trip(self):
        uid = "42"
        planet = {"uid": uid, "server": "os_euro"}
        def reading(day, label):
            self.book.remember({"role": planet, "source": "Fixture", "observed_at": f"2026-03-0{day}T12:00:00Z",
                                "facts": {"profile": {"galaxy": label}}})

        args = {"kind": "fish", "season": "winter", "same_spot": True}
        reading(1, "禾夏")
        first = await self.call("find_what_to_catch", args)
        self.assertIn("latest reading", first["galaxy_basis"])
        self.assertTrue(all(spot["regions"] == ["Hexia"] for spot in first["spots"]))
        self.assertIn("Frost Trout", first["other_galaxy"])
        self.assertNotIn("Winter Eel", first["other_galaxy"])
        reading(2, "Hexia Gardens")
        unknown = await self.call("find_what_to_catch", args)
        self.assertIn("Tell me", unknown["galaxy_basis"])
        self.assertIn("Taffeh", str(unknown["spots"]))

        await self.call("remember_my_planet", {"planet": {"uid": uid, "game_server": "europe", "galaxy": "Taffeh"}})
        reading(3, "Hexia")
        local = await self.call("find_what_to_catch", {"season": "winter", "limit": 1})
        self.assertIn("saved from you", local["galaxy_basis"])
        self.assertEqual(local["asked"]["region"], "tafa")
        self.assertIn("River Minnow", local["other_galaxy"])
        self.assertEqual(local["next_offset"], 1)
        visit = await self.call("find_what_to_catch", {**args, "galaxy": "Hexia"})
        self.assertIn("this question", visit["galaxy_basis"])
        islet = await self.call("find_what_to_catch", {"region": "starsea", "season": "winter"})
        self.assertIn("Tide Crab", str(islet["creatures"]))
        self.assertNotIn("galaxy_basis", islet)
        self.assertEqual(self.book.told_planets()[0]["galaxy"], "Taffeh")
        self.assertNotIn(uid, self.public_requests())

    async def test_one_spot_counts_needed_kinds_across_the_table_before_paging(self):
        self.catalogue.calendar["seasons"] = [
            {"start": "2000-01-01T06:00:00", "end": "2100-01-01T05:59:59", "season": "winter"}]
        night = {"biomes": biome("hexia", "tafa"), "seasons": ["winter"], "hours": [[18, 6]], "weather": ["rain"]}
        late = {**night, "biomes": biome("tafa"), "hours": [[20, 3]], "weather": ["rain", "snow"]}
        rows = [
            creature(10, "Blue", "fish", "Sea", night, german="Blau"),
            creature(11, "Gold", "fish", "Sea", late, german="Gold"),
            creature(12, "Unmarked", "fish", "Sea", late),
            creature(13, "River", "fish", "InlandRiver", night),
            creature(14, "No sky", "fish", "Sea", {**late, "weather": ["fog"]}),
            creature(15, "Boundary", "fish", "Sea", {**late, "hours": [[22, 6]]}),
            creature(16, "Summer", "fish", "Sea", {**late, "seasons": ["summer"]}),
            {**creature(17, "Split", "fish", "Sea"),
             "spawn": [{**late, "hours": [[6, 18]]}, {**late, "seasons": ["summer"]}]},
        ]
        rows[0]["spawn"].append(night)
        self.catalogue.tables["/critter"] = rows
        for key in (10, 13, 14, 15, 17):
            await self.call("record_collection_entry", {**PLANET, "entry_id": f"critter.{key}", "name": f"Private {key}",
                                                       "state": "wanted", "category": "creatures"})
        await self.call("record_collection_entry", {**PLANET, "entry_id": "critter.11", "name": "Gold",
                                                   "state": "discovered", "category": "creatures"})
        await self.call("record_museum_donations", {"entries": [{**PLANET, "creature_id": "critter.11", "name": "Gold",
                                                                "mark": "not_donated", "source": "player_report"}]})
        args = {"kind": "fish", "planet_hour": "tonight", "same_spot": True, "language": "de"}
        answer = await self.call("find_what_to_catch", {**args, "planet": PLANET})
        self.assertIn("assumed", answer["season_basis"])
        self.assertEqual(answer["asked"]["season"], "winter")
        best, *alternatives = answer["spots"]
        self.assertEqual((best["habitat"], best["regions"], best["weather"]), ("Sea", ["Taffeh"], "rain"))
        self.assertEqual((best["first_hour"], best["last_hour"]), (21, 2))
        self.assertEqual((best["needed_count"], best["unknown_count"]), (2, 1))
        self.assertEqual(best["needed"], ["Blau", "Gold"])
        self.assertEqual(best["leaving_when_changed"]["Blau"], ["weather", "hours", "season"])
        self.assertNotIn("weather", best["leaving_when_changed"]["Gold"])
        self.assertTrue(alternatives)
        self.assertEqual(answer["check_only"]["needed"], 2)
        self.assertEqual(answer["check_only"]["names"], ["Boundary", "No sky"])
        self.assertNotIn("Split", str(answer))
        self.assertNotIn("Summer", str(answer))
        self.assertNotIn("Private", self.public_requests())
        self.assertEqual(self.catalogue.calls, [("/datasets/calendar", {}), ("/critter", {"langs": "deu,eng"})])
        public = await self.call("find_what_to_catch", {**args, "season": "year", "limit": 1})
        self.assertEqual(public["ranked_by"], "unknown")
        self.assertEqual(public["spots"][0]["unknown_count"], 3)
        self.assertEqual(public["spots"][0]["next_offset"], 1)
        self.assertEqual(public["spots"][0]["needed_count"], 0)
        self.assertEqual(self.catalogue.calls[-1], ("/critter", {"langs": "deu,eng"}))

    async def test_a_condition_the_catalogue_does_not_list_is_no_limit(self):
        self.catalogue.calendar["seasons"] = [
            {"start": "2100-01-01T06:00:00", "end": "2100-02-01T05:59:59", "season": "winter"}]
        every = {"biomes": biome("hexia", "tafa", "starsea")}
        self.catalogue.tables["/critter"] = [
            creature(20, "Always", "fish", "Sea", every),
            creature(21, "Nights", "fish", "Sea", {**every, "hours": [[18, 6]]}),
            creature(22, "Days", "fish", "Sea", {**every, "hours": [[6, 18]]}),
            creature(23, "Drizzle", "fish", "Sea", {**every, "weather": ["rain"]}),
            creature(24, "Lakeside", "fish", "Lowlake", {"biomes": biome("tafa")}),
            creature(25, "Faraway", "fish", "Sea", {"biomes": biome("starsea")}),
            creature(26, "Garbled", "fish", "Sea", {**every, "hours": "late"}),
        ]
        ask = {"same_spot": True, "kind": "fish"}
        answer = await self.call("find_what_to_catch", {**ask, "planet_hour": "tonight"})
        self.assertIn("unavailable", answer["season_basis"])
        best, lake = answer["spots"]
        self.assertEqual((best["habitat"], best["regions"], best["weather"]), ("Sea", ["Hexia", "Taffeh"], "any"))
        self.assertEqual((best["first_hour"], best["last_hour"], best["unknown"]), (19, 5, ["Nights", "Always"]))
        self.assertEqual(best["also_when"], {"rain": ["Drizzle"]})
        self.assertEqual(lake["unknown"], ["Lakeside"])
        self.assertEqual(answer["check_only"]["names"], ["Garbled"])
        self.assertEqual(answer["only_on_starsea_islets"]["names"], ["Faraway"])

        whole = (await self.call("find_what_to_catch", ask))["spots"]
        self.assertEqual({name for spot in whole for name in spot["unknown"]}, {"Always", "Nights", "Days", "Lakeside"})
        islets = await self.call("find_what_to_catch", {**ask, "region": "starsea"})
        self.assertIn("Faraway", islets["spots"][0]["unknown"])
        self.assertIn("own list", islets["islets"])

    async def test_places_keep_the_names_the_game_gives_them(self):
        row = creature(30, "Peak", "fish", "Highlake", {"biomes": biome("hexia", "tafa", "starsea")})
        row["extra"] = [{"label": {"eng": "Habitat", "deu": "Lebensraum"}, "value": {"eng": "Highland lake", "deu": "Gebirgssee"}}]
        self.catalogue.tables["/critter"] = [row, creature(31, "Spray", "fish", "Falldown", {"biomes": biome("hexia")})]
        ask = {"kind": "fish", "season": "winter"}
        for language, lake in (("deu", "Gebirgssee"), ("eng", "Highland lake")):
            answer = await self.call("find_what_to_catch", {**ask, "language": language})
            self.assertEqual({r["name"]: r["habitat"] for r in answer["creatures"]}, {"Peak": lake, "Spray": "Waterfall"})
            spots = (await self.call("find_what_to_catch", {**ask, "language": language, "same_spot": True}))["spots"]
            self.assertEqual({spot["habitat"] for spot in spots}, {lake, "Waterfall"})
        asked = await self.call("find_what_to_catch", {**ask, "habitat": "highland lake"})
        self.assertEqual([r["name"] for r in asked["creatures"]], ["Peak"])

    async def test_winter_fish_show_where_and_what_only_comes_in_winter(self):
        answer = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter"})
        names = [row["name"] for row in answer["creatures"]]
        self.assertEqual(names, ["Frost Trout", "Winter Eel", "River Minnow", "Odd Carp"])
        trout, eel, minnow, odd = answer["creatures"]
        self.assertEqual((trout["fit"], trout["only_in_asked_season"]), ("listed", True))
        self.assertEqual((eel["fit"], eel.get("only_in_asked_season")), ("listed", None))
        self.assertEqual(minnow["fit"], "open")
        self.assertEqual((odd["fit"], odd["unconfirmed_conditions"]), ("unconfirmed", ["season"]))
        self.assertEqual(trout["windows"][0]["regions"], ["Taffeh"])
        self.assertEqual(trout["habitat"], "Inland river")
        self.assertEqual(trout["clues"]["islets"], "Fixture Islet")
        self.assertEqual((answer["matching"], answer["only_in_asked_season"]), (4, 1))
        self.assertEqual(answer["by_fit"], {"listed": 2, "open": 1, "unconfirmed": 1})
        self.assertNotIn("Summer Carp", names)
        self.assertNotIn("you", trout)

    async def test_best_paid_fish_come_first_and_an_uncertain_listing_stays_last(self):
        priced = [{**row, "sellPrice": {"value": price}, "extra": [*row["extra"], *extra(Sell_price_by_stars=f"★ {price}")]}
                  for row, price in zip(CREATURES[:3], (35, 90, 60), strict=True)]
        with patch.dict(self.catalogue.tables, {"/critter": [*priced, {**CREATURES[6], "sellPrice": {"value": 500}}]}):
            answer = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "best_paid_first": True})
        self.assertEqual([(row["name"], row["sell_price"]) for row in answer["creatures"]],
                         [("Winter Eel", 90), ("River Minnow", 60), ("Frost Trout", 35), ("Odd Carp", 500)])
        self.assertEqual(answer["creatures"][0]["sell_price_by_stars"], "★ 90")

    async def test_hour_weather_region_and_kind_narrow_the_list(self):
        night = await self.call("find_what_to_catch", {"season": "winter", "planet_hour": 22, "region": "hexia"})
        listed = [row["name"] for row in night["creatures"] if row["fit"] == "listed"]
        self.assertEqual(listed, ["Winter Eel", "Snow Beetle", "River Minnow"])
        self.assertNotIn("Frost Trout", [row["name"] for row in night["creatures"]])
        tonight = await self.call("find_what_to_catch", {"season": "winter", "planet_hour": "tonight", "region": "hexia"})
        self.assertEqual(tonight["creatures"], night["creatures"])
        # What only comes out at night leads the creatures that are around at any hour.
        self.assertEqual([row["name"] for row in night["creatures"] if "only_at_asked_time" in row], ["Winter Eel"])
        late = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "planet_hour": 12})
        self.assertEqual([row["name"] for row in late["creatures"]], ["Frost Trout", "River Minnow", "Odd Carp"])
        snowing = await self.call("find_what_to_catch", {"kind": "insects", "weather": "snow"})
        self.assertEqual([row["name"] for row in snowing["creatures"]], ["Snow Beetle"])
        shore = await self.call("find_what_to_catch", {"kind": "shore", "weather": "dry"})
        self.assertEqual(shore["creatures"], [])
        by_river = await self.call("find_what_to_catch", {"habitat": "river", "season": "summer"})
        self.assertEqual([row["name"] for row in by_river["creatures"]][:1], ["Summer Carp"])

    async def test_names_arrive_in_the_players_language(self):
        answer = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "language": "german"})
        self.assertEqual(answer["creatures"][0]["name"], "Frostforelle")
        self.assertEqual(self.catalogue.calls[0], ("/critter", {"langs": "deu,eng"}))

    async def test_a_planet_tells_what_is_theirs_from_what_is_new_and_leaves_the_rest_unknown(self):
        planet = PlanetRole(**PLANET)
        await self.call("record_collection_entry", {**PLANET, "entry_id": "critter.1", "name": "Frost Trout",
                                                    "state": "discovered", "category": "creatures"})
        await self.call("record_collection_entry", {**PLANET, "entry_id": "local.eel", "name": "winter eel",
                                                    "state": "wanted", "category": "creatures"})
        await self.call("record_collection_entry", {**PLANET, "entry_id": "local.lost", "name": "Unlisted Fin",
                                                    "state": "wanted", "category": "creatures"})
        await self.call("record_museum_donations", {"entries": [{**PLANET, "creature_id": "critter.3", "name": "River Minnow",
                                                                  "mark": "donated", "source": "player_report"}]})
        answer = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "planet": PLANET})
        status = {row["name"]: row["you"]["status"] for row in answer["creatures"]}
        self.assertEqual(status, {"Winter Eel": "new_to_you", "Odd Carp": "unknown", "Frost Trout": "discovered",
                                  "River Minnow": "donated"})
        self.assertEqual([row["name"] for row in answer["creatures"]][:2], ["Winter Eel", "Frost Trout"])
        self.assertEqual(answer["you_have"], {"new_to_you": 1, "unknown": 1, "discovered": 1, "donated": 1})
        self.assertEqual(answer["unmatched_creature_notes"], 1)
        self.assertEqual(answer["role"], planet.model_dump())
        fresh = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "planet": PLANET,
                                                       "skip_ones_i_have": True})
        self.assertEqual([row["name"] for row in fresh["creatures"]], ["Winter Eel", "Odd Carp"])
        self.assertEqual(fresh["listed_without_ones_you_have"], 2)
        other = await self.call("find_what_to_catch", {"kind": "fish", "planet": {"uid": "78", "server": "fixture"}})
        self.assertEqual({row["you"]["status"] for row in other["creatures"]}, {"unknown"})

    async def test_nothing_private_reaches_the_source_and_no_answer_is_given_away(self):
        server.save_goal(id="mystery", title="The thing in the river", note="hint river small rain 22 PRIVATE-CLUE")
        await self.call("record_collection_entry", {**PLANET, "entry_id": "local.x", "name": "Private Nickname",
                                                    "state": "wanted", "category": "creatures"})
        answer = await self.call("find_what_to_catch", {"season": "winter", "planet": PLANET})
        self.assertEqual(self.catalogue.calls, [("/critter", {"langs": "eng"})])
        for private in ("Private Nickname", "PRIVATE-CLUE", PLANET["uid"], "mystery"):
            self.assertNotIn(private, self.public_requests())
        for private in ("Private Nickname", "PRIVATE-CLUE", "mystery"):
            self.assertNotIn(private, json.dumps(answer))
        self.assertNotIn(SECRET, json.dumps(answer))
        self.assertNotIn("description", json.dumps(answer))
        self.assertIn("narrow_creature_sighting", answer["coverage"])

    async def test_a_sighting_is_not_a_catch_question(self):
        tools = {tool.name: tool for tool in await server.mcp.list_tools()}
        asked = set(tools["find_what_to_catch"].inputSchema["properties"])
        self.assertFalse(asked & {"shadow_size", "query", "reveal_names", "biome"})
        self.assertIn("narrow_creature_sighting", tools["find_what_to_catch"].description)
        hinted = await self.call("narrow_creature_sighting", {"habitat": "InlandRiver", "season": "winter"})
        self.assertNotIn("creatures", hinted)
        self.assertNotIn("candidates", hinted)

    async def test_now_uses_the_named_server_and_keeps_changeovers_uncertain(self):
        rows = [{**CREATURES[0], "spawn": [{**CREATURES[0]["spawn"][0], "hours": [[6, 18]]}]}, *CREATURES[1:]]
        table_patch = patch.dict(self.catalogue.tables, {"/critter": rows})
        table_patch.start()
        self.addCleanup(table_patch.stop)
        noon = catching.current_server_hour("europe", datetime.fromisoformat("2026-12-28T11:15:00+00:00"))
        night = catching.current_server_hour("os_euro", datetime.fromisoformat("2026-12-28T21:15:00+00:00"))
        boundary = catching.current_server_hour("europe", datetime.fromisoformat("2026-12-28T17:00:00+00:00"))
        self.assertEqual((noon["planet_hour"], noon["server_time"], noon["valid_until"]), (12, "12:15", "2026-12-28 13:00"))
        self.assertEqual((night["planet_hour"], night["server_time"]), (22, "22:15"))
        self.assertEqual((boundary["planet_hour"], boundary["server_time"]), (18, "18:00"))
        self.assertIsNone(catching.current_server_hour(None, datetime.fromisoformat("2026-12-28T17:00:00+00:00")))

        with patch("petit_mcp.catching.current_server_hour", return_value=noon):
            day_answer = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "game_server": "europe"})
        self.assertEqual(day_answer["current_game_hour"], noon)
        self.assertEqual(day_answer["asked"]["planet_hour"], 12)
        self.assertIn("Frost Trout", [row["name"] for row in day_answer["creatures"]])
        self.assertNotIn("Winter Eel", [row["name"] for row in day_answer["creatures"]])

        with patch("petit_mcp.catching.current_server_hour", return_value=night):
            night_answer = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "planet_hour": "now",
                                                                    "game_server": "europe"})
        self.assertEqual(night_answer["current_game_hour"], night)
        self.assertEqual(night_answer["asked"]["planet_hour"], 22)
        self.assertIn("Winter Eel", [row["name"] for row in night_answer["creatures"]])
        self.assertNotIn("Frost Trout", [row["name"] for row in night_answer["creatures"]])

        with patch("petit_mcp.catching.current_server_hour", return_value=boundary):
            boundary_answer = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "planet_hour": "now",
                                                                        "game_server": "europe"})
        self.assertEqual(boundary_answer["asked"]["planet_hour"], 18)
        self.assertIn("unconfirmed", {row["fit"] for row in boundary_answer["creatures"]})

        unknown = await self.call("find_what_to_catch", {"kind": "fish", "season": "winter", "planet_hour": "now"})
        self.assertEqual(unknown["status"], "needs_game_server")
        self.assertIn("Which game server", unknown["message"])

        with patch("petit_mcp.catching.current_server_hour", return_value=noon):
            outing = await self.call("plan_creature_outing", {"uid": "77", "server": "europe", "planet_hour": "now"})
        self.assertEqual(outing["current_game_hour"], noon)

    async def test_marks_are_unknown_when_the_catalogue_cannot_name_a_creature(self):
        answer = await catching.catchable(None, None, None, None, None, None, "eng", collection=[
            {"entry_id": "local.a", "name": "Winter Eel", "category": "creatures", "state": "discovered"},
            {"entry_id": "local.b", "name": "winter eel", "category": "creatures", "state": "wanted"}], donations=[])
        self.assertNotIn("unmatched_creature_notes", answer)
        self.assertEqual({row["name"]: row["you"]["status"] for row in answer["creatures"] if row["name"] == "Winter Eel"},
                         {"Winter Eel": "discovered"})
        duplicate = [{**creature(9, "Twin", "fish", "Sea")}, {**creature(10, "Twin", "fish", "Sea")}]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": duplicate}):
            twins = await catching.catchable(None, None, None, "year", None, None, "eng", collection=[
                {"entry_id": "local.t", "name": "Twin", "category": "creatures", "state": "discovered"}], donations=[])
        self.assertEqual(twins["unmatched_creature_notes"], 1)
        self.assertEqual({row["you"]["status"] for row in twins["creatures"]}, {"unknown"})


class ItJustStartedRaining(FixtureJournal):
    """A passing chance must not end at an empty wanted list."""

    def setUp(self):
        super().setUp()
        self.catalogue.calendar["seasons"] = [{"start": "2000-01-01T06:00:00", "end": "2100-01-01T05:59:59", "season": "winter"}]

    async def outing(self, **report):
        suggestions = [{"action": "Finish the path"}]
        page = {"entries": [], "next_offset": None}
        report = hunting.Outing(**report)
        self.assertTrue(hunting.wants_nothing(page, report))
        await hunting.include(suggestions, page, report, "eng")
        return suggestions, await catching.open_hunt(suggestions, report, "eng", [], [])

    async def test_rain_leads_with_what_only_comes_out_in_rain(self):
        suggestions, found = await self.outing(weather="rain")
        self.assertEqual([row["action"] for row in suggestions], ["Look for Tide Crab.", "Finish the path"])
        self.assertIn("only in this weather", suggestions[0]["reason"])
        self.assertEqual(found["open_hunt"]["asked"]["season"], "winter")
        self.assertEqual(found["open_hunt"]["creatures"][0]["you"], {"status": "unknown"})

    async def test_the_first_move_names_a_rain_creature_the_planet_still_needs(self):
        server.remember_my_planet(starting.ToldPlanet(uid="100000042", game_server="europe"))
        answer = await self.call("what_should_i_do_next", {"creature_outing": {"weather": "rain"}})
        self.assertEqual(answer["recommendations"][0]["action"], "Look for Tide Crab.")
        self.assertEqual(answer["outing_plan"]["open_hunt"]["more"], "find_what_to_catch")

    async def test_without_a_reported_condition_the_player_still_chooses(self):
        suggestions, found = await self.outing()
        self.assertEqual(found, {})
        self.assertIn("wanted list", suggestions[-1]["action"])

    async def test_a_search_or_a_later_page_is_not_an_empty_wish_list(self):
        for report in ({"query": "crab"}, {"offset": 25}):
            self.assertFalse(hunting.wants_nothing({"entries": []}, hunting.Outing(weather="rain", **report)))


class WhoWouldLikeThis(FixtureJournal):
    def roster(self, *names):
        when = (datetime.now(UTC) - timedelta(days=1)).isoformat()
        self.book.remember({"role": PLANET, "source": "Fixture Planet Card", "observed_at": when, "facts": {"neighbors": {
            "entries": [{"name": name, "favor_level": level} for name, level in names]}}})

    async def test_an_item_shows_who_loves_likes_or_dislikes_it_and_why(self):
        answer = await self.call("find_who_likes_item", {"item": "sample berries"})
        self.assertEqual(answer["item"]["id"], "crop.10")
        lines = {row["name"]: row for row in answer["neighbors"]}
        self.assertEqual([row["name"] for row in answer["neighbors"]], ["Aster", "Brook", "Cove"])
        self.assertEqual(lines["Aster"]["reaction"], "loved")
        self.assertEqual([(row["basis"], row.get("tag")) for row in lines["Aster"]["why"]],
                         [("listed_loved", None), ("liked_trait", "color:red")])
        self.assertEqual(lines["Aster"]["why"][1]["item_is"], "counts as Red Fruit")
        self.assertEqual(lines["Brook"]["reaction"], "mixed")
        self.assertEqual({row["basis"] for row in lines["Brook"]["why"]}, {"liked_trait", "disliked_trait"})
        self.assertEqual((lines["Cove"]["reaction"], lines["Cove"]["why"]), ("disliked", [{"basis": "listed_disliked"}]))
        self.assertEqual(answer["no_listed_reaction"], ["Elm"])
        self.assertEqual(answer["no_preferences_published"], ["Dawn"])
        self.assertNotIn("Fern the shopkeeper", str(answer))
        self.assertIn("Give planet", answer["next"])
        self.assertNotIn("on_your_planet", answer)
        self.assertEqual({tag["tag"] for tag in answer["item"]["traits"]}, {"color:red", "plant:berry", "plant:red-fruit", "plant:fruit"})

    async def test_a_gift_round_without_residents_starts_from_the_counted_bag(self):
        def count(item_id, quantity):
            return {"item_id": item_id, "quantity": quantity, "observed_at": "2026-12-01T10:00:00+00:00"}
        found = await gift_finder.bag_ideas([count("crop.10", 5), count("crop.11", 2)], "deu", {"crop.10": 2})
        self.assertEqual(found["ideas_from_bag"], [{"item_id": "crop.10", "name": "Probebeere", "spare": 3,
                                                    "counted_at": "2026-12-01T10:00:00+00:00", "loved_by": ["Astra"]}])
        self.assertIn("ask which", found["action"])
        self.assertEqual(await gift_finder.bag_ideas([count("crop.10", 5)], "eng", {"crop.10": 5}), {})
        self.assertFalse([call for call in self.catalogue.calls if "crop.10" in str(call)])

    async def test_the_planets_neighbors_come_first_with_favor_and_todays_reported_gifts(self):
        self.roster(("Elm", 2), ("Cove", 7), ("Aster", 4), ("Visitor", 1))
        now = datetime.now(UTC)
        await self.call("record_neighbor_visit", {**PLANET, "name": "Cove", "gift": "Anything",
                                                  "visited_at": (now - timedelta(hours=1)).isoformat()})
        clock = {"next_reset_at": (now + timedelta(hours=6)).isoformat()}
        answer = await self.call("find_who_likes_item", {"item": "Sample Berry", "planet": PLANET, "clock": clock})
        here = answer["on_your_planet"]
        self.assertEqual([row["name"] for row in here], ["Aster", "Cove", "Elm"])
        aster, cove, elm = here
        self.assertEqual((aster["favor_level"], aster["gift_today"]["status"]), (4, "none_reported"))
        self.assertEqual((cove["favor_level"], cove["reaction"], cove["gift_today"]["status"]), (7, "disliked", "reported"))
        self.assertEqual((elm["reaction"], elm["why"], elm["favor_level"], elm["preferences_published"]), ("unknown", [], 2, True))
        self.assertEqual([row["name"] for row in answer["neighbors"]], ["Brook"])
        self.assertEqual(answer["roster"]["names_not_matched"], ["Visitor"])
        self.assertIn("gift_reset", answer)
        unclocked = await self.call("find_who_likes_item", {"item": "Sample Berry", "planet": PLANET})
        self.assertNotIn("gift_today", unclocked["on_your_planet"][0])

    async def test_a_planet_without_a_roster_still_answers_and_says_what_is_missing(self):
        answer = await self.call("find_who_likes_item", {"item": "Sample Berry", "planet": PLANET})
        self.assertEqual(answer["on_your_planet"], [])
        self.assertEqual(answer["roster"]["status"], "no_neighbor_observation")
        self.assertEqual([row["name"] for row in answer["neighbors"]], ["Aster", "Brook", "Cove"])

    async def test_the_players_words_work_in_another_language_and_stay_off_the_source(self):
        self.roster(("Astra", 3))
        answer = await self.call("find_who_likes_item", {"item": "Probebeeren", "language": "ger", "planet": PLANET})
        self.assertEqual(answer["item"]["name"], "Probebeere")
        self.assertEqual(answer["on_your_planet"][0]["name"], "Astra")
        for private in ("Probebeeren", "Astra", PLANET["uid"]):
            self.assertNotIn(private, self.public_requests())
        self.assertEqual({path for path, _ in self.catalogue.calls}, {"/neighbor", "/search-index", "/crop"})

    async def test_an_unclear_item_is_asked_about_not_guessed(self):
        answer = await self.call("find_who_likes_item", {"item": "berry"})
        self.assertEqual(answer["status"], "choose_item")
        self.assertEqual({row["id"] for row in answer["candidates"]}, {"crop.10", "crop.11"})
        gone = await self.call("find_who_likes_item", {"item": "Unheard Gadget"})
        self.assertEqual(gone["status"], "item_not_found")

    def test_singular_forms_and_labels(self):
        self.assertEqual(gift_finder.singular_forms("strawberries")[0], "strawberry")
        self.assertIn("tomato", gift_finder.singular_forms("tomatoes"))
        self.assertEqual(gift_finder.tag_label("ingredient:contains-fruit"), "contains fruit")

    def test_furniture_clothing_and_dishes_are_compared_on_what_the_catalogue_lists(self):
        chair = {"id": "furniture.1", "kind": "furniture", "colors": {"value": ["color:red", "color:white"]},
                 "materials": {"value": ["material:wood"]}, "subType": {"value": "furniture:seating"},
                 "leafType": {"value": "furniture:desk"}}
        self.assertEqual(set(gift_finder.item_tags(chair)), {"color:red", "color:white", "material:wood",
                                                              "furniture:seating", "furniture:desk"})
        dish = {"id": "recipe.1", "kind": "recipe", "extra": extra(Dish_type="Grilled Dish · Simple",
                                                                    Ingredients="Fruit + Fish (Rare) + Tomato")}
        self.assertEqual(set(gift_finder.item_tags(dish)), {"dish:grilled-dish", "ingredient:contains-fruit",
                                                             "ingredient:contains-tomato"})
        named = {"id": "recipe.2", "kind": "recipe", "extra": extra(Ingredients="Milk + Wheat + Strawberry")}
        self.assertEqual(gift_finder.item_tags(named), {})
        self.assertEqual(gift_finder.item_tags({"id": "critter.1", "kind": "critter", "category": "fish"}),
                         {"creature:aquatic-creature": "its kind of creature"})


class FindingThemFromTheirWords(unittest.IsolatedAsyncioTestCase):
    async def test_both_questions_reach_their_tool_in_a_shortened_introduction(self):
        # A client was observed passing on only the first 4,000 characters.
        opening = server.instructions[:4000]
        self.assertIn("find_what_to_catch", opening[:2000])
        self.assertIn("same_spot", opening[:2000])
        tools = {tool.name: tool for tool in await server.mcp.list_tools()}
        for tool in ("find_what_to_catch", "find_who_likes_item", "narrow_creature_sighting"):
            with self.subTest(tool=tool):
                self.assertIn(tool, opening)
                self.assertIn(tool, tools)
        for tool, cues in (("find_what_to_catch", ("fish in winter", "Fluss angeln", "fehlenden Fische", "same_spot")),
                           ("find_who_likes_item", ("give my strawberries to", "Erdbeeren"))):
            for cue in cues:
                self.assertIn(cue, tools[tool].description)
        for tool in ("find_what_to_catch", "find_who_likes_item"):
            self.assertTrue(tools[tool].annotations.readOnlyHint)


if __name__ == "__main__":
    unittest.main()
