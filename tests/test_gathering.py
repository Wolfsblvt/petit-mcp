"""Gathering suggestions combine catalogue locations with just the selected planet's dated counts."""

import unittest
from unittest.mock import patch

from petit_mcp import gathering


class GatheringTrip(unittest.IsolatedAsyncioTestCase):
    async def test_one_place_can_cover_a_shortage_and_a_stack_to_check(self):
        requests = []
        async def public(path, **params):
            requests.append((path, params))
            if params["ids"] == "planetoid.test":
                return {"status": "ok", "data": [{"id": "planetoid.test", "name": {"eng": "Test Isle"}}]}
            loc = {"id": "planetoid.test", "kind": "planetoid"}
            return {"status": "ok", "data": [{"id": "forage.1", "locations": [loc, loc]},
                {"id": "forage.2", "locations": [loc]}, {"id": "forage.4", "extra": [
                    {"label": {"eng": "Grows on"}, "value": {"eng": "Apple Tree"}}]}]}
        counts = [{"item_id": "forage.1", "quantity": 0, "observed_at": "yesterday"},
                  {"item_id": "forage.3", "quantity": 8, "observed_at": "today"},
                  {"item_id": "private.note", "quantity": 4, "observed_at": "today"}]
        with patch("petit_mcp.catalogue.fetch", side_effect=public):
            plan = await gathering.plan({"forage.1": 2, "forage.2": 1, "forage.3": 3, "forage.4": 1}, counts, "eng")
        one, two, three, four = plan["items"]
        self.assertEqual((one["needed"], one["observed_at"], two["needed"], three["needed"]), (2, "yesterday", None, 0))
        stop, = plan["places"]
        self.assertEqual((stop["name"], stop["needed_items"], stop["check_bag_first"]), ("Test Isle", ["forage.1"], ["forage.2"]))
        self.assertEqual((four["location_ids"], four["catalogue_details"][0]["value"]), ([], "Apple Tree"))
        self.assertEqual(requests, [("/entities", {"ids": "forage.1,forage.2,forage.4", "langs": "eng"}),
                                    ("/entities", {"ids": "planetoid.test", "langs": "eng"})])

    async def test_covered_bag_and_private_ids_do_not_contact_the_catalogue(self):
        with patch("petit_mcp.catalogue.fetch") as public:
            with self.assertRaises(ValueError):
                await gathering.plan({"local.me": 1}, [], "eng")
            covered = await gathering.plan({"crop.8": 2}, [{"item_id": "crop.8", "quantity": 3, "observed_at": "today"}], "eng")
            self.assertEqual(covered["status"], "covered_by_recorded_counts")
            public.assert_not_called()
            public.return_value = {"status": "rate_limited", "retry_after": "15"}
            incomplete = await gathering.plan({"crop.8": 2}, [], "eng")
            self.assertIsNone(incomplete["items"][0]["needed"])
            self.assertEqual((incomplete["places"], incomplete["catalogue"]["retry_after"]), ([], "15"))
