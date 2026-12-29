from datetime import datetime
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from uuid import uuid4

from petit_mcp import hunting, server


class MuseumDonations(unittest.IsolatedAsyncioTestCase):
    async def test_recalled_ids_use_public_directory_and_keep_unresolved_evidence(self):
        stamp = "2026-03-01T10:00:00Z"
        report = {"reports": {"critter.1": "not_donated", "critter.2": "donated"},
                  "observed_at": stamp, "source": "screenshot"}
        mixed = {"reports": {"Fixture fin": "not_donated", "critter.2": "donated", "Private label": "donated"},
                 "observed_at": stamp, "source": "screenshot"}
        refs = [{"id": "critter.1", "kind": "critter", "name": "Fixture fin"}]
        planet = {"uid": "42", "server": "garden"}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}):
            server.record_bag_counts(**planet, counts={"critter.1": 1}, observed_at=datetime.fromisoformat(stamp))
            for reports in ([report], [report, mixed]):
                with self.subTest(reports=reports), patch("petit_mcp.catalogue.fetch",
                        return_value={"status": "ok", "data": refs}) as fetch:
                    _, answer = await server.mcp.call_tool("compare_museum_reports", {"reports": reports, "planet": planet})
                    fetch.assert_awaited_once_with("/critter", langs="eng")
                    creature, = answer["exhibits"][0]["creatures"]
                    self.assertEqual(creature["catalogue_id"], "critter.1")
                    self.assertEqual(answer["bag"]["bring_from_saved_bag"], ["critter.1"])
                    self.assertEqual(answer["museum_donations"][0]["creature_id"], "critter.1")
                    missing = next(row for row in answer["unresolved"] if row["label"] == "critter.2")
                    self.assertEqual((missing["reported_id"], missing["reason"], missing["donation_status"]),
                                     ("critter.2", "unmatched", "donated"))
                    self.assertEqual(datetime.fromisoformat(missing["observed_at"]), datetime.fromisoformat(stamp))

                with self.subTest(outage=reports), patch("petit_mcp.catalogue.fetch",
                        return_value={"status": "rate_limited"}) as fetch:
                    _, answer = await server.mcp.call_tool("compare_museum_reports", {"reports": reports, "planet": planet})
                    fetch.assert_awaited_once_with("/critter", langs="eng")
                    self.assertEqual(answer["exhibits"], [])
                    self.assertEqual(answer["museum_donations"], [])
                    self.assertEqual(len(answer["unresolved"]), sum(len(row["reports"]) for row in reports))
                    for row in answer["unresolved"]:
                        self.assertEqual(row["reason"], "catalogue_unavailable")
                        self.assertEqual(row["source"], "screenshot")
                        self.assertEqual(datetime.fromisoformat(row["observed_at"]), datetime.fromisoformat(stamp))

            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}) as fetch:
                _, draft = await server.mcp.call_tool("plan_museum_donations", {**report, "planet": planet})
                fetch.assert_awaited_once_with("/critter", langs="eng")
                self.assertIn("critter.1", draft["journal_draft"]["agent_note"])

    async def test_museum_outing_subtracts_the_dated_bag_and_marks_counts_to_check(self):
        refs = [{"id": f"critter.{i}", "kind": "critter", "name": f"Fixture {i}"} for i in range(1, 5)]
        islets = [{"id": "islet.1", "kind": "islet", "name": "Fixture Islet", "creatures": refs}]
        reports = [{"reports": {f"Fixture {i}": "not_donated" for i in range(1, 5)}}]
        planet = {"uid": "42", "server": "garden"}
        count_time = datetime.fromisoformat("2026-03-01T10:00:00Z")

        async def catalogue_fixture(path, **params):
            return {"status": "ok", "data": {"/critter": refs, "/islet": islets}[path]}

        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", side_effect=catalogue_fixture) as fetch:
            server.record_bag_counts(**planet, counts={"critter.1": 2, "critter.2": 1, "critter.3": 0},
                                     observed_at=count_time)
            server.record_neighbor_visit(**planet, name="Sample Neighbor", gift="Fixture 2",
                                         visited_at=datetime.fromisoformat("2026-03-01T11:00:00Z"))
            _, answer = await server.mcp.call_tool("compare_museum_reports", {
                "reports": reports, "planet": planet, "islet_outing": {}})
            _, screenshot = await server.mcp.call_tool("plan_museum_donations", {
                "reports": reports[0]["reports"], "source": "screenshot", "planet": planet, "islet_outing": {}})
        self.assertEqual([call.args for call in fetch.await_args_list], [("/critter",), ("/islet",)] * 2)
        self.assertEqual(len(answer["exhibits"][0]["creatures"]), 4)
        outing = answer["islet_outing"]
        self.assertEqual(outing["targets_checked"], 3)
        self.assertEqual(outing["bring_first_from_saved_bag"], ["critter.1"])
        self.assertEqual(outing["check_bag_before_hunting"], ["critter.2", "critter.4"])
        stop, = outing["stops"]
        self.assertEqual(stop["targets"], ["critter.2", "critter.3", "critter.4"])
        self.assertEqual(screenshot["bag"], answer["bag"])
        self.assertEqual(screenshot["islet_outing"], outing)
        self.assertIn("Screenshot transcription", screenshot["journal_draft"]["agent_note"])
        self.assertNotIn("in_saved_bag", screenshot["journal_draft"]["agent_note"])

    async def test_museum_brings_only_undonated_creatures_with_a_valid_saved_stack(self):
        refs = [{"id": f"critter.{i}", "kind": "critter", "name": f"Fixture {i}"} for i in range(1, 6)]
        reports = [{"reports": {**{f"Fixture {i}": "not_donated" for i in range(1, 5)}, "Fixture 5": "donated"}}]
        planet = {"uid": "42", "server": "garden"}
        count_time = datetime.fromisoformat("2026-03-01T10:00:00Z")
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}) as fetch:
            server.record_bag_counts(**planet, counts={"critter.1": 2, "critter.2": 1, "critter.3": 0, "critter.5": 3},
                                     observed_at=count_time, source="screenshot")
            server.record_bag_counts(uid="42", server="other", counts={"critter.4": 4})
            server.record_neighbor_visit(**planet, name="Sample Neighbor", gift="Fixture 2",
                                         visited_at=datetime.fromisoformat("2026-03-01T11:00:00Z"))
            _, answer = await server.mcp.call_tool("compare_museum_reports", {"reports": reports, "planet": planet})
        fetch.assert_awaited_once_with("/critter", langs="eng")
        self.assertEqual(answer["bag"]["role"], planet)
        self.assertEqual(answer["bag"]["bring_from_saved_bag"], ["critter.1"])
        bag = {row["catalogue_id"]: row.get("bag") for group in answer["exhibits"] for row in group["creatures"]}
        first = bag["critter.1"]
        self.assertEqual((first["status"], first["quantity"], first["source"]), ("in_saved_bag", 2, "screenshot"))
        self.assertEqual(datetime.fromisoformat(first["observed_at"]), count_time)
        self.assertEqual(bag["critter.2"]["status"], "check_after_gift")
        self.assertEqual(bag["critter.3"]["status"], "counted_zero")
        self.assertEqual(bag["critter.4"], {"status": "unrecorded"})
        self.assertIsNone(bag["critter.5"])

    async def test_islet_outing_uses_only_resolved_undonated_creatures_and_game_conditions(self):
        refs = [{"id": f"critter.{i}", "kind": "critter", "name": f"Fixture {i}",
                 "spawn": [{"biomes": [{"id": hunting.STARSEA_ISLETS}], "seasons": [season], "hours": [[8, 18]]}]}
                for i, season in enumerate(("summer", "summer", "winter", "summer"), 1)]
        islets = [{"id": "islet.1", "kind": "islet", "name": "Fixture Islet", "creatures": refs}]
        reports = [{"reports": {"Fixture 1": "not_donated", "Fixture 2": "donated", "Fixture 3": "not_donated"}}]
        with patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": refs},
                                                           {"status": "ok", "data": islets}]) as fetch:
            _, answer = await server.mcp.call_tool("compare_museum_reports", {
                "reports": reports, "islet_outing": {"season": "summer", "planet_hour": 12}})
        outing = answer["islet_outing"]
        self.assertEqual(outing["targets_checked"], 2)
        stop, = outing["stops"]
        self.assertEqual(stop["targets"], ["critter.1"])
        self.assertEqual(stop["matching_conditions"], ["critter.1"])
        self.assertEqual([call.args for call in fetch.await_args_list], [("/critter",), ("/islet",)])
        self.assertNotIn("journal_draft", answer)

    async def test_report_comparison_uses_capture_time_and_keeps_unordered_conflicts_unknown(self):
        refs = [{"id": f"critter.{i}", "kind": "critter", "name": f"Fixture {i}"} for i in range(1, 5)]
        reports = [
            {"observed_at": "2026-03-02T09:00:00Z", "source": "screenshot",
             "reports": {"Fixture 1": "donated", "critter.2": "not_donated", "critter.3": "donated"}},
            {"observed_at": "2026-03-01T10:00:00Z", "reports": {"critter.1": "not_donated"}},
            {"observed_at": "2026-03-02T10:00:00+01:00", "reports": {"critter.2": "donated"}},
            {"reports": {"Fixture 3": "not_donated"}},
        ]
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}) as fetch:
            _, answer = await server.mcp.call_tool("compare_museum_reports", {"reports": reports})
        fetch.assert_awaited_once_with("/critter", langs="eng")
        self.assertEqual(answer["reports_compared"], 4)
        creature, = answer["exhibits"][0]["creatures"]
        self.assertEqual((creature["catalogue_id"], creature["donation_status"], creature["sources"]),
                         ("critter.1", "donated", ["screenshot"]))
        self.assertIn("2026-03-02T09:00:00", creature["observed_at"])
        self.assertEqual([(r["catalogue_id"], r["reason"]) for r in answer["unresolved"]],
                         [("critter.2", "conflicting_status"), ("critter.3", "conflicting_status")])
        self.assertNotIn("journal_draft", answer)

    async def test_only_confirmed_catalogue_matches_enter_the_exhibit_checklist(self):
        exhibit = {"label": {"eng": "Exhibit"}, "value": {"eng": "Aquarium · Lake", "deu": "Aquarium · See"}}
        activity = [{"seasons": ["summer"], "hours": [[8, 18]]}]
        refs = [
            {"id": "critter.1", "kind": "critter", "name": {"eng": "Silver fin", "deu": "Silberflosse"}, "extra": [exhibit]},
            {"id": "critter.2", "kind": "critter", "name": {"eng": "Blue fin", "deu": "Blauflosse"},
             "extra": [exhibit], "spawn": activity},
            {"id": "critter.3", "kind": "critter", "name": {"eng": "River fin", "deu": "Flussflosse"}},
            {"id": "critter.4", "kind": "critter", "name": {"eng": "Darter"}},
            {"id": "critter.5", "kind": "critter", "name": {"eng": "Darter"}},
        ]
        request = {"reports": {"Silver fin": "donated", "critter.2": "not_donated", "critter.3": "donated",
                               "Flussflosse": "not_donated", "Darter": "not_donated", "Private label": "donated"},
                   "source": "screenshot", "observed_at": "2026-03-01T10:00:00Z", "language": "deu"}
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}) as fetch:
            _, answer = await server.mcp.call_tool("plan_museum_donations", request)
        fetch.assert_awaited_once_with("/critter", langs="deu,eng")
        group, = answer["exhibits"]
        self.assertEqual(group["exhibit"], "Aquarium · See")
        needed, donated = group["creatures"]
        self.assertEqual((needed["name"], needed["donation_status"], needed["spawn"]), ("Blauflosse", "not_donated", activity))
        self.assertEqual((donated["name"], donated["donation_status"]), ("Silberflosse", "donated"))
        self.assertEqual(answer["report_observed_at"], "2026-03-01T10:00:00+00:00")
        self.assertCountEqual([row["reason"] for row in answer["unresolved"]], ["unmatched", "ambiguous_name", "conflicting_status"])

        with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "60"}):
            _, unavailable = await server.mcp.call_tool("plan_museum_donations", {"reports": {"Silver fin": "donated"}})
        self.assertEqual(unavailable["catalogue"]["retry_after"], "60")
        self.assertEqual(unavailable["unresolved"][0]["reason"], "catalogue_unavailable")
        self.assertEqual(unavailable["unresolved"][0]["donation_status"], "donated")
        self.assertNotIn("journal_draft", unavailable)

    async def test_report_draft_saves_only_on_request_and_recalls_by_planet(self):
        planet = {"uid": "42", "server": "garden"}
        ref = {"id": "critter.2", "kind": "critter", "name": "Fixture fin"}
        args = {"reports": {"Fixture fin": "not_donated", "Unclear label": "donated"},
                "source": "screenshot", "observed_at": "2026-03-01T10:00:00Z"}
        with TemporaryDirectory() as state, patch.dict("os.environ", {"PETIT_STATE_DIR": state}), \
                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [ref]}):
            _, answer = await server.mcp.call_tool("plan_museum_donations", args)
            query = {"planet": planet, "query": "Omni-Gallery donation report"}
            _, before = await server.mcp.call_tool("search_journal_pages", query)
            self.assertEqual(before["pages"], [])
            draft = answer["journal_draft"]
            await server.mcp.call_tool("remember_journal_page", {**draft, "entry_id": str(uuid4()), "planet": planet})
            _, recalled = await server.mcp.call_tool("search_journal_pages", query)
            _, other = await server.mcp.call_tool("search_journal_pages", {**query, "planet": {**planet, "server": "hill"}})
        page, = recalled["pages"]
        self.assertEqual(page["happened_at"], "2026-03-01T10:00:00+00:00")
        self.assertIn("Screenshot transcription", page["agent_note"])
        self.assertIn("Fixture fin [critter.2] — not donated", page["agent_note"])
        self.assertNotIn("Unclear label", page["agent_note"])
        self.assertEqual(other["pages"], [])


class CreatureSighting(unittest.IsolatedAsyncioTestCase):
    async def test_offline_bookmark_round_trips_only_the_observation(self):
        clues = dict(habitat="IntertidalZone", shadow_size="Medium", weather="snow", planet_hour=0,
                     season="winter", biome="planetoid.tafa")
        with patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
            page = await server.narrow_creature_sighting(**clues, reveal_names=True, offset=10, language="deu")
        self.assertEqual(page["status"], "source_unavailable")
        self.assertEqual(page["bookmark"], "hint intertidal medium snow 0 winter tafa")
        self.assertEqual(hunting.sighting_filters(page["bookmark"].removeprefix("hint ")), clues)

    async def test_hint_keeps_names_hidden_and_reveal_preserves_unknowns(self):
        night = {"biomes": [{"id": "planetoid.hexia"}], "hours": [[18, 6]]}
        base = {"kind": "critter", "habitat": "InlandRiver", "name": {"eng": "Secret fin", "deu": "Geheim"},
                "spawn": [night], "slug": "secret-fin", "extra": [{"label": "Shadow size", "value": "Small"}]}
        rows = [{**base, "id": "critter.1", "extra": []}, {**base, "id": "critter.2"},
                {**base, "id": "critter.3", "spawn": [{"hours": [[6, 18]]}]},
                {**base, "id": "critter.4", "habitat": "Sea"},
                {**base, "id": "critter.5", "extra": [{"label": "Shadow size", "value": "Large"}]}]
        conditions = dict(habitat="InlandRiver", planet_hour=22, shadow_size="Small", language="deu")
        with patch("petit_mcp.catalogue.current_season", return_value=None), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": rows}) as fetch:
            hint = await server.narrow_creature_sighting(**conditions)
            fetch.assert_awaited_once_with("/critter", langs="deu,eng")
            self.assertEqual((hint["matching"], hint["unconfirmed"]), (1, 1))
            self.assertEqual(hint["shadow_sizes"], {"Small": 1})
            self.assertEqual(hint["listed_regions"], {"planetoid.hexia": 2})
            self.assertEqual(hint["unconfirmed_clues"], {"shadow_size": 1})
            for spoiler in ("critter.", "Secret", "Geheim", "secret-fin", "candidates"):
                self.assertNotIn(spoiler, str(hint))
            reveal = await server.narrow_creature_sighting(**conditions, reveal_names=True)
            self.assertEqual(hint["bookmark"], "hint river small 22")
            self.assertEqual(hint["bookmark"], reveal["bookmark"])
            self.assertEqual([(row["id"], row["name"], row["fit"]) for row in reveal["candidates"]],
                             [("critter.2", "Geheim", "matches"), ("critter.1", "Geheim", "unconfirmed")])
            boundary = await server.narrow_creature_sighting("InlandRiver", planet_hour=18)
            self.assertEqual((boundary["matching"], boundary["unconfirmed"]), (0, 4))
            night_edge = await server.narrow_creature_sighting(**{**conditions, "planet_hour": 18}, reveal_names=True)
            self.assertEqual(night_edge["unconfirmed_clues"], {"shadow_size": 1, "spawn_conditions": 3})
            self.assertEqual(night_edge["candidates"][-1]["id"], "critter.1")
            self.assertEqual(night_edge["candidates"][0]["unconfirmed_clues"], ["spawn_conditions"])

    async def test_a_condition_the_source_leaves_out_has_no_limit(self):
        base = {"kind": "critter", "category": "fish", "habitat": "InlandRiver",
                "extra": [{"label": "Shadow size", "value": "Small"}]}
        everywhere = [{"id": "planetoid.hexia"}]
        rows = [{**base, "id": "critter.1", "name": "Always", "spawn": [{"biomes": everywhere}]},
                {**base, "id": "critter.2", "name": "Summer", "spawn": [{"biomes": everywhere, "seasons": ["summer"]}]},
                {**base, "id": "critter.3", "name": "Unreadable", "spawn": [{"biomes": everywhere, "hours": "late"}]},
                {**base, "id": "critter.4", "name": "No rules"},
                {**base, "id": "critter.5", "name": "Dragonfly", "category": "bug", "extra": [], "spawn": [{"biomes": everywhere}]}]
        seen = dict(habitat="InlandRiver", shadow_size="Small", planet_hour=22, weather="rain", reveal_names=True)
        with patch("petit_mcp.catalogue.current_season", return_value="winter"), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": rows}):
            now = await server.narrow_creature_sighting(**seen)
            summer = await server.narrow_creature_sighting(**seen, season="summer")
        self.assertEqual([(row["name"], row["fit"]) for row in now["candidates"]],
                         [("Always", "matches"), ("Unreadable", "unconfirmed"), ("No rules", "unconfirmed")])
        self.assertEqual(now["season_assumed"], "winter")
        # The bookmark keeps what the player saw, not what was added for them.
        self.assertEqual(now["bookmark"], "hint river small rain 22")
        self.assertEqual([row["name"] for row in summer["candidates"] if row["fit"] == "matches"], ["Always", "Summer"])
        self.assertNotIn("season_assumed", summer)

    async def test_reveal_pages_include_creatures_without_listed_windows(self):
        rows = [{"kind": "critter", "habitat": "Air", "id": f"critter.{n:02}", "name": f"Wing {n}"} for n in range(11)]
        with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": rows}):
            first = await server.narrow_creature_sighting("Air", reveal_names=True)
            self.assertEqual((first["matching"], first["next_offset"]), (11, 10))
            last = await server.narrow_creature_sighting("Air", reveal_names=True, offset=first["next_offset"])
            self.assertEqual([row["name"] for row in last["candidates"]], ["Wing 10"])
            self.assertIsNone(last["next_offset"])


class CreatureOuting(unittest.IsolatedAsyncioTestCase):
    def test_hours_cross_midnight_and_boundaries_remain_unknown(self):
        for hour in (23, 1, 0):
            self.assertTrue(hunting.hour_matches([[18, 6]], hour))
        self.assertFalse(hunting.hour_matches([[18, 6]], 14))
        self.assertIsNone(hunting.hour_matches([[18, 6]], 6))
        self.assertIsNone(hunting.hour_matches([[3]], 14))
        self.assertTrue(hunting.hour_matches([[18, 6], [3, 10]], 6))

    async def test_outing_finds_an_older_clue_before_paging_and_keeps_it_local(self):
        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}):
            server.record_collection_entry("42", "one", "critter.1", "Night fin", "wanted", "creatures", "By my bridge")
            for i in range(26):
                server.record_collection_entry("42", "one", f"local.fish{i}", f"Fish {i}", "wanted", "creatures")
            server.record_collection_entry("42", "one", "critter.2", "Snail", "discovered", "creatures", "By my bridge")
            server.record_collection_entry("42", "one", "local.rose", "Rose", "wanted", "plants", "By my bridge")
            server.record_collection_entry("42", "two", "critter.3", "Other planet", "wanted", "creatures", "By my bridge")
            fish = {"id": "critter.1", "kind": "critter", "spawn": [{"hours": [[18, 6]]}]}
            def public(path, **params):
                self.assertEqual(params, {"langs": "eng", "ids": "critter.1"} if path == "/entities" else {"langs": "eng"})
                return {"status": "ok", "data": {"/entities": [fish], "/islet": []}[path]}

            role = {"uid": "42", "server": "one"}
            with patch("petit_mcp.catalogue.fetch", side_effect=public):
                report = hunting.Outing(query=" MY BRIDGE ", planet_hour=22)
                trip = await server.plan_creature_outing(**role, **report.model_dump())
                plan = await server.what_should_i_do_next(**role, creature_outing=report)
            self.assertEqual(trip["query"], "MY BRIDGE")
            self.assertEqual([(t["name"], t["fit"]) for t in trip["targets"]], [("Night fin", "matches")])
            self.assertIsNone(trip["next_offset"])
            self.assertEqual(plan["outing_plan"]["report"], {"query": "MY BRIDGE", "planet_hour": 22, "offset": 0})
            self.assertEqual(plan["recommendations"][0]["action"], "Look for Night fin.")
            self.assertEqual(plan["outing_plan"]["journal_entries"], [
                {"entry_id": "critter.1", "name": "Night fin", "note": "By my bridge"}])
            with patch("petit_mcp.catalogue.fetch") as lookup:
                empty = await server.what_should_i_do_next(**role, creature_outing=hunting.Outing(query="no match"))
                lookup.assert_not_awaited()
            move = next(r for r in empty["recommendations"] if r.get("creature_outing"))
            self.assertIn("No wanted creatures matched", move["reason"])
            self.assertEqual(empty["outing_plan"]["journal_entries"], [])

    async def test_mixed_outing_joins_only_this_planets_wanted_creatures(self):
        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}):
            for entry_id, cat in (("critter.1", None), ("critter.2", "creatures"), ("local.secret", "creatures"),
                                  ("local.chair", "furniture")):
                server.record_collection_entry("42", "one", entry_id, "Fixture", "wanted", cat, "private note")
            server.record_collection_entry("42", "two", "critter.3", "Other planet", "wanted")
            server.record_collection_entry("42", "one", "critter.4", "Found already", "discovered")
            data = [{"id": "critter.1", "slug": "one", "kind": "critter", "habitat": "River",
                     "spawn": [{"biomes": [{"id": hunting.STARSEA_ISLETS}], "seasons": ["summer"], "hours": [[18, 6]]}]},
                    {"id": "critter.2", "kind": "critter", "spawn": [
                        {"seasons": ["summer"], "hours": [[6, 18]]}, {"seasons": ["fall"], "hours": [[18, 6]]}]}]
            data[0]["extra"] = [{"label": {"eng": "Shadow size", "deu": "Schattengröße"},
                                 "value": {"eng": "Large", "deu": "Groß"}},
                                {"label": {"eng": "Exhibit", "deu": "Ausstellung"},
                                 "value": {"eng": "Aquarium · Sample Zone", "deu": "Aquarium · Beispielzone"}}]
            islets = [{"kind": "islet", "id": "islet.lake", "name": {"deu": "Seeinsel"},
                       "creatures": [{"id": "critter.1"}, {"id": "critter.2"}, {"id": "critter.3"}]}]
            attractions = {"sections": [{"id": "garden", "rows": [
                {"name": {"deu": "Blütenbeet"}, "attracts": [{"ref": "critter.1"}]},
                {"name": {"deu": "Teichgarten"}, "attracts": [{"ref": "critter.2"}, {"ref": "critter.1"}, {"ref": "critter.3"}]},
                {"name": {"deu": "Anderer Teich"}, "attracts": [{"ref": "critter.11"}, {"ref": "critter.4"}]},
            ]}]}
            def public(path, **params):
                return {"status": "ok", "data": {"/critter": data, "/islet": islets, "/datasets/vignettes": attractions}[path]}
            with patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
                answer = await server.plan_creature_outing("42", "one", season="summer", planet_hour=22, language="deu")
            args, places = fetch.await_args_list
            self.assertEqual(args.args, ("/critter",))
            self.assertEqual(args.kwargs, {"langs": "deu,eng"})
            self.assertEqual(places.args, ("/islet",))
            self.assertEqual(places.kwargs, {"langs": "deu"})
            self.assertEqual([(t["entry_id"], t["fit"]) for t in answer["targets"]],
                             [("critter.1", "matches"), ("local.secret", "unconfirmed"), ("critter.2", "outside")])
            self.assertEqual(answer["targets"][0]["habitat"], "River")
            self.assertEqual(answer["targets"][0]["catch_clues"],
                             {"shadow_size": "Groß", "exhibit": "Aquarium · Beispielzone"})
            stop, = answer["islet_stops"]["stops"]
            self.assertEqual((stop["name"], stop["targets"], stop["matching_conditions"]), ("Seeinsel", ["critter.1"], ["critter.1"]))
            with patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
                enriched = await server.plan_creature_outing("42", "one", season="summer", planet_hour=22,
                                                             language="deu", include_vignettes=True)
                self.assertEqual(fetch.await_args.args, ("/datasets/vignettes",))
                self.assertEqual(fetch.await_args.kwargs, {"langs": "deu,eng"})
            self.assertEqual(enriched["vignette_attractions"]["setups"], [
                {"name": "Teichgarten", "section": "garden", "creature_ids": ["critter.1", "critter.2"]},
                {"name": "Blütenbeet", "section": "garden", "creature_ids": ["critter.1"]},
            ])
            self.assertEqual(enriched["targets"], answer["targets"])
            with patch("petit_mcp.catalogue.fetch", side_effect=public):
                open_trip = await server.plan_creature_outing("42", "one")
            self.assertEqual(open_trip["islet_stops"]["stops"][0]["targets"], ["critter.1", "critter.2"])
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited", "retry_after": "60"}):
                answer = await server.plan_creature_outing("42", "one", planet_hour=22)
            self.assertEqual(answer["catalogue"]["retry_after"], "60")
            self.assertEqual(answer["islet_stops"]["status"], "rate_limited")
            self.assertTrue(all(t["fit"] == "unconfirmed" for t in answer["targets"]))

    async def test_personal_creature_names_keep_their_ids_through_current_and_later_stops(self):
        night = {"biomes": [{"id": hunting.STARSEA_ISLETS}], "hours": [[18, 6]]}
        fish = [{"id": "critter.1", "kind": "critter", "name": {"deu": "Goldfisch", "eng": "Goldfish"},
                 "spawn": [night], "habitat": {"deu": "Fluss"}},
                {"id": "critter.2", "kind": "critter", "name": {"eng": "Fisher’s Koi"}, "spawn": [night]}]
        places = [{"id": "islet.1", "kind": "islet", "name": "Cove", "creatures": fish}]

        def public(path, **params):
            self.assertEqual(params, {"langs": {"/critter": "deu,eng", "/islet": "deu"}[path]})
            return {"status": "ok", "data": {"/critter": fish, "/islet": places}[path]}

        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
            for key, name in [("local.gold", "GOLDFISCH"), ("local.koi", "Fisher's Koi")]:
                server.record_collection_entry("42", "one", key, name, "wanted", "creatures", "My private pond")
            before = server.list_collection_entries("42", "one")
            await server.what_should_i_do_next()
            fetch.assert_not_awaited()
            trip = await server.plan_creature_outing("42", "one", planet_hour=12, language="deu")
            target = next(t for t in trip["targets"] if t["entry_id"] == "local.gold")
            self.assertEqual((target["name_match"], target["catalogue_id"], target["habitat"]),
                             ("exact", "critter.1", "Fluss"))
            self.assertEqual(target["player_note"], "My private pond")
            self.assertEqual(trip["next_check"]["planet_hour"], 19)
            self.assertCountEqual(trip["next_check"]["targets"], ["local.gold", "local.koi"])
            self.assertEqual(trip["islet_stops"]["next_stops"][0]["targets"], ["local.gold", "local.koi"])
            plan = await server.what_should_i_do_next(language="deu", creature_outing=hunting.Outing(planet_hour=22))
            self.assertEqual(plan["recommendations"][0]["action"], "Check Cove for GOLDFISCH, Fisher's Koi.")
            self.assertEqual(plan["outing_plan"]["field_notes"], ["GOLDFISCH · Fluss"])
            self.assertEqual([entry["entry_id"] for entry in plan["outing_plan"]["journal_entries"]],
                             ["local.gold", "local.koi"])
            self.assertEqual(server.list_collection_entries("42", "one"), before)

    async def test_ambiguous_partial_and_duplicate_names_never_add_a_catch(self):
        def fish(key, name):
            return {"id": key, "kind": "critter", "name": name,
                    "spawn": [{"biomes": [{"id": "planetoid.tafa"}], "hours": [[6, 18]]}]}
        rows = [fish("critter.1", "Calico Koi"), fish("critter.2", "Twin"), fish("critter.3", "Twin"),
                fish("critter.4", {"eng": ["broken"]})]
        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **kw: {"status": "ok", "data": rows}):
            for key, name in [("critter.1", "My favourite"), ("local.alias", "Calico Koi"),
                              ("local.short", "Koi"), ("local.twin", "Twin")]:
                server.record_collection_entry("42", "one", key, name, "wanted", "creatures",
                                               "Check the bend" if key == "local.alias" else "")
            plan = await server.what_should_i_do_next(creature_outing=hunting.Outing(biome="planetoid.tafa", planet_hour=12))
            self.assertEqual(plan["outing_plan"]["journal_entries"], [
                {"entry_id": "critter.1", "name": "My favourite", "note": ""},
                {"entry_id": "local.alias", "name": "Calico Koi", "note": "Check the bend", "duplicate_of": "critter.1"}])
            self.assertEqual(plan["recommendations"][0]["action"], "Look for My favourite.")
            trip = await server.plan_creature_outing("42", "one", biome="planetoid.tafa", planet_hour=22)
            targets = {t["entry_id"]: t for t in trip["targets"]}
            self.assertEqual(targets["local.alias"]["duplicate_of"], "critter.1")
            self.assertEqual(targets["local.short"]["name_match"], "no_match")
            self.assertEqual(targets["local.twin"]["name_match"], "ambiguous")
            self.assertEqual(trip["next_check"]["targets"], ["critter.1"])
            self.assertEqual([t["fit"] for t in trip["targets"][:2]], ["unconfirmed", "unconfirmed"])

    async def test_directory_failure_preserves_direct_lookup_and_reports_uncertain_names(self):
        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch") as fetch:
            server.record_collection_entry("42", "one", "critter.1", "Fish", "wanted")
            direct = {"kind": "critter", "id": "critter.1", "spawn": [{"weather": ["rain"]}]}
            fetch.side_effect = [{"status": "ok", "data": [direct]}, {"status": "source_unavailable"},
                                 {"status": "ok", "data": [direct]}]
            conditions = {"biome": "planetoid.tafa", "weather": "snow"}
            await server.plan_creature_outing("42", "one", **conditions)
            fetch.assert_awaited_once_with("/entities", ids="critter.1", langs="eng")
            server.record_collection_entry("42", "one", "local.secret", "Fish", "wanted", "creatures")
            trip = await server.plan_creature_outing("42", "one", **conditions)
            fetch.assert_awaited_with("/entities", ids="critter.1", langs="eng")
            self.assertEqual(trip["catalogue"]["name_lookup"]["status"], "source_unavailable")
            self.assertEqual(trip["targets"][0]["name_match"], "unavailable")
            self.assertEqual(trip["targets"][1]["fit"], "outside")

    async def test_weather_must_fit_the_same_window_as_the_islet_and_hour(self):
        islet = [{"id": hunting.STARSEA_ISLETS}]
        creatures = [
            {"id": "critter.1", "kind": "critter", "spawn": [
                {"biomes": islet, "weather": ["rain"], "hours": [[18, 6]]},
                {"biomes": islet, "weather": ["snow"], "hours": [[6, 18]]}]},
            {"id": "critter.2", "kind": "critter", "spawn": [
                {"biomes": [{"id": "planetoid.hexia"}], "weather": ["rain"]},
                {"biomes": islet, "weather": ["snow"]}]},
            {"id": "critter.3", "kind": "critter", "spawn": [{"biomes": islet}]},
        ]
        stops = [{"kind": "islet", "id": "islet.cove", "creatures": creatures}]

        def public(path, **params):
            self.assertNotIn("weather", params)
            return {"status": "ok", "data": {"/entities": creatures, "/islet": stops}[path]}

        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public):
            for creature in creatures:
                server.record_collection_entry("42", "one", creature["id"], "Fixture", "wanted")
            night = await server.plan_creature_outing("42", "one", planet_hour=22, weather="rain")
            self.assertEqual(night["conditions"]["weather"], "rain")
            stop, = night["islet_stops"]["stops"]
            self.assertEqual(stop["targets"], ["critter.1", "critter.3"])
            # The third one lists no weather or hour, so neither limits it.
            self.assertEqual(stop["matching_conditions"], ["critter.1", "critter.3"])
            day = await server.plan_creature_outing("42", "one", planet_hour=12, weather="rain")
            self.assertEqual(day["islet_stops"]["stops"][0]["targets"], ["critter.3"])
            self.assertEqual(day["islet_stops"]["next_stops"][0]["targets"], ["critter.1"])
            later = {t["entry_id"]: t["next_check"] for t in day["targets"] if "next_check" in t}
            self.assertEqual(later, {"critter.1": {"planet_hour": 19, "next_day": False}})
            self.assertFalse(any("next_check" in t for t in night["targets"]))
            dry = await server.plan_creature_outing("42", "one", weather="dry")
            self.assertEqual([(t["entry_id"], t["fit"]) for t in dry["targets"] if t["fit"] != "outside"],
                             [("critter.3", "matches")])

    async def test_next_check_groups_the_earliest_matches_after_midnight_without_guessing_a_transition(self):
        def creature(key, hours, weather):
            return {"id": key, "kind": "critter", "spawn": [{"hours": [hours], "weather": [weather]}]}
        table = [creature("critter.1", [6, 18], "rain"), creature("critter.2", [6, 18], "rain"),
                 creature("critter.3", [1, 5], "dry"), creature("critter.4", [9, 15], "rain")]
        def public(path, **params):
            return {"status": "ok", "data": {"/entities": table, "/islet": []}[path]}

        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
            for row in table:
                server.record_collection_entry("42", "one", row["id"], row["id"], "wanted")
            plan = await server.what_should_i_do_next(creature_outing=hunting.Outing(weather="rain", planet_hour=23))
            check = plan["outing_plan"]["next_check"]
            self.assertTrue(check["next_day"])
            self.assertEqual(check["planet_hour"], 7)
            self.assertCountEqual(check["names"], ["critter.1", "critter.2"])
            move = next(r for r in plan["recommendations"] if r.get("creature_outing"))
            self.assertIn("07:00 tomorrow in game", move["action"])
            fetch.assert_awaited_once()

            # A current catch keeps first place even if another window opens soon.
            plan = await server.what_should_i_do_next(creature_outing=hunting.Outing(weather="rain", planet_hour=8))
            self.assertEqual(plan["outing_plan"]["next_check"],
                             {"planet_hour": 10, "next_day": False, "names": ["critter.4"]})
            move = plan["recommendations"][0]
            self.assertIn("Look for", move["action"])
            self.assertIn("Try critter.4 at 10:00 today", move["reason"])

    async def test_later_stop_only_names_catches_with_matching_islet_rules_at_that_hour(self):
        def window(place, hours):
            return {"biomes": [{"id": place}], "hours": [hours]}

        night = window(hunting.STARSEA_ISLETS, [18, 6])
        mainland = window("planetoid.hexia", [18, 6])
        table = [{"id": "critter.1", "kind": "critter", "spawn": [night]},
                 {"id": "critter.2", "kind": "critter", "spawn": [mainland, window(hunting.STARSEA_ISLETS, [21, 6])]},
                 {"id": "critter.3", "kind": "critter", "spawn": [window(hunting.STARSEA_ISLETS, [6, 18])]}]
        islets = [{"kind": "islet", "id": "islet.cove", "name": "Cove", "creatures": table,
                   "unlock": {"game": "Find the dock"}}]

        def public(path, **params):
            return {"status": "ok", "data": {"/entities": table, "/islet": islets}[path]}

        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public) as fetch:
            for row, name in zip(table, ["Night fish", "Mainland fish", "Day fish"]):
                server.record_collection_entry("42", "one", row["id"], name, "wanted")
            plan = await server.what_should_i_do_next(creature_outing=hunting.Outing(planet_hour=12))
            self.assertEqual([call.args[0] for call in fetch.await_args_list], ["/entities", "/islet"])
            move = plan["recommendations"][0]
            self.assertEqual(move["action"], "Check Cove for Day fish.")
            self.assertIn("Check Cove for Night fish. Access: Find the dock", move["reason"])
            check = plan["outing_plan"]["next_check"]
            self.assertCountEqual(check["names"], ["Night fish", "Mainland fish"])
            self.assertEqual(check["stop"]["targets"], ["Night fish"])
            self.assertEqual(check["stop"]["unlock"], "Find the dock")
            self.assertNotIn("next_islet_check", plan["outing_plan"])

    def test_partial_weather_data_cannot_exclude_a_trip(self):
        for listed in (None, [], "rain", ["rain", None], ["rain", "mist"]):
            self.assertIsNone(hunting.weather_matches(listed, "dry"))
        self.assertTrue(hunting.weather_matches(["Snow", "mist"], "snow"))

    async def test_first_move_uses_the_matching_islet_instead_of_the_latest_wanted_name(self):
        def public(path, **params):
            def creature(key, weather):
                return {"id": key, "kind": "critter", "spawn": [
                    {"biomes": [{"id": hunting.STARSEA_ISLETS}], "weather": [weather]}]}
            data = {"/entities": [creature("critter.1", "rain"), creature("critter.2", "snow")],
                    "/islet": [{"kind": "islet", "id": "islet.lake", "name": "Lake",
                                "unlock": {"game": "Find the dock"}, "creatures": [{"id": "critter.1"}]}]}
            return {"status": "ok", "data": data[path]}

        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public) as lookup:
            server.record_collection_entry("42", "one", "critter.1", "Pond fish", "wanted")
            server.record_collection_entry("42", "one", "critter.2", "Snow crab", "wanted")
            await server.what_should_i_do_next()
            lookup.assert_not_awaited()
            server.save_goal("garden", "Water the garden", minutes=5)
            for report in (hunting.Outing(), hunting.Outing(biome=hunting.STARSEA_ISLETS)):
                plan = await server.what_should_i_do_next(creature_outing=report)
                self.assertEqual(plan["recommendations"][0]["goal_id"], "garden")
                move = next(r for r in plan["recommendations"] if r.get("creature_outing"))
                self.assertIn("listed here", move["reason"])
            trip = await server.what_should_i_do_next(creature_outing=hunting.Outing(weather="rain"))
            self.assertEqual(trip["recommendations"][0]["action"], "Check Lake for Pond fish.")
            self.assertEqual(trip["outing_plan"]["stop"]["unlock"], "Find the dock")
            self.assertEqual(trip["outing_plan"]["outside"], ["Snow crab"])
            dry = await server.what_should_i_do_next(creature_outing=hunting.Outing(weather="dry"))
            dry_move = next(r for r in dry["recommendations"] if r.get("creature_outing"))
            self.assertNotIn("Look for", dry_move["action"])
            lookup.reset_mock()
            server.record_collection_entry("42", "two", "critter.3", "Other planet", "wanted")
            both = await server.what_should_i_do_next(creature_outing=hunting.Outing(weather="rain"))
            lookup.assert_not_awaited()
            self.assertNotIn("outing_plan", both)

    async def test_mainland_daytime_rule_does_not_send_the_player_to_a_nighttime_islet_catch(self):
        rules = [{"biomes": [{"id": "planetoid.hexia"}], "hours": [[6, 18]]},
                 {"biomes": [{"id": hunting.STARSEA_ISLETS}], "hours": [[18, 6]]}]
        target = {"entry_id": "critter.1", "fit": "matches", "spawn": rules}
        with patch("petit_mcp.catalogue.fetch") as directory:
            result = await hunting.islet_stops([target], "planetoid.hexia", None, 12, "eng")
            self.assertEqual(result["stops"], [])
            directory.assert_not_awaited()

        def public(path, **params):
            fish = {"kind": "critter", "id": "critter.1", "spawn": rules}
            place = {"kind": "islet", "id": "islet.cove", "name": "Cove", "creatures": [fish],
                     "unlock": {"game": "Find the dock"}}
            return {"status": "ok", "data": {"/entities": [fish], "/islet": [place]}[path]}

        with TemporaryDirectory() as root, patch.dict("os.environ", {"PETIT_STATE_DIR": root}), \
                patch("petit_mcp.catalogue.fetch", side_effect=public):
            server.record_collection_entry("42", "one", "critter.1", "Night fin", "wanted")
            trip = await server.plan_creature_outing("42", "one", planet_hour=12)
            self.assertEqual(trip["islet_stops"]["stops"], [])
            self.assertNotIn("next_check", trip)
            self.assertEqual(trip["islet_stops"]["next_check"]["planet_hour"], 19)
            plan = await server.what_should_i_do_next(creature_outing=hunting.Outing(planet_hour=12))
            self.assertEqual(plan["recommendations"][0]["action"], "Look for Night fin.")
            self.assertIn("Try Cove for Night fin at 19:00 today", plan["recommendations"][0]["reason"])
            self.assertEqual(plan["outing_plan"]["next_islet_check"], {
                "planet_hour": 19, "next_day": False,
                "stop": {"name": "Cove", "targets": ["Night fin"], "unlock": "Find the dock"}})

    async def test_next_islet_skips_unlisted_stops_and_keeps_an_earlier_mainland_check(self):
        def creature(key, biome, start):
            rule = {"biomes": [{"id": biome}], "hours": [[start, 12]], "weather": ["rain"]}
            return {"kind": "critter", "id": key, "spawn": [rule]}

        table = [creature("critter.1", "planetoid.hexia", 1),
                 creature("critter.2", hunting.STARSEA_ISLETS, 2),
                 creature("critter.3", hunting.STARSEA_ISLETS, 6)]
        places = [{"kind": "islet", "id": "islet.lake", "name": "Lake", "creatures": table[2:]}]
        page = {"entries": [{"entry_id": item["id"], "name": item["id"], "note": None, "observed_at": None}
                            for item in table], "next_offset": None}
        with patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": table},
                                                            {"status": "ok", "data": places}]):
            trip = await hunting.outing(page, None, None, 22, "eng", "rain")
        self.assertEqual(trip["next_check"], {"next_day": True, "planet_hour": 2, "targets": ["critter.1"]})
        self.assertNotIn("next_stops", trip["islet_stops"])
        later = trip["islet_stops"]["next_check"]
        self.assertTrue(later["next_day"])
        self.assertEqual(later["planet_hour"], 7)
        self.assertEqual(later["stops"][0]["targets"], ["critter.3"])
