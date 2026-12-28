import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from petit_mcp import server
from petit_mcp.ingredients import PlanetRole


def cost(currency, amount):
    return [{"name": {"eng": currency}, "qty": amount}]


TABLE = {"sections": [
    {"id": "level-rewards", "rows": [{"level": 4, "reward": cost("Lucasprout", 10)},
                                      {"level": 6, "reward": cost("Lucasprout", 50)}]},
    {"id": "nodes", "rows": [
        {"node": {"eng": "Beach"}},
        {"node": {"eng": "Slots", "deu": "Plätze"}, "milestone": {"eng": "First"}, "cost": cost("Luca", 20)},
        {"node": {"eng": "Slots", "deu": "Plätze"}, "milestone": {"eng": "Third"}, "cost": cost("Luca", 50)},
        {"node": {"eng": "Different"}, "cost": cost("Lucasprout", 5)},
    ]}]}


class ArborPlan(unittest.IsolatedAsyncioTestCase):
    async def test_level_reads_the_right_planet_and_date_and_keeps_multiple_costs(self):
        role = PlanetRole(uid="1", server="fixture")
        with TemporaryDirectory() as state, patch.object(server, "private_dir", return_value=Path(state)), patch(
                "petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": TABLE}) as public:
            for uid, date, profile in [
                ("1", "2026-03-01T10:30:00+02:00", {"tree_level": 2}),
                ("1", "2026-03-01T09:00:00Z", {"tree_level": "3"}),
                ("1", "2026-03-02T09:00:00Z", {"level": 9}),
                ("2", "2026-03-03T09:00:00Z", {"tree_level": 5}),
            ]:
                server.journal().remember({"role": {"uid": uid, "server": "fixture"}, "source": "card", "observed_at": date,
                                           "facts": {"profile": profile}})
            result = await server.plan_luca_arbor(role, node="plätze", available_luca=30, language="deu")
            public.assert_awaited_once_with("/datasets/luca-arbor", langs="deu,eng")
            self.assertEqual(result["level_evidence"]["observed_at"], "2026-03-01T09:00:00Z")
            self.assertEqual(result["next_level_reward"], {"status": "listed", "level": 4,
                             "rewards": [{"name": "Lucasprout", "qty": 10}]})
            self.assertEqual([r["additional_luca_needed"] for r in result["node_options"]["listings"]], [0, 20])
            self.assertEqual((await server.plan_luca_arbor())["level_evidence"]["status"], "choose_planet")
            by_milestone = await server.plan_luca_arbor(role, 5, "Third", 45)
            self.assertEqual(by_milestone["level_evidence"], {"level": 5, "source": "player_report"})
            self.assertEqual(by_milestone["node_options"]["listings"][0]["additional_luca_needed"], 5)

    async def test_missing_cost_reward_and_different_currency_remain_distinct(self):
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": TABLE}):
            result = await server.plan_luca_arbor(current_level=4, node="Beach", available_luca=0)
            self.assertEqual(result["next_level_reward"], {"level": 5, "status": "no_confirmed_reward"})
            listing, = result["node_options"]["listings"]
            self.assertIsNone(listing["cost"])
            self.assertNotIn("additional_luca_needed", listing)
            different = await server.plan_luca_arbor(current_level=4, node="Different", available_luca=0)
            self.assertNotIn("additional_luca_needed", different["node_options"]["listings"][0])
            open_question = (await server.plan_luca_arbor(current_level=4))["node_options"]
            self.assertEqual(open_question["luca_costs"], [{"node": "Slots", "luca": [20, 50]}])
            self.assertIn("A Luca Fruit is something else", open_question["luca_fruits"])
            unknown = await server.plan_luca_arbor(current_level=4, node="private search")
            self.assertEqual(unknown["node_options"]["nodes"], ["Beach", "Slots", "Different"])
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "20"}):
            unavailable = await server.plan_luca_arbor(current_level=4)
            self.assertEqual((unavailable["level_evidence"]["level"], unavailable["reference"]["retry_after"]), (4, "20"))
