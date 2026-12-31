"""A checklist for the coming days, through both MCP servers with synthetic journals."""

from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import my_week, server, week
from petit_mcp.community import CommunityJournal, READ
import test_community
from test_personal_answers import call
from test_spare_and_catch_up import ROLE, STAMP

TOOL = "plan_my_week"
START = {"starting": "2026-12-28"}
EVENTS = [
    {"id": "festival", "name": {"eng": "Festival"}, "start": "2026-12-16", "end": "2026-12-28"},
    {"id": "fireworks", "name": {"eng": "Fireworks"}, "start": "2026-12-31", "end": "2027-01-04T05:59:59+08:00", "rewards": {"eng": "Sparks"}},
    {"id": "tea", "name": {"eng": "Tea"}, "start": "2026-12-04", "untilClaimed": "yes"},
    {"id": "season", "name": {"eng": "Season"}, "start": "2026-12-04", "end": "2027-02-22"},
    {"id": "later", "name": {"eng": "Later"}, "start": "2027-01-13", "end": "2027-02-24"}]
NEIGHBORS = [{"kind": "neighbor", "id": f"neighbor.{number}", "slug": name.lower(), "name": {"eng": name}, "birthday": {"value": birthday}}
             for number, (name, birthday) in enumerate([("Cove", {"month": 12, "day": 31}), ("Dawn", {"month": 6, "day": 1}), ("Vale", None)])]


class OptionalPlanetRead(unittest.TestCase):
    def test_only_saved_planet_is_named_in_the_result(self):
        @week.optional_planet_tool(lambda: [{"uid": "42", "server": "garden"}])
        def read(uid=None, server=None):
            return {"role": {"uid": uid, "server": server}}

        result = read()

        self.assertEqual(result["role"], {"uid": "42", "server": "garden"})
        self.assertIn("UID 42, game server garden", result["planet_used"])

    def test_multiple_planets_return_a_choice_without_using_either(self):
        roles = [{"uid": "42", "server": "garden"}, {"uid": "43", "server": "hill"}]

        @week.optional_planet_tool(lambda: roles)
        def read(uid=None, server=None):
            return {"role": {"uid": uid, "server": server}}

        result = read()

        self.assertEqual(result["status"], "choose_planet")
        self.assertEqual(result["planets"], roles)

    def test_no_saved_planet_returns_a_getting_started_action(self):
        @week.optional_planet_tool(lambda: [])
        def read(uid=None, server=None):
            return {"role": {"uid": uid, "server": server}}

        result = read()

        self.assertEqual(result["status"], "no_saved_planet")
        self.assertIn("Connect a planet", result["action"])

    def test_explicit_planet_keeps_the_existing_result_shape(self):
        @week.optional_planet_tool(lambda: self.fail("explicit planet should not read saved roles"))
        def read(uid=None, server=None):
            return {"role": {"uid": uid, "server": server}}

        self.assertEqual(read("42", "garden"), {"role": {"uid": "42", "server": "garden"}})


def roster(*names):
    return {"status": "observed", "observed_at": STAMP, "entries": [{"name": name} for name in names], "unnamed_rows": 0}


class PublicTables(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.requests, self.down = [], set()

        async def public(path, **params):
            self.requests.append((path, params))
            if path in self.down:
                return {"status": "unavailable", "source": "fixture"}
            data = {"/datasets/events": {"sections": [{"rows": EVENTS}]}, "/neighbor": NEIGHBORS}[path]
            return {"status": "ok", "source": "fixture", "data": data}

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=public))


class MyWeek(PublicTables):
    def setUp(self):
        super().setUp()
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": self.enterContext(TemporaryDirectory())}))

    def residents(self, *names):
        server.journal().remember({"role": ROLE, "source": "fixture", "observed_at": STAMP, "facts": {"neighbors": roster(*names)}})

    async def test_deadlines_birthdays_and_wishes_become_one_dated_list(self):
        self.residents("Cove", "Dawn", "Vale")
        await call("save_goal", {"id": "pond", "title": "Rebuild the pond", "priority": 4})

        answer = await call(TOOL, START)

        self.assertEqual([(item["kind"], item.get("name") or item["title"], item.get("on") or item.get("by")) for item in answer["items"]],
                         [("event_ends", "Festival", "2026-12-28"), ("birthday", "Cove", "2026-12-31"),
                          ("event_starts", "Fireworks", "2026-12-31"), ("claim_rewards", "Tea", None), ("own_goal", "Rebuild the pond", None)])
        self.assertEqual([row["name"] for row in answer["running_longer"]], ["Season"])
        # Vale's birthday is not published, which is no promise that it falls outside this week.
        self.assertEqual(answer["unknown"], ["Resident birthdays that could not be checked: 1."])

    async def test_a_tick_is_found_again_on_a_later_day(self):
        self.residents("Cove")
        items = {item.get("name"): item for item in (await call(TOOL, START))["items"]}
        self.assertEqual({item["saved"] for item in items.values()}, {False})
        for name in ("Festival", "Fireworks", "Cove"):
            await call("save_goal", {"id": items[name]["id"], "title": name})
        for name in ("Festival", "Fireworks"):
            await call("finish_goal", {"id": items[name]["id"]})

        later = await call(TOOL, {"starting": "2027-01-01"})

        # The source event and the official activity both show at this date; find the saved source event by name.
        running = next(item for item in later["items"] if item.get("name") == "Fireworks")
        self.assertEqual((running["kind"], running["name"], running["done"]), ("event_ends", "Fireworks", True))
        self.assertEqual(running["by_utc"], "2027-01-03T21:59:59+00:00")
        self.assertEqual([(row["title"], row["done"]) for row in later["day_has_passed"]], [("Festival", True), ("Cove", False)])
        self.assertNotIn("Cove", str(later["items"]))

    async def test_week_includes_official_activity_deadlines_and_published_timing(self):
        self.residents("Cove")
        answer = await call(TOOL, {"starting": "2026-12-31"})
        activities = [item for item in answer["items"] if item.get("kind") in {"event_starts", "event_ends"}
                      and item.get("announcement_url") == "https://www.hoyolab.com/article/47991532"]
        self.assertEqual(len(activities), 4)
        bazaar = next(item for item in activities if item["name"] == "Bazaar Fireworks Show")
        self.assertIn("23:58", bazaar["when"])
        self.assertIn("Server Time", bazaar["when"])
        self.assertIn("Galactic Bazaar", bazaar["rewards"])

    async def test_what_did_not_load_stays_unknown(self):
        answer = await call(TOOL, START)
        self.assertIn("no roster", answer["unknown"][0])
        self.assertIn("Festival", str(answer["items"]))

        self.residents("Cove")
        self.down = {"/datasets/events", "/neighbor"}
        answer = await call(TOOL, START)
        self.assertEqual((answer["items"], len(answer["unknown"])), ([], 2))

    async def test_public_requests_carry_only_a_language(self):
        self.residents("Cove")
        await call("save_goal", {"id": "secret", "title": "Private wish"})
        await call(TOOL, {**START, "language": "deu"})
        self.assertEqual({path for path, _ in self.requests}, {"/datasets/events", "/neighbor"})
        self.assertTrue(all(set(params) == {"langs"} for _, params in self.requests), self.requests)

    def test_every_name_makes_a_goal_id(self):
        for name in ("Jingle! It's Starry Surprise Day!", "星願節", "é", "x" * 200):
            with self.subTest(name=name):
                self.assertRegex(my_week.item_id("birthday", name, "2026-12-28T05:59:59+08:00"), r"^[a-z0-9][a-z0-9-]{0,63}$")


class HostedWeek(PublicTables):
    async def test_each_player_sees_their_own_residents_and_ticks(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)

        async def goals(journal, player):
            return [{"id": "week-event-festival-2026-12-28", "title": "Festival", "priority": 3, "minutes": None, "done": 1}] if player == "one" else []

        async def residents(journal, player, uid, server):
            return roster("Cove" if player == "one" else "Dawn")

        with patch.object(CommunityJournal, "list", goals), patch.object(CommunityJournal, "roster", residents):
            async with hosted.running():
                async def ask(player):
                    result = await hosted.call(hosted.token(player, READ), TOOL, {"planet": ROLE, **START})
                    self.assertFalse(result["isError"], result)
                    return result["structuredContent"]["items"]

                one, two = await ask("one"), await ask("two")

        self.assertEqual([(item["name"], item["done"]) for item in one[:2]], [("Festival", True), ("Cove", False)])
        self.assertEqual([item["name"] for item in two if item["kind"] == "birthday" or item["done"]], [])


if __name__ == "__main__":
    unittest.main()
