"""Verify dated and role-scoped comparisons of uneven Chronicle readings."""

from datetime import datetime
from pathlib import Path
import tempfile
import unittest

from petit_mcp.journal import Journal


class ProgressHistory(unittest.TestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.book = Journal(Path(state.name) / "player.sqlite3")

    def observe(self, day, value, server="home", **fields):
        self.book.remember({"role": {"uid": "1", "server": server},
            "observed_at": f"2026-01-{day:02d}T12:00:00+00:00",
            "facts": {"omnidex": {"collected": value, **fields}}})

    def test_record_card_progress_is_a_dated_display_value_not_a_counter(self):
        for day, facts in enumerate([{"record_card": {"omnidex_progress": "16/25"}},
                                     {"record_card": {"omnidex_progress": "18/25"}},
                                     {"profile": {"level": 5}}], start=1):
            self.book.remember({"role": {"uid": "1", "server": "home"},
                                "source": "HoYoLAB Battle Chronicle",
                                "observed_at": f"2026-03-0{day}T08:00:00Z", "facts": facts})
        last = self.book.changes("1", "home")
        self.assertEqual(last["record_card_omnidex_progress"], {"from": "18/25", "to": None})
        self.assertEqual(last["changes"], [])
        timeline = self.book.timeline("1", "home", None, 3)["readings"]
        self.assertEqual([row["record_card_omnidex_progress"] for row in timeline], [
            {"from": None, "to": "16/25"}, {"from": "16/25", "to": "18/25"}, {"from": "18/25", "to": None}])

    def test_only_two_observed_names_can_establish_a_profile_label_change(self):
        profiles = [{"planet": "Fixture Cove", "galaxy": "Fixture Sky"},
                    {"planet": "Fixture Bay", "galaxy": "Fixture Sky"},
                    {"planet": "Fixture Bay", "galaxy": None}]
        for day, profile in enumerate(profiles, start=1):
            self.book.remember({"role": {"uid": "1", "server": "home"},
                                "observed_at": f"2026-03-0{day}T08:00:00Z", "facts": {"profile": profile}})
        self.assertNotIn("profile_label_changes", self.book.changes("1", "home"))
        readings = self.book.timeline("1", "home", None, 3)["readings"]
        self.assertEqual(readings[1]["status"], "values_changed")
        self.assertEqual(readings[1]["profile_label_changes"], [
            {"field": "planet", "from": "Fixture Cove", "to": "Fixture Bay"}])
        self.assertNotIn("profile_label_changes", readings[2])

    def test_coverage_dates_each_section_without_exposing_values_or_reviving_an_empty_list(self):
        role = {"uid": "1", "server": "home"}
        old = {"observed_at": "2026-03-01T10:00:00+02:00", "source": "HoYoLAB Planet Card"}
        new = {"observed_at": "2026-03-01T09:00:00Z", "source": "HoYoLAB Battle Chronicle"}
        self.book.remember({**old, "role": role, "facts": {
            "profile": {"level": 2, "activity": {"online_at_observation": False}},
            "omnidex": {"collected": 5, "categories": [{"type_id": 1, "collected": 2}]},
            "neighbors": {"entries": [{"name": "Vale"}]}}})
        self.book.remember({**new, "role": role, "facts": {
            "record_card": {"residents": 0}, "profile": {"active_days": 0},
            "omnidex": {"collected": 0, "categories": None}}})
        self.observe(2, 55, server="another")
        self.assertEqual(self.book.coverage(**role)["sections"], {
            "profile": new, "record_card": new, "activity": old, "omnidex": new,
            "categories": {**old, "empty": False}, "neighbors": {**old, "empty": False}})
        empty = {**old, "observed_at": "2026-03-02T09:00:00Z"}
        self.book.remember({**empty, "role": role, "facts": {
            "neighbors": {"entries": []}, "omnidex": {"collected": None, "categories": []}}})
        report = self.book.coverage(**role)
        self.assertEqual(report["sections"]["omnidex"], new)
        for key in ("categories", "neighbors"):
            self.assertEqual(report["sections"][key], {**empty, "empty": True})
        self.assertEqual(self.book.coverage("2", "home")["status"], "no_saved_observation")

    def test_timezone_boundary_and_partial_observations(self):
        self.observe(1, "10", total=90, categories=[{"type_id": "2", "collected": "3"}])
        self.observe(2, 20)
        self.observe(3, 25, categories=[{"type": "plants", "collected": 5}])
        self.observe(4, 99, server="elsewhere")
        result = self.book.changes("1", "home", datetime.fromisoformat("2026-01-02T00:00:00+08:00"))
        self.assertEqual({row["field"]: row["delta"] for row in result["changes"]},
                         {"omnidex.collected": 15, "omnidex.categories.plants.collected": 2})
        self.assertEqual(result["incomparable_fields"], ["omnidex.total"])
        self.assertEqual(self.book.changes("1", "home")["changes"][0]["delta"], 5)

    def test_end_time_limits_both_readings_before_applying_the_baseline(self):
        for day, value in enumerate((5, 9, 6, 12), 1):
            self.observe(day, value)
        end = datetime.fromisoformat("2026-01-03T07:00:00-05:00")
        start = datetime.fromisoformat("2026-01-01T14:00:00+01:00")
        pair = self.book.changes("1", "home", start, until=end)
        self.assertEqual((pair["since"], pair["until"]), ("2026-01-01T12:00:00+00:00", "2026-01-03T12:00:00+00:00"))
        self.assertEqual(pair["changes"][0]["delta"], 1)
        self.assertEqual(self.book.changes("1", "home", until=end)["changes"][0]["delta"], -3)
        self.assertEqual(self.book.changes("1", "home", until=start)["status"], "first_observation")
        before = start.replace(hour=12)
        self.assertEqual(self.book.changes("1", "home", until=before)["status"], "no_reading_by_end")
        self.assertEqual(self.book.changes("1", "home", start, until=start.replace(hour=17))["status"], "no_later_observation")
        with self.assertRaisesRegex(ValueError, "after"):
            self.book.changes("1", "home", end, until=start)
        with self.assertRaisesRegex(ValueError, "timezone"):
            self.book.changes("1", "home", until=end.replace(tzinfo=None))

    def test_partial_rows_for_one_category_do_not_create_a_combined_counter(self):
        self.observe(1, 10, categories=[{"type": "plants", "collected": 2, "total": 9}])
        self.observe(2, 12, categories=[{"type_id": "2", "collected": 3}, {"type": "plants", "total": 10}])
        result = self.book.changes("1", "home")
        self.assertEqual(result["compared_fields"], ["omnidex.collected"])
        self.assertEqual(result["only_in_earlier"], ["omnidex.categories.plants.collected", "omnidex.categories.plants.total"])

    def test_unchanged_unfinished_requires_two_unambiguous_counts_from_one_source(self):
        card = "HoYoLAB Planet Card"
        for day, source in enumerate([None, None, card, card, "HoYoLAB Battle Chronicle"], start=1):
            rows = [
                {"type_id": "2", "collected": "3", "total": "10"} if day % 2 else
                {"type": "plants", "collected": 3, "total": 10},
                {"type_id": 1, "collected": 0, "total": 5},
                {"type_id": 3, "collected": 4, "total": 4},
                {"type_id": 4, "collected": 1, "total": 10 + day},
                {"type_id": 5, "collected": day, "total": 10},
                {"type_id": 6, "collected": 1},
                {"type": "ambiguous", "collected": 2, "total": 7},
            ]
            if day == 3:
                rows.extend([{"type": "ambiguous", "collected": 3, "total": 7},
                             {"type": "one-off", "collected": 1, "total": 3}])
            self.book.remember({"role": {"uid": "1", "server": "home"}, "source": source,
                                "observed_at": f"2026-03-0{day}T08:00:00Z", "facts": {"omnidex": {"categories": rows}}})
            if day in (2, 5):
                self.assertEqual(self.book.changes("1", "home")["unchanged_unfinished"], [])
        same = self.book.changes("1", "home", source=card)["unchanged_unfinished"]
        self.assertEqual([(row["category"], row["remaining"]) for row in same], [("creatures", 5), ("plants", 7)])

    def test_source_filter_precedes_baseline_and_pagination(self):
        card, chronicle = "HoYoLAB Planet Card", "HoYoLAB Battle Chronicle"
        for day, source in enumerate([card, chronicle, card, chronicle, card, chronicle], start=1):
            self.book.remember({"role": {"uid": "1", "server": "home"}, "source": source,
                                "observed_at": f"2026-03-0{day}T08:00:00Z", "facts": {"profile": {"level": day}}})
        since = datetime.fromisoformat("2026-03-02T08:00:00Z")
        self.assertIn("may count differently", self.book.changes("1", "home")["comparison_note"])
        net = self.book.changes("1", "home", since, source=card)
        self.assertEqual(net["changes"][0]["delta"], 4)
        self.assertNotIn("comparison_note", net)
        end = datetime.fromisoformat("2026-03-04T08:00:00Z")
        pair = self.book.changes("1", "home", since, source=card, until=end)
        self.assertEqual(pair["changes"][0], {"field": "profile.level", "from": 1, "to": 3, "delta": 2})
        first = self.book.timeline("1", "home", since, 1, source=card)
        last = self.book.timeline("1", "home", datetime.fromisoformat(first["next_since"]), 1, source=card)
        self.assertEqual([page["readings"][0]["changes"][0]["to"] for page in [first, last]], [3, 5])
        self.assertIsNone(last["next_since"])

    def test_counter_type_changes_and_missing_baselines(self):
        self.observe(2, "0")
        self.observe(3, 0)
        self.assertEqual(self.book.changes("1", "home")["changes"], [])
        before = datetime.fromisoformat("2026-01-01T00:00:00+00:00")
        after = datetime.fromisoformat("2026-01-04T00:00:00+00:00")
        self.assertEqual(self.book.changes("1", "home", before)["status"], "no_baseline_at_requested_time")
        self.assertEqual(self.book.changes("1", "home", after)["status"], "no_later_observation")

    def test_timeline_preserves_reversals_and_marks_missing_fields_across_pages(self):
        source = "HoYoLAB Planet Card"
        def capture(at, facts, server="home"):
            self.book.remember({"role": {"uid": "1", "server": server}, "source": source, "observed_at": at, "facts": facts})
        capture("2026-03-01T10:00:00Z", {"omnidex": {"collected": 8}})
        capture("2026-03-01T05:00:00.000005-05:00", {"omnidex": {"collected": 11}})
        capture("2026-03-01T10:00:00.000010+00:00", {"omnidex": {"collected": 8}})
        capture("2026-03-01T10:01:00Z", {"profile": {"level": 4}})
        capture("2026-03-01T10:01:01Z", {"profile": {"level": 4}})
        capture("2026-03-01T10:00:00.000001Z", {"omnidex": {"collected": 99}}, "other")
        first = self.book.timeline("1", "home", datetime.fromisoformat("2026-03-01T09:00:00Z"), 2)
        beginning = self.book.timeline("1", "home", None, 2, source=source)
        # Only the walk from the beginning points at pages from before the first reading.
        self.assertIn("search_journal_pages", beginning.pop("also_check"))
        self.assertEqual(beginning, {**first, "role": {"uid": "1", "server": "home"},
                                     "requested_since": None, "source_filter": source})
        self.assertIsNone(first["baseline_at"])
        self.assertEqual(first["readings"][0]["observed_counts"], {"omnidex.collected": 8})
        self.assertEqual(first["readings"][1]["changes"][0]["delta"], 3)
        endpoint = self.book.changes("1", "home", datetime.fromisoformat(first["next_since"]))
        self.assertEqual(endpoint["since"], first["next_since"])
        more = self.book.timeline("1", "home", datetime.fromisoformat(first["next_since"]), 5)
        self.assertEqual(more["baseline_at"], first["next_since"])
        self.assertEqual(more["readings"][0]["changes"][0]["delta"], -3)
        gap = more["readings"][1]
        self.assertEqual((gap["status"], gap["only_in_previous"], gap["only_in_this_reading"]),
                         ("no_comparable_counts", ["omnidex.collected"], ["profile.level"]))
        self.assertEqual(more["readings"][2]["status"], "comparable_values_unchanged")
        self.assertIsNone(more["next_since"])
        last = datetime.fromisoformat(more["readings"][-1]["observed_at"])
        self.assertEqual(self.book.timeline("1", "home", last, 2)["status"], "no_newer_reading")
        self.assertEqual(self.book.timeline("2", "home", last, 2)["status"], "no_readings")
