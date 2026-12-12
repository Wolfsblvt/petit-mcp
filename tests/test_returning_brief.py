"""Exercise a returning player's briefing with independent card, bid and shelf readings."""

from datetime import datetime
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from petit_mcp import play, price_history, shop_stock
from petit_mcp.server import get_returning_player_brief, journal


class ReturningBrief(unittest.TestCase):
    def setUp(self):
        state = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch("petit_mcp.server.private_dir", return_value=Path(state)))
        self.book = journal()

    def test_comparisons_use_each_sources_baseline_and_require_a_matching_role(self):
        for day in (1, 2, 3, 4):
            stamp = f"2026-03-0{day}T08:00:00Z"
            for uid in ("123", "456"):
                self.book.remember({"role": {"uid": uid, "server": "test"}, "observed_at": stamp,
                                    "facts": {"profile": {"level": day if uid == "123" else 9}}})
            shop = {"source": "Starmigo", "kind": "shop", "observed_at": stamp, "facts": {
                "crops": [{"id": 5, "name": "Wheat", "unit_price": day}], "crop_refresh_end_unix": 99,
                "seeds": [{"id": day, "name": f"Seed {day}"}] if day in (1, 4) else None}}
            with self.book.open() as db:
                price_history.remember(db, shop)
                shop_stock.remember(db, shop_stock.from_shop(shop))
        latest = get_returning_player_brief()
        self.assertEqual(latest["planet_progress"]["status"], "choose_role")
        self.assertEqual(latest["home_crop_bids"]["changes"][0]["delta"], 1)
        since = datetime.fromisoformat("2026-03-02T09:00:00+01:00")
        result = get_returning_player_brief(since, "123", "test")
        self.assertEqual(result["planet_progress"]["changes"][0]["delta"], 2)
        bids = result["home_crop_bids"]
        self.assertTrue(bids["period_expired"])
        self.assertEqual(bids["changes"], [{"id": "5", "name": "Wheat", "before": 2, "after": 4, "delta": 2}])
        seeds = result["home_shelves"]["seeds"]
        self.assertTrue(seeds["compared_with"].startswith("2026-03-01"))
        self.assertEqual(seeds["newly_listed"][0]["name"], "Seed 4")
        self.assertEqual(result["home_shelves"]["goods"]["status"], "needs_stock_reading")

        with redirect_stdout(StringIO()) as output:
            play.main(["--uid", "123", "--server", "test", "changes", "--since", since.isoformat()])
        text = output.getvalue()
        for expected in ["Planet 123 | test", "Profile / Level: 2 to 4", "Wheat: 2 to 4 Dough each",
                         "The displayed bid period has ended", "Newly listed: Seed 4", "No longer listed: Seed 1",
                         "No saved shelf reading", play.observation_time(seeds["compared_with"])]:
            self.assertIn(expected, text)
        with redirect_stdout(StringIO()) as multiple:
            play.main(["changes"])
        self.assertIn("456 | test", multiple.getvalue())
        self.assertIn("Wheat: 3 to 4 Dough each", multiple.getvalue())
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            play.main(["changes", "--since", "2026-03-02T09:00:00"])

    def test_source_choice_changes_both_planet_readings_in_the_terminal(self):
        for day in (1, 2, 3, 4):
            self.book.remember({"role": {"uid": "123", "server": "test"},
                                "source": "HoYoLAB Planet Card" if day % 2 else "HoYoLAB Battle Chronicle",
                                "observed_at": f"2026-03-0{day}T08:00:00Z", "facts": {"profile": {"level": day}}})
        with redirect_stdout(StringIO()) as output:
            play.main(["changes", "--source", "HoYoLAB Planet Card"])
        self.assertIn("Profile / Level: 1 to 3", output.getvalue())
        self.assertNotIn("may count differently", output.getvalue())
        self.assertIn("may count differently", play.display_changes(get_returning_player_brief()))

    def test_names_compare_only_dated_rosters_on_the_selected_planet(self):
        role = {"uid": "42", "server": "test"}
        def remember(day, entries, uid="42"):
            self.book.remember({"role": {**role, "uid": uid}, "observed_at": f"2026-03-0{day}T08:00:00Z",
                                "facts": {"neighbors": {"entries": entries}} if entries is not None else {}})
        remember(1, [{"npc_name": "Aster"}, {"name": "Vale"}, {}])
        remember(2, None)
        remember(3, [{"name": "Rue"}, {"name": " VALE "}])
        remember(4, [{"name": "Other planet"}], uid="43")
        remember(4, None)
        since = datetime.fromisoformat("2026-03-02T09:00:00+01:00")
        diff = get_returning_player_brief(since, **role)["neighbor_roster"]
        self.assertEqual((diff["newly_listed"], diff["no_longer_listed"]), (["Rue"], ["Aster"]))
        self.assertEqual((diff["earlier_unnamed_rows"], diff["latest_unnamed_rows"]), (1, 0))
        self.assertEqual((diff["compared_with"], diff["observed_at"]), ("2026-03-01T08:00:00Z", "2026-03-03T08:00:00Z"))
        self.assertEqual(get_returning_player_brief()["neighbor_roster"]["status"], "choose_role")
        remember(5, [])
        empty = get_returning_player_brief(**role)["neighbor_roster"]
        self.assertEqual(empty["no_longer_listed"], ["Rue", "VALE"])
        self.assertEqual(empty["newly_listed"], [])

    def test_missing_and_conflicting_prices_do_not_become_changes(self):
        self.assertEqual(get_returning_player_brief()["home_crop_bids"]["status"], "needs_shop_reading")
        records = []
        for day, pairs in [(1, [(1, 0), (2, 2)]), (2, [(1, 3), (2, 7), (2, 8), (None, 5), (3, None)])]:
            records.append(price_history.reading({"source": "Starmigo", "kind": "shop",
                "observed_at": f"2026-03-0{day}T08:00:00Z",
                "facts": {"crops": [{"id": key, "unit_price": bid} for key, bid in pairs]}}))
        compare = price_history.bid_changes(records, None)
        self.assertEqual([row["delta"] for row in compare["changes"]], [3])
        self.assertEqual(compare["incomparable_ids"], ["2", "3"])
        self.assertTrue(compare["unidentified_rows"])
        self.assertEqual(price_history.bid_changes(records[:1], None)["status"], "needs_earlier_reading")
        self.assertEqual(price_history.bid_changes(records, datetime.fromisoformat(records[-1]["observed_at"]))["status"],
                         "no_newer_reading")
