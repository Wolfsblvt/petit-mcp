"""Something bigger over several days, through both MCP servers with synthetic journals."""

from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import projects, server
from petit_mcp.community import CommunityJournal, READ
import test_community
from test_achievements import row
from test_personal_answers import call
from test_spare_and_catch_up import ROLE, STAMP

TOOL = "plan_bigger_project"
START = {"starting": "2026-12-28", "days": 3}


def house(level, name, unlock, dough):
    return {"level": level, "house": {"eng": name}, "unlock": {"eng": unlock}, "days": 1, "storage": 50 * level,
            "interior": {"eng": "Rooms"}, "cost": [{"name": {"eng": "Dough"}, "qty": dough}]}


def threshold(track, count):
    return {"category": {"eng": track}, "count": count, "reward": [{"name": {"eng": "Omni-Voucher"}, "qty": 10}]}


PUBLIC = {
    "/datasets/omnidex": {"sections": [
        {"id": "collection-milestones", "rows": [threshold("Fish", 30), threshold("Fish", 60), threshold("Insects", 12)]},
        {"id": "archivist-ranks", "rows": [{"score": 100, "rank": 1, "title": {"eng": "Archivist"}}]}]},
    "/datasets/achievements": {"sections": [{"rows": [
        row("Recipe Supplier", "Discover more recipes", 5), row("Recipe Supplier", "Discover more recipes", 20, 200, 2)]}]},
    "/datasets/upgrades": {"sections": [{"id": "my-house", "rows": [
        house(2, "Small Cottage", "No Home Rating needed", 1200), house(3, "Charming Cottage", "Reach a Home Rating of 350", 5000),
        house(5, "Cozy Villa", "Reach a Home Rating of 1,000", 150000)]}]},
}
EVENTS = {"status": "ok", "events": [
    {"name": "Festival", "starts": "2026-12-16", "ends": "2026-12-28", "window": "listed_current"},
    {"name": "Season", "starts": "2026-12-04", "ends": "2027-02-22", "window": "listed_current"},
    {"name": "Fireworks", "starts": "2026-12-30", "ends": "2027-01-04", "window": "upcoming"},
    {"name": "Far away", "starts": "2027-01-13", "ends": "2027-02-24", "window": "upcoming"}]}


class PublicTables(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.requests = []

        async def public(path, **params):
            self.requests.append((path, params))
            return {"status": "ok", "source": "fixture", "data": PUBLIC[path]}

        async def events(starting, limit, language):
            return EVENTS

        self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=public))
        self.enterContext(patch("petit_mcp.catalogue.event_calendar", side_effect=events))


class BiggerProjects(PublicTables):
    def setUp(self):
        super().setUp()
        self.enterContext(patch.dict("os.environ", {"PETIT_STATE_DIR": self.enterContext(TemporaryDirectory())}))
        self.book = server.journal()

    async def test_the_players_own_goal_leads_and_a_short_one_fits_beside(self):
        await call("save_goal", {"id": "pond", "title": "Rebuild the pond garden", "priority": 2, "minutes": 240})
        await call("save_goal", {"id": "path", "title": "Finish the path", "priority": 5, "minutes": 15})

        answer = await call(TOOL, {**START, "minutes_per_day": 60})

        first = answer["projects"][0]
        self.assertEqual((first["title"], first["minutes_per_day"], first["needs_days"]), ("Rebuild the pond garden", 80, 4))
        self.assertEqual([goal["title"] for goal in answer["fits_beside"]["goals"]], ["Finish the path"])

    async def test_a_dated_home_rating_becomes_shares_and_an_order_day(self):
        self.book.remember({"source": "Battle Chronicle", "role": ROLE, "observed_at": STAMP,
                        "facts": {"record_card": {"home_rating": 850}}})

        home = (await call(TOOL, {**START, "likes": "home"}))["projects"][0]

        self.assertEqual((home["title"], home["remaining"], home["evidence"]["observed_at"]), ("Cozy Villa", 150, STAMP))
        # Building takes a day, so the points are due before the last one.
        self.assertEqual([(day["date"], day["aim"]) for day in home["days"]], [("2026-12-28", 75), ("2026-12-29", 75)])
        self.assertEqual(home["order_by"], "2026-12-29")
        self.assertIn("not recorded", home["check"])

    async def test_a_reward_must_last_the_days_and_a_nearer_one_fits_beside(self):
        for track, collected in (("fish", 23), ("insects", 11)):
            await call("record_omnidex_count", {"report": {**ROLE, "track": track, "collected": collected, "total": 90, "observed_at": STAMP}})

        answer = await call(TOOL, START)

        fish = answer["projects"][0]
        self.assertEqual((fish["kind"], fish["remaining"], [day["aim"] for day in fish["days"]]), ("collecting", 7, [3, 2, 2]))
        self.assertEqual([(row["track"], row["remaining"]) for row in answer["fits_beside"]["rewards"]], [("insects", 1)])

    async def test_nothing_saved_asks_for_one_number_and_the_answer_is_not_kept(self):
        answer = await call(TOOL, {**START, "likes": "cooking"})
        self.assertEqual((answer["projects"][0]["kind"], answer["projects"][0]["basis"]), ("cooking", "no_count_yet"))
        self.assertTrue(answer["projects"][0]["ask"])

        told = (await call(TOOL, {**START, "likes": "cooking", "said": {"recipes": 11, "home_rating": 340}}))["projects"]

        self.assertEqual([(row["kind"], row["remaining"]) for row in told[:2]], [("cooking", 9), ("home", 10)])
        self.assertEqual((await call(TOOL, {**START, "likes": "cooking"}))["projects"][0]["basis"], "no_count_yet")

    async def test_only_deadlines_near_these_days_are_named(self):
        answer = await call(TOOL, START)
        self.assertEqual([row["name"] for row in answer["ending_soon"]], ["Festival"])
        self.assertEqual([row["name"] for row in answer["starting_meanwhile"]], ["Fireworks"])

    async def test_public_requests_carry_only_a_language(self):
        await call("save_goal", {"id": "secret", "title": "Private wish", "minutes": 300})
        await call(TOOL, {**START, "language": "deu", "said": {"fish": 7}})
        self.assertTrue(self.requests)
        self.assertTrue(all(set(params) == {"langs"} for _, params in self.requests), self.requests)

    async def test_a_missing_table_is_named_instead_of_read_as_zero(self):
        async def down(path, **params):
            return {"status": "unavailable", "source": "fixture"}

        with patch("petit_mcp.catalogue.fetch", side_effect=down):
            answer = await call(TOOL, {**START, "said": {"home_rating": 340}})
        self.assertIn("house upgrades", answer["incomplete"])
        self.assertTrue(all(row["basis"] == "no_count_yet" for row in answer["projects"]))


class HostedProjects(PublicTables):
    async def test_each_player_gets_shares_from_their_own_counts(self):
        hosted = test_community.HostedPlayerJourney()
        hosted.setUp()
        self.addCleanup(hosted.doCleanups)

        async def goals(journal, player):
            return [{"id": "pond", "title": "Pond", "priority": 3, "minutes": 240, "done": 0}] if player == "one" else []

        async def counts(journal, player, uid, server):
            return [{"track": "fish", "collected": 24 if player == "one" else 51, "total": 90, "observed_at": STAMP}]

        with (patch.object(CommunityJournal, "list", goals), patch.object(CommunityJournal, "omnidex_counts", counts),
              patch.object(CommunityJournal, "card_readings", return_value=({"status": "no_saved_observation"},) * 2),
              patch.object(CommunityJournal, "achievement_readings", return_value=[]),
              patch.object(CommunityJournal, "recipe_planning_evidence", return_value={}),
              patch.object(CommunityJournal, "list_museum_donations", return_value={"entries": []})):
            async with hosted.running():
                async def ask(player):
                    result = await hosted.call(hosted.token(player, READ), TOOL, {"planet": ROLE, **START})
                    self.assertFalse(result["isError"], result)
                    return result["structuredContent"]["projects"]

                one, two = await ask("one"), await ask("two")

        self.assertEqual([(row["kind"], row.get("remaining")) for row in one[:2]], [("own_goal", None), ("collecting", 6)])
        self.assertEqual((two[0]["kind"], two[0]["remaining"]), ("collecting", 9))
        self.assertNotIn("Pond", str(two))


class Shares(unittest.TestCase):
    def test_every_unit_is_shared_once_with_the_larger_days_first(self):
        for remaining, days in ((7, 3), (24, 3), (2, 5), (90, 14)):
            with self.subTest(remaining=remaining, days=days):
                parts = projects.shares(remaining, days)
                self.assertEqual((sum(parts), len(parts), parts), (remaining, days, sorted(parts, reverse=True)))


if __name__ == "__main__":
    unittest.main()
