"""Exercise player questions through the advertised MCP tool with synthetic readings."""

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.museum import MuseumDonation
from petit_mcp.recipe_book import RecipeBookEntry


def row(name, goal, count, points=100, tier=1, **translations):
    return {"name": {"eng": name}, "goal": {"eng": goal, **translations},
            "tier": tier, "count": count, "points": points}


TABLE = {"sections": [{"rows": [
    row("Bug Wrangler", "Catch insects", 25, 200),
    row("Furniture Color", "Dye furniture", 20, 200, 2, deu="Möbel färben"),
    row("Furniture Color", "Dye furniture", 10, deu="Möbel färben"),
    row("Home Decor Star", "Reach a Home Rating of", 380),
    row("Omni-Curator", "Omnidex collection reaches", 30),
    row("Recipe Supplier", "Discover more recipes", 5),
    row("Fish Collector", "Donate Fish", 5),
    row("Two Colors", "Dye furniture", 15, deu="Möbel färben"),
    row("Builder", "Build furniture", 10),
    {"name": {"eng": "Glass", "deu": "Glas"}, "goal": {"eng": "Mix juice"}, "tier": 1, "count": 3, "points": 100},
    {"name": {"eng": "Window", "deu": "Glas"}, "goal": {"eng": "Build a window"}, "tier": 1, "count": 1, "points": 100},
]}]}
ROLE = {"uid": "42", "server": "test"}
DATE = "2026-03-01T10:00:00Z"


class Achievements(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        state = TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.enterContext(patch("petit_mcp.server.private_dir", return_value=Path(state.name)))
        self.fetch = self.enterContext(patch("petit_mcp.catalogue.fetch", side_effect=self.public))

    def public(self, path, **params):
        self.assertIn(params, [{"langs": "eng"}, {"langs": "deu,eng"}])
        if path == "/critter":
            return {"status": "ok", "data": [{"id": "critter.1", "kind": "critter", "category": "fish"},
                                              {"id": "critter.2", "kind": "critter", "category": "bug"}]}
        self.assertEqual(path, "/datasets/achievements")
        return {"status": "ok", "source": "https://miracleparade.com", "data": TABLE}

    async def ask(self, **args):
        _, answer = await server.mcp.call_tool("plan_achievements", args)
        return answer

    async def test_names_and_shared_goals_use_the_right_tier_only_for_this_answer(self):
        tools = {t.name: t for t in await server.mcp.list_tools()}
        self.assertTrue(tools["plan_achievements"].annotations.readOnlyHint)
        self.assertIn("easy achievements tonight", server.mcp.instructions)
        bugs = await self.ask(query="Bug Wrangler")
        self.assertEqual(bugs["achievements"][0]["first"], {"threshold": 25, "points": 200, "tier": 1})
        self.assertIsNone(bugs["achievements"][0]["remaining"])
        self.assertIn("cannot see completed achievements", bugs["coverage"])
        matches = (await self.ask(query="MÖBEL FÄRBEN", language="de", count=12))["achievements"]
        self.assertEqual([(m["name"], m["remaining"]) for m in matches], [("Two Colors", 3), ("Furniture Color", 8)])
        self.assertEqual(matches[1]["next"], {"threshold": 20, "points": 200, "tier": 2})
        named = (await self.ask(query="Furniture Color"))["achievements"][0]
        self.assertIsNone(named["remaining"])
        self.assertEqual(named["later"], [{"threshold": 20, "points": 200, "tier": 2}])
        self.assertFalse(any("later" in item for item in (await self.ask())["achievements"]))
        self.assertEqual((await self.ask(query="furniture", count=12))["status"], "choose_goal")
        ambiguous = await self.ask(query="Glas", language="deu", count=1)
        self.assertEqual(ambiguous["status"], "choose_goal")
        self.assertEqual(set(ambiguous["goals"]), {"Mix juice", "Build a window"})
        self.assertEqual((await self.ask(query="my private notes"))["status"], "no_matches")
        self.assertEqual((await self.ask(query="Furniture Color", count=10))["achievements"][0]["remaining"], 10)
        last = (await self.ask(query="Furniture Color", count=20))["achievements"][0]
        self.assertNotIn("next", last)
        self.assertEqual(last["check_in_game"]["threshold"], 20)

    async def test_rank_only_matching_evidence_and_preserve_minimums(self):
        book = server.journal()
        book.remember({"role": ROLE, "source": "Card", "observed_at": DATE,
                       "facts": {"record_card": {"home_rating": 379}, "omnidex": {"collected": 27, "total": 200}}})
        book.remember({"role": ROLE, "source": "Later card", "observed_at": "2026-04-01T10:00:00Z",
                       "facts": {"omnidex": {"recent_achievement_score": 25, "collected": 28}}})
        book.record_recipe_book([RecipeBookEntry(**ROLE, name="Pie", recipe_id="recipe.1", mark="learned", observed_at=DATE)])
        book.record_museum_donations([MuseumDonation(**ROLE, creature_id=f"critter.{n}", name=f"Sample {n}",
                                                     mark="donated", source="player_report", observed_at=DATE)
                                      for n in (1, 2)])
        items = (await self.ask())["achievements"]
        self.assertEqual([x["name"] for x in items[:4]], ["Home Decor Star", "Omni-Curator", "Recipe Supplier", "Fish Collector"])
        self.assertEqual([x["remaining"] for x in items[:2]], [1, 2])
        self.assertEqual(items[0]["evidence"]["observed_at"], DATE)
        for item in items[2:4]:
            self.assertEqual(item["evidence"]["at_least"], 1)
            self.assertEqual(item["at_most_remaining"], 4)
            self.assertNotIn("remaining", item)
        self.assertIsNone((await self.ask(query="Bug Wrangler"))["achievements"][0]["remaining"])
        self.assertEqual((await self.ask(query="Home Decor Star", count=375))["achievements"][0]["remaining"], 5)
        self.assertEqual((await self.ask(query="Home Decor Star"))["achievements"][0]["remaining"], 1)

    async def test_first_ideas_start_with_the_fewest_points(self):
        rare = row("Rare Catch", "Catch a legendary fish", 1, 1000)
        with patch.dict(TABLE["sections"][0], rows=[rare, row("Café", "Visit a café", 1, 200), row("Giver", "Give gifts", 2)]):
            names = [item["name"] for item in (await self.ask())["achievements"]]
        self.assertEqual(names, ["Giver", "Café", "Rare Catch"])

    async def test_ambiguity_and_unavailable_source(self):
        for uid in ("42", "43"):
            server.journal().tell_planet(uid, "test", None)
        answer = await self.ask()
        self.assertEqual(answer["planet_choice"]["status"], "choose_planet")
        self.assertTrue(all(x["remaining"] is None for x in answer["achievements"]))
        self.fetch.side_effect = None
        self.fetch.return_value = {"status": "rate_limited", "retry_after": "12"}
        self.assertEqual((await self.ask())["retry_after"], "12")
        self.fetch.return_value = {"status": "ok", "data": {"sections": []}}
        self.assertEqual((await self.ask())["status"], "source_schema_changed")
