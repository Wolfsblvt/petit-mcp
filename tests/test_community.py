"""Use authenticated HTTP to exercise distinct player workspaces and optional write grants."""

import asyncio
from base64 import urlsafe_b64encode
from contextlib import asynccontextmanager, nullcontext
from dataclasses import replace
from datetime import UTC, date, datetime, timedelta
from hashlib import sha256
from importlib.util import find_spec
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import ANY, AsyncMock, patch
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

from cryptography.hazmat.primitives.asymmetric import rsa
import httpx
import jwt
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client
from starlette.applications import Starlette

from petit_mcp import galaxy, neighbor_reports, planet_deletion, quick_gifts, snowfall, wallet
from petit_mcp.ingredients import PlanetRole
from petit_mcp.community import CommunityJournal, CommunitySettings, PRIVATE_JOURNAL, READ, WRITE, application, workspace_id
from petit_mcp.owner_journal import OwnerJournal, OwnerOAuth
from petit_mcp.journal import Journal
from petit_mcp.share import ShareError, local_card, share_to_workspace
from petit_mcp.share_auth import CollectorLogin
from petit_mcp.submitted import SubmittedBoard, SubmittedCard, SubmittedShop, workspace_watch_results
from petit_mcp.transfer import restore_player
from petit_mcp.visits import DayGift, GiftReports, Visit
from offline import without_public_tables
from test_before_reset import public_reference as reset_reference
from test_catch_and_give import Catalogue as CatchCatalogue, biome, catch_gift_neighbors, creature
from test_decorating import Catalogue as FurnitureCatalogue
from test_shopping import FOOTPRINT, PLANET, public_tables as shop_tables
from test_outfits import public_tables as outfit_tables
from test_cooking_progress import paged_catalogue, public_fixture as cooking_catalogue, seed_paged_cooking
from test_crop_breeding import reference as farming_reference
from test_personal_answers import BERRY, GRAIN, ROLE as PERSONAL_ROLE, call as private_call, public as personal_catalogue
from test_share import FixtureVault
from test_neighbors import CookedGiftBudgetCatalogue, CookingCatalogue


PAGE_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
GREEN_PAGE_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQz0gEAAGSAOmbvPJvAAAAAElFTkSuQmCC"


class WatchEvidence(unittest.TestCase):
    def test_equal_time_sources_must_agree_on_the_watched_crop(self):
        stamp = datetime(2026, 3, 1, tzinfo=UTC)
        end = 4102444800
        wheat = {"id": 8, "name": "Wheat", "unit_price": 5}
        pair = SubmittedBoard(label="garden", home_observed_at=stamp, board_observed_at=stamp,
            crop_refresh_end_unix=end, home_bids=[wheat], listings=[{**wheat, "unit_price": 9,
            "stale_period": False, "visit_code": "market-fixture"}])
        target = [{"crop": "Wheat", "minimum_unit_bid": 7}]
        home = {"crops": [wheat], "crop_refresh_end_unix": end}
        def result(facts):
            return workspace_watch_results("garden", target, stamp, facts, pair)[0]
        self.assertEqual(result(home)["unit_bid"], 9)
        self.assertEqual(result({**home, "crops": [{**wheat, "unit_price": 6}]})["status"], "needs_bid_confirmation")
        self.assertEqual(result({**home, "crop_refresh_end_unix": 5})["status"], "needs_bid_confirmation")


class HostedPlayerJourney(unittest.IsolatedAsyncioTestCase):
    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_picture_edit_is_exact_and_withdraws_only_the_editing_players_waiting_files(self):
        self.enable_owner_recovery()
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        reader = self.token(player, READ)
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        key = {"entry_id": str(uuid4()), "planet": {"uid": "42", "server": "fixture"}}
        page = {**key, "title": "River", "player_text": "My words", "agent_note": "Another voice",
                "place": "Bench", "image_base64": PAGE_PNG}
        file = {"file_id": "fixture-picture", "download_url": "https://files.oaiusercontent.com/fixture",
                "mime_type": "image/png"}

        async def answer(token, name, args):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return result.get("structuredContent") or json.loads(result["content"][0]["text"])

        async with self.running():
            saved = await answer(writer, "remember_journal_page", page)
            await answer(other, "remember_journal_page", page)
            selection = {"picture_number": 1, "picture_sha256": saved["pictures"][0]["sha256"]}
            preview = {**key, "picture_edit": selection, "replacement_picture": file}
            before, = (await answer(reader, "search_journal_pages", key))["pages"]
            self.assertTrue((await self.call(reader, "correct_journal_page", preview))["isError"])
            with patch("petit_mcp.pages.read_attachment", return_value=GREEN_PAGE_PNG):
                review = await answer(writer, "correct_journal_page", preview)
                self.assertEqual((review["status"], review["action"]), ("review_required", "Replace picture"))
                self.assertNotIn("waiting", review["message"])
                confirmed = {**preview, "picture_edit": {**selection, "confirmed": True,
                             "reviewed_revision": review["reviewed_revision"]}}
                self.assertEqual((await answer(other, "correct_journal_page", confirmed))["status"], "not_current")
            self.assertEqual((await answer(reader, "search_journal_pages", key))["pages"], [before])

            postcard = {"picture_pages": [key["entry_id"]], "planet": key["planet"]}
            waiting = await self.call(writer, "make_journal_postcard", postcard)
            other_waiting = await self.call(other, "make_journal_postcard", postcard)
            book_id = waiting["_meta"]["book_id"]
            link = await answer(writer, "get_journal_book_link", {"book_id": book_id})
            path = httpx.URL(link["url"]).raw_path.decode()
            with patch("petit_mcp.pages.read_attachment", return_value=PAGE_PNG):
                self.assertTrue((await self.call(writer, "correct_journal_page", confirmed))["isError"])
            self.assertEqual((await self.http.head(path)).status_code, 200)

            with patch("petit_mcp.pages.read_attachment", return_value=GREEN_PAGE_PNG):
                results = await asyncio.gather(*(answer(writer, "correct_journal_page", confirmed) for _ in range(2)))
            self.assertCountEqual([item["status"] for item in results], ["replaced", "not_current"])
            replaced = next(result for result in results if result["status"] == "replaced")
            self.assertIn("postcard “", replaced["message"])
            self.assertIn("1 download link", replaced["message"])
            after, = (await answer(reader, "search_journal_pages", key))["pages"]
            self.assertEqual(after["pictures"], [review["replacement"]])
            self.assertEqual({field: after[field] for field in ("entry_id", "title", "recorded_at", "place",
                                                               "player_text", "agent_note")},
                             {field: before[field] for field in ("entry_id", "title", "recorded_at", "place",
                                                                "player_text", "agent_note")})
            self.assertEqual((await self.http.get(path)).status_code, 404)
            self.assertTrue((await self.call(writer, "get_journal_book_file", {"book_id": book_id}))["isError"])
            await answer(other, "get_journal_book_file", {"book_id": other_waiting["_meta"]["book_id"]})
            opened = await self.call(reader, "open_journal_picture", key)
            self.assertEqual(opened["content"][0]["data"], GREEN_PAGE_PNG)

            add = {**key, "picture_edit": {"action": "add"}, "replacement_picture": file}
            with patch("petit_mcp.pages.read_attachment", return_value=PAGE_PNG):
                attempts = await asyncio.gather(*(answer(writer, "correct_journal_page", add) for _ in range(2)))
                self.assertCountEqual([result["status"] for result in attempts], ["added", "already_added"])
                self.assertTrue((await self.call(reader, "correct_journal_page", add))["isError"])
            shown = await answer(reader, "show_journal_page", {**key, "expected_saved_at": saved["recorded_at"]})
            self.assertEqual(len(shown["pictures"]), 2)
            self.assertEqual(shown["pictures"][1]["sha256"], saved["pictures"][0]["sha256"])
            opened = await self.call(reader, "open_journal_picture", {**key, "picture_number": 2})
            self.assertEqual(opened["content"][0]["data"], PAGE_PNG)
            exported = await answer(reader, "export_workspace_data", {})
            self.assertEqual(exported["records"]["journal_pages"][0]["pictures"], shown["pictures"])
            made = await self.call(writer, "make_journal_book", {"title": "River pages", "planet": key["planet"]})
            self.assertFalse(made["isError"], made["content"])
            self.assertEqual(made["structuredContent"]["picture_count"], 2)
            fresh = await answer(writer, "get_journal_book_file", {"book_id": made["_meta"]["book_id"]})
            self.assertIn(PAGE_PNG, fresh["text"])
            postcard["picture_pages"] = [{"entry_id": key["entry_id"], "picture_number": 2}]
            selected = await self.call(writer, "make_journal_postcard", postcard)
            self.assertFalse(selected["isError"], selected["content"])
            self.assertEqual(selected["structuredContent"]["picture_count"], 1)

            private_key = {**key, "entry_id": str(uuid4())}
            kept = await answer(writer, "remember_journal_page",
                                {**private_key, "player_text": "Just for me", "keep_private": True})
            self.assertEqual(kept["status"], "private")
            hidden = {**private_key, "picture_edit": {"action": "add", "replacement_base64": PAGE_PNG}}
            refused = await answer(writer, "correct_journal_page", hidden)
            missing = await answer(writer, "correct_journal_page", {**hidden, "entry_id": str(uuid4())})
            self.assertEqual((refused["status"], refused["message"]), (missing["status"], missing["message"]))
            self.assertEqual(refused["status"], "not_found")

            deleted = await answer(writer, "forget_journal_page", key)
            self.assertIn("book “River pages.html”", deleted["message"])
            self.assertIn("postcard “", deleted["message"])
            self.assertNotIn("waiting", (await answer(writer, "forget_journal_page", key))["message"])

    async def test_read_only_planet_preview_shows_counts_and_requires_reconnection(self):
        player = str(uuid4())
        reader = self.token(player, READ)
        args = {"uid": "42", "server": "garden", "delete_pages": True}
        counts = {"will_delete": {"Bag counts": 2}, "stays": {"Personal journal pages": 1}}
        review = {"status": "review_required", "reviewed_revision": "a" * 64, **counts}
        with patch.object(CommunityJournal, "delete_saved_planet", return_value=(review, [])) as preview:
            async with self.running():
                response = await self.http.post("/mcp", headers={"Authorization": "Bearer " + reader},
                    json={"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}})
                response.raise_for_status()
                names = {tool["name"] for tool in response.json()["result"]["tools"]}
                self.assertIn("preview_forget_planet", names)
                self.assertNotIn("forget_planet", names)
                result = await self.call(reader, "preview_forget_planet", args)
        preview.assert_awaited_once_with(player, PlanetRole(uid="42", server="garden"), True)
        receipt = result["structuredContent"]
        self.assertEqual(receipt["status"], "write_access_required")
        self.assertNotIn("reviewed_revision", receipt)
        self.assertIn("Reconnect with permission to make changes (planet.write)", receipt["message"])
        self.assertEqual({key: receipt[key] for key in counts}, counts)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_delete_saved_planet_requires_its_own_workspace_review_and_preserves_other_records(self):
        from psycopg.types.json import Jsonb

        planet = {"uid": "42", "server": "garden"}
        other_planet = {**planet, "server": "forest"}
        player, neighbor = str(uuid4()), str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        reader = self.token(player, READ)
        other_writer = self.token(neighbor, f"{READ} {WRITE}")
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        owner = (self.settings.issuer, player)
        picture_id = str(uuid4())
        stamp = datetime(2026, 12, 1, tzinfo=UTC)
        setup = Jsonb({"planet": planet, "requirements": [{"name": "Wheat", "quantity": 3}]})

        async with journal.connect() as conn:
            rules = (planet_deletion.selections(PlanetRole(**planet), True, owner)
                     + planet_deletion.retained_selections(owner))
            tables = await conn.execute("""SELECT tablename FROM pg_tables
                WHERE schemaname=current_schema() AND tablename LIKE 'petit_%'""")
            self.assertEqual({row["tablename"] for row in await tables.fetchall()}, {rule.table for rule in rules})
            for subject, role in ((player, planet), (player, other_planet), (neighbor, planet)):
                key = (self.settings.issuer, subject, role["uid"], role["server"])
                await conn.execute("""INSERT INTO petit_ingredient_counts
                    (issuer,player,uid,server,item_id,quantity,observed_at) VALUES (%s,%s,%s,%s,'forage.1',3,%s)""",
                    (*key, stamp))
                await conn.execute("INSERT INTO petit_saved_task_boards VALUES (%s,%s,%s,%s,'{}')", key)
                await conn.execute("""INSERT INTO petit_submitted_cards
                    (issuer,player,uid,server,observed_at,reported_source,facts) VALUES (%s,%s,%s,%s,%s,'fixture','{}')""",
                    (*key, stamp))
                await conn.execute("""INSERT INTO petit_journal_pages
                    (issuer,player,scope,entry_id,request_hash,recorded_at,title,player_text,agent_note,image,
                    image_format,image_sha256,recall) VALUES (%s,%s,%s,%s,'fixture',%s,'Bench','My words','',%s,'png','fixture',false)""",
                    (*key[:2], f'{role["server"]}/{role["uid"]}', picture_id, stamp, b"fixture picture"))
            for goal in ("current", "undo"):
                await conn.execute("""INSERT INTO petit_goals (issuer,player,id,title,priority,done,setup)
                    VALUES (%s,%s,%s,'Grow wheat',3,false,%s)""", (*owner, goal, setup))
            await conn.execute("INSERT INTO petit_play_preferences VALUES (%s,%s,'usual_minutes','20')", owner)
        undo = await journal.delete(player, "undo")

        async with self.running():
            async def answer(token, name, args):
                result = await self.call(token, name, args)
                self.assertFalse(result.get("isError"), result["content"])
                return result.get("structuredContent") or json.loads(result["content"][0]["text"])

            read_only = await answer(reader, "preview_forget_planet", planet)
            review = await answer(writer, "preview_forget_planet", planet)
            self.assertEqual(read_only["will_delete"], review["will_delete"])
            self.assertEqual(read_only["status"], "write_access_required")
            self.assertEqual(review["will_delete"]["Goal undo copies"], 1)
            self.assertEqual(review["will_delete"]["Shared Planet Card and Battle Chronicle readings"], 1)
            self.assertEqual(review["stays"]["Journal pages kept just for you"], 1)
            self.assertEqual(review["stays"]["General play preferences"], 1)
            args = {**planet, "confirmed": True, "reviewed_revision": review["reviewed_revision"]}
            self.assertTrue((await self.call(reader, "forget_planet", args))["isError"])
            self.assertEqual((await answer(other_writer, "forget_planet", args))["status"], "planet_data_changed")
            self.assertEqual((await answer(writer, "forget_planet", args))["deleted"], review["will_delete"])
            self.assertEqual((await journal.undo_goal_deletion(player, "undo", undo["undo_id"]))["status"], "not_undoable")
            self.assertEqual({row["server"] for row in (await answer(writer, "list_planets", {}))["roles"]}, {"forest"})
            self.assertEqual((await answer(other_writer, "list_planets", {}))["roles"][0]["server"], "garden")

            old_save = {"entry_id": str(uuid4()), "planet": planet, "player_text": "Old save"}
            saved = await answer(writer, "remember_journal_page", old_save)
            undone = await answer(writer, "undo_journal_save", {
                "planet": planet, "entry_id": old_save["entry_id"], "undo_id": saved["undo_id"],
                "expected_saved_at": saved["recorded_at"],
            })
            self.assertEqual(undone["status"], "removed")
            shared_id = str(uuid4())
            for token, role in ((writer, planet), (writer, other_planet), (other_writer, planet)):
                await answer(token, "remember_journal_page", {
                    "entry_id": shared_id, "planet": role, "player_text": "A page for this journal."
                })
            combined = await self.call(writer, "make_journal_book", {"title": "Both journals", "all_journals": True})
            forest = await self.call(writer, "make_journal_book", {"title": "Forest", "planet": other_planet})
            neighbors = await self.call(other_writer, "make_journal_book", {"title": "Garden", "planet": planet})
            waiting_link = await answer(writer, "get_journal_book_link", {"book_id": combined["_meta"]["book_id"]})
            self.assertEqual((await self.http.head(waiting_link["url"])).status_code, 200)
            args = {**planet, "delete_pages": True}
            whole = await answer(writer, "preview_forget_planet", args)
            self.assertEqual(whole["will_delete"]["Original pictures on journal pages"], 1)
            self.assertEqual(whole["stays"]["Page take-back markers"], 2)
            self.assertIn("book “Both journals.html” (1 download link)", whole["message"])
            self.assertNotIn("Forest.html", whole["message"])
            deleted = await answer(writer, "forget_planet", {**args, "confirmed": True,
                                                           "reviewed_revision": whole["reviewed_revision"]})
            self.assertEqual(deleted["deleted"], whole["will_delete"])
            self.assertEqual(deleted["stays"]["Page take-back markers"], 2)
            self.assertIn("book “Both journals.html” (1 download link)", deleted["message"])
            self.assertEqual((await self.http.get(waiting_link["url"])).status_code, 404)
            self.assertTrue((await self.call(writer, "get_journal_book_file", {
                "book_id": combined["_meta"]["book_id"]}))["isError"])
            for token, made in ((writer, forest), (other_writer, neighbors)):
                self.assertFalse((await self.call(token, "get_journal_book_file", {
                    "book_id": made["_meta"]["book_id"]})).get("isError"))
            for retry in (old_save, {**old_save, "entry_id": picture_id}):
                self.assertEqual((await answer(writer, "remember_journal_page", retry))["status"], "taken_back")
        async with journal.connect() as conn:
            copies = await conn.execute("""SELECT scope,player,image FROM petit_journal_pages
                WHERE issuer=%s AND entry_id=%s""", (self.settings.issuer, picture_id))
            self.assertEqual({(row["scope"], row["player"], bytes(row["image"])) for row in await copies.fetchall()},
                             {("forest/42", player, b"fixture picture"), ("garden/42", neighbor, b"fixture picture")})

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_dough_history_export_and_removal_stay_in_the_players_workspace(self):
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        player, neighbor = str(uuid4()), str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        role = {"uid": "42", "server": "garden"}
        start = datetime.now(UTC) - timedelta(days=2, minutes=5)
        end = start + timedelta(days=2)
        catalogue = {"status": "ok", "data": [{"id": wallet.DOUGH, "name": {"eng": "Dough"}}]}
        async with self.running():
            async def call(token, tool, args):
                result = await self.call(token, tool, args)
                self.assertFalse(result.get("isError"), result["content"])
                return result.get("structuredContent") or json.loads(result["content"][0]["text"])

            old = await call(writer, "export_workspace_data", {})
            self.assertEqual(old["format"], "petit-workspace-v1")
            for date, amount in ((end, 200), (start, 100)):
                await call(writer, "record_bag_counts", {**role, "counts": {wallet.DOUGH: amount},
                                                        "observed_at": date.isoformat()})
            with patch("petit_mcp.catalogue.fetch", return_value=catalogue):
                view = await call(writer, "get_recorded_wallet", {**role, "target_dough": 300})
                other = await call(self.token(neighbor, READ), "get_recorded_wallet", role)
            self.assertEqual(view["dough_outlook"]["net_dough_per_day"], 50)
            self.assertEqual(other["dough_counts"], [])
            backup = await call(writer, "export_workspace_data", {})
            self.assertEqual(backup["format"], "petit-workspace-v2")
            self.assertEqual(backup["records"]["dough_history"][0]["quantity"], 100)
            self.assertEqual(backup["dough_player_file"]["format"], "petit-player-v34")
            with TemporaryDirectory() as tmp:
                root = Path(tmp)
                file = root / "player.json"
                file.write_text(json.dumps(backup["dough_player_file"]), encoding="utf-8")
                restore_player(file, root / "restored")
                records = Journal(root / "restored" / "companion.sqlite3").dough_counts(**role)
                self.assertEqual([row["quantity"] for row in records], [200, 100])
            await call(writer, "forget_ingredient_count", {**role, "item_id": wallet.DOUGH, "observed_at": end.isoformat()})
            self.assertEqual([row["quantity"] for row in await journal.dough_counts(player, **role)], [100])
            self.assertEqual((await call(writer, "export_workspace_data", {}))["format"], "petit-workspace-v1")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_goal_pages_follow_workspace_visibility(self):
        self.enable_owner_recovery()
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        reader = self.token(player, READ)
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        ref = {"scope": "personal", "entry_id": str(uuid4())}
        goal = {"id": "pond", "title": "Move the bench", "journal_page": ref}
        async with self.running():
            saved = (await self.call(writer, "remember_journal_page", {
                "entry_id": ref["entry_id"], "title": "Sunset", "player_text": "The trees hide the light"}))["structuredContent"]
            self.assertTrue((await self.call(other, "save_goal", goal))["isError"])
            self.assertTrue((await self.call(reader, "save_goal", goal))["isError"])
            self.assertFalse((await self.call(writer, "save_goal", goal)).get("isError"))
            later = {"scope": "personal", "entry_id": str(uuid4())}
            await self.call(writer, "remember_journal_page", {"entry_id": later["entry_id"], "player_text": "Rain"})
            finish = {"id": "pond", "journal_page": later}
            self.assertTrue((await self.call(reader, "finish_goal", finish))["isError"])
            unknown = {**finish, "journal_page": {**later, "entry_id": str(uuid4())}}
            self.assertTrue((await self.call(writer, "finish_goal", unknown))["isError"])
            self.assertFalse((await self.call(reader, "list_goals"))["structuredContent"]["goals"][0]["done"])
            self.assertEqual((await self.call(writer, "finish_goal", finish))["structuredContent"]["status"], "completed")
            edit = {"id": "pond", "changes": {"add_journal_page": later}}
            self.assertTrue((await self.call(reader, "edit_goal", edit))["isError"])
            self.assertFalse((await self.call(writer, "edit_goal", edit)).get("isError"))
            row = (await self.call(reader, "list_goals"))["structuredContent"]["goals"][0]
            self.assertEqual(row["journal_page"]["title"], "Sunset")
            self.assertEqual(row["supporting_journal_pages"][0]["player_text"], "Rain")
            answer = await self.call(reader, "export_workspace_data")
            self.assertFalse(answer.get("isError"), answer["content"])
            export = json.loads(answer["content"][0]["text"])
            self.assertEqual(export["records"]["goals"][0]["journal_page"], ref)
            receipt = (await self.call(writer, "delete_goal", {"id": "pond"}))["structuredContent"]
            undo = {"id": "pond", "undo_id": receipt["undo_id"]}
            self.assertTrue((await self.call(reader, "undo_goal_deletion", undo))["isError"])
            self.assertEqual((await self.call(other, "undo_goal_deletion", undo))["structuredContent"]["status"],
                             "not_undoable")
            await self.call(writer, "keep_journal_page_private", {
                "entry_id": ref["entry_id"], "expected_storage": "hosted_workspace",
                "expected_saved_at": saved["recorded_at"]})
            await self.call(writer, "forget_journal_page", {"entry_id": later["entry_id"]})
            restored = await self.call(writer, "undo_goal_deletion", undo)
            self.assertEqual(restored["structuredContent"]["pages_skipped"], 2)
            for name in ("list_goals", "export_workspace_data"):
                result = await self.call(reader, name)
                for hidden in ("Sunset", "The trees hide the light", ref["entry_id"], "Rain", later["entry_id"]):
                    self.assertNotIn(hidden, str(result))
            self.assertEqual((await self.call(other, "list_goals"))["structuredContent"]["goals"], [])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_undo_and_clear_only_the_reviewed_deletions(self):
        await CommunityJournal(self.settings).prepare()
        writer = self.token(str(uuid4()), f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test", "entry_id": "local.fern"}

        async def call(name, args=None):
            result = await self.call(writer, name, args)
            self.assertFalse(result["isError"], result)
            return json.loads(result["content"][0]["text"])

        async with self.running():
            await call("record_collection_entry", {**role, "name": "Fern", "state": "wanted", "note": "Near the mill"})
            await call("save_goal", {"id": "garden", "title": "Garden", "note": "Private idea", "done": True})
            before = await call("export_workspace_data")
            entry = await call("forget_collection_entry", role)
            goal = await call("delete_goal", {"id": "garden"})
            undo = {**role, "undo_id": entry["undo_id"]}
            restore = {"id": "garden", "undo_id": goal["undo_id"]}
            empty = await call("export_workspace_data")
            self.assertEqual(empty["counts"]["undoable_deletions"], 2)
            for text in ("Private idea", "Near the mill", entry["undo_id"], goal["undo_id"]):
                self.assertNotIn(text, str(empty))
            self.assertEqual((await call("undo_collection_forget", undo))["status"], "restored")
            self.assertEqual((await call("undo_goal_deletion", restore))["status"], "restored")
            self.assertEqual(await call("export_workspace_data"), before)
            await call("forget_collection_entry", role)
            late = {"id": "garden", "undo_id": (await call("delete_goal", {"id": "garden"}))["undo_id"]}
            async with CommunityJournal(self.settings).connect() as conn:
                await conn.execute("UPDATE petit_deleted_goals SET deleted_at=now()-interval '8 days' WHERE undo_id=%s",
                                   (late["undo_id"],))
            self.assertEqual((await call("undo_goal_deletion", late))["status"], "not_undoable")
            self.assertEqual((await call("export_workspace_data"))["counts"]["undoable_deletions"], 1)
            clear = {"expected_workspace": empty["workspace_id"], "reviewed_revision": empty["revision"]}
            self.assertEqual((await call("clear_workspace_data", clear))["status"], "workspace_changed")
            current = await call("export_workspace_data")
            clear["reviewed_revision"] = current["revision"]
            self.assertEqual((await call("clear_workspace_data", clear))["status"], "cleared_reviewed_data")
            self.assertFalse(any((await call("export_workspace_data"))["counts"].values()))

    def setUp(self):
        self.settings = CommunitySettings("https://id.example.test/", "https://id.example.test/keys",
            "https://community.example.test/mcp", os.environ.get("PETIT_TEST_DATABASE_URL", "unused"))
        self.signing = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        self.keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, self.keys)

    async def asyncSetUp(self):
        # Other test files call setUp by hand and never clean up, so this stays out of it.
        without_public_tables(self)

    def enable_owner_recovery(self):
        self.settings = replace(self.settings, private_journal_client_id="owner-client",
            owner_oauth=OwnerOAuth("https://id.example.test/authorize", "https://id.example.test/token",
                                   "https://id.example.test/introspect", "fixture-secret"))
        # These tests exercise JWT authorization and PostgreSQL. The browser journey exercises live introspection.
        active = patch("petit_mcp.owner_journal.OwnerJournal.active", return_value=True)
        active.start()
        self.addCleanup(active.stop)

    @asynccontextmanager
    async def running(self):
        async with self.app.router.lifespan_context(self.app), httpx.AsyncClient(transport=httpx.ASGITransport(app=self.app),
                base_url="https://community.example.test", headers={"Accept": "application/json, text/event-stream"}) as client:
            self.http = client
            yield

    def token(self, player, scopes, *, audience=None, client_id="test-client"):
        claims = {"iss": self.settings.issuer, "sub": player, "aud": audience or self.settings.resource, "scope": scopes,
                  "iat": datetime.now(UTC), "jti": str(uuid4()),
                  "email": "player@example.test", "email_verified": True,
                  "client_id": client_id, "exp": datetime.now(UTC) + timedelta(minutes=5)}
        return jwt.encode(claims, self.signing, algorithm="RS256", headers={"typ": "at+jwt"})

    async def call(self, access, name, arguments=None):
        response = await self.http.post("/mcp", headers={"Authorization": "Bearer " + access},
            json={"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments or {}}})
        response.raise_for_status()
        return response.json()["result"]

    async def test_achievement_reading_stays_inside_the_authenticated_workspace(self):
        from test_achievements import TABLE

        async def readings(journal, player, uid, server):
            if player != "reader":
                return []
            return [{"observed_at": "2026-03-01T10:00:00Z", "reported_source": "Card",
                     "facts": {"omnidex": {"collected": 27, "total": 200}}}]

        with (patch.object(CommunityJournal, "achievement_readings", readings),
              patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": TABLE}) as public):
            async with self.running():
                for player, gap in (("reader", 3), ("another", None)):
                    result = await self.call(self.token(player, READ), "plan_achievements",
                                             {"planet": PLANET, "query": "Omni-Curator"})
                    self.assertFalse(result["isError"], result)
                    self.assertEqual(result["structuredContent"]["achievements"][0]["remaining"], gap)
                reply = await self.call(self.token("reader", READ), "plan_achievements", {"query": "Dye furniture", "count": 12})
                self.assertEqual(reply["structuredContent"]["achievements"][1]["remaining"], 8)
                public.assert_called_with("/datasets/achievements", langs="eng")

    async def test_hosted_neighbor_visit_reads_private_gift_context_with_read_scope(self):
        fixture = CookingCatalogue()
        role = fixture.role
        count = {"item_id": "recipe.12", "quantity": 3, "observed_at": "2026-03-01T10:00:00Z"}
        gift = {"name": "Cove", "gift": "Cloud Tart", "visited_at": "2026-03-02T10:00:00Z", "note": "Loved it"}

        async def public(path, **params):
            if path == "/datasets/neighbor-routines":
                return {"status": "ok", "data": {"sections": []}}
            return await fixture.fetch(path, **params)

        with (patch.object(CommunityJournal, "list_neighbor_reports", return_value=[]),
              patch.object(CommunityJournal, "ingredient_counts", side_effect=lambda player, **_: [count] if player == "reader" else []) as bag,
              patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})),
              patch.object(CommunityJournal, "visit_history", side_effect=lambda player, **_: {"visits": [gift]} if player == "reader" else {}) as history,
              patch.object(CommunityJournal, "record_visit") as record,
              patch("petit_mcp.catalogue.fetch", side_effect=public)):
            async with self.running():
                request = {"planet": role, "slug": "fixture",
                           "gift_given": {"gift": "Silver Bun", "reaction": "She smiled"}}
                reply = await self.call(self.token("reader", READ), "plan_neighbor_visit", request)
                self.assertFalse(reply["isError"], reply)
                journal = json.loads(reply["content"][0]["text"])["visit_journal"]
                self.assertEqual(journal["gifts"], [gift])
                self.assertEqual(journal["bag_gifts"][0]["name"], "Dish 12")
                self.assertEqual(journal["save_gift"]["arguments"]["note"], "She smiled")
                bag.assert_awaited_once_with("reader", **role)
                self.assertEqual(set(history.await_args.kwargs["gift_names"]), {"fixture", "cove", "neighbor.1"})
                other = await self.call(self.token("another", READ), "plan_neighbor_visit", request)
                self.assertFalse(other["isError"], other)
                self.assertEqual(json.loads(other["content"][0]["text"])["visit_journal"]["status"], "nothing_saved")
                record.assert_not_awaited()
                self.assertNotIn("Silver Bun", str(fixture.calls))
                self.assertNotIn("Cloud Tart", str(fixture.calls))

    async def test_hosted_easy_gift_note_follows_exact_neighbor_and_planet(self):
        calls = []

        async def history(_journal, player, uid, server, name, limit, offset, **kwargs):
            self.assertTrue(kwargs["notes_only"])
            calls.append((player, uid, server, name, limit, offset))
            if player == "reader" and uid == "42" and server == "garden" and name == "Manna":
                return {"visits": [{"name": "Manna", "visited_at": "2026-03-01T10:00:00Z",
                                    "note": "Brought the tea recipe note."}]}
            return {"visits": []}

        with patch.object(CommunityJournal, "visit_history", history):
            async with self.running():
                token = self.token("reader", READ)
                def args(name):
                    return {"neighbor": name, "language": "deu", "planet": PLANET}
                manna = await self.call(token, "find_easy_neighbor_gifts", args("Manna"))
                yunguo = await self.call(token, "find_easy_neighbor_gifts", args("Yunguo"))
                manna_again = await self.call(token, "find_easy_neighbor_gifts", args("Manna"))
                prep = await self.call(token, "find_easy_neighbor_gifts", {
                    **args("Manna"), "selected_gifts": [{"id": "recipe.2010311", "quantity": 3}]})

        self.assertFalse(prep["isError"], prep)
        self.assertNotIn("last_visit_note", prep["structuredContent"])
        self.assertFalse(manna["isError"], manna)
        self.assertFalse(yunguo["isError"], yunguo)
        self.assertFalse(manna_again["isError"], manna_again)
        self.assertEqual([row[3] for row in calls], ["Manna", "Yunguo", "Manna"])
        self.assertEqual(manna["structuredContent"]["last_visit_note"]["note"], "Brought the tea recipe note.")
        self.assertNotIn("last_visit_note", yunguo["structuredContent"])
        self.assertEqual(manna_again["structuredContent"]["last_visit_note"],
                         manna["structuredContent"]["last_visit_note"])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_quick_gifts_reopens_overlapping_notes_for_one_player(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        role = {"uid": "42", "server": "garden"}
        day = {**role, "name": "Manna", "gift": "White Flower", "gifted_on": "2026-03-08",
               "time_zone": "America/New_York", "note": "Manna mentioned a lamp."}

        async def answer(token, tool, args):
            result = await self.call(token, tool, args)
            self.assertFalse(result["isError"], result)
            content = json.loads(result["content"][0]["text"])
            if tool == "find_easy_neighbor_gifts":
                self.assertEqual(result["structuredContent"], content)
            return content

        async with self.running():
            await answer(writer, "record_neighbor_visit", day)
            await answer(writer, "record_neighbor_visit", {
                **role, "name": "Manna", "visited_at": "2026-03-08T06:00:00Z", "note": "Manna asked about the orchard."})
            # A different calendar date can overlap in another zone and also be one of the newest notes.
            await answer(writer, "record_neighbor_visit", {**day, "gifted_on": "2026-03-07",
                         "time_zone": "Pacific/Honolulu", "note": "Manna talked about the festival."})
            await answer(other, "record_neighbor_visit", {**day, "note": "Someone else's note."})

        self.app = application(self.settings, self.keys)
        async with self.running():
            reader = self.token(player, READ)
            args = {"neighbor": "Manna", "planet": role, "local_timezone": "Pacific/Honolulu"}
            tool = "find_easy_neighbor_gifts"
            manna = await answer(reader, tool, args)
            notes = manna["possible_last_visit_notes"]
            self.assertEqual({row["note"] for row in notes},
                             {day["note"], "Manna asked about the orchard.", "Manna talked about the festival."})
            self.assertEqual({(row["gifted_on"], row["time_zone"]) for row in notes if row.get("precision") == "day"},
                             {("2026-03-08", "America/New_York"), ("2026-03-07", "Pacific/Honolulu")})
            for flags in ({"neighbor": "Yunguo"}, {"planet": {**role, "uid": "43"}},
                          {"selected_gifts": [{"id": "recipe.2010311", "quantity": 1}]}):
                excluded = await answer(reader, tool, {**args, **flags})
                self.assertNotIn("last_visit_note", excluded)
                self.assertNotIn("possible_last_visit_notes", excluded)
            self.assertEqual(await answer(reader, tool, args), manna)
            other_note = (await answer(other, tool, args))["last_visit_note"]
            self.assertEqual(other_note["note"], "Someone else's note.")

    async def test_hosted_bonds_use_only_the_callers_roster_and_discoveries(self):
        from test_neighbor_bonds import ROSTER, references

        async def roster(journal, player, uid, server):
            return ROSTER if player == "reader" else {"status": "no_neighbor_observation"}

        async def recipes(journal, player, uid, server):
            return {"recipe.1": {"state": "discovered"}} if player == "reader" else {}

        with (patch.object(CommunityJournal, "roster", roster),
              patch.object(CommunityJournal, "recipe_planning_evidence", recipes),
              patch.object(CommunityJournal, "list_neighbor_reports", return_value=[]),
              patch.object(CommunityJournal, "reward_discoveries", return_value=[]),
              patch("petit_mcp.catalogue.fetch", side_effect=references)):
            async with self.running():
                for player in ("reader", "another"):
                    access = self.token(player, READ)
                    result = await self.call(access, "plan_neighbor_bonds",
                                             {"planet": PLANET, "progress": [{"neighbor": "Fern", "bond_level": 6}]})
                    self.assertFalse(result["isError"], result)
                    answer = result["structuredContent"]
                    if player == "reader":
                        self.assertEqual(len(answer["neighbors"]), 7)
                        self.assertEqual(answer["suggestion"]["name"], "Fern")
                        self.assertEqual(answer["neighbors"][1]["rewards"]["recipe"]["ownership"], "owned")
                    else:
                        # Another player sees only the level they gave, with nothing from the first player's roster.
                        self.assertEqual([row["name"] for row in answer["neighbors"]], ["Fern"])
                        self.assertEqual(answer["neighbors"][0]["rewards"]["recipe"]["ownership"], "unknown")
                    flower = await self.call(access, "plan_neighbor_bonds", {
                        "planet": PLANET, "neighbor": "Fern", "language": "deu",
                        "progress": [{"neighbor": "Fern", "bond_level": 8}]})
                    self.assertFalse(flower["isError"], flower)
                    follow_up = flower["structuredContent"]["neighbors"][0]["bond_8_follow_up"]
                    self.assertEqual(follow_up["name"], "Freundschaftsblume")
                    self.assertIn("Blütentage", follow_up["guidance"])
                    self.assertIn("tooltip.gg", follow_up["guide_url"])
                    named = await self.call(access, "plan_neighbor_bonds", {"planet": PLANET, "neighbor": "Glenn"})
                    self.assertFalse(named["structuredContent"]["neighbors"][0]["listed"])
                    fern = await self.call(access, "plan_neighbor_bonds", {"planet": PLANET, "neighbor": "Fern"})
                    gift = fern["structuredContent"]["neighbors"][0]["rewards"]["recipe"]
                    self.assertEqual(gift["ownership"], "owned" if player == "reader" else "unknown")
                    self.assertIsNone(gift["levels_remaining"])

    async def test_hosted_omnidex_counts_require_write_and_use_only_the_callers_reports(self):
        player = str(uuid4())
        writer, reader = self.token(player, f"{READ} {WRITE}"), self.token(player, READ)
        role = {"uid": "42", "server": "test"}
        count = {"track": "fish", "collected": 62, "total": 120, "observed_at": "2025-01-03T08:00:00Z"}
        sections = [{"id": "collection-milestones", "rows": [{"category": {"eng": "Fish"}, "count": 65}]},
                    {"id": "archivist-ranks", "rows": [{"score": 30}]}]
        with (patch.object(CommunityJournal, "record_omnidex_count", return_value={"status": "recorded"}) as save,
              patch.object(CommunityJournal, "omnidex_counts", return_value=[count]) as read,
              patch.object(CommunityJournal, "card_readings", return_value=({"status": "no_saved_observation"}, {})),
              patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": {"sections": sections}})):
            async with self.running():
                arguments = {"report": {**role, **count}}
                self.assertTrue((await self.call(reader, "record_omnidex_count", arguments))["isError"])
                save.assert_not_awaited()
                self.assertFalse((await self.call(writer, "record_omnidex_count", arguments))["isError"])
                self.assertEqual(save.await_args.args[0], player)
                result = await self.call(reader, "plan_omnidex_rewards", role)
                self.assertFalse(result["isError"], result["content"])
                read.assert_awaited_once_with(player, "42", "test")
                answer = result.get("structuredContent") or json.loads(result["content"][0]["text"])
                self.assertEqual(answer["collection_tracks"][0]["current"], 62)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_omnidex_report_storage_is_scoped(self):
        from petit_mcp.omnidex_rewards import CountReport

        journal = CommunityJournal(self.settings)
        await journal.prepare()
        player = str(uuid4())
        report = CountReport(uid="42", server="test", track="fish", collected=62, total=120,
                             observed_at="2025-01-03T08:00:00Z")
        await journal.record_omnidex_count(player, report)
        self.assertEqual((await journal.omnidex_counts(player, "42", "test"))[0]["collected"], 62)
        self.assertFalse(await journal.omnidex_counts(str(uuid4()), "42", "test"))
        self.assertFalse(await journal.omnidex_counts(player, "43", "test"))

    async def test_hosted_catch_and_gift_questions_read_only_the_callers_own_marks(self):
        """The two journal reads are replaced, so this proves the hosted wiring and not the PostgreSQL queries."""
        planet = {"uid": "88", "server": "garden"}
        reset = datetime.now(UTC) + timedelta(hours=5)
        roster = {"status": "observed", "observed_at": "2026-12-01T00:00:00+00:00", "entries": [
            {"name": "Cove", "favor_level": 6}, {"name": "Elm"}], "unnamed_rows": 0}
        marks = [{"entry_id": "critter.1", "name": "Frost Trout", "state": "discovered", "category": "creatures",
                  "observed_at": "2026-12-01T00:00:00+00:00"}]
        donated = [{"creature_id": "critter.3", "name": "River Minnow", "mark": "donated", "source": "player_report",
                    "observed_at": "2026-12-01T00:00:00+00:00"}]
        catalogue = CatchCatalogue()
        seen = []

        async def collection(journal, player, uid, server, *args, **kwargs):
            seen.append(("collection", player, uid, server))
            return {"entries": marks if player == "player-one" else []}

        async def donations(journal, player, uid, server, mark=None):
            seen.append(("donations", player, uid, server))
            return {"entries": donated if player == "player-one" else []}

        async def roster_of(journal, player, uid, server):
            seen.append(("roster", player, uid, server))
            return roster if player == "player-one" else {"status": "no_neighbor_observation"}

        async def gifts(journal, player, uid, server, since, *, at=None):
            seen.append(("gifts", player, uid, server))
            return {"cove": "2026-12-28T00:30:00+00:00"} if player == "player-one" else {}

        async with self.running():
            def home(player, selected, asked):
                if selected is None:
                    return galaxy.Home()
                self.assertEqual(selected.model_dump(), planet)
                return galaxy.resolve(asked, "Hexia" if player == "player-one" else None)

            with patch("petit_mcp.catalogue.fetch", side_effect=catalogue.fetch), \
                    patch.object(CommunityJournal, "home", side_effect=home), \
                    patch.object(CommunityJournal, "planning_roles", return_value=[]), \
                    patch.object(CommunityJournal, "collection_entries", collection), \
                    patch.object(CommunityJournal, "list_museum_donations", donations), \
                    patch.object(CommunityJournal, "roster", roster_of), \
                    patch.object(CommunityJournal, "gifted_neighbors_since", gifts):
                async def answer(player, name, arguments):
                    result = await self.call(self.token(player, READ), name, arguments)
                    self.assertFalse(result["isError"], result["content"])
                    return result["structuredContent"]

                catch = {"kind": "fish", "season": "winter", "planet": planet}
                night = {"biomes": biome("hexia"), "seasons": ["winter"], "hours": [[18, 6]], "weather": ["snow"]}
                catalogue.tables["/critter"] = [creature(1, "Frost Trout", "fish", "Sea", night),
                                                creature(2, "Eel", "fish", "Sea", night)]
                query = {**catch, "same_spot": True, "planet_hour": "tonight"}
                owned = await answer("player-one", "find_what_to_catch", query)
                other = await answer("player-two", "find_what_to_catch", query)
                self.assertEqual(owned["spots"][0]["unknown"], ["Eel"])
                self.assertIn("saved from you", owned["galaxy_basis"])
                self.assertIn("Tell me", other["galaxy_basis"])
                self.assertEqual(other["spots"][0]["unknown"], ["Eel", "Frost Trout"])
                catalogue.tables["/critter"][0]["sellPrice"] = {"value": 220}
                ranked = await self.call(self.token("player-one", READ), "find_what_to_catch", {
                    **catch, "planet_hour": "tonight", "best_paid_first": True, "limit": 1})
                paid = ranked["structuredContent"]
                self.assertEqual(paid["creatures"][0]["sell_price"], 220)
                self.assertEqual(paid["unknown_prices"], {"count": 1, "examples": ["Eel"]})
                self.assertEqual(json.loads(ranked["content"][0]["text"]), paid)
                del catalogue.tables["/critter"]
                mine = await answer("player-one", "find_what_to_catch", catch)
                self.assertNotIn("Frost Trout", str(mine["creatures"]))
                self.assertIn("Frost Trout", mine["other_galaxy"])
                self.assertEqual({row["name"]: row["you"]["status"] for row in mine["creatures"]}["River Minnow"], "donated")
                theirs = await answer("player-two", "find_what_to_catch", catch)
                self.assertEqual({row["you"]["status"] for row in theirs["creatures"]}, {"unknown"})
                bare = await answer("player-two", "find_what_to_catch", {"kind": "insects", "weather": "snow"})
                self.assertEqual([row["name"] for row in bare["creatures"]], ["Snow Beetle"])

                clock = {"next_reset_at": reset.isoformat()}
                guide = {"manna": {"names": {"eng": "Manna", "deu": "Manna"},
                                   "first": {"id": "crop.10", "basis": "guide", "item": {"eng": "Sample Berry", "deu": "Probebeere"},
                                             "reaction": "guide_only", "how": {"eng": "Pick one.", "deu": "Pflück eine."},
                                             "why": {"eng": "Community suggestion.", "deu": "Community-Tipp."},
                                             "sources": ["https://example.test/gift-guide"]}, "alternatives": []}}
                with patch.object(quick_gifts, "guide", return_value=guide):
                    likes = await answer("player-one", "find_who_likes_item",
                                         {"item": "sample berries", "planet": planet, "clock": clock})
                self.assertEqual([row["name"] for row in likes["on_your_planet"]], ["Cove", "Elm"])
                self.assertEqual(likes["on_your_planet"][0]["favor_level"], 6)
                self.assertEqual(likes["on_your_planet"][0]["gift_today"]["status"], "reported")
                self.assertEqual(likes["sourced_gift_tips"][0]["basis"], "guide")
                self.assertEqual(likes["sourced_gift_tips"][0]["reaction"], "guide_only")
                with patch.object(quick_gifts, "guide", return_value=guide):
                    stranger = await answer("player-two", "find_who_likes_item", {"item": "Sample Berry", "planet": planet})
                self.assertEqual(stranger["on_your_planet"], [])
                self.assertEqual(stranger["roster"]["status"], "no_neighbor_observation")
                self.assertTrue({"player-one", "player-two"} >= {row[1] for row in seen})
                self.assertEqual({row[0] for row in seen if row[1] == "player-two"}, {"collection", "donations", "roster"})

                catalogue.tables["/neighbor"] = catch_gift_neighbors()
                args = {"planet": planet, "season": "winter", "planet_hour": "tonight", "clock": clock, "region": "hexia"}
                combined = await answer("player-one", "plan_catch_and_give", args)
                public = await answer("player-two", "plan_catch_and_give", args)
                fish = next(row for row in combined["creatures"] if row["name"] == "Winter Eel")
                resident, = fish["gift_recipients"]["on_your_planet"]
                self.assertEqual((resident["name"], resident["gift_today"]["status"]), ("Cove", "reported"))
                public_fish = next(row for row in public["creatures"] if row["name"] == "Winter Eel")
                self.assertEqual(public_fish["gift_recipients"]["on_your_planet"], [])
                cove, = public_fish["gift_recipients"]["other_neighbors"]
                self.assertNotIn("gift_today", cove)
                self.assertEqual(combined["creatures"][0]["name"], "Snow Beetle")
                self.assertEqual(catalogue.calls[-4:], [("/critter", {"langs": "eng"}), ("/neighbor", {"langs": "eng"})] * 2)
        private = json.dumps(catalogue.calls)
        for text in ("player-one", "player-two", "Cove", "Elm", "88"):
            self.assertNotIn(text, private)

    async def test_flower_breeding_keeps_each_players_counts_local(self):
        from test_flower_breeding import fetch, TOOL

        async def counts(journal, player, uid, server):
            return [{"item_id": "forage.1", "quantity": 2 if player == "one" else 1,
                     "observed_at": "2026-03-05T00:00:00Z"}]

        async with self.running():
            with patch("petit_mcp.catalogue.fetch", side_effect=fetch) as source, \
                    patch.object(CommunityJournal, "ingredient_counts", counts), \
                    patch.object(CommunityJournal, "list", return_value=[]), \
                    patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})):
                for player, quantity in (("one", 2), ("two", 1)):
                    result = await self.call(self.token(player, READ), TOOL, {"planet": PLANET, "target": "Coral Lily"})
                    self.assertFalse(result["isError"], result["content"])
                    parent = result["structuredContent"]["plans"][0]["steps"][0]
                    self.assertEqual((parent["quantity"], parent["short_by"]), (quantity, 2 - quantity))
                self.assertTrue(all(call.kwargs == {"langs": "eng"} for call in source.await_args_list))

    async def test_hosted_hair_dye_uses_only_the_callers_bag_or_this_questions_counts(self):
        from test_hair_dye import SAID, SOURCE, TOOL

        async def counts(journal, player, uid, server):
            return [{"item_id": key, "quantity": 30 if player == "one" else 2,
                     "observed_at": "2026-03-05T00:00:00Z"} for key in ("forage.2", "forage.3")]

        async with self.running():
            with patch("petit_mcp.catalogue.fetch", return_value=SOURCE) as source, \
                    patch.object(CommunityJournal, "ingredient_counts", counts), \
                    patch.object(CommunityJournal, "list", return_value=[]), \
                    patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})):
                for player, status in (("one", "ready"), ("two", "check_bag")):
                    reader = self.token(player, READ)
                    result = await self.call(reader, TOOL, {"planet": PLANET, "target": "lavender"})
                    self.assertFalse(result["isError"], result["content"])
                    answer = result["structuredContent"]
                    self.assertEqual(answer["interpreted_family"], "Purple")
                    self.assertEqual(answer["pairs"][0]["status"], status)
                spoken = await self.call(reader, TOOL, {"said_counts": SAID})
                self.assertEqual(spoken["structuredContent"]["pairs"][0]["status"], "if_confirmed")
                self.assertEqual([(c.args, c.kwargs) for c in source.await_args_list],
                                 [(("/datasets/hair-dye",), {"langs": "eng"})] * 3)

    async def test_hosted_shopping_uses_only_the_callers_wallet_and_selected_display(self):
        async def counts(journal, player, uid, server):
            self.assertEqual({"uid": uid, "server": server}, PLANET)
            return [{"item_id": FOOTPRINT, "quantity": 500, "observed_at": "2026-03-05T00:00:00Z"}] if player == "one" else []

        async def display(journal, player, label):
            if player != "one":
                return {"status": "no_saved_observation"}
            return {"source": "player-shared Starmigo shop", "label": label, "observed_at": "2026-03-06T00:00:00Z",
                    "facts": {"seeds": [{"name": "Bean Seeds", "id": 7}]}}

        async with self.running():
            with patch("petit_mcp.catalogue.fetch", side_effect=shop_tables), \
                    patch.object(CommunityJournal, "ingredient_counts", counts), patch.object(CommunityJournal, "latest_shop", display):
                async def ask(player, **args):
                    result = await self.call(self.token(player, READ), "browse_shops", args)
                    self.assertFalse(result["isError"], result["content"])
                    return result["structuredContent"]

                funds = {"planet": PLANET, "currency": "Footprints", "kind": "furniture"}
                self.assertEqual((await ask("one", **funds))["budget"]["amount"], 500)
                self.assertEqual((await ask("two", **funds))["status"], "balance_unknown")
                self.assertEqual((await ask("two", **funds, budget=300))["total_matches"], 1)
                for player in ("one", "two"):
                    seed, = (await ask(player, item="Bean Seeds", shop_label="home"))["entries"]
                    self.assertEqual("home_sighting" in seed, player == "one")

    async def test_hosted_outfit_keeps_wardrobes_local_to_the_caller(self):
        async def counts(journal, player, uid, server):
            self.assertEqual({"uid": uid, "server": server}, PLANET)
            return [{"item_id": "clothing.1", "quantity": 1, "observed_at": "2026-03-05T00:00:00Z"}] if player == "one" else []

        async with self.running():
            with patch("petit_mcp.catalogue.fetch", side_effect=outfit_tables), \
                    patch.object(CommunityJournal, "ingredient_counts", counts), \
                    patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})):
                async def ask(player, **args):
                    result = await self.call(self.token(player, READ), "plan_outfit", args)
                    self.assertFalse(result["isError"], result["content"])
                    return result["structuredContent"]

                ideas = await ask("one", feel="cool winter in blue")
                self.assertEqual(ideas["sets"][0]["published_set"], "Lake")
                args = {"planet": PLANET, "pieces": ["Lake Jeans", "Lake Coat"], "budget": {"amount": 200, "currency": "Dough"}}
                self.assertTrue((await ask("one", **args))["outfit"]["within_budget"])
                self.assertFalse((await ask("two", **args))["outfit"]["within_budget"])

    async def test_hosted_decorating_reads_only_the_callers_own_kept_look(self):
        """The goal read is replaced, so this proves the hosted wiring and not the PostgreSQL query."""
        look = {"feel": "cozy", "set": "Hearthside", "pieces": ["furniture.1", "furniture.2"], "have": ["furniture.1"]}
        catalogue = FurnitureCatalogue()
        seen = []

        async def goals(journal, player):
            seen.append(player)
            return [{"id": "bedroom", "title": "Cozy bedroom", "priority": 3, "minutes": None, "done": False,
                     **({"look": look} if player == "player-one" else {})}]

        async with self.running():
            with patch("petit_mcp.catalogue.fetch", side_effect=catalogue.fetch), patch.object(CommunityJournal, "list", goals):
                async def answer(player, arguments):
                    result = await self.call(self.token(player, READ), "plan_decorating", arguments)
                    self.assertFalse(result["isError"], result["content"])
                    return result["structuredContent"]

                ideas = await answer("player-two", {"feel": "a cozy cottage garden", "place": "garden"})
                self.assertEqual(ideas["sets"][0]["set"], "Hearthside")
                mine = await answer("player-one", {"goal_id": "bedroom", "have": ["Hearthside Chair"]})
                self.assertEqual(mine["have"], ["Hearthside Bed", "Hearthside Chair"])
                self.assertEqual(mine["missing"], 0)
                theirs = await answer("player-two", {"goal_id": "bedroom"})
                self.assertEqual(theirs["status"], "not_found")
        self.assertEqual(seen, ["player-one", "player-two"])
        private = json.dumps(catalogue.calls)
        for text in ("player-one", "player-two", "Hearthside Chair", "cozy", "bedroom"):
            self.assertNotIn(text, private)

    async def test_unfinished_owner_sign_ins_stay_in_their_own_browser(self):
        self.enable_owner_recovery()
        owner = OwnerJournal(self.settings, None, None, [READ, PRIVATE_JOURNAL])
        app = Starlette(routes=owner.routes())

        def browser():
            return httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="https://community.example.test",
                                     headers={"Origin": "https://community.example.test"})

        async def start(client):
            query = parse_qs(urlsplit((await client.post("/journal/sign-in")).headers["location"]).query)
            self.assertEqual(query["prompt"], ["login"])
            return query["state"][0], query["code_challenge"][0]

        grant = {"access_token": "fixture-access", "token_type": "Bearer"}
        token = SimpleNamespace(expires_at=int(datetime.now(UTC).timestamp()) + 300)
        with patch.object(owner, "provider_post", return_value=grant) as exchange, \
                patch.object(owner, "owner_token", return_value=token):
            async with browser() as alice, browser() as bob, browser() as late:
                state, challenge = await start(alice)
                sealed = alice.cookies["__Host-petit-owner-flow"]
                self.assertNotIn(state, sealed)
                others = [await start(bob) for _ in range(20)]
                self.assertEqual(owner.visits, {})
                # Another browser's state, a changed cookie and an old one all have to start again.
                for cookie, given in ((sealed, others[-1][0]), (sealed[:-8] + "AAAAAAA=", state), ("", state)):
                    async with browser() as stranger:
                        wrong = await stranger.get("/journal/callback", params={"state": given, "code": "one"},
                                                   headers={"Cookie": "__Host-petit-owner-flow=" + cookie})
                    self.assertEqual(wrong.headers["location"], "/journal?status=reconnect")
                old = json.dumps(["old-state", "old-verifier"]).encode()
                stale = owner.flow_seal.encrypt_at_time(old, int(datetime.now(UTC).timestamp()) - 601).decode()
                expired = await late.get("/journal/callback", params={"state": "old-state", "code": "one"},
                                         headers={"Cookie": "__Host-petit-owner-flow=" + stale})
                self.assertEqual(expired.headers["location"], "/journal?status=reconnect")
                exchange.assert_not_awaited()
                done = await alice.get("/journal/callback", params={"state": state, "code": "one"})
                self.assertEqual(done.headers["location"], "/journal")
                verifier = exchange.await_args.args[1]["code_verifier"]
                self.assertEqual(urlsafe_b64encode(sha256(verifier.encode()).digest()).decode().rstrip("="), challenge)
                self.assertIn("__Host-petit-owner-session", alice.cookies)
                self.assertNotIn("__Host-petit-owner-flow", alice.cookies)

    async def test_owner_bearer_recovery_configuration_does_not_downgrade_revocation(self):
        """The actual startup settings must not turn a broken web grant into legacy access."""
        base = {"PETIT_OAUTH_ISSUER": self.settings.issuer, "PETIT_OAUTH_JWKS": self.settings.jwks_url,
                "PETIT_PUBLIC_URL": self.settings.resource, "PETIT_DATABASE_URL": "unused",
                "PETIT_PRIVATE_JOURNAL_CLIENT_ID": "owner-client"}
        web = {"PETIT_OWNER_AUTHORIZATION_URL": "https://id.example.test/authorize",
               "PETIT_OWNER_TOKEN_URL": "https://id.example.test/token",
               "PETIT_OWNER_INTROSPECTION_URL": "https://id.example.test/introspect",
               "PETIT_OWNER_CLIENT_SECRET": "fixture-secret"}
        legacy = {"PETIT_OWNER_LEGACY_BEARER_RECOVERY": "1"}
        missing = {key: value for key, value in web.items() if key != "PETIT_OWNER_INTROSPECTION_URL"}
        cases = [
            ("web revoked", web, False, 403, 1, 0),
            ("web disabled", {}, False, 503, 0, 0),
            ("explicit legacy", legacy, False, 200, 0, 1),
            ("missing introspection", missing, True, 503, 0, 0),
            ("legacy flag cannot rescue partial web", {**missing, **legacy}, True, 503, 0, 0),
            ("empty web field with legacy", {**legacy, "PETIT_OWNER_INTROSPECTION_URL": ""}, True, 503, 0, 0),
            ("invalid introspection", {**web, "PETIT_OWNER_INTROSPECTION_URL": "http://id.example.test/introspect"}, True, 503, 0, 0),
            ("out-of-range introspection port", {**web, "PETIT_OWNER_INTROSPECTION_URL": "https://id.example.test:65536/introspect"}, True, 503, 0, 0),
            ("conflicting web and legacy modes", {**web, **legacy}, True, 503, 0, 0),
        ]
        cases.extend((f"malformed {setting}", {**web, setting: "https://id.example.test:invalid/endpoint"}, True, 503, 0, 0)
                     for setting in web if setting.endswith("_URL"))

        @asynccontextmanager
        async def connect(_journal):
            yield object()

        for name, config, warning, status, introspections, queries in cases:
            with self.subTest(name=name):
                with patch.dict(os.environ, {**base, **config}, clear=True), \
                        self.assertWarns(UserWarning) if warning else nullcontext():
                    self.settings = CommunitySettings.from_environment()
                keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
                self.app = application(self.settings, keys)
                owner = self.token("alice", f"{READ} {PRIVATE_JOURNAL}", client_id="owner-client")
                reader = self.token("alice", f"{READ} {PRIVATE_JOURNAL}", client_id="ordinary-client")
                with patch("petit_mcp.owner_journal.OwnerJournal.provider_post", return_value={"active": False}) as introspect, \
                        patch.object(CommunityJournal, "connect", connect), \
                        patch("petit_mcp.community_pages.private_records", return_value={"pages": [], "next_offset": None}) as records:
                    async with self.running():
                        route = "/mcp/v1/private-journal-pages"
                        response = await self.http.get(route, headers={"Authorization": "Bearer " + owner})
                        self.assertEqual(response.status_code, status)
                        self.assertEqual(response.headers["cache-control"], "private, no-store")
                        self.assertEqual(introspect.await_count, introspections)
                        self.assertEqual(records.await_count, queries)
                        if queries:
                            self.assertEqual(records.call_args.args[1], (self.settings.issuer, "alice"))
                        self.assertEqual((await self.http.get(route, headers={"Authorization": "Bearer " + reader})).status_code, 403)
                        self.assertEqual(records.await_count, queries)
                        home = await self.http.get("/")
                        self.assertIn("Open your private journal", home.text)
                        self.assertEqual("separate owner sign-in" in home.text, bool(self.settings.owner_oauth))
                        self.assertEqual("existing separately authorized owner recovery client" in home.text, bool(queries))
                        journal = await self.http.get("/journal")
                        if self.settings.owner_oauth:
                            self.assertEqual(journal.status_code, 200)
                            self.assertIn("Sign in to your private pages", journal.text)
                        else:
                            self.assertEqual(journal.status_code, 503)
                            self.assertNotIn("Sign in to your private pages", journal.text)
                            self.assertEqual("existing separately authorized owner recovery client" in journal.text, bool(queries))
                            original = await self.http.get("/journal/original", follow_redirects=True)
                            self.assertEqual(original.status_code, 503)
                            writer = self.token("alice", f"{READ} {WRITE}")
                            withdrawal = await self.call(writer, "keep_journal_page_private", {
                                "entry_id": str(uuid4()), "expected_saved_at": datetime.now(UTC).isoformat(),
                                "expected_storage": "hosted_workspace"})
                            self.assertEqual(withdrawal["structuredContent"]["status"], "owner_recovery_unavailable")

    async def test_denials_record_safe_correlated_operational_events(self):
        player = "private-fixture-subject"
        access = self.token(player, READ)
        with self.assertLogs("petit_mcp.community.events") as captured:
            async with self.running():
                response = await self.http.post("/mcp", json={})
                self.assertEqual(response.status_code, 401)
                result = await self.call(access, "save_goal", {"id": "garden", "title": "private fixture title"})
                self.assertTrue(result["isError"])

        events = [json.loads(record.getMessage()) for record in captured.records]
        denied = next(event for event in events if event["event"] == "http.authorization")
        scope = next(event for event in events if event["event"] == "workspace.authorization")
        self.assertEqual(denied["http_status"], 401)
        self.assertEqual(scope["reason"], "write_scope_required")
        self.assertEqual(scope["workspace_id"], workspace_id(self.settings.issuer, player))
        self.assertTrue(denied["request_id"])
        self.assertTrue(scope["request_id"])
        self.assertNotEqual(denied["request_id"], scope["request_id"])
        for private in (player, access, "private fixture title", "player@example.test"):
            self.assertNotIn(private, str(events))

    @unittest.skipUnless(find_spec("psycopg"), "requires the community extra")
    async def test_database_failure_event_omits_provider_message(self):
        import psycopg

        with patch("psycopg.AsyncConnection.connect", side_effect=psycopg.OperationalError("private database detail")):
            with self.assertLogs("petit_mcp.community.events") as captured:
                with self.assertRaisesRegex(RuntimeError, "temporarily unavailable"):
                    async with CommunityJournal(self.settings).connect():
                        self.fail("Unavailable connection should not yield")

        event = json.loads(captured.records[0].getMessage())
        self.assertEqual(event["event"], "database.operation")
        self.assertEqual(event["outcome"], "unavailable")
        self.assertEqual(event["error_type"], "OperationalError")
        self.assertNotIn("private database detail", captured.output[0])

    async def test_workspace_export_and_clear_report_confirmed_outcomes(self):
        player = "private-fixture-subject"
        owner = workspace_id(self.settings.issuer, player)
        access = self.token(player, f"{READ} {WRITE}")
        revision = "private-fixture-revision"
        results = [{"records": {"note": "private fixture note"}}, {"status": "workspace_changed"},
                   {"status": "cleared_reviewed_data"}]
        with patch.object(CommunityJournal, "workspace_data", side_effect=results):
            with self.assertLogs("petit_mcp.community.events") as captured:
                async with self.running():
                    await self.call(access, "export_workspace_data")
                    await self.call(access, "clear_workspace_data", {"expected_workspace": "other-workspace", "reviewed_revision": revision})
                    for _ in range(2):
                        await self.call(access, "clear_workspace_data", {"expected_workspace": owner, "reviewed_revision": revision})

        events = [json.loads(record.getMessage()) for record in captured.records]
        self.assertEqual([(event["event"], event["outcome"]) for event in events],
                         [("workspace.export", "success"), ("workspace.clear", "denied"),
                          ("workspace.clear", "rejected"), ("workspace.clear", "success")])
        self.assertTrue(all(event["workspace_id"] == owner for event in events))
        for private in (player, revision, "private fixture note", "other-workspace"):
            self.assertNotIn(private, str(events))

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_cooking_uses_the_same_reset_window_for_chef_and_dish_caps(self):
        await CommunityJournal(self.settings).prepare()
        role = {"uid": "42", "server": "garden"}
        player = str(uuid4())
        early = datetime(2026, 3, 1, 4, 59, 59, 999000, tzinfo=UTC)
        reset = datetime(2026, 3, 1, 5, 0, tzinfo=UTC)
        clock = {"game_server": "europe", "local_timezone": "America/Los_Angeles"}
        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + self.token(player, f"{READ} {WRITE}")
            async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    await session.initialize()

                    async def answer(tool, args):
                        result = await session.call_tool(tool, args)
                        self.assertFalse(result.isError, result.content)
                        return result.structuredContent

                    await answer("record_recipe_book", {"entries": [{**role, "recipe_id": "recipe.1", "name": "Sample Soup",
                                                                      "observed_at": early.isoformat(), "mark": "learned"}]})
                    await answer("record_bag_counts", {**role, "counts": {"forage.1": 5}, "observed_at": early.isoformat()})
                    await answer("record_cooking_report", {"report": {**role, "report_id": "pre-reset", "chef_level": 6,
                        "repeat_xp_cap_reached": True, "observed_at": early.isoformat(), "dishes": {
                            "recipe.1": {"daily_cap_reached": True, "proficiency_percent": 40}}}})
                    await answer("record_recipe_book", {"entries": [{**role, "recipe_id": "recipe.2",
                        "name": "Sample Tea", "mark": "learned", "observed_at": (reset + timedelta(minutes=1)).isoformat()}]})
                    with patch("petit_mcp.catalogue.fetch", side_effect=cooking_catalogue), \
                            patch("petit_mcp.cooking_progress.datetime", wraps=datetime) as planner_time, \
                            patch("petit_mcp.recipe_book.datetime", planner_time):
                        planner_time.now.return_value = early
                        before = await answer("plan_cooking_progress", {**role, "clock": clock})
                        await answer("record_cooking_report", {"report": {**role, "report_id": "remaining",
                            "observed_at": early.isoformat(), "dishes": {"recipe.1": {"remaining_today": 2}}}})
                        await answer("record_cooking_report", {"report": {**role, "report_id": "next-day",
                            "observed_at": (reset + timedelta(minutes=1)).isoformat(), "chef_level": 7,
                            "dishes": {"recipe.1": {"proficiency_percent": 60}}}})
                        conflict = await answer("plan_cooking_progress", {**role, "clock": clock})
                        planner_time.now.return_value = reset
                        after = await answer("plan_cooking_progress", {**role, "clock": clock})
                        await answer("record_bag_counts", {
                            **role, "counts": {"forage.1": 7}, "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                        waiting = await answer("plan_cooking_progress", {**role, "clock": clock})
                        menu = await answer("find_dishes_from_my_bag", role)
                        quest = await answer("resolve_quest_dish", {
                            **role, "dish_clue": "Sample Congee", "set_aside": {"forage.1": 6}, "order_reward_dough": 20})
                        self.assertEqual(quest["reserve_checks"], {"forage.1": {"requested": 6, "action": ANY}})
                        ingredients = await answer("plan_crafting_session", {**role, "crafts_by_recipe": {"dish-2": 1}})
                        preview = await answer("plan_recipe_from_journal", {
                            **role, "slug": "dish-3", "counts_for_this_check": {"forage.1": 1}})

        self.assertEqual(waiting["rotations"]["discovery_first"]["actions"], [])
        self.assertEqual(menu["status"], "needs_bag_counts")
        self.assertIsNone(quest["matches"][0]["recipe"]["order_reward_comparison"]["listed_raw_sell_value"])
        self.assertEqual(ingredients["stock_comparison"]["allocated_counts"], {})
        for result in (menu, quest, ingredients["stock_comparison"]):
            self.assertEqual(result["future_counts"], waiting["future_counts"])
        self.assertEqual(preview["stock_comparison"]["records_used"][0]["source"], "this_check")
        self.assertNotIn("future_counts", preview["stock_comparison"])
        self.assertTrue(before["repeat_xp_cap_reached"])
        soup = next(row for row in conflict["candidates"] if row["recipe_id"] == "recipe.1")
        self.assertEqual(soup["daily_limit_check"]["report_ids"], ["pre-reset", "remaining"])
        for rotation in conflict["rotations"].values():
            self.assertNotIn("recipe.1", [row["recipe_id"] for row in rotation["actions"]])
        self.assertEqual([row["recipe_id"] for row in before["later_reset"]], ["recipe.1"])
        self.assertIsNone(after["repeat_xp_cap_reached"])
        self.assertEqual(after["later_reset"], [])
        self.assertEqual(after["cooking_reset"]["game_day_started_local"], "2026-02-28T21:00:00-08:00")
        self.assertTrue(after["report"]["last_daily_observations"]["recipe.1"]["daily_cap_reached"]["value"])
        self.assertEqual(after["report"]["dishes"]["recipe.1"]["proficiency_percent"]["value"], 40)
        self.assertEqual(after["report"]["facts"]["chef_level"]["value"], 6)
        self.assertEqual(after["report"]["future_reports"][0]["report_id"], "next-day")
        self.assertEqual(after["known_learned_ids"], ["recipe.1"])
        self.assertEqual(after["future_recipe_marks"][0]["recipe_id"], "recipe.2")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_cooking_continuation_restarts_at_the_server_reset(self):
        await CommunityJournal(self.settings).prepare()
        role = {"uid": "42", "server": "garden"}
        early = datetime(2026, 3, 1, 4, 59, 59, tzinfo=UTC)
        reset = datetime(2026, 3, 1, 5, 0, tzinfo=UTC)
        options = {**role, "clock": {"game_server": "europe", "local_timezone": "America/Los_Angeles"}}
        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + self.token(str(uuid4()), f"{READ} {WRITE}")
            async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    await session.initialize()

                    async def call(name, args):
                        result = await session.call_tool(name, args)
                        self.assertFalse(result.isError, result.content)
                        return result.structuredContent

                    await seed_paged_cooking(call, role, early.isoformat())
                    with patch("petit_mcp.catalogue.fetch", side_effect=paged_catalogue), \
                            patch("petit_mcp.cooking_progress.datetime", wraps=datetime) as planner_time:
                        planner_time.now.return_value = early
                        first = await call("plan_cooking_progress", options)
                        more = first.get("next_page") or {"offset": first["next_offset"]}
                        planner_time.now.return_value = reset
                        restarted = await call("plan_cooking_progress", {**options, **more})

        self.assertEqual(restarted["candidates"][0]["recipe_id"], "recipe.1")
        self.assertTrue(restarted["page_restarted"])
        self.assertEqual(restarted["cooking_reset"]["game_day_started_local"], "2026-02-28T21:00:00-08:00")
        self.assertTrue(restarted["report"]["last_daily_observations"]["recipe.1"]["daily_cap_reached"]["value"])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_dish_answers_match_the_private_server_for_named_stacks_and_saved_levels(self):
        await CommunityJournal(self.settings).prepare()
        stamp = datetime.now(UTC).isoformat()
        seed = [("record_bag_counts", {**PERSONAL_ROLE, "counts": {BERRY: 3, GRAIN: 2}}),
                ("record_recipe_book", {"entries": [{**PERSONAL_ROLE, "recipe_id": "recipe.1", "name": "Sample Tart",
                                                     "mark": "learned", "observed_at": stamp}]}),
                ("record_cooking_report", {"report": {**PERSONAL_ROLE, "report_id": "evening", "source": "screenshot",
                                                      "observed_at": stamp, "chef_level": 4}})]
        asks = [("find_dishes_from_my_bag", PERSONAL_ROLE), ("resolve_quest_dish", {**PERSONAL_ROLE, "dish_clue": "Sample Tart"}),
                ("resolve_quest_dish", {**PERSONAL_ROLE, "dish_clue": "Sample Tart", "chef_level": 5})]

        def essentials(menu, quest, stated):
            tart = next(row for row in menu["dishes"] if row["recipe_id"] == "recipe.1")
            return {"menu_level": menu["chef_level_evidence"], "tart": (tart["stock_status"], tart["chef_level_check"],
                                                                        sorted(row.get("name") for row in tart["counts_used"])),
                    "quest_level": quest["chef_level_evidence"], "quest_check": quest["matches"][0]["recipe"]["chef_level_check"],
                    "stated": (stated["chef_level_evidence"], stated["matches"][0]["recipe"]["chef_level_check"])}

        fetch, _ = personal_catalogue()
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"PETIT_STATE_DIR": temp}), \
                patch("petit_mcp.catalogue.fetch", side_effect=fetch):
            for name, args in seed:
                await private_call(name, args)
            private = essentials(*[await private_call(name, args) for name, args in asks])
        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + self.token(str(uuid4()), f"{READ} {WRITE}")
            async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    await session.initialize()

                    async def call(name, args):
                        result = await session.call_tool(name, args)
                        self.assertFalse(result.isError, result.content)
                        return result.structuredContent

                    for name, args in seed:
                        await call(name, args)
                    with patch("petit_mcp.catalogue.fetch", side_effect=fetch):
                        hosted = essentials(*[await call(name, args) for name, args in asks])

        self.assertEqual(hosted, private)
        self.assertEqual(hosted["menu_level"]["report_id"], "evening")
        self.assertIn("Sample Berry", hosted["tart"][2])
        self.assertEqual(hosted["stated"][0], {"level": 5, "source": "player_supplied"})

    async def test_hosted_islet_choice_uses_only_the_readers_planet(self):
        from test_voyage import CHART, PLANET, tables

        with patch("petit_mcp.catalogue.fetch", side_effect=tables), \
                patch.object(CommunityJournal, "planning_roles", return_value=[PLANET]) as roles, \
                patch.object(CommunityJournal, "home", return_value=galaxy.Home()), \
                patch.object(CommunityJournal, "collection_entries", return_value={"entries": []}), \
                patch.object(CommunityJournal, "list_museum_donations") as marks, \
                patch.object(CommunityJournal, "list", return_value=[]), \
                patch.object(CommunityJournal, "ingredient_counts", return_value=[]), \
                patch.object(CommunityJournal, "gift_reports", return_value=None):
            alice, bob = str(uuid4()), str(uuid4())
            marks.side_effect = lambda player, *_: {"entries": [{"creature_id": "critter.2", "mark": "not_donated"}]
                                                     if player == alice else []}
            async with self.running():
                answers = []
                for player in (alice, bob):
                    result = await self.call(self.token(player, READ), "plan_starsea_voyage", {"report": CHART})
                    answers.append(result["structuredContent"]["recommendation"]["first"])
                roles.return_value = []
                result = await self.call(self.token(bob, READ), "plan_starsea_voyage", {"report": {"want": ["Blue fin"]}})
            self.assertEqual(answers[0]["islet"], "Pebble Pond Islet")
            self.assertEqual(answers[0]["leads"][0]["reasons"], ["not_donated"])
            self.assertEqual(answers[1]["islet"], "Moon Ore Islet")
            self.assertIsNone(result["structuredContent"]["planet"])
            self.assertEqual(result["structuredContent"]["recommendation"]["first"]["islet"], "Pebble Pond Islet")

    async def test_hosted_reset_returns_the_countdown_and_keeps_stale_tasks_conditional(self):
        now = datetime(2026, 12, 27, 4, 41, tzinfo=UTC)
        checklist = {"observed_at": (now - timedelta(days=1)).isoformat(),
                     "tasks": [{"board": "footprints", "title": "Open catch", "done": False}]}
        with patch("petit_mcp.catalogue.fetch", side_effect=reset_reference), \
                patch("petit_mcp.before_reset.datetime", wraps=datetime) as planner_time:
            planner_time.now.return_value = now
            async with self.running():
                result = await self.call(self.token("reader", READ), "plan_before_reset", {
                    "clock": {"game_server": "europe"}, "minutes": 40,
                    "checklist": checklist, "use_saved_plan": False})
        self.assertFalse(result["isError"], result["content"])
        answer = result["structuredContent"]
        self.assertEqual(json.loads(result["content"][0]["text"]), answer)
        self.assertEqual((answer["reset"]["seconds_until_reset"], answer["minutes_available"]), (19 * 60, 40))
        self.assertEqual(answer["reset"]["display_clock"], "UTC (player time zone unknown)")
        previous, = answer["actions"][0]["footprints_at_stake"]
        self.assertTrue(previous["needs_recheck"])
        self.assertEqual(previous["listed_rewards"][0]["name"], "Snowspring Archiboo")

    async def test_hosted_introduction_opens_with_tools_this_player_can_use(self):
        routes = {"list_planets", "find_what_to_catch", "find_creature_homes", "plan_earn_dough", "plan_achievements", "plan_neighbor_bonds", "what_should_i_do_next", "plan_neighbor_gift_round", "plan_cooking_progress",
                  "resolve_quest_dish", "plan_crop_breeding", "plan_flower_breeding", "plan_hair_dye", "plan_before_reset", "plan_recorded_harvest_sale",
                  "record_cooking_report", "record_named_bag_counts", "record_neighbor_visit", "remember_journal_page",
                  "suggest_journal_outing", "plan_crafting_session", "plan_decorating", "browse_shops", "plan_outfit",
                  "plan_starsea_voyage", "plan_friend_visit", "find_what_is_special", "plan_bigger_project",
                  "identify_what_i_found", "correct_journal_page", "find_easy_neighbor_gifts"}
        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + self.token(str(uuid4()), f"{READ} {WRITE}")
            async with streamable_http_client("https://community.example.test/mcp", http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    initialized = await session.initialize()
                    offered = {entry.name for entry in (await session.list_tools()).tools}
        opening = (initialized.instructions or "")[:2000]
        self.assertEqual({name for name in routes if name not in opening}, set())
        self.assertEqual(routes - offered, set())

    async def test_creature_home_crafting_uses_the_callers_saved_bag(self):
        from test_creature_homes import TABLES

        async def counts(journal, player, uid, server):
            self.assertEqual((uid, server), ("42", "fixture"))
            return [{"item_id": "forage.1", "quantity": 2, "observed_at": "2026-01-01T10:00:00Z"}] if player == "reader" else []

        async def public_table(path, **params):
            self.assertEqual(params, {"langs": "deu,eng"})
            return {"status": "ok", "data": TABLES[path]}

        with (patch.object(CommunityJournal, "ingredient_counts", counts),
              patch.object(CommunityJournal, "gift_reports", return_value=None),
              patch.object(CommunityJournal, "collection_entries", return_value={"entries": []}),
              patch("petit_mcp.catalogue.fetch", side_effect=public_table)):
            async with self.running():
                for player, missing in (("reader", 1), ("another", None)):
                    result = await self.call(self.token(player, READ), "find_creature_homes",
                                             {"planet": {"uid": "42", "server": "fixture"},
                                              "creature": "Testforelle", "language": "deu"})
                    self.assertFalse(result["isError"], result)
                    answer = result["structuredContent"]
                    self.assertEqual(answer["homes"][0]["recipe"]["materials"][0]["missing"], missing)
                    self.assertEqual(answer["vignettes"]["setups"][0]["name"], "Testteich")

    async def test_hosted_wardrobe_guide_distinguishes_outfit_suggestions_and_dye_from_gifts(self):
        tool = "get_neighbor_wardrobe_guide"
        reader = self.token(str(uuid4()), READ)
        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + reader
            async with streamable_http_client("https://community.example.test/mcp", http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    initialized = await session.initialize()
                    self.assertIn(tool, initialized.instructions or "")
                    topics = ("clothing_gifts", "outfit_suggestions", "dye")
                    for topic, uses_daily_gift in zip(topics, (True, False, False), strict=True):
                        with self.subTest(topic=topic):
                            result = await session.call_tool(tool, {"topic": topic})
                            self.assertFalse(result.isError, result.content)
                            answer = result.structuredContent
                            self.assertEqual(answer["topic"], topic)
                            self.assertIs(answer["uses_daily_gift"], uses_daily_gift)
                            self.assertTrue(answer["sources"])
                            self.assertTrue(all(source["url"].startswith("https://") for source in answer["sources"]))

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_personal_board_needs_no_planet_and_stays_out_of_planet_plans(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer, reader = self.token(player, f"{READ} {WRITE}"), self.token(player, READ)
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        planet = {"uid": "42", "server": "garden"}

        async def answer(token, name, arguments=None):
            result = await self.call(token, name, arguments)
            self.assertFalse(result["isError"], result["content"])
            return result.get("structuredContent") or json.loads(result["content"][0]["text"])

        def report(title):
            return {"checklist": {"tasks": [{"board": "footprints", "title": title, "done": False}]}}

        async with self.running():
            self.assertTrue((await self.call(reader, "save_task_checklist", report("Open catch")))["isError"])
            saved = (await answer(writer, "save_task_checklist", report("Open catch")))["board"]
            self.assertIsNone(saved["planet"])
            self.assertEqual((await answer(other, "get_saved_task_checklist"))["status"], "missing")
            self.assertEqual((await answer(reader, "get_saved_task_checklist", {"planet": planet}))["status"], "missing")
            workspace = await answer(reader, "get_workspace", {"include_data_summary": True})
            self.assertEqual((workspace["counts"]["saved_task_boards"], workspace["planning_planets"]), (1, []))

            check = {"revision": saved["revision"], "index": 0, "done": False}
            updated = (await answer(writer, "set_saved_task_done", check))["board"]
            self.assertTrue((await self.call(writer, "set_saved_task_done", check))["isError"])
            self.assertTrue((await self.call(writer, "save_task_checklist", report("Replaced")))["isError"])

            def reference(path, **params):
                if path == "/retrieve":
                    return {"status": "ok", "data": {"chunks": [{"title": "Sample choices", "text": "Sample tip.",
                                                                 "path": "/guides/things-you-cannot-undo"}]}}
                return reset_reference(path, **params)

            with patch("petit_mcp.catalogue.fetch", side_effect=reference):
                visit = await answer(reader, "what_should_i_do_next")
                self.assertIsNone(visit.get("first_days"))
                started = await answer(reader, "what_should_i_do_next", {"use_saved_checklist": False})
                self.assertEqual([row["excerpt"] for row in started["first_days"]["passages"]], ["Sample tip."])
                self.assertIsNone((await answer(reader, "what_should_i_do_next", planet)).get("first_days"))
                for skipped in (planet, {"use_saved_checklist": False}):
                    self.assertIsNone((await answer(reader, "what_should_i_do_next", skipped)).get("daily_plan"))
                self.assertEqual(visit["daily_plan"]["saved_board"]["revision"], updated["revision"])
                # A planet with its own board comes first. The personal board remains for unscoped plans without one.
                garden = (await answer(writer, "save_task_checklist", {**report("Old gift"), "planet": planet}))["board"]
                visit = await answer(reader, "what_should_i_do_next")
                self.assertEqual(visit["daily_plan"]["saved_board"]["revision"], garden["revision"])

            exported = await answer(reader, "export_workspace_data")
            self.assertEqual(exported["records"]["saved_task_boards"], [updated, garden])
            await answer(writer, "clear_workspace_data", {"expected_workspace": exported["workspace_id"],
                                                          "reviewed_revision": exported["revision"]})
            self.assertEqual((await answer(reader, "get_saved_task_checklist"))["status"], "missing")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_saved_reset_inputs_are_revisioned_and_scoped_to_the_workspace_and_planet(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        reader = self.token(player, READ)
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        planet = {"uid": "42", "server": "garden"}
        day = datetime.now(UTC).replace(microsecond=0)
        observed = (day - timedelta(minutes=3)).isoformat()
        reset = (day + timedelta(minutes=12)).isoformat()
        expires = int((day + timedelta(minutes=6)).timestamp())
        checklist = {"source": "screenshot", "observed_at": observed, "tasks": [
            {"board": "footprints", "title": "Open catch", "done": False},
            {"board": "footprints", "title": "Old gift"},
        ]}
        crops = [(8, "Potato"), (9, "Rice")]
        quote = {"label": "orchard", "source": "Starmigo", "kind": "shop", "observed_at": observed,
                 "facts": {"crop_refresh_end_unix": expires,
                 "crops": [{"id": item, "name": name, "unit_price": 5} for item, name in crops]}}
        recipe = {"status": "ok", "requirements": [{"label": "Potato", "quantity": 2,
                                                   "alternatives": [{"id": "crop.8"}]}]}

        def public_data(path, **params):
            if path == "/datasets/crop-grades":
                rows = [{"item": [{"ref": f"crop.{item}", "name": {"eng": name}}]} for item, name in crops]
                return {"status": "ok", "data": {"sections": [{"rows": rows}]}}
            return reset_reference(path, **params)

        async def answer(token, name, arguments=None):
            result = await self.call(token, name, arguments)
            self.assertFalse(result["isError"], result["content"])
            return result.get("structuredContent") or json.loads(result["content"][0]["text"])

        async with self.running():
            save = {"planet": planet, "checklist": checklist}
            self.assertTrue((await self.call(reader, "save_task_checklist", save))["isError"])
            saved = (await answer(writer, "save_task_checklist", save))["board"]
            self.assertEqual((await answer(writer, "save_task_checklist", save))["board"], saved)
            self.assertNotIn("done", saved["checklist"]["tasks"][1])
            self.assertEqual((await answer(reader, "get_saved_task_checklist", {"planet": {**planet, "uid": "43"}}))["status"], "missing")
            private_to_other = {**checklist, "tasks": [{"board": "footprints", "title": "Claimed", "done": False}]}
            other_board = (await answer(other, "save_task_checklist", {**save, "checklist": private_to_other}))["board"]
            workspace = await answer(reader, "get_workspace", {"include_data_summary": True})
            self.assertEqual(workspace["counts"]["saved_task_boards"], 1)
            self.assertEqual(workspace["planning_planets"], [{**planet, "last_seen": None}])
            check = {"planet": planet, "revision": saved["revision"], "index": 1,
                     "confirmed_at": (day - timedelta(minutes=1)).isoformat(), "done": True}
            self.assertTrue((await self.call(reader, "set_saved_task_done", check))["isError"])
            self.assertTrue((await self.call(other, "set_saved_task_done", check))["isError"])
            attempts = await asyncio.gather(*(self.call(writer, "set_saved_task_done", check) for _ in range(2)))
            self.assertEqual(sorted(result["isError"] for result in attempts), [False, True])
            updated = (await answer(reader, "get_saved_task_checklist", {"planet": planet}))["board"]
            self.assertNotEqual(updated["revision"], saved["revision"])
            self.assertEqual(updated["checklist"]["observed_at"], saved["checklist"]["observed_at"])
            self.assertEqual(updated["checklist"]["tasks"][0], saved["checklist"]["tasks"][0])
            self.assertTrue((await self.call(writer, "save_task_checklist", {**save, "expected_revision": saved["revision"]}))["isError"])
            clear = {"expected_workspace": workspace["workspace_id"], "reviewed_revision": workspace["revision"]}
            self.assertEqual((await answer(writer, "clear_workspace_data", clear))["status"], "workspace_changed")

            await answer(writer, "update_play_preferences", {"preferences": {"default_minutes": 15}})
            await answer(writer, "save_goal", {"id": "stew", "title": "Make stew", "crafts": {"stew": 1}})
            await answer(writer, "record_bag_counts", {**planet, "observed_at": observed, "counts": {"crop.8": 6, "crop.9": 5}})
            await answer(other, "record_bag_counts", {**planet, "observed_at": observed, "counts": {"crop.8": 99}})
            await answer(writer, "record_neighbor_visit", {**planet, "name": "Vale", "gift": "Rice",
                "visited_at": (day - timedelta(minutes=2)).isoformat()})
            await answer(writer, "share_home_shop", {"shop": quote, "expected_workspace": workspace["workspace_id"]})
            other_workspace = await answer(other, "get_workspace")
            other_quote = {**quote, "facts": {**quote["facts"], "crops": [{"id": 8, "name": "Potato", "unit_price": 2}]}}
            await answer(other, "share_home_shop", {"shop": other_quote, "expected_workspace": other_workspace["workspace_id"]})
            timing = {"next_reset_at": reset, "local_timezone": "America/New_York"}
            request = {"planet": planet, "clock": timing, "label": "orchard", "home_only": True}
            with patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                    patch("petit_mcp.recipes.plan", return_value=recipe):
                plan = await answer(reader, "plan_before_reset", {**request, "gift_reserves": {"crop.8": 1}})
                short = await answer(reader, "plan_before_reset", {**request, "gift_reserves": {"crop.9": 6}})
                unnamed = await answer(reader, "plan_before_reset", {"clock": timing, "label": "orchard", "home_only": True})
                without_shop = await answer(reader, "plan_before_reset", {key: value for key, value in request.items() if key != "label"})
                other_plan = await answer(other, "plan_before_reset", request)
                session = await answer(reader, "what_should_i_do_next", planet)
                manual = await answer(reader, "plan_before_reset", {
                    **request, "use_saved_plan": False, "harvest": [{"crop": "9", "quantity": 2}],
                    "checklist": {"tasks": []},
                })
                closing = datetime(2027, 2, 21, 22, tzinfo=UTC)
                now = closing - timedelta(minutes=10)
                with patch("petit_mcp.before_reset.datetime", wraps=datetime) as planner_time:
                    planner_time.now.return_value = now
                    seasonal = await answer(reader, "plan_before_reset", {
                        "use_saved_plan": False, "clock": {"game_server": "europe"}, "checklist": {"observed_at": now.isoformat(), "tasks": [
                            {"board": "footprints", "title": "Ordinary", "done": False},
                            {"board": "footprints", "title": "Open catch", "done": False},
                            {"board": "footprints", "title": "Claimed", "done": True,
                             "confirmed_at": (now - timedelta(days=1)).isoformat()},
                        ]},
                    })

            self.assertEqual(unnamed["saved_board"], plan["saved_board"])
            self.assertEqual(unnamed["recorded_harvest"]["status"], plan["recorded_harvest"]["status"])
            self.assertEqual(seasonal["actions"][0]["deadline_local"], closing.isoformat())
            self.assertIn("Catch a fish", seasonal["actions"][0]["action"])
            self.assertEqual(seasonal["snowfall_footprints"]["unresolved"][0]["status"], "needs_confirmation")
            self.assertEqual(plan["saved_board"]["revision"], updated["revision"])
            self.assertEqual(plan["minutes_available"], 15)
            self.assertEqual([action["kind"] for action in plan["actions"]], ["market", "footprints"])
            self.assertEqual(plan["actions"][0]["deadline_local"], plan["harvest_bid"]["quote_expires_local"])
            self.assertEqual(plan["actions"][1]["deadline_local"], plan["reset"]["next_local"])
            self.assertEqual(plan["harvest_bid"]["home"]["total_proceeds"], 15)
            self.assertIn("priced surplus", plan["actions"][0]["action"])
            self.assertIn("Recount Rice", plan["actions"][0]["action"])
            self.assertEqual(plan["recorded_harvest"]["keep_breakdown"]["crop.8"]["keep_quantity"], 3)
            self.assertEqual(short["recorded_harvest"]["gift_reserve_checks"]["crop.9"]["minimum_shortfall"], 1)
            self.assertIn("1 short", short["actions"][0]["action"])
            self.assertEqual(short["harvest_bid"]["home"]["total_proceeds"], 20)
            self.assertEqual({row["item_id"]: row["status"] for row in plan["recorded_harvest"]["stacks"]},
                             {"crop.8": "priced", "crop.9": "recount_needed"})
            self.assertEqual(without_shop["harvest_bid"]["status"], "choose_shop")
            self.assertEqual(other_plan["saved_board"]["revision"], other_board["revision"])
            self.assertEqual(other_plan["harvest_bid"]["home"]["total_proceeds"], 198)
            self.assertEqual(session["daily_plan"]["saved_board"]["revision"], updated["revision"])
            self.assertEqual(manual["harvest_bid"]["home"]["total_proceeds"], 10)
            self.assertNotIn("saved_bag_note", manual["harvest_bid"])
            self.assertNotIn("saved_board", manual)
            self.assertNotIn("recorded_harvest", manual)

            current = await answer(reader, "export_workspace_data")
            self.assertEqual(current["records"]["saved_task_boards"], [updated])
            await answer(writer, "clear_workspace_data", {**clear, "reviewed_revision": current["revision"]})
            self.assertEqual((await answer(reader, "get_saved_task_checklist", {"planet": planet}))["status"], "missing")
            self.assertEqual((await answer(other, "get_saved_task_checklist", {"planet": planet}))["board"], other_board)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_neighbor_report_transfer_is_role_and_workspace_bound(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer = self.token(player, "planet.read planet.write")
        reader = self.token(player, "planet.read")
        other = self.token(str(uuid4()), "planet.read planet.write")
        role = {"uid": "42", "server": "garden"}
        request = {"type": "request", "neighbor": "Rowan", "kind": "bond_memo", "status": "open",
                   "title": "Pier bell", "objective": "Bring two orchard pears", "source": "screenshot"}
        entry = {**role, "report_id": str(uuid4()), "report": request}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return json.loads(result["content"][0]["text"])

        async with self.running():
            self.assertTrue((await self.call(reader, "record_neighbor_report", entry))["isError"])
            self.assertTrue((await self.call(writer, "import_neighbor_reports", {**role, "reports": [{**entry, "uid": "43"}]}))["isError"])
            saved = await answer(writer, "import_neighbor_reports", {**role, "reports": [entry]})
            self.assertEqual(saved["reports"][0]["status"], "recorded")
            await answer(other, "record_neighbor_report", {**entry, "report": {**request, "objective": "Other player's pears"}})
            listed = await answer(reader, "list_neighbor_reports", role)
            self.assertEqual(listed["reports"], [entry])
            self.assertEqual((await answer(reader, "list_neighbor_reports", {**role, "uid": "43"}))["reports"], [])
            planned = await answer(reader, "plan_neighbor_round", {**role, "candidates": ["Rowan"]})
            self.assertEqual(planned["reported_open_requests"], [entry])
            exported = await answer(reader, "export_neighbor_reports", role)
            self.assertEqual((exported["format"], exported["neighbor_reports"]), ("petit-player-v25", [entry]))
            with TemporaryDirectory() as temp:
                path = Path(temp) / "workspace-neighbors.json"
                path.write_text(json.dumps(exported), encoding="utf-8")
                target = Path(temp) / "desktop"
                self.assertEqual(restore_player(path, target)["neighbor_reports"], 1)
                self.assertEqual(Journal(target / "companion.sqlite3").list_neighbor_reports(**role), [entry])
            workspace = await answer(reader, "get_workspace", {"include_data_summary": True})
            self.assertEqual(workspace["counts"]["neighbor_reports"], 1)
            done = {**request, "status": "completed"}
            await answer(writer, "record_neighbor_report", {**entry, "report": done, "replacing": request})
            stale = await answer(writer, "clear_workspace_data", {"expected_workspace": workspace["workspace_id"],
                                                                 "reviewed_revision": workspace["revision"]})
            self.assertEqual(stale["status"], "workspace_changed")
            reviewed = await answer(reader, "get_workspace", {"include_data_summary": True})
            await answer(writer, "clear_workspace_data", {"expected_workspace": reviewed["workspace_id"],
                                                          "reviewed_revision": reviewed["revision"]})
            self.assertEqual((await answer(reader, "list_neighbor_reports", role))["reports"], [])
            self.assertEqual((await answer(other, "list_neighbor_reports", role))["reports"][0]["report"]["objective"], "Other player's pears")
            now = datetime.now(UTC)
            chat = {"type": "chat", "name": "Rowan", "source": "screenshot",
                    "chatted_at": (now - timedelta(minutes=5)).isoformat()}
            await answer(writer, "record_neighbor_report", {**role, "report_id": str(uuid4()), "report": chat})
            chat_plan = await answer(reader, "plan_neighbor_chats", {**role, "candidates": ["Rowan"],
                "clock": {"next_reset_at": (now + timedelta(hours=2)).isoformat()}})
            self.assertEqual(chat_plan["stops"][0]["status"], "reported_since_reset")
            self.assertEqual(chat_plan["stops"][0]["last_report"]["report"], chat)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_snowfall_packet_feeds_both_planners_for_the_same_workspace(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        reader, writer = self.token(player, READ), self.token(player, f"{READ} {WRITE}")
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test"}
        entry = {**role, "report_id": str(uuid4()), "report": {"type": "snowfall", "neighbor": "Heyu",
                 "source": "screenshot", "observed_at": "2026-12-11T09:00:00+08:00", "completed_stage": 0,
                 "remaining_for_next_stage": 5, "available_archiboos": 2, "has_travel_pass": False,
                 "starsea_encounters": 2, "bond_level": 2}}
        selection = {"planet": role, "saved_report_id": entry["report_id"]}
        stage = {"neighbor": [{"name": {"eng": "Heyu"}, "ref": "neighbor.7"}],
                 "stage": 1, "cost": 6, "track": {"eng": "Travel Pass"}, "reward": [{"name": {"eng": "Snow pear"}}]}
        now = datetime(2026, 12, 12, 8, tzinfo=UTC)
        observed = "2026-12-12T06:00:00+00:00"
        checklist = {"source": "screenshot", "observed_at": observed, "tasks": [
            {"board": "footprints", "title": "Open catch", "done": False},
            {"board": "footprints", "title": "Old gift", "done": False, "confirmed_at": "2026-12-12T04:56:00+00:00"},
            {"board": "footprints", "title": "Unknown visit"},
        ]}

        def public_data(path, **params):
            if path == "/datasets/season-of-snowfall":
                return {"status": "ok", "data": {"sections": [{"id": "neighbor-keepsakes", "rows": [stage]}]}}
            return reset_reference(path, **params)

        async def answer(token, tool, args):
            result = await self.call(token, tool, args)
            self.assertFalse(result["isError"], result["content"])
            return result.get("structuredContent") or json.loads(result["content"][0]["text"])

        async with self.running():
            saved = await answer(writer, "import_neighbor_reports", {**role, "reports": [entry]})
            self.assertEqual(saved["reports"][0]["status"], "recorded")
            packet = await answer(reader, "export_neighbor_reports", role)
            self.assertEqual((packet["format"], packet["neighbor_reports"]), ("petit-player-v26", [entry]))
            self.assertTrue((await self.call(other, "plan_snowfall_invitation", selection))["isError"])
            self.assertTrue((await self.call(reader, "plan_snowfall_keepsake", {**selection, "has_travel_pass": False}))["isError"])
            stored_board = (await answer(writer, "save_task_checklist", {"planet": role, "checklist": checklist}))["board"]
            await answer(other, "save_task_checklist", {"planet": role, "checklist": {
                **checklist, "tasks": [{"board": "footprints", "title": "Claimed", "done": False}]}})
            using_saved = {**selection, "use_saved_checklist": True, "clock": {"game_server": "europe"}}
            with patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                    patch("petit_mcp.community.datetime", wraps=datetime) as clock, \
                    patch.object(snowfall, "datetime", wraps=datetime) as season_clock:
                clock.now.return_value = season_clock.now.return_value = now
                plan = await answer(reader, "plan_snowfall_keepsake", using_saved)
                explicit = await answer(reader, "plan_snowfall_keepsake", {**using_saved, "checklist": {"tasks": []}})
                manual = {"neighbor": "Heyu", "use_saved_checklist": True}
                personal = await answer(reader, "plan_snowfall_keepsake", manual)
                personal_board = (await answer(writer, "save_task_checklist", {"checklist": checklist}))["board"]
                from_personal = await answer(reader, "plan_snowfall_keepsake", manual)
                other_plan = await answer(other, "plan_snowfall_keepsake", {**manual, "planet": role})
                other_role = await answer(reader, "plan_snowfall_keepsake", {**manual, "planet": {**role, "uid": "43"}})
            self.assertEqual(plan["saved_report"], entry)
            match, = plan["matches"]
            self.assertEqual(match["budget"]["additional_archiboos_needed"], 3)
            self.assertEqual(match["budget"]["shortfall_if_listed_rewards_collected"], 2)
            self.assertEqual(match["access"], "pass_required")
            self.assertIn("Recheck", plan["report_action"])
            outlook = plan["footprints_outlook"]
            self.assertEqual(outlook["saved_board"]["revision"], stored_board["revision"])
            self.assertEqual(outlook["player_report"], stored_board["checklist"])
            self.assertEqual(outlook["game_day_start"], "2026-12-12T05:00:00+00:00")
            self.assertEqual({row["status"] for row in outlook["unresolved_tasks"]}, {"needs_confirmation", "completion_unknown"})
            self.assertEqual(explicit["footprints_outlook"]["potential_archiboos"], 0)
            self.assertNotIn("saved_board", explicit["footprints_outlook"])
            self.assertIsNone(other_role.get("footprints_outlook"))
            self.assertIsNone(personal.get("footprints_outlook"))
            self.assertEqual(from_personal["footprints_outlook"]["saved_board"]["revision"], personal_board["revision"])
            self.assertEqual(other_plan["footprints_outlook"]["open_tasks_with_listed_rewards"][0]["title"], "Claimed")
            self.assertEqual((await answer(reader, "get_saved_task_checklist", {"planet": role}))["board"], stored_board)
            with patch.object(neighbor_reports, "datetime", wraps=datetime) as clock:
                clock.now.return_value = snowfall.END
                invitation = await answer(reader, "plan_snowfall_invitation", selection)
            self.assertEqual(invitation["snowfall_invitation"]["status"], "requirements_reported_met")
            self.assertEqual(invitation["saved_report"], entry)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_crown_bed_import_and_planning_use_only_the_players_selected_planet(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        reader, writer = self.token(player, READ), self.token(player, f"{READ} {WRITE}")
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test"}
        report = {"report_id": str(uuid4()), "name": "North orchard", "crop": "Wheat", "target_grade": "dreamcrown",
                  "field": {"source": "screenshot", "observed_at": "2026-03-08T05:30:01.123456789-04:00",
                            "farming_skill": 7, "seeds_on_hand": 0, "tiles": [
                                {"row": 0, "column": 0, "state": "ripe", "crop": "Wheat", "grade": "plump"},
                                {"row": 0, "column": 1, "state": "ripe", "crop": "Wheat", "grade": "strange"},
                                {"row": 1, "column": 0, "state": "empty"},
                                {"row": 1, "column": 1, "state": "unknown"},
                            ]}}
        entry = {**role, **report}
        selection = {"planet": role, "saved_report_id": report["report_id"]}

        async def answer(token, tool, args):
            result = await self.call(token, tool, args)
            self.assertFalse(result["isError"], result["content"])
            return result.get("structuredContent") or json.loads(result["content"][0]["text"])

        async with self.running():
            self.assertTrue((await self.call(reader, "record_crop_field_report", {**role, "report": report}))["isError"])
            self.assertTrue((await self.call(writer, "import_crop_field_reports", {**role, "reports": [
                {**entry, "uid": "43"}]}))["isError"])
            saved = await answer(writer, "import_crop_field_reports", {**role, "reports": [entry]})
            self.assertEqual(saved["reports"][0]["status"], "recorded")
            packet = await answer(reader, "export_crop_field_reports", role)
            self.assertEqual((packet["format"], packet["crop_field_reports"]), ("petit-player-v27", [entry]))
            self.assertTrue((await self.call(other, "plan_crop_breeding", selection))["isError"])
            foreign = {**report, "name": "Other orchard", "field": {**report["field"],
                       "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()}}
            await answer(other, "record_crop_field_report", {**role, "report": foreign})
            with patch("petit_mcp.catalogue.fetch", side_effect=farming_reference) as lookup:
                plan = await answer(reader, "plan_crop_breeding", selection)
                self.assertEqual(plan["saved_report"], entry)
                self.assertEqual(plan["observation"]["observed_at"], report["field"]["observed_at"])
                self.assertEqual(plan["observation"]["seeds_on_hand"], 0)
                self.assertIn([1, 1], plan["check_tiles"])
                self.assertEqual(plan["candidate_tiles"], [])
                self.assertEqual([call.args[0] for call in lookup.await_args_list],
                                 ["/datasets/farming", "/datasets/crop-grades"])
                other_plan = await answer(other, "plan_crop_breeding", selection)
            self.assertEqual(other_plan["saved_report"]["name"], foreign["name"])
            self.assertEqual(other_plan["status"], "check_observation_time")
            self.assertNotIn("replanting_option", other_plan)
            original = (await answer(reader, "list_crop_field_reports", {**role, "report_id": report["report_id"]}))["reports"][0]
            reviewed = await answer(reader, "get_workspace", {"include_data_summary": True})
            self.assertEqual(reviewed["counts"]["crop_field_reports"], 1)
            changed = {**report, "name": "Lower orchard"}
            await answer(writer, "record_crop_field_report", {**role, "report": changed, "replacing": original})
            stale = await answer(writer, "clear_workspace_data", {"expected_workspace": reviewed["workspace_id"],
                                                                  "reviewed_revision": reviewed["revision"]})
            self.assertEqual(stale["status"], "workspace_changed")
            verdict = await answer(writer, "forget_crop_field_report", {**role, "report": original})
            self.assertFalse(verdict["removed"])
            exact = await answer(reader, "list_crop_field_reports", role)
            self.assertEqual(exact["reports"], [changed])
            reviewed = await answer(reader, "get_workspace", {"include_data_summary": True})
            await answer(writer, "clear_workspace_data", {"expected_workspace": reviewed["workspace_id"],
                                                           "reviewed_revision": reviewed["revision"]})
            self.assertEqual((await answer(reader, "list_crop_field_reports", role))["reports"], [])
            self.assertEqual((await answer(other, "list_crop_field_reports", role))["reports"], [foreign])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_withheld_retry_overlaps_reviewed_workspace_clear(self):
        from petit_mcp import community_pages
        from test_journal_pages import PNG

        self.enable_owner_recovery()
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        player = str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        key = {"entry_id": str(uuid4()), "planet": {"uid": "42", "server": "fixture"}}
        page = {**key, "player_text": "Private bench", "agent_note": "Footprints", "image_base64": PNG}

        async def answer(name, args=None):
            result = await self.call(writer, name, args)
            self.assertFalse(result["isError"], result)
            return json.loads(result["content"][0]["text"])

        async with self.running():
            saved = await answer("remember_journal_page", page)
            exact = {**key, "expected_saved_at": saved["recorded_at"], "expected_storage": saved["storage"]}
            stale = await answer("export_workspace_data")
            self.assertEqual((await answer("keep_journal_page_private", exact))["status"], "private")
            self.assertEqual((await answer("clear_workspace_data", {"expected_workspace": stale["workspace_id"],
                "reviewed_revision": stale["revision"]}))["status"], "workspace_changed")
            reviewed = await answer("export_workspace_data")
            clear_args = {"expected_workspace": reviewed["workspace_id"], "reviewed_revision": reviewed["revision"]}
            checked = asyncio.Event()
            proceed = asyncio.Event()
            original_check = community_pages.is_taken_back
            save_pid = None

            async def waiting_for(task, blocker_pid):
                async with journal.connect() as conn:
                    while not task.done():
                        await conn.execute("SELECT pg_stat_clear_snapshot()")
                        blocked = await (await conn.execute("""SELECT EXISTS(
                            SELECT 1 FROM pg_stat_activity WHERE %s=ANY(pg_blocking_pids(pid))) AS waiting""",
                            (blocker_pid,))).fetchone()
                        if blocked["waiting"]:
                            return True
                        await asyncio.sleep(.02)
                    return False

            async def pause_after_tombstone_read(conn, page_key):
                nonlocal save_pid
                result = await original_check(conn, page_key)
                save_pid = conn.info.backend_pid
                checked.set()
                await proceed.wait()
                return result

            # Pause the real retry just after its negative tombstone read, with its transaction open.
            # The clear must wait for that transaction, or the next retry statement could see the row disappear.
            with patch.object(community_pages, "is_taken_back", side_effect=pause_after_tombstone_read):
                retry = asyncio.create_task(answer("remember_journal_page", page))
                clear = None
                try:
                    await asyncio.wait_for(checked.wait(), 10)
                    clear = asyncio.create_task(answer("clear_workspace_data", clear_args))

                    waited = await asyncio.wait_for(waiting_for(clear, save_pid), 10)
                finally:
                    proceed.set()
                    overlap = await asyncio.wait_for(retry, 10)
                    if clear is not None:
                        cleared = await asyncio.wait_for(clear, 10)
                self.assertEqual(overlap["status"], "private", overlap)
                self.assertTrue(waited, "Reviewed clear must serialize with the open save transaction.")
                self.assertEqual(cleared["removed"]["private_journal_pages"], 1)

            self.assertEqual((await answer("remember_journal_page", page))["status"], "taken_back")
            self.assertEqual((await answer("search_journal_pages", key))["pages"], [])
            self.assertTrue((await self.call(writer, "open_journal_picture", key))["isError"])
            self.assertNotIn("Private bench", json.dumps(await answer("export_workspace_data")))
            # The same UUID in a different journal is a distinct identity.
            self.assertEqual((await answer("remember_journal_page", {**page, "planet": None}))["status"], "saved")

            # A clear that starts before a retry holds the same boundary through its commit.
            other_key = {**key, "entry_id": str(uuid4())}
            other_page = {**page, **other_key}
            saved = await answer("remember_journal_page", other_page)
            self.assertEqual((await answer("keep_journal_page_private", {**other_key,
                "expected_saved_at": saved["recorded_at"], "expected_storage": saved["storage"]}))["status"], "private")
            reviewed = await answer("export_workspace_data")
            checked.clear()
            proceed.clear()
            original_records = community_pages.records
            clear_pid = None

            async def pause_clear_after_snapshot(conn, owner, *args, **kwargs):
                nonlocal clear_pid
                result = await original_records(conn, owner, *args, **kwargs)
                clear_pid = conn.info.backend_pid
                checked.set()
                await proceed.wait()
                return result

            with patch.object(community_pages, "records", side_effect=pause_clear_after_snapshot):
                clear = asyncio.create_task(answer("clear_workspace_data", {"expected_workspace": reviewed["workspace_id"],
                    "reviewed_revision": reviewed["revision"]}))
                retry = None
                try:
                    await asyncio.wait_for(checked.wait(), 10)
                    retry = asyncio.create_task(answer("remember_journal_page", other_page))
                    # Check the retry has genuinely reached the waiting lock before allowing clear to commit.
                    waited = await asyncio.wait_for(waiting_for(retry, clear_pid), 10)
                finally:
                    proceed.set()
                    cleared = await asyncio.wait_for(clear, 10)
                    if retry is not None:
                        overlap = await asyncio.wait_for(retry, 10)
                self.assertTrue(waited)
                self.assertEqual(cleared["removed"]["private_journal_pages"], 1)
                self.assertEqual(overlap["status"], "taken_back")

            # A withdrawal that wins the lock changes the reviewed revision. Clear must take its
            # repeatable-read snapshot after waiting, so it cannot clear using a pre-withdrawal review.
            later_key = {**key, "entry_id": str(uuid4())}
            saved = await answer("remember_journal_page", {**page, **later_key})
            reviewed = await answer("export_workspace_data")
            checked.clear()
            proceed.clear()
            original_lock = community_pages.lock_journal
            withdrawal_pid = None

            async def pause_withdrawal(conn, owner, *, for_clear=False):
                nonlocal withdrawal_pid
                await original_lock(conn, owner, for_clear=for_clear)
                if not for_clear:
                    withdrawal_pid = conn.info.backend_pid
                    checked.set()
                    await proceed.wait()

            with patch.object(community_pages, "lock_journal", side_effect=pause_withdrawal):
                withdrawal = asyncio.create_task(answer("keep_journal_page_private", {**later_key,
                    "expected_saved_at": saved["recorded_at"], "expected_storage": saved["storage"]}))
                clear = None
                try:
                    await asyncio.wait_for(checked.wait(), 10)
                    clear = asyncio.create_task(answer("clear_workspace_data", {"expected_workspace": reviewed["workspace_id"],
                        "reviewed_revision": reviewed["revision"]}))
                    waited = await asyncio.wait_for(waiting_for(clear, withdrawal_pid), 10)
                finally:
                    proceed.set()
                    withdrawn = await asyncio.wait_for(withdrawal, 10)
                    if clear is not None:
                        cleared = await asyncio.wait_for(clear, 10)
                self.assertTrue(waited)
                self.assertEqual(withdrawn["status"], "private")
                self.assertEqual(cleared["status"], "workspace_changed")
            self.assertEqual((await answer("export_workspace_data"))["counts"]["private_journal_pages"], 1)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_a_named_planet_stays_in_its_own_workspace_and_selling_works_without_a_shop(self):
        await CommunityJournal(self.settings).prepare()
        alice, bob = (self.token(str(uuid4()), f"{READ} {WRITE}") for _ in range(2))
        role = {"uid": "100000042", "server": "os_euro"}
        items = {"forage.1": {"id": "forage.1", "name": "Wheat", "sellPrice": {"value": 12}},
                 "forage.2": {"id": "forage.2", "name": "Potato", "sellPrice": {"value": 24}}}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result)
            return json.loads(result["content"][0]["text"])

        def catalogue_fixture(path, **params):
            if path == "/forage":
                return {"status": "ok", "source": "fixture", "data": list(items.values())}
            return {"status": "not_found"}

        async with self.running():
            empty = await answer(alice, "list_planets")
            self.assertEqual((empty["status"], empty["roles"]), ("no_planet_yet", []))
            saved = await answer(alice, "remember_my_planet", {"planet": {"uid": role["uid"], "game_server": "europe",
                                                                          "name": "Quiet Landing"}})
            self.assertEqual(saved["status"], "remembered")
            told, = (await answer(alice, "list_planets"))["roles"]
            self.assertEqual(told, {**role, "name": "Quiet Landing", "source": "told by the player", "readings": "none yet"})
            await answer(alice, "remember_my_planet", {"planet": {"uid": role["uid"], "game_server": "europe",
                                                                  "galaxy": "Hexia"}})
            self.assertEqual((await answer(alice, "list_planets"))["roles"], [{**told, "galaxy": "Hexia"}])
            self.assertEqual((await answer(bob, "list_planets"))["roles"], [])
            self.assertFalse((await answer(bob, "forget_told_planet", role))["removed"])
            self.assertEqual(len((await answer(alice, "list_planets"))["roles"]), 1)
            await answer(alice, "record_bag_counts", {**role, "counts": {"forage.1": 3, "forage.2": 2}})
            with patch("petit_mcp.catalogue.fetch", side_effect=catalogue_fixture):
                sale = await answer(alice, "plan_recorded_harvest_sale", role)
                named = await answer(alice, "plan_harvest_sale", {"harvest": [{"crop": "forage.2", "quantity": 1}]})
            self.assertEqual(sale["status"], "needs_fresh_prices")
            self.assertEqual([row["item_id"] for row in sale["normal_prices"]["stacks"]], ["forage.2", "forage.1"])
            self.assertIn("may pay differently", sale["normal_prices"]["caveat"])
            self.assertEqual(named["normal_prices"]["stacks"][0]["normal_value_of_sell"], 24)
            crab = {"id": "critter.6", "slug": "tide-crab", "kind": "critter", "name": {"eng": "Tide Crab"}, "category": "critter",
                    "habitat": "IntertidalZone", "spawn": [{"weather": ["rain"]}], "extra": []}
            with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: (
                    {"status": "ok", "source": "fixture", "data": [dict(crab)]} if path == "/critter" else {"status": "not_found"})):
                rainy = await answer(alice, "what_should_i_do_next", {"creature_outing": {"weather": "rain"}})
            self.assertEqual(rainy["recommendations"][0]["action"], "Look for Tide Crab.")
            review = await answer(alice, "export_workspace_data")
            self.assertEqual(review["counts"]["told_planets"], 1)
            self.assertEqual(review["records"]["told_planets"][0]["galaxy"], "Hexia")
            self.assertNotIn("told_planets", (await answer(bob, "export_workspace_data"))["counts"])
            workspace = (await answer(alice, "get_workspace"))["workspace_id"]
            cleared = await answer(alice, "clear_workspace_data", {"expected_workspace": workspace,
                                                                   "reviewed_revision": review["revision"]})
            self.assertEqual(cleared["status"], "cleared_reviewed_data")
            self.assertEqual((await answer(alice, "list_planets"))["status"], "no_planet_yet")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_hosted_outings_use_only_this_players_recallable_pages_and_clues(self):
        fixtures = Path(__file__).resolve().parents[1] / "products/ios/Tests/PlanetCoreTests/Fixtures"
        self.enable_owner_recovery()
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)
        await CommunityJournal(self.settings).prepare()
        planet = {"uid": "42", "server": "fixture"}
        player, neighbor, newcomer = (self.token(str(uuid4()), f"{READ} {WRITE}") for _ in range(3))

        async def answer(access, name, args=None):
            result = await self.call(access, name, args)
            self.assertFalse(result["isError"], result)
            return json.loads(result["content"][0]["text"])

        async with self.running():
            bench = await answer(player, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "title": "First sunset", "player_text": "I moved the bench for the view.", "place": "River bench"})
            hidden = await answer(player, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "player_text": "A private landmark.", "place": "Hidden hollow"})
            self.assertEqual((await answer(player, "keep_journal_page_private", {"entry_id": hidden["entry_id"],
                "planet": planet, "expected_saved_at": hidden["recorded_at"],
                "expected_storage": "hosted_workspace"}))["status"], "private")
            await answer(neighbor, "remember_journal_page", {"entry_id": str(uuid4()), "planet": planet,
                "player_text": "Their own spot.", "place": "Neighbor's garden"})
            await answer(player, "save_goal", {"id": "blue-fin", "title": "Blue fin at the river",
                                               "bookmark": "hint river small rain 22"})
            await answer(player, "save_goal", {"id": "winter-lanterns", "title": "Try winter lanterns at Old bridge"})

            hint = await answer(player, "suggest_journal_outing", {"mood": "unwind", "minutes": 5, "planet": planet})
            self.assertNotIn("outing", hint)
            self.assertNotIn("River bench", json.dumps(hint))
            shown = await answer(player, "suggest_journal_outing",
                                 {"mood": "unwind", "minutes": 5, "planet": planet, "reveal_outing": True})
            self.assertEqual(shown["outing"]["page"]["entry_id"], bench["entry_id"])
            self.assertEqual(shown["outing"]["keep_memory"], {"place": "River bench"})
            clue = await answer(player, "suggest_journal_outing", {"mood": "discover", "reveal_outing": True})
            self.assertEqual(clue["outing"]["clue"]["goal_id"], "blue-fin")
            answers = [await answer(access, "suggest_journal_outing", {"mood": mood, "reroll": reroll,
                                                                      "reveal_outing": True, "planet": planet})
                       for access in (player, newcomer) for mood in ("unwind", "make", "wander") for reroll in range(4)]
            text = json.dumps(answers, ensure_ascii=False)
            self.assertNotIn("Hidden hollow", text)
            self.assertNotIn("Neighbor's garden", text)
            empty = await answer(newcomer, "suggest_journal_outing", {"mood": "discover", "reveal_outing": True})
            self.assertNotIn("clue", empty["outing"])
            corners = await answer(player, "revisit_journal_place", {"planet": planet})
            self.assertEqual([row["place"] for row in corners["places"]], ["River bench"])
            corner = await answer(player, "revisit_journal_place", {"place": "river bench", "planet": planet})
            self.assertEqual(corner["memories"][0]["player_words"], "I moved the bench for the view.")
            idea_only = await answer(player, "revisit_journal_place", {"place": "Old bridge", "planet": planet})
            self.assertEqual(idea_only["status"], "ideas")
            self.assertNotIn("memories", idea_only)
            self.assertEqual(idea_only["open_goals_here"], [{"goal_id": "winter-lanterns",
                                                              "title": "Try winter lanterns at Old bridge"}])
            self.assertEqual((await answer(newcomer, "revisit_journal_place", {"place": "River bench", "planet": planet}))["places"], [])
            reader = self.token(str(uuid4()), READ)
            self.assertTrue((await answer(reader, "suggest_journal_outing", {}))["hint"])

            made = await answer(reader, "make_traveling_invitation", {"kind": "outing", "title": "Lantern walk",
                                                                      "prompt": "Find the brightest lantern."})
            opened = await answer(reader, "open_traveling_invitation", {"card_file": made["file_json"]})
            self.assertEqual(opened["from_sender"]["card"]["title"], "Lantern walk")
            file = {"file_id": "file-fixture", "download_url": "https://files.oaiusercontent.com/card?test=temporary",
                    "mime_type": "application/json"}
            with patch("petit_mcp.attachments.HTTPSConnection") as https:
                response = https.return_value.getresponse.return_value.__enter__.return_value
                response.status, response.length = 200, 0
                response.read.return_value = (fixtures / "traveling-invitation-from-phone.json").read_bytes()
                attached = await answer(reader, "open_traveling_invitation_attachment",
                                        {"card": file, "reply": "Mine was a teapot."})
                response.read.return_value = (fixtures / "traveling-recipe-from-phone.json").read_bytes()
                recipe = await answer(reader, "open_traveling_recipe_attachment", {"card": file})
            self.assertEqual(attached["from_sender"]["card"]["title"], "Blue walk")
            self.assertIn("Mine was a teapot.", attached["with_reply"]["readable_card"])
            passed = await answer(reader, "pass_traveling_recipe", {"card_file": recipe["from_sender"]["file_json"],
                "ingredient_number": 1, "new_ingredient": "1 plum", "title": "Plum evening"})
            self.assertEqual(passed["this_version_only"]["recipe"]["ingredients"], ["1 plum", "1/2 melon"])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_private_page_recovery_requires_distinct_owner_grant(self):
        from test_journal_pages import PNG

        self.enable_owner_recovery()
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)
        await CommunityJournal(self.settings).prepare()
        alice, bob = str(uuid4()), str(uuid4())
        writer = self.token(alice, f"{READ} {WRITE}")
        reader = self.token(alice, READ)
        other = self.token(bob, f"{READ} {WRITE}")
        owner = self.token(alice, f"{READ} {PRIVATE_JOURNAL}", client_id="owner-client")
        other_owner = self.token(bob, f"{READ} {PRIVATE_JOURNAL}", client_id="owner-client")
        wrong_client = self.token(alice, f"{READ} {PRIVATE_JOURNAL}")
        key = {"entry_id": str(uuid4()), "planet": {"uid": "42", "server": "fixture"}}
        page = {**key, "title": "Orchard", "player_text": "First snow", "agent_note": "Footprints",
                "pictures_base64": [PNG, GREEN_PAGE_PNG]}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result)
            data = json.loads(result["content"][0]["text"])
            if "journal" in name:
                self.assertEqual(result["structuredContent"], data)
            return data

        async with self.running():
            saved = await answer(writer, "remember_journal_page", page)
            other_saved = await answer(other, "remember_journal_page", {**page, "player_text": "My orchard"})
            exact = {**key, "expected_saved_at": saved["recorded_at"], "expected_storage": saved["storage"]}
            view = {**key, "expected_saved_at": saved["recorded_at"]}
            old_page = await answer(reader, "show_journal_page", view)
            self.assertEqual(old_page["status"], "opened")
            self.assertEqual(old_page["player_text"], page["player_text"])
            self.assertEqual(old_page["pictures"], saved["pictures"])
            self.assertNotIn(PNG, json.dumps(old_page))
            # The card offers "Keep just for me" only on a connection that may do it.
            self.assertFalse(old_page["write_allowed"])
            self.assertTrue((await answer(writer, "show_journal_page", view))["write_allowed"])
            self.assertTrue((await self.call(reader, "keep_journal_page_private", exact))["isError"])
            self.assertEqual((await answer(other, "keep_journal_page_private", exact))["status"], "not_current")
            self.assertEqual((await answer(writer, "keep_journal_page_private", {**exact, "planet": None}))["status"], "not_current")
            for _ in range(2):
                self.assertEqual((await answer(writer, "keep_journal_page_private", exact))["status"], "private")
            repeated = await answer(writer, "remember_journal_page", page)
            self.assertEqual(repeated["status"], "private")
            with patch("petit_mcp.community_pages.read_attachment") as download:
                repeated = await answer(writer, "remember_journal_attachment", {**key, "picture": {
                    "file_id": "fixture", "download_url": "https://files.oaiusercontent.com/fixture"}})
                self.assertEqual(repeated["status"], "private")
                download.assert_not_called()
            self.assertEqual((await answer(reader, "search_journal_pages", key))["pages"], [])
            self.assertTrue((await self.call(reader, "show_journal_page", view))["isError"])
            # Withdrawal covers every ordered original, with or without the save time from an earlier receipt.
            for number in (1, 2):
                for stamp in ({}, {"expected_saved_at": saved["recorded_at"]}):
                    opened = await self.call(reader, "open_journal_picture", {**key, **stamp, "picture_number": number})
                    self.assertTrue(opened["isError"])
            self.assertTrue((await self.call(writer, "correct_journal_page", {**key, "player_correction": "Changed"}))["isError"])
            self.assertEqual((await answer(writer, "forget_journal_page", key))["status"], "not_found")
            self.assertEqual((await answer(writer, "undo_journal_save", {**key, "undo_id": saved["undo_id"],
                "expected_saved_at": saved["recorded_at"]}))["status"], "not_undoable")
            exported = await answer(reader, "export_workspace_data")
            for secret in ("First snow", "Footprints", PNG, GREEN_PAGE_PNG, key["entry_id"], "Orchard", saved["pictures"][1]["sha256"]):
                self.assertNotIn(secret, json.dumps(exported))
            self.assertEqual(exported["counts"]["private_journal_pages"], 1)
            route = "/mcp/v1/private-journal-pages"
            query = {**key["planet"], "entry_id": key["entry_id"]}
            for access in (reader, writer, wrong_client):
                response = await self.http.get(route, params=query, headers={"Authorization": "Bearer " + access})
                self.assertEqual(response.status_code, 403)
            response = await self.http.get(route, params=query, headers={"Authorization": "Bearer " + other_owner})
            self.assertEqual(response.status_code, 404)
            # Recover from the owner grant alone, with no remembered planet or entry ID.
            response = await self.http.get(route, headers={"Authorization": "Bearer " + owner})
            self.assertEqual(response.status_code, 200)
            discovered, = response.json()["pages"]
            self.assertEqual(discovered["scope"], "fixture/42")
            self.assertNotIn("image_base64", discovered)
            self.assertEqual(discovered["pictures"], saved["pictures"])
            self.assertIsNone(response.json()["next_offset"])
            response = await self.http.get(route, params={"scope": discovered["scope"], "entry_id": discovered["entry_id"]},
                headers={"Authorization": "Bearer " + owner})
            self.assertEqual(response.status_code, 200)
            recovered, = response.json()["pages"]
            self.assertEqual((recovered["player_text"], recovered["agent_note"], recovered["image_base64"]),
                             ("First snow", "Footprints", PNG))
            self.assertEqual(recovered["pictures"], [saved["pictures"][0],
                                                     {**saved["pictures"][1], "image_base64": GREEN_PAGE_PNG}])
            # An explicitly selected earlier bearer client can still retrieve the same previously withheld original.
            legacy = application(replace(self.settings, owner_oauth=None, legacy_owner_recovery=True), keys)
            async with legacy.router.lifespan_context(legacy), httpx.AsyncClient(transport=httpx.ASGITransport(app=legacy),
                    base_url="https://community.example.test") as old_client:
                legacy_response = await old_client.get(route, params=query, headers={"Authorization": "Bearer " + owner})
                self.assertEqual(legacy_response.status_code, 200)
                self.assertEqual(legacy_response.json()["pages"], [recovered])
                self.assertEqual((await old_client.get(route, params=query, headers={"Authorization": "Bearer " + other_owner})).status_code, 404)
                self.assertEqual((await old_client.get(route, params=query, headers={"Authorization": "Bearer " + wrong_client})).status_code, 403)
                # Recovery-only mode must not create another withheld page.
                receipt = await old_client.post("/mcp", headers={"Authorization": "Bearer " + other,
                    "Accept": "application/json, text/event-stream"}, json={"jsonrpc": "2.0", "id": 1,
                    "method": "tools/call", "params": {"name": "keep_journal_page_private", "arguments": {
                        **key, "expected_saved_at": other_saved["recorded_at"], "expected_storage": "hosted_workspace"}}})
                self.assertEqual(receipt.json()["result"]["structuredContent"]["status"], "owner_recovery_unavailable")
                denied_key = {**key, "entry_id": str(uuid4())}
                receipt = await old_client.post("/mcp", headers={"Authorization": "Bearer " + other,
                    "Accept": "application/json, text/event-stream"}, json={"jsonrpc": "2.0", "id": 2,
                    "method": "tools/call", "params": {"name": "remember_journal_page", "arguments": {
                        **page, **denied_key, "keep_private": True}}})
                self.assertEqual(receipt.json()["result"]["structuredContent"]["status"], "owner_recovery_unavailable")
                self.assertEqual((await answer(other, "search_journal_pages", denied_key))["pages"], [])
            self.assertEqual((await answer(other, "search_journal_pages", key))["pages"][0]["player_text"], "My orchard")
            cleared = await answer(writer, "clear_workspace_data", {"expected_workspace": exported["workspace_id"],
                "reviewed_revision": exported["revision"]})
            self.assertEqual(cleared["removed"]["private_journal_pages"], 1)
            self.assertEqual((await answer(writer, "remember_journal_page", page))["status"], "taken_back")

            private_key = {**key, "entry_id": str(uuid4())}
            new_page = {**page, **private_key, "player_text": "Private from the start"}
            for private in (True, True, False):
                result = await answer(writer, "remember_journal_page", {**new_page, "keep_private": private})
                self.assertEqual(result["status"], "private")
                self.assertNotIn(new_page["player_text"], json.dumps(result))
                self.assertNotIn(PNG, json.dumps(result))
            self.assertEqual((await answer(reader, "search_journal_pages", private_key))["pages"], [])
            self.assertTrue((await self.call(reader, "show_journal_page", private_key))["isError"])
            recovery = await self.http.get(route, params={**private_key["planet"], "entry_id": private_key["entry_id"]},
                                           headers={"Authorization": "Bearer " + owner})
            self.assertEqual(recovery.status_code, 200)
            self.assertEqual(recovery.json()["pages"][0]["player_text"], new_page["player_text"])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_owner_discovery_pages_across_scopes_without_exposing_other_players(self):
        from test_journal_pages import PNG

        self.enable_owner_recovery()
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        alice, bob = str(uuid4()), str(uuid4())
        writer = self.token(alice, f"{READ} {WRITE}")
        other = self.token(bob, f"{READ} {WRITE}")
        owner = self.token(alice, f"{READ} {PRIVATE_JOURNAL}", client_id="owner-client")
        entry = str(uuid4())

        async def withhold(token, planet, words):
            key = {"entry_id": entry, "planet": planet}
            result = await self.call(token, "remember_journal_page", {**key, "player_text": words, "image_base64": PNG})
            self.assertFalse(result["isError"], result)
            saved = result["structuredContent"]
            result = await self.call(token, "keep_journal_page_private", {**key, "expected_saved_at": saved["recorded_at"],
                "expected_storage": saved["storage"]})
            self.assertEqual(result["structuredContent"]["status"], "private")

        route = "/mcp/v1/private-journal-pages"
        async with self.running():
            await withhold(writer, None, "Personal page")
            await withhold(writer, {"uid": "42", "server": "forgotten"}, "Forgotten planet")
            await withhold(other, {"uid": "42", "server": "forgotten"}, "Other owner's original")
            # Bulk fixture rows share the actual withheld page's timestamp to exercise the stable tie-break.
            async with journal.connect() as conn:
                await conn.execute("""INSERT INTO petit_journal_pages(issuer,player,scope,entry_id,request_hash,
                    recorded_at,happened_at,title,player_text,agent_note,image,image_format,image_sha256,recall)
                    SELECT issuer,player,'additional/' || n::text,gen_random_uuid()::text,request_hash,
                    recorded_at,happened_at,title,player_text,agent_note,image,image_format,image_sha256,false
                    FROM petit_journal_pages CROSS JOIN generate_series(1,19) AS n
                    WHERE issuer=%s AND player=%s AND scope='personal' AND entry_id=%s""",
                    (self.settings.issuer, alice, entry))

            async def discover(params=None):
                response = await self.http.get(route, params=params, headers={"Authorization": "Bearer " + owner})
                self.assertEqual(response.status_code, 200, response.text)
                self.assertEqual(response.headers["Cache-Control"], "private, no-store")
                return response.json()

            first = await discover()
            self.assertEqual(len(first["pages"]), 20)
            self.assertEqual(first["next_offset"], 20)
            second = await discover({"offset": first["next_offset"]})
            self.assertEqual(len(second["pages"]), 1)
            self.assertIsNone(second["next_offset"])
            all_pages = first["pages"] + second["pages"]
            self.assertEqual(len({(row["scope"], row["entry_id"]) for row in all_pages}), 21)
            self.assertNotIn("Other owner's original", json.dumps(all_pages))
            self.assertTrue(all("image_base64" not in row for row in all_pages))
            for scope, words in (("personal", "Personal page"), ("forgotten/42", "Forgotten planet")):
                match, = [row for row in all_pages if row["scope"] == scope]
                self.assertEqual(match["entry_id"], entry)
                result = await discover({"scope": match["scope"], "entry_id": match["entry_id"]})
                recovered, = result["pages"]
                self.assertEqual((recovered["player_text"], recovered["image_base64"]), (words, PNG))
            filtered = await discover({"scope": "personal"})
            self.assertEqual(len(filtered["pages"]), 1)
            self.assertIsNone(filtered["next_offset"])
            exported = await self.call(writer, "export_workspace_data")
            review = json.loads(exported["content"][0]["text"])
            self.assertEqual(review["counts"]["private_journal_pages"], 21)
            self.assertNotIn(entry, json.dumps(review))
            cleared = await self.call(writer, "clear_workspace_data", {"expected_workspace": review["workspace_id"],
                "reviewed_revision": review["revision"]})
            self.assertEqual(json.loads(cleared["content"][0]["text"])["removed"]["private_journal_pages"], 21)
            for planet in (None, {"uid": "42", "server": "forgotten"}):
                replay = await self.call(writer, "remember_journal_page", {"entry_id": entry, "planet": planet,
                    "player_text": "Delayed save", "image_base64": PNG})
                self.assertEqual(replay["structuredContent"]["status"], "taken_back")
            other_owner = self.token(bob, f"{READ} {PRIVATE_JOURNAL}", client_id="owner-client")
            response = await self.http.get(route, params={"scope": "forgotten/42", "entry_id": entry},
                headers={"Authorization": "Bearer " + other_owner})
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.json()["pages"][0]["player_text"], "Other owner's original")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_neighbor_cooking_pages_follow_the_authenticated_workspace(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer = self.token(player, f"{READ} {WRITE}")
        reader = self.token(player, READ)
        other = self.token(str(uuid4()), READ)
        fixture = CookingCatalogue()
        async def answer(token, name, args):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return result["structuredContent"]
        async with self.running():
            with patch("petit_mcp.catalogue.fetch", side_effect=fixture.fetch), \
                    patch("petit_mcp.neighbors.category_hints", return_value=fixture.guide):
                await fixture.seed(lambda name, args: answer(writer, name, args))
                first, second = await fixture.pages(lambda name, args: answer(reader, name, args))
                named = first["cooking"]
                self.assertEqual(named["matching_or_unconfirmed"], 3)
                self.assertEqual({dish["recipe_id"] for dish in named["dishes"]}, {"recipe.10", "recipe.11", "recipe.12"})
                a, b = [result["cooking"]["category_cooking"] for result in (first, second)]
                self.assertEqual((a["matching_or_unconfirmed"], a["next_offset"], b["matching_or_unconfirmed"], b["next_offset"]), (11, 8, 11, None))
                self.assertTrue(all(dish["reaction"] == "unknown" and dish["plausible"] for dish in a["dishes"]))
                self.assertEqual((b["dishes"][-1]["recipe_id"], b["dishes"][-1]["plausible"]), ("recipe.22", False))
                self.assertEqual(a["dishes"][0]["stock_status"], "covered_by_recorded_counts")
                await answer(writer, "record_bag_counts", {**fixture.role, "counts": {"forage.11": 2},
                                                            "observed_at": "2026-03-02T10:00:00Z"})
                await answer(writer, "record_cooking_report", {"report": {**fixture.role, "report_id": "oven",
                    "observed_at": "2026-03-03T10:00:00Z", "locked_cookware": ["Oven"]}})
                locked = (await answer(reader, "plan_neighbor_gift_from_journal", fixture.request))["cooking"]
                self.assertIsNone(locked["suggested_recipe_id"])
                self.assertEqual(locked["dishes"][0]["cookware_evidence"]["report_id"], "oven")
                self.assertEqual(locked["category_cooking"]["dishes"][0]["stock_status"], "check_cookware")
                empty = await answer(other, "plan_neighbor_gift_from_journal", fixture.request)
                self.assertEqual(empty["cooking"]["matching_or_unconfirmed"], 0)
                self.assertEqual(empty["cooking"]["category_cooking"]["matching_or_unconfirmed"], 0)

    async def test_authenticated_museum_reports_keep_recalled_selection_local(self):
        reader = self.token(str(uuid4()), READ)
        stamp = "2026-03-01T10:00:00Z"
        report = {"reports": {"critter.1": "not_donated", "critter.2": "donated"},
                  "observed_at": stamp, "source": "screenshot"}
        mixed = {"reports": {"Fixture fin": "not_donated", "critter.2": "donated", "Private label": "donated"},
                 "observed_at": stamp, "source": "screenshot"}
        refs = [{"id": "critter.1", "kind": "critter", "name": "Fixture fin"}]

        async def answer(tool, arguments):
            result = await self.call(reader, tool, arguments)
            self.assertFalse(result["isError"], result["content"])
            return result["structuredContent"]

        async with self.running():
            for reports in ([report], [report, mixed]):
                with self.subTest(reports=reports), patch("petit_mcp.catalogue.fetch",
                        return_value={"status": "ok", "data": refs}) as fetch:
                    result = await answer("compare_museum_reports", {"reports": reports})
                    fetch.assert_awaited_once_with("/critter", langs="eng")
                    creature, = result["exhibits"][0]["creatures"]
                    self.assertEqual(creature["catalogue_id"], "critter.1")
                    missing = next(row for row in result["unresolved"] if row["label"] == "critter.2")
                    self.assertEqual((missing["reported_id"], missing["reason"], missing["donation_status"]),
                                     ("critter.2", "unmatched", "donated"))
                    self.assertEqual(datetime.fromisoformat(missing["observed_at"]), datetime.fromisoformat(stamp))
                with self.subTest(outage=reports), patch("petit_mcp.catalogue.fetch",
                        return_value={"status": "rate_limited"}) as fetch:
                    result = await answer("compare_museum_reports", {"reports": reports})
                    fetch.assert_awaited_once_with("/critter", langs="eng")
                    self.assertEqual(result["exhibits"], [])
                    self.assertEqual(len(result["unresolved"]), sum(len(row["reports"]) for row in reports))
                    for row in result["unresolved"]:
                        self.assertEqual(row["reason"], "catalogue_unavailable")
                        self.assertEqual(row["source"], "screenshot")
                        self.assertEqual(datetime.fromisoformat(row["observed_at"]), datetime.fromisoformat(stamp))
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}) as fetch:
                draft = await answer("plan_museum_donations", report)
                fetch.assert_awaited_once_with("/critter", langs="eng")
                self.assertIn("critter.1", draft["journal_draft"]["agent_note"])

    async def test_vignette_discovery_uses_authenticated_workspace_and_public_directory_only(self):
        role = {"uid": "42", "server": "test"}
        stamp = "2026-12-17T09:00:00+00:00"
        table = {"sections": [{"id": "story", "rows": [{"name": "Sample Park", "stars": 2,
            "items": [{"ref": "furniture.1", "name": "Sample Bench", "qty": 2}],
            "attracts": [{"ref": "critter.1", "name": "Sample Beetle"}]}]}]}

        def counts(player, uid, server):
            self.assertEqual((uid, server), (role["uid"], role["server"]))
            if player == "alice":
                return [{"item_id": "furniture.1", "quantity": 0, "observed_at": stamp}]
            self.assertEqual(player, "bob")
            return []

        async with self.running():
            with patch.object(CommunityJournal, "ingredient_counts", side_effect=counts) as bag, \
                    patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({})) as gifts, \
                    patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {
                        "status": "ok", "data": table, "observed_at": stamp}) as source:
                args = {**role, "creature": "Sample Beetle"}
                unauthenticated = await self.http.post("/mcp", json={"jsonrpc": "2.0", "id": 1,
                    "method": "tools/call", "params": {"name": "discover_vignettes", "arguments": args}})
                self.assertEqual(unauthenticated.status_code, 401)
                bag.assert_not_awaited()
                source.assert_not_awaited()

                for player, needed in (("alice", 2), ("bob", None)):
                    result = await self.call(self.token(player, READ), "discover_vignettes", args)
                    self.assertFalse(result["isError"], result["content"])
                    row, = result["structuredContent"]["candidates"]
                    self.assertEqual(row["specific_items"][0]["needed"], needed)
                    self.assertEqual(row["plan_arguments"]["section"], "story")
                    bag.assert_awaited_with(player, role["uid"], role["server"])
                    gifts.assert_awaited_with(player, role["uid"], role["server"])
                self.assertEqual(source.await_count, 2)
                for call in source.await_args_list:
                    self.assertEqual(call.args, ("/datasets/vignettes",))
                    self.assertEqual(call.kwargs, {"langs": "eng"})

    async def test_vignette_gift_aliases_and_partial_named_plan_in_authenticated_workspace(self):
        role = {"uid": "42", "server": "test"}
        stamp = "2026-12-17T09:00:00+00:00"
        gift_time = datetime.fromisoformat("2026-12-17T10:00:00+00:00")
        table = {"sections": [{"id": "story", "rows": [
            {"name": {"eng": "Gift Park", "deu": "Geschenkpark"}, "items": [
                {"ref": "furniture.1", "name": {"eng": "Sample Bench", "deu": "Beispielbank"}, "qty": 2}]},
            {"name": "Incomplete Park", "items": [{"ref": "furniture.2", "name": "Sample Chair", "qty": 1}, None]},
        ]}]}
        records = [{"item_id": "furniture.1", "quantity": 2, "observed_at": stamp},
                   {"item_id": "furniture.2", "quantity": 1, "observed_at": stamp}]
        async with self.running():
            reader = self.token("alice", READ)
            async def answer(tool, arguments):
                result = await self.call(reader, tool, arguments)
                self.assertFalse(result["isError"], result["content"])
                return result["structuredContent"]

            with patch.object(CommunityJournal, "ingredient_counts", return_value=records) as bag, \
                    patch.object(CommunityJournal, "gift_reports", return_value=GiftReports({"Sample Bench": gift_time})) as gifts, \
                    patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **params: {
                        "status": "ok", "data": table if path == "/datasets/vignettes" else [], "observed_at": stamp}) as source:
                for language, name in (("eng", "Gift Park"), ("deu", "Geschenkpark")):
                    with self.subTest(language=language):
                        source.reset_mock()
                        report = await answer("discover_vignettes", {**role, "language": language})
                        source.assert_awaited_once_with("/datasets/vignettes", langs="eng" if language == "eng" else "deu,eng")
                        candidate = next(row for row in report["candidates"] if row["name"] == name)
                        item, = candidate["specific_items"]
                        self.assertIsNone(item["needed"])
                        self.assertEqual((candidate["recorded_available_quantity"], candidate["unknown_count_quantity"]), (0, 2))
                        plan = await answer("plan_vignette", candidate["plan_arguments"])
                        compared, = plan["gathering"]["items"]
                        self.assertIsNone(compared["needed"])
                        self.assertEqual(compared["recount"], item["recount"])
                        self.assertEqual(datetime.fromisoformat(compared["recount"]["gifted_at"]), gift_time)
                        self.assertEqual([call.args for call in source.await_args_list], [
                            ("/datasets/vignettes",), ("/datasets/vignettes",), ("/entities",)])
                        bag.assert_awaited_with("alice", role["uid"], role["server"])
                        gifts.assert_awaited_with("alice", role["uid"], role["server"])

                candidate = next(row for row in report["candidates"] if row["name"] == "Incomplete Park")
                plan = await answer("plan_vignette", candidate["plan_arguments"])
                self.assertEqual(plan["status"], "partial")
                self.assertEqual(plan["unresolved_specific_items"], candidate["unresolved_specific_items"])
                self.assertEqual(plan["gathering"]["items"][0]["needed"], 0)
                self.assertEqual(plan["gathering"]["status"], "partial")
                self.assertNotIn("setup_draft", plan)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_recipe_book_write_consent_isolation_and_reviewed_erase(self):
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        subject, other = str(uuid4()), str(uuid4())
        player = self.token(subject, f"{READ} {WRITE}")
        reader = self.token(subject, READ)
        bob = self.token(other, f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test"}
        observed = {**role, "recipe_id": "recipe.1", "name": "Sample Pie", "mark": "learned",
                    "observed_at": "2026-03-02T10:00:00+02:00"}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            data = json.loads(result["content"][0]["text"])
            if name in {"record_recipe_book", "list_recipe_book", "forget_recipe_book_entry"}:
                self.assertEqual(result["structuredContent"], data)
            return data

        async with self.running():
            try:
                before = await answer(reader, "export_workspace_data")
                self.assertTrue((await self.call(reader, "record_recipe_book", {"entries": [observed]}))["isError"])
                self.assertEqual((await answer(player, "record_recipe_book", {"entries": [observed]}))["entries"][0]["status"], "recorded")
                conflict = {**observed, "mark": "locked", "observed_at": "2026-03-02T08:00:00Z"}
                self.assertEqual((await answer(player, "record_recipe_book", {"entries": [conflict]}))["entries"][0]["status"],
                                 "confirmation_required")
                await answer(player, "record_recipe_book", {"entries": [conflict], "confirm_conflicts": True})
                await answer(bob, "record_recipe_book", {"entries": [observed]})
                self.assertEqual((await answer(reader, "list_recipe_book", {**role, "mark": "learned"}))["entries"], [])
                self.assertEqual((await answer(bob, "list_recipe_book", role))["entries"][0]["mark"], "learned")
                self.assertEqual((await answer(player, "list_recipe_book", {**role, "server": "other"}))["entries"], [])
                known = {**role, "last_seen": None, "source": "player_records"}
                self.assertEqual((await answer(reader, "list_planets"))["roles"], [known])
                self.assertTrue((await self.call(reader, "forget_recipe_book_entry", {**role, "recipe_id": "recipe.1"}))["isError"])
                self.assertEqual((await answer(player, "clear_workspace_data", {"expected_workspace": before["workspace_id"],
                    "reviewed_revision": before["revision"]}))["status"], "workspace_changed")
                export = await answer(reader, "export_workspace_data")
                self.assertEqual(export["counts"]["recipe_book_entries"], 1)
                self.assertEqual(export["records"]["recipe_book_entries"], (await answer(reader, "list_recipe_book", role))["entries"])
                self.assertEqual((await journal.recipe_planning_evidence(subject, **role))["recipe.1"]["state"], "locked")
                self.assertEqual(await journal.planning_roles(subject), [{**role, "last_seen": None}])
                cleared = await answer(player, "clear_workspace_data", {"expected_workspace": export["workspace_id"],
                    "reviewed_revision": export["revision"]})
                self.assertEqual(cleared["removed"]["recipe_book_entries"], 1)
                self.assertEqual((await answer(reader, "list_recipe_book", role))["entries"], [])
                self.assertEqual(len((await answer(bob, "list_recipe_book", role))["entries"]), 1)
            finally:
                for token in (player, bob):
                    await answer(token, "forget_recipe_book_entry", {**role, "recipe_id": "recipe.1"})

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_cooking_report_player_scope_and_reviewed_clear(self):
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        subject, other = str(uuid4()), str(uuid4())
        writer = self.token(subject, f"{READ} {WRITE}")
        reader = self.token(subject, READ)
        bob = self.token(other, f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test"}
        report = {**role, "report_id": "first", "chef_level": 6, "observed_at": "2026-03-02T10:00:00Z"}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return result["structuredContent"]

        async with self.running():
            try:
                self.assertTrue((await self.call(reader, "record_cooking_report", {"report": report}))["isError"])
                await answer(writer, "record_cooking_report", {"report": report})
                await answer(bob, "record_cooking_report", {"report": {**report, "chef_level": 5}})
                self.assertEqual((await answer(reader, "list_cooking_reports", role))["reports"][0]["chef_level"], 6)
                self.assertEqual((await answer(bob, "list_cooking_reports", role))["reports"][0]["chef_level"], 5)
                self.assertEqual((await answer(reader, "list_cooking_reports", {**role, "server": "other"}))["reports"], [])
                self.assertTrue((await self.call(reader, "forget_cooking_report", {**role, "report_id": "first"}))["isError"])
                export = json.loads((await self.call(reader, "export_workspace_data"))["content"][0]["text"])
                self.assertEqual(export["counts"]["cooking_reports"], 1)
                cleared = json.loads((await self.call(writer, "clear_workspace_data", {"expected_workspace": export["workspace_id"],
                    "reviewed_revision": export["revision"]}))["content"][0]["text"])
                self.assertEqual(cleared["removed"]["cooking_reports"], 1)
                self.assertEqual((await answer(reader, "list_cooking_reports", role))["reports"], [])
                self.assertEqual(len((await answer(bob, "list_cooking_reports", role))["reports"]), 1)
            finally:
                for token in (writer, bob):
                    await answer(token, "forget_cooking_report", {**role, "report_id": "first"})

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_museum_donation_write_consent_isolation_and_reviewed_erase(self):
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        subject, other = str(uuid4()), str(uuid4())
        player = self.token(subject, f"{READ} {WRITE}")
        reader = self.token(subject, READ)
        bob = self.token(other, f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test"}
        observed = {**role, "creature_id": "critter.1", "name": "Sample Fin", "mark": "donated", "source": "screenshot",
                    "observed_at": "2026-03-02T10:00:00+02:00"}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            data = json.loads(result["content"][0]["text"])
            if name in {"record_museum_donations", "list_museum_donations", "forget_museum_donation"}:
                self.assertEqual(result["structuredContent"], data)
            return data

        async with self.running():
            try:
                before = await answer(reader, "export_workspace_data")
                self.assertTrue((await self.call(reader, "record_museum_donations", {"entries": [observed]}))["isError"])
                future = {**observed, "observed_at": (datetime.now(UTC) + timedelta(days=1)).isoformat()}
                self.assertTrue((await self.call(player, "record_museum_donations", {"entries": [future]}))["isError"])
                self.assertEqual((await answer(reader, "list_museum_donations", role))["entries"], [])
                self.assertEqual((await answer(player, "record_museum_donations", {"entries": [observed]}))["entries"][0]["status"], "recorded")
                conflict = {**observed, "mark": "not_donated", "observed_at": "2026-03-02T08:00:00Z"}
                self.assertEqual((await answer(player, "record_museum_donations", {"entries": [conflict]}))["entries"][0]["status"],
                                 "confirmation_required")
                await answer(player, "record_museum_donations", {"entries": [conflict], "confirm_conflicts": True})
                await answer(bob, "record_museum_donations", {"entries": [observed]})
                refs = [{"id": "critter.1", "kind": "critter", "name": "Sample Fin"}]
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **kw: {"status": "ok", "data": refs}) as fetch:
                    mine = await answer(reader, "plan_saved_museum_donations", {"planet": role})
                    theirs = await answer(bob, "plan_saved_museum_donations", {"planet": role})
                self.assertEqual(mine["exhibits"][0]["creatures"][0]["donation_status"], "not_donated")
                self.assertEqual(theirs["exhibits"][0]["creatures"][0]["donation_status"], "donated")
                self.assertEqual([call.args for call in fetch.await_args_list], [("/critter",), ("/critter",)])
                self.assertTrue(all("ids" not in call.kwargs for call in fetch.await_args_list))
                # The same report path is private even when the authenticated caller selects a planet.
                report = {"reports": {"critter.1": "not_donated", "Sample Fin": "not_donated", "critter.2": "donated"},
                          "observed_at": observed["observed_at"], "source": "screenshot"}
                with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": refs}) as fetch:
                    comparison = await answer(reader, "compare_museum_reports", {"planet": role, "reports": [report]})
                fetch.assert_awaited_once_with("/critter", langs="eng")
                self.assertEqual(comparison["museum_donations"][0]["creature_id"], "critter.1")
                self.assertEqual(comparison["unresolved"][0]["reported_id"], "critter.2")
                with patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}) as fetch:
                    comparison = await answer(reader, "compare_museum_reports", {"planet": role, "reports": [report]})
                fetch.assert_awaited_once_with("/critter", langs="eng")
                self.assertEqual(comparison["museum_donations"], [])
                self.assertEqual(len(comparison["unresolved"]), 3)
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **kw: {"status": "source_unavailable"}) as fetch:
                    mine = await answer(reader, "plan_saved_museum_donations", {"planet": role})
                    theirs = await answer(bob, "plan_saved_museum_donations", {"planet": role})
                self.assertEqual([call.args for call in fetch.await_args_list], [("/critter",), ("/critter",)])
                for plan, mark in ((mine, "not_donated"), (theirs, "donated")):
                    creature, = plan["exhibits"][0]["creatures"]
                    self.assertEqual((creature["donation_status"], creature["reference_status"]), (mark, "catalogue_unavailable"))
                self.assertEqual((await answer(reader, "list_museum_donations", {**role, "mark": "donated"}))["entries"], [])
                self.assertEqual((await answer(bob, "list_museum_donations", role))["entries"][0]["mark"], "donated")
                self.assertEqual((await answer(player, "list_museum_donations", {**role, "server": "other"}))["entries"], [])
                self.assertTrue((await self.call(reader, "forget_museum_donation", {**role, "creature_id": "critter.1"}))["isError"])
                self.assertEqual((await answer(player, "clear_workspace_data", {"expected_workspace": before["workspace_id"],
                    "reviewed_revision": before["revision"]}))["status"], "workspace_changed")
                export = await answer(reader, "export_workspace_data")
                self.assertEqual(export["counts"]["museum_donations"], 1)
                self.assertEqual(export["records"]["museum_donations"], (await answer(reader, "list_museum_donations", role))["entries"])
                self.assertEqual(await journal.planning_roles(subject), [{**role, "last_seen": None}])
                cleared = await answer(player, "clear_workspace_data", {"expected_workspace": export["workspace_id"],
                    "reviewed_revision": export["revision"]})
                self.assertEqual(cleared["removed"]["museum_donations"], 1)
                self.assertEqual((await answer(reader, "list_museum_donations", role))["entries"], [])
                self.assertEqual(len((await answer(bob, "list_museum_donations", role))["entries"]), 1)
            finally:
                for token in (player, bob):
                    await answer(token, "forget_museum_donation", {**role, "creature_id": "critter.1"})

    async def test_discovery_and_optional_write_consent(self):
        async with self.running():
            page = await self.http.get("/", headers={"Host": "localhost:8187"})
            self.assertEqual(page.status_code, 200)
            self.assertTrue(page.headers["content-type"].startswith("text/html"))
            self.assertIn(f'value="{self.settings.resource}"', page.text)
            self.assertNotIn("localhost:8187", page.text)
            response = await self.http.post("/mcp", json={})
            self.assertEqual(response.status_code, 401)
            discovery = await self.http.get("/.well-known/oauth-protected-resource/mcp")
            self.assertEqual(discovery.json()["scopes_supported"], [READ, WRITE])
            desktop = await self.http.get("/oauth/desktop-collector.json")
            self.assertEqual(desktop.status_code, 200)
            self.assertEqual(desktop.json()["client_id"], str(desktop.url))
            self.assertEqual(desktop.json()["application_type"], "native")
            self.assertEqual(desktop.json()["token_endpoint_auth_method"], "none")
            for scope, writable in ((READ, False), (f"{READ} {WRITE}", True), (READ, False)):
                response = await self.http.post("/mcp", headers={"Authorization": "Bearer " + self.token("reader", scope)},
                    json={"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}})
                response.raise_for_status()
                tools = {t["name"]: t for t in response.json()["result"]["tools"]}
                self.assertIn("what_should_i_do_next", tools)
                self.assertTrue(tools["plan_resident_birthdays"]["annotations"]["readOnlyHint"])
                self.assertIn("plan_memo", tools)
                self.assertTrue(tools["plan_achievements"]["annotations"]["readOnlyHint"])
                self.assertTrue(tools["plan_neighbor_bonds"]["annotations"]["readOnlyHint"])
                self.assertIn("search_game_guides", tools)
                self.assertIn("get_game_calendar", tools)
                self.assertIn("get_game_news", tools)
                self.assertIn("lookup_game_reference", tools)
                self.assertIn("plan_vignette", tools)
                self.assertTrue(tools["discover_vignettes"]["annotations"]["readOnlyHint"])
                self.assertTrue(tools["match_catalogue_names"]["annotations"]["readOnlyHint"])
                self.assertIn("plan_snowfall_keepsake", tools)
                self.assertIn("use_saved_checklist", tools["plan_snowfall_keepsake"]["inputSchema"]["properties"])
                self.assertIn("search_daily_tasks", tools)
                self.assertEqual("save_goal" in tools, writable)
                self.assertEqual("edit_goal" in tools, writable)
                self.assertEqual("finish_goal" in tools, writable)
                self.assertEqual("undo_goal_deletion" in tools, writable)
                self.assertEqual("undo_collection_forget" in tools, writable)
                self.assertEqual("clear_workspace_data" in tools, writable)
                self.assertEqual("remember_journal_page" in tools, writable)
                self.assertEqual("remember_journal_attachment" in tools, writable)
                self.assertEqual("forget_journal_page" in tools, writable)
                self.assertEqual("undo_journal_save" in tools, writable)
                if writable:
                    for name in ("remember_journal_page", "remember_journal_attachment"):
                        self.assertEqual(tools[name]["_meta"]["ui"]["resourceUri"], "ui://petit-planet/kept-page-v1.html")
                    self.assertEqual(tools["remember_journal_attachment"]["_meta"]["openai/fileParams"], ["picture"])
                self.assertEqual("record_recipe_book" in tools, writable)
                self.assertEqual("record_cooking_report" in tools, writable)
                self.assertEqual("forget_cooking_report" in tools, writable)
                self.assertIn("list_cooking_reports", tools)
                self.assertIn("plan_cooking_progress", tools)
                self.assertEqual("record_museum_donations" in tools, writable)
                self.assertEqual("forget_museum_donation" in tools, writable)
                self.assertIn("list_museum_donations", tools)
                self.assertIn("plan_saved_museum_donations", tools)
                self.assertEqual("forget_recipe_book_entry" in tools, writable)
                self.assertIn("list_recipe_book", tools)
                self.assertIn("open_journal_picture", tools)
                self.assertEqual(tools["what_should_i_do_next"]["title"], "Plan my next play session")
                self.assertIn("action", tools["what_should_i_do_next"]["outputSchema"]["required"])
                designated = [tool for tool in tools.values() if tool.get("_meta", {}).get("openai/profile")]
                self.assertEqual([tool["name"] for tool in designated], ["get_connected_profile"])
                self.assertFalse(designated[0]["inputSchema"]["properties"])
                self.assertFalse(designated[0]["outputSchema"]["additionalProperties"])
                for tool in tools.values():
                    hints = tool["annotations"]
                    self.assertTrue(all(isinstance(hints.get(k), bool) for k in ("readOnlyHint", "destructiveHint", "openWorldHint")))
                    schemes = [{"type": "oauth2", "scopes": [READ] if hints["readOnlyHint"] else [READ, WRITE]}]
                    self.assertEqual(tool["securitySchemes"], schemes)
                    self.assertEqual(tool["_meta"]["securitySchemes"], schemes)
                if not writable:
                    self.assertTrue(all(tool["annotations"]["readOnlyHint"] for tool in tools.values()))
            result = await self.call(self.token("reader", READ), "save_goal", {"id": "garden", "title": "Plan a garden"})
            self.assertTrue(result["isError"])
            with patch("petit_mcp.community_pages.read_attachment") as download:
                denied = await self.call(self.token("reader", READ), "remember_journal_attachment", {
                    "picture": {"file_id": "file-fixture", "download_url": "https://files.oaiusercontent.com/example"},
                    "entry_id": str(uuid4())})
                self.assertTrue(denied["isError"])
                download.assert_not_called()
            self.assertIn("planet.write", result["content"][0]["text"])
            result = await self.call(self.token("reader", READ), "edit_goal", {"id": "garden", "changes": {"minutes": 5}})
            self.assertTrue(result["isError"])
            self.assertIn("planet.write", result["content"][0]["text"])
            workspace = await self.call(self.token("reader", READ), "get_workspace")
            self.assertFalse(json.loads(workspace["content"][0]["text"])["write_allowed"])
            key = json.loads(workspace["content"][0]["text"])["workspace_id"]
            self.assertEqual(json.loads(workspace["content"][0]["text"])["display"], key[:12])
            self.assertNotIn("player@example.test", json.dumps(workspace))
            for scope in (READ, f"{READ} {WRITE}"):
                result = await self.call(self.token("reader", scope), "get_connected_profile")
                self.assertNotIn("player@example.test", json.dumps(result))
                self.assertEqual(result["structuredContent"], {"id": key, "nickname": f"Planet workspace {key[:12]}"})
                self.assertEqual(json.loads(result["content"][0]["text"]), result["structuredContent"])
            other = await self.call(self.token("another-player", READ), "get_connected_profile")
            self.assertNotEqual(other["structuredContent"]["id"], key)

    async def test_future_observations_are_refused_before_any_database_write(self):
        role = {"uid": "42", "server": "test"}
        future = (datetime.now(UTC) + timedelta(days=1)).isoformat()
        past = "2026-03-01T10:00:00Z"
        card = {"role": role, "source": "HoYoLAB Planet Card", "facts": {"profile": {"level": 9}}}
        shop = {"label": "garden", "kind": "shop", "source": "Starmigo", "facts": {"goods": []}}
        board = {"label": "garden", "board_observed_at": future, "listings": []}
        async with self.running():
            token = self.token(str(uuid4()), f"{READ} {WRITE}")
            workspace = await self.call(token, "get_workspace")
            target = {"expected_workspace": json.loads(workspace["content"][0]["text"])["workspace_id"]}
            dated = {**role, "observed_at": future}
            submissions = [
                ("share_planet_observation", {**target, "card": {**card, "observed_at": future}}),
                ("share_home_shop", {**target, "shop": {**shop, "observed_at": future}}),
                ("share_seed_board", {**target, "board": board}),
                ("share_crop_board", {**target, "board": {**board, "home_observed_at": past}}),
                ("share_crop_board", {**target, "board": {**board, "home_observed_at": future, "board_observed_at": past}}),
                ("record_ingredient_count", {**dated, "item_id": "crop.1", "quantity": 3}),
                ("record_bag_counts", {**dated, "counts": {"crop.1": 3}}),
                ("record_named_bag_counts", {**dated, "readings": [{"name": "Wheat", "quantity": 3}]}),
                ("record_neighbor_visit", {**role, "name": "Vale", "visited_at": future}),
                ("record_collection_entry", {**dated, "entry_id": "fish.1", "name": "Fish", "state": "wanted"}),
                ("set_collection_state", {**dated, "entry_id": "fish.1", "state": "discovered"}),
                ("record_collection_page", {**dated, "category": "creatures", "state": "wanted", "entries": {"fish.1": "Fish"}}),
                ("record_recipe_book", {"entries": [{**dated, "recipe_id": "recipe.1", "name": "Sample Pie", "mark": "locked"}]}),
                ("add_collection_names", {**dated, "category": "creatures", "state": "wanted", "names": ["Fish"]}),
            ]
            with patch.object(CommunityJournal, "connect") as database, patch("petit_mcp.bag_names.resolve") as catalogue:
                for name, args in submissions:
                    with self.subTest(name=name):
                        result = await self.call(token, name, args)
                        self.assertTrue(result["isError"])
                        self.assertIn("device clock", result["content"][0]["text"])
                database.assert_not_called()
                catalogue.assert_not_called()

            if os.environ.get("PETIT_TEST_DATABASE_URL"):
                await CommunityJournal(self.settings).prepare()
                fresh = (datetime.now(UTC) + timedelta(seconds=30)).isoformat()
                with patch("petit_mcp.bag_names.resolve", return_value={"counts": {"crop.1": 3}}):
                    for name, args in submissions:
                        with self.subTest(refresh=name):
                            reading = json.loads(json.dumps(args).replace(future, fresh))
                            accepted = await self.call(token, name, reading)
                            self.assertFalse(accepted["isError"], accepted["content"])
                export = await self.call(token, "export_workspace_data")
                records = json.loads(export["content"][0]["text"])["records"]
                for key in ("shared_planet_observations", "home_shop_readings", "seed_boards", "crop_boards",
                            "ingredient_counts", "neighbor_visits", "collection_entries", "recipe_book_entries"):
                    self.assertEqual(len(records[key]), 1, key)
                self.assertEqual(datetime.fromisoformat(records["crop_boards"][0]["board_observed_at"]),
                                 datetime.fromisoformat(fresh))

    async def test_native_client_uses_the_same_resource_and_scope(self):
        path = "/mcp/v1/workspace"
        async with self.running():
            anonymous = await self.http.get(path)
            self.assertEqual(anonymous.status_code, 401)
            self.assertIn("/.well-known/oauth-protected-resource/mcp", anonymous.headers["www-authenticate"])
            other = self.token("reader", READ, audience="https://another.example.test/mcp")
            self.assertEqual((await self.http.get(path, headers={"Authorization": "Bearer " + other})).status_code, 401)
            reader = {"Authorization": "Bearer " + self.token("reader", READ)}
            brief_path = "/mcp/v1/returning-brief"
            self.assertEqual((await self.http.get(brief_path)).status_code, 401)
            invalid = await self.http.get(brief_path, headers=reader, params={"since": "2025-01-02T18:00"})
            self.assertEqual(invalid.status_code, 422)
            plan_path = "/mcp/v1/play-plan"
            self.assertEqual((await self.http.post(plan_path, json={})).status_code, 401)
            for body in (b"{", b'[]', b'{"player":"somebody"}', b'{"minutes":0}', b'{"harvest":[{"crop":"Rice","quantity":0}]}',
                         b'{"subgroup_counts":{"fish":-1}}', b'{"subgroup_counts":{"fish":0},"prioritize_reward":false}'):
                invalid = await self.http.post(plan_path, headers=reader, content=body)
                self.assertEqual(invalid.status_code, 422)
                self.assertEqual(invalid.json()["error"], "invalid_play_plan")
            future_reading = {"neighbor": "Heyu", "observed_at": (datetime.now(UTC) + timedelta(days=1)).isoformat()}
            invalid = await self.http.post(plan_path, headers=reader, json={"snowfall_invitation": future_reading})
            self.assertEqual(invalid.status_code, 422)
            self.assertEqual(invalid.json()["fields"][0]["path"][-1], "observed_at")
            denied = await self.http.patch("/mcp/v1/preferences", headers=reader, json={"default_minutes": 5})
            self.assertEqual(denied.status_code, 403)
            self.assertIn(WRITE, denied.headers["www-authenticate"])
            writer = {"Authorization": "Bearer " + self.token("reader", f"{READ} {WRITE}")}
            for body in (b"{", b'{"default_minutes":0}', b'{"player":"somebody"}'):
                invalid = await self.http.patch("/mcp/v1/preferences", headers=writer, content=body)
                self.assertEqual(invalid.status_code, 422)
                self.assertEqual(invalid.json()["error"], "invalid_preferences")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_same_page_id_and_planet_are_independent_for_two_players(self):
        # A registered-client ID alone cannot make newly withheld pages recoverable in the browser.
        self.settings = replace(self.settings, private_journal_client_id="owner-client")
        keys = SimpleNamespace(get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.signing.public_key()))
        self.app = application(self.settings, keys)
        await CommunityJournal(self.settings).prepare()
        alice, bob = str(uuid4()), str(uuid4())
        writer = self.token(alice, f"{READ} {WRITE}")
        reader = self.token(alice, READ)
        other = self.token(bob, f"{READ} {WRITE}")
        png, second = PAGE_PNG, GREEN_PAGE_PNG
        key = {"entry_id": str(uuid4()), "planet": {"uid": "42", "server": "fixture"}}
        page = {**key, "player_text": "River bench", "agent_note": "Winter?", "pictures_base64": [png, second]}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result.get("isError"), result)
            data = json.loads(result["content"][0]["text"])
            if "journal" in name:
                self.assertEqual(result["structuredContent"], data)
            return data

        async with self.running():
            self.assertEqual((await self.http.get("/")).status_code, 200)
            self.assertEqual((await self.http.get("/journal")).status_code, 503)
            saved = await answer(writer, "remember_journal_page", page)
            self.assertTrue(saved["image_saved"])
            self.assertEqual([item["number"] for item in saved["pictures"]], [1, 2])
            self.assertEqual(saved["storage"], "hosted_workspace")
            unavailable = await answer(writer, "keep_journal_page_private", {**key,
                "expected_saved_at": saved["recorded_at"], "expected_storage": saved["storage"]})
            self.assertEqual(unavailable["status"], "owner_recovery_unavailable")
            retry = await answer(writer, "remember_journal_page", page)
            self.assertEqual(retry["status"], "already_saved")
            self.assertIsNone(retry["undo_id"])
            self.assertEqual(retry["storage"], "hosted_workspace")
            self.assertTrue((await self.call(writer, "remember_journal_page", {**page, "title": "Changed"}))["isError"])
            self.assertEqual((await answer(other, "search_journal_pages", key))["pages"], [])
            self.assertTrue((await self.call(other, "open_journal_picture", key))["isError"])
            self.assertTrue((await self.call(other, "open_journal_picture", {**key, "picture_number": 2}))["isError"])
            self.assertTrue((await self.call(reader, "forget_journal_page", key))["isError"])
            self.assertEqual((await answer(other, "forget_journal_page", key))["status"], "not_found")
            other_page = {**key, "player_text": "My orchard", "image_base64": png}
            other_saved = await answer(other, "remember_journal_page", other_page)
            undo = {**key, "expected_saved_at": saved["recorded_at"], "undo_id": saved["undo_id"]}
            self.assertTrue((await self.call(reader, "undo_journal_save", undo))["isError"])
            self.assertEqual((await answer(other, "undo_journal_save", undo))["status"], "not_undoable")
            self.assertEqual((await answer(writer, "undo_journal_save", {**undo, "planet": None}))["status"], "not_undoable")
            photos = {**key, "pictures_only": True, "since": saved["recorded_at"]}
            pictured = await answer(reader, "search_journal_pages", {**photos, "oldest_first": True})
            self.assertEqual((len(pictured["pages"]), pictured["matching_pages"]), (1, 1))
            other_photos = (await answer(other, "search_journal_pages", photos))["pages"]
            self.assertEqual([row["player_text"] for row in other_photos], ["My orchard"])
            elsewhere = await answer(reader, "search_journal_pages", {})
            self.assertEqual((elsewhere["pages"], elsewhere["also_in"]), ([], [{"planet": key["planet"], "matching_pages": 1}]))
            earlier = {**key, "before": saved["recorded_at"]}
            self.assertEqual((await answer(reader, "search_journal_pages", earlier))["pages"], [])
            picture = await self.call(reader, "open_journal_picture", key)
            self.assertEqual(picture["content"][0]["data"], png)
            picture = await self.call(reader, "open_journal_picture", {**key, "picture_number": 2})
            self.assertEqual(picture["content"][0]["data"], second)
            prior = await answer(reader, "export_workspace_data")
            self.assertEqual(prior["counts"]["journal_pages"], 1)
            self.assertNotIn(png, json.dumps(prior))
            self.assertNotIn(second, json.dumps(prior))
            await answer(writer, "correct_journal_page", {**key, "player_correction": "Sunset"})
            match, = (await answer(reader, "search_journal_pages", {**key, "query": "sunset"}))["pages"]
            self.assertEqual(match["correction"], "Sunset")
            self.assertEqual((await answer(writer, "undo_journal_save", undo))["status"], "not_undoable")
            self.assertEqual(match["pictures"], saved["pictures"])
            review = {"expected_workspace": prior["workspace_id"], "reviewed_revision": prior["revision"]}
            self.assertEqual((await answer(writer, "clear_workspace_data", review))["status"], "workspace_changed")
            review["reviewed_revision"] = (await answer(reader, "export_workspace_data"))["revision"]
            cleared = await answer(writer, "clear_workspace_data", review)
            self.assertEqual(cleared["removed"]["journal_pages"], 1)
            self.assertTrue((await self.call(reader, "open_journal_picture", key))["isError"])
            self.assertTrue((await self.call(reader, "open_journal_picture", {**key, "picture_number": 2}))["isError"])
            remaining, = (await answer(other, "search_journal_pages", key))["pages"]
            self.assertEqual(remaining["player_text"], "My orchard")
            exact = {**key, "expected_saved_at": other_saved["recorded_at"], "undo_id": other_saved["undo_id"]}
            undone, overlapping = await asyncio.gather(answer(other, "undo_journal_save", exact),
                answer(other, "remember_journal_page", other_page))
            self.assertEqual(undone["status"], "removed")
            self.assertIn(overlapping["status"], {"already_saved", "taken_back"})
            replay = await answer(other, "remember_journal_page", other_page)
            self.assertEqual(replay["status"], "taken_back")
            self.assertIsNone(replay["undo_id"])
            self.assertNotIn("player_text", replay)
            self.assertEqual((await answer(other, "search_journal_pages", key))["pages"], [])
            self.assertTrue((await self.call(other, "open_journal_picture", key))["isError"])
            with patch("petit_mcp.community_pages.read_attachment") as download:
                rejected = await answer(other, "remember_journal_attachment", {**key, "player_text": "My orchard",
                    "picture": {"file_id": "fixture", "download_url": "https://files.oaiusercontent.com/fixture"}})
                self.assertEqual(rejected["status"], "taken_back")
                download.assert_not_called()
            replacement = {**key, "entry_id": str(uuid4())}
            kept_again = await answer(other, "remember_journal_page", {**other_page, **replacement})
            self.assertEqual(kept_again["status"], "saved")
            self.assertTrue(kept_again["image_saved"])
            self.assertEqual((await answer(other, "undo_journal_save", exact))["status"], "not_undoable")
            self.assertEqual((await answer(other, "undo_journal_save", {**exact, **replacement}))["status"], "not_undoable")
            self.assertEqual((await answer(other, "search_journal_pages", replacement))["pages"][0]["player_text"], "My orchard")
            self.assertEqual((await self.call(other, "open_journal_picture", replacement))["content"][0]["data"], png)
            self.assertEqual((await answer(other, "forget_journal_page", replacement))["status"], "removed")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_a_kept_look_survives_other_edits_and_stays_with_its_player(self):
        await CommunityJournal(self.settings).prepare()
        look = {"feel": "cozy", "set": "Hearthside", "pieces": ["furniture.1", "furniture.2"], "have": ["furniture.1"]}
        async with self.running():
            alice, bob = (self.token(str(uuid4()), f"{READ} {WRITE}") for _ in range(2))

            async def call(token, name, args=None):
                result = await self.call(token, name, args)
                self.assertFalse(result["isError"], result["content"])
                return json.loads(result["content"][0]["text"])

            async def kept(token):
                goal = next(g for g in (await call(token, "list_goals"))["goals"] if g["id"] == "bedroom")
                return goal.get("look")

            await call(alice, "save_goal", {"id": "bedroom", "title": "Cozy bedroom", "look": look})
            await call(bob, "save_goal", {"id": "bedroom", "title": "Another bedroom"})
            self.assertEqual({key: (await kept(alice))[key] for key in look}, look)
            self.assertIsNone(await kept(bob))
            await call(alice, "save_goal", {"id": "bedroom", "title": "Cozy bedroom", "priority": 5})
            await call(alice, "edit_goal", {"id": "bedroom", "changes": {"note": "The rug first"}})
            self.assertEqual((await kept(alice))["pieces"], look["pieces"])
            await call(alice, "edit_goal", {"id": "bedroom", "changes": {"look": {**look, "have": look["pieces"]}}})
            self.assertEqual((await kept(alice))["have"], look["pieces"])
            await call(alice, "edit_goal", {"id": "bedroom", "changes": {"look": None}})
            self.assertIsNone(await kept(alice))

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_native_overview_and_settings_follow_the_signed_in_player(self):
        await CommunityJournal(self.settings).prepare()
        role = {"uid": "42", "server": "test"}
        connections = []
        async with self.running():
            for day in (1, 2):
                player = str(uuid4())
                token = self.token(player, f"{READ} {WRITE}")
                writer = {"Authorization": "Bearer " + token}
                read_token = self.token(player, READ)
                reader = {"Authorization": "Bearer " + read_token}
                async def mcp(name, args=None, *, access=token):
                    result = await self.call(access, name, args)
                    self.assertFalse(result["isError"], result["content"])
                    return json.loads(result["content"][0]["text"])
                workspace = (await mcp("get_workspace"))["workspace_id"]
                empty = await self.http.get("/mcp/v1/workspace", headers=reader)
                self.assertEqual(empty.json()["display"], workspace[:12])
                self.assertNotIn("player@example.test", empty.text)
                self.assertEqual(empty.json()["planets"], [])
                self.assertEqual(empty.json()["preferences"], {})
                for path in ("/mcp/v1/planets/test/42", "/mcp/v1/shops/garden"):
                    absent = await self.http.get(path, headers=reader)
                    self.assertEqual(absent.status_code, 404)
                    self.assertEqual(absent.json()["status"], "no_saved_observation")
                observed = f"2026-03-0{day}T10:00:00+00:00"
                await mcp("share_planet_observation", {"card": {"role": role, "source": "HoYoLAB Planet Card",
                          "observed_at": observed, "facts": {"profile": {"level": day}}}})
                await mcp("share_home_shop", {"expected_workspace": workspace, "shop": {"label": "garden",
                          "kind": "shop", "source": "Starmigo", "observed_at": observed,
                          "facts": {"crop_refresh_end_unix": 1700000000, "crops": [{"name": "Wheat", "unit_price": day}]}}})
                await mcp("share_crop_board", {"expected_workspace": workspace, "board": {"label": "garden",
                          "home_observed_at": observed, "board_observed_at": observed, "listings": [{"visit_code": "fixture"}]}})
                await mcp("update_play_preferences", {"preferences": {"collection_focus": "least_complete"}})
                saved = await self.http.patch("/mcp/v1/preferences", headers=writer, json={"default_minutes": day * 10})
                self.assertEqual(saved.json(), await mcp("get_play_preferences"))
                await mcp("save_goal", {"id": "session", "title": f"Goal for player {day}", "priority": 5, "minutes": 10})
                options = {**role, "shop_label": "garden", "harvest": [{"crop": "Wheat", "quantity": day}]}
                native_plan = await self.http.post("/mcp/v1/play-plan", headers=reader, json=options)
                self.assertEqual(native_plan.status_code, 200)
                self.assertIn("no-store", native_plan.headers["cache-control"])
                self.assertFalse(native_plan.json()["write_allowed"])
                self.assertEqual(native_plan.json(), await mcp("what_should_i_do_next", options, access=read_token))
                self.assertEqual({**native_plan.json(), "write_allowed": True}, await mcp("what_should_i_do_next", options))
                self.assertEqual(native_plan.json()["session_plan"]["available_minutes"], day * 10)
                self.assertIn(f"Goal for player {day}", [r["action"] for r in native_plan.json()["recommendations"]])
                override = await self.http.post("/mcp/v1/play-plan", headers=reader, json={"minutes": 3})
                self.assertEqual(override.json()["session_settings"]["minutes_source"], "session")
                self.assertEqual(override.json()["session_plan"]["ordered_goal_ids"], [])
                reported = {"checklist": {"tasks": [{"board": "mingle", "title": "Visit the port", "done": day == 2}]}}
                board = {"sections": [{"id": "mingle", "rows": [{"task": {"eng": "Visit the port"}}]}]}
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": board}):
                    daily = await self.http.post("/mcp/v1/play-plan", headers=reader, json=reported)
                    self.assertEqual(daily.json(), await mcp("what_should_i_do_next", reported, access=read_token))
                    self.assertEqual(bool(daily.json()["daily_plan"]["activities"]), day == 1)
                    self.assertEqual(bool(daily.json()["daily_plan"]["reported_done"]), day == 2)
                self.assertNotIn("daily_plan", (await self.http.post("/mcp/v1/play-plan", headers=reader, json={})).json())
                plot = {"plot": {"watered_this_stage": False, "pests_present": day == 2}}
                care = {"sections": [{"id": "grades", "rows": [{"grade": {"eng": "Regular"}}]},
                                     {"id": "care", "rows": [{"check": {"eng": "The plot is watered"}}]}]}
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": care}):
                    checked = await self.http.post("/mcp/v1/play-plan", headers=reader, json=plot)
                    self.assertEqual(checked.json(), await mcp("what_should_i_do_next", plot, access=read_token))
                    self.assertEqual(checked.json()["recommendations"][0]["action"], "Water this plot.")
                    self.assertEqual(checked.json()["plot_plan"]["plot"]["pests_present"], day == 2)
                self.assertNotIn("plot_plan", (await self.http.post("/mcp/v1/play-plan", headers=reader, json={})).json())
                invitation = {"snowfall_invitation": {"neighbor": "Heyu", "starsea_encounters": day, "bond_level": 2}}
                with patch("petit_mcp.community.datetime", wraps=datetime) as clock:
                    clock.now.return_value = datetime(2026, 12, 12, tzinfo=UTC)
                    moves = await self.http.post("/mcp/v1/play-plan", headers=reader, json=invitation)
                    self.assertEqual(moves.json(), await mcp("what_should_i_do_next", invitation, access=read_token))
                    first = moves.json()["recommendations"][0]
                    self.assertEqual(first["snowfall_invitation"]["status"], "seek_encounter" if day == 1 else "requirements_reported_met")
                result = await self.http.get("/mcp/v1/workspace", headers=reader)
                self.assertEqual(result.status_code, 200)
                self.assertIn("no-store", result.headers["cache-control"])
                overview = result.json()
                self.assertEqual(overview["workspace_id"], workspace)
                self.assertFalse(overview["write_allowed"])
                self.assertEqual(overview["preferences"], {"default_minutes": day * 10, "collection_focus": "least_complete"})
                self.assertEqual(overview["planets"], [{**role, "last_seen": observed}])
                self.assertEqual(overview["shops"], [{"label": "garden", "last_seen": observed, "readings": 1}])
                self.assertEqual(overview["crop_boards"], [{"label": "garden", "board_observed_at": observed}])
                self.assertNotIn("visit_code", result.text)
                card = await self.http.get("/mcp/v1/planets/test/42", headers=reader)
                self.assertEqual(card.json(), await mcp("get_saved_planet", role))
                self.assertEqual(card.json()["facts"]["profile"]["level"], day)
                shop = await self.http.get("/mcp/v1/shops/garden", headers=reader)
                self.assertEqual(shop.json(), await mcp("get_shared_shop", {"label": "garden"}))
                self.assertEqual(shop.json()["facts"]["crops"][0]["unit_price"], day)
                self.assertTrue(shop.json()["crop_period_expired"])
                connections.append((writer, reader))
            cleared = await self.http.patch("/mcp/v1/preferences", headers=connections[0][0], json={"default_minutes": None})
            self.assertEqual(cleared.json(), {"preferences": {"collection_focus": "least_complete"}})
            other = await self.http.get("/mcp/v1/workspace", headers=connections[1][1])
            self.assertEqual(other.json()["preferences"]["default_minutes"], 20)

    async def test_offline_access_discovery_matches_native_client_registration(self):
        self.app = application(replace(self.settings, offline_access=True))
        async with self.running():
            resource = await self.http.get("/.well-known/oauth-protected-resource/mcp")
            native = await self.http.get("/oauth/desktop-collector.json")
            self.assertEqual(resource.json()["scopes_supported"], [READ, WRITE, "openid", "offline_access"])
            self.assertEqual(native.json()["scope"].split(), resource.json()["scopes_supported"])

    async def test_cards_return_structured_results_before_the_first_shared_reading(self):
        async with self.running():
            reader = self.token("new-player", READ)
            with patch.object(CommunityJournal, "planets", return_value=[]), \
                    patch.object(CommunityJournal, "shops", return_value=[]), \
                    patch.object(CommunityJournal, "planning_roles", return_value=[]), \
                    patch.object(CommunityJournal, "task_board", return_value=None), \
                    patch.object(CommunityJournal, "list", return_value=[]), \
                    patch.object(CommunityJournal, "watch_results", return_value=[]):
                plan = await self.call(reader, "what_should_i_do_next", {"use_saved_preferences": False})
                brief = await self.call(reader, "get_returning_player_brief")
                for result in (plan, brief):
                    self.assertFalse(result["isError"], result["content"])
                    self.assertIsNone(result["structuredContent"].get("shop_label"))
                self.assertTrue(plan["structuredContent"]["action"])
                self.assertEqual(brief["structuredContent"]["shop_status"], "no_matching_shared_shop")
                table = {"sections": [{"id": "collection-milestones", "rows": [
                    {"category": {"eng": "Flowers"}, "count": 10}]}, {"id": "archivist-ranks", "rows": [{"score": 0}]}]}
                with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "source": "Fixture", "data": table}):
                    reported = await self.call(reader, "what_should_i_do_next", {
                        "use_saved_preferences": False, "subgroup_counts": {"flowers": 9}})
                self.assertFalse(reported["isError"], reported["content"])
                milestone, = reported["structuredContent"]["recommendations"][0]["milestones"]
                self.assertEqual((milestone["track"], milestone["remaining"]), ("flowers", 1))
                self.assertIsNone(milestone["observed_at"])

    async def test_reader_can_discover_workspace_guide_and_cards(self):
        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + self.token("guide-reader", READ)
            async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    hello = await session.initialize()
                    resources = {str(r.uri): r for r in (await session.list_resources()).resources}
                    resource = resources["petit://guide"]
                    self.assertIn(str(resource.uri), hello.instructions)
                    guide, = (await session.read_resource(resource.uri)).contents
                    self.assertEqual(str(guide.uri), "petit://guide")
                    self.assertEqual(guide.mimeType, "text/plain")
                    self.assertIn("what_should_i_do_next", guide.text)
                    tools = {t.name: t for t in (await session.list_tools()).tools}
                    sale_uri = "ui://petit-planet/harvest-sale-v1.html"
                    for name in ("plan_harvest_sale", "plan_recorded_harvest_sale"):
                        self.assertEqual(tools[name].meta["ui"]["resourceUri"], sale_uri)
                        self.assertEqual(tools[name].meta["securitySchemes"], [{"type": "oauth2", "scopes": [READ]}])
                    sale, = (await session.read_resource(resources[sale_uri].uri)).contents
                    self.assertEqual(sale.mimeType, "text/html;profile=mcp-app")
                    self.assertIn("Where to sell", sale.text)
                    with patch("petit_mcp.catalogue.search", return_value={"status": "ok", "matches": [{"id": "furniture.2", "name": "Sample Stool"}]}):
                        found = await session.call_tool("search_catalogue", {"query": "Sample Stool"})
                        self.assertEqual(found.structuredContent["matches"][0]["id"], "furniture.2")
                    for name in ("plan_dish_discoveries", "find_dishes_from_my_bag", "plan_recipe_from_journal"):
                        uri = tools[name].meta["ui"]["resourceUri"]
                        self.assertEqual(uri, "ui://petit-planet/dishes-v1.html")
                        self.assertEqual(tools[name].meta["securitySchemes"], [{"type": "oauth2", "scopes": [READ]}])
                        view, = (await session.read_resource(resources[uri].uri)).contents
                        self.assertIn("Compare with my bag", view.text)
                    for name in ("plan_dish_discoveries", "find_dishes_from_my_bag", "match_catalogue_names",
                                 "plan_recipe_from_journal", "plan_crafting_session", "find_goals_by_ingredient"):
                        self.assertIsNotNone(tools[name].outputSchema)
                    self.assertEqual(tools["find_goals_by_ingredient"].meta["securitySchemes"],
                                     [{"type": "oauth2", "scopes": [READ]}])
                    for name in ("what_should_i_do_next", "get_returning_player_brief", "plan_snowfall_keepsake",
                                 "plan_seed_shopping", "get_web_check_in_calendar", "plan_setup_requirements",
                                 "show_neighbor_gift_comparison", "show_game_calendar", "find_what_to_catch",
                                 "browse_shops", "plan_earn_dough", "plan_before_reset"):
                        tool = tools[name]
                        self.assertEqual(tool.meta["securitySchemes"], [{"type": "oauth2", "scopes": [READ]}])
                        uri = tool.meta["ui"]["resourceUri"]
                        view, = (await session.read_resource(resources[uri].uri)).contents
                        self.assertEqual(view.mimeType, "text/html;profile=mcp-app")
                        self.assertIn(f'const toolName = "{name}"', view.text)
                        self.assertIn("ui/initialize", view.text)
                        self.assertIsNotNone(tool.outputSchema)
                    stage = {"neighbor": [{"name": {"eng": "Gale"}, "ref": "neighbor.7"}],
                             "stage": 1, "cost": 6, "track": {"eng": "Free"}, "reward": [{"name": {"eng": "Snow pear"}}]}
                    table = {"sections": [{"id": "neighbor-keepsakes", "rows": [stage]}]}
                    with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                        answer = await session.call_tool("plan_snowfall_keepsake", {
                            "neighbor": "Gale", "completed_stage": 0, "remaining_for_next_stage": 5, "available_archiboos": 2})
                    self.assertFalse(answer.isError, answer.content)
                    match, = answer.structuredContent["matches"]
                    self.assertEqual(match["budget"]["additional_archiboos_needed"], 3)
                    self.assertEqual(match["rewards"][0]["name"], "Snow pear")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_roster_upload_planning_freshness_and_removal_across_two_players(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        reader, writer = self.token(player, READ), self.token(player, f"{READ} {WRITE}")
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test"}
        path = "/mcp/v1/planets/test/42/neighbors"
        headers = {"Authorization": "Bearer " + reader}
        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            data = json.loads(result["content"][0]["text"])
            if name in {"plan_neighbor_gift_round", "plan_resident_birthdays"}:
                self.assertEqual(result["structuredContent"], data)
            return data
        async with self.running():
            mine = (await answer(reader, "get_workspace"))["workspace_id"]
            args = {"expected_workspace": mine, "roster": {"role": role, "observed_at": "2026-03-01T10:00:00Z", "names": ["Vale"]}}
            future = {**args, "roster": {**args["roster"], "observed_at": (datetime.now(UTC) + timedelta(minutes=2)).isoformat()}}
            self.assertTrue((await self.call(writer, "share_neighbor_roster", future))["isError"])
            self.assertEqual((await self.http.get(path, headers=headers)).status_code, 404)
            for token in (reader, other):
                self.assertTrue((await self.call(token, "share_neighbor_roster", args))["isError"])
            with TemporaryDirectory() as local:
                root = Path(local)
                Journal(root / "companion.sqlite3").remember({"role": role, "source": "HoYoLAB Planet Card",
                    "observed_at": args["roster"]["observed_at"], "facts": {"neighbors": {"entries": [{"npc_name": "Vale"}]}}})
                selected = local_card(root, "42", "test", roster=True)
                login = CollectorLogin(root / "login.sqlite3", self.settings.resource, FixtureVault())
                self.http.headers["Authorization"] = "Bearer " + writer
                async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                    async with ClientSession(read, write) as session:
                        await session.initialize()
                        self.assertEqual(await share_to_workspace(session, login, selected, lambda *_: True), "saved")
            self.assertEqual((await answer(writer, "share_neighbor_roster", args))["status"], "already_saved")
            self.assertEqual((await answer(other, "get_observed_neighbors", role))["status"], "no_neighbor_observation")
            coverage = await answer(reader, "get_reading_coverage", role)
            self.assertFalse(coverage["sections"]["neighbors"]["empty"])
            self.assertIsNone(coverage["sections"]["profile"])
            self.assertNotIn("Vale", str(coverage))
            self.assertEqual((await answer(other, "get_reading_coverage", role))["status"], "no_saved_observation")
            native = await self.http.get(path, headers=headers)
            self.assertEqual(native.json(), await answer(reader, "get_observed_neighbors", role))
            self.assertEqual(native.json()["entries"], [{"name": "Vale"}])
            self.assertTrue((await answer(reader, "get_workspace"))["supports_favor_levels"])
            detailed = {**args, "roster": {**args["roster"], "favor_levels": {"Vale": 0}}}
            self.assertEqual((await answer(writer, "share_neighbor_roster", detailed))["status"], "extended")
            self.assertEqual((await answer(writer, "share_neighbor_roster", args))["status"], "already_saved")
            detailed["roster"]["favor_levels"]["Vale"] = 2
            self.assertEqual((await answer(writer, "share_neighbor_roster", detailed))["status"], "conflicting_observation")
            roster = await answer(reader, "get_observed_neighbors", role)
            self.assertEqual(roster["entries"], [{"name": "Vale", "favor_level": 0}])
            self.assertEqual((await self.http.get(path, headers=headers)).json(), roster)
            export = await answer(reader, "export_workspace_data")
            self.assertEqual(export["records"]["neighbor_rosters"][0]["favor_levels"], {"Vale": 0})
            self.assertEqual((await answer(reader, "list_shared_neighbor_rosters"))["roles"][0]["uid"], "42")
            first = await answer(reader, "what_should_i_do_next", {})
            self.assertEqual(first["recommendations"][0]["neighbor"], "Vale")
            self.assertEqual(first["matching_planets"][0]["uid"], "42")
            by_level = await answer(reader, "what_should_i_do_next", {
                **role, "visits_since": "2026-03-01T00:00:00Z", "lowest_favor_first": True})
            self.assertTrue(by_level["neighbor_round"]["lowest_favor_first"])
            self.assertEqual(by_level["neighbor_round"]["favor_levels"], {"Vale": 0})
            native_plan = await self.http.post("/mcp/v1/play-plan", headers=headers, json={})
            self.assertEqual(native_plan.json()["recommendations"], first["recommendations"])
            self.assertEqual((await answer(other, "what_should_i_do_next", {}))["matching_planets"], [])
            await answer(writer, "record_neighbor_visit", {**role, "name": "Guest", "visited_at": "2026-03-01T09:00:00Z"})
            itinerary = await answer(reader, "plan_neighbor_round", role)
            self.assertEqual([entry["name"] for entry in itinerary["suggestions"]], ["Vale"])
            self.assertEqual(itinerary["suggestions"][0]["favor_level"], 0)
            ordered = await answer(reader, "plan_neighbor_round", {
                **role, "candidates": ["Aster", "Vale"], "lowest_favor_first": True})
            self.assertEqual([stop["name"] for stop in ordered["suggestions"]], ["Vale", "Aster"])
            self.assertNotIn("favor_level", ordered["suggestions"][1])
            stack = {**role, "readings": [{"name": "Wildgrass", "quantity": 1}]}
            index = [{"id": "forage.1", "name": "Wildgrass"}]
            with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": index}) as fetch:
                self.assertTrue((await self.call(reader, "record_named_bag_counts", stack))["isError"])
                fetch.assert_not_awaited()
                receipt = await answer(writer, "record_named_bag_counts", stack)
                self.assertEqual(receipt["journal"]["recorded"], ["forage.1"])
                fetch.assert_awaited_once_with("/search-index", lang="eng")
            public_neighbors = [{"id": "neighbor.1", "kind": "neighbor", "name": {"eng": "Vale"},
                                 "birthday": {"value": {"month": 3, "day": 1}},
                                 "slug": "vale", "lovedGifts": [{"id": "forage.1"}]}]
            with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": public_neighbors}), \
                    patch("petit_mcp.catalogue.describe_items", return_value={}):
                packed = await answer(reader, "plan_neighbor_gift_round", role)
                self.assertEqual(packed["packing_list"][0]["pack_quantity"], 1)
                self.assertEqual(packed["suggestions"][0]["gift"]["id"], "forage.1")
                ordered = await answer(reader, "plan_neighbor_gift_round", {
                    **role, "candidates": ["Vale", "Brook"], "keep_order": True, "limit": 1})
                self.assertEqual(ordered["suggestions"][0]["name"], "Vale")
                other_bag = await answer(other, "plan_neighbor_gift_round", {**role, "candidates": ["Vale"]})
                self.assertEqual(other_bag["packing_list"], [])
                self.assertEqual(other_bag["suggestions"][0]["gift_status"], "check_unrecorded_favorites")
                week = {**role, "starting": "2026-02-28", "days": 2}
                birthday = await answer(reader, "plan_resident_birthdays", week)
                self.assertEqual(birthday["suggestions"][0]["days_until"], 1)
                self.assertEqual(birthday["packing_list"][0]["id"], "forage.1")
                self.assertEqual((await answer(other, "plan_resident_birthdays", week))["status"], "no_neighbor_observation")
                visit = {**role, "birthdays_on": "2026-03-01", "visits_since": "2026-03-01T10:00:00Z"}
                first = await answer(reader, "what_should_i_do_next", visit)
                self.assertIn("Vale for a birthday", first["recommendations"][0]["action"])
                self.assertEqual(first["neighbor_round"]["remaining"], ["Vale"])
                self.assertEqual(first["neighbor_round"]["birthdays"], ["Vale"])
                self.assertNotIn("Vale", str(await answer(other, "what_should_i_do_next", visit)))
                report = {**role, "name": "Guest", "visited_at": datetime.now(UTC).isoformat()}
                self.assertGreater(report["visited_at"], packed["packing_list"][0]["counted_at"])
                await answer(writer, "record_neighbor_visit", {**report, "gift": "forage.1"})
                after = await answer(reader, "what_should_i_do_next", visit)
                self.assertIn("Recount forage.1", after["recommendations"][0]["reason"])
                self.assertEqual((await answer(reader, "plan_neighbor_gift_round", role))["suggestions"][0]["gift_status"],
                                 "recount_before_packing")
                check = {**role, "gifted_since": "2026-03-01T09:00:00Z", "candidates": ["Guest", "Vale"]}
                gifted = await answer(reader, "plan_neighbor_gift_round", check)
                self.assertEqual([stop["name"] for stop in gifted["suggestions"]], ["Vale"])
                self.assertEqual([stop["name"] for stop in gifted["already_gifted_since"]], ["Guest"])
                self.assertEqual((await answer(other, "plan_neighbor_gift_round", check))["already_gifted_count"], 0)
                await answer(writer, "forget_neighbor_visit", report)
                self.assertEqual((await answer(reader, "plan_neighbor_gift_round", check))["already_gifted_count"], 0)
                corrected = await answer(reader, "plan_resident_birthdays", week)
                self.assertNotIn("recount", corrected["packing_list"][0])
                await answer(writer, "record_neighbor_visit", {**role, "name": "Vale", "visited_at": visit["visits_since"]})
                done = await self.http.post("/mcp/v1/play-plan", headers=headers, json=visit)
                self.assertEqual(done.json()["birthday_plan"]["packing_list"], [])
                self.assertEqual(done.json()["neighbor_round"]["reported"], ["Vale"])
                self.assertEqual(done.json()["neighbor_round"]["remaining"], [])
                self.assertEqual(done.json()["birthday_plan"]["already_visited"][0]["name"], "Vale")
                self.assertIn("Wrap up", done.json()["recommendations"][0]["action"])
                gift_plan = await self.http.post("/mcp/v1/play-plan", headers=headers, json={
                    **role, "gifted_since": visit["visits_since"], "pack_round_gifts": True,
                })
                self.assertEqual(gift_plan.status_code, 200, gift_plan.text)
                self.assertEqual(gift_plan.json()["neighbor_round"]["remaining"], ["Vale"])
                self.assertEqual(gift_plan.json()["neighbor_round"]["gift_stops"][0]["gift"]["id"], "forage.1")
                await answer(writer, "forget_neighbor_visit", {**role, "name": "Vale", "visited_at": visit["visits_since"]})
            args["roster"]["names"] = []
            self.assertEqual((await answer(writer, "share_neighbor_roster", args))["status"], "conflicting_observation")
            args["roster"]["observed_at"] = "2026-03-02T10:00:00Z"
            self.assertEqual((await answer(writer, "share_neighbor_roster", args))["status"], "saved")
            args["roster"].update(observed_at="2026-03-01T10:00:00Z", names=["Earlier"])
            self.assertEqual((await answer(writer, "share_neighbor_roster", args))["status"], "newer_roster_preserved")
            self.assertEqual((await answer(reader, "plan_neighbor_round", role))["suggestions"], [])
            empty_plan = await answer(reader, "what_should_i_do_next", {})
            self.assertFalse(any("neighbor" in row for row in empty_plan["recommendations"]))
            self.assertEqual((await self.http.get(path, headers=headers)).json()["entries"], [])
            self.assertTrue((await answer(writer, "remove_shared_neighbor_roster", role))["removed"])
            self.assertEqual((await self.http.get(path, headers=headers)).status_code, 404)
            self.assertEqual((await answer(reader, "plan_neighbor_round", role))["suggestions"][0]["name"], "Guest")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_gift_round_covers_the_dated_roster_and_next_listed_bond_memo(self):
        await CommunityJournal(self.settings).prepare()
        names = ["Aster", *[f"Resident {i}" for i in range(1, 13)]]
        role = {"uid": "42", "server": "test"}
        observed = "2026-03-01T10:00:00Z"
        roster = {"role": role, "observed_at": observed, "names": names, "unnamed_rows": 1,
                  "favor_levels": {"Aster": 2}}
        resident = {"id": "neighbor.1", "kind": "neighbor", "name": "Aster", "slug": "aster",
                    "lovedGifts": [{"id": "forage.1"}]}
        bond_table = {"sections": [{"id": "bond-memos", "columns": [
            {"key": "neighbor", "type": "items"}, {"key": "level"}, {"key": "memo"}], "rows": [
            {"neighbor": [{"ref": "neighbor.1"}], "level": 3, "memo": "Aster’s first Memo"},
            {"neighbor": [{"ref": "neighbor.2"}], "level": 3, "memo": "Another Neighbor’s Memo"},
        ]}]}

        def public_data(path, **_):
            data = {"/neighbor": [resident], "/datasets/bond-levels": bond_table, "/search-index": [{"id": "recipe.0", "name": "Unrelated dish"}]}[path]
            return {"status": "ok", "source": "fixture", "data": data}

        async def answer(session, name, args=None):
            result = await session.call_tool(name, args or {})
            self.assertFalse(result.isError, result.content)
            return result.structuredContent or json.loads(result.content[0].text)

        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + self.token(str(uuid4()), f"{READ} {WRITE}")
            async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    await session.initialize()
                    workspace = (await answer(session, "get_workspace"))["workspace_id"]
                    await answer(session, "share_neighbor_roster", {"roster": roster, "expected_workspace": workspace})
                    card = {"role": role, "source": "HoYoLAB Planet Card", "observed_at": observed,
                            "facts": {"profile": {"level": 9}}}
                    await answer(session, "share_planet_observation", {"card": card, "expected_workspace": workspace})
                    failure = await answer(session, "report_collector_failure", {"planet": role, "reason": "sign_in_required",
                                                                                "expected_workspace": workspace})
                    self.assertEqual(failure["status"], "reported")
                    await answer(session, "record_neighbor_visit", {**role, "name": names[-1],
                        "visited_at": observed, "gift": "Sample Grain"})
                    args = {**role, "gifted_since": "2026-03-01T09:00:00Z"}
                    with patch("petit_mcp.catalogue.fetch", side_effect=public_data), \
                            patch("petit_mcp.catalogue.describe_items", return_value={}):
                        result = await answer(session, "plan_neighbor_gift_round", args)
                        limited = await answer(session, "plan_neighbor_gift_round", {**args, "limit": 2})
                        clock = {"game_server": "europe", "local_timezone": "America/Los_Angeles"}
                        with patch("petit_mcp.before_reset.datetime", wraps=datetime) as planner_time:
                            planner_time.now.return_value = datetime(2026, 3, 1, 10, 5, tzinfo=UTC)
                            timed = await answer(session, "plan_neighbor_gift_round", {**role, "clock": clock})
                            visit = await answer(session, "what_should_i_do_next", {**role, "gift_clock": clock})
                            ambiguous = await session.call_tool("plan_neighbor_gift_round", {**args, "clock": clock})
                            self.assertTrue(ambiguous.isError)

                        await answer(session, "record_bag_counts", {**role, "observed_at": "2026-03-01T04:00:00Z",
                                                                    "counts": {"forage.1": 2}})
                        stale_args = {**role, "gifted_since": "2026-03-01T11:00:00Z"}
                        stale = await answer(session, "what_should_i_do_next", stale_args)
                        api = await self.http.post("/mcp/v1/play-plan", json=stale_args)
                        self.assertEqual(api.status_code, 200, api.text)
                        self.assertEqual(api.json()["neighbor_round"], stale["neighbor_round"])
                        report = stale["neighbor_round"]
                        self.assertEqual(report["stock_status"], "counts_precede_round")
                        self.assertIn("predates", report["roster_action"])
                        self.assertEqual(report["refresh_warnings"]["planet_card"]["status"], "sign_in_required")

                        card["observed_at"] = datetime.now(UTC).isoformat()
                        await answer(session, "share_planet_observation", {"card": card, "expected_workspace": workspace})
                        recovered = await answer(session, "plan_neighbor_gift_round", args)
                        self.assertNotIn("refresh_warnings", recovered)

        self.assertEqual({stop["name"] for stop in result["suggestions"]}, set(names[:-1]))
        self.assertEqual([stop["name"] for stop in result["already_gifted_since"]], [names[-1]])
        self.assertEqual(datetime.fromisoformat(result["roster_observed_at"]), datetime.fromisoformat(observed))
        self.assertEqual(result["role"], role)
        self.assertEqual(result["unnamed_roster_rows"], 1)
        self.assertIn("current resident names", result["roster_action"])
        self.assertEqual(result["stock_status"], "needs_bag_counts")
        self.assertEqual(result["refresh_warnings"]["planet_card"]["status"], "sign_in_required")
        aster = result["suggestions"][0]
        self.assertNotIn("next_bond", aster)
        self.assertNotIn("next_bond", result["suggestions"][1])
        self.assertEqual(len(limited["suggestions"]), 2)
        self.assertEqual(limited["eligible_count"], len(names) - 1)
        self.assertEqual(timed["gift_reset"]["game_day_started_local"], "2026-02-28T21:00:00-08:00")
        self.assertEqual(datetime.fromisoformat(timed["gifted_since"]), datetime(2026, 3, 1, 5, tzinfo=UTC))
        self.assertEqual(timed["gift_reset"]["basis"], "published_server_schedule")
        self.assertEqual(timed["gift_reset"]["game_server"], "europe")
        self.assertEqual(visit["neighbor_round"]["gift_reset"], timed["gift_reset"])
        self.assertEqual(visit["neighbor_round"]["reported"], [names[-1]])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_cooked_gift_ingredients_are_reserved_in_the_hosted_visit(self):
        await CommunityJournal(self.settings).prepare()
        fixture = CookedGiftBudgetCatalogue()
        authenticated = self.token(str(uuid4()), f"{READ} {WRITE}")
        role = fixture.role

        async def answer(session, name, args=None):
            result = await session.call_tool(name, args or {})
            self.assertFalse(result.isError, result.content)
            return result.structuredContent or json.loads(result.content[0].text)

        async with self.running():
            self.http.headers["Authorization"] = "Bearer " + authenticated
            async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    initialized = await session.initialize()
                    self.assertIn("future_counts", initialized.instructions)
                    workspace = (await answer(session, "get_workspace"))["workspace_id"]
                    await answer(session, "share_neighbor_roster", {"expected_workspace": workspace, "roster": {
                        "role": role, "observed_at": fixture.stamp, "names": fixture.names}})
                    await answer(session, "share_home_shop", {"expected_workspace": workspace, "shop": {"label": "orchard",
                        "kind": "shop", "source": "Starmigo", "observed_at": fixture.stamp, "facts": fixture.facts}})
                    await answer(session, "record_recipe_book", {"entries": [fixture.learned]})
                    await answer(session, "record_bag_counts", {**role, "counts": {"crop.8": 7}, "observed_at": fixture.stamp})
                    options = {**role, "shop_label": "orchard", "home_only": True, "pack_round_gifts": True,
                               "gifted_since": fixture.stamp, "crafts_before_sale": {"bread": 1}}
                    async def with_footprints(path, **params):
                        if path == "/datasets/daily-tasks":
                            return {"status": "ok", "source": "fixture", "data": {"sections": [
                                {"id": "footprints", "rows": [{"task": "Gifts", "goal": "Give gifts to Neighbors"}]}]}}
                        return await fixture.fetch(path, **params)

                    with patch("petit_mcp.catalogue.fetch", side_effect=with_footprints):
                        plan = await answer(session, "what_should_i_do_next", options)
                        native = await self.http.post("/mcp/v1/play-plan", json=options)
                        self.assertEqual(native.status_code, 200, native.text)
                        self.assertEqual(native.json()["neighbor_round"], plan["neighbor_round"])
                        self.assertEqual(native.json()["recorded_harvest"], plan["recorded_harvest"])
                        clocked = {**options, "gifted_since": None, "gift_clock": {"game_server": "europe"},
                                   "checklist": {"source": "screenshot", "observed_at": "2026-03-01T04:55:00Z",
                                                 "tasks": [{"board": "footprints", "title": "Gifts", "done": False}]}}
                        with (patch("petit_mcp.before_reset.datetime", wraps=datetime) as reset,
                              patch("petit_mcp.daily_tasks.datetime", wraps=datetime) as tasks):
                            reset.now.return_value = tasks.now.return_value = datetime(2026, 3, 1, 10, 5, tzinfo=UTC)
                            check = await answer(session, "what_should_i_do_next", clocked)
                            self.assertEqual(check["daily_plan"]["recheck_indices"], [0])
                            self.assertEqual(check["daily_plan"]["activities"], [])
                            clocked["checklist"]["tasks"][0]["confirmed_at"] = fixture.stamp
                            confirmed = await answer(session, "what_should_i_do_next", clocked)
                            self.assertEqual(confirmed["daily_plan"]["activities"][0]["action"], "Give gifts to Neighbors")
                            self.assertEqual(confirmed["recorded_harvest"], plan["recorded_harvest"])
                            self.assertEqual(confirmed["neighbor_round"]["packing_list"], plan["neighbor_round"]["packing_list"])
                        await answer(session, "record_neighbor_visit", {**role, "name": "Guest", "gift": "Wheat",
                            "visited_at": "2026-03-01T10:01:00Z"})
                        stale = await answer(session, "what_should_i_do_next", options)
                        future = datetime.now(UTC) + timedelta(seconds=90)
                        await answer(session, "record_bag_counts", {
                            **role, "counts": {"crop.8": 7}, "observed_at": future.isoformat(),
                        })
                        preview = await answer(session, "plan_neighbor_gift_round", {**role, "gifted_since": fixture.stamp})
                        waiting = await answer(session, "what_should_i_do_next", options)
                        self.assertEqual(preview["packing_list"], [])
                        self.assertEqual(waiting["neighbor_round"]["packing_list"], [])
                        self.assertEqual(preview["future_counts"], waiting["neighbor_round"]["future_counts"])
                        self.assertEqual(preview["future_counts"][0]["item_id"], "crop.8")
                        self.assertEqual(waiting["recorded_harvest"]["future_counts"], preview["future_counts"])
                        self.assertEqual(waiting["recorded_harvest"]["status"], "check_recipe_before_sale")
                        self.assertNotIn("sale", waiting["recorded_harvest"])
                        single = await answer(session, "plan_neighbor_gift_from_journal", {**role, "slug": "aster"})
                        week = await answer(session, "plan_resident_birthdays", {**role, "starting": "2026-03-01"})
                        sale = await answer(session, "plan_recorded_harvest_sale", {**role, "label": "orchard", "home_only": True})
                        for result in (single, week, sale):
                            self.assertEqual(result["future_counts"], preview["future_counts"])
                        self.assertIsNone(single["suggestion"])
                        self.assertEqual(week["packing_list"], [])
                        self.assertEqual(sale["stacks"], [])
                        self.assertNotIn("sale", sale)

        round_plan = plan["neighbor_round"]
        sale = plan["recorded_harvest"]
        self.assertEqual(round_plan["cooking_ingredients_reserved"], {"crop.8": 2})
        self.assertEqual(round_plan["gift_stops"][1]["cooking_gift"]["id"], "recipe.1")
        self.assertEqual(sale["sale"]["home"]["total_proceeds"], 10)
        self.assertEqual(sale["keep_breakdown"]["crop.8"]["gift_recipients"], ["Aster", "Brook"])
        self.assertNotIn("cooking_gift", stale["neighbor_round"]["gift_stops"][1])
        self.assertNotIn("cooking_ingredients_reserved", stale["neighbor_round"])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_later_dated_gifts_wait_for_their_time(self):
        journal = CommunityJournal(self.settings)
        await journal.prepare()
        player, role = str(uuid4()), {"uid": "42", "server": "test"}
        round_start, now = (datetime(2026, 3, 2, hour, tzinfo=UTC) for hour in (8, 12))
        for name, stamp, gift in (("Aster", now - timedelta(hours=1), "crop.8"), ("Aster", now + timedelta(hours=1), "crop.9"),
                                  ("Brook", now + timedelta(hours=1), "crop.8")):
            await journal.record_visit(player, Visit(**role, name=name, visited_at=stamp, gift=gift))
        await journal.record_day_gift(player, DayGift(**role, name="Cove", gift="crop.8", gifted_on=date(2026, 3, 3), time_zone="UTC"))

        early = await journal.gifted_neighbors_since(player, **role, since=round_start, at=now)
        self.assertEqual({name: datetime.fromisoformat(at) for name, at in early.items()}, {"aster": now - timedelta(hours=1)})
        history = await journal.latest_neighbor_gifts(player, **role, at=now)
        self.assertEqual({name: row["gift"] for name, row in history.items()}, {"aster": "crop.8"})
        visits = await journal.latest_visits(player, **role, at=now)
        self.assertEqual([(row["name"], row["gift"]) for row in visits], [("Aster", "crop.8")])
        arrived = await journal.gifted_neighbors_since(player, **role, since=round_start, at=now + timedelta(days=1))
        self.assertEqual(set(arrived), {"aster", "brook", "cove"})

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_date_only_gifts_follow_the_player_plan_and_workspace_lifecycle(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer = self.token(player, "planet.read planet.write")
        other = self.token(str(uuid4()), "planet.read planet.write")
        role = {"uid": "42", "server": "test"}
        key = {**role, "name": "Vale", "gifted_on": "2026-03-08", "time_zone": "America/New_York"}
        report = {**key, "gift": "forage.1", "gift_source": "screenshot", "note": "From gift history"}
        chat = {**role, "name": "Vale", "visited_at": "2026-03-09T08:00:00Z"}

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return json.loads(result["content"][0]["text"])

        async with self.running():
            reader = self.token(player, "planet.read")
            self.assertTrue((await self.call(reader, "record_neighbor_visit", report))["isError"])
            self.assertTrue((await self.call(writer, "record_neighbor_visit", {**report, "visited_at": chat["visited_at"]}))["isError"])
            saved = await answer(writer, "record_neighbor_visit", report)
            self.assertEqual((saved["gifted_on"], saved["time_zone"], saved["precision"], saved["source"]),
                             (key["gifted_on"], key["time_zone"], "day", "screenshot"))
            self.assertNotIn("visited_at", saved)
            await answer(writer, "record_neighbor_visit", chat)
            await answer(other, "record_neighbor_visit", {**report, "gift": "forage.2", "note": "Other player"})
            page = {"entry_id": str(uuid4()), "title": "Tea", "player_text": "Vale liked the pears", "planet": role}
            await answer(writer, "remember_journal_page", page)
            await answer(other, "remember_journal_page", {**page, "player_text": "Vale from someone else"})

            reader = self.token(player, "planet.read")
            history = await answer(reader, "list_neighbor_visits", {**role, "name": "vale"})
            self.assertEqual([row["player_text"] for row in history["journal_pages"]["newest"]], ["Vale liked the pears"])
            self.assertIsNone(history["visits"][0]["gift"])
            self.assertEqual(history["gift_days"][0]["note"], report["note"])
            self.assertEqual((await answer(other, "list_neighbor_visits", role))["gift_days"][0]["gift"], "forage.2")
            self.assertNotIn("gift_days", await answer(reader, "list_neighbor_visits", {**role, "uid": "43"}))

            overlap = "2026-03-08T06:00:00Z"
            start = "2026-03-08T05:00:00Z"
            round_args = {**role, "candidates": ["Vale"], "gifted_since": overlap}
            uncertain = await answer(reader, "plan_neighbor_round", round_args)
            self.assertTrue(uncertain["suggestions"][0]["gift_timing_uncertain"]["cutoff_uncertain"])
            definite = await answer(reader, "plan_neighbor_round", {**round_args, "gifted_since": start})
            self.assertEqual(definite["already_gifted_since"][0]["precision"], "day")
            self.assertNotIn("last_reported_gift_at", definite["already_gifted_since"][0])

            counts = {**role, "counts": {"forage.1": 8, "forage.2": 4}}
            await answer(writer, "record_bag_counts", {**counts, "observed_at": overlap})
            bag = await answer(reader, "list_ingredient_counts", role)
            self.assertTrue(bag["counts"][0]["recount"]["order_uncertain"])
            self.assertNotIn("gifted_at", bag["counts"][0]["recount"])
            await answer(writer, "record_bag_counts", {**counts, "observed_at": "2026-03-09T04:00:00Z"})
            neighbor = {"id": "neighbor.1", "slug": "vale", "kind": "neighbor", "name": {"eng": "Vale"},
                        "lovedGifts": [{"id": "forage.1"}, {"id": "forage.2"}],
                        "birthday": {"value": {"month": 3, "day": 8}}}
            roster = {"role": role, "observed_at": start, "names": ["Vale"], "unnamed_rows": 0}
            workspace = await answer(reader, "get_workspace")
            await answer(writer, "share_neighbor_roster", {"roster": roster, "expected_workspace": workspace["workspace_id"]})
            await answer(writer, "save_goal", {"id": "make-tea", "title": "Make tea", "crafts": {"fixture-tea": 1}})
            recipe = {"kind": "recipe", "id": "recipe.1", "name": {"eng": "Fixture Tea"}, "dish": {"slots": [
                {"label": "Fruit", "qty": 1, "options": [{"fits": [{"id": "forage.2"}]}]}]}}
            fixture = {"status": "ok", "source": "fixture", "observed_at": start, "data": neighbor}
            with patch("petit_mcp.catalogue.detail", side_effect=lambda kind, *_: {
                        **fixture, "data": recipe if kind == "recipe" else neighbor}), \
                    patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {**fixture, "data": [neighbor]}), \
                    patch("petit_mcp.catalogue.describe_items", return_value={}):
                plan = await answer(reader, "plan_neighbor_gift_from_journal", {**role, "slug": "vale", "keep_in_bag": {"forage.2": 2}})
                self.assertEqual(plan["last_reported_gift"]["gifted_on"], key["gifted_on"])
                options = plan["gift_options"]
                self.assertEqual(options["surplus_first"]["id"], "forage.1")
                self.assertEqual((options["variety_first"]["id"], options["variety_first"]["usable_quantity"]), ("forage.2", 2))
                packed = await answer(reader, "plan_neighbor_gift_round", {**round_args, "keep_in_bag": {"forage.2": 2}})
                self.assertEqual(packed["suggestions"][0]["gift_options"]["variety_first"]["id"], "forage.2")
                self.assertEqual(packed["suggestions"][0]["gift_if_needed"]["id"], "forage.1")
                self.assertNotIn("gift", packed["suggestions"][0])
                self.assertEqual(packed["packing_list"], [])
                budgeted = await answer(reader, "plan_neighbor_gift_round", {**round_args, "goal_ids": ["make-tea"],
                                                                           "keep_in_bag": {"forage.2": 2}})
                self.assertEqual(budgeted["reserved_counts"], {"forage.2": 3})
                session = {**role, "birthdays_on": key["gifted_on"], "gifted_since": overlap}
                birthday = await answer(reader, "what_should_i_do_next", session)
                self.assertTrue(birthday["birthday_plan"]["suggestions"][0]["gift_timing_uncertain"]["cutoff_uncertain"])
                self.assertEqual(birthday["birthday_plan"]["packing_list"], [])
                combined = await answer(reader, "what_should_i_do_next", {**session, "pack_round_gifts": True})
                round_plan = combined["neighbor_round"]
                self.assertEqual(round_plan["packing_list"], [])
                self.assertEqual(round_plan["gift_stops"][0]["gift_status"], "check_prior_gift")
                self.assertIn("gift_if_needed", round_plan["gift_stops"][0])
                response = await self.http.post("/mcp/v1/play-plan", headers={"Authorization": "Bearer " + reader},
                                                json={**session, "pack_round_gifts": True})
                self.assertEqual(response.status_code, 200, response.text)
                self.assertEqual(response.json()["neighbor_round"], round_plan)
                completed = await answer(reader, "what_should_i_do_next", {**session, "gifted_since": start})
                birthday_gift, = completed["birthday_plan"]["already_visited"]
                self.assertEqual(birthday_gift["gifted_on"], key["gifted_on"])
                self.assertNotIn("visited_at", birthday_gift)

            review = await answer(reader, "get_workspace", {"include_data_summary": True})
            self.assertEqual(review["counts"]["neighbor_gift_days"], 1)
            self.assertTrue((await self.call(reader, "forget_neighbor_visit", key))["isError"])
            await answer(writer, "record_neighbor_visit", {**report, "name": "VALE", "note": "Corrected note"})
            confirm = {"expected_workspace": review["workspace_id"], "reviewed_revision": review["revision"]}
            self.assertEqual((await answer(writer, "clear_workspace_data", confirm))["status"], "workspace_changed")
            exported = await answer(reader, "export_workspace_data")
            entry, = exported["records"]["neighbor_gift_days"]
            self.assertEqual((entry["note"], entry["gifted_on"], entry["source"]), ("Corrected note", key["gifted_on"], "screenshot"))
            self.assertTrue((await answer(writer, "forget_neighbor_visit", key))["removed"])
            self.assertEqual(len((await answer(reader, "list_neighbor_visits", role))["visits"]), 1)
            await answer(writer, "record_neighbor_visit", report)
            current = await answer(reader, "get_workspace", {"include_data_summary": True})
            cleared = await answer(writer, "clear_workspace_data", {**confirm, "reviewed_revision": current["revision"]})
            self.assertEqual(cleared["removed"]["neighbor_gift_days"], 1)
            self.assertNotIn("gift_days", await answer(reader, "list_neighbor_visits", role))
            self.assertEqual((await answer(other, "list_neighbor_visits", role))["gift_days"][0]["note"], "Other player")

    @unittest.skipUnless(os.environ.get("PETIT_TEST_RECOVERY_PHASE"), "requires the isolated database recovery exercise")
    async def test_workspace_recovery(self):
        phase = os.environ["PETIT_TEST_RECOVERY_PHASE"]
        self.assertIn(phase, ("capture", "restore"))
        manifest = Path(os.environ["PETIT_TEST_RECOVERY_MANIFEST"])
        await CommunityJournal(self.settings).prepare()

        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return json.loads(result["content"][0]["text"])

        role = {"uid": "42", "server": "test"}
        page = {"entry_id": "36c73156-0430-4222-86f0-caf63376a6fa", "planet": role}
        revisions = {}
        async with self.running():
            for player, goal, quantity in (("recovery-alice", "Go fishing", 0), ("recovery-bob", "Cook soup", 7)):
                reader = self.token(player, READ)
                writer = self.token(player, f"{READ} {WRITE}")
                page_key = {"entry_id": "bc8286c4-e255-442e-83c3-d188f5554ce2", "planet": role}
                removed_page = {**page_key, "player_text": goal,
                    "image_base64": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="}
                gift_day = {**role, "name": "Vale", "gifted_on": "2026-03-01", "time_zone": "Europe/Berlin",
                            "gift": "forage.1" if quantity else "forage.2", "note": goal}
                originals = [PAGE_PNG, GREEN_PAGE_PNG] if quantity == 0 else [GREEN_PAGE_PNG, PAGE_PNG]
                if phase == "capture":
                    saved = await answer(writer, "remember_journal_page", removed_page)
                    self.assertEqual((await answer(writer, "undo_journal_save", {**page_key,
                        "undo_id": saved["undo_id"], "expected_saved_at": saved["recorded_at"]}))["status"], "removed")
                    await answer(writer, "remember_journal_page",
                                 {**page, "player_text": goal, "pictures_base64": originals})
                    await answer(writer, "save_goal", {"id": "evening", "title": goal})
                    await answer(writer, "record_bag_counts", {**role, "counts": {"crop.1": quantity},
                        "source": "screenshot", "observed_at": "2026-03-01T10:00:00Z"})
                    await answer(writer, "watch_crop_price", {"label": "garden", "crop": "Wheat", "minimum_unit_bid": quantity + 1})
                    await answer(writer, "record_neighbor_visit", {**role, "name": "Vale",
                        "visited_at": "2026-03-01T10:00:00Z", "note": goal})
                    await answer(writer, "record_neighbor_visit", {**gift_day, "gift_source": "screenshot"})
                    await answer(writer, "record_collection_entry", {**role, "entry_id": "creature.1",
                        "name": "Pond fish", "state": "wanted", "category": "creatures", "note": goal})
                    await answer(writer, "record_recipe_book", {"entries": [{**role, "recipe_id": "recipe.1",
                        "name": "Sample Soup", "mark": "learned" if quantity else "locked",
                        "observed_at": "2026-03-01T10:00:00Z"}]})
                    await answer(writer, "update_play_preferences", {"preferences": {"default_minutes": quantity + 10}})
                    workspace = (await answer(reader, "get_workspace"))["workspace_id"]
                    await answer(writer, "share_neighbor_roster", {"expected_workspace": workspace,
                        "roster": {"role": role, "observed_at": "2026-03-01T10:00:00Z", "names": [player + "-neighbor"]}})
                    await answer(writer, "share_home_shop", {"expected_workspace": workspace, "shop": {
                        "source": "Starmigo", "kind": "shop", "label": "garden",
                        "observed_at": "2026-03-01T10:00:00Z", "facts": {"goods": []}}})
                    await answer(writer, "share_planet_observation", {"card": {
                        "role": role, "source": "HoYoLAB Planet Card", "observed_at": "2026-03-01T10:00:00Z",
                        "facts": {"profile": {"level": quantity + 1}}}})
                    await answer(writer, "share_crop_board", {"expected_workspace": workspace, "board": {
                        "label": "garden", "home_observed_at": "2026-03-01T10:00:00Z",
                        "board_observed_at": "2026-03-01T10:01:00Z", "listings": [{"visit_code": player}]}})
                    await answer(writer, "share_seed_board", {"expected_workspace": workspace, "board": {
                        "label": "garden", "board_observed_at": "2026-03-01T10:02:00Z",
                        "listings": [{"name": "Wheat Seeds", "visit_code": player + "-seeds"}]}})
                self.assertEqual((await answer(writer, "remember_journal_page", removed_page))["status"], "taken_back")
                self.assertEqual((await answer(reader, "search_journal_pages", page_key))["pages"], [])
                self.assertTrue((await self.call(reader, "open_journal_picture", page_key))["isError"])
                exported = await answer(reader, "export_workspace_data")
                records = exported["records"]
                saved_page, = records["journal_pages"]
                self.assertEqual(saved_page["player_text"], goal)
                self.assertEqual([picture["number"] for picture in saved_page["pictures"]], [1, 2])
                for number, original in enumerate(originals, 1):
                    image = await self.call(reader, "open_journal_picture", {**page, "picture_number": number})
                    self.assertFalse(image["isError"], image["content"])
                    self.assertEqual(image["content"][0]["data"], original)
                self.assertEqual([r["title"] for r in records["goals"]], [goal])
                self.assertEqual([r["quantity"] for r in records["ingredient_counts"]], [quantity])
                self.assertEqual(records["ingredient_counts"][0]["source"], "screenshot")
                self.assertEqual(records["collection_entries"][0]["note"], goal)
                self.assertEqual([row["mark"] for row in records["recipe_book_entries"]], ["learned" if quantity else "locked"])
                self.assertEqual(records["recipe_book_entries"], (await answer(reader, "list_recipe_book", role))["entries"])
                self.assertEqual([row["note"] for row in records["neighbor_visits"]], [goal])
                self.assertEqual(records["neighbor_gift_days"], [{**gift_day, "source": "screenshot"}])
                self.assertEqual(records["neighbor_rosters"][0]["names"], [player + "-neighbor"])
                roster_plan = await answer(reader, "plan_neighbor_round", role)
                self.assertEqual([r["name"] for r in roster_plan["suggestions"]], [player + "-neighbor"])
                itinerary = await answer(reader, "plan_neighbor_round", {**role, "candidates": ["Vale", "Rue"]})
                self.assertEqual([row["name"] for row in itinerary["suggestions"]], ["Rue", "Vale"])
                self.assertEqual(itinerary["suggestions"][1]["last_reported_visit"]["note"], goal)
                self.assertEqual(records["play_preferences"]["default_minutes"], quantity + 10)
                self.assertEqual(records["home_shop_readings"][0]["label"], "garden")
                self.assertEqual(records["crop_boards"][0]["listings"][0]["visit_code"], player)
                self.assertEqual(records["seed_boards"][0]["listings"][0]["visit_code"], player + "-seeds")
                self.assertEqual(records["crop_watches"], [{"label": "garden", "crop": "Wheat", "minimum_unit_bid": quantity + 1}])
                self.assertEqual((await answer(reader, "list_crop_watches"))["watches"][0]["minimum_unit_bid"], quantity + 1)
                self.assertEqual(records["shared_planet_observations"][0]["facts"]["profile"]["level"], quantity + 1)
                revisions[player] = exported["revision"]

        if phase == "capture":
            with manifest.open("x", encoding="utf-8") as file:
                json.dump(revisions, file)
        else:
            self.assertEqual(revisions, json.loads(manifest.read_text(encoding="utf-8")))

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_export_and_clear_only_the_reviewed_workspace_data(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        alice, bob = (self.token(p, f"{READ} {WRITE}") for p in (player, str(uuid4())))
        reader = self.token(player, READ)
        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            data = json.loads(result["content"][0]["text"])
            if name in {"record_collection_entry", "set_collection_state", "record_collection_page",
                        "add_collection_names", "forget_collection_entry"}:
                self.assertEqual(result["structuredContent"], data, name)
            return data
        role = {"uid": "42", "server": "test"}
        card = {"role": role, "source": "HoYoLAB Planet Card", "observed_at": "2026-03-01T10:00:00Z",
                "facts": {"profile": {"level": 7}}}
        async with self.running():
            try:
                garden = {"id": "garden", "title": "My garden", "note": "Near the mill", "bookmark": "Choose a lamp"}
                await asyncio.gather(answer(alice, "save_goal", garden),
                                     answer(bob, "save_goal", {"id": "garden", "title": "Other garden"}))
                result = await answer(reader, "list_goals", {"query": "lamp"})
                self.assertEqual(result["query"], "lamp")
                marked, = result["goals"]
                await answer(alice, "save_goal", garden)
                await answer(alice, "share_planet_observation", {"card": card})
                captured = {**role, "source": "screenshot", "observed_at": card["observed_at"], "counts": {"crop.1": 8}}
                await answer(alice, "record_bag_counts", captured)
                await answer(bob, "record_bag_counts", captured)
                await answer(alice, "record_ingredient_count", {**role, "item_id": "crop.1", "quantity": 0, "observed_at": card["observed_at"]})
                replay = await answer(alice, "record_bag_counts", captured)
                self.assertEqual(replay["same_time_counts_preserved"], ["crop.1"])
                for who, quantity, evidence in ((reader, 0, "player_report"), (bob, 8, "screenshot")):
                    row, = (await answer(who, "list_ingredient_counts", role))["counts"]
                    self.assertEqual((row["quantity"], row["source"]), (quantity, evidence))
                visit = {**role, "name": "Vale", "visited_at": "2026-03-01T10:00:00Z"}
                self.assertTrue((await self.call(reader, "record_neighbor_visit", visit))["isError"])
                await answer(alice, "record_neighbor_visit", {**visit, "gift": "Tea"})
                await answer(alice, "record_neighbor_visit", {**visit, "name": "VALE", "gift": "Soup"})
                await answer(bob, "record_neighbor_visit", {**visit, "gift": "Flower"})
                self.assertTrue((await self.call(reader, "forget_neighbor_visit", visit))["isError"])
                self.assertEqual([r["gift"] for r in (await answer(reader, "list_neighbor_visits",
                    {**role, "name": "vale"}))["visits"]], ["Soup"])
                entry = {**role, "entry_id": "local.pond-fish", "name": "Pond fish", "state": "wanted", "category": "creatures"}
                self.assertTrue((await self.call(reader, "record_collection_entry", entry))["isError"])
                await answer(alice, "record_collection_entry", {**entry, "note": "Try my pond", "observed_at": "2026-03-02T10:00:00Z"})
                change = {**role, "entry_id": entry["entry_id"], "state": "discovered", "observed_at": "2026-03-02T11:00:00Z"}
                self.assertTrue((await self.call(reader, "set_collection_state", change))["isError"])
                self.assertEqual((await answer(bob, "set_collection_state", change))["status"], "missing_or_newer")
                self.assertEqual((await answer(alice, "set_collection_state", change))["status"], "recorded")
                correction = {**change, "state": "wanted", "observed_at": "2026-03-02T10:30:00Z"}
                self.assertEqual((await answer(alice, "set_collection_state", correction))["status"], "missing_or_newer")
                saved, = (await answer(reader, "list_collection_entries", {**role, "state": "discovered"}))["entries"]
                self.assertEqual((saved["name"], saved["category"], saved["note"]), ("Pond fish", "creatures", "Try my pond"))
                await answer(alice, "set_collection_state", {**correction, "observed_at": "2026-03-02T12:00:00Z"})
                patch_prefs = {"preferences": {"default_minutes": 15, "collection_focus": "least_complete"}}
                self.assertTrue((await self.call(reader, "update_play_preferences", patch_prefs))["isError"])
                await answer(alice, "update_play_preferences", patch_prefs)
                await answer(alice, "update_play_preferences", {"preferences": {"default_minutes": None}})
                self.assertEqual((await answer(reader, "get_play_preferences"))["preferences"], {"collection_focus": "least_complete"})
                await answer(alice, "update_play_preferences", {"preferences": {"default_minutes": 20}})
                self.assertEqual((await answer(bob, "get_play_preferences"))["preferences"], {})
                await answer(bob, "record_collection_entry", {**entry, "state": "discovered", "note": "Found at dusk"})
                plan = await answer(reader, "what_should_i_do_next", role)
                self.assertEqual(plan["session_plan"]["available_minutes"], 20)
                self.assertFalse(plan["write_allowed"])
                self.assertTrue((await answer(alice, "what_should_i_do_next", role))["write_allowed"])
                self.assertEqual(plan["bookmark_offer"]["bookmark"], "Choose a lamp")
                self.assertEqual(plan["bookmark_offer"]["note"], "Near the mill")
                self.assertTrue(plan["bookmark_offer"]["needs_time"])
                self.assertIsNone((await answer(bob, "what_should_i_do_next")).get("bookmark_offer"))
                timed = await answer(reader, "what_should_i_do_next", {"visit_estimates": {"garden": 7}})
                self.assertIsNone(timed.get("bookmark_offer"))
                self.assertEqual(timed["session_plan"]["ordered_goal_ids"], ["garden"])
                self.assertEqual(timed["session_plan"]["remaining_minutes"], 13)
                chosen = await answer(reader, "what_should_i_do_next", {"first_goal_id": "garden"})
                self.assertEqual(chosen["first_choice"], {"goal_id": "garden", "title": "My garden", "status": "needs_estimate",
                    "note": "Near the mill", "bookmark": "Choose a lamp", "bookmarked_at": plan["bookmark_offer"]["bookmarked_at"]})
                other_choice = await answer(bob, "what_should_i_do_next", {"first_goal_id": "garden"})
                self.assertEqual(other_choice["first_choice"], {"goal_id": "garden", "title": "Other garden", "status": "scheduled"})
                restored = await answer(reader, "what_should_i_do_next", {})
                self.assertEqual(restored["session_plan"]["goals_without_estimates"], plan["session_plan"]["goals_without_estimates"])
                self.assertEqual(restored["visit_estimates"], {})
                skipped = await answer(reader, "what_should_i_do_next", {"skip_goal_ids": ["garden"]})
                self.assertEqual(skipped["skipped_goals"], [{"goal_id": "garden", "title": "My garden"}])
                self.assertEqual(skipped["session_plan"]["goals_without_estimates"], [])
                self.assertEqual(plan["skipped_goals"], [])
                other = await answer(bob, "what_should_i_do_next", {"skip_goal_ids": ["garden"]})
                self.assertEqual(other["skipped_goals"], [{"goal_id": "garden", "title": "Other garden"}])
                self.assertIsNone(other["session_plan"])
                self.assertIsNone((await answer(bob, "what_should_i_do_next"))["session_plan"])
                self.assertEqual((await answer(reader, "what_should_i_do_next", {"minutes": 5}))["session_settings"]["minutes_source"], "session")
                self.assertEqual(next(row["note"] for row in plan["recommendations"] if "entry_id" in row), "Try my pond")
                pond = {"id": "critter.8", "name": "Pond fish", "kind": "critter", "habitat": "Lowlake",
                        "spawn": [{"hours": [[6, 18]]}]}
                with patch("petit_mcp.catalogue.current_season", return_value=None), \
                        patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": [pond]}):
                    hint = await answer(reader, "narrow_creature_sighting", {"habitat": "Lowlake", "planet_hour": 14})
                    self.assertEqual(hint["matching"], 1)
                    self.assertEqual(hint["bookmark"], "hint lowlake 14")
                    self.assertNotIn("Pond fish", str(hint))
                with patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": [pond]},
                                                                    {"status": "ok", "data": []}]) as public_lookup:
                    result = await self.call(reader, "plan_creature_outing", {**role, "planet_hour": 14, "query": "my pond"})
                    outing = result["structuredContent"]
                    self.assertEqual(outing["query"], "my pond")
                    self.assertEqual(outing["role"], role)
                    self.assertEqual(outing["offset"], 0)
                    self.assertEqual(outing["targets"][0]["player_note"], "Try my pond")
                    self.assertEqual(outing["targets"][0]["fit"], "matches")
                    self.assertEqual((await answer(bob, "plan_creature_outing", role))["targets"], [])
                    other = await answer(bob, "what_should_i_do_next", {**role, "creature_outing": {"query": "my pond"}})
                    self.assertEqual(other["outing_plan"]["report"]["query"], "my pond")
                    self.assertFalse(other["outing_plan"].get("field_notes"))
                    self.assertEqual(other["outing_plan"]["journal_entries"], [])
                    self.assertEqual([call.args for call in public_lookup.await_args_list], [("/critter",), ("/islet",)])
                await answer(alice, "record_collection_entry", {**role, "state": "wanted", "category": "creatures",
                             "name": "Koi", "entry_id": "critter.41001"})
                catalogue_rows = {"/critter": [{"id": "critter.41001", "kind": "critter",
                                                  "spawn": [{"weather": ["rain"]}]}],
                                  "/islet": [{"id": "islet.lake", "kind": "islet", "name": "Lake",
                                              "creatures": [{"id": "critter.41001"}]}]}
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {"status": "ok", "data": catalogue_rows[path]}):
                    outing = await answer(reader, "plan_creature_outing", role)
                    self.assertEqual(outing["islet_stops"]["stops"][0]["targets"], ["critter.41001"])
                    dry = await answer(reader, "plan_creature_outing", {**role, "weather": "dry"})
                    self.assertEqual(dry["islet_stops"]["stops"], [])
                    dry_plan = await answer(reader, "what_should_i_do_next", {**role, "creature_outing": {"weather": "dry"}})
                    self.assertEqual(dry_plan["outing_plan"]["outside"], ["Koi"])
                    self.assertEqual((await answer(bob, "plan_creature_outing", role))["islet_stops"]["stops"], [])
                await answer(alice, "forget_collection_entry", {**role, "entry_id": "critter.41001"})
                example_shop = {"source": "Starmigo", "kind": "shop", "label": "garden",
                                "observed_at": "2026-03-01T10:00:00Z", "facts": {"goods": []}}
                my_workspace = (await answer(alice, "get_workspace"))["workspace_id"]
                await answer(alice, "share_home_shop", {"shop": example_shop, "expected_workspace": my_workspace})
                await answer(alice, "share_seed_board", {"expected_workspace": my_workspace, "board": {
                    "label": "garden", "board_observed_at": example_shop["observed_at"], "listings": [{"visit_code": "Garden"}]}})
                export = await answer(reader, "export_workspace_data")
                self.assertEqual(export["format"], "petit-workspace-v1")
                self.assertEqual(export["counts"], {"goals": 1, "shared_planet_observations": 1, "undoable_deletions": 1,
                                                    "ingredient_counts": 1, "home_shop_readings": 1, "collection_entries": 1, "recipe_book_entries": 0, "museum_donations": 0, "cooking_reports": 0,
                                                    "play_preferences": 2, "crop_boards": 0, "seed_boards": 1,
                                                    "neighbor_visits": 1, "crop_watches": 0, "neighbor_rosters": 0})
                self.assertEqual(export["records"]["play_preferences"], {"default_minutes": 20, "collection_focus": "least_complete"})
                self.assertEqual(export["records"]["collection_entries"][0]["note"], "Try my pond")
                self.assertEqual(export["records"]["home_shop_readings"][0]["facts"], {"goods": []})
                for key in ("home_shop_readings", "shared_planet_observations"):
                    self.assertIsNotNone(export["records"][key][0]["first_received_at"])
                self.assertEqual(export["records"]["goals"][0]["title"], "My garden")
                self.assertEqual(export["records"]["goals"][0]["note"], "Near the mill")
                self.assertEqual(export["records"]["goals"][0]["bookmark"], "Choose a lamp")
                self.assertEqual(export["records"]["goals"][0]["bookmarked_at"], marked["bookmarked_at"])
                self.assertEqual(export["records"]["shared_planet_observations"][0]["facts"], card["facts"])
                self.assertEqual(export["records"]["ingredient_counts"][0]["quantity"], 0)
                confirm = {"expected_workspace": export["workspace_id"], "reviewed_revision": export["revision"]}
                self.assertTrue((await self.call(reader, "clear_workspace_data", confirm))["isError"])
                self.assertTrue((await self.call(bob, "clear_workspace_data", confirm))["isError"])
                page = {**role, "state": "discovered", "category": "creatures", "observed_at": "2026-03-01T10:00:00Z",
                        "entries": {"local.pond-fish": "Pond fish", "local.river-fish": "River fish"}}
                self.assertTrue((await self.call(reader, "record_collection_page", page))["isError"])
                receipt = await answer(alice, "record_collection_page", page)
                self.assertEqual(receipt["recorded"], ["local.river-fish"])
                self.assertEqual(receipt["newer_entries_preserved"], ["local.pond-fish"])
                await answer(alice, "record_collection_page", {**page, "observed_at": "2026-03-03T10:00:00Z"})
                names = {**role, "state": "wanted", "category": "creatures", "names": ["Pond fish", "Moth", "MOTH"]}
                self.assertTrue((await self.call(reader, "add_collection_names", names))["isError"])
                receipts = await asyncio.gather(*(answer(alice, "add_collection_names", names) for _ in range(2)))
                added = {key: title for result in receipts for key, title in result["added"].items()}
                self.assertEqual(list(added.values()), ["Moth"])
                self.assertTrue(all("Pond fish" in r["existing_names_unchanged"] for r in receipts))
                await answer(alice, "forget_collection_entry", {**role, "entry_id": next(iter(added))})
                rows = (await answer(reader, "list_collection_entries", {**role, "state": "discovered"}))["entries"]
                self.assertEqual({row["entry_id"]: row["note"] for row in rows},
                                 {"local.pond-fish": "Try my pond", "local.river-fish": ""})
                search = {**role, "query": "MY POND", "state": "discovered", "limit": 1}
                found = await answer(reader, "list_collection_entries", search)
                self.assertEqual(found["query"], "MY POND")
                self.assertEqual([row["name"] for row in found["entries"]], ["Pond fish"])
                self.assertEqual((await answer(bob, "list_collection_entries", search))["entries"], [])
                other_rows = (await answer(bob, "list_collection_entries", role))["entries"]
                self.assertEqual([row["note"] for row in other_rows], ["Found at dusk"])
                await answer(alice, "forget_collection_entry", {**role, "entry_id": "local.river-fish"})
                await answer(alice, "edit_goal", {"id": "garden", "changes": {"note": "Near the pier"}})
                self.assertEqual((await answer(alice, "clear_workspace_data", confirm))["status"], "workspace_changed")
                summary = await answer(reader, "get_workspace", {"include_data_summary": True})
                self.assertNotIn("records", summary)
                self.assertEqual(summary["counts"], {**export["counts"], "undoable_deletions": 3})
                confirm["reviewed_revision"] = summary["revision"]
                cleared = await answer(alice, "clear_workspace_data", confirm)
                self.assertEqual(cleared["removed"], summary["counts"])
                self.assertFalse(any((await answer(alice, "export_workspace_data"))["counts"].values()))
                self.assertEqual((await answer(bob, "list_goals"))["goals"][0]["title"], "Other garden")
                self.assertEqual((await answer(bob, "list_neighbor_visits", role))["visits"][0]["gift"], "Flower")
                self.assertTrue((await answer(bob, "forget_neighbor_visit", visit))["removed"])
                self.assertFalse((await answer(bob, "forget_neighbor_visit", visit))["removed"])
                remaining = await answer(bob, "list_collection_entries", {**role, "state": "discovered", "category": "creatures"})
                self.assertEqual(remaining["role"], role)
                self.assertEqual((remaining["state"], remaining["category"], remaining["offset"]), ("discovered", "creatures", 0))
                self.assertEqual(remaining["entries"][0]["note"], "Found at dusk")
            finally:
                await answer(bob, "delete_goal", {"id": "garden"})
                await answer(bob, "forget_collection_entry", {**role, "entry_id": "local.pond-fish"})
                await answer(bob, "forget_ingredient_count", {**role, "item_id": "crop.1"})

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_shop_consent_history_and_removal_stay_with_each_player(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        alice, bob = (self.token(p, f"{READ} {WRITE}") for p in (player, str(uuid4())))
        reader = self.token(player, READ)
        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return json.loads(result["content"][0]["text"])
        def display(day, bid, deadline):
            return {"source": "Starmigo", "kind": "shop", "label": "garden",
                    "observed_at": f"2025-01-{day:02d}T12:00:00Z", "visit_code": "unshared-code",
                    "facts": {"crops": [{"id": 9, "name": "Fixture crop", "unit_price": bid}],
                              "crop_refresh_end_unix": deadline, "seeds": [{"id": 29, "name": "Red seed"}] if day == 1 else [],
                              "private_note": "unshared"}}
        async with self.running():
            mine = (await answer(alice, "get_workspace"))["workspace_id"]
            other = (await answer(bob, "get_workspace"))["workspace_id"]
            reading = display(1, 5, 1)
            try:
                self.assertTrue((await self.call(alice, "share_home_shop", {"shop": reading, "expected_workspace": other}))["isError"])
                self.assertTrue((await self.call(reader, "share_home_shop", {"shop": reading, "expected_workspace": mine}))["isError"])
                with TemporaryDirectory() as local:
                    login = CollectorLogin(Path(local) / "login.sqlite3", self.settings.resource, FixtureVault())
                    self.http.headers["Authorization"] = "Bearer " + alice
                    async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                        async with ClientSession(read, write) as session:
                            await session.initialize()
                            submitted = SubmittedShop.model_validate(reading)
                            self.assertEqual(await share_to_workspace(session, login, submitted, lambda *_: False), "cancelled")
                            self.assertEqual((await answer(alice, "list_shared_shops"))["shops"], [])
                            self.assertEqual(await share_to_workspace(session, login, submitted, lambda *_: True), "saved")
                            self.assertEqual(await share_to_workspace(session, login, submitted,
                                lambda *_: self.fail("An approved shop requested consent again")), "already_saved")
                            with self.assertRaisesRegex(ShareError, "workspace recorded"):
                                await share_to_workspace(session, login, submitted, lambda *_: False,
                                                         refresh_directory=Path(local))
                failed = await answer(reader, "get_shared_shop", {"label": "garden"})
                self.assertEqual(failed["last_reported_failure"]["reason"], "not_connected")
                self.assertTrue(failed["last_reported_failure"]["received_at"])
                self.assertEqual(failed["facts"]["crops"][0]["unit_price"], 5)
                attempt = {"shop_label": "garden", "expected_workspace": mine, "reason": "profile_in_use"}
                self.assertTrue((await self.call(reader, "report_collector_failure", attempt))["isError"])
                self.assertTrue((await self.call(bob, "report_collector_failure", attempt))["isError"])
                await answer(alice, "report_collector_failure", attempt)
                busy = await answer(reader, "get_shared_shop", {"label": "garden"})
                self.assertEqual(busy["last_reported_failure"]["reason"], "profile_in_use")
                self.assertEqual(busy["facts"], failed["facts"])
                start = await answer(alice, "what_should_i_do_next")
                self.assertEqual(start["recommendations"], [])
                self.assertTrue(start["suggest_task_search"])
                self.assertIn("one activity on two task boards", start["action"])
                for token, workspace, day, value in [(bob, other, 1, 4), (alice, mine, 2, 8)]:
                    await answer(token, "share_home_shop", {"shop": display(day, value, 4102444800), "expected_workspace": workspace})
                conflict = await answer(alice, "share_home_shop", {"shop": display(2, 20, 4102444800), "expected_workspace": mine})
                self.assertEqual(conflict["status"], "conflicting_observation")
                response = await self.call(reader, "get_crop_price_history", {"label": "garden", "crop": "9"})
                self.assertFalse(response["isError"], response["content"])
                timeline = response["structuredContent"]
                self.assertEqual(timeline, json.loads(response["content"][0]["text"]))
                self.assertEqual(timeline["label"], "garden")
                self.assertEqual([p["unit_bid"] for p in timeline["timeline"]], [5, 8])
                self.assertEqual(timeline["observed_range"]["lowest_unit_bid"], 5)
                self.assertEqual(timeline["observed_range"]["newest_vs_earlier"]["earlier_lower"], 1)
                self.assertEqual(timeline["price_periods"], {
                    "observed_periods": 1, "confirmed_periods": 1, "displays_without_valid_period": 1})
                self.assertEqual(timeline["timeline"][-1]["delta"], 3)
                trial = await answer(reader, "get_crop_price_history", {
                    "label": "garden", "crop": "9", "minimum_unit_bid": 8})
                self.assertEqual(trial["price_updates"]["server_time"], ["12:00", "20:00"])
                self.assertEqual(trial["price_periods"]["target"], {
                    "minimum_unit_bid": 8, "periods_met": 1, "last_unit_bid": 8,
                    "last_observed_at": timeline["timeline"][-1]["observed_at"]})
                options = {"since": "2025-01-01T13:00:00+01:00"}
                brief = await answer(reader, "get_returning_player_brief", options)
                self.assertEqual(brief["shop_status"], "selected")
                self.assertEqual(brief["shop_label"], "garden")
                self.assertEqual(brief["home_crop_bids"]["changes"][0]["delta"], 3)
                self.assertEqual(brief["home_shelves"]["seeds"]["no_longer_listed"][0]["name"], "Red seed")
                native = await self.http.get("/mcp/v1/returning-brief", headers={"Authorization": "Bearer " + reader},
                                             params=options)
                self.assertEqual(native.json(), brief)
                self.assertEqual(native.headers["cache-control"], "private, no-store")
                self.assertEqual((await answer(bob, "get_returning_player_brief", options))["home_crop_bids"]["status"],
                                 "no_newer_reading")
                latest = await answer(reader, "get_shared_shop", {"label": "garden"})
                self.assertIsNone(latest["last_reported_failure"])
                self.assertNotIn("unshared", json.dumps(latest))
                self.assertNotIn("goods", latest["facts"])
                self.assertEqual(latest["facts"]["seeds"], [])
                seeds = {"sections": [{"id": "crops", "rows": [
                    {"crop": {"eng": "Red"}, "seed": [{"name": {"eng": "Red seed"}}], "seed_price": 2, "limit": 20}]}]}
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": seeds}) as fetch:
                    for token, label, expected in [(reader, "garden", "not_seen_on_home_shelf"),
                                                   (bob, "garden", "on_home_shelf"), (reader, None, "no_label_selected")]:
                        budget = await answer(token, "plan_seed_shopping", {"crops": {"Red": 3}, "shop_label": label})
                        self.assertEqual(budget["estimated_total_dough"], 6)
                        self.assertEqual(budget["seeds"][0]["home"]["status"], expected)
                        self.assertEqual(budget["seeds"][0]["board"]["status"], "seed_board_not_shared")
                        fetch.assert_any_await("/datasets/crop-grades", langs="eng")
                        fetch.assert_awaited_with("/datasets/shops", langs="eng")
                    board = {"label": "garden", "board_observed_at": "2026-03-02T07:00:00Z",
                             "listings": [{"name": "Red seed", "visit_code": "Hill", "stale_period": False},
                                          {"name": "Red seed", "visit_code": "Old", "stale_period": True}]}
                    payload = {"board": board, "expected_workspace": mine}
                    self.assertTrue((await self.call(reader, "share_seed_board", payload))["isError"])
                    self.assertTrue((await self.call(bob, "share_seed_board", payload))["isError"])
                    self.assertEqual((await answer(alice, "share_seed_board", payload))["status"], "saved")
                    self.assertEqual((await answer(alice, "share_seed_board", payload))["status"], "already_saved")
                    options = {"crops": {"Red": 3}, "shop_label": "garden"}
                    self.assertEqual((await answer(reader, "plan_seed_shopping", options))["listed_stops"],
                                     [{"visit_code": "Hill", "requests": ["Red"]}])
                    self.assertEqual((await answer(bob, "plan_seed_shopping", options))["listed_stops"], [])
                    older = {**board, "board_observed_at": "2026-03-01T07:00:00Z", "listings": []}
                    self.assertEqual((await answer(alice, "share_seed_board", {**payload, "board": older}))["status"], "newer_board_preserved")
                    self.assertTrue((await answer(alice, "remove_seed_board", {"label": "garden"}))["removed"])
                    self.assertEqual((await answer(reader, "list_seed_boards"))["boards"], [])
                    role = {"server": "test", "uid": "42"}
                    for who, balance in ((alice, 0), (bob, 9)):
                        await answer(who, "record_bag_counts", {**role, "counts": {"currency.200002": balance}})
                    for who, status, balance in ((reader, "short_at_reference_prices", 0), (bob, "covers_reference_total", 9)):
                        result = await answer(who, "plan_seed_shopping", {"crops": {"Red": 3}, "shop_label": "garden", "planet": role})
                        self.assertEqual((result["budget"]["status"], result["budget"]["available_dough"]), (status, balance))
                        combined = await answer(who, "what_should_i_do_next", {**role, "seed_order": {"crops": {"Red": 3}}})
                        self.assertEqual(combined["seed_plan"]["budget"], result["budget"])
                    other = {**role, "uid": "43"}
                    await answer(alice, "record_bag_counts", {
                        **other, "counts": {"currency.200002": 2},
                        "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                    direct = await answer(reader, "plan_seed_shopping", {"crops": {"Red": 3}, "planet": other})
                    combined = await answer(reader, "what_should_i_do_next", {**other, "seed_order": {"crops": {"Red": 3}}})
                    self.assertEqual(direct["budget"], combined["seed_plan"]["budget"])
                    self.assertEqual(direct["budget"]["status"], "balance_unknown")
                    self.assertEqual(direct["budget"]["future_counts"][0]["quantity"], 2)
                    self.assertNotIn("to_cover_gap", combined["seed_plan"])
                    await answer(alice, "forget_ingredient_count", {**other, "item_id": "currency.200002"})
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok",
                           "data": [{"id": "currency.200002", "name": {"eng":"Dough"}}]}) as fetch:
                    for who, balance in ((reader, 0), (bob, 9)):
                        entry, = (await answer(who, "get_recorded_wallet", role))["balances"]
                        self.assertEqual((entry["name"], entry["quantity"]), ("Dough", balance))
                        fetch.assert_any_await("/currency", langs="eng")
                shelf = {"label": "garden", "section": "seeds", "since": "2025-01-01T12:00:00Z"}
                changed = await answer(reader, "get_shop_stock_changes", shelf)
                self.assertEqual(changed["no_longer_listed"], [{"id": "29", "name": "Red seed"}])
                self.assertEqual((await answer(bob, "get_shop_stock_changes", shelf))["status"], "no_newer_reading")
                self.assertEqual((await answer(bob, "get_shop_stock_changes", {"label": "garden", "section": "goods"}))["status"],
                                 "needs_stock_reading")
                table = {"sections": [{"rows": [{"item": [{"ref": "crop.9", "name": {"eng": "Wheat"}}], "grade": {"eng": "Regular"},
                                                  "sell": 6, "market_low": 3, "market_high": 12}]}]}
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": table}) as fetch:
                    for token, bid, difference in [(reader, 8, 2), (bob, 4, -2)]:
                        result = await answer(token, "assess_home_crop_bids", {"label": "garden"})
                        self.assertEqual((result["label"], result["price_period"]), ("garden", "open"))
                        self.assertEqual((result["bids"][0]["observed_unit_bid"], result["bids"][0]["difference_from_base"]),
                                         (bid, difference))
                        fetch.assert_awaited_with("/datasets/crop-grades", langs="eng")
                    heard = await answer(bob, "assess_home_crop_bids", {"crop": "9"})
                    self.assertEqual((heard["status"], heard["published_price"]["greenmarket_range"]), ("no_shared_shop", [3, 12]))
                self.assertEqual((await answer(alice, "what_should_i_do_next"))["recommendations"][0]["bids"][0]["unit_price"], 8)
                self.assertEqual((await answer(alice, "remove_shared_shop", {"label":"garden"}))["removed_observations"], 2)
                self.assertEqual((await answer(bob, "get_shared_shop", {"label": "garden"}))["facts"]["crops"][0]["unit_price"], 4)
            finally:
                await asyncio.gather(*(answer(t, "remove_shared_shop", {"label":"garden"}) for t in (alice,bob)))
                for token in (alice, bob):
                    await answer(token, "forget_ingredient_count", {"uid": "42", "server": "test", "item_id": "currency.200002"})

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_paired_market_visits_stay_in_the_chosen_workspace(self):
        await CommunityJournal(self.settings).prepare()
        alice, bob = str(uuid4()), str(uuid4())
        writer, reader = self.token(alice, f"{READ} {WRITE}"), self.token(alice, READ)
        other = self.token(bob, f"{READ} {WRITE}")
        async def answer(token, name, args=None):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            data = json.loads(result["content"][0]["text"])
            if name in {"watch_crop_price", "forget_crop_watch"}:
                self.assertEqual(result["structuredContent"], data, name)
            return data
        async with self.running():
            mine = (await answer(reader, "get_workspace"))["workspace_id"]
            theirs = (await answer(other, "get_workspace"))["workspace_id"]
            crop = {"id": 8, "name": "Wheat", "unit_price": 5}
            pair = {"label": "garden", "home_observed_at": "2026-03-01T10:00:00Z",
                    "board_observed_at": "2026-03-01T10:01:00Z", "crop_refresh_end_unix": 4102444800,
                    "home_bids": [crop], "listings": [{**crop, "visit_code": "alice-fixture", "unit_price": 9,
                                                      "stale_period": False}]}
            payload = {"expected_workspace": mine, "board": pair}
            search = {"label": "garden", "harvest": [{"crop": "Wheat", "quantity": 3}]}
            bag = {"uid": "42", "server": "test"}
            try:
                self.assertTrue((await self.call(reader, "share_crop_board", payload))["isError"])
                self.assertTrue((await self.call(other, "share_crop_board", payload))["isError"])
                self.assertEqual((await answer(writer, "share_crop_board", payload))["status"], "saved")
                self.assertEqual((await answer(writer, "share_crop_board", payload))["status"], "already_saved")
                now = datetime.now(UTC)
                later = {**pair, "label": "later", "home_observed_at": now.isoformat(),
                         "board_observed_at": (now + timedelta(seconds=90)).isoformat(),
                         "board_refresh_end_unix": int((now + timedelta(minutes=5)).timestamp()),
                         "crop_refresh_end_unix": int((now + timedelta(minutes=8)).timestamp())}
                await answer(writer, "share_crop_board", {"expected_workspace": mine, "board": later})
                with patch("petit_mcp.catalogue.game_calendar", AsyncMock(return_value={"status": "source_unavailable"})):
                    timed = await answer(reader, "plan_before_reset",
                                         {**search, "label": "later", "clock": {"game_server": "europe"}})
                self.assertEqual(timed["harvest_bid"]["home"]["total_proceeds"], 15)
                self.assertEqual(timed["harvest_bid"]["buyer_comparison_status"], "board_observation_pending")
                self.assertEqual(timed["harvest_bid"]["complete_trips"], [])
                self.assertEqual(timed["harvest_bid"]["home_period_ends_unix"], later["crop_refresh_end_unix"])
                self.assertEqual((await answer(reader, "plan_harvest_sale", {**search, "label": "later"}))["status"],
                                 "needs_fresh_prices")
                await answer(writer, "remove_crop_board", {"label": "later"})
                future_shop = {"source": "Starmigo", "kind": "shop", "label": "later",
                               "observed_at": later["board_observed_at"],
                               "facts": {"crops": [crop], "crop_refresh_end_unix": later["crop_refresh_end_unix"]}}
                await answer(writer, "share_home_shop", {"expected_workspace": mine, "shop": future_shop})
                saved = await answer(reader, "get_shared_shop", {"label": "later"})
                self.assertIsNone(saved["crop_period_expired"])
                self.assertTrue(saved["observation_pending"])
                await answer(writer, "remove_shared_shop", {"label": "later"})
                self.assertEqual((await answer(other, "plan_harvest_sale", search))["status"], "no_shared_board")
                await answer(other, "share_crop_board", {"expected_workspace": theirs, "board": {**pair, "listings": []}})
                trip, = (await answer(reader, "plan_harvest_sale", search))["complete_trips"]
                self.assertEqual((trip["visit_code"], trip["total_proceeds"], trip["gain_over_home"]), ("alice-fixture", 27, 12))
                self.assertEqual((await answer(other, "plan_harvest_sale", search))["complete_trips"], [])
                for choice in ({"home_only": True}, {"skip_buyer_codes": ["alice-fixture"]}):
                    local = await answer(reader, "plan_harvest_sale", {**search, **choice, "target_dough": 9})
                    self.assertEqual(local["complete_trips"], [])
                    self.assertEqual(local["target_sale"]["units"], 2)
                target = {**search, "target_dough": 9}
                for who, units in ((reader, 1), (other, 2)):
                    proposed = (await answer(who, "plan_harvest_sale", target))["target_sale"]
                    self.assertEqual(proposed["units"], units)
                    if who == reader:
                        self.assertEqual(proposed["home_alternative"]["units"], 2)
                    else:
                        self.assertNotIn("home_alternative", proposed)
                await answer(writer, "record_bag_counts", {**bag, "counts": {"crop.8": 5}, "observed_at": pair["home_observed_at"]})
                grade_table = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Rice"}, "seed_price": 8},
                                                      {"item": [{"ref": "crop.8", "name": {"eng": "Wheat"}}],
                                                      "grade": {"eng": "Regular"}}]}]}
                def grade_lookup(*args, **kwargs):
                    return {"status": "ok", "data": grade_table}
                options = {**bag, "label": "garden", "keep": {"crop.8": 2}}
                with patch("petit_mcp.catalogue.fetch", side_effect=grade_lookup):
                    surplus = await answer(reader, "plan_recorded_harvest_sale", options)
                    self.assertEqual(surplus["sale"]["complete_trips"][0]["total_proceeds"], 27)
                    self.assertEqual(surplus["sale"]["home"]["total_proceeds"], 15)
                    at_home = await answer(reader, "what_should_i_do_next", {**bag, "shop_label": "garden",
                                           "keep_in_bag": {"crop.8": 2}, "home_only": True, "target_dough": 30})
                    self.assertTrue(at_home["home_only"])
                    self.assertGreater(at_home["saved_bag"]["stacks"], 0)
                    brief = await answer(reader, "get_returning_player_brief", {key: bag[key] for key in ("uid", "server")})
                    self.assertEqual(brief["saved_bag"], at_home["saved_bag"])
                    self.assertEqual(at_home["recorded_harvest"]["sale"]["target_sale"]["short_by_dough"], 15)
                    limited = await answer(reader, "plan_recorded_harvest_sale", {**options, "target_dough": 30})
                    self.assertEqual(limited["sale"]["target_sale"]["short_by_dough"], 3)
                    home = limited["sale"]["target_sale"]["home_alternative"]
                    self.assertEqual((home["units"], home["short_by_dough"]), (3, 15))
                    visit = await answer(reader, "what_should_i_do_next", {**bag, "shop_label": "garden",
                                         "keep_in_bag": {"crop.8": 2}, "target_dough": 30})
                    self.assertEqual(visit["recorded_harvest"]["sale"]["target_sale"], limited["sale"]["target_sale"])
                    self.assertIn("3 Dough gap", visit["recommendations"][0]["action"])
                    self.assertEqual((await answer(other, "plan_recorded_harvest_sale", options))["status"],
                                     "no_positive_crop_or_forage_counts")
                def bread(slug, crafts, language, **_):
                    return {"status": "ok", "requirements": [{"label": "Wheat", "quantity": crafts,
                            "alternatives": [{"id": "crop.8", "name": "Wheat"}]}]}
                await answer(other, "record_bag_counts", {**bag, "counts": {"crop.8": 1}})
                session = {**bag, "shop_label": "garden", "crafts_before_sale": {"bread": 2},
                           "keep_in_bag": options["keep"]}
                headers = {"Authorization": "Bearer " + reader}
                with patch("petit_mcp.recipes.plan", side_effect=bread), patch("petit_mcp.catalogue.fetch", side_effect=grade_lookup):
                    meal = await answer(reader, "plan_recorded_harvest_sale", {**options, "crafts_by_recipe": {"bread": 2}})
                    plan = await answer(reader, "what_should_i_do_next", session)
                    self.assertEqual(plan["crafts_before_sale"], {"bread": 2})
                    self.assertEqual(plan["recorded_harvest"], meal)
                    recipe_only = await answer(reader, "what_should_i_do_next", {**session, "keep_in_bag": {}})
                    self.assertEqual(recipe_only["recorded_harvest"]["sale"], meal["sale"])
                    self.assertEqual(recipe_only["recorded_harvest"]["keep_breakdown"]["crop.8"]["minimum"], 0)
                    self.assertEqual(meal["keep_breakdown"]["crop.8"]["minimum"], 2)
                    self.assertEqual(meal["keep_breakdown"]["crop.8"]["extra_for_minimum"], 0)
                    too_many = {**session, "crafts_before_sale": {"bread": 7}}
                    smaller = await answer(reader, "what_should_i_do_next", too_many)
                    choice, = smaller["recorded_harvest"]["batch_changes"]
                    self.assertEqual((choice["goal_id"], choice["slug"], choice["previous"], choice["crafts"]),
                                     (None, "bread", 7, 5))
                    preview = await self.http.post("/mcp/v1/play-plan", headers=headers, json=too_many)
                    self.assertEqual(preview.json()["recorded_harvest"]["batch_changes"], [choice])
                    self.assertEqual(meal["recipe_reserve"]["quantities"], {"crop.8": 2})
                    self.assertEqual(plan["recommendations"][0]["visit_code"], "alice-fixture")
                    self.assertEqual(meal["sale"]["complete_trips"][0]["total_proceeds"], 27)
                    native = await self.http.post("/mcp/v1/play-plan", headers=headers, json=session)
                    self.assertEqual(native.status_code, 200)
                    self.assertEqual(native.json()["recorded_harvest"], meal)
                    order = {**session, "seed_order": {"crops": {"Rice": 4}, "available_dough": 2}}
                    seeds = (await answer(reader, "what_should_i_do_next", order))["seed_plan"]
                    self.assertEqual(seeds["after_sale"]["short_by_dough"], 3)
                    self.assertEqual(seeds["after_sale"]["visit_code"], "alice-fixture")
                    combined = await self.http.post("/mcp/v1/play-plan", headers=headers, json=order)
                    self.assertEqual(combined.json()["seed_plan"], seeds)
                    self.assertNotIn("after_sale", (await answer(other, "what_should_i_do_next", order))["seed_plan"])
                    gift = {**bag, "name": "Vale", "visited_at": pair["board_observed_at"]}
                    await answer(other, "record_neighbor_visit", {**gift, "gift": "Wheat"})
                    self.assertNotIn("recount_before_sale", await answer(reader, "plan_recorded_harvest_sale", options))
                    cook = {**bag, "crafts_by_recipe": {"bread": 2}}
                    before = await answer(reader, "plan_crafting_session", cook)
                    self.assertNotIn("recount_before_cooking", before["stock_comparison"])
                    await answer(writer, "record_neighbor_visit", {**gift, "gift": "Wheat"})
                    after = await answer(reader, "what_should_i_do_next", order)
                    batch = await answer(reader, "plan_crafting_session", cook)
                    recipe = await answer(reader, "plan_recipe_from_journal", {**bag, "slug": "bread", "crafts": 2})
                    for result in (batch["stock_comparison"], recipe["stock_comparison"], after["recorded_harvest"]["recipe_reserve"]):
                        check, = result["recount_before_cooking"]
                        self.assertEqual(check["item_id"], "crop.8")
                    self.assertEqual(after["recommendations"][0]["gift_matches"][0]["item_id"], "crop.8")
                    self.assertTrue(after["recommendations"][1]["seed_shopping"])
                    for token in (writer, other):
                        await answer(token, "forget_neighbor_visit", gift)
                    self.assertNotIn("recount_before_sale", await answer(reader, "plan_recorded_harvest_sale", options))
                    await answer(writer, "save_goal", {"id": "bake", "title": "Bake bread", "minutes": 20})
                    visit = {**bag, "shop_label": "garden", "minutes": 15, "crafts_by_goal": {"bake": {"bread": 2}}}
                    later = await answer(reader, "what_should_i_do_next", visit)
                    self.assertFalse(later["recorded_harvest"]["goal_crafts"][0]["included"])
                    self.assertEqual(later["recorded_harvest"]["sale"]["complete_trips"][0]["total_proceeds"], 45)
                    held = await answer(reader, "what_should_i_do_next", {**visit, "reserve_goal_ids": ["bake"]})
                    self.assertEqual(held["session_plan"], later["session_plan"])
                    self.assertEqual(held["recorded_harvest"]["sale"]["complete_trips"][0]["total_proceeds"], 27)
                    quick = await self.http.post("/mcp/v1/play-plan", headers=headers,
                                                 json={**visit, "visit_estimates": {"bake": 12}})
                    self.assertEqual(quick.status_code, 200)
                    self.assertEqual(quick.json()["recorded_harvest"]["sale"]["complete_trips"][0]["total_proceeds"], 27)
                    invalid = await self.http.post("/mcp/v1/play-plan", headers=headers,
                                                   json={**visit, "crafts_by_goal": {"unknown": {"bread": 2}}})
                    self.assertEqual(invalid.status_code, 422)
                    await answer(writer, "delete_goal", {"id": "bake"})
                    roster = {"role": bag, "observed_at": "2026-03-01T10:00:00Z", "names": ["Vale", "Rue"]}
                    await answer(writer, "share_neighbor_roster", {"expected_workspace": mine, "roster": roster})
                    vale = {"id": "neighbor.1", "kind": "neighbor", "slug": "vale", "name": {"eng": "Vale"},
                            "birthday": {"value": {"month": 3, "day": 1}}, "lovedGifts": [{"id": "crop.8"}]}
                    def birthday_lookup(path, **kwargs):
                        rue = {**vale, "id": "neighbor.2", "slug": "rue", "name": {"eng": "Rue"}, "birthday": None}
                        return {"status": "ok", "data": [vale, rue] if path == "/neighbor" else grade_table}
                    with patch("petit_mcp.catalogue.fetch", side_effect=birthday_lookup), \
                            patch("petit_mcp.catalogue.describe_items", return_value={}):
                        party = await answer(reader, "what_should_i_do_next", {**session, "birthdays_on": "2026-03-01"})
                        round_args = {**session, "birthdays_on": "2026-03-01", "pack_round_gifts": True,
                                      "visits_since": "2026-03-01T09:00:00Z"}
                        together = await answer(reader, "what_should_i_do_next", round_args)
                        self.assertEqual(together["recorded_harvest"]["round_reserve"][0]["pack_quantity"], 2)
                        held = together["recorded_harvest"]["keep_breakdown"]["crop.8"]
                        self.assertEqual(held["gift_recipients"], ["Vale", "Rue"])
                        self.assertEqual(held["unallocated"], 1)
                        self.assertEqual(together["recorded_harvest"]["sale"]["complete_trips"][0]["total_proceeds"], 9)
                        self.assertEqual(together["birthday_plan"]["packing_list"][0]["pack_quantity"], 1)
                        web = await self.http.post("/mcp/v1/play-plan", headers=headers, json=round_args)
                        self.assertEqual(web.status_code, 200)
                        self.assertEqual(web.json()["neighbor_round"], together["neighbor_round"])
                        self.assertEqual(web.json()["recorded_harvest"]["keep_breakdown"]["crop.8"], held)
                    with patch("petit_mcp.catalogue.fetch", return_value={"status": "rate_limited"}):
                        unavailable = await self.http.post("/mcp/v1/play-plan", headers=headers, json=round_args)
                        self.assertEqual(unavailable.status_code, 503)
                        self.assertNotIn("recorded_harvest", unavailable.json())
                    surplus = party["recorded_harvest"]
                    self.assertEqual(surplus["birthday_reserve"][0]["pack_quantity"], 1)
                    self.assertEqual(surplus["recipe_reserve"]["quantities"], {"crop.8": 2})
                    self.assertEqual(surplus["sale"]["complete_trips"][0]["total_proceeds"], 18)
                    await answer(writer, "remove_shared_neighbor_roster", bag)
                    short = await answer(other, "what_should_i_do_next", session)
                    self.assertEqual(short["recorded_harvest"]["status"], "check_recipe_before_sale")
                    self.assertNotIn("sale", short["recorded_harvest"])
                    self.assertNotIn("alice-fixture", str(short))
                    select = await answer(reader, "what_should_i_do_next", {**bag, "keep_in_bag": {}})
                    self.assertEqual(select["recorded_harvest"]["labels"], ["garden"])
                    invalid = await self.http.post("/mcp/v1/play-plan", headers=headers, json={**session, "harvest": search["harvest"]})
                    self.assertEqual(invalid.status_code, 422)
                target = {"label": "garden", "crop": "Wheat", "minimum_unit_bid": 8}
                trial = await answer(reader, "list_crop_watches", target)
                self.assertEqual(trial["preview"]["visit_code"], "alice-fixture")
                self.assertNotIn("alice-fixture", str(await answer(other, "list_crop_watches", target)))
                self.assertTrue((await self.call(reader, "list_crop_watches", {"crop": "8", "minimum_unit_bid": 8}))["isError"])
                self.assertEqual((await answer(reader, "list_crop_watches"))["watches"], [])
                self.assertTrue((await self.call(reader, "watch_crop_price", target))["isError"])
                await answer(writer, "watch_crop_price", {**target, "minimum_unit_bid": 12})
                await answer(writer, "watch_crop_price", {**target, "crop": "wheat"})
                await answer(other, "watch_crop_price", {**target, "minimum_unit_bid": 10})
                watched = await self.call(reader, "list_crop_watches", {"label": "garden"})
                self.assertFalse(watched["isError"], watched["content"])
                match, = watched["structuredContent"]["watches"]
                self.assertEqual((match["label"], match["item_id"]), ("garden", "8"))
                self.assertEqual((match["status"], match["unit_bid"], match["visit_code"]), ("target_met", 9, "alice-fixture"))
                self.assertEqual(match["home_unit_bid"], 5)
                self.assertEqual(datetime.fromisoformat(match["home_observed_at"]), datetime.fromisoformat(pair["home_observed_at"]))
                self.assertNotIn("backup_buyer", match)
                self.assertEqual((await answer(other, "list_crop_watches"))["watches"][0]["status"], "below_target")
                plan = await answer(reader, "what_should_i_do_next")
                self.assertEqual(plan["recommendations"][0]["watch"]["minimum_unit_bid"], 8)
                self.assertEqual(plan["recommendations"][0]["visit_code"], "alice-fixture")
                self.assertEqual(plan["recommendations"][0]["expires_unix"], pair["crop_refresh_end_unix"])
                scoped = await answer(reader, "what_should_i_do_next", {"uid": "42"})
                self.assertFalse(any("watch" in r for r in scoped["recommendations"]))
                await answer(writer, "watch_crop_price", {**target, "label": "orchard"})
                self.assertEqual((await answer(reader, "list_crop_watches", {"label": "orchard"}))["watches"][0]["status"],
                                 "needs_fresh_prices")
                for token, count in ((reader, 1), (other, 0)):
                    daily = await answer(token, "what_should_i_do_next", {"harvest": search["harvest"]})
                    self.assertEqual(daily["harvest_comparison"]["complete_trip_count"], count)
                    self.assertEqual(daily["recommendations"][0].get("visit_code"), "alice-fixture" if count else None)
                by_planet = await answer(reader, "what_should_i_do_next", {"uid": "42", "harvest": search["harvest"]})
                self.assertEqual(by_planet["harvest_comparison"]["status"], "choose_shop_label")
                self.assertEqual([row["label"] for row in by_planet["harvest_comparison"]["boards"]], ["garden"])
                conflict = {**payload, "board": {**pair, "listings": []}}
                self.assertEqual((await answer(writer, "share_crop_board", conflict))["status"], "conflicting_observation")
                expired = {**pair, "board_observed_at": "2026-03-02T10:00:00Z", "crop_refresh_end_unix": 1}
                await answer(writer, "share_crop_board", {**payload, "board": expired})
                self.assertEqual((await answer(writer, "share_crop_board", payload))["status"], "newer_board_preserved")
                self.assertEqual((await answer(reader, "plan_harvest_sale", search))["status"], "needs_fresh_prices")
                self.assertEqual((await answer(reader, "list_crop_watches", {"label": "garden"}))["watches"][0]["status"], "needs_fresh_prices")
                later_shop = {"source": "Starmigo", "kind": "shop", "label": "garden", "observed_at": "2026-03-03T10:00:00Z",
                              "facts": {"crops": [{**crop, "unit_price": 8}], "crop_refresh_end_unix": 4102444800}}
                await answer(writer, "share_home_shop", {"expected_workspace": mine, "shop": later_shop})
                with patch("petit_mcp.catalogue.fetch", side_effect=grade_lookup):
                    surplus = await answer(reader, "plan_recorded_harvest_sale", options)
                    self.assertEqual(surplus["sale"]["status"], "needs_joint_refresh")
                    self.assertEqual(surplus["stacks"][0]["home_proceeds"], 24)
                    self.assertEqual(surplus["home_estimate"]["home"]["total_proceeds"], 24)
                    self.assertIsNone(surplus["home_estimate"]["board_observed_at"])
                    self.assertEqual(surplus["home_estimate"]["complete_trips"], [])
                fresh, = (await answer(reader, "list_crop_watches", {"label": "garden"}))["watches"]
                trial = await answer(reader, "list_crop_watches", {**target, "minimum_unit_bid": 9})
                self.assertEqual(trial["preview"]["status"], "needs_board_read")
                self.assertNotIn("visit_code", trial["preview"])
                self.assertEqual((fresh["status"], fresh["location"], fresh["unit_bid"], fresh["board_compared"]),
                                 ("target_met", "home", 8, False))
                export = await answer(reader, "export_workspace_data")
                self.assertEqual(export["counts"]["crop_boards"], 1)
                self.assertEqual(export["records"]["crop_boards"][0]["crop_refresh_end_unix"], 1)
                await answer(writer, "clear_workspace_data", {"expected_workspace": mine, "reviewed_revision": export["revision"]})
                self.assertEqual((await answer(reader, "list_crop_boards"))["boards"], [])
                self.assertEqual((await answer(reader, "list_crop_watches"))["watches"], [])
                remove = {"label": "garden", "crop": "wheat"}
                self.assertTrue((await self.call(reader, "forget_crop_watch", remove))["isError"])
                self.assertTrue((await answer(other, "forget_crop_watch", remove))["deleted"])
                self.assertFalse((await answer(other, "forget_crop_watch", remove))["deleted"])
                self.assertEqual((await answer(other, "list_crop_boards"))["boards"][0]["label"], "garden")
            finally:
                for token in (writer, other):
                    await answer(token, "remove_crop_board", {"label": "garden"})
                    await answer(token, "forget_ingredient_count", {**bag, "item_id": "crop.8"})

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_same_planet_and_recipe_in_two_players_bags(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        alice, bob = (self.token(p, f"{READ} {WRITE}") for p in (player, str(uuid4())))
        reader = self.token(player, READ)
        role = {"uid": "42", "server": "test"}
        item = {**role, "item_id": "material.wood"}
        recipe = {"status": "ok", "requirements": [{"label": "Wood", "quantity": 5,
                                                     "alternatives": [{"id": item["item_id"]}]}]}
        async def answer(token, name, args):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            return json.loads(result["content"][0]["text"])
        async with self.running():
            try:
                refused = await self.call(reader, "record_ingredient_count", {**item, "quantity": 6})
                self.assertTrue(refused["isError"])
                await asyncio.gather(answer(alice, "record_ingredient_count", {**item, "quantity": 2, "observed_at": "2026-03-01T00:00:00Z"}),
                                     answer(bob, "record_ingredient_count", {**item, "quantity": 8}))
                old = await answer(alice, "record_ingredient_count", {**item, "quantity": 0, "observed_at": "2026-01-01T00:00:00Z"})
                self.assertEqual(old["status"], "newer_count_preserved")
                with patch("petit_mcp.recipes.plan", return_value=recipe):
                    a, b = await asyncio.gather(*(answer(t, "plan_recipe_from_journal", {**role, "slug": "fixture"}) for t in (reader, bob)))
                    preview = await answer(reader, "plan_recipe_from_journal", {**role, "slug": "fixture",
                                           "counts_for_this_check": {item["item_id"]: 5}})
                    self.assertEqual(preview["stock_comparison"]["status"], "covered_by_recorded_counts")
                    self.assertEqual(preview["stock_comparison"]["records_used"][0]["source"], "this_check")
                self.assertEqual(a["stock_comparison"]["slots"][0]["unfilled"], 3)
                self.assertEqual(b["stock_comparison"]["status"], "covered_by_recorded_counts")
                self.assertEqual(b["stock_comparison"]["batch_capacity"]["crafts_from_counted_stacks"], 1)
                with patch("petit_mcp.recipes.plan", return_value=recipe), patch("petit_mcp.catalogue.fetch") as public:
                    check = {**role, "slug": "fixture", "find_stops": True}
                    missing = await answer(reader, "plan_recipe_from_journal", check)
                    self.assertEqual(missing["gathering"]["without_location"][0]["unfilled"], 3)
                    self.assertNotIn("gathering", await answer(bob, "plan_recipe_from_journal", check))
                    public.assert_not_awaited()
                with patch("petit_mcp.recipes.plan", return_value=recipe), \
                        patch("petit_mcp.bag_names.labelled", AsyncMock(side_effect=lambda records, language: (records, None))):
                    basket = {**role, "crafts_by_recipe": {"fixture-table": 1, "fixture-chair": 1}}
                    a, b = await asyncio.gather(*(answer(t, "plan_crafting_session", basket) for t in (reader, bob)))
                for plan, expected_missing in ((a, 8), (b, 2)):
                    needed = sum(row["requirements"][0]["stock"]["unfilled"] for row in plan["recipes"])
                    self.assertEqual(needed, expected_missing)
                await answer(alice, "forget_ingredient_count", item)
                for token, quantities in ((reader, []), (bob, [8])):
                    counts = await self.call(token, "list_ingredient_counts", role)
                    self.assertEqual(counts["structuredContent"], json.loads(counts["content"][0]["text"]))
                    self.assertEqual([row["quantity"] for row in counts["structuredContent"]["counts"]], quantities)
                batch = {**role, "counts": {"material.wood": 1, "forage.1": 0}, "observed_at": "2025-03-01T10:00:00Z"}
                self.assertTrue((await self.call(reader, "record_bag_counts", batch))["isError"])
                response = await self.call(bob, "record_bag_counts", batch)
                self.assertFalse(response["isError"], response["content"])
                receipt = response["structuredContent"]
                self.assertEqual(receipt, json.loads(response["content"][0]["text"]))
                self.assertEqual((receipt["recorded"], receipt["newer_counts_preserved"]), (["forage.1"], ["material.wood"]))
                self.assertEqual((await answer(reader, "list_ingredient_counts", role))["counts"], [])
                scoped = {**role, "item_ids": ["forage.1", "forage.2"]}
                empty, visible = await asyncio.gather(*(answer(token, "list_ingredient_counts", scoped) for token in (reader, bob)))
                self.assertEqual(empty["unrecorded_item_ids"], ["forage.1", "forage.2"])
                self.assertEqual(visible["unrecorded_item_ids"], ["forage.2"])
                self.assertEqual([(row["item_id"], row["quantity"]) for row in visible["counts"]], [("forage.1", 0)])
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **kw: {"status": "ok", "data": []}):
                    target = {**role, "targets": {"forage.1": 3}}
                    mine = await answer(reader, "plan_gathering_trip", target)
                    theirs = await answer(bob, "plan_gathering_trip", target)
                self.assertIsNone(mine["items"][0]["needed"])
                self.assertEqual(theirs["items"][0]["needed"], 3)
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {
                        "status": "ok", "data": [{"id": "forage.1", "name": "Fixture reeds"}]
                        if path == "/search-index" else []}):
                    setup = {**role, "requirements": [{"name": "Fixture reeds", "quantity": 3}]}
                    mine = await answer(reader, "plan_setup_requirements", setup)
                    theirs = await answer(bob, "plan_setup_requirements", setup)
                self.assertIsNone(mine["gathering"]["items"][0]["needed"])
                self.assertEqual(theirs["gathering"]["items"][0]["needed"], 3)
                await answer(bob, "record_bag_counts", {
                    **role, "counts": {"forage.1": 4}, "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": []}):
                    pending = await answer(bob, "plan_gathering_trip", target)
                    self.assertIsNone(pending["items"][0]["needed"])
                    self.assertEqual(pending["future_counts"][0]["quantity"], 4)
                    self.assertNotIn("future_counts", await answer(reader, "plan_gathering_trip", target))
                await answer(bob, "forget_ingredient_count", {**role, "item_id": "forage.1"})
                specimen = {**role, "item_id": "critter.1"}
                await answer(bob, "record_ingredient_count", {**specimen, "quantity": 1})
                try:
                    reports = [{"reports": {"Fixture fin": "not_donated"}}]
                    ref = {"id": "critter.1", "name": "Fixture fin", "kind": "critter"}
                    with patch("petit_mcp.catalogue.fetch",
                               side_effect=lambda *a, **k: {"status": "ok", "data": [ref]}):
                        unscoped = await answer(reader, "compare_museum_reports", {"reports": reports})
                        mine = await answer(reader, "compare_museum_reports", {"reports": reports, "planet": role})
                        theirs = await answer(bob, "compare_museum_reports", {"reports": reports, "planet": role})
                    self.assertNotIn("bag", unscoped)
                    self.assertEqual(mine["bag"]["bring_from_saved_bag"], [])
                    self.assertEqual(theirs["bag"]["bring_from_saved_bag"], ["critter.1"])
                finally:
                    await answer(bob, "forget_ingredient_count", specimen)
                def gift_reference(*_):
                    return {"status": "ok", "source": "fixture", "observed_at": "2026-03-01T10:00:00Z",
                            "data": {"kind": "neighbor", "name": {"eng": "Fixture"}, "lovedGifts": [{"id": item["item_id"]}]}}
                with patch("petit_mcp.catalogue.detail", side_effect=gift_reference), patch("petit_mcp.catalogue.describe_items", return_value={}):
                    mine = await answer(reader, "plan_neighbor_gift_from_journal", {**role, "slug": "fixture"})
                    theirs = await answer(bob, "plan_neighbor_gift_from_journal", {**role, "slug": "fixture"})
                self.assertIsNone(mine["suggestion"])
                self.assertEqual(mine["check_bag_for"][0]["id"], item["item_id"])
                self.assertEqual(theirs["suggestion"]["quantity"], 8)
                dish = {**role, "entry_id": "recipe.15", "name": "Fixture tea", "category": "dishes"}
                await answer(alice, "record_collection_entry", {**dish, "state": "wanted"})
                await answer(bob, "record_collection_entry", {**dish, "state": "discovered"})
                try:
                    async def catalogue_read(path, **params):
                        if path == "/forage":
                            return {"status": "ok", "data": [{"id": "forage.5", "cooksInto": [{"id": "recipe.15"}]}]}
                        if path == "/recipe":
                            return {"status": "ok", "data": [{"id": "recipe.15", "slug": "fixture-tea"}]}
                        if path == "/entities":
                            return {"status": "ok", "data": [{"id": "recipe.15", "slug": "fixture-tea"}]}
                        if path == "/recipe/fixture-tea":
                            return {"status": "ok", "data": {"kind": "recipe", "id": "recipe.15", "dish": {"slots": [
                                {"label": "Fruit", "qty": 2, "options": [{"fits": [{"id": item["item_id"]}]}]}]}}}
                        return {"status": "ok", "data": {"sections": [{"id": "dishes", "rows": [{
                            "dish": [{"ref": "recipe.15", "name": {"eng": "Fixture tea"}}], "chef": 1}]}]}}
                    with patch("petit_mcp.catalogue.fetch", side_effect=catalogue_read):
                        mine = await answer(reader, "plan_dish_discoveries", role)
                        theirs = await answer(bob, "plan_dish_discoveries", role)
                        empty = await answer(reader, "find_dishes_from_my_bag", role)
                        prepared = await answer(bob, "find_dishes_from_my_bag", role)
                        exact = {**role, "slug": "fixture-tea"}
                        to_try = await answer(reader, "plan_recipe_from_journal", exact)
                        learned = await answer(bob, "plan_recipe_from_journal", exact)
                        filtered = {**role, "ingredient_id": "forage.5"}
                        leads = await answer(reader, "plan_dish_discoveries", filtered)
                        known = await answer(bob, "plan_dish_discoveries", filtered)
                        grade = await answer(bob, "find_dishes_from_my_bag", filtered)
                    self.assertEqual(to_try["recipe_journal"]["state"], "wanted")
                    self.assertEqual(learned["recipe_journal"]["state"], "discovered")
                    self.assertEqual(leads["dishes"][0]["ingredient_match"], "recipe_link")
                    self.assertFalse(leads["menu"]["compare_bag"])
                    self.assertEqual(leads["role"], role)
                    self.assertEqual(grade["menu"]["ingredient_id"], filtered["ingredient_id"])
                    self.assertTrue(grade["menu"]["compare_bag"])
                    self.assertEqual(known["dishes"], [])
                    self.assertEqual(grade["dishes"][0]["ingredient_match"], "unconfirmed")
                    self.assertEqual(empty["status"], "needs_bag_counts")
                    cooked, = prepared["dishes"]
                    self.assertEqual((cooked["stock_status"], cooked["journal_state"]), ("covered_by_recorded_counts", "discovered"))
                    self.assertEqual(cooked["counts_used"][0]["quantity"], 8)
                    self.assertEqual(mine["dishes"][0]["journal_state"], "wanted")
                    self.assertEqual(theirs["dishes"], [])
                finally:
                    for token in (alice, bob):
                        await answer(token, "forget_collection_entry", {**role, "entry_id": "recipe.15"})
            finally:
                await asyncio.gather(*(answer(token, "forget_ingredient_count", item) for token in (alice, bob)))

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_progress_since_a_date_uses_only_the_selected_planet_and_workspace(self):
        await CommunityJournal(self.settings).prepare()
        player = str(uuid4())
        writer, reader = self.token(player, f"{READ} {WRITE}"), self.token(player, READ)
        other = self.token(str(uuid4()), f"{READ} {WRITE}")
        role = {"uid": "42", "server": "test"}
        second_role = {**role, "server": "elsewhere"}
        async def answer(token, name, args):
            result = await self.call(token, name, args)
            self.assertFalse(result["isError"], result["content"])
            text = json.loads(result["content"][0]["text"])
            if name in {"what_should_i_do_next", "get_progress_timeline", "get_observed_changes", "get_reading_coverage"}:
                for field, value in text.items():
                    self.assertEqual(result["structuredContent"][field], value, field)
            return text
        async def share(token, planet, day, facts, source="HoYoLAB Planet Card"):
            return await answer(token, "share_planet_observation", {"card": {"source": source,
                "role": planet, "observed_at": f"2026-03-{day:02d}T12:00:00Z", "facts": facts}})
        async def compare(since=None):
            return await answer(reader, "get_observed_changes", {**role, **({"since": since} if since else {})})
        async with self.running():
            try:
                await share(other, role, 4, {"profile": {"level": 99}})
                await share(writer, second_role, 5, {"profile": {"level": 31}})
                self.assertEqual((await compare())["status"], "needs_baseline")
                await share(writer, role, 1, {"omnidex": {"collected": 5, "categories": [{"type_id": 2, "collected": 3}]}})
                self.assertEqual((await compare())["status"], "first_observation")
                await share(writer, role, 3, {"omnidex": {"collected": 9}, "profile": {"level": 4}})
                await share(writer, role, 2, {"omnidex": {"collected": 8}}, "HoYoLAB Battle Chronicle")
                dates = (await answer(reader, "get_reading_coverage", role))["sections"]
                self.assertEqual(dates["profile"]["observed_at"], "2026-03-03T12:00:00+00:00")
                self.assertEqual(dates["omnidex"], dates["profile"])
                self.assertEqual(dates["categories"], {"observed_at": "2026-03-01T12:00:00+00:00",
                                                       "source": "HoYoLAB Planet Card", "empty": False})
                self.assertIsNone(dates["neighbors"])
                self.assertEqual((await compare())["changes"][0]["delta"], 1)
                self.assertIn("may count differently", (await compare())["comparison_note"])
                cards = {**role, "source": "HoYoLAB Planet Card"}
                self.assertEqual((await answer(reader, "get_observed_changes", cards))["changes"][0]["delta"], 4)
                end = "2026-03-02T13:00:00+01:00"
                interval = {**role, "since": "2026-03-01T12:00:00Z", "until": end}
                earlier = await answer(reader, "get_observed_changes", interval)
                self.assertEqual(earlier["changes"][0]["delta"], 3)
                self.assertEqual(earlier["until"], "2026-03-02T12:00:00+00:00")
                self.assertEqual(earlier["role"], role)
                same = await answer(reader, "get_observed_changes", {**interval, **cards})
                self.assertEqual(same["status"], "no_later_observation")
                self.assertEqual(same["source_filter"], cards["source"])
                self.assertEqual((await answer(other, "get_observed_changes", interval))["status"], "no_reading_by_end")
                brief = await answer(reader, "get_returning_player_brief", {**role, "source": "HoYoLAB Battle Chronicle"})
                self.assertEqual(brief["planet_progress"]["status"], "first_observation")
                # A wanted item would also change the next-move check later in this journey.
                report = {**role, "state": "discovered", "entry_id": "fish.1", "name": "Blue fin",
                          "note": "Try my pier", "observed_at": "2026-03-02T10:00:00Z"}
                await answer(writer, "record_collection_entry", report)
                await answer(writer, "record_collection_entry", {**report, **second_role, "name": "Other pond"})
                await answer(other, "record_collection_entry", {**report, "name": "Other player"})
                # Same timestamp, clue and item ID on two planets and in a different workspace.
                clue = {"query": "PIER", "limit": 1}
                first_match = await answer(reader, "list_collection_entries", clue)
                self.assertEqual(first_match["next_offset"], 1)
                second_match = await answer(reader, "list_collection_entries", {**clue, "offset": 1})
                self.assertIsNone(second_match["next_offset"])
                self.assertEqual([(row["role"], row["name"]) for row in first_match["entries"] + second_match["entries"]],
                                 [(second_role, "Other pond"), (role, "Blue fin")])
                their_match = await answer(other, "list_collection_entries", clue)
                self.assertEqual([row["name"] for row in their_match["entries"]], ["Other player"])
                self.assertIsNone(their_match["next_offset"])
                for invalid in [{}, {**clue, "uid": role["uid"]}, {**clue, "server": role["server"]}]:
                    self.assertTrue((await self.call(reader, "list_collection_entries", invalid))["isError"])
                visit = {**role, "since": "2026-03-01T14:00:00+02:00"}
                named = await answer(reader, "get_returning_player_brief", visit)
                entries = named["collection_reports"]["entries"]
                self.assertEqual([(row["name"], row["state"]) for row in entries], [("Blue fin", "discovered")])
                self.assertNotIn("note", entries[0])
                self.assertTrue(entries[0]["has_note"])
                self.assertNotIn("Try my pier", str(named))
                note = await answer(reader, "list_collection_entries", {**role, "entry_id": entries[0]["entry_id"]})
                self.assertEqual([(row["name"], row["note"]) for row in note["entries"]], [("Blue fin", "Try my pier")])
                missing = await answer(reader, "list_collection_entries", {**role, "entry_id": "fish.10"})
                self.assertEqual(missing["entries"], [])
                exact = {**role, "since": "2026-03-02T11:00:00+01:00"}
                self.assertEqual((await answer(reader, "list_collection_entries", exact))["entries"], [])
                result = await compare("2026-03-01T14:00:00+02:00")
                self.assertEqual(result["changes"], [{"field": "omnidex.collected", "from": 5, "to": 9, "delta": 4}])
                self.assertEqual(result["only_in_earlier"], ["omnidex.categories.plants.collected"])
                self.assertEqual(result["only_in_latest"], ["profile.level"])
                self.assertEqual(result["since"], "2026-03-01T12:00:00+00:00")
                self.assertEqual(result["until"], "2026-03-03T12:00:00+00:00")
                self.assertEqual((await compare("2026-03-01T11:59:59Z"))["status"], "no_baseline_at_requested_time")
                self.assertEqual((await compare(result["until"]))["status"], "no_later_observation")
                start = {**role, "since": "2026-03-01T14:00:00+02:00", "limit": 1}
                beginning = await answer(reader, "get_progress_timeline", {**cards, "limit": 1})
                self.assertEqual(beginning["role"], role)
                self.assertEqual(beginning["source_filter"], cards["source"])
                self.assertIsNone(beginning["requested_since"])
                self.assertEqual(beginning["readings"][0]["observed_counts"]["omnidex.collected"], 5)
                self.assertEqual(beginning["next_since"], result["since"])
                first = await answer(reader, "get_progress_timeline", start)
                second = await answer(reader, "get_progress_timeline", {**start, "since": first["next_since"]})
                self.assertEqual([p["readings"][0]["changes"][0]["delta"] for p in (first, second)], [3, 1])
                filtered = await answer(reader, "get_progress_timeline", {**start, **cards})
                self.assertEqual(filtered["readings"][0]["changes"][0]["delta"], 4)
                self.assertIsNone(filtered["next_since"])
                self.assertIsNone(second["next_since"])
                other_page = await answer(other, "get_progress_timeline", start)
                self.assertIsNone(other_page["baseline_at"])
                self.assertEqual(other_page["readings"][0]["observed_counts"], {"profile.level": 99})
                prior = await answer(reader, "get_collection_progress", role)
                self.assertEqual(prior["observed_at"], result["since"])
                self.assertEqual(prior["latest_card_at"], result["until"])
                self.assertEqual(prior["unranked"][0]["collected"], 3)
                await share(other, role, 6, {"omnidex": {"categories": [{"type_id": 1, "collected": 2, "total": 5}]}})
                for day in (6, 7):
                    await share(writer, role, day, {"omnidex": {"categories": [{"type_id": 2, "collected": 4, "total": 7}]}})
                same, = (await compare())["unchanged_unfinished"]
                self.assertEqual((same["category"], same["remaining"]), ("plants", 3))
                await share(writer, role, 8, {"profile": {"level": 9}})
                plan = await answer(reader, "what_should_i_do_next", role)
                suggestion, = plan["recommendations"]
                self.assertIn("plants", suggestion["action"])
                self.assertLess(suggestion["observed_at"], suggestion["latest_card_at"])
                await share(writer, role, 9, {"omnidex": {"categories": []}})
                self.assertEqual((await answer(reader, "get_collection_progress", role))["unfinished"], [])
                for token, dishes in ((writer, 3), (other, 8)):
                    await share(token, role, 10, {"omnidex": {"categories": [{"type_id": 3, "collected": dishes, "total": 20}]}})
                await share(writer, role, 11, {"omnidex": {"score": 40}})
                table = {"sections": [{"id": "collection-milestones", "rows": [{"category": {"eng": "Dishes"}, "count": 10}]},
                                      {"id": "archivist-ranks", "rows": [{"rank": 2, "score": 50}]}]}
                options = {"sections": [{"id": "dishes", "rows": [{"chef": 1, "dish": [
                    {"ref": "recipe.1", "name": {"eng": "Broth"}}, {"ref": "recipe.2", "name": {"eng": "Tea"}}]}]}]}
                public = {"/datasets/omnidex": table, "/datasets/cooking": options, "/entities": []}
                saved = await self.http.patch("/mcp/v1/preferences", headers={"Authorization": "Bearer " + writer},
                                              json={"prioritize_reward": True})
                self.assertEqual(saved.json()["preferences"]["prioritize_reward"], True)
                await answer(writer, "record_collection_page", {**role, "state": "wanted", "category": "dishes",
                                                                "entries": {"recipe.2": "Tea"}})
                with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "data": public[path],
                                                                                     "source": "fixture"}) as fetch:
                    mine = await answer(reader, "plan_omnidex_rewards", role)
                    theirs = await answer(other, "plan_omnidex_rewards", role)
                    self.assertNotIn("reward_status", await answer(other, "what_should_i_do_next", role))
                    for token, gap, args, candidate in ((reader, 7, role, "Tea"), (other, 2, {**role, "prioritize_reward": True}, "Broth")):
                        first = await answer(token, "what_should_i_do_next", args)
                        milestone, = first["recommendations"][0]["milestones"]
                        self.assertEqual((milestone["track"], milestone["remaining"]), ("dishes", gap))
                        self.assertEqual(first["recommendations"][0]["dish_to_check"]["name"], candidate)
                        self.assertIn(candidate, first["recommendations"][0]["action"])
                    table["sections"][0]["rows"].append({"category": {"eng": "Flowers"}, "count": 10})
                    shorter = await answer(reader, "what_should_i_do_next", {**role, "subgroup_counts": {"flowers": 9}})
                    milestone, = shorter["recommendations"][0]["milestones"]
                    self.assertEqual((milestone["track"], milestone["remaining"]), ("flowers", 1))
                    self.assertNotIn("dish_to_check", shorter["recommendations"][0])
                    for call in fetch.await_args_list:
                        if call.args == ("/entities",):
                            self.assertEqual(call.kwargs, {"langs": "eng", "ids": "recipe.1,recipe.2"})
                        else:
                            self.assertIn(call.args, [("/datasets/omnidex",), ("/datasets/cooking",)])
                            self.assertEqual(call.kwargs, {"langs": "eng"})
                    public["/entities"] = [{"id": "recipe.1", "slug": "broth"}, {"id": "recipe.2", "slug": "tea"}]
                    for recipe_id, slug, item in [("recipe.1", "broth", "crop.1"), ("recipe.2", "tea", "crop.2")]:
                        public[f"/recipe/{slug}"] = {"id": recipe_id, "kind": "recipe", "dish": {"slots": [
                            {"qty": 1, "label": "Vegetable", "options": [{"fits": [{"id": item}]}]}]}}
                    for writer_token, read_token, item, expected in [(writer, reader, "crop.1", "Broth"), (other, other, "crop.2", "Tea")]:
                        await answer(writer_token, "record_bag_counts", {**role, "counts": {item: 1}})
                        plan = await answer(read_token, "what_should_i_do_next", {**role, "prioritize_reward": True})
                        dish = plan["recommendations"][0]["dish_to_check"]
                        self.assertEqual((dish["name"], dish["stock_status"]), (expected, "covered_by_recorded_counts"))
                        self.assertEqual([r["item_id"] for r in dish["counts_used"]], [item])
                        reserved = await answer(read_token, "what_should_i_do_next", {
                            **role, "prioritize_reward": True, "keep_in_bag": {item: 1}})
                        pick = reserved["recommendations"][0]["dish_to_check"]
                        self.assertNotEqual(pick["stock_status"], "covered_by_recorded_counts")
                        self.assertTrue(all(item not in slot["use"] for slot in pick["slots"]))
                        self.assertIn("reserved", pick["check"])
                        follow_up = await answer(read_token, "plan_recipe_from_journal", {
                            **role, "slug": pick["slug"], "set_aside": pick["set_aside"]})
                        self.assertEqual(follow_up["stock_comparison"]["slots"][0]["use"], {})
                self.assertEqual(mine["collection_tracks"][0]["next_threshold"]["remaining"], 7)
                self.assertEqual(theirs["collection_tracks"][0]["next_threshold"]["remaining"], 2)
                self.assertLess(mine["category_card_at"], mine["latest_card_at"])
                self.assertEqual(mine["archivist_score"]["next_threshold"]["remaining"], 10)
                self.assertIsNone(theirs["archivist_score"]["current"])
                await share(writer, role, 12, {"profile": {"tree_level": 5}})
                await share(other, role, 12, {"profile": {"tree_level": 8}})
                await share(writer, role, 13, {"profile": {"level": 42}})
                with patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
                    for token, expected in ((reader, 5), (other, 8)):
                        evidence = (await answer(token, "plan_luca_arbor", {"planet": role}))["level_evidence"]
                        self.assertEqual(evidence["level"], expected)
                        self.assertEqual(evidence["observed_at"], "2026-03-12T12:00:00+00:00")
                    choice = await answer(reader, "plan_luca_arbor", {})
                    self.assertEqual(choice["level_evidence"]["status"], "choose_planet")
                from test_achievements import TABLE
                await share(writer, role, 14, {"omnidex": {"collected": 27}})
                await share(writer, role, 15, {"omnidex": {"score": 41}})
                await share(other, role, 14, {"omnidex": {"collected": 5}})
                with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": TABLE}):
                    for token, gap in ((reader, 3), (other, 25)):
                        reply = await answer(token, "plan_achievements", {"planet": role, "query": "Omni-Curator"})
                        self.assertEqual(reply["achievements"][0]["remaining"], gap)
                        self.assertEqual(reply["achievements"][0]["evidence"]["observed_at"], "2026-03-14T12:00:00+00:00")
            finally:
                for token, item in ((writer, "crop.1"), (other, "crop.2")):
                    await answer(token, "forget_ingredient_count", {**role, "item_id": item})
                for token, planet in ((writer, role), (writer, second_role), (other, role)):
                    await answer(token, "remove_shared_planet", planet)

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_equally_important_goals_keep_the_order_they_were_added_in(self):
        journal, player = CommunityJournal(self.settings), str(uuid4())
        await journal.prepare()

        async def order():
            return [goal["title"] for goal in await journal.list(player)]

        for key, title in (("c", "Water"), ("a", "Fish"), ("b", "Bake")):
            await journal.save(player, key, title, 3, None, False)
        self.assertEqual(await order(), ["Water", "Fish", "Bake"])
        undo = await journal.delete(player, "a")
        await journal.save(player, "0", "Visit", 3, None, False)
        await journal.save(player, "c", "Water the beds", 3, None, False)
        await journal.undo_goal_deletion(player, "a", undo["undo_id"])
        self.assertEqual(await order(), ["Water the beds", "Fish", "Bake", "Visit"])

    @unittest.skipUnless(os.environ.get("PETIT_TEST_DATABASE_URL"), "requires a disposable PostgreSQL database")
    async def test_two_accounts_reusing_one_goal_id_only_see_their_own_plan(self):
        await CommunityJournal(self.settings).prepare()
        alice, bob = (self.token(str(uuid4()), f"{READ} {WRITE}") for _ in range(2))
        async def answer(token, name, arguments=None):
            result = await self.call(token, name, arguments)
            self.assertFalse(result["isError"], result["content"])
            data = json.loads(result["content"][0]["text"])
            if name in {"save_goal", "list_goals", "finish_goal", "edit_goal", "delete_goal"}:
                self.assertEqual(result["structuredContent"], data, name)
            return data
        async with self.running():
            try:
                await asyncio.gather(answer(alice, "save_goal", {"id": "garden", "title": "Plant carrots", "minutes": 5}),
                                     answer(bob, "save_goal", {"id": "garden", "title": "Place table", "minutes": 15}))
                plans = await asyncio.gather(*(answer(t, "what_should_i_do_next", {"minutes": 10}) for t in (alice, bob)))
                self.assertEqual(plans[0]["recommendations"][0]["action"], "Plant carrots")
                self.assertEqual(plans[1]["recommendations"], [])
                self.assertFalse(plans[1]["suggest_task_search"])
                self.assertEqual(plans[0]["session_plan"]["remaining_minutes"], 5)
                self.assertEqual(plans[1]["session_plan"]["remaining_minutes"], 10)
                await answer(alice, "edit_goal", {"id": "garden", "changes": {"paused": True}})
                paused = await answer(alice, "what_should_i_do_next", {"minutes": 10})
                self.assertEqual(paused["open_goals"], 0)
                self.assertTrue((await answer(alice, "list_goals"))["goals"][0]["paused"])
                self.assertNotIn("paused", (await answer(bob, "list_goals"))["goals"][0])
                await answer(alice, "edit_goal", {"id": "garden", "changes": {"paused": False}})
                await answer(alice, "save_goal", {"id": "fish", "title": "Go fishing", "priority": 1, "minutes": 8})
                first = await answer(alice, "what_should_i_do_next", {"minutes": 10})
                self.assertIn("“Go fishing” would replace “Plant carrots”", first["first_goal_previews"]["fish"])
                self.assertFalse((await answer(bob, "what_should_i_do_next", {"minutes": 10})).get("first_goal_previews"))
                await answer(alice, "delete_goal", {"id": "fish"})
                for goal_id, expected in (("garden", "completed"), ("garden", "completed"), ("absent", "not_found")):
                    self.assertEqual((await answer(alice, "finish_goal", {"id": goal_id}))["status"], expected)
                self.assertEqual((await answer(alice, "list_goals"))["goals"],
                                 [{"id": "garden", "title": "Plant carrots", "priority": 3, "minutes": 5, "done": True}])
                self.assertFalse((await answer(bob, "list_goals"))["goals"][0]["done"])
                missing = await answer(alice, "edit_goal", {"id": "missing", "changes": {"minutes": 1}})
                self.assertEqual(missing["status"], "not_found")
                for changes in ({}, {"title": " "}, {"done": None}, {"minutes": 0}, {"unknown": "value"}):
                    self.assertTrue((await self.call(alice, "edit_goal", {"id": "garden", "changes": changes}))["isError"])
                await asyncio.gather(
                    answer(alice, "edit_goal", {"id": "garden", "changes": {"minutes": 3, "done": False}}),
                    answer(alice, "edit_goal", {"id": "garden", "changes": {"note": " By the gate ", "priority": 5}}))
                updated = (await answer(alice, "list_goals"))["goals"]
                self.assertEqual(updated, [{"id": "garden", "title": "Plant carrots", "minutes": 3, "done": False,
                                            "priority": 5, "note": "By the gate"}])
                self.assertNotIn("note", (await answer(bob, "list_goals"))["goals"][0])
                mark = {"id": "garden", "changes": {"bookmark": "Lamp placed", "crafts": {"garden-bench": 1}}}
                await answer(alice, "edit_goal", mark)
                found, = (await answer(alice, "list_goals", {"query": "LAMP gate"}))["goals"]
                self.assertEqual(found["bookmark"], "Lamp placed")
                self.assertEqual(found["crafts"], {"garden-bench": 1})
                self.assertEqual((await answer(alice, "list_goals", {"goal_id": "garden"}))["goals"], [found])
                self.assertNotIn("bookmark", (await answer(bob, "list_goals", {"goal_id": "garden"}))["goals"][0])
                self.assertEqual((await answer(bob, "list_goals", {"query": "bench"}))["goals"], [])
                bench = {"status": "ok", "name": "Bench", "requirements": [
                    {"label": "Wood", "quantity": 3, "alternatives": [{"id": "item.7", "name": "Wood"}]}]}
                with patch("petit_mcp.recipes.plan", return_value=bench) as catalogue:
                    query = {"ingredient": "Wood"}
                    uses = await answer(alice, "find_goals_by_ingredient", query)
                    self.assertEqual(uses["matches"][0]["goal_id"], "garden")
                    self.assertEqual((await answer(bob, "find_goals_by_ingredient", query))["matches"], [])
                    catalogue.assert_awaited_once()
                    self.assertEqual(catalogue.await_args.args, ("garden-bench", 1, "eng"))
                    combined = {"uid": "42", "server": "garden", "goal_ids": ["garden"]}
                    plan = await answer(alice, "plan_crafting_session", combined)
                    self.assertEqual(plan["crafts_by_goal"], {"garden": {"garden-bench": 1}})
                    combined["crafts_by_recipe"] = {"garden-table": 1}
                    preview = await answer(alice, "plan_crafting_session", combined)
                    self.assertEqual(preview["crafts_by_goal"], plan["crafts_by_goal"])
                    self.assertEqual(preview["extra_crafts"], {"garden-table": 1})
                    self.assertEqual([dish["slug"] for dish in preview["recipes"]], ["garden-bench", "garden-table"])
                    refused = await self.call(bob, "plan_crafting_session", combined)
                    self.assertTrue(refused["isError"])
                    self.assertNotIn("garden-bench", str(refused))
                    self.assertEqual(catalogue.await_count, 4)
                self.assertEqual((await answer(bob, "list_goals", {"query": "lamp"}))["goals"], [])
                await answer(alice, "edit_goal", mark)
                self.assertEqual((await answer(alice, "list_goals"))["goals"], [found])
                await answer(alice, "save_goal", {"id": "garden", "title": "Harvest carrots", "minutes": 8})
                plan = await answer(alice, "what_should_i_do_next", {"minutes": 10})
                self.assertEqual(plan["recommendations"][0]["note"], "By the gate")
                self.assertEqual(plan["recommendations"][0]["bookmarked_at"], found["bookmarked_at"])
                self.assertEqual(plan["saved_goal_crafts"], {"garden": {"garden-bench": 1}})
                self.assertEqual(plan["session_plan"]["remaining_minutes"], 2)
                clear = {"id": "garden", "changes": {"minutes": None, "note": None, "bookmark": None,
                                                     "crafts": None, "title": " Plant again "}}
                for _ in range(2):
                    self.assertEqual((await answer(alice, "edit_goal", clear))["status"], "updated")
                self.assertEqual((await answer(alice, "list_goals"))["goals"],
                                 [{"id": "garden", "title": "Plant again", "priority": 3, "minutes": None, "done": False}])
                episode = {"id": "garden", "changes": {"story_entry": {"kind": "guess", "text": " Maybe a lost boot. "}}}
                await answer(alice, "edit_goal", episode)
                await answer(alice, "edit_goal", episode)
                story, = (await answer(alice, "list_goals", {"query": "lost boot"}))["goals"]
                entry, = story["story_entries"]
                self.assertEqual((entry["kind"], entry["text"]), ("guess", "Maybe a lost boot."))
                self.assertNotIn("story_entries", (await answer(bob, "list_goals", {"goal_id": "garden"}))["goals"][0])
                self.assertEqual((await answer(bob, "list_goals", {"query": "lost boot"}))["goals"], [])
                setup = {"planet": {"uid": "42", "server": "one"}, "name": "Pocket park",
                         "requirements": [{"name": "Flower Plant", "quantity": 4, "item_id": "furniture.10"}]}
                await answer(alice, "edit_goal", {"id": "garden", "changes": {"setup": setup}})
                self.assertEqual((await answer(alice, "list_goals", {"query": "flower plant"}))["goals"][0]["setup"], setup)
                self.assertNotIn("setup", (await answer(bob, "list_goals", {"goal_id": "garden"}))["goals"][0])
                self.assertEqual((await answer(bob, "plan_saved_setup_goal", {"goal_id": "garden"}))["status"], "not_found")
                wrong_planet = await answer(alice, "what_should_i_do_next", {"uid": "43", "server": "one"})
                self.assertEqual(wrong_planet["open_goals"], 0)
                selected = await answer(alice, "what_should_i_do_next", {"uid": "42", "server": "one"})
                self.assertEqual(selected["saved_goal_setups"], {"garden": setup})
                await answer(alice, "edit_goal", {"id": "garden", "changes": {"setup": None}})
                self.assertNotIn("setup", (await answer(alice, "list_goals"))["goals"][0])
                await answer(alice, "delete_goal", {"id": "garden"})
                self.assertEqual((await answer(alice, "list_goals"))["goals"], [])
                self.assertEqual((await answer(bob, "list_goals"))["goals"][0]["title"], "Place table")
                card = {"role": {"uid": "42", "server": "test"}, "source": "HoYoLAB Planet Card",
                        "observed_at": "2026-01-02T00:00:00Z", "facts": {"omnidex": {"collected": "8",
                            "categories": [{"type_id": 2, "collected": 4, "total": 5},
                                           {"type_id": 1, "collected": 2, "total": 30}]}}}
                other_workspace = (await answer(bob, "get_workspace"))["workspace_id"]
                mismatch = await self.call(alice, "share_planet_observation", {"card": card, "expected_workspace": other_workspace})
                self.assertTrue(mismatch["isError"])
                with TemporaryDirectory() as local:
                    login = CollectorLogin(Path(local) / "login.sqlite3", self.settings.resource, FixtureVault())
                    self.http.headers["Authorization"] = "Bearer " + alice
                    async with streamable_http_client(self.settings.resource, http_client=self.http) as (read, write, _):
                        async with ClientSession(read, write) as session:
                            await session.initialize()
                            submitted = SubmittedCard.model_validate(card)
                            self.assertEqual(await share_to_workspace(session, login, submitted, lambda *_: False), "cancelled")
                            self.assertEqual((await answer(alice, "list_planets"))["roles"], [])
                            self.assertEqual(await share_to_workspace(session, login, submitted, lambda *_: True), "saved")
                            self.assertEqual(await share_to_workspace(session, login, submitted,
                                lambda *_: self.fail("An approved share prompted again")), "already_saved")
                status_args = {"planet": card["role"], "reason": "no_complete_observation", "expected_workspace": other_workspace}
                self.assertTrue((await self.call(alice, "report_collector_failure", status_args))["isError"])
                self.assertEqual((await answer(bob, "report_collector_failure", status_args))["status"], "no_shared_reading")
                status_args["expected_workspace"] = (await answer(alice, "get_workspace"))["workspace_id"]
                self.assertEqual((await answer(alice, "report_collector_failure", status_args))["status"], "reported")
                saved = await answer(alice, "get_saved_planet", card["role"])
                self.assertEqual(saved["last_reported_failure"]["reason"], "no_complete_observation")
                self.assertEqual((await answer(bob, "list_planets"))["roles"], [])
                self.assertEqual((await answer(bob, "get_saved_planet", card["role"]))["status"], "no_saved_observation")
                self.assertEqual((await answer(alice, "get_saved_planet", card["role"]))["facts"]["omnidex"]["collected"], 8)
                self.assertIsNotNone((await answer(alice, "get_saved_planet", card["role"]))["first_received_at"])
                suggestion = (await answer(alice, "what_should_i_do_next"))["recommendations"][0]
                self.assertEqual(suggestion["source"], "player-shared collector reading")
                self.assertIn("plants", suggestion["action"])
                ranking = await answer(alice, "get_collection_progress", {**card["role"], "focus": "least_complete"})
                self.assertEqual(ranking["unfinished"][0]["category"], "creatures")
                self.assertEqual((await answer(bob, "get_collection_progress", card["role"]))["status"], "no_saved_observation")
                rare = await answer(alice, "what_should_i_do_next", {"collection_focus": "least_complete"})
                self.assertIn("creatures", rare["recommendations"][0]["action"])
                for day, category, name in [(1, "plants", "Mint"), (2, "creatures", "Koi")]:
                    await answer(alice, "record_collection_entry", {**card["role"], "entry_id": "local." + name.lower(),
                                 "name": name, "category": category, "state": "wanted", "observed_at": f"2026-01-0{day}T08:00:00Z"})
                nearest = await answer(alice, "what_should_i_do_next")
                self.assertEqual(nearest["recommendations"][0]["entry_id"], "local.mint")
                other = await answer(alice, "what_should_i_do_next", {"collection_focus": "least_complete"})
                self.assertEqual(other["recommendations"][0]["entry_id"], "local.koi")
                self.assertFalse(any("entry_id" in row for row in (await answer(bob, "what_should_i_do_next"))["recommendations"]))
                for key in ["local.mint", "local.koi"]:
                    await answer(alice, "forget_collection_entry", {**card["role"], "entry_id": key})
                self.assertEqual((await answer(bob, "remove_shared_planet", card["role"]))["removed_observations"], 0)
                second = {**card, "facts": {"profile": {"level": 9}}}
                self.assertEqual((await answer(bob, "share_planet_observation", {"card": second}))["status"], "saved")
                self.assertEqual((await answer(alice, "remove_shared_planet", card["role"]))["removed_observations"], 1)
                self.assertEqual((await answer(bob, "get_saved_planet", card["role"]))["facts"], second["facts"])
                self.assertEqual((await answer(bob, "remove_shared_planet", card["role"]))["removed_observations"], 1)
            finally:
                await asyncio.gather(*(answer(t, "delete_goal", {"id": "garden"}) for t in (alice, bob)))
