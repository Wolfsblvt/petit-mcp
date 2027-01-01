"""Verify that cached reference data and provider backoff survive repeated agent calls."""

import asyncio
from datetime import UTC, date, datetime
import json
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import httpx
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from petit_mcp import catalogue, server


class CatalogueTraffic(unittest.IsolatedAsyncioTestCase):
    async def test_msafiri_pack_and_actual_reward_collection_questions_use_the_bundled_guide(self):
        with patch.object(catalogue, "fetch", side_effect=AssertionError("bundled answer should stay offline")):
            answers = []
            for query, language in [
                ("What should I pack for Msafiri’s expedition tonight?", "eng"),
                ("Where do I collect the rewards from Msafiri's expedition?", "eng"),
                ("Wo hole ich die Belohnungen von Msafiris Expedition ab?", "deu"),
            ]:
                with self.subTest(query=query):
                    _, answer = await server.mcp.call_tool("search_game_guides", {"query": query, "language": language})
                    passage, = answer["passages"]
                    self.assertEqual(passage["language"], language)
                    self.assertEqual(answer["source"], "Bundled community guide")
                    answers.append(passage["excerpt"])

        self.assertIn("ordinary foods", answers[0])
        self.assertIn("PuffPost Box", answers[1])
        self.assertIn("December 16, 2026", answers[1])
        self.assertIn("Luftbriefkasten", answers[2])
        self.assertIn("16. Dezember 2026", answers[2])

    async def test_mcp_guide_tool_returns_bundled_tree_card_answer_without_public_requests(self):
        with patch.object(catalogue, "fetch", side_effect=AssertionError("offline guide requested network")):
            found = await server.search_game_guides("Which tree for Art Studio cards?", language="eng")
        self.assertEqual(found["status"], "ok")
        self.assertEqual(found["source"], "Bundled community guide")
        self.assertIn("Mango or Avocado", found["passages"][0]["excerpt"])
        self.assertIn("Taffeh", found["passages"][0]["excerpt"])

    async def test_cooking_pot_questions_return_the_first_day_dinner_guide_offline(self):
        with patch.object(catalogue, "fetch", side_effect=AssertionError("offline guide requested network")):
            answers = [
                await server.search_game_guides("How do I get a cooking pot?", language="eng"),
                await server.search_game_guides("Wie bekomme ich einen Kochtopf?", language="deu"),
            ]

        english, german = (answer["passages"][0] for answer in answers)
        self.assertEqual([answer["language"] for answer in (english, german)], ["eng", "deu"])
        self.assertEqual(answers[0]["source"], "Bundled community guide")
        self.assertIn("First-Day Dinner", english["excerpt"])
        self.assertIn("two mushrooms", english["excerpt"])
        self.assertIn("Talk to Mobai", english["excerpt"])
        self.assertIn("Gemeinsames Essen am ersten Tag", german["excerpt"])
        self.assertIn("zwei Pilze", german["excerpt"])
        self.assertIn("Sprich danach mit Mobai", german["excerpt"])
        self.assertEqual(english["url"], german["url"])

    async def test_ordinary_recipe_request_stays_outside_cooking_pot_unlock_guide(self):
        with patch.object(catalogue, "fetch", return_value={"status": "ok", "data": {"chunks": []}}):
            answer = await server.search_game_guides("What recipe can I make with mushrooms?", language="eng")
        self.assertEqual(answer["passages"], [])

    async def test_voyage_keeps_player_chart_and_crew_separate_from_published_leads(self):
        from petit_mcp.snowfall import END
        from petit_mcp.voyage import Report, plan

        fixtures = Path(__file__).resolve().parents[1] / "products/ios/Tests/PlanetCoreTests/Fixtures"
        def table(path, **params):
            name = path.removeprefix("/datasets/")
            if name == "calendar":
                return {"status": "ok", "data": {"seasons": [], "market": []}}
            filename = "sample-voyage-islets" if name == "islets" else "sample-voyage-companions"
            return {"status": "ok", "data": json.loads((fixtures / f"{filename}.json").read_text(encoding="utf-8"))}

        now = datetime(2027, 1, 8, 1, tzinfo=UTC)
        with patch("petit_mcp.catalogue.fetch", side_effect=table) as fetch:
            short = await plan(Report(voyage_unlocked=True, anchors=1, planned_landings=2, zone="hexia-h83",
                destination="Sample Quartz", dockable_islets=["Moon Ore Islet"], companions=["Nim", "Pip", "Maybe"],
                observed_at=datetime(2027, 1, 8, 0, 50, tzinfo=UTC)), at=now)
            self.assertEqual(short["anchor_budget"], {"reported": 1, "needed": 2, "shortfall": 1, "remaining_if_all_dock": None})
            self.assertEqual([r["islet"] for r in short["destinations"]], ["Moon Ore Islet"])
            self.assertEqual(short["destinations"][0]["access"], "reported_dockable")
            self.assertEqual(short["checks"][0]["status"], "get_anchors")
            self.assertEqual([r["name"] for r in short["crew"]["suggested"]], ["Nim"])
            self.assertEqual(short["crew"]["unmatched_reports"], ["Maybe"])
            for count, expected in [(7, "more_distinct_landings"), (8, "check_chart")]:
                result = await plan(Report(voyage_unlocked=True, anchors=2, zone="hexia-h83",
                    destination="Pebble Pond Islet", distinct_landings=count), at=now)
                self.assertEqual(result["checks"][0]["status"], expected)
            closed = await plan(Report(anchors=2, destination="Sample Lantern",
                dockable_islets=["Encounter: Lantern Bay"]), at=END)
            self.assertEqual(closed["destinations"][0]["access"], "season_ended")
            self.assertEqual({call.args[0] for call in fetch.await_args_list},
                             {"/datasets/islets", "/datasets/voyage-companions", "/datasets/calendar"})
            self.assertTrue(all(call.kwargs in ({}, {"langs": "eng"}) for call in fetch.await_args_list))

    async def test_voyage_anchor_shortfall_respects_the_shop_and_bag_limits(self):
        from petit_mcp import server

        async def voyage(anchors, landings, unlocked=True):
            _, answer = await server.mcp.call_tool("plan_starsea_voyage", {"report": {
                "anchors": anchors, "planned_landings": landings, "voyage_unlocked": unlocked}})
            return answer

        with TemporaryDirectory() as state, patch.dict("os.environ", PETIT_STATE_DIR=state), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
            short = await voyage(1, 5)
            self.assertEqual(short["anchor_budget"]["shortfall"], 4)
            self.assertIn("three per day", short["checks"][0]["action"])
            self.assertIn("more than one day", short["checks"][0]["action"])
            self.assertIn("fewer landings", short["checks"][0]["action"])
            self.assertIn("300 Footprints each", short["checks"][0]["action"])
            first = await voyage(0, 5, unlocked=False)
            self.assertIn("two free", first["checks"][0]["action"])
            self.assertEqual(first["anchor_budget"]["shortfall"], 5)
            split = await voyage(10, 11)
            self.assertIn("another departure", split["checks"][0]["action"])
            invalid = await voyage(11, 1)
            self.assertEqual(invalid["checks"][0]["status"], "check_anchors")
            self.assertIsNone(invalid["anchor_budget"]["remaining_if_all_dock"])
            self.assertIsNone(invalid["anchor_budget"]["shortfall"])
            self.assertEqual(invalid["anchor_budget"]["reported"], 11)

    async def test_redeem_codes_compare_offsets_and_keep_uncertain_reports(self):
        from petit_mcp.redeem_codes import list_codes
        from petit_mcp.server import list_redeem_codes

        fixture = (Path(__file__).resolve().parents[1] /
                   "products/ios/Tests/PlanetCoreTests/Fixtures/sample-redeem-codes.json")
        raw = json.loads(fixture.read_text(encoding="utf-8"))
        earlier = datetime(2026, 3, 11, 23, 59, 59, tzinfo=UTC)
        deadline = datetime(2026, 3, 12, tzinfo=UTC)
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *args, **kwargs: {"status": "ok", "data": raw}) as fetch:
            result = await list_codes(None, False, "eng", at=earlier)
            self.assertEqual([(r["code"], r["status"]) for r in result["entries"]],
                             [("SAMPLEWINDOW", "previously_verified"),
                              ("SAMPLEFUTURE", "unconfirmed"), ("SAMPLEUNKNOWN", "unconfirmed")])
            self.assertEqual(result["entries"][0]["expires_at"], "2026-03-12T08:00:00+08:00")
            self.assertEqual(result["entries"][2]["expiry_evidence"], "unclear")
            after = await list_codes(None, False, "eng", at=deadline)
            self.assertNotIn("SAMPLEWINDOW", [r["code"] for r in after["entries"]])
            exact = await list_codes("samplewindow", False, "eng", at=deadline)
            self.assertEqual(exact["entries"][0]["status"], "expired")
            self.assertIsNone(exact["entries"][0]["redemption_url"])
            all_codes = await list_codes(None, True, "eng", at=deadline)
            self.assertEqual({r["status"] for r in all_codes["entries"]}, {"expired", "fully_claimed", "unconfirmed"})
            found = await list_redeem_codes(" samplelimit ")
            self.assertEqual(found["entries"][0]["status"], "fully_claimed")
            self.assertTrue(all(call.args == ("/datasets/redeem-codes",) and call.kwargs == {"langs": "eng"}
                                for call in fetch.await_args_list))

    async def test_reference_table_search_keeps_named_items_and_searches_locally(self):
        from petit_mcp.server import lookup_game_reference

        index = [{"key": "bond-levels", "title": {"eng": "Bond Levels"}, "intro": {"eng": "Neighbor requirements"}}]
        raw = {"title": {"eng": "Bond Levels"}, "sections": [{"id": "bond-memos", "columns": [
            {"key": "neighbor", "type": "items", "label": {"eng": "Neighbor"}},
            {"key": "level", "type": "number", "label": {"eng": "Reaches Bond level"}},
            {"key": "memo", "type": "text", "label": {"eng": "What to complete"}}], "rows": [
            {"neighbor": [{"ref": "neighbor.1", "name": {"eng": "Sample Friend"}}], "level": 3, "memo": {"eng": "Sample Memo"}},
            {"neighbor": [{"ref": "neighbor.2", "name": {"eng": "Other Friend"}}], "level": 3, "memo": {"eng": "Other Memo"}},
            {"neighbor": [{"ref": "neighbor.1", "name": {"eng": "Sample Friend"}}], "level": 4, "memo": {"eng": "Next Memo"}},
        ]}]}
        def response(path, **params):
            self.assertNotIn("q", params)
            return {"status": "ok", "data": index if path == "/datasets" else raw}
        with patch.object(catalogue, "fetch", side_effect=response) as lookup:
            tables = await lookup_game_reference(query="bond")
            self.assertEqual(tables["entries"][0]["table"], "bond-levels")
            missed = await lookup_game_reference(query="Sample Voucher")
            self.assertEqual((missed["total_matches"], missed["tables"]), (0, {"bond-levels": "Bond Levels"}))
            self.assertIn("rows were not searched", missed["coverage"])
            answer = await lookup_game_reference("bond-levels", "Sample Friend", limit=1)
            self.assertEqual(answer["total_matches"], 2)
            self.assertEqual(answer["next_offset"], 1)
            self.assertEqual(answer["entries"][0]["fields"]["neighbor"], [{"name": "Sample Friend", "ref": "neighbor.1"}])
            self.assertEqual(answer["entries"][0]["fields"]["level"], 3)
            second = await lookup_game_reference("bond-levels", "Sample Friend", limit=1, offset=1)
            self.assertEqual(second["entries"][0]["fields"]["memo"], "Next Memo")
            self.assertIsNone(second["next_offset"])
            self.assertEqual(lookup.await_args_list[2].kwargs, {"langs": "eng"})
            self.assertIn("columns", second["sections"][0])
            nothing = await lookup_game_reference("bond-levels", "Sample Voucher")
            self.assertEqual(nothing["sections"], [{"id": "bond-memos", "title": None}])

    async def test_news_preserves_official_links_and_marks_community_summaries(self):
        from petit_mcp.server import get_game_news

        raw = [{"date": "2026-12-04", "officialId": "123", "officialTitles": {"eng": "Sample event"},
                "category": "event", "summary": {"eng": "Sample community summary"}},
               {"date": "2026-12-05", "officialId": "456", "title": {"eng": "Sample notice"}, "summary": {}},
               {"date": "2026-12-01", "officialId": "789", "title": {"eng": "Previous notice"}}]
        with patch.object(catalogue, "fetch", side_effect=lambda *args, **kwargs: {"status": "ok", "data": raw}) as lookup:
            result = await get_game_news(date(2026, 12, 4))
            lookup.assert_awaited_once_with("/news", limit=8, since="2026-12-04")
            newest, event = result["announcements"]
            self.assertNotIn("community_summary", newest)
            self.assertEqual(event["community_summary"], "Sample community summary")
            self.assertEqual(event["official_url"], "https://planet.hoyoverse.com/en-us/news?detail=123")

    async def test_an_appliance_question_names_its_memo_when_no_guide_does(self):
        from petit_mcp.server import search_game_guides
        with patch.object(catalogue, "fetch", side_effect=lambda *_, **__: {"status": "ok", "data": {"chunks": []}}):
            found = await search_game_guides("How do I unlock the Blender?")
            self.assertNotIn("cookware_unlock", await search_game_guides("ovenbird"))
            visit = await search_game_guides("visit friend different server Europe America")
            self.assertIn("same server", visit["same_server"]["answer"])
            self.assertNotIn("same_server", await search_game_guides("server reset time"))
        self.assertEqual(found["passages"], [])
        self.assertEqual({key: (row["memo_query"], row["talk_to"]) for key, row in found["cookware_unlock"].items()},
                         {"blender": ("More New Kitchen Appliances", "Mobai")})

    async def test_an_appliance_memo_carries_the_title_in_the_players_game(self):
        from petit_mcp.server import search_game_guides
        memo = {"memo": {"eng": "Try Out New Kitchen Appliances", "deu": "Probiere Neues aus"}}

        def source(path, **params):
            if path == "/datasets/quests":
                self.assertEqual(params, {"langs": "deu,eng"})
                return quests
            return {"status": "ok", "data": {"chunks": []}}

        with patch.object(catalogue, "fetch", side_effect=source):
            table = {"sections": [{"id": "planet-memos", "rows": [memo]}]}
            for quests, expected in (({"status": "ok", "data": table}, "Probiere Neues aus"), ({"status": "source_unavailable"}, None)):
                found = await search_game_guides("get the oven", language="deu")
                self.assertEqual(found["cookware_unlock"]["oven"].get("memo_name"), expected)
                self.assertEqual(found["cookware_unlock"]["oven"]["memo_query"], "Try Out New Kitchen Appliances")

    async def test_an_appliance_is_found_by_its_game_name_or_an_everyday_word(self):
        for query, language, expected in (
                ("Mixer", "deu", {"blender": "Entsafter"}), ("Wo kaufe ich den Entsafter?", "deu", {"blender": "Entsafter"}),
                ("comment avoir le four", "fra", {"oven": "Four"}), ("four potatoes", "eng", {}),
                ("オーブンの入手方法", "jpn", {"oven": "オーブン"}), ("オーブン", "eng", {}), ("Ofenkartoffel", "deu", {})):
            with self.subTest(query=query), patch.object(catalogue, "fetch", side_effect=lambda path, **_: {
                    "status": "ok", "data": {"groups": []} if path == "/search" else {}}):
                found = await server.search_catalogue(query, language=language)
                self.assertEqual({key: row["name"] for key, row in found.get("cookware_unlock", {}).items()}, expected)

    async def test_a_house_is_found_by_name_with_its_price(self):
        def house(english, german, dough, unlock):
            return {"house": {"eng": english, "deu": german}, "cost": [{"qty": dough, "name": {"eng": "Dough", "deu": "Moneten"}}],
                    "days": 1, "unlock": {"eng": unlock}, "storage": 100}
        rows = [{"house": {"eng": "Sample Grotto"}, "unlock": {"eng": "Your starter home"}},
                house("Small Sample", "Kleines Muster", 1200, "No Home Rating needed"),
                house("Charming Sample", "Charmantes Muster", 5000, "Reach a Home Rating of 350")]
        tables = {"/search": {"groups": [{"results": [{"name": "Pear", "kind": "crop"}]}]},
                  "/datasets/upgrades": {"sections": [{"id": "my-house", "rows": rows}]}}
        with patch.object(catalogue, "fetch", side_effect=lambda path, **_: {"status": "ok", "data": tables.get(path, {})}) as lookup:
            for query, language, expected in (("Charming Sample", "eng", [("Charming Sample", 5000, 350)]),
                                              ("Was kostet das charmantes muster?", "deu", [("Charmantes Muster", 5000, 350)]),
                                              ("house upgrade", "eng", [("Small Sample", 1200, 0), ("Charming Sample", 5000, 350)]),
                                              ("Wheat", "eng", [])):
                with self.subTest(query=query):
                    found = await server.search_catalogue(query, language=language)
                    self.assertEqual([(row["house"], row["cost"][0]["quantity"], row["home_rating"]) for row in found.get("houses", [])], expected)
            lookup.reset_mock()
            await server.search_catalogue("pear")
            self.assertNotIn("/datasets/upgrades", [call.args[0] for call in lookup.await_args_list])

    async def test_calendars_start_today_when_no_date_is_given(self):
        from petit_mcp.server import get_event_calendar, get_game_calendar
        with patch.object(catalogue, "game_calendar", return_value={"status": "unavailable"}) as game, \
                patch.object(catalogue, "event_calendar", return_value={}) as events, patch.object(catalogue, "crop_seasons", return_value={}):
            await get_game_calendar()
            await get_event_calendar()
        self.assertEqual({game.await_args.args[0], events.await_args.args[0]}, {datetime.now(UTC).date()})

    async def test_game_calendar_overlapping_windows_and_featured_crops(self):
        from petit_mcp.server import get_game_calendar

        def window(start, end):
            return {"start": start + "T06:00:00", "end": end + "T05:59:59"}
        raw = {"seasons": [{**window("2026-12-01", "2027-01-01"), "season": "winter"}], "market": [
            {**window("2026-12-08", "2026-12-15"), "groups": [{"crops": [{"eng": "Wheat", "deu": "Weizen"}], "value": 100}]},
            {**window("2026-12-15", "2026-12-22"), "groups": [{"crops": [{"eng": "Rice"}, {"eng": "Rice"}]}]},
            {**window("2026-12-01", "2026-12-08"), "groups": []},
        ]}
        crops = [{"id": "crop.1", "name": {"deu": "Weizen"}, "seasons": ["spring", "winter"]},
                 {"id": "crop.2", "name": {"deu": "Reis"}, "seasons": ["winter", "spring"]}]

        creatures = [{"id": "critter.1", "category": "fish", "name": {"deu": "Eisfisch"}, "spawn": [{"seasons": ["winter"]}, {"seasons": ["autumn"]}]},
                     {"id": "critter.2", "category": "bug", "name": {"deu": "Frühlingsfalter"}, "spawn": [{"seasons": ["winter"]}, {"seasons": ["spring"]}]},
                     {"id": "critter.3", "category": "critter", "name": {"deu": "Ganzjahreskrabbe"}, "spawn": [{"seasons": ["winter"]}, {}]}]

        def respond(path, **params):
            data = {"/crop": crops, "/critter": creatures}.get(path, raw)
            return {"status": "ok", "data": data} if data else {"status": "rate_limited"}
        with patch.object(catalogue, "fetch", side_effect=respond):
            result = await get_game_calendar(date(2026, 12, 15), windows=2, language="deu")
            self.assertIn("no planting deadline", result["crop_seasons"]["meaning"])
            leaving = result["creatures_leaving"]
            self.assertEqual((leaving["after"], leaving["count"], leaving["fish"]), ("winter", 1, ["Eisfisch"]))
            self.assertNotIn("Ganzjahreskrabbe", str(leaving))
            crops[1]["seasons"] = ["spring"]
            limited = await get_game_calendar(date(2026, 12, 15), language="deu")
            self.assertEqual(limited["crop_seasons"], {"limited_to_some_seasons": {"Reis": ["spring"]}})
            crops = creatures = []
            unread = await get_game_calendar(date(2026, 12, 15))
            self.assertNotIn("crop_seasons", unread)
            self.assertIn("unknown", unread["creatures_leaving"]["meaning"])
            self.assertEqual([row["featured_crops"] for row in result["market"]], [["Weizen"], ["Rice"]])
            self.assertEqual(result["seasons"][0]["season"], "winter")
            self.assertNotIn("value", result["market"][0])
            late = await get_game_calendar(date(2027, 2, 1))
            self.assertEqual(late["market"], [])
            self.assertEqual(late["seasons"], [])
            self.assertNotIn("creatures_leaving", late)

    async def test_event_calendar_orders_deadlines_and_preserves_source_precision(self):
        from petit_mcp.server import get_event_calendar

        def event(name, start, **extra):
            return {"name": {"eng": name}, "start": start, **extra}
        data = {"sections": [{"rows": [
            event("Ongoing rewards", "2026-12-04", untilClaimed="yes"),
            event("Later event", "2026-12-20", end="2027-01-01"),
            event("Closed", "2026-12-01", end="2026-12-14"),
            event("Long-running", "2026-12-04", end="2026-12-22"),
            event("Short weekend event", "2026-12-18", end="2026-12-19"),
            event("Deadline", "2026-12-04", end="2026-12-15T05:59:59+08:00", when={"eng": "Available after daily reset"}, href="https://planet.hoyoverse.com/en-us/news?detail=123"),
            event("Date only", "2026-12-04", end="2026-12-17", href="https://example.test/unsupported"),
        ]}]}
        with patch.object(catalogue, "fetch", side_effect=[{"status": "ok", "data": data} for _ in range(2)]) as lookup:
            result = await get_event_calendar(date(2026, 12, 15))
            lookup.assert_awaited_once_with("/datasets/events", langs="eng")
            limited = await get_event_calendar(date(2026, 12, 15), limit=1)
        self.assertEqual([row["name"] for row in result["events"]], [
            "Deadline", "Date only", "Short weekend event", "Long-running", "Ongoing rewards", "Later event",
        ])
        self.assertEqual(limited["week_deadline_count"], 3)
        self.assertEqual(limited["total_matching"], 6)
        self.assertEqual([row["name"] for row in limited["events"]], ["Deadline"])
        deadline, date_only, short, _, ongoing, upcoming = result["events"][:6]
        self.assertEqual(deadline["ends"], "2026-12-15T05:59:59+08:00")
        self.assertEqual(deadline["when"], "Available after daily reset")
        self.assertEqual(deadline["announcement_url"], "https://planet.hoyoverse.com/en-us/news?detail=123")
        self.assertEqual(date_only["ends"], "2026-12-17")
        self.assertNotIn("announcement_url", date_only)
        self.assertTrue(ongoing["until_claimed"])
        self.assertIsNone(ongoing["ends"])
        self.assertEqual(short["window"], "upcoming")
        self.assertEqual(upcoming["window"], "upcoming")

    async def test_event_calendar_keeps_individual_new_year_activity_deadlines(self):
        from petit_mcp.server import get_event_calendar

        source = lambda: {"status": "ok", "source": catalogue.SOURCE, "data": {"sections": [{"rows": []}]}}
        with patch.object(catalogue, "fetch", side_effect=lambda *args, **kwargs: source()):
            before_announcement = await get_event_calendar(date(2026, 12, 30), language="eng")
            today = await get_event_calendar(date(2026, 12, 31), language="eng")
            historic = await get_event_calendar(date(2027, 1, 3), language="deu")
            closed = await get_event_calendar(date(2027, 1, 5), language="eng")
            same_day = await get_event_calendar(date(2027, 1, 1), language="eng", limit=1)

        self.assertEqual(today["week_deadline_count"], 4)
        self.assertEqual(before_announcement["events"], [])
        self.assertEqual(today["total_matching"], 4)
        by_id = {row["event_id"]: row for row in today["events"]}
        self.assertEqual(set(by_id), {
            "new-year-2027/dear-future-me", "new-year-2027/fireworks-with-neighbors",
            "new-year-2027/bazaar-fireworks-show", "new-year-2027/jumpstart-the-new-year",
        })
        self.assertIn("Server Time", by_id["new-year-2027/bazaar-fireworks-show"]["when"])
        self.assertIn("cannot be edited", by_id["new-year-2027/dear-future-me"]["action"])
        self.assertEqual(by_id["new-year-2027/bazaar-fireworks-show"]["parent_event"], "New Year Fireworks")
        self.assertEqual(by_id["new-year-2027/fireworks-with-neighbors"]["announcement_url"], "https://www.hoyolab.com/article/47991532")
        self.assertIn("Serverzeit", historic["events"][0]["when"])
        self.assertEqual(len(historic["events"]), 1)
        self.assertEqual(closed["events"], [])
        self.assertEqual(same_day["events"][0]["event_id"], "new-year-2027/bazaar-fireworks-show")
        self.assertEqual(same_day["events"][0]["window"], "time_not_checked")

    async def test_week_answer_keeps_curated_activity_timing_and_actions(self):
        from petit_mcp.my_week import event_items

        activity = next(row for row in catalogue.CURATED_EVENT_ACTIVITIES
                        if row["id"] == "new-year-2027/bazaar-fireworks-show")
        event = {"event_id": activity["id"], "name": activity["name"]["eng"],
                 "starts": activity["starts_at"][:10], "ends": activity["ends_at_exclusive"][:10],
                 "starts_at": activity["starts_at"], "ends_at_exclusive": activity["ends_at_exclusive"],
                 "when": activity["published_time"]["eng"], "action": activity["action"]["eng"],
                 "announcement_url": catalogue.CURATED_EVENT_ANNOUNCEMENT}
        items, _ = event_items([event], date(2026, 12, 31), date(2027, 1, 2))
        self.assertEqual(items[0]["kind"], "event_ends")
        self.assertEqual(items[0]["when"], activity["published_time"]["eng"])
        self.assertEqual(items[0]["action"], activity["action"]["eng"])
        self.assertEqual(items[0]["announcement_url"], catalogue.CURATED_EVENT_ANNOUNCEMENT)

    async def test_name_search_never_offers_more_results_than_the_source_allows(self):
        offered = next(tool for tool in await server.mcp.list_tools() if tool.name == "search_catalogue")
        self.assertEqual(offered.inputSchema["properties"]["limit"]["maximum"], 20)

    async def test_guide_search_keeps_source_pages_and_handles_empty_or_invalid_replies(self):
        from petit_mcp.server import search_game_guides

        passage = {"title": "Sample Bond guide", "path": "/guides/sample-bond", "text": "Complete the sample Memo."}
        def response(data):
            return {"status": "ok", "source": catalogue.SOURCE, "data": data}
        with patch.object(catalogue, "fetch", side_effect=[response({"chunks": [passage]}),
                response({"chunks": []}), response({"chunks": []}), response({"chunks": [{**passage, "path": "//other.example"}]}),
                {"status": "rate_limited"}]) as lookup:
            found = await search_game_guides("sample bond")
            self.assertEqual(found["passages"], [{"title": passage["title"],
                "url": catalogue.SOURCE + passage["path"], "excerpt": passage["text"]}])
            lookup.assert_awaited_once_with("/retrieve", q="sample bond", limit=4, lang="eng")
            self.assertEqual((await search_game_guides("unknown"))["passages"], [])
            self.assertNotIn("cookware_unlock", found)
            self.assertEqual((await search_game_guides("invalid"))["status"], "source_schema_changed")
            self.assertEqual((await search_game_guides("later"))["status"], "rate_limited")

    async def test_rebella_stone_questions_return_the_bundled_guide_over_stdio(self):
        root = Path(__file__).resolve().parents[1]
        with TemporaryDirectory() as state:
            params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.server"],
                                           env={"PETIT_STATE_DIR": state, "PYTHONPATH": str(root / "products/mcp")})
            async with stdio_client(params) as channels, ClientSession(*channels) as client:
                await client.initialize()
                for query, language in [
                    ("Which stones can Rebella open today?", "eng"),
                    ("Wie viele Steine kann Rebella pro Tag öffnen?", "deu"),
                    ("I have four unidentified stones. How many can I crack?", "eng"),
                ]:
                    with self.subTest(query=query):
                        reply = await client.call_tool("search_game_guides", {"query": query})
                        self.assertFalse(reply.isError, reply.content)
                        guide = reply.structuredContent
                        passage, = guide["passages"]
                        self.assertEqual(passage["language"], language)
                        self.assertIn("PuffPost" if language == "eng" else "Flugpost", passage["excerpt"])
                        self.assertNotIn("https://", passage["excerpt"])
                        self.assertEqual(len(guide["sources"]), 2)

    async def test_mining_spot_questions_return_the_bundled_guide_in_english_and_german(self):
        from petit_mcp.server import search_game_guides
        with patch.object(catalogue, "fetch", side_effect=AssertionError("bundled answer should stay offline")):
            for query, language, expected in (
                    ("Where can I track mining spots?", "eng", "Miscellaneous"),
                    ("How do I pin mining spots?", "eng", "Miscellaneous"),
                    ("Wie markiere ich Erzvorkommen?", "deu", "Reißzwecke"),
                    ("Wie finde ich Erzvorkommen?", "deu", "Reißzwecke")):
                with self.subTest(query=query):
                    answer = await search_game_guides(query, language=language)
                    passage, = answer["passages"]
                    self.assertEqual(passage["language"], language)
                    self.assertIn(expected, passage["excerpt"])
                    self.assertIn("petitplanetplanet.com/guides/track-mining-ore/", passage["url"])
                    self.assertIn("your position" if language == "eng" else "deine Position", passage["excerpt"])

    async def test_human_friend_gift_questions_use_the_bundled_guide_in_english_and_german(self):
        from petit_mcp.server import search_game_guides
        questions = (
            ("Could a Friendship Surprise Box hold one specific piece of furniture?", "eng", "cannot choose its contents"),
            ("Why is my friend's Gift Table missing?", "eng", "For a Brand-New Planet Station"),
            ("Kann eine Freundschafts-Überraschungsbox ein bestimmtes Möbelstück enthalten?", "deu", "zufällig"),
            ("Warum fehlt der Geschenketisch meines Freundes?", "deu", "Für eine brandneue Planetenstation"),
        )
        with patch.object(catalogue, "fetch", side_effect=AssertionError("bundled answer should stay offline")):
            for query, language, expected in questions:
                with self.subTest(query=query):
                    answer = await search_game_guides(query, language=language)
                    passage, = answer["passages"]
                    self.assertEqual(answer["source"], "Bundled community guide")
                    self.assertEqual(passage["language"], language)
                    self.assertIn(expected, passage["excerpt"])
                    self.assertEqual(len(answer["sources"]), 3)

    async def test_neighbor_gift_question_keeps_the_public_guide_route(self):
        from petit_mcp.server import search_game_guides
        row = {"title": "Neighbor gifts", "path": "/guides/neighbor-gifts", "text": "A Neighbor gift guide."}
        with patch.object(catalogue, "fetch", return_value={"status": "ok", "data": {"chunks": [row]}}) as fetch:
            answer = await search_game_guides("What gift should I give this Neighbor?")
        fetch.assert_awaited_once_with("/retrieve", q="What gift should I give this Neighbor?", limit=4, lang="eng")
        self.assertEqual(answer["passages"][0]["url"], catalogue.SOURCE + row["path"])

    async def test_neighbor_offer_questions_return_the_bundled_guide_in_english_and_german(self):
        from petit_mcp.server import search_game_guides
        for query, language, expected in [
            ("A Neighbor wants to buy my fish. Can I ask for more?", "eng", "usual sale value"),
            ("Can I haggle with a Neighbor who is selling furniture?", "eng", "shop price"),
            ("Kann ich ein Angebot vom Nachbarn ablehnen?", "deu", "das Angebot ablehnen"),
        ]:
            with self.subTest(query=query):
                answer = await search_game_guides(query, language=language)
                passage, = answer["passages"]
                self.assertEqual(passage["language"], language)
                self.assertIn(expected, passage["excerpt"])
                self.assertEqual(passage["url"], "https://miracleparade.com/data/neighbor-services")

    async def test_meteorite_and_terraforming_questions_return_the_bundled_guide_offline(self):
        from petit_mcp.server import search_game_guides
        questions = [
            ("Should I sell Meteorite Ore?", "eng", "23", "Keep Meteorite Ore"),
            ("How do I unlock Cliff Mode and Water Mode?", "eng", "Planet Landscaping Galore", "Keep Meteorite Ore"),
            ("Soll ich Meteoritenerz verkaufen?", "deu", "23 Erz", "Meteoritenerz"),
            ("Wie schalte ich Cliff Mode und Water Mode frei?", "deu", "Planet Landscaping Galore", "Meteoritenerz"),
        ]
        with patch.object(catalogue, "fetch", side_effect=AssertionError("bundled answer should stay offline")):
            for query, language, expected, title_part in questions:
                with self.subTest(query=query):
                    answer = await search_game_guides(query, language=language)
                    passage, = answer["passages"]
                    self.assertEqual(passage["language"], language)
                    self.assertIn(expected, passage["excerpt"])
                    self.assertIn(title_part, passage["title"])
                    self.assertEqual(len(answer["sources"]), 4)
                    self.assertEqual(passage["url"], "https://www.destructoid.com/how-to-get-meteorite-ore-in-petit-planet/")

    async def test_rebella_gifts_still_use_the_public_guide_search(self):
        query = "What does Rebella love?"
        row = {"title": "Rebella’s gifts", "path": "/guides/gifts", "text": "Sample gift guide"}
        with patch.object(catalogue, "fetch", return_value={"status": "ok", "data": {"chunks": [row]}}) as fetch:
            answer = await server.search_game_guides(query)
        fetch.assert_awaited_once_with("/retrieve", q=query, limit=4, lang="eng")
        self.assertEqual(answer["passages"][0]["url"], catalogue.SOURCE + row["path"])
        self.assertNotIn("sources", answer)

    async def test_boat_question_reads_fixed_public_table_and_keeps_each_listed_cost(self):
        rows = [
            {"step": 2, "upgrade": {"eng": "Try a Charge", "deu": "Eine Ladung"}, "part": {"eng": "Lumia Booster"},
             "result": {"eng": "1 charge", "deu": "1 Ladung"}, "cost": [{"qty": 7, "name": {"deu": "Wandernder Stern"}}]},
            {"step": 1, "upgrade": {"eng": "Try a Pack", "deu": "Ein Akkupaket"}, "part": {"eng": "Battery Pack"},
             "result": {"eng": "3 cells", "deu": "3 Zellen"}, "cost": [{"qty": 2, "name": {"deu": "Wandernder Stern"}}]},
        ]
        source = {"status": "ok", "data": {"sections": [{"id": "starboat", "rows": rows}]}}
        with patch.object(catalogue, "fetch", return_value=source) as fetch:
            _, answer = await server.mcp.call_tool("search_game_guides", {
                "query": "Wie fährt mein Boot weiter, nachdem Beispiel geholfen hat?", "language": "deu"})
            fetch.assert_awaited_once_with("/datasets/upgrades", langs="deu,eng")
        guide = answer["starboat_upgrades"]
        self.assertEqual([(row["step"], row["result"], row["cost"][0]["quantity"]) for row in guide["steps"]],
                         [(1, "3 Zellen", 2), (2, "1 Ladung", 7)])
        self.assertIn("puzzles", guide["wandering_stars"]["how_to_get"])

    async def test_visitor_question_also_gets_the_vibe_beacon_stages(self):
        rows = [{"stage": 2, "motif": {"eng": "Moon", "deu": "Mond"}}, {"stage": 1, "motif": {"eng": "Star"}, "popularity": 50}]

        async def fetch(path, **params):
            data = {"chunks": []} if path == "/retrieve" else {"sections": [{"id": "vibe-beacon", "rows": rows}]}
            return {"status": "ok", "source": catalogue.SOURCE, "data": data}
        with patch.object(catalogue, "fetch", side_effect=fetch) as lookup:
            _, answer = await server.mcp.call_tool("search_game_guides", {"query": "How do I get more visitors?", "language": "deu"})
            lookup.assert_any_await("/datasets/upgrades", langs="deu,eng")
            other = await server.search_game_guides("Which Neighbor visits today?")
        self.assertEqual([(row["stage"], row["shape"], row["popularity_to_next"]) for row in answer["vibe_beacon"]["stages"]],
                         [(1, "Star", 50), (2, "Mond", None)])
        self.assertIn("Star Code", answer["vibe_beacon"]["invite"])
        self.assertNotIn("vibe_beacon", other)

    async def test_guide_search_links_page_sections_and_one_odd_row_hides_nothing(self):
        def row(path, **change):
            return {"title": "Crop grades", "path": path, "text": "A sample passage.", **change}
        rows = [row("/greennote#grades"), row("//other.example"), row("/greennote", text=None),
                row("/greennote#grades?next=//other.example"), row("/guides/crops")]
        with patch.object(catalogue, "fetch", return_value={"status": "ok", "source": catalogue.SOURCE, "data": {"chunks": rows}}):
            found = await catalogue.search_guides("grades", 8, "eng")
        self.assertEqual(found["status"], "ok")
        self.assertEqual([passage["url"] for passage in found["passages"]],
                         [catalogue.SOURCE + "/greennote#grades", catalogue.SOURCE + "/guides/crops"])

    async def test_a_beginner_question_finds_the_how_to_chapter_before_single_fish(self):
        def row(title, path):
            return {"title": title, "path": path, "text": "A sample passage."}
        fish = row("Sample Fish", "/gallery/sample-fish")
        chapter = row("Life Guide: How do I fish?", "/guides/life-guide")
        others = [row("Life Guide", "/guides/life-guide"), row("Life Guide: How do I cook?", "/guides/life-guide"),
                  row("Building: Fish Pond Mode", "/guides/building"), row("Fishing", "/achievements")]
        cases = {"fishing": ["Life Guide: How do I fish?", "Sample Fish"], "museum": ["Sample Fish"]}
        for question, titles in cases.items():
            async def fetch(path, **params):
                return {"status": "ok", "data": {"chunks": [*others, chapter] if params["q"].startswith("life guide ") else [fish]}}
            with self.subTest(question), patch.object(catalogue, "fetch", side_effect=fetch):
                found = await catalogue.search_guides(question, 4, "eng")
                self.assertEqual([passage["title"] for passage in found["passages"]], titles)

    async def test_a_german_question_finds_the_german_chapter_or_an_english_one_marked_as_such(self):
        def row(title, path="/guides/life-guide"):
            return {"title": title, "path": path, "text": "A sample passage."}
        fishing, english = "Lebensguide: Wie man angelt", "Life Guide: How do I fish?"
        fish, other = row("Probefisch", "/gallery/sample-fish"), row("Lebensguide: Wie man Insekten fängt")
        published = {("deu", fishing): [other, row(fishing)], ("eng", english): [row(english)]}

        async def ask(question, chapters):
            async def fetch(path, **params):
                return {"status": "ok", "data": {"chunks": chapters.get((params["lang"], params["q"]), [fish])}}
            with patch.object(catalogue, "fetch", side_effect=fetch):
                return (await catalogue.search_guides(question, 4, "deu"))["passages"]

        for question in ("Wie angle ich?", "ANGELN!", "fishing"):
            with self.subTest(question):
                self.assertEqual([passage["title"] for passage in await ask(question, published)], [fishing, "Probefisch"])
        only_english = await ask("Wie angle ich?", {key: rows for key, rows in published.items() if key[0] == "eng"})
        self.assertEqual([(passage["title"], passage.get("language")) for passage in only_english],
                         [(english, "eng"), ("Probefisch", None)])
        self.assertEqual([passage["title"] for passage in await ask("Regenbogenbrücke", published)], ["Probefisch"])

    async def test_everyday_words_find_the_chapter_that_never_uses_them(self):
        def row(title, path):
            return {"title": title, "path": path, "text": "A sample passage."}
        chapters = {"eng": "Life Guide: How do I use the Mattock?", "deu": "Lebensguide: Wie man Kraft wiederherstellt"}
        other = row("Sample studio", "/guides/sample-studio#wood")

        async def fetch(path, **params):
            title = chapters[params["lang"]]
            return {"status": "ok", "data": {"chunks": [row(title, "/guides/life-guide")] if params["q"] == title else [other]}}
        for language, question in (("eng", "How do I chop trees?"), ("deu", "Ich bin müde")):
            with self.subTest(question), patch.object(catalogue, "fetch", side_effect=fetch):
                found = await catalogue.search_guides(question, 4, language)
                self.assertEqual([passage["title"] for passage in found["passages"]], [chapters[language], other["title"]])

    async def test_a_fishing_question_also_brings_the_chapter_on_reeling_in(self):
        titles = {"eng": ("How do I fish?", "Life Guide: How do I fish?", "Life Guide: How do I reel in the line?"),
                  "deu": ("Wie angle ich?", "Lebensguide: Wie man angelt", "Lebensguide: Wie man die Schnur einholt")}
        for language, (question, *chapters) in titles.items():
            async def fetch(path, **params):
                title = params["q"] if params["q"] in chapters else "Sample Fish"
                return {"status": "ok", "data": {"chunks": [{"title": title, "path": "/guides/life-guide", "text": "A sample passage."}]}}
            with self.subTest(language), patch.object(catalogue, "fetch", side_effect=fetch):
                found = await catalogue.search_guides(question, 4, language)
                self.assertEqual([passage["title"] for passage in found["passages"]], [*chapters, "Sample Fish"])

    async def test_a_gallery_filter_is_a_page_of_the_guide_site(self):
        rows = [{"title": "Vegetables", "path": path, "text": "A sample passage."}
                for path in ("/gallery?class=vegetables", "/gallery?next=//other.example", "/gallery?class=a&b=c")]
        with patch.object(catalogue, "fetch", return_value={"status": "ok", "data": {"chunks": rows}}):
            found = await catalogue.search_guides("sample", 4, "eng")
        self.assertEqual([passage["url"] for passage in found["passages"]], [catalogue.SOURCE + "/gallery?class=vegetables"])

    async def test_a_search_that_already_found_a_guide_or_lost_the_second_one_keeps_its_answer(self):
        guide, fish = ({"title": "Sample", "path": path, "text": "A sample passage."} for path in ("/guides/sample", "/gallery/sample"))
        with patch.object(catalogue, "fetch", return_value={"status": "ok", "data": {"chunks": [guide]}}) as lookup:
            await catalogue.search_guides("museum", 4, "eng")
            lookup.assert_awaited_once()
        with patch.object(catalogue, "fetch", side_effect=[{"status": "ok", "data": {"chunks": [fish]}}, {"status": "rate_limited"}]):
            found = await catalogue.search_guides("museum", 4, "eng")
        self.assertEqual((found["status"], len(found["passages"])), ("ok", 1))

    async def test_earning_guides_send_the_assistant_to_the_players_own_bag_first(self):
        def row(path):
            return {"title": "Sample", "path": path, "text": "A sample passage."}
        for path, own in (("/guides/how-to-earn-dough#cook", True), ("/guides/how-to-make-dough-fast", True), ("/currencies/dough", False)):
            with patch.object(catalogue, "fetch", return_value={"status": "ok", "data": {"chunks": [row(path)]}}):
                found = await catalogue.search_guides("earn", 4, "eng")
            self.assertEqual("plan_recorded_harvest_sale" in found.get("for_this_player", ""), own, path)

    async def test_simultaneous_readers_share_only_the_same_public_query(self):
        requests = []
        started = asyncio.Event()
        both_languages = asyncio.Event()
        release = asyncio.Event()

        async def respond(request):
            language = request.url.params["langs"]
            requests.append(language)
            started.set()
            if len(set(requests)) == 2:
                both_languages.set()
            await release.wait()
            return httpx.Response(200, json={"language": language}, headers={"Cache-Control": "no-store"})

        real_client = httpx.AsyncClient
        transport = httpx.MockTransport(respond)
        with patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kw: real_client(transport=transport, **kw)):
            path = "/recipe/concurrent-example"
            first = asyncio.create_task(catalogue.fetch(path, langs="eng"))
            await asyncio.wait_for(started.wait(), 2)
            others = [asyncio.create_task(catalogue.fetch(path, langs=lang)) for lang in ("eng", "eng", "deu")]
            await asyncio.wait_for(both_languages.wait(), 2)
            first.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await first
            release.set()
            english, duplicate, german = await asyncio.gather(*others)
            self.assertCountEqual(requests, ["eng", "deu"])
            self.assertEqual(english.pop("data"), duplicate["data"])
            self.assertEqual(german["data"]["language"], "deu")
            await catalogue.fetch(path, langs="eng")
            self.assertCountEqual(requests, ["eng", "eng", "deu"])

    async def test_one_stalled_answer_is_asked_for_again_and_a_lasting_outage_is_reported(self):
        stalls = {"/v1/recipe/once": 1, "/v1/recipe/always": 9}
        asked = []

        def respond(request):
            asked.append(request.url.path)
            if asked.count(request.url.path) <= stalls[request.url.path]:
                raise httpx.ReadTimeout("no answer", request=request)
            return httpx.Response(200, json={"name": "Congee"}, headers={"Cache-Control": "no-store"})

        real_client = httpx.AsyncClient
        transport = httpx.MockTransport(respond)
        with patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kw: real_client(transport=transport, **kw)):
            self.assertEqual((await catalogue.fetch("/recipe/once", langs="eng"))["data"], {"name": "Congee"})
            self.assertEqual((await catalogue.fetch("/recipe/always", langs="eng"))["status"], "source_unavailable")
        self.assertEqual([path.rsplit("/", 1)[1] for path in asked], ["once"] * 2 + ["always"] * 2)

    async def test_an_outage_answers_from_the_last_whole_table_but_keeps_no_search_on_disk(self):
        up = True

        def respond(request):
            if not up:
                raise httpx.ReadTimeout("no answer", request=request)
            return httpx.Response(200, json=[{"id": "crop.1"}], headers={"Cache-Control": "public, max-age=60"})

        def new_chat():
            # Every stdio chat is its own process and remembers nothing.
            return patch.multiple(catalogue, _responses=catalogue.OrderedDict(), _retry_at={}, _in_flight={})

        real_client = httpx.AsyncClient
        transport = httpx.MockTransport(respond)
        with TemporaryDirectory() as folder, patch.object(catalogue, "table_folder", Path(folder) / "tables"), \
                patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kw: real_client(transport=transport, **kw)):
            with new_chat():
                fresh = await catalogue.fetch("/crop", langs="eng")
                await catalogue.fetch("/search", q="my secret pie", limit=5, lang="eng")
                await catalogue.fetch("/recipe/pie", langs="eng")
            kept, = (Path(folder) / "tables").iterdir()
            up = False
            with new_chat():
                copy = await catalogue.fetch("/crop", langs="eng")
                self.assertEqual((copy["data"], copy["observed_at"], copy["retrieval"]), (fresh["data"], fresh["observed_at"], "saved_copy"))
                self.assertEqual((await catalogue.fetch("/crop", langs="deu,eng"))["status"], "source_unavailable")
                self.assertEqual((await catalogue.fetch("/search", q="my secret pie", limit=5, lang="eng"))["status"], "source_unavailable")
            for content in (json.dumps({**fresh, "observed_at": "2026-01-01T00:00:00+00:00"}), "{half a fi"):
                kept.write_text(content, encoding="utf-8")
                with new_chat():
                    self.assertEqual((await catalogue.fetch("/crop", langs="eng"))["status"], "source_unavailable")

    async def test_reported_item_uses_are_paged_by_relation_and_local_ids_stay_local(self):
        def result(path, **params):
            if path == "/forage":
                self.assertEqual(params, {"langs": "eng"})
                return {"status": "ok", "data": [{"id": "forage.50000", "name": {"eng": "Egg"},
                        "cooksInto": [{"id": "recipe.9"}], "countsAs": [{"name": {"eng": "Produce"}}]}]}
            if path == "/recipe":
                return {"status": "ok", "data": [
                    {"id": f"recipe.{i}", "slug": f"dish-{i}", "extra": [
                        {"label": {"eng": "Ingredients"}, "value": {"eng": text}}]}
                    for i, text in [(8, "Milk + Egg"), (9, "Egg"), (10, "Eggplant"), (11, "Produce + Fruit")]]}
            self.assertEqual(path, "/forage/forage.50000/backlinks")
            self.assertEqual(params, {"langs": "eng"})
            return {"status": "ok", "source": "fixture", "data": [
                {"relation": "lovedBy", "entities": [{"id": "neighbor.12", "name": {"eng": "Medowlyn"}}]},
                {"relation": "usedIn", "entities": [{"id": f"recipe.{i}", "slug": f"dish-{i}"} for i in range(3)]}]}
        with patch.object(catalogue, "fetch", side_effect=result) as lookup:
            with self.assertRaises(ValueError):
                await catalogue.item_uses("local.bag-note", "eng", None, 2, 0)
            lookup.assert_not_awaited()
            page = await catalogue.item_uses("forage.50000", "eng", None, 2, 0)
            gifts, recipes, dishes = page["uses"]
            self.assertEqual(gifts["entries"][0]["name"], "Medowlyn")
            self.assertEqual(recipes["next_offset"], 2)
            self.assertEqual(dishes["relation"], "cooksInto")
            self.assertEqual(dishes["reported_count"], 3)
            self.assertEqual([(e["id"], e["match"]) for e in dishes["entries"]],
                             [("recipe.9", "recipe_link"), ("recipe.8", "ingredient_label")])
            lookup.reset_mock()
            more = await catalogue.item_uses("forage.50000", "eng", "cooksInto", 2, dishes["next_offset"])
            self.assertEqual(more["uses"][0]["entries"][0]["slug"], "dish-11")
            self.assertEqual([call.args[0] for call in lookup.await_args_list], ["/forage", "/recipe"])
            lookup.reset_mock()
            end = await catalogue.item_uses("forage.50000", "eng", "usedIn", 2, 2)
            lookup.assert_awaited_once_with("/forage/forage.50000/backlinks", langs="eng")
            self.assertEqual(len(end["uses"]), 1)
            self.assertEqual(end["uses"][0]["entries"][0]["slug"], "dish-2")
            self.assertIsNone(end["uses"][0]["next_offset"])
            self.assertNotIn("cook_or_sell", end)

    async def test_crops_and_fish_list_the_dishes_they_cook_into(self):
        for item_id in ("crop.7", "critter.7"):
            tables = {f"/{item_id.split('.')[0]}": [{"id": item_id, "cooksInto": [{"id": "recipe.3"}]}],
                      "/recipe": [{"id": "recipe.3", "name": {"eng": "Fixture Pie"}}]}
            with self.subTest(item_id), patch.object(catalogue, "fetch",
                    side_effect=lambda path, **_: {"status": "ok", "data": tables[path]}):
                page = await catalogue.item_uses(item_id, "eng", "cooksInto", 2, 0)
            self.assertEqual([entry["name"] for entry in page["uses"][0]["entries"]], ["Fixture Pie"])
            self.assertIn("plus a proficiency bonus", page["cook_or_sell"])

    async def test_gift_links_survive_unavailable_cooking_data_and_vice_versa(self):
        down = {"status": "rate_limited"}
        gifts = {"status": "ok", "data": [{"relation": "lovedBy", "entities": [{"id": "neighbor.12"}]}]}
        ingredient = {"status": "ok", "data": [{"id": "forage.1", "cooksInto": [{"id": "recipe.3"}]}]}
        with patch.object(catalogue, "fetch", side_effect=[gifts, down, down, ingredient, down]):
            first = await catalogue.item_uses("forage.1", "eng", None, 2, 0)
            second = await catalogue.item_uses("forage.1", "eng", None, 2, 0)
        self.assertEqual((first["status"], first["cooking_status"]), ("partial", "rate_limited"))
        self.assertEqual(first["uses"][0]["relation"], "lovedBy")
        self.assertEqual((second["status"], second["backlinks_status"]), ("partial", "rate_limited"))
        self.assertEqual(second["recipe_index_status"], "rate_limited")
        self.assertEqual(second["uses"][0]["entries"][0]["id"], "recipe.3")

    async def test_source_max_age_and_endpoint_retry_after(self):
        calls = []

        def respond(request):
            calls.append(request)
            if request.url.path.endswith("/search"):
                return httpx.Response(429, headers={"Retry-After": "15"})
            return httpx.Response(200, json={"id": "test"}, headers={"Cache-Control": "public, max-age=60", "Age": "50"})

        real_client = httpx.AsyncClient
        transport = httpx.MockTransport(respond)
        with patch.object(catalogue, "_responses", catalogue.OrderedDict()), patch.object(catalogue, "_retry_at", {}), \
                patch.object(catalogue, "monotonic", return_value=100) as clock, \
                patch.object(catalogue.httpx, "AsyncClient", side_effect=lambda **kw: real_client(transport=transport, **kw)):
            first = await catalogue.fetch("/recipe/test", langs="eng")
            first.pop("data")
            cached = await catalogue.fetch("/recipe/test", langs="eng")
            self.assertEqual((cached["data"]["id"], cached["retrieval"]), ("test", "cached"))
            await catalogue.fetch("/search", q="first")
            clock.return_value = 110
            limited = await catalogue.fetch("/search", q="second")
            self.assertEqual(limited["retry_after"], "5")
            await catalogue.fetch("/recipe/test", langs="eng")
            self.assertEqual(len(calls), 3)
            clock.return_value = 116
            await catalogue.fetch("/search", q="second")
            self.assertEqual(len(calls), 4)
