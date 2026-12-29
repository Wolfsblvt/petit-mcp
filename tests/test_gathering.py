"""Gathering suggestions combine catalogue locations with just the selected planet's dated counts."""

import unittest
from datetime import UTC, datetime, timedelta
from tempfile import TemporaryDirectory
from unittest.mock import patch

from petit_mcp import gathering, server


class GatheringTrip(unittest.IsolatedAsyncioTestCase):
    async def test_gathering_checks_future_and_gifted_items_before_travelling(self):
        role = {"uid": "42", "server": "garden"}
        now = datetime.now(UTC)
        place = {"id": "planetoid.test", "kind": "planetoid"}
        items = [{"id": f"forage.{n}", "locations": [place]} for n in (1, 2, 3)]

        def public(path, **params):
            self.assertEqual(path, "/entities")
            return {"status": "ok", "data": [{**place, "name": "Test Isle"}] if params["ids"] == place["id"] else items}

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public):
            server.record_bag_counts(**role, counts={"forage.1": 7, "forage.4": 2}, observed_at=now + timedelta(seconds=90))
            server.record_bag_counts(**role, counts={"forage.2": 1, "forage.3": 0}, observed_at=now - timedelta(minutes=1))
            server.record_neighbor_visit(**role, name="Aster", gift="forage.2", visited_at=now)
            targets = {"forage.1": 1, "forage.2": 1, "forage.3": 2}
            result = await server.plan_gathering_trip(**role, targets=targets)
            self.assertEqual(len(server.dated_ingredient_counts(**role)["counts"]), 4)

        first, gifted, missing = result["items"]
        self.assertIsNone(first["needed"])
        self.assertIsNone(first["recorded"])
        self.assertEqual([row["item_id"] for row in result["future_counts"]], ["forage.1"])
        self.assertIsNone(gifted["needed"])
        self.assertIn("recount", gifted)
        self.assertEqual(missing["needed"], 2)
        stop, = result["places"]
        self.assertEqual(stop["check_bag_first"], ["forage.1", "forage.2"])
        self.assertEqual(stop["needed_items"], ["forage.3"])

    async def test_vignette_gift_aliases_and_incomplete_rows_survive_the_named_plan(self):
        role = {"uid": "42", "server": "one"}
        stamp = datetime.fromisoformat("2026-12-17T09:00:00+00:00")
        gifted = datetime.fromisoformat("2026-12-17T10:00:00+00:00")
        table = {"sections": [{"id": "story", "rows": [
            {"name": {"eng": "Gift Park", "deu": "Geschenkpark"}, "items": [
                {"ref": "furniture.1", "name": {"eng": "Sample Bench", "deu": "Beispielbank"}, "qty": 2}]},
            {"name": "Incomplete Park", "items": [{"ref": "furniture.2", "name": "Sample Chair", "qty": 1}, None]},
        ]}]}

        def fetch(path, **params):
            data = table if path == "/datasets/vignettes" else []
            return {"status": "ok", "data": data, "observed_at": stamp.isoformat()}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch) as source:
            server.record_bag_counts(**role, counts={"furniture.1": 2, "furniture.2": 1}, observed_at=stamp)
            server.record_neighbor_visit(**role, name="Sample Neighbor", gift="Sample Bench", visited_at=gifted)
            for language, name in (("eng", "Gift Park"), ("deu", "Geschenkpark")):
                with self.subTest(language=language):
                    source.reset_mock()
                    _, report = await server.mcp.call_tool("discover_vignettes", {**role, "language": language})
                    source.assert_awaited_once_with("/datasets/vignettes", langs="eng" if language == "eng" else "deu,eng")
                    candidate = next(row for row in report["candidates"] if row["name"] == name)
                    item, = candidate["specific_items"]
                    self.assertIsNone(item["needed"])
                    self.assertEqual(datetime.fromisoformat(item["recount"]["gifted_at"]), gifted)
                    self.assertEqual((candidate["recorded_available_quantity"], candidate["unknown_count_quantity"]), (0, 2))
                    _, named = await server.mcp.call_tool("plan_vignette", candidate["plan_arguments"])
                    compared, = named["gathering"]["items"]
                    self.assertIsNone(compared["needed"])
                    self.assertEqual(compared["recount"], item["recount"])
                    self.assertEqual([call.args for call in source.await_args_list], [
                        ("/datasets/vignettes",), ("/datasets/vignettes",), ("/entities",)])
                    self.assertEqual(source.await_args_list[1].kwargs, source.await_args_list[0].kwargs)

            incomplete = next(row for row in report["candidates"] if row["name"] == "Incomplete Park")
            _, plan = await server.mcp.call_tool("plan_vignette", incomplete["plan_arguments"])
            self.assertEqual(plan["status"], "partial")
            self.assertEqual(plan["unresolved_specific_items"], incomplete["unresolved_specific_items"])
            self.assertEqual(plan["gathering"]["items"][0]["needed"], 0)
            self.assertEqual(plan["gathering"]["status"], "partial")
            self.assertNotIn("setup_draft", plan)

    async def test_vignette_discovery_ranks_local_evidence_and_pages_to_named_plan(self):
        role = {"uid": "42", "server": "one"}
        stamp = datetime.fromisoformat("2026-12-17T09:00:00+00:00")
        item = {"ref": "furniture.1", "name": "Sample Bench", "qty": 2}
        beetle = {"ref": "critter.10", "name": "Sample Beetle"}
        reward = {"name": "Sample Reward", "qty": 10}
        table = {"sections": [{"id": "story", "rows": [
            {"name": "Covered Park", "stars": 2, "items": [item, item], "attracts": [beetle], "reward": [reward]},
            {"name": "Completed Park", "stars": 5, "items": [item]},
            {"name": "Sample Garden", "stars": 3, "items": [item, {"ref": "furniture.2", "name": "Sample Chair", "qty": 2},
                {"ref": "furniture.3", "name": "Sample Arch", "qty": 1}, {"ref": "furniture.4", "name": "Sample Gift", "qty": 2},
                {"name": "Unidentified Piece", "qty": 1}, {"ref": "furniture.5", "qty": None}, None],
                "other": "Flower Plant x4", "attracts": [beetle], "reward": [reward]},
            {"name": "Flexible Grove", "other": "Shrub x2"},
            {"name": "Incomplete listing"},
        ]}, {"id": "other", "rows": [{"name": "Covered Park", "items": [{**item, "qty": 20}]}]}]}

        def fetch(path, **params):
            self.assertEqual(path, "/datasets/vignettes")
            self.assertEqual(params, {"langs": "eng"})
            return {"status": "ok", "source": "fixture", "data": table, "observed_at": stamp.isoformat()}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch) as source:
            server.record_bag_counts(**role, counts={"furniture.1": 4, "furniture.2": 0, "furniture.4": 2}, observed_at=stamp)
            server.record_bag_counts("43", "one", {"furniture.3": 10}, stamp)
            server.record_neighbor_visit(**role, name="Sample Neighbor", gift="Sample Gift",
                visited_at=datetime.fromisoformat("2026-12-17T10:00:00+00:00"))
            args = {**role, "limit": 1, "creature": "Sample Beetle", "reward": "Sample Reward",
                    "observed_setups": [{"name": "Completed Park", "status": "completed"},
                                        {"name": "Covered Park", "status": "completed"}]}
            _, report = await server.mcp.call_tool("discover_vignettes", args)
            self.assertEqual(source.await_count, 1)
            self.assertEqual(report["status"], "partial")
            self.assertEqual(report["unusable_directory_rows"], 1)
            self.assertEqual(report["unresolved_observations"][0]["matches"], 2)
            self.assertEqual((report["total_candidates"], report["next_offset"]), (2, 1))
            first, = report["candidates"]
            self.assertEqual((first["name"], first["recorded_available_quantity"], first["known_missing_quantity"]),
                             ("Covered Park", 4, 0))
            self.assertEqual(first["specific_items"][0]["target"], 4)
            self.assertEqual(first["matching_creatures"], [beetle])
            self.assertEqual(first["matching_rewards"], [reward])
            _, plan = await server.mcp.call_tool("plan_vignette", first["plan_arguments"])
            self.assertEqual(plan["vignette"]["section"], "story")
            self.assertEqual(plan["gathering"]["items"][0]["target"], 4)

            _, second_page = await server.mcp.call_tool("discover_vignettes", {**args, "offset": report["next_offset"]})
            second, = second_page["candidates"]
            self.assertEqual(second["name"], "Sample Garden")
            self.assertEqual((second["recorded_available_quantity"], second["known_missing_quantity"],
                              second["unknown_count_quantity"], second["unknown_count_items"]), (2, 2, 3, 2))
            self.assertEqual(second["other_requirement"], "Flower Plant x4")
            self.assertEqual(len(second["unresolved_specific_items"]), 3)
            rows = {row["item_id"]: row for row in second["specific_items"]}
            self.assertEqual((rows["furniture.2"]["recorded"], rows["furniture.2"]["needed"]), (0, 2))
            self.assertIsNone(rows["furniture.3"]["recorded"])
            self.assertIsNone(rows["furniture.4"]["needed"])
            self.assertIn("recount", rows["furniture.4"])
            self.assertIsNone(second_page["next_offset"])

            _, all_setups = await server.mcp.call_tool("discover_vignettes", {**role, "observed_setups": [
                {"name": "Completed Park", "status": "completed"},
                {"name": "Covered Park", "section": "story", "status": "completed"}]})
            self.assertEqual(all_setups["excluded_completed"], 2)
            self.assertEqual(all_setups["total_candidates"], 3)
            self.assertEqual(all_setups["candidates"][-1]["bag_evidence"], "no_comparable_counts")
            _, conflict = await server.mcp.call_tool("discover_vignettes", {**role, "observed_setups": [
                {"name": "Completed Park", "status": "completed"}, {"name": "Completed Park", "status": "incomplete"}]})
            self.assertEqual(conflict["excluded_completed"], 0)
            _, no_match = await server.mcp.call_tool("discover_vignettes", {**role, "creature": "Unlisted Creature"})
            self.assertEqual(no_match["candidates"], [])
            self.assertEqual(source.await_count, 6)
            server.record_bag_counts(**role, counts={"furniture.1": 4}, observed_at=datetime.now(UTC) + timedelta(seconds=90))
            _, later = await server.mcp.call_tool("discover_vignettes", {**args, "limit": 2})
            self.assertEqual([row["name"] for row in later["candidates"]], ["Sample Garden", "Covered Park"])
            park = later["candidates"][1]
            self.assertEqual(park["recorded_available_quantity"], 0)
            self.assertEqual(park["unknown_count_quantity"], 4)
            self.assertEqual(park["specific_items"][0]["future_count"]["item_id"], "furniture.1")

    async def test_vignette_discovery_preserves_directory_failure(self):
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "source": "fixture"}):
            _, result = await server.mcp.call_tool("discover_vignettes", {"uid": "42", "server": "one"})
            self.assertEqual(result["status"], "rate_limited")
            self.assertNotIn("candidates", result)

    async def test_vignette_directory_progression_rows_do_not_make_setup_coverage_partial(self):
        table = {"sections": [
            {"id": "story", "rows": [{"name": "Sample Park", "other": "Flower Plant x4"}]},
            {"id": "decorating-skill", "rows": [{"title": "Sample Level", "level": 1, "unlocks": []}]},
        ]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
            _, report = await server.mcp.call_tool("discover_vignettes", {"uid": "42", "server": "one"})
        self.assertEqual(report["status"], "ok")
        self.assertEqual(report["directory_candidates"], 1)
        self.assertEqual(report["decorating_skill_rows"], 1)
        self.assertEqual(report["unusable_directory_rows"], 0)
        self.assertEqual(report["candidates"][0]["other_requirement"], "Flower Plant x4")

    async def test_vignette_crafting_uses_exact_outputs_and_one_bag_for_all_known_shortages(self):
        role = {"uid": "42", "server": "one"}
        items = [{"ref": f"furniture.{i}", "name": f"Furniture {i}", "qty": 3} for i in range(1, 5)]
        table = {"sections": [{"id": "story", "rows": [{"name": "Sample Garden", "items": items}]}]}
        index = [
            {"slug": slug, "output": {"id": f"furniture.{i}"}, "outputQty": 2}
            for i, slug in ((1, "bench"), (2, "planter"), (3, "uncounted"), (4, "arch"), (4, "other-arch"), (5, "lookalike"))
        ]

        def fetch(path, **params):
            payload = {"/datasets/vignettes": table, "/entities": [], "/recipe": index, "/search-index": [{"id": "recipe.0", "name": "Unrelated dish"}]}
            return {"status": "ok", "source": "fixture", "data": payload[path]}

        def detail(kind, slug, language):
            self.assertIn(slug, ("bench", "planter"))
            return {"status": "ok", "data": {"kind": "recipe", "outputQty": 2,
                    "materials": [{"qty": 2, "item": {"id": "forage.10", "name": "Wood"}}]}}

        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch), \
                patch("petit_mcp.catalogue.detail", side_effect=detail):
            server.record_bag_counts(**role, counts={"furniture.1": 0, "furniture.2": 1, "furniture.4": 0, "forage.10": 5})
            _, answer = await server.mcp.call_tool("plan_vignette", {**role, "name": "Sample Garden", "include_crafting": True})

        crafting = answer["crafting"]
        self.assertEqual([[r["slug"] for r in i["recipes"]] for i in crafting["items"]],
                         [["bench"], ["planter"], ["uncounted"], ["arch", "other-arch"]])
        self.assertIsNone(crafting["items"][2]["needed"])
        self.assertNotIn("crafts_for_recorded_shortage", crafting["items"][2]["recipes"][0])
        plan = crafting["material_plan"]
        self.assertEqual([(r["slug"], r["crafts"]) for r in plan["recipes"]], [("bench", 2), ("planter", 1)])
        self.assertEqual(plan["stock_comparison"]["allocated_counts"], {"forage.10": 5})
        self.assertEqual(sum(r["requirements"][0]["stock"]["unfilled"] for r in plan["recipes"]), 1)

    async def test_vignette_compares_only_exact_published_items_against_selected_bag(self):
        stamp = datetime.fromisoformat("2026-12-17T09:00:00+00:00")
        row = {"name": {"eng": "Sample Garden"}, "size": {"eng": "4 x 4"}, "stars": 2,
               "items": [{"ref": "furniture.10", "name": {"eng": "Sample Bench"}, "qty": 2},
                         {"ref": "furniture.11", "name": {"eng": "Sample Arch"}, "qty": 1},
                         {"ref": "furniture.12", "name": {"eng": "Sample Planter"}, "qty": 3}],
               "other": {"eng": "Flower Plant x4"}, "reward": [{"name": {"eng": "Footprint"}, "qty": 300}],
               "attracts": [{"ref": "critter.10", "name": {"eng": "Sample Beetle"}}]}
        category_only = {"name": {"eng": "Sample Thicket"}, "other": {"eng": "Shrub x4"}}
        table = {"sections": [{"id": "more", "rows": [row, {**row, "name": {"eng": "Sample Garden two"}}, category_only]}]}
        redemption = {"label": {"eng": "Obtained from"}, "value": {"eng": "Redeemed at Giftarium"}}
        offers = {"sections": [{"id": "giftarium", "rows": [
            {"item": [{"ref": "furniture.11"}], "price": [{"qty": 15, "name": {"eng": "Omni-Voucher"}}]},
            {"item": [{"ref": "furniture.12"}], "price": [{"qty": 12, "name": {"eng": "Omni-Voucher"}}]},
        ]}]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": table, "observed_at": stamp.isoformat()},
                    {"status": "ok", "data": [{"id": "furniture.11", "name": {"eng": "Sample Arch"},
                        "buyPrice": {"value": 100}, "extra": [redemption, {"label": {"eng": "How to get"},
                            "value": {"eng": "Listed festival exchange"}}]},
                        {"id": "furniture.12", "name": {"eng": "Sample Planter"}, "extra": [redemption]}]},
                    {"status": "ok", "data": offers, "observed_at": stamp.isoformat()},
                    {"status": "ok", "data": table, "observed_at": stamp.isoformat()}]) as source:
            server.record_bag_counts("42", "one", {"furniture.10": 2, "furniture.12": 1}, stamp)
            server.record_bag_counts("43", "one", {"furniture.11": 20}, stamp)
            _, answer = await server.mcp.call_tool("plan_vignette", {"name": "Sample Garden", "uid": "42", "server": "one"})
            self.assertEqual(answer["vignette"]["other_requirement"], "Flower Plant x4")
            self.assertEqual(answer["vignette"]["size"], "4 x 4")
            self.assertEqual(answer["vignette"]["attracts"], [{"ref": "critter.10", "name": "Sample Beetle"}])
            first, second, third = answer["gathering"]["items"]
            self.assertEqual((first["name"], first["needed"]), ("Sample Bench", 0))
            self.assertIsNone(second["recorded"])
            self.assertIsNone(second["needed"])
            self.assertEqual(second["clue"], "Redeemed at Giftarium")
            self.assertEqual(second["acquisition_clues"], ["Redeemed at Giftarium", "Listed festival exchange"])
            self.assertNotIn("glenn_unit_dough", second)
            self.assertEqual(source.await_args_list[0].args, ("/datasets/vignettes",))
            self.assertEqual(source.await_args_list[1].kwargs["ids"], "furniture.11,furniture.12")
            self.assertEqual(source.await_args_list[2].args, ("/datasets/neighbor-services",))
            self.assertEqual(second["giftarium_offer"]["unit_omni_vouchers"], 15)
            self.assertEqual(third["needed"], 2)
            estimate = answer["gathering"]["giftarium_estimate"]
            self.assertEqual(estimate["known_shortage_omni_vouchers"], 24)
            self.assertEqual(estimate["if_unchecked_items_missing_omni_vouchers"], 39)
            self.assertIsNone(estimate["items"][0]["subtotal_omni_vouchers"])
            _, category = await server.mcp.call_tool("plan_vignette", {"name": "Sample Thicket", "uid": "42", "server": "one"})
            self.assertEqual(category["vignette"]["other_requirement"], "Shrub x4")
            self.assertEqual(category["vignette"]["attracts"], [])
            self.assertNotIn("gathering", category)
            draft = category["setup_draft"]
            self.assertEqual(draft["planet"], {"uid": "42", "server": "one"})
            self.assertEqual(datetime.fromisoformat(draft["reference_read_at"]), stamp)
            self.assertEqual(draft["requirements"], [{"name": "Shrub", "quantity": 4, "flexible": True}])
            self.assertNotIn("captured_at", draft)
            await server.mcp.call_tool("save_goal", {"id": "thicket", "title": "Build the thicket", "setup": draft})
            server.record_bag_counts("42", "one", {"furniture.12": 8}, stamp)
            source.side_effect = None
            source.return_value = {"status": "ok", "data": [{"id": "furniture.12", "name": "Shrub"}]}
            _, comparison = await server.mcp.call_tool("plan_saved_setup_goal", {"goal_id": "thicket"})
            self.assertEqual(comparison["reference_url"], "https://miracleparade.com/data/vignettes")
            self.assertIsNone(comparison["captured_at"])
            self.assertIsNone(comparison["gathering"])
            self.assertEqual(comparison["name_resolution"]["unresolved"][0]["reason"], "flexible_category")

    async def test_saved_setup_goal_recompares_only_its_planet_and_retains_choices(self):
        index = [{"id": "furniture.10", "name": "Bluebell pot"}]
        stamp = datetime.fromisoformat("2026-12-17T09:00:00+00:00")
        setup = {"planet": {"uid": "42", "server": "one"}, "name": "Pocket park",
                 "captured_at": stamp.isoformat(), "journal_page_id": "4db41ded-fc55-4a5b-88cb-962b59ff96b1",
                 "requirements": [{"name": "Flower Plant", "quantity": 4, "item_id": "furniture.10"}]}
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": index}):
            await server.mcp.call_tool("save_goal", {"id": "park", "title": "Build the park", "setup": setup})
            server.record_bag_counts("42", "one", {"furniture.10": 2}, stamp)
            server.record_bag_counts("43", "one", {"furniture.10": 99}, stamp)
            _, result = await server.mcp.call_tool("plan_saved_setup_goal", {"goal_id": "park"})
            self.assertEqual(result["goal_id"], "park")
            self.assertEqual(result["role"], setup["planet"])
            self.assertEqual(result["journal_page_id"], setup["journal_page_id"])
            self.assertEqual(result["captured_at"], stamp.isoformat())
            self.assertEqual(result["gathering"]["items"][0]["needed"], 2)
            goal, = server.list_goals("flower plant")["goals"]
            self.assertEqual(goal["setup"]["requirements"], setup["requirements"])
            wrong_planet = await server.what_should_i_do_next(uid="43", server="one")
            self.assertEqual(wrong_planet["open_goals"], 0)
            plan = await server.what_should_i_do_next(uid="42", server="one")
            self.assertEqual(plan["saved_goal_setups"], {"park": goal["setup"]})
            await server.mcp.call_tool("edit_goal", {"id": "park", "changes": {"setup": None}})
            self.assertEqual((await server.plan_saved_setup_goal("park"))["status"], "not_found")

    async def test_setup_requirements_resolve_public_names_without_writing_bag_counts(self):
        index = [{"id": "furniture.1", "name": "Garden Bench"},
                 {"id": "furniture.2", "name": "Planter"},
                 {"id": "furniture.3", "name": "Tree", "alt": "Trees"},
                 {"id": "furniture.4", "name": "Lantern"}, {"id": "furniture.5", "name": "Lantern"}]
        requirements = [gathering.SetupRequirement(name=name, quantity=quantity) for name, quantity in
                        [("Garden Bench", 2), ("Planter", 3), ("Flower Plant", 4),
                         ("Tree", 1), ("Trees", 1), ("Lantern", 2)]]
        stamp = datetime.fromisoformat("2026-12-17T09:00:00+00:00")
        captured = datetime.fromisoformat("2026-12-17T10:00:00+00:00")
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": index},
                    {"status": "ok", "data": [{"id": "furniture.1", "name": "Garden Bench"},
                                                {"id": "furniture.2", "name": "Planter"}]}]) as public:
            server.record_bag_counts("42", "one", {"furniture.1": 1, "furniture.4": 2}, stamp)
            before = server.dated_ingredient_counts("42", "one")
            tool = next(tool for tool in await server.mcp.list_tools() if tool.name == "plan_setup_requirements")
            self.assertTrue(tool.annotations.readOnlyHint)
            _, result = await server.mcp.call_tool(tool.name, {"uid": "42", "server": "one",
                "requirements": [row.model_dump() for row in requirements], "captured_at": captured.isoformat(),
                "setup_name": "Pocket Park"})
            self.assertEqual(result["status"], "partial")
            self.assertEqual(result["setup_name"], "Pocket Park")
            self.assertEqual(result["role"], {"uid": "42", "server": "one"})
            self.assertEqual(result["captured_at"], captured.isoformat())
            bench, planter = result["gathering"]["items"]
            self.assertEqual((bench["name"], bench["recorded"], bench["needed"]), ("Garden Bench", 1, 1))
            self.assertIsNone(planter["needed"])
            self.assertEqual({r["reason"] for r in result["name_resolution"]["unresolved"]},
                             {"no_exact_match", "repeated_item", "ambiguous"})
            self.assertEqual(server.dated_ingredient_counts("42", "one"), before)
            self.assertEqual(public.await_args_list[0].kwargs, {"lang": "eng"})
            self.assertEqual(public.await_args_list[1].kwargs, {"ids": "furniture.1,furniture.2", "langs": "eng"})
            server.record_neighbor_visit("42", "one", "Fixture neighbor", captured, gift="Garden Bench")
            public.side_effect = [{"status": "ok", "data": index}, {"status": "ok", "data": []}]
            after_gift = await server.plan_setup_requirements(requirements, uid="42", server="one")
            bench_after = after_gift["gathering"]["items"][0]
            self.assertIsNone(bench_after["needed"])
            self.assertEqual(bench_after["recorded"], 1)
            self.assertEqual(bench_after["recount"]["gifted_at"], captured.isoformat())
            selected = [row.model_copy(update={"item_id": "furniture.4"}) if row.name == "Lantern" else row
                        for row in requirements]
            public.side_effect = [{"status": "ok", "data": index}, {"status": "ok", "data": []}]
            chosen = await server.plan_setup_requirements(selected, uid="42", server="one")
            lantern = next(row for row in chosen["gathering"]["items"] if row["item_id"] == "furniture.4")
            self.assertEqual((lantern["recorded"], lantern["needed"]), (2, 0))
            self.assertNotIn("ambiguous", {row["reason"] for row in chosen["name_resolution"]["unresolved"]})
            selected[-1] = selected[-1].model_copy(update={"item_id": "furniture.999"})
            public.side_effect = [{"status": "ok", "data": index}, {"status": "ok", "data": []}]
            refused = await server.plan_setup_requirements(selected, uid="42", server="one")
            self.assertIn("selection_unavailable", {row["reason"] for row in refused["name_resolution"]["unresolved"]})
            self.assertNotIn("furniture.999", [row["item_id"] for row in refused["gathering"]["items"]])

    async def test_unmatched_setup_category_accepts_only_a_confirmed_public_item(self):
        index = [{"id": "furniture.10", "name": "Bluebell pot"},
                 {"id": "furniture.11", "name": "Garden Bench"}]
        stamp = datetime.fromisoformat("2026-12-17T09:00:00+00:00")
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *args, **kwargs: {"status": "ok", "data": index}) as public:
            server.record_bag_counts("42", "one", {"furniture.10": 4}, stamp)
            before = server.dated_ingredient_counts("42", "one")
            chosen = gathering.SetupRequirement(name="Flower Plant", quantity=4, item_id="furniture.10")
            result = await server.plan_setup_requirements([chosen], uid="42", server="one")
            self.assertEqual(result["status"], "covered_by_recorded_counts")
            match = result["name_resolution"]["matched"][0]
            self.assertEqual((match["displayed_name"], match["name"], match["match_basis"]),
                             ("Flower Plant", "Bluebell pot", "player_selected_for_unmatched_requirement"))
            self.assertEqual(result["gathering"]["items"][0]["recorded"], 4)
            self.assertEqual(public.await_args.kwargs, {"lang": "eng"})
            invalid = chosen.model_copy(update={"item_id": "furniture.999"})
            unavailable = await server.plan_setup_requirements([invalid], uid="42", server="one")
            self.assertEqual(unavailable["name_resolution"]["unresolved"][0]["reason"], "selection_unavailable")
            conflict = chosen.model_copy(update={"name": "Garden Bench"})
            refused = await server.plan_setup_requirements([conflict], uid="42", server="one")
            self.assertEqual(refused["name_resolution"]["unresolved"][0]["reason"], "selection_unavailable")
            self.assertEqual(server.dated_ingredient_counts("42", "one"), before)

    async def test_temporary_glenn_offer_keeps_qty_and_availability_separate_from_the_base_price(self):
        bench = {"id": "furniture.1", "kind": "furniture", "name": "Sample Bench", "buyPrice": {"value": 20},
                 "extra": [{"label": "Obtained from", "value": "Glenn's Goods"}]}
        data = {"sections": [{"id": "glenn-offers", "columns": [
            {"key": "item", "type": "items"}, *({"key": key} for key in ("price", "currency", "limit", "level"))],
            "rows": [{"item": [{"ref": "furniture.1"}], "price": 10, "currency": {"eng": "Dough"},
                      "limit": 4, "level": 2}]}]}

        def fetch(path, **params):
            return {"status": "ok", "data": {"/entities": [bench], "/recipe": [], "/datasets/shops": data,
                                             "/datasets/furniture-dyeing": {}}[path]}

        counts = [{"item_id": "furniture.1", "quantity": 1, "observed_at": "2026-03-01T10:00:00Z"}]
        with patch("petit_mcp.catalogue.fetch", side_effect=fetch) as source:
            trial = await gathering.plan({"furniture.1": 4}, counts, "eng")
            unchecked = await gathering.plan({"furniture.1": 4}, [], "eng")
            _, answer = await server.mcp.call_tool("plan_furniture", {"item": "furniture.1", "quantity": 9})
        priced = trial["items"][0]["glenn_temporary_offer"]
        self.assertEqual(priced["total_dough_if_available"], 30)
        self.assertNotIn("total_dough_if_available", unchecked["items"][0]["glenn_temporary_offer"])
        self.assertNotIn("shopping_estimate", trial)
        self.assertEqual(priced["availability"], "temporary_offer_unconfirmed")
        quote = answer["glenn_temporary_offer"]
        # A temporary offer is not the standing price, so the entry's own value stays marked as having no currency.
        self.assertEqual(answer["value_without_currency"], 20)
        self.assertTrue(answer["shop_prices"][0]["temporary"])
        self.assertNotIn("shop_total", answer)
        self.assertEqual((quote["unit_dough"], quote["total_dough_if_available"], quote["purchases_if_available"]),
                         (10, 90, 3))
        self.assertEqual(quote["minimum_shop_level"], 2)
        for read in source.await_args_list:
            if read.args == ("/datasets/shops",):
                self.assertEqual(read.kwargs, {"langs": "eng"})

    async def test_shop_estimate_combines_slots_without_choosing_substitutes_or_using_sell_prices(self):
        egg = {"id": "forage.1", "name": {"eng": "Egg", "deu": "Ei"}, "sellPrice": 55, "extra": [
            {"label": {"eng": "How to get"}, "value": {"eng": "Glenn's Goods: 10 Dough", "deu": "Hofladen"}}]}
        milk = {"id": "forage.2", "name": "Milk", "extra": [{"label": "How to get", "value": "Glenn's Goods: 8 Dough"}]}
        flour = {"id": "forage.3", "name": "Flour", "sellPrice": 9}
        slot = {"label": "Egg", "alternatives": [egg]}
        gaps = [("cake", slot, 1), ("pudding", slot, 2), ("pudding", {"label": "Milk", "alternatives": [milk]}, 1),
                ("pie", {"label": "Either", "alternatives": [egg, milk]}, 4),
                ("pie", {**slot, "options_partial": True}, 2), ("loaf", {**slot, "grade": "Gold"}, 3),
                ("loaf", {"label": "Flour", "alternatives": [flour]}, 1)]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [egg, milk, flour]}):
            guide = await gathering.recipe_stops(gaps, "deu")
        estimate = guide["shopping_estimate"]
        self.assertEqual((estimate["shop"], estimate["subtotal_dough"]), ("Glenn's Goods", 38))
        self.assertEqual([(i["name"], i["quantity"], i["subtotal_dough"]) for i in estimate["items"]],
                         [("Ei", 3, 30), ("Milk", 1, 8)])
        self.assertEqual(len(guide["without_location"]), len(gaps))
        self.assertEqual([s["recipe"] for s in guide["without_location"] if s.get("in_shopping_estimate")],
                         ["cake", "pudding", "pudding"])

    async def test_shop_estimate_uses_only_counted_shortfalls_and_consistent_purchase_clues(self):
        def price(n):
            return {"label": "How to get", "value": f"Glenn's Goods: {n} Dough"}

        items = [{"id": "forage.1", "extra": [price(10)]}, {"id": "forage.2", "extra": [price(10)]},
                 {"id": "forage.3", "extra": [price(4), price(6)]}]
        counts = [{"item_id": key, "quantity": 1, "observed_at": "2026-03-01T10:00:00Z"} for key in ("forage.1", "forage.3")]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": items}):
            trip = await gathering.plan({row["id"]: 3 for row in items}, counts, "eng")
        self.assertEqual(trip["shopping_estimate"]["subtotal_dough"], 20)
        line, = trip["shopping_estimate"]["items"]
        self.assertEqual((line["item_id"], line["quantity"]), ("forage.1", 2))

    async def test_repeated_fruit_slots_keep_their_recipe_position_after_packing(self):
        pear = {"id": "forage.1", "name": "Pear"}
        fruit = {"label": "Fruit", "qty": 1, "options": [{"fits": [pear]}]}
        tea = {"kind": "recipe", "id": "recipe.1", "name": "Tea", "dish": {"slots": [fruit, fruit]}}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.detail", return_value={"status": "ok", "data": tea}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [pear]}):
            server.record_bag_counts("42", "one", {"forage.1": 1})
            plan = await server.plan_recipe_from_journal("tea", uid="42", server="one", find_stops=True)
        self.assertEqual([row["slot_index"] for row in plan["requirements"]], [0, 1])
        missing, = plan["gathering"]["without_location"]
        self.assertEqual(missing["label"], "Fruit")
        self.assertEqual(plan["stock_comparison"]["slots"][missing["slot_index"]]["unfilled"], 1)

    async def test_localized_clues_use_the_players_language_for_seeds_and_shops(self):
        wheat = {"id": "crop.1", "name": {"deu": "Weizen", "eng": "Wheat"}, "extra": [
            {"label": {"deu": "Gezogen aus", "eng": "Grown from"},
             "value": {"deu": "Weizensamen", "eng": "Wheat seeds"}}]}
        milk = {"id": "item.2", "name": {"deu": "Milch", "eng": "Milk"}, "extra": [
            {"label": {"deu": "So erhältst du es", "eng": "How to get"},
             "value": {"deu": "Hofladen · 10 Moneten", "eng": "Farm shop · 10 Dough"}}]}
        gaps = [("cake", {"label": "Getreide", "alternatives": [wheat]}, 3),
                ("cake", {"label": "Milch", "alternatives": [milk]}, 1)]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [wheat, milk]}) as fetch:
            route = await gathering.recipe_stops(gaps, "deu")
        self.assertEqual([slot["option_summary"] for slot in route["without_location"]],
                         ["Weizen (Gezogen aus Weizensamen)", "Milch (Hofladen · 10 Moneten)"])
        fetch.assert_awaited_once_with("/entities", ids="crop.1,item.2", langs="deu,eng")

    async def test_shop_and_shared_growing_clues_do_not_need_a_map_location(self):
        wheat = {"label": "Grown from", "value": "Wheat Seeds"}
        items = [{"id": "crop.1", "name": "Wheat", "extra": [wheat]},
                 {"id": "crop.2", "name": "Gold Wheat", "extra": [wheat]},
                 {"id": "item.3", "name": "Egg", "extra": [{"label": "How to get", "value": "Corner shop · 10 Dough"}]}]
        gaps = [("buns", {"label": "Grain", "alternatives": items[:2]}, 3),
                ("buns", {"label": "Egg", "alternatives": items[2:]}, 1)]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": items}):
            route = await gathering.recipe_stops(gaps, "eng")
        self.assertEqual(route["places"], [])
        grain, egg = route["without_location"]
        self.assertEqual(grain["option_summary"], "Wheat or Gold Wheat (Grown from Wheat Seeds)")
        self.assertEqual(egg["option_summary"], "Egg (Corner shop · 10 Dough)")

    async def test_gather_for_shared_slots_without_double_counting_the_bag_or_substitutes(self):
        requests = []
        pear, berry, salt = "crop.1", "forage.2", "item.3"
        def recipes(slug, crafts, language, **_):
            options = [pear, berry] if slug == "tart" else [pear]
            return {"status": "ok", "name": slug, "requirements": [
                {"label": "Fruit", "quantity": 2, "alternatives": [{"id": key} for key in options]},
                {"label": "Salt", "quantity": 1, "alternatives": [{"id": salt}]}]}

        def public(path, ids=None, langs=None, lang=None):
            if path == "/search-index":
                return {"status": "ok", "data": []}
            requests.append(ids)
            orchard, pond = {"id": "planetoid.orchard"}, {"id": "planetoid.pond"}
            if ids == "crop.1,forage.2":
                return {"status": "ok", "data": [{"id": pear, "locations": [orchard, orchard]},
                    {"id": berry, "locations": [pond, orchard]}, {"id": "item.9", "locations": [pond]}]}
            return {"status": "ok", "data": [{**orchard, "name": "Orchard"}, {**pond, "name": "Pond"}]}

        with TemporaryDirectory() as work, patch.dict("os.environ", {"PETIT_STATE_DIR": work}), \
                patch("petit_mcp.recipes.plan", side_effect=recipes), patch("petit_mcp.catalogue.fetch", side_effect=public):
            server.record_bag_counts("42", "one", {pear: 1, berry: 0, salt: 3, "local.notes": 2})
            basket = {"tart": 1, "pear-soup": 1}
            usual = await server.plan_crafting_session("42", "one", basket)
            self.assertNotIn("gathering", usual)
            self.assertEqual(requests, [])
            trip = await server.plan_crafting_session("42", "one", basket, find_stops=True)
            self.assertEqual(requests, ["crop.1,forage.2", "planetoid.orchard,planetoid.pond"])
            first, second = trip["gathering"]["places"]
            self.assertEqual((first["name"], second["name"]), ("Orchard", "Pond"))
            self.assertEqual([row["options"] for row in first["slots"]], [[pear, berry], [pear]])
            self.assertEqual(sum(row["unfilled"] for row in first["slots"]), 3)
            self.assertEqual(len(second["slots"]), 1)
            self.assertEqual(trip["stock_comparison"], usual["stock_comparison"])
            one = await server.plan_recipe_from_journal("tart", uid="42", server="one", find_stops=True)
            self.assertEqual(one["gathering"]["places"][0]["slots"][0]["unfilled"], 1)
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
                offline = await server.plan_crafting_session("42", "one", basket, find_stops=True)
            self.assertEqual(offline["gathering"]["status"], "locations_unavailable")
            self.assertEqual(offline["stock_comparison"], usual["stock_comparison"])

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
        counts = [{"item_id": "forage.1", "quantity": 0, "observed_at": "2026-03-01T10:00:00Z"},
                  {"item_id": "forage.3", "quantity": 8, "observed_at": "2026-03-02T10:00:00Z"},
                  {"item_id": "private.note", "quantity": 4, "observed_at": "2026-03-02T10:00:00Z"}]
        with patch("petit_mcp.catalogue.fetch", side_effect=public):
            plan = await gathering.plan({"forage.1": 2, "forage.2": 1, "forage.3": 3, "forage.4": 1}, counts, "eng")
        one, two, three, four = plan["items"]
        self.assertEqual((one["needed"], one["observed_at"], two["needed"], three["needed"]), (2, counts[0]["observed_at"], None, 0))
        stop, = plan["places"]
        self.assertEqual((stop["name"], stop["needed_items"], stop["check_bag_first"]), ("Test Isle", ["forage.1"], ["forage.2"]))
        self.assertEqual((four["location_ids"], four["catalogue_details"][0]["value"]), ([], "Apple Tree"))
        self.assertEqual(requests, [("/entities", {"ids": "forage.1,forage.2,forage.4", "langs": "eng"}),
                                    ("/entities", {"ids": "planetoid.test", "langs": "eng"})])

    async def test_covered_bag_and_private_ids_do_not_contact_the_catalogue(self):
        with patch("petit_mcp.catalogue.fetch") as public:
            with self.assertRaises(ValueError):
                await gathering.plan({"local.me": 1}, [], "eng")
            covered = await gathering.plan({"crop.8": 2}, [{"item_id": "crop.8", "quantity": 3, "observed_at": "2026-03-01T10:00:00Z"}], "eng")
            self.assertEqual(covered["status"], "covered_by_recorded_counts")
            public.assert_not_called()
            public.return_value = {"status": "rate_limited", "retry_after": "15"}
            incomplete = await gathering.plan({"crop.8": 2}, [], "eng")
            self.assertIsNone(incomplete["items"][0]["needed"])
            self.assertEqual((incomplete["places"], incomplete["catalogue"]["retry_after"]), ([], "15"))
