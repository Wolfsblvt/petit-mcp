"""Keeping the bag in step with what the player did, and telling them their week. Synthetic journals only."""

import json
from datetime import UTC, datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

import test_journal_pages
from petit_mcp import bag_changes, cooking_progress, museum, pages, recipe_book, server, visits
from petit_mcp.collection import CollectionEntry
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal

PLANET = {"uid": "200", "server": "fixture"}
INDEX = [{"id": "crop.1", "name": "Pumpkin"}, {"id": "crop.2", "name": "Wheat"}, {"id": "item.3", "name": "Egg"},
         {"id": "item.4", "name": "Berry"}, {"id": "item.5", "name": "Pear"}, {"id": "item.6", "name": "Pear"},
         {"id": "crop.7", "name": "Cherry"}, {"id": "critter.1", "name": "Frost Trout"}]
WHEN = datetime(2026, 12, 23, 18, tzinfo=UTC)
WEEK = (datetime(2026, 12, 21, tzinfo=UTC), datetime(2026, 12, 28, tzinfo=UTC))


def said(*rows):
    return [{"name": name, "direction": direction, "quantity": quantity} for name, direction, quantity in rows]


class Fixture(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.state = TemporaryDirectory()
        self.addCleanup(self.state.cleanup)
        environment = patch.dict("os.environ", {"PETIT_STATE_DIR": self.state.name})
        environment.start()
        self.addCleanup(environment.stop)
        self.book = Journal(Path(self.state.name) / "companion.sqlite3")
        self.names = {"status": "ok", "source": "fixture", "data": INDEX}
        patcher = patch("petit_mcp.catalogue.fetch", side_effect=self.fetch)
        self.fetch_calls = patcher.start()
        self.addCleanup(patcher.stop)

    async def fetch(self, path, **params):
        if self.names["status"] != "ok":
            return self.names
        return {**self.names, "data": list(self.names["data"])}

    async def call(self, name, arguments):
        result = await server.mcp.call_tool(name, arguments)
        return result[1] if isinstance(result, tuple) else result

    def count(self, item_id):
        return next((row["quantity"] for row in self.book.ingredient_counts(**PLANET) if row["item_id"] == item_id), None)

    def stack(self, item_id):
        return next((row for row in self.book.ingredient_counts(**PLANET) if row["item_id"] == item_id), None)

    async def change(self, rows, change_id=None, **extra):
        return await self.call("change_bag_by_name", {**PLANET, "changes": said(*rows), "change_id": str(change_id or uuid4()), **extra})


class TheBagFollows(Fixture):
    async def test_one_sentence_with_several_items_updates_each_saved_count_and_says_what_it_is_now(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4, "crop.2": 30, "item.3": 5}, observed_at=WHEN)
        answer = await self.change([("pumpkins", "gained", 3), ("Wheat", "gained", 12), ("eggs", "used", 2)])
        self.assertEqual(answer["status"], "saved")
        self.assertEqual({row["name"]: (row["was"], row["now"]) for row in answer["stacks"]},
                         {"Pumpkin": (4, 7), "Wheat": (30, 42), "Egg": (5, 3)})
        self.assertEqual([self.count(item) for item in ("crop.1", "crop.2", "item.3")], [7, 42, 3])
        self.assertIn("Pumpkin: 4 → 7", [row["line"] for row in answer["stacks"]])
        self.assertIn("undo_bag_change", answer["take_back"])
        self.assertGreater(datetime.fromisoformat(self.stack("crop.1")["observed_at"]), WHEN)

    async def test_gaining_and_using_the_same_item_in_one_sentence_nets_out(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.2": 10}, observed_at=WHEN)
        answer = await self.change([("wheat", "gained", 12), ("Wheat", "used", 2)])
        self.assertEqual((answer["stacks"][0]["was"], answer["stacks"][0]["now"], answer["stacks"][0]["change"]), (10, 20, 10))

    async def test_a_stack_without_a_saved_count_stays_unknown_and_the_rest_still_follow(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.2": 30}, observed_at=WHEN)
        answer = await self.change([("pumpkins", "gained", 3), ("wheat", "gained", 1)])
        self.assertEqual(answer["status"], "partly_saved")
        pumpkin = next(row for row in answer["stacks"] if row["name"] == "Pumpkin")
        self.assertEqual(pumpkin["status"], "count_needed")
        self.assertIn("how many", pumpkin["action"])
        self.assertIsNone(self.count("crop.1"))
        self.assertEqual(self.count("crop.2"), 31)

    async def test_a_use_larger_than_the_count_is_not_saved_and_says_so(self):
        self.book.record_bag_counts(**PLANET, counts={"item.3": 2, "crop.2": 5}, observed_at=WHEN)
        answer = await self.change([("eggs", "used", 3), ("wheat", "used", 1)])
        egg = next(row for row in answer["stacks"] if row["name"] == "Egg")
        self.assertEqual((egg["status"], egg["reason"], egg["counted"]), ("not_saved", "would_go_below_zero", 2))
        self.assertEqual((self.count("item.3"), self.count("crop.2")), (2, 4))
        nothing = await self.change([("eggs", "used", 3)])
        self.assertEqual(nothing["status"], "nothing_saved")
        self.assertNotIn("take_back", nothing)
        using_all = await self.change([("eggs", "used", 2)])
        self.assertEqual((using_all["status"], self.count("item.3")), ("saved", 0))

    async def test_a_name_must_fit_one_item_and_a_guess_is_never_saved(self):
        self.book.record_bag_counts(**PLANET, counts={"item.5": 1, "item.6": 1, "item.4": 1, "crop.7": 1}, observed_at=WHEN)
        answer = await self.change([("pear", "gained", 1), ("blue berry", "gained", 1), ("cherries", "gained", 2)])
        reasons = {row["name"]: row["reason"] for row in answer["unmatched_names"]}
        self.assertEqual(reasons, {"pear": "ambiguous", "blue berry": "no_exact_match"})
        self.assertEqual(sorted(row["name"] for row in answer["stacks"]), ["Cherry"])
        self.assertEqual((self.count("item.5"), self.count("item.4"), self.count("crop.7")), (1, 1, 3))
        self.assertIn("nothing was changed for them", answer["unmatched_action"])

    async def test_the_reference_being_down_leaves_the_bag_alone(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4}, observed_at=WHEN)
        self.names = {"status": "rate_limited", "retry_after": "15"}
        answer = await self.change([("pumpkins", "gained", 3)])
        self.assertEqual(answer["status"], "rate_limited")
        self.assertEqual(self.count("crop.1"), 4)

    async def test_a_gift_reported_after_the_count_is_flagged_for_a_recount(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4}, observed_at=WHEN)
        self.book.record_visit(visits.reported_visit(PLANET["uid"], PLANET["server"], "Aster", WHEN + timedelta(hours=1),
                                                     "Pumpkin", "", gifted_on=None, time_zone=None, gift_source="player_report"))
        answer = await self.change([("pumpkin", "gained", 3)])
        self.assertIn("Offer to recount", answer["stacks"][0]["recount"]["action"])
        self.assertEqual(self.count("crop.1"), 7)

        # Picking more says nothing about the gift, so a second gain still finds the stack unchecked.
        change_id = uuid4()
        more = await self.change([("pumpkin", "gained", 2)], change_id)
        self.assertIn("recount", more["stacks"][0])
        self.assertEqual(self.book.take_back_bag_change(**PLANET, change_id=change_id)["restored"][0]["now"], 7)
        # Taking the given pumpkin out of the bag answers the question.
        await self.change([("pumpkin", "used", 1)])
        settled = await self.change([("pumpkin", "gained", 1)])
        self.assertNotIn("recount", settled["stacks"][0])
        self.assertEqual(self.count("crop.1"), 7)


class RepeatsAndMistakes(Fixture):
    async def test_the_same_call_twice_changes_the_bag_once(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4}, observed_at=WHEN)
        change_id = uuid4()
        first = await self.change([("pumpkins", "gained", 3)], change_id)
        again = await self.change([("Pumpkins", "gained", 3)], change_id)
        self.assertEqual((first["status"], again["status"], again["first_status"]), ("saved", "already_applied", "saved"))
        self.assertEqual(again["stacks"], first["stacks"])
        self.assertEqual(self.count("crop.1"), 7)
        self.names = {"status": "rate_limited"}
        offline = await self.change([("pumpkins", "gained", 3)], change_id)
        self.assertEqual(offline["status"], "already_applied")
        self.assertEqual(self.count("crop.1"), 7)

    async def test_a_new_id_is_a_new_change_and_a_reused_id_with_other_words_is_refused(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4}, observed_at=WHEN)
        change_id = uuid4()
        await self.change([("pumpkins", "gained", 3)], change_id)
        clash = await self.change([("pumpkins", "gained", 5)], change_id)
        self.assertEqual(clash["status"], "change_id_in_use")
        await self.change([("pumpkins", "gained", 3)])
        self.assertEqual(self.count("crop.1"), 10)

    async def test_a_failed_attempt_does_not_use_up_its_id(self):
        change_id = uuid4()
        first = await self.change([("pumpkins", "gained", 3)], change_id)
        self.assertEqual(first["status"], "nothing_saved")
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4}, observed_at=WHEN)
        second = await self.change([("pumpkins", "gained", 3)], change_id)
        self.assertEqual((second["status"], self.count("crop.1")), ("saved", 7))

    async def test_a_mistake_can_be_taken_back_once_and_never_returns_on_a_retry(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4, "item.3": 5}, observed_at=WHEN)
        change_id = uuid4()
        await self.change([("pumpkins", "gained", 3), ("eggs", "used", 2)], change_id)
        undone = await self.call("undo_bag_change", {**PLANET, "change_id": str(change_id)})
        self.assertEqual(undone["status"], "taken_back")
        self.assertEqual({row["name"]: row["now"] for row in undone["restored"]}, {"Pumpkin": 4, "Egg": 5})
        self.assertEqual((self.count("crop.1"), self.count("item.3")), (4, 5))
        self.assertEqual(datetime.fromisoformat(self.stack("crop.1")["observed_at"]), WHEN)
        self.assertEqual((await self.call("undo_bag_change", {**PLANET, "change_id": str(change_id)}))["status"], "already_taken_back")
        retry = await self.change([("pumpkins", "gained", 3), ("eggs", "used", 2)], change_id)
        self.assertEqual(retry["status"], "taken_back")
        self.assertEqual(self.count("crop.1"), 4)

    async def test_a_stack_counted_since_is_left_alone_and_named(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4, "item.3": 5}, observed_at=WHEN)
        change_id = uuid4()
        await self.change([("pumpkins", "gained", 3), ("eggs", "used", 2)], change_id)
        self.book.record_bag_counts(**PLANET, counts={"item.3": 9}, observed_at=datetime.now(UTC) + timedelta(seconds=30))
        undone = await self.call("undo_bag_change", {**PLANET, "change_id": str(change_id)})
        self.assertEqual(undone["status"], "partly_taken_back")
        self.assertEqual([row["name"] for row in undone["restored"]], ["Pumpkin"])
        self.assertEqual((undone["left_alone"][0]["name"], undone["left_alone"][0]["counted"]), ("Egg", 9))
        self.assertEqual((self.count("crop.1"), self.count("item.3")), (4, 9))

    async def test_taking_back_restores_a_screenshot_count_as_a_screenshot(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4}, observed_at=WHEN, source="screenshot")
        change_id = uuid4()
        await self.change([("pumpkins", "gained", 3)], change_id)
        self.assertEqual(self.stack("crop.1")["source"], "player_report")
        await self.call("undo_bag_change", {**PLANET, "change_id": str(change_id)})
        self.assertEqual(self.stack("crop.1")["source"], "screenshot")

    async def test_unknown_changes_and_other_planets_change_nothing(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 4}, observed_at=WHEN)
        change_id = uuid4()
        await self.change([("pumpkins", "gained", 3)], change_id)
        other = {"uid": "300", "server": "fixture"}
        self.assertEqual((await self.call("undo_bag_change", {**other, "change_id": str(change_id)}))["status"], "unknown_change")
        self.assertEqual((await self.call("undo_bag_change", {**PLANET, "change_id": str(uuid4())}))["status"], "unknown_change")
        self.assertEqual(self.count("crop.1"), 7)

    def test_a_said_name_is_tried_in_its_other_number_but_never_guessed(self):
        self.assertEqual(bag_changes._spellings("Pumpkins")[:2], ["Pumpkins", "Pumpkin"])
        self.assertIn("berry", bag_changes._spellings("berries"))
        self.assertIn("cherries", bag_changes._spellings("cherry"))
        self.assertEqual(bag_changes._spellings("Grass")[0], "Grass")


class MyWeek(Fixture):
    def keep(self, title, words, moment, *, planet=True, happened=True, place=None, image=None, private=False):
        entry = pages.save(self.book, PlanetRole(**PLANET) if planet else None, uuid4(), title, words, "agent note",
                           moment if happened else None, image, place=place)["entry_id"]
        if private:
            with self.book.open() as db:
                db.execute("UPDATE journal_pages SET recall=0 WHERE id=?", (entry,))
        return entry

    async def week(self, **arguments):
        return await self.call("what_did_i_do", {"since": WEEK[0].isoformat(), "before": WEEK[1].isoformat(),
                                                 "planet": PLANET, **arguments})

    async def test_the_week_joins_every_source_and_tells_when_it_happened_from_when_it_was_written(self):
        self.keep("River bench", "I moved the bench.", datetime(2026, 12, 22, 17, tzinfo=UTC), place="River bench")
        self.keep("Undated", "Wrote this later.", None, happened=False, place="river BENCH")
        self.keep("Last year", "Too early.", datetime(2025, 12, 22, tzinfo=UTC))
        self.book.record_visit(visits.reported_visit(PLANET["uid"], PLANET["server"], "Aster", datetime(2026, 12, 24, 9, tzinfo=UTC),
                                                     "Sample Berry", "Loved it", gifted_on=None, time_zone=None, gift_source="player_report"))
        self.book.record_day_gift(visits.reported_visit(PLANET["uid"], PLANET["server"], "Brook", None, "Pear", "",
                                                        gifted_on=datetime(2026, 12, 25).date(), time_zone="Europe/Berlin",
                                                        gift_source="player_report"))
        self.book.record_cooking_report(cooking_progress.CookingReport(**PLANET, report_id="evening", chef_level=7, cooked_total=120,
                                                                       observed_at=datetime(2026, 12, 26, 20, tzinfo=UTC)))
        self.book.record_recipe_book([recipe_book.ReportedMark(**PLANET, recipe_id="recipe.1", name="Fruit Tart", mark="learned",
                                                        observed_at=datetime(2026, 12, 26, 20, tzinfo=UTC)),
                                      recipe_book.ReportedMark(**PLANET, recipe_id="recipe.2", name="Pear Pie", mark="learned",
                                                        observed_at=datetime(2026, 12, 26, 20, tzinfo=UTC)),
                                      recipe_book.ReportedMark(**PLANET, recipe_id="recipe.3", name="Locked Cake", mark="locked",
                                                        observed_at=datetime(2026, 12, 26, 20, tzinfo=UTC))])
        self.book.record_museum_donations([museum.ReportedDonation(**PLANET, creature_id="critter.1", name="Frost Trout", mark="donated",
                                                        source="player_report", observed_at=datetime(2026, 12, 27, 8, tzinfo=UTC))])
        self.book.record_collection(CollectionEntry(**PLANET, entry_id="critter.9", name="Moon Moth", state="discovered",
                                                    category="creatures", observed_at=datetime(2026, 12, 22, 21, tzinfo=UTC)))
        server.save_goal(id="lantern", title="Lanterns at the bench", done=True)
        server.save_goal(id="old", title="An old goal", done=False)
        self.book.finish_goal("old")
        with self.book.open() as db:
            db.execute("INSERT INTO goals VALUES ('ancient','Restored finished goal',3,NULL,1)")
        for at, level in (("2026-12-20T10:00:00Z", 8), ("2026-12-27T10:00:00Z", 9)):
            self.book.remember({"role": PLANET, "source": "HoYoLAB Planet Card", "observed_at": at,
                                "facts": {"profile": {"level": level}}})
        now = datetime.now(UTC)
        undated = await self.call("what_did_i_do", {"planet": PLANET, "before": WEEK[1].isoformat()})
        self.assertEqual(datetime.fromisoformat(undated["window"]["since"]), WEEK[1] - timedelta(days=7))
        self.assertEqual((await self.call("what_did_i_do", {}))["status"], "week")
        answer = await self.call("what_did_i_do", {"since": (now - timedelta(minutes=5)).isoformat(), "planet": PLANET})
        self.assertEqual([event["title"] for event in answer["sections"]["goals_finished"]["events"]], ["Lanterns at the bench", "An old goal"])
        self.assertIn("1 finished goal(s) have no saved finish date", answer["sections"]["goals_finished"]["undated"])

        answer = await self.week()
        sections = answer["sections"]
        titles = [event["title"] for event in sections["pages"]["events"]]
        self.assertEqual(titles, ["River bench"])
        self.assertEqual(sections["pages"]["events"][0]["when_is"], "when it happened")
        self.assertEqual([(row["place"], row["pages"]) for row in sections["pages"]["places"]], [("River bench", 1)])
        self.assertEqual([event["neighbor"] for event in sections["gifts_and_visits"]["events"]], ["Aster", "Brook"])
        self.assertEqual(sections["gifts_and_visits"]["events"][1]["precision"], "day")
        self.assertEqual(sections["cooking"]["events"][0]["chef_level"], 7)
        self.assertEqual(sections["cooking"]["events"][1]["names"], ["Fruit Tart", "Pear Pie"])
        self.assertEqual(sections["cooking"]["events"][0]["when_is"], "when it was only written down")
        self.assertEqual(sections["donations"]["events"][0]["names"], ["Frost Trout"])
        self.assertEqual(sections["discoveries"]["events"][0]["names"], ["Moon Moth"])
        self.assertEqual(sections["profile"]["status"], "compared")
        self.assertEqual(sections["profile"]["changes"][0]["delta"], 1)
        self.assertEqual(answer["nothing_saved"], ["No goals were marked finished on these days."])
        self.assertIn("never fill it in", answer["reading_the_dates"])

    async def test_a_page_written_down_later_shows_both_dates_and_an_undated_page_shows_only_the_save(self):
        saved = datetime.now(UTC) - timedelta(days=1)
        happened = saved - timedelta(days=3)
        for entry in (self.keep("Told later", "It was Sunday.", happened), self.keep("Just now", "Today.", None, happened=False)):
            with self.book.open() as db:
                db.execute("UPDATE journal_pages SET recorded_at=? WHERE id=?", (saved.isoformat(), entry))
        answer = await self.call("what_did_i_do", {"since": (happened - timedelta(days=1)).isoformat(), "planet": PLANET})
        told, undated = answer["sections"]["pages"]["events"]
        self.assertEqual((told["when_is"], told["when"], told["saved_at"]), ("when it happened", happened.isoformat(), saved.isoformat()))
        self.assertEqual((undated["when_is"], undated["when"]), ("when it was only written down", saved.isoformat()))
        self.assertNotIn("saved_at", undated)

    async def test_a_year_ago_is_told_from_pages_when_no_reading_reaches_back(self):
        self.book.remember({"role": PLANET, "source": "HoYoLAB Planet Card", "observed_at": "2026-12-27T10:00:00Z",
                            "facts": {"profile": {"level": 9}}})
        for number in range(1, 8):
            self.keep(f"Page {number}", "The bench was bare.", datetime(2025, 12, number, tzinfo=UTC), planet=number % 2 == 0)
        self.keep("Pictured", "Look at it.", datetime(2025, 10, 1, tzinfo=UTC), image=test_journal_pages.PNG)
        self.keep("Secret", "TOP SECRET WORDS", datetime(2025, 12, 4, tzinfo=UTC), private=True)
        self.keep("After the reading", "Later.", datetime(2026, 12, 28, tzinfo=UTC))
        ago = {**PLANET, "since": "2025-12-06T00:00:00Z"}
        told = (await self.call("get_progress_timeline", ago))["pages_from_then"]
        self.assertEqual([page["title"] for page in told["pages"]], ["Pictured", "Page 5", "Page 6", "Page 7"])
        self.assertEqual(told["pages_before_first_reading"], 8)
        self.assertEqual({page["journal"] for page in told["pages"]}, {"personal", "fixture/200"})
        self.assertNotIn("SECRET", json.dumps(told))
        start = (await self.call("get_progress_timeline", {**PLANET}))["pages_from_then"]
        self.assertEqual([page["title"] for page in start["pages"]], ["Pictured", "Page 1", "Page 2", "Page 3"])
        # Once a reading reaches back that far, the readings answer on their own.
        self.book.remember({"role": PLANET, "source": "HoYoLAB Planet Card", "observed_at": "2025-12-05T10:00:00Z",
                            "facts": {"profile": {"level": 2}}})
        self.assertNotIn("pages_from_then", await self.call("get_progress_timeline", ago))

    async def test_private_pages_stay_out_even_from_the_counts(self):
        self.keep("Open", "Fine to tell.", datetime(2026, 12, 22, tzinfo=UTC))
        self.keep("Secret", "TOP SECRET WORDS", datetime(2026, 12, 23, tzinfo=UTC), private=True, place="Hidden hollow")
        self.keep("Mine", "Personal note.", datetime(2026, 12, 24, tzinfo=UTC), planet=False)
        answer = await self.week()
        self.assertNotIn("SECRET", json.dumps(answer))
        self.assertNotIn("Hidden hollow", json.dumps(answer))
        self.assertEqual(answer["sections"]["pages"]["total"], 2)
        self.assertEqual({event["journal"] for event in answer["sections"]["pages"]["events"]}, {"fixture/200", "personal"})

    async def test_what_was_never_recorded_is_said_plainly_and_nothing_is_made_up(self):
        self.keep("Only a page", "Just this.", datetime(2026, 12, 22, tzinfo=UTC))
        answer = await self.week()
        self.assertEqual(answer["at_a_glance"], {"pages": 1, "profile_compared": False})
        self.assertIn("No museum donations were saved for these days.", answer["nothing_saved"])
        self.assertIn("No profile reading is saved yet", " ".join(answer["nothing_saved"]))
        self.assertEqual(set(answer["sections"]), {"pages"})
        empty = await self.week(section="cooking")
        self.assertEqual(empty["sections"]["cooking"], {"total": 0, "events": []})

    async def test_a_long_busy_stretch_fits_and_the_rest_is_one_call_away(self):
        for day in range(1, 21):
            self.keep(f"Page {day:02}", "Long words. " * 80, datetime(2026, 12, 21, 8, tzinfo=UTC) + timedelta(hours=day))
        answer = await self.week()
        part = answer["sections"]["pages"]
        self.assertEqual((part["total"], len(part["events"]), part["more"]), (20, 6, 14))
        self.assertTrue(all(event["words_shortened"] for event in part["events"]))
        self.assertLess(len(json.dumps(answer)), 8000)
        # The opening look reaches from the first page to the last. Reading on starts at the beginning and keeps the order.
        titles = [event["title"] for event in part["events"]]
        self.assertEqual((titles[0], titles[-1]), ("Page 01", "Page 20"))
        self.assertEqual(titles, sorted(set(titles)))
        self.assertNotIn("by_month", part)
        self.assertTrue(part["shown"].startswith("6 of 20, "), part["shown"])
        rest = await self.week(limit=10, **part["see_more"])
        self.assertEqual([event["title"] for event in rest["sections"]["pages"]["events"]][:2], ["Page 01", "Page 02"])
        self.assertEqual(list(rest["sections"]), ["pages"])
        self.assertEqual(rest["sections"]["pages"]["see_more"]["offset"], 10)

    async def test_a_season_is_told_from_all_its_months(self):
        for month, pages in ((9, 9), (10, 3), (11, 1)):
            for day in range(1, pages + 1):
                self.keep(f"{month}-{day}", "A page.", datetime(2026, month, day, 12, tzinfo=UTC))
        season = {"since": "2026-09-01T00:00:00+00:00", "before": "2026-12-01T00:00:00+00:00", "planet": PLANET}
        part = (await self.call("what_did_i_do", season))["sections"]["pages"]
        self.assertEqual(part["by_month"], {"2026-09": 9, "2026-10": 3, "2026-11": 1})
        self.assertEqual([event["title"] for event in part["events"]][::5], ["9-1", "11-1"])
        self.assertEqual((part["total"], part["more"]), (13, 7))
        latest = (await self.call("what_did_i_do", {**season, "limit": 1}))["sections"]["pages"]
        self.assertEqual([event["title"] for event in latest["events"]], ["11-1"])

    async def test_the_only_planet_is_used_and_several_planets_are_asked_about(self):
        self.book.record_bag_counts(**PLANET, counts={"crop.1": 1}, observed_at=WHEN)
        self.keep("Mine", "One planet.", datetime(2026, 12, 22, tzinfo=UTC))
        answer = await self.call("what_did_i_do", {"since": WEEK[0].isoformat(), "before": WEEK[1].isoformat()})
        self.assertEqual(answer["planet"], PLANET)
        self.book.record_bag_counts(uid="300", server="fixture", counts={"crop.1": 1}, observed_at=WHEN)
        asked = await self.call("what_did_i_do", {"since": WEEK[0].isoformat(), "before": WEEK[1].isoformat()})
        self.assertEqual(asked["status"], "choose_planet")
        self.assertEqual([row["uid"] for row in asked["planets"]], ["200", "300"])

    async def test_without_any_planet_only_the_personal_journal_and_goals_speak(self):
        self.keep("Mine", "Personal.", datetime(2026, 12, 22, tzinfo=UTC), planet=False)
        answer = await self.call("what_did_i_do", {"since": WEEK[0].isoformat(), "before": WEEK[1].isoformat()})
        self.assertEqual(set(answer["sections"]), {"pages"})
        self.assertIn("No planet was chosen", answer["planet_note"])
        self.assertNotIn("No museum donations", " ".join(answer["nothing_saved"]))

    async def test_a_backwards_stretch_is_refused(self):
        with self.assertRaisesRegex(Exception, "earlier than before"):
            await self.week(since=WEEK[1].isoformat(), before=WEEK[0].isoformat())


class FindingThem(unittest.IsolatedAsyncioTestCase):
    async def test_both_questions_reach_their_tools_from_the_opening_words(self):
        opening = server.instructions[:2000]
        tools = {tool.name: tool for tool in await server.mcp.list_tools()}
        for name in ("change_bag_by_name", "what_did_i_do"):
            with self.subTest(tool=name):
                self.assertIn(name, opening)
                self.assertIn(name, tools)
        self.assertTrue(tools["what_did_i_do"].annotations.readOnlyHint)
        for cue in ("3 strawberries", "two eggs", "Eier verbraucht"):
            self.assertIn(cue, tools["change_bag_by_name"].description)
        for cue in ("last week", "diese Woche"):
            self.assertIn(cue, tools["what_did_i_do"].description)


if __name__ == "__main__":
    unittest.main()


# The hosted server runs the same questions against PostgreSQL. These run only with a disposable database.
import os
import test_community
from petit_mcp.community import READ, WRITE, CommunityJournal
from petit_mcp.submitted import SubmittedCard

NEEDS_DATABASE = unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")


class HostedKeepUp(unittest.IsolatedAsyncioTestCase):
    Hosted = test_community.HostedPlayerJourney
    setUp, running, token, call = Hosted.setUp, Hosted.running, Hosted.token, Hosted.call

    def start(self):
        self.player = str(uuid4())
        self.writer = self.token(self.player, f"{READ} {WRITE}")
        self.reader = self.token(self.player, READ)
        self.names = patch("petit_mcp.catalogue.fetch", side_effect=self.fetch)
        self.names.start()
        self.addCleanup(self.names.stop)

    async def fetch(self, path, **params):
        return {"status": "ok", "source": "fixture", "data": list(INDEX)}

    async def answer(self, name, arguments=None, *, access=None, failing=False):
        result = await self.call(access or self.writer, name, arguments)
        self.assertEqual(result["isError"], failing, result)
        if failing:
            return result["content"][0]["text"]
        return result.get("structuredContent") or json.loads(result["content"][0]["text"])

    async def bag(self, at=WHEN, **counts):
        await self.answer("record_bag_counts", {**PLANET, "counts": counts, "observed_at": at.isoformat()})

    async def counts(self):
        rows = (await self.answer("list_ingredient_counts", {**PLANET}))["counts"]
        return {row["item_id"]: row["quantity"] for row in rows}

    async def change(self, rows, change_id=None):
        return await self.answer("change_bag_by_name", {**PLANET, "changes": said(*rows), "change_id": str(change_id or uuid4())})

    @NEEDS_DATABASE
    async def test_the_hosted_bag_follows_repeats_once_and_takes_a_mistake_back(self):
        self.start()
        async with self.running():
            await self.bag(**{"crop.1": 4, "item.3": 5, "crop.2": 30})
            change_id = uuid4()
            first = await self.change([("pumpkins", "gained", 3), ("eggs", "used", 2), ("berry", "gained", 1), ("wheat", "used", 31)], change_id)
            self.assertEqual(first["status"], "partly_saved")
            self.assertEqual({row["name"]: row["status"] for row in first["stacks"]},
                             {"Pumpkin": "saved", "Egg": "saved", "Berry": "count_needed", "Wheat": "not_saved"})
            self.assertEqual(await self.counts(), {"crop.1": 7, "item.3": 3, "crop.2": 30})
            again = await self.change([("pumpkins", "gained", 3), ("eggs", "used", 2), ("berry", "gained", 1), ("wheat", "used", 31)], change_id)
            self.assertEqual((again["status"], again["stacks"]), ("already_applied", first["stacks"]))
            self.assertEqual((await self.counts())["crop.1"], 7)
            await self.bag(datetime.now(UTC), **{"item.3": 9})
            undone = await self.answer("undo_bag_change", {**PLANET, "change_id": str(change_id)})
            self.assertEqual(undone["status"], "partly_taken_back")
            self.assertEqual(await self.counts(), {"crop.1": 4, "item.3": 9, "crop.2": 30})
            self.assertEqual(undone["left_alone"][0]["name"], "Egg")
            self.assertEqual((await self.answer("undo_bag_change", {**PLANET, "change_id": str(change_id)}))["status"], "already_taken_back")
            retry = await self.change([("pumpkins", "gained", 3), ("eggs", "used", 2), ("berry", "gained", 1), ("wheat", "used", 31)], change_id)
            self.assertEqual(retry["status"], "taken_back")
            self.assertEqual((await self.counts())["crop.1"], 4)

    @NEEDS_DATABASE
    async def test_a_hosted_screenshot_count_comes_back_as_a_screenshot_and_other_players_are_untouched(self):
        self.start()
        stranger = self.token(str(uuid4()), f"{READ} {WRITE}")
        async with self.running():
            await self.answer("record_bag_counts", {**PLANET, "counts": {"crop.1": 4}, "observed_at": WHEN.isoformat(), "source": "screenshot"})
            change_id = uuid4()
            await self.change([("pumpkin", "gained", 3)], change_id)
            rows = (await self.answer("list_ingredient_counts", {**PLANET}))["counts"]
            self.assertEqual((rows[0]["quantity"], rows[0]["source"]), (7, "player_report"))
            self.assertEqual((await self.answer("undo_bag_change", {**PLANET, "change_id": str(change_id)}, access=stranger))["status"], "unknown_change")
            await self.answer("undo_bag_change", {**PLANET, "change_id": str(change_id)})
            rows = (await self.answer("list_ingredient_counts", {**PLANET}))["counts"]
            self.assertEqual((rows[0]["quantity"], rows[0]["source"], rows[0]["observed_at"][:19]), (4, "screenshot", WHEN.isoformat()[:19]))
            self.assertEqual((await self.answer("list_ingredient_counts", {**PLANET}, access=stranger))["counts"], [])

    @NEEDS_DATABASE
    async def test_reading_access_cannot_change_the_bag_and_a_reviewed_clear_removes_the_undo_record(self):
        self.start()
        async with self.running():
            await self.bag(**{"crop.1": 4})
            await self.answer("change_bag_by_name", {**PLANET, "changes": said(("pumpkin", "gained", 1)), "change_id": str(uuid4())},
                              access=self.reader, failing=True)
            change_id = uuid4()
            await self.change([("pumpkin", "gained", 1)], change_id)
            reviewed = await self.answer("export_workspace_data")
            cleared = await self.answer("clear_workspace_data", {"expected_workspace": reviewed["workspace_id"], "reviewed_revision": reviewed["revision"]})
            self.assertEqual(cleared["status"], "cleared_reviewed_data")
            self.assertEqual((await self.answer("undo_bag_change", {**PLANET, "change_id": str(change_id)}))["status"], "unknown_change")

    @NEEDS_DATABASE
    async def test_the_hosted_week_joins_every_source_and_keeps_private_pages_out(self):
        self.start()
        journal = CommunityJournal(self.settings)
        async with self.running():
            def day(number, hour=12):
                return datetime(2026, 12, number, hour, tzinfo=UTC).isoformat()
            kept = await self.answer("remember_journal_page", {"entry_id": str(uuid4()), "title": "River bench", "player_text": "I moved the bench.",
                                     "happened_at": day(22), "planet": PLANET, "place": "River bench"})
            hidden = await self.answer("remember_journal_page", {"entry_id": str(uuid4()), "title": "Secret", "player_text": "TOP SECRET WORDS",
                                       "happened_at": day(23), "planet": PLANET, "place": "Hidden hollow"})
            await self.answer("remember_journal_page", {"entry_id": str(uuid4()), "title": "Mine", "player_text": "Personal.", "happened_at": day(24)})
            async with journal.connect() as conn:
                await conn.execute("UPDATE petit_journal_pages SET recall=false WHERE entry_id=%s", (hidden["entry_id"],))
            await self.answer("record_neighbor_visit", {**PLANET, "name": "Aster", "visited_at": day(24, 9), "gift": "Sample Berry", "note": "Loved it"})
            await self.answer("record_neighbor_visit", {**PLANET, "name": "Brook", "gifted_on": "2026-12-25", "time_zone": "Europe/Berlin", "gift": "Pear"})
            await self.answer("record_cooking_report", {"report": {**PLANET, "report_id": "evening", "chef_level": 7, "cooked_total": 120,
                                                                    "observed_at": day(26, 20)}})
            await self.answer("record_recipe_book", {"entries": [{**PLANET, "recipe_id": "recipe.1", "name": "Fruit Tart", "mark": "learned",
                                                                   "observed_at": day(26, 20)}]})
            await self.answer("record_museum_donations", {"entries": [{**PLANET, "creature_id": "critter.1", "name": "Frost Trout",
                                                                        "mark": "donated", "source": "player_report", "observed_at": day(27, 8)}]})
            await self.answer("record_collection_entry", {**PLANET, "entry_id": "critter.9", "name": "Moon Moth", "state": "discovered",
                                                           "category": "creatures", "observed_at": day(22, 21)})
            await self.answer("save_goal", {"id": "lantern", "title": "Lanterns", "done": True})
            await self.answer("save_goal", {"id": "bench", "title": "Move the bench"})
            await self.answer("finish_goal", {"id": "bench"})
            await self.answer("save_goal", {"id": "roof", "title": "Fix the roof"})
            await self.answer("edit_goal", {"id": "roof", "changes": {"done": True}})
            await self.answer("edit_goal", {"id": "roof", "changes": {"done": False}})
            async with journal.connect() as conn:
                await conn.execute("UPDATE petit_goals SET done=true WHERE id='roof' AND player=%s", (self.player,))
            for at, level in (("2026-12-20T10:00:00Z", 8), ("2026-12-27T10:00:00Z", 9)):
                await journal.share(self.player, SubmittedCard.model_validate(
                    {"role": PLANET, "source": "HoYoLAB Planet Card", "observed_at": at, "facts": {"profile": {"level": level}}}))

            earlier = await self.answer("remember_journal_page", {"entry_id": str(uuid4()), "title": "Bare field", "player_text": "Only grass.",
                                        "happened_at": "2025-12-20T10:00:00Z", "planet": PLANET})
            ago = await self.answer("get_progress_timeline", {**PLANET, "since": "2025-12-27T00:00:00Z"}, access=self.reader)
            self.assertEqual([page["entry_id"] for page in ago["pages_from_then"]["pages"]], [earlier["entry_id"]])
            since_reading = await self.answer("get_progress_timeline", {**PLANET, "since": "2026-12-21T00:00:00Z"}, access=self.reader)
            self.assertNotIn("pages_from_then", since_reading)

            now = datetime.now(UTC)
            today = await self.answer("what_did_i_do", {"since": (now - timedelta(minutes=5)).isoformat()}, access=self.reader)
            self.assertEqual(sorted(event["title"] for event in today["sections"]["goals_finished"]["events"]), ["Lanterns", "Move the bench"])
            self.assertIn("1 finished goal(s) have no saved finish date", today["sections"]["goals_finished"]["undated"])
            exported = await self.answer("export_workspace_data", {}, access=self.reader)
            goals = {goal["id"]: goal for goal in exported["records"]["goals"]}
            for event in today["sections"]["goals_finished"]["events"]:
                self.assertEqual(datetime.fromisoformat(goals[event["goal_id"]]["finished_at"]),
                                 datetime.fromisoformat(event["when"]))
            self.assertNotIn("finished_at", goals["roof"])

            week = await self.answer("what_did_i_do", {"since": WEEK[0].isoformat(), "before": WEEK[1].isoformat()}, access=self.reader)
            sections = week["sections"]
            self.assertEqual(week["planet"], PLANET)
            self.assertNotIn("SECRET", json.dumps(week))
            self.assertNotIn("Hidden hollow", json.dumps(week))
            self.assertEqual([(event["title"], event["journal"]) for event in sections["pages"]["events"]],
                             [("River bench", "fixture/200"), ("Mine", "personal")])
            self.assertEqual(sections["pages"]["places"][0]["place"], "River bench")
            self.assertEqual([(e["neighbor"], e.get("precision")) for e in sections["gifts_and_visits"]["events"]], [("Aster", None), ("Brook", "day")])
            self.assertEqual(sections["cooking"]["events"][0]["chef_level"], 7)
            self.assertEqual(sections["cooking"]["events"][1]["names"], ["Fruit Tart"])
            self.assertEqual(sections["donations"]["events"][0]["names"], ["Frost Trout"])
            self.assertEqual(sections["discoveries"]["events"][0]["names"], ["Moon Moth"])
            self.assertEqual((sections["profile"]["status"], sections["profile"]["changes"][0]["delta"]), ("compared", 1))
            self.assertEqual(week["nothing_saved"], ["No goals were marked finished on these days."])
            self.assertEqual(kept["status"], "saved")

            rest = await self.answer("what_did_i_do", {"since": WEEK[0].isoformat(), "before": WEEK[1].isoformat(), "section": "pages",
                                                       "limit": 1, "offset": 1}, access=self.reader)
            self.assertEqual([event["title"] for event in rest["sections"]["pages"]["events"]], ["Mine"])

    @NEEDS_DATABASE
    async def test_a_player_with_several_planets_is_asked_which_and_another_player_sees_nothing(self):
        self.start()
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        async with self.running():
            await self.bag(**{"crop.1": 1})
            await self.answer("record_bag_counts", {"uid": "300", "server": "fixture", "counts": {"crop.1": 1}, "observed_at": WHEN.isoformat()})
            window = {"since": WEEK[0].isoformat(), "before": WEEK[1].isoformat()}
            asked = await self.answer("what_did_i_do", window, access=self.reader)
            self.assertEqual((asked["status"], [row["uid"] for row in asked["planets"]]), ("choose_planet", ["200", "300"]))
            await self.answer("record_neighbor_visit", {**PLANET, "name": "Aster", "visited_at": datetime(2026, 12, 24, 9, tzinfo=UTC).isoformat()})
            mine = await self.answer("what_did_i_do", {**window, "planet": PLANET}, access=self.reader)
            theirs = await self.answer("what_did_i_do", {**window, "planet": PLANET}, access=other)
            self.assertEqual(mine["at_a_glance"].get("gifts_and_visits"), 1)
            self.assertNotIn("gifts_and_visits", theirs["at_a_glance"])

    @NEEDS_DATABASE
    async def test_both_questions_reach_their_tools_from_the_hosted_introduction(self):
        from mcp import ClientSession
        from mcp.client.streamable_http import streamable_http_client
        self.start()
        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + self.writer
            async with streamable_http_client("https://community.example.test/mcp", http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    hello = await session.initialize()
                    offered = {tool.name for tool in (await session.list_tools()).tools}
        for name in ("change_bag_by_name", "undo_bag_change", "what_did_i_do"):
            self.assertIn(name, offered)
        for name in ("change_bag_by_name", "what_did_i_do"):
            self.assertIn(name, (hello.instructions or "")[:2000])
