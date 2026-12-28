"""Exercise a returning player's briefing with independent card, bid and shelf readings."""

from datetime import datetime
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from petit_mcp import play, price_history, server, shop_stock
from petit_mcp.server import (get_returning_player_brief, get_shop_stock_changes, journal, list_collection_entries,
                              record_collection_entry, record_collection_page)


class ReturningBrief(unittest.TestCase):
    def setUp(self):
        state = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch("petit_mcp.server.private_dir", return_value=Path(state)))
        self.book = journal()

    def test_chronicle_does_not_hide_failed_card_or_market_refreshes(self):
        from petit_mcp.server import get_reading_coverage, get_saved_planet
        role = {"uid": "123", "server": "test"}
        card = {"role": role, "source": "HoYoLAB Planet Card", "observed_at": "2026-01-01T10:00:00Z",
                "facts": {"profile": {"level": 3}}}
        self.book.remember(card)
        self.book.finish_refresh("planet_card", "sign_in_required")
        self.book.finish_refresh("market", "sign_in_required")
        self.book.remember({**card, "source": "HoYoLAB Battle Chronicle", "observed_at": "2099-01-01T10:00:00Z"})
        brief = get_returning_player_brief(**role)
        self.assertIn("Market refresh failed", play.display_changes(brief))
        for report in (brief, get_saved_planet(**role), get_reading_coverage(**role)):
            warning = report["refresh_warnings"]["planet_card"]
            self.assertEqual(warning["observed_at"], card["observed_at"])
            self.assertIn("HoYoLAB", warning["action"])
        self.book.finish_refresh("market", "refreshed")
        self.assertEqual(set(get_returning_player_brief(**role)["refresh_warnings"]), {"planet_card"})
        self.book.remember({**card, "observed_at": "2099-01-01T11:00:00Z"})
        self.assertEqual(get_returning_player_brief(**role)["refresh_warnings"], {})
        # An assistant that sees no counted bag asks the player to list it again.
        self.assertNotIn("saved_bag", get_returning_player_brief(**role))
        server.record_bag_counts(**role, counts={"crop.8": 4}, observed_at=datetime.fromisoformat("2026-02-01T10:00:00Z"))
        self.assertEqual(get_returning_player_brief(**role)["saved_bag"]["stacks"], 1)

    def test_new_crop_bids_do_not_hide_a_failed_refresh_for_older_shelves(self):
        shop = {"kind": "shop", "source": "Starmigo", "observed_at": "2026-03-01T10:00:00Z",
                "facts": {"seeds": [{"id": 17, "name": "Fern Seeds"}]}}
        with self.book.open() as db:
            shop_stock.remember(db, shop_stock.from_shop(shop))
        self.book.finish_refresh("market", "sign_in_required")
        new_bid = {**shop, "observed_at": "2099-03-02T10:00:00Z",
                   "facts": {"crops": [{"id": 5, "name": "Wheat", "unit_price": 7}]}}
        with self.book.open() as db:
            price_history.remember(db, new_bid)

        brief = get_returning_player_brief()
        self.assertEqual(brief["home_crop_bids"]["listed_bids"][0]["unit_price"], 7)
        shelf = get_shop_stock_changes("seeds")
        self.assertEqual(shelf["listed_items"][0]["name"], "Fern Seeds")
        for result in (brief, shelf):
            warning = result["refresh_warnings"]["market"]
            self.assertEqual(warning["status"], "sign_in_required")
            self.assertEqual(warning["observed_at"], shelf["observed_at"])

        # A newer explicitly empty shelf is evidence and clears the old warning.
        with self.book.open() as db:
            shop_stock.remember(db, shop_stock.from_shop({**new_bid, "facts": {"seeds": []}}))
        current = get_returning_player_brief()
        self.assertEqual(current["home_shelves"]["seeds"]["listed_items"], [])
        self.assertEqual(current["refresh_warnings"], {})

    def test_collection_reports_use_their_own_dates_and_latest_state_without_notes(self):
        role = {"uid": "123", "server": "test"}
        since = datetime.fromisoformat("2026-03-01T10:00:00+02:00")
        later = datetime.fromisoformat("2026-03-01T08:00:00.000001Z")
        for server in ("test", "second"):
            self.book.remember({"role": {**role, "server": server, "nickname": "Fern"},
                                "observed_at": since.isoformat(), "facts": {"omnidex": {"collected": 23}}})
        record_collection_entry(uid="123", server="second", entry_id="fish.2", name="Other pond",
                                state="wanted", observed_at=later)
        record_collection_entry(**role, entry_id="fish.1", name="Fin", state="wanted", note="Private pier", observed_at=since)
        record_collection_entry(**role, entry_id="fish.2", name="Eel", state="wanted", observed_at=since)
        record_collection_page(**role, category="creatures", state="discovered", entries={"fish.1": "Blue fin"}, observed_at=later)
        self.assertIsNone(get_returning_player_brief(since)["collection_reports"])
        self.assertIsNone(get_returning_player_brief(**role)["collection_reports"])
        brief = get_returning_player_brief(since, **role, source="HoYoLAB Battle Chronicle")
        entries = brief["collection_reports"]["entries"]
        self.assertEqual([(e["name"], e["state"]) for e in entries], [("Blue fin", "discovered")])
        self.assertNotIn("note", entries[0])
        self.assertTrue(entries[0]["has_note"])
        self.assertNotIn("Private pier", str(brief))
        note = list_collection_entries(**role, entry_id=entries[0]["entry_id"])
        self.assertEqual([row["note"] for row in note["entries"]], ["Private pier"])
        self.assertEqual(list_collection_entries(**role, entry_id="fish.10")["entries"], [])
        self.assertEqual(list_collection_entries(**role, entry_id="fish.1", state="wanted")["entries"], [])
        self.assertIn("Discovered · Blue fin", play.display_changes(brief))
        self.assertEqual(list_collection_entries(**role, state="wanted", since=since)["entries"], [])
        self.assertEqual(list_collection_entries(**role, since=since)["entries"][0]["note"], "Private pier")
        record_collection_entry(**role, entry_id="fish.1", name="Blue fin", state="discovered", category="creatures",
                                note="New spot", observed_at=datetime.fromisoformat("2026-03-03T08:00:00Z"))
        with redirect_stdout(StringIO()) as changed:
            play.show_report_note(brief, "1")
        self.assertIn("That report has changed", changed.getvalue())
        self.assertNotIn("New spot", changed.getvalue())

    def test_terminal_dates_show_only_the_selected_planet_and_keep_roster_names_private(self):
        role = {"uid": "42", "server": "garden"}
        old = "2026-03-01T10:00:00+02:00"
        latest = "2026-03-02T09:00:00Z"
        self.book.remember({"role": role, "source": "HoYoLAB Planet Card", "observed_at": old,
                            "facts": {"neighbors": {"entries": [{"name": "Vale"}]}}})
        self.book.remember({"role": role, "source": "HoYoLAB Battle Chronicle", "observed_at": latest,
                            "facts": {"profile": {"level": 1}, "omnidex": {"categories": []}}})
        self.book.remember({"role": {**role, "server": "hill"}, "source": "Other source", "observed_at": latest,
                            "facts": {"neighbors": {"entries": []}}})
        with redirect_stdout(StringIO()) as output:
            play.main(["--uid", "42", "--server", "garden", "dates"])
        dates = output.getvalue()
        self.assertIn(f"Neighbor list · {play.observation_time(old)} · HoYoLAB Planet Card", dates)
        self.assertIn(f"Profile · {play.observation_time(latest)} · HoYoLAB Battle Chronicle", dates)
        self.assertIn("Omnidex categories (empty)", dates)
        self.assertNotIn("Vale", dates)
        self.assertNotIn("Other source", dates)

    def test_terminal_can_page_past_a_batch_with_one_timestamp(self):
        role = {"uid": "123", "server": "test"}
        self.book.remember({"role": role, "observed_at": "2026-03-01T10:00:00Z", "facts": {"profile": {"level": 1}}})
        record_collection_entry(**role, entry_id="plant.25", name="Orchid 25", state="wanted",
                                observed_at=datetime.fromisoformat("2026-03-01T11:00:00Z"), note="Behind the\nwindmill")
        record_collection_page(**role, category="plants", state="wanted", observed_at=datetime.fromisoformat("2026-03-02T10:00:00Z"),
                               entries={f"plant.{i:02}": f"Orchid {i:02}" for i in range(26)})
        args = ["changes", "--since", "2026-03-01T10:00:00Z"]
        with redirect_stdout(StringIO()) as first:
            play.main(args)
        self.assertIn("Wanted · Orchid 24", first.getvalue())
        self.assertNotIn("Orchid 25", first.getvalue())
        self.assertIn("--collection-offset 25", first.getvalue())
        with redirect_stdout(StringIO()) as second:
            play.main([*args, "--collection-offset", "25"])
        self.assertIn("Wanted · Orchid 25", second.getvalue())
        self.assertIn("--collection-offset 0", second.getvalue())
        self.assertNotIn("Orchid 24", second.getvalue())

        self.assertNotIn("windmill", second.getvalue())
        self.assertNotIn("changes note", second.getvalue())
        commands = ["changes next", "changes 2026-03-01T10:00Z", "changes bad-date", "5", "dates",
                    "changes next", "changes note 26", "changes previous", "changes note 26",
                    "changes", "changes note 26", "changes next", ""]
        with patch("builtins.input", side_effect=commands), redirect_stdout(StringIO()) as visit:
            play.main(["--interactive", "--uid", "123", "--server", "test"])
        output = visit.getvalue()
        self.assertEqual(output.count("Wanted · Orchid 24"), 2)
        self.assertEqual(output.count("Wanted · Orchid 25"), 1)
        self.assertEqual(output.count("No next page"), 2)
        self.assertIn("Try 'changes yesterday',", output)
        self.assertIn("Latest saved readings for UID 123 | server test", output)
        self.assertIn("type 'changes next'", output)
        self.assertIn("type 'changes previous'", output)
        self.assertIn("type 'changes note 26'", output)
        self.assertEqual(output.count("Orchid 25 · Behind the windmill"), 1)
        self.assertIn("on the current page of reports", output)
        self.assertIn("Open your collection reports first", output)
        self.assertNotIn("--collection-offset", output)

    def test_interactive_date_uses_local_midnight_or_the_players_explicit_offset(self):
        commands = ["changes today", "changes yesterday", "changes 2026-03-01 09:00", "changes 2026-03-01T09:00+02:00", ""]
        with patch("builtins.input", side_effect=commands), redirect_stdout(StringIO()), patch.object(play, "date") as clock, \
                patch.object(play, "get_returning_player_brief", wraps=get_returning_player_brief) as read:
            clock.today.return_value = datetime(2026, 3, 1).date()
            play.main(["--interactive"])
        today, yesterday, local, zoned = [call.args[0] for call in read.call_args_list]
        self.assertEqual((today.date() - yesterday.date()).days, 1)
        self.assertEqual((today.hour, yesterday.hour), (0, 0))
        self.assertEqual(local, datetime(2026, 3, 1, 9).astimezone())
        self.assertEqual(zoned, datetime.fromisoformat("2026-03-01T07:00Z"))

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
        omnidex = {"categories": [{"type_id": 2, "collected": 3, "total": 10}]}
        for day in (1, 2, 3, 4):
            self.book.remember({"role": {"uid": "123", "server": "test"},
                                "source": "HoYoLAB Planet Card" if day % 2 else "HoYoLAB Battle Chronicle",
                                "observed_at": f"2026-03-0{day}T08:00:00Z",
                                "facts": {"profile": {"level": day}, "omnidex": omnidex,
                                          "record_card": {"omnidex_progress": "12/20"} if day == 1 else {}}})
        with redirect_stdout(StringIO()) as output:
            play.main(["changes", "--source", "HoYoLAB Planet Card"])
        self.assertIn("Profile / Level: 1 to 3", output.getvalue())
        self.assertIn("Record card · Omnidex progress: 12/20 to not reported", output.getvalue())
        self.assertIn("plants · 3 of 10", output.getvalue())
        self.assertNotIn("may count differently", output.getvalue())
        self.assertIn("may count differently", play.display_changes(get_returning_player_brief()))
        self.assertNotIn("Unfinished collections", play.display_changes(get_returning_player_brief()))

    def test_names_compare_only_dated_rosters_on_the_selected_planet(self):
        role = {"uid": "42", "server": "test"}
        def remember(day, entries, uid="42"):
            self.book.remember({"role": {**role, "uid": uid}, "observed_at": f"2026-03-0{day}T08:00:00Z",
                                "facts": {"neighbors": {"entries": entries}} if entries is not None else {}})
        remember(1, [{"npc_name": "Aster"}, {"name": "Vale", "favor_level": 0}, {}])
        remember(2, None)
        remember(3, [{"name": "Rue", "favor_level": 3}, {"name": " VALE ", "favor_level": 2}])
        remember(4, [{"name": "Other planet"}], uid="43")
        remember(4, None)
        since = datetime.fromisoformat("2026-03-02T09:00:00+01:00")
        diff = get_returning_player_brief(since, **role)["neighbor_roster"]
        self.assertEqual((diff["newly_listed"], diff["no_longer_listed"]), (["Rue"], ["Aster"]))
        self.assertEqual((diff["earlier_unnamed_rows"], diff["latest_unnamed_rows"]), (1, 0))
        self.assertEqual((diff["compared_with"], diff["observed_at"]), ("2026-03-01T08:00:00Z", "2026-03-03T08:00:00Z"))
        with redirect_stdout(StringIO()) as output:
            play.main(["--uid", "42", "--server", "test", "changes", "--since", since.isoformat()])
        self.assertIn("VALE · Reported favor: 0 to 2", output.getvalue())
        self.assertNotIn("Rue · Reported favor", output.getvalue())
        self.assertNotIn("Other planet", output.getvalue())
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
