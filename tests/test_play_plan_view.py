"""Exercise the companion cards in an isolated browser with real local MCP resources."""

import asyncio
from datetime import UTC, datetime, timedelta
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch
from uuid import uuid4

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from petit_mcp import daily_tasks, farming, gathering, hunting, omnidex_rewards, price_history, seed_shopping, shop_stock, snowfall, visits
from petit_mcp.harvest import HarvestStack
from petit_mcp.ingredients import PlanetRole
from petit_mcp.journal import Journal
from petit_mcp.market import include_price_watches
from petit_mcp.server import (find_goals_by_ingredient, narrow_creature_sighting, plan_crafting_session, plan_creature_outing,
                              plan_seed_shopping, plan_snowfall_keepsake, what_should_i_do_next)


def save_visits(state):
    book = Journal(Path(state) / "companion.sqlite3")
    for day in (1, 2, 3):
        stamp = f"2026-03-0{day}T08:00:00Z"
        for server in ("garden", "hill"):
            facts = {"profile": {"level": day if server == "hill" else 9}}
            facts["omnidex"] = {"categories": [{"type_id": 2, "collected": 3, "total": 10}]}
            if day != 3:
                entries = [{"name": "Aster"}, {}] if day == 1 else [{"name": "Rue"}]
                entries.append({"name": "Linden", "favor_level": day - 1})
                facts["neighbors"] = {"entries": entries}
            book.remember({"role": {"uid": "42", "server": server}, "observed_at": stamp,
                           "source": "HoYoLAB Battle Chronicle" if day == 3 else "HoYoLAB Planet Card", "facts": facts})
        if day != 2:
            shop = {"kind": "shop", "source": "Starmigo", "observed_at": stamp, "facts": {
                "crops": [{"id": 1, "name": "Wheat", "unit_price": 10 + day}],
                "crop_refresh_end_unix": int(datetime.fromisoformat(stamp).timestamp()) + 3600,
                "seeds": [{"id": None}] if day == 1 else [{"id": 2, "name": "Mint"}]}}
            with book.open() as db:
                price_history.remember(db, shop)
                if day == 1:
                    price_history.remember(db, {**shop, "observed_at": "2026-03-01T08:30:00Z"})
                shop_stock.remember(db, shop_stock.from_shop(shop))


async def check_code_copy(frame, code, *, denied=False):
    """Keep clipboard interaction inside the fixture, including hosts that refuse writes."""
    button = frame.get_by_role("button", name="Copy code for " + code, exact=True)
    await button.evaluate("""(button, denied) => {
        window.copiedCodes = [];
        Object.defineProperty(navigator, "clipboard", {configurable: true, value: {
            writeText: async value => {
                if (denied) throw new DOMException("Fixture", "NotAllowedError");
                window.copiedCodes.push(value);
            }
        }});
    }""", denied)
    await button.click()
    if denied:
        await frame.get_by_text("Use your device’s Copy command for the code.", exact=True).wait_for()
        assert await button.evaluate("() => window.getSelection().toString()") == code
        assert not await frame.get_by_text("Copied " + code + ".", exact=True).count()
    else:
        await frame.get_by_text("Copied " + code + ".", exact=True).wait_for()
    assert await button.evaluate("() => window.copiedCodes") == ([] if denied else [code])


async def browser_specimen(recipe_preview: Path | None = None):
    from playwright.async_api import async_playwright

    with TemporaryDirectory() as state:
        entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
        args = [entry, "serve"] if entry else ["-m", "petit_mcp.server"]
        params = StdioServerParameters(command=sys.executable, args=args, env={"PETIT_STATE_DIR": state})
        async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
            await client.initialize()
            source = (await client.read_resource("ui://petit-planet/play-plan-v1.html")).contents[0].text
            start = await client.call_tool("what_should_i_do_next", {"minutes": 10})
            assert not start.isError and start.structuredContent["suggest_task_search"]
            for server, count in [("garden", 4), ("hill", 9)]:
                saved = await client.call_tool("record_bag_counts", {"uid": "42", "server": server, "counts": {"crop.1": count}})
                assert not saved.isError
            original = {"minutes": 15, "keep_in_bag": {"crop.1": 10}}
            result = await client.call_tool("what_should_i_do_next", original)
            assert not result.isError
            async with async_playwright() as pw:
                context = await pw.chromium.launch_persistent_context(str(Path(state) / "view-browser"),
                    channel="msedge" if sys.platform == "win32" else "chrome", headless=True,
                    viewport={"width": 390, "height": 844})
                try:
                    page = await context.new_page()
                    await page.clock.install()
                    await page.set_content("""<style>body{margin:0}iframe{width:100%;height:100vh;border:0}</style>
                        <script>window.requests=[]; window.capabilities={serverTools:{},message:{text:{}},updateModelContext:{structuredContent:{}}};
                        onmessage=e=>{const m=e.data;if(m.method==='ui/initialize')e.source.postMessage({
                          jsonrpc:'2.0',id:m.id,result:{hostCapabilities:capabilities}},'*');
                          else if(m.method==='ui/notifications/initialized')window.ready=true;
                          else if(['tools/call','ui/update-model-context','ui/message','ui/open-link'].includes(m.method))requests.push(m)}
                        </script><iframe sandbox="allow-scripts allow-same-origin"></iframe>""")
                    iframe = page.locator("iframe")
                    async def deliver(**message):
                        await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", **message})

                    async def answer_tool(name, arguments):
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        assert request["params"] == {"name": name, "arguments": arguments}, request
                        response = await client.call_tool(name, arguments)
                        assert not response.isError, response.content
                        await deliver(id=request["id"], result={"structuredContent": response.structuredContent})

                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    frame = page.frame_locator("iframe")
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": result.structuredContent})
                    await frame.get_by_text("Tell your assistant which UID and server to use.").wait_for()
                    assert await frame.get_by_role("button").count() == 0
                    assert not await frame.locator("#duration").is_visible()
                    assert not await frame.locator("#counts").is_visible()
                    assert not await frame.locator("#round").is_visible()
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"minutes": 10}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": start.structuredContent})
                    await frame.get_by_role("searchbox", name="Task, objective or board").wait_for()
                    assert "one activity on two task boards" in await frame.locator("h1").inner_text()
                    assert await page.evaluate("requests.length") == 0
                    await deliver(method="ui/notifications/tool-input", params={"arguments": original})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": result.structuredContent})
                    pick = frame.get_by_role("button", name="42 · hill")
                    await pick.focus()
                    assert await frame.locator("#journal-notes").is_visible()
                    await page.keyboard.press("Enter")
                    await page.wait_for_function("requests.length === 1")
                    attempt = await page.evaluate("requests[0]")
                    await deliver(id=attempt["id"], error={"code": -32603, "message": "Fixture unavailable"})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    await pick.click()
                    await page.wait_for_function("requests.length === 2")
                    request = await page.evaluate("requests[1]")
                    assert request["params"] == {"name": "what_should_i_do_next", "arguments": {**original, "uid": "42", "server": "hill"}}
                    answer = await client.call_tool(**request["params"])
                    assert answer.structuredContent["recorded_harvest"]["status"] == "all_reserved"
                    await deliver(id=request["id"], result={"structuredContent": answer.structuredContent})
                    await frame.locator("#planet-status").filter(has_text="Showing").wait_for()
                    assert await pick.get_attribute("aria-pressed") == "true"
                    await frame.get_by_text("What to keep before selling").click()
                    assert "keep 9 of 9 counted" in await frame.locator("#bag").inner_text()
                    assert "1 short of your minimum of 10" in await frame.locator("#bag").inner_text()
                    await page.wait_for_function("requests.length === 3")
                    assert await page.evaluate("requests[2].params.structuredContent") == {
                        "selected_planet": {"uid": "42", "server": "hill"}, "visit_minutes": 15}
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 4")
                    second = await page.evaluate("requests[3]")
                    assert second["params"]["arguments"] == {**original, "uid": "42", "server": "garden"}
                    answer = await client.call_tool(**second["params"])
                    await deliver(id=second["id"], result={"structuredContent": answer.structuredContent})
                    await frame.locator("#planet-status").filter(has_text="Showing").wait_for()
                    await frame.get_by_text("What to keep before selling").click()
                    assert "keep 4 of 4 counted" in await frame.locator("#bag").inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await page.wait_for_function("requests.length === 5")

                    # A workspace may have a useful next step even before the first goal.
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": [], "action": "Choose a dish to cook.",
                        "reading_times": {"shop": "2026-03-01T10:00:00Z", "seed_list": "2026-03-01T10:00:00Z",
                                          "neighbors": "2026-02-25T10:00:00Z"},
                        "home_crop_period": {"observed_at": "2026-03-01T10:00:00Z", "period_ends_unix": 1772362800,
                                             "period_expired": True},
                        "refresh_warnings": {"market": {"action": "Sign in again.",
                            "finished_at": "2026-03-01T10:15:00Z", "observed_at": "2026-03-01T10:00:00Z"}},
                        "birthday_plan": {"message": "Share a roster for this planet to check birthdays."}}})
                    await frame.get_by_role("heading", name="Choose a dish to cook.").wait_for()
                    assert "Share a roster" in await frame.locator("#first").inner_text()
                    refresh_notice = await frame.get_by_text("Market refresh failed at ", exact=False).inner_text()
                    assert " · Saved " in refresh_notice and "Sign in again." in refresh_notice
                    assert "Home crop bids have expired." in await frame.locator("#first").inner_text()
                    dates = frame.get_by_role("group", name="Readings used in this plan")
                    assert "Read Shop, Seed board · " in await dates.inner_text()
                    assert "Read Neighbors" in await dates.inner_text()
                    assert not await frame.locator("#planet-picker").is_visible()
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": [{"action": "Choose a shop for this bag."}],
                        "recorded_harvest": {"labels": ["garden", "orchard"]}}})
                    await frame.get_by_role("button", name="orchard").click()
                    assert "Share a roster" not in await frame.locator("#first").inner_text()
                    assert "Market refresh failed" not in await frame.locator("#first").inner_text()
                    assert "Home crop bids have expired." not in await frame.locator("#first").inner_text()
                    assert not await dates.is_visible()
                    await page.wait_for_function("requests.length === 6")
                    assert await page.evaluate("requests[5].params.arguments") == {
                        **original, "uid": "42", "server": "garden", "shop_label": "orchard"}

                    for goal, duration, priority in [("Plant fruit", 12, 5), ("Water seedlings", 4, 3)]:
                        added = await client.call_tool("save_goal", {"id": goal.split()[0].lower(), "title": goal,
                                                                    "minutes": duration, "priority": priority})
                        assert not added.isError
                    saved = await client.call_tool("edit_goal", {"id": "plant", "changes": {"bookmark": "Pears by the gate."}})
                    assert not saved.isError
                    options = {**original, "server": "garden", "uid": "42"}
                    # The bookmark doesn't fit. Reuse this visit's other edits and keep the saved times.
                    await page.evaluate("window.beforeResume=requests; window.requests=[]")
                    brief = {**options, "minutes": 5, "visit_estimates": {"water": 3}}
                    # The player chose a goal before noticing it would take longer than this visit.
                    preferred = {**brief, "first_goal_id": "plant"}
                    deferred = await client.call_tool("what_should_i_do_next", preferred)
                    assert not deferred.isError
                    await deliver(method="ui/notifications/tool-input", params={"arguments": preferred})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": deferred.structuredContent})
                    choice = frame.locator("#first-choice")
                    await choice.get_by_text("Pears by the gate.", exact=True).wait_for()
                    await frame.get_by_role("heading", name="Water seedlings").wait_for()
                    await choice.get_by_text("Finish goal · Water seedlings", exact=True).wait_for()
                    assert not await choice.get_by_role("button", name="Resume this visit").count()
                    step = choice.get_by_label("Minutes to resume Plant fruit")
                    await step.fill("6")
                    await choice.get_by_role("button", name="Use for this visit").click()
                    assert await page.evaluate("requests.length") == 0
                    await step.fill("4")
                    await choice.get_by_role("button", name="Use for this visit").click()
                    await answer_tool("what_should_i_do_next", {**preferred, "visit_estimates": {"water": 3, "plant": 4}})
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    await frame.locator("#first").get_by_text("Pears by the gate.", exact=True).wait_for()
                    assert not await step.count()
                    await page.wait_for_function("requests.length === 1")
                    assert await page.evaluate("requests.shift().params.structuredContent.first_goal_status") == "scheduled"
                    short = await client.call_tool("what_should_i_do_next", brief)
                    await deliver(method="ui/notifications/tool-input", params={"arguments": brief})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": short.structuredContent})
                    resume = frame.get_by_role("button", name="Resume this visit")
                    duration = frame.get_by_role("spinbutton", name="Minutes to resume Plant fruit")
                    await duration.fill("6")
                    await resume.click()
                    assert await page.evaluate("requests.length") == 0
                    await duration.fill("4")
                    await resume.click()
                    await page.wait_for_function("requests.length === 1")
                    attempt = await page.evaluate("requests[0]")
                    assert attempt["params"]["arguments"] == {
                        **brief, "first_goal_id": "plant", "visit_estimates": {"water": 3, "plant": 4}}
                    resumed = await client.call_tool(**attempt["params"])
                    await deliver(id=attempt["id"], result={"structuredContent": resumed.structuredContent})
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    assert "4 of 5 min" in await frame.locator("#time").inner_text()
                    assert not await resume.is_visible()
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.first_goal_status") == "scheduled"
                    await page.evaluate("window.requests=window.beforeResume")
                    full = await client.call_tool("what_should_i_do_next", options)
                    await deliver(method="ui/notifications/tool-input", params={"arguments": options})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": full.structuredContent})
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    await frame.get_by_text("Pears by the gate.", exact=True).wait_for()
                    assert await frame.get_by_text("Where you left it ·").is_visible()
                    assert not await frame.get_by_role("searchbox", name="Task, objective or board").is_visible()
                    # Return to the same plan after trying a different first move with no journal edits.
                    await page.evaluate("window.beforeSkip=requests; window.requests=[]")
                    await frame.get_by_text("Choose a first goal", exact=True).click()
                    picker = frame.get_by_role("combobox", name="First goal for this visit")
                    order_preview = frame.locator("#first-choice").get_by_role("status")
                    await picker.select_option("plant")
                    assert await order_preview.inner_text() == "Already first in this plan."
                    await picker.select_option("water")
                    assert "“Water seedlings” would replace “Plant fruit”" in await order_preview.inner_text()
                    assert "11 min free instead of 3" in await order_preview.inner_text()
                    assert await frame.get_by_role("heading", name="Plant fruit").is_visible()
                    assert "12 of 15 min" in await frame.locator("#time").inner_text()
                    assert await page.evaluate("requests.length") == 0
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="Try this goal first").click()
                    await page.wait_for_function("requests.length === 1")
                    preference = await page.evaluate("requests[0]")
                    assert preference["params"]["arguments"] == {**options, "first_goal_id": "water"}
                    preferred = await client.call_tool(**preference["params"])
                    await deliver(id=preference["id"], result={"structuredContent": preferred.structuredContent})
                    await frame.get_by_role("heading", name="Water seedlings").wait_for()
                    assert "4 of 15 min" in await frame.locator("#time").inner_text()
                    assert "“Water seedlings” takes the place of “Plant fruit”" in await frame.locator("#first-choice").inner_text()
                    assert "8 more minutes free" in await frame.locator("#first-choice").inner_text()
                    await frame.get_by_text("Choose a first goal", exact=True).click()
                    await picker.select_option("plant")
                    assert "“Plant fruit” would replace “Water seedlings”" in await order_preview.inner_text()
                    assert "3 min free instead of 11" in await order_preview.inner_text()
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.first_goal_status") == "scheduled"
                    await frame.get_by_role("button", name="Use usual goal order").click()
                    await page.wait_for_function("requests.length === 3")
                    usual = await page.evaluate("requests[2]")
                    assert usual["params"]["arguments"] == {**options, "first_goal_id": None}
                    restored = await client.call_tool(**usual["params"])
                    assert restored.structuredContent == full.structuredContent
                    await deliver(id=usual["id"], result={"structuredContent": restored.structuredContent})
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    assert "takes the place" not in await frame.locator("#first-choice").inner_text()
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    await page.wait_for_function("requests.length === 4")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": options})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": full.structuredContent})
                    await page.evaluate("window.requests=[]")
                    skip = frame.get_by_role("button", name="Skip goal for now")
                    await skip.click()
                    await page.wait_for_function("requests.length === 1")
                    alternate = await page.evaluate("requests[0]")
                    assert alternate["params"] == {"name": "what_should_i_do_next",
                                                   "arguments": {**options, "skip_goal_ids": ["plant"]}}
                    assert await skip.is_disabled()
                    await deliver(id=alternate["id"], result={"structuredContent": full.structuredContent})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    await skip.click()
                    await page.wait_for_function("requests.length === 2")
                    retry = await page.evaluate("requests[1]")
                    alternate_plan = await client.call_tool(**retry["params"])
                    await deliver(id=retry["id"], result={"structuredContent": alternate_plan.structuredContent})
                    await frame.get_by_role("heading", name="Water seedlings").wait_for()
                    assert "Plant fruit" in await frame.locator("#skipped").inner_text()
                    assert "4 of 15 min" in await frame.locator("#time").inner_text()
                    await page.wait_for_function("requests.length === 3")
                    assert await page.evaluate("requests[2].params.structuredContent.skip_goal_ids") == ["plant"]
                    await frame.get_by_role("button", name="Bring back").click()
                    await page.wait_for_function("requests.length === 4")
                    undo = await page.evaluate("requests[3]")
                    assert undo["params"]["arguments"] == {**options, "skip_goal_ids": []}
                    restored = await client.call_tool(**undo["params"])
                    await deliver(id=undo["id"], result={"structuredContent": restored.structuredContent})
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    await page.wait_for_function("requests.length === 5")
                    assert await page.evaluate("requests[4].params.structuredContent.skip_goal_ids") == []
                    # The 4-minute goal misses by one minute. Try a shorter visit without editing its saved time.
                    times = frame.locator("#deferred")
                    await times.locator("summary").click()
                    amount = times.get_by_role("spinbutton", name="Minutes for one goal")
                    assert await amount.input_value() == "4"
                    await amount.fill("3")
                    await amount.press("Enter")
                    await page.wait_for_function("requests.length === 6")
                    adjust = await page.evaluate("requests[5]")
                    assert adjust["params"]["arguments"] == {**options, "skip_goal_ids": [], "visit_estimates": {"water": 3}}
                    assert await amount.is_disabled()
                    await deliver(id=adjust["id"], result={"structuredContent": full.structuredContent})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    await times.get_by_role("button", name="Try estimate").click()
                    await page.wait_for_function("requests.length === 7")
                    retry = await page.evaluate("requests[6]")
                    adjusted = await client.call_tool(**retry["params"])
                    await deliver(id=retry["id"], result={"structuredContent": adjusted.structuredContent})
                    await times.get_by_text("Water seedlings · 3 min this visit").wait_for()
                    assert await amount.input_value() == "3"
                    assert await times.get_by_role("combobox").input_value() == "water"
                    assert "15 of 15 min" in await frame.locator("#time").inner_text()
                    await page.wait_for_function("requests.length === 8")
                    assert await page.evaluate("requests[7].params.structuredContent.visit_estimates") == {"water": 3}
                    await times.get_by_role("button", name="Use saved estimates").click()
                    await page.wait_for_function("requests.length === 9")
                    reset = await page.evaluate("requests[8]")
                    assert reset["params"]["arguments"]["visit_estimates"] == {}
                    back = await client.call_tool(**reset["params"])
                    await deliver(id=reset["id"], result={"structuredContent": back.structuredContent})
                    await times.get_by_text("Water seedlings · 4 min, exceeds remaining time").wait_for()
                    await page.wait_for_function("requests.length === 10")
                    assert await page.evaluate("requests[9].params.structuredContent.visit_estimates") == {}
                    # A visit can have estimates without a budget, including one for a skipped goal.
                    untimed = {"uid": "42", "server": "garden", "skip_goal_ids": ["water"],
                               "visit_estimates": {"water": 3, "plant": 8}}
                    trial = await client.call_tool("what_should_i_do_next", untimed)
                    assert not trial.isError and trial.structuredContent["session_plan"] is None
                    await deliver(method="ui/notifications/tool-input", params={"arguments": untimed})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": trial.structuredContent})
                    restore = times.get_by_role("button", name="Use saved time for Plant fruit")
                    await restore.wait_for()
                    assert await amount.input_value() == "8"
                    await restore.click()
                    await page.wait_for_function("requests.length === 11")
                    partial = await page.evaluate("requests[10]")
                    assert partial["params"]["arguments"] == {**untimed, "visit_estimates": {"water": 3}}
                    assert await restore.is_disabled()
                    remaining = await client.call_tool(**partial["params"])
                    await deliver(id=partial["id"], result={"structuredContent": remaining.structuredContent})
                    await page.wait_for_function("requests.length === 12")
                    assert await page.evaluate("requests[11].params.structuredContent.visit_estimates") == {"water": 3}
                    assert await amount.input_value() == "12"
                    assert await times.get_by_text("Water seedlings · 3 min this visit").is_visible()
                    assert not await restore.count()
                    await times.locator("summary").click()
                    await deliver(method="ui/notifications/tool-input", params={"arguments": options})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": full.structuredContent})
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    assert not await frame.locator("#visit-change").inner_text()
                    await page.evaluate("window.requests=window.beforeSkip")
                    minutes = frame.get_by_role("spinbutton", name="Minutes for this visit")
                    assert await minutes.input_value() == "15"
                    await minutes.fill("0")
                    await frame.get_by_role("button", name="Replan").click()
                    assert await minutes.evaluate("e => !e.validity.valid")
                    await minutes.fill("5")
                    await minutes.press("Enter")
                    await page.wait_for_function("requests.length === 7")
                    shorter = await page.evaluate("requests[6]")
                    assert shorter["params"] == {"name": "what_should_i_do_next", "arguments": {**options, "minutes": 5}}
                    await deliver(id=shorter["id"], result={"structuredContent": full.structuredContent})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    await frame.get_by_role("button", name="Replan").click()
                    await page.wait_for_function("requests.length === 8")
                    retry = await page.evaluate("requests[7]")
                    short = await client.call_tool(**retry["params"])
                    await deliver(id=retry["id"], result={"structuredContent": short.structuredContent})
                    await frame.get_by_role("heading", name="Water seedlings").wait_for()
                    assert "4 of 5 min" in await frame.locator("#time").inner_text()
                    await frame.get_by_text(
                        "Added “Water seedlings” to this visit. Left “Plant fruit” out of this visit.", exact=True).wait_for()
                    await page.wait_for_function("requests.length === 9")
                    assert await page.evaluate("requests[8].params.structuredContent") == {
                        "selected_planet": {"uid": "42", "server": "garden"}, "visit_minutes": 5}
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")

                    await frame.get_by_role("button", name="Try 12 minutes").click()
                    await page.wait_for_function("requests.length === 10")
                    longer = await page.evaluate("requests[9]")
                    assert longer["params"]["arguments"] == {**options, "minutes": 12}
                    alternative = await client.call_tool(**longer["params"])
                    await deliver(id=longer["id"], result={"structuredContent": alternative.structuredContent})
                    await frame.get_by_role("heading", name="Plant fruit").wait_for()
                    await frame.get_by_text(
                        "Added “Plant fruit” to this visit. Left “Water seedlings” out of this visit.", exact=True).wait_for()
                    await page.wait_for_function("requests.length === 11")
                    assert await page.evaluate("requests[10].params.structuredContent.visit_minutes") == 12
                    await frame.get_by_text("With 4 more minutes, keep all scheduled goals and add “Water seedlings”.").wait_for()
                    await frame.get_by_role("button", name="Try 16 minutes").click()
                    await page.wait_for_function("requests.length === 12")
                    both = await page.evaluate("requests[11]")
                    assert both["params"]["arguments"] == {**options, "minutes": 16}
                    expanded = await client.call_tool(**both["params"])
                    assert expanded.structuredContent["session_plan"]["ordered_goal_ids"] == ["plant", "water"]
                    await deliver(id=both["id"], result={"structuredContent": expanded.structuredContent})
                    await page.wait_for_function("requests.length === 13")
                    assert await page.evaluate("requests[12].params.structuredContent.visit_minutes") == 16
                    assert "16 of 16 min" in await frame.locator("#time").inner_text()
                    await frame.get_by_text("Added “Water seedlings” to this visit.", exact=True).wait_for()
                    assert not await frame.locator("#longer-visit button").count()
                    await page.evaluate("requests.splice(9)")

                    # Exercise the actual checklist matcher and reward projection with an offline public table.
                    table = {"sections": [
                        {"id": "footprints", "rows": [
                            {"task": {"eng": "Wheel"}, "goal": {"eng": "Play the wheel"}, "set": 1},
                            {"task": {"eng": "Garden"}, "goal": {"eng": "Pick pears"}, "set": 2},
                            {"task": {"eng": "Garden"}, "goal": {"eng": "Water trees"}, "set": 3}]},
                        {"id": "mingle", "rows": [{"task": {"eng": "Play the wheel"},
                                                  "reward": [{"name": {"eng": "Jelly"}, "qty": 2}]}]},
                        {"id": "bazaar-first-rewards", "rows": [{"count": 3, "reward": [
                            {"name": {"eng": "Ticket"}, "qty": 1}]}]}]}
                    checklist = daily_tasks.Checklist(tasks=[{"board": "footprints", "title": "Wheel"},
                        {"board": "mingle", "title": "Play the wheel"}, {"board": "footprints", "title": "Garden"}],
                        bazaar_first_completed=2)
                    rows = []
                    with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                        boards = await daily_tasks.include(rows, checklist, "eng")
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": rows, "daily_plan": boards}})
                    await frame.get_by_text("Your task boards").click()
                    tasks = await frame.locator("#checklist").inner_text()
                    assert "Footprints · Wheel · Set 1" in tasks and "Mingle · Play the wheel · 2 × Jelly" in tasks
                    assert "Pick pears · Set 2" in tasks and "Water trees · Set 3" in tasks
                    assert "1 more to reach 3 · 1 × Ticket" in tasks
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    assert await frame.locator("#checklist button").count() == 0

                    prior_requests = await page.evaluate("requests.length")
                    report = checklist.model_dump(exclude_none=True)
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"checklist": report, "minutes": 10}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": rows, "daily_plan": boards}})
                    async def revise(label, index=None, **change):
                        before = await page.evaluate("requests.length")
                        await frame.get_by_role("button", name=label).click()
                        await page.wait_for_function("n => requests.length === n + 1", arg=before)
                        call = await page.evaluate("requests.at(-1)")
                        if index is None:
                            report.update(change)
                        else:
                            report["tasks"][index].update(change)
                        assert call["params"] == {"name": "what_should_i_do_next",
                                                   "arguments": {"checklist": report, "minutes": 10}}
                        suggestions = []
                        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                            revised = await daily_tasks.include(suggestions, daily_tasks.Checklist(**report), "eng")
                        await deliver(id=call["id"], result={"structuredContent": {
                            "recommendations": suggestions, "daily_plan": revised, "session_plan": {
                                "planned_minutes": 0, "remaining_minutes": 10, "available_minutes": 10}}})
                        await page.wait_for_function("n => requests.length === n + 2", arg=before)
                        assert await page.evaluate("requests.at(-1).params.structuredContent") == {
                            "visit_minutes": 10, "checklist": report}

                    await revise("Use set 3 · Footprints · Garden", 2, set_number=3)
                    assert "Pick pears" not in await frame.locator("#checklist").inner_text()
                    await revise("Mark done · Footprints · Wheel", 0, done=True)
                    assert await frame.get_by_role("button", name="Mark done · Mingle").is_visible()
                    await revise("Mark done · Mingle", 1, done=True)
                    assert await frame.locator("h1").inner_text() == "Water trees"
                    await revise("Reopen · Footprints · Wheel", 0, done=False)
                    assert await frame.locator("h1").inner_text() == "Play the wheel"
                    total = frame.get_by_role("spinbutton", name="Completed total on the First Bazaar board")
                    assert await total.input_value() == "2"
                    await total.fill("0")
                    await revise("Update total", bazaar_first_completed=0)
                    assert "3 more to reach 3" in await frame.locator("#checklist").inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_text("Find tasks for this visit").click()
                    query = frame.get_by_role("searchbox", name="Task, objective or board")
                    await query.fill("wheel")
                    await query.press("Enter")
                    await page.wait_for_function("requests.at(-1).params.name === 'search_daily_tasks'")
                    search = await page.evaluate("requests.at(-1)")
                    assert search["params"]["arguments"] == {"query": "wheel", "language": "eng"}
                    await deliver(id=search["id"], result={"structuredContent": {"status": "rate_limited"}})
                    await frame.get_by_text("Couldn’t load the task guide.", exact=False).wait_for()
                    assert await query.input_value() == "wheel"
                    await frame.get_by_role("button", name="Search", exact=True).click()
                    await page.wait_for_function("id => requests.at(-1).id !== id", arg=search["id"])
                    with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                        hits = await daily_tasks.search("wheel", "eng")
                    await deliver(id=await page.evaluate("requests.at(-1).id"), result={"structuredContent": hits})
                    assert await frame.get_by_role("checkbox", name="Footprints · Wheel", exact=False).is_disabled()
                    assert await frame.get_by_role("checkbox", name="Mingle", exact=False).is_disabled()

                    # Start without a board, add two matching counters in one replan, then remove just one.
                    visit = {"minutes": 10, "language": "deu"}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": visit})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": [{"action": "Choose an activity."}]}})
                    await frame.get_by_role("heading", name="Choose an activity.").wait_for()
                    await frame.get_by_text("Find tasks for this visit").click()
                    await frame.get_by_role("button", name="Find shared objectives").click()
                    await page.wait_for_function("requests.at(-1).params.arguments?.language === 'deu'")
                    search = await page.evaluate("requests.at(-1)")
                    assert search["params"]["arguments"] == {"shared_only": True, "language": "deu"}
                    table["sections"][0]["rows"].append({"task": {"eng": "Wheel"},
                                                        "goal": {"eng": "Play the wheel"}, "set": 3})
                    with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                        hits = await daily_tasks.search(None, "deu", shared_only=True)
                    await deliver(id=search["id"], result={"structuredContent": hits})
                    wheels = frame.get_by_role("checkbox", name="Footprints · Wheel")
                    await wheels.nth(1).check()
                    assert not await wheels.first.is_checked()
                    await frame.get_by_role("checkbox", name="Mingle").check()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    chosen = [{"board": "footprints", "title": "Wheel", "set_number": 3},
                              hits["matches"][1]["checklist_task"]]
                    for label in ["Add to plan", "Remove · Mingle"]:
                        if label.startswith("Remove"):
                            chosen.pop()
                        before = await page.evaluate("requests.length")
                        await frame.get_by_role("button", name=label).click()
                        await page.wait_for_function("n => requests.length === n + 1", arg=before)
                        call = await page.evaluate("requests.at(-1)")
                        assert call["params"] == {"name": "what_should_i_do_next",
                                                  "arguments": {**visit, "checklist": {"tasks": chosen}}}
                        suggestions = []
                        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                            updated = await daily_tasks.include(suggestions, daily_tasks.Checklist(tasks=chosen), "deu")
                        await deliver(id=call["id"], result={"structuredContent": {
                            "recommendations": suggestions, "daily_plan": updated, "session_plan": {
                                "planned_minutes": 0, "remaining_minutes": 10, "available_minutes": 10}}})
                        await page.wait_for_function("n => requests.length === n + 2", arg=before)
                        assert await page.evaluate("requests.at(-1).params.structuredContent.checklist.tasks") == chosen
                    assert await frame.locator("h1").inner_text() == "Play the wheel"
                    assert "Mingle" not in await frame.locator("#checklist").inner_text()
                    # Preserve player input if a replan loses access to the guide. Never infer the paired counter.
                    report = {"tasks": [{"board": "footprints", "title": "Wheel", "set_number": 1},
                                        {"board": "mingle", "title": "Play the wheel"}], "bazaar_first_completed": 0}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {**visit, "checklist": report}})
                    offline = {"status": "source_unavailable"}
                    async def offline_result():
                        moves = []
                        with patch("petit_mcp.catalogue.fetch", return_value=offline) as fetch:
                            boards = await daily_tasks.include(moves, daily_tasks.Checklist(**report), "deu")
                            if report.get("skip_guide"):
                                fetch.assert_not_awaited()
                        return {"structuredContent": {"recommendations": moves, "daily_plan": boards, "session_plan": {
                            "planned_minutes": 0, "remaining_minutes": 10, "available_minutes": 10}}}
                    await deliver(method="ui/notifications/tool-result", params=await offline_result())
                    await frame.get_by_text("The guide is unavailable.", exact=False).wait_for()
                    assert "Set 1" in await frame.locator("#checklist").inner_text()
                    assert "0 completed" in await frame.locator("#checklist").inner_text()
                    for label, done in [("Mark done", True), ("Reopen", False)]:
                        before = await page.evaluate("requests.length")
                        await frame.get_by_role("button", name=label + " · Footprints · Wheel").click()
                        await page.wait_for_function("n => requests.length === n + 1", arg=before)
                        call = await page.evaluate("requests.at(-1)")
                        report["tasks"][0]["done"] = done
                        assert call["params"]["arguments"] == {**visit, "checklist": report}
                        await deliver(id=call["id"], result=await offline_result())
                        await page.wait_for_function("n => requests.length === n + 2", arg=before)
                        assert await frame.get_by_role("button", name="Mark done · Mingle").is_visible()
                    # A player can also add a reported task when the catalogue cannot supply matches.
                    await frame.get_by_text("Find tasks for this visit").click()
                    await frame.get_by_text("Add a task by name").click()
                    await frame.get_by_role("combobox", name="Board", exact=True).select_option("footprints")
                    await frame.get_by_role("textbox", name="Task title in game").fill(" Wheel ")
                    number = frame.get_by_role("spinbutton", name="Set number (optional)")
                    await number.fill("1")
                    submit = frame.get_by_role("button", name="Add this task")
                    before = await page.evaluate("requests.length")
                    await submit.click()
                    await frame.get_by_text("Already on your checklist.", exact=False).wait_for()
                    assert await page.evaluate("requests.length") == before
                    await number.fill("3")
                    await frame.get_by_role("checkbox", name="Skip task guide when planning this visit").check()
                    await submit.click()
                    await page.wait_for_function("n => requests.length === n + 1", arg=before)
                    call = await page.evaluate("requests.at(-1)")
                    report["tasks"].append({"board": "footprints", "title": "Wheel", "set_number": 3})
                    report["skip_guide"] = True
                    assert call["params"]["arguments"] == {**visit, "checklist": report}
                    await deliver(id=call["id"], result=await offline_result())
                    await page.wait_for_function("n => requests.length === n + 2", arg=before)
                    await frame.get_by_text("Using your entries only.", exact=False).wait_for()
                    wheel = " · Footprints · Wheel · Set "
                    before = await page.evaluate("requests.length")
                    await frame.get_by_role("button", name="Mark done" + wheel + "3", exact=True).click()
                    await page.wait_for_function("n => requests.length === n + 1", arg=before)
                    call = await page.evaluate("requests.at(-1)")
                    report["tasks"][2]["done"] = True
                    assert call["params"]["arguments"] == {**visit, "checklist": report}
                    await deliver(id=call["id"], result=await offline_result())
                    await page.wait_for_function("n => requests.length === n + 2", arg=before)
                    # The guide returns with the same objective in both sets. Completing one leaves the other open.
                    before = await page.evaluate("requests.length")
                    await frame.get_by_role("button", name="Use task guide", exact=True).click()
                    await page.wait_for_function("n => requests.length === n + 1", arg=before)
                    call = await page.evaluate("requests.at(-1)")
                    del report["skip_guide"]
                    assert call["params"]["arguments"] == {**visit, "checklist": report}
                    moves = []
                    with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                        boards = await daily_tasks.include(moves, daily_tasks.Checklist(**report), "deu")
                    await deliver(id=call["id"], result={"structuredContent": {
                        "recommendations": moves, "daily_plan": boards, "session_plan": {
                            "planned_minutes": 0, "remaining_minutes": 10, "available_minutes": 10}}})
                    await page.wait_for_function("n => requests.length === n + 2", arg=before)
                    assert await frame.get_by_role("button", name="Mark done" + wheel + "1", exact=True).is_visible()
                    assert await frame.get_by_role("button", name="Reopen" + wheel + "3", exact=True).is_visible()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    # A second report with no set could duplicate the completed one.
                    del report["tasks"][0]["set_number"]
                    with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": table}):
                        boards = await daily_tasks.plan(daily_tasks.Checklist(**report), "eng")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"checklist": report, "minutes": 10}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": moves, "daily_plan": boards}})
                    await frame.get_by_text("This might be a counter", exact=False).wait_for(state="attached")
                    if not await frame.locator("#checklist details").evaluate("e => e.open"):
                        await frame.get_by_text("Your task boards", exact=True).click()
                    await revise("Use set 1 · Footprints · Wheel", 0, set_number=1)
                    assert await frame.get_by_role("button", name="Mark done" + wheel + "1", exact=True).is_visible()
                    assert await frame.get_by_role("button", name="Reopen" + wheel + "3", exact=True).is_visible()
                    await page.evaluate("n => requests.splice(n)", prior_requests)
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": rows, **omnidex_rewards.prioritize(rows, {"status": "rate_limited"})}})
                    assert "limiting requests" in await frame.locator("#first").inner_text()
                    omnidex_rewards.prioritize(rows, {"status": "ok", "source": "Sample catalogue",
                        "nearest_known_collection_rewards": ["flowers"], "collection_tracks": [
                            {"track": "flowers", "current": 8, "count_source": "player supplied for this request",
                             "count_observed_at": None, "next_threshold": {"remaining": 2, "threshold": 10,
                             "rewards": [{"name": "Ribbon", "quantity": 3}]}}]})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": rows}})
                    await frame.get_by_text("Next Omnidex rewards").click()
                    first = await frame.locator("#first").inner_text()
                    assert "flowers · 8 of 10 · 3 × Ribbon" in first and "player supplied for this request" in first
                    assert "limiting requests" not in first
                    assert not await frame.locator("#checklist").inner_text()

                    # A reported subgroup count follows a time change, never a switch to another planet.
                    counted = {"subgroup_counts": {"flowers": 8}, "minutes": 15, "checklist": report}
                    planets = [{"uid": "42", "server": "garden"}, {"uid": "42", "server": "hill"}]
                    await deliver(method="ui/notifications/tool-input", params={"arguments": counted})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": [{"action": "Choose a planet."}], "matching_planets": planets}})
                    await frame.get_by_role("heading", name="Choose a planet.").wait_for()
                    assert not await frame.locator("#task-search").is_visible()
                    assert not await frame.locator("#counts").is_visible()
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 10")
                    selected = await page.evaluate("requests[9]")
                    assert selected["params"]["arguments"] == {**counted, **planets[0]}
                    await deliver(id=selected["id"], result={"structuredContent": {
                        "recommendations": rows, "matching_planets": planets[:1]}})
                    await page.wait_for_function("requests.length === 11")
                    await minutes.fill("10")
                    await minutes.press("Enter")
                    await page.wait_for_function("requests.length === 12")
                    shorter = await page.evaluate("requests[11]")
                    assert shorter["params"]["arguments"] == {**counted, **planets[0], "minutes": 10}
                    await deliver(id=shorter["id"], result={"structuredContent": {
                        "recommendations": rows, "matching_planets": planets[:1],
                        "session_plan": {"available_minutes": 10, "remaining_minutes": 10, "planned_minutes": 0}}})
                    await page.wait_for_function("requests.length === 13")
                    await frame.get_by_role("button", name="42 · hill").click()
                    await page.wait_for_function("requests.length === 14")
                    assert await page.evaluate("requests[13].params.arguments") == {
                        **planets[1], "minutes": 10, "subgroup_counts": None, "prioritize_reward": True,
                        "checklist": None}
                    switched = await page.evaluate("requests[13]")
                    await deliver(id=switched["id"], result={"structuredContent": {
                        "recommendations": [{"action": "Check the garden."}], "matching_planets": planets[1:],
                        "session_settings": {"prioritize_reward": True}}})
                    await page.wait_for_function("requests.length === 15")
                    await frame.get_by_text("Compare Omnidex rewards").click()
                    flowers = frame.get_by_role("spinbutton", name="Flowers")
                    fish = frame.get_by_role("spinbutton", name="Fish")
                    assert await flowers.input_value() == ""
                    await flowers.fill("-1")
                    compare = frame.get_by_role("button", name="Compare counts")
                    await compare.click()
                    assert not await flowers.evaluate("e => e.validity.valid")
                    await flowers.fill("8")
                    await fish.fill("0")
                    await fish.press("Enter")
                    await page.wait_for_function("requests.length === 16")
                    edit = await page.evaluate("requests[15]")
                    values = {"flowers": 8, "fish": 0}
                    assert edit["params"]["arguments"] == {**switched["params"]["arguments"], "subgroup_counts": values}
                    await deliver(id=edit["id"], result={"structuredContent": {
                        "recommendations": rows, "matching_planets": planets[1:], "session_settings": {"prioritize_reward": True},
                        "session_plan": {"available_minutes": 10, "remaining_minutes": 10, "planned_minutes": 0}}})
                    await page.wait_for_function("requests.length === 17")
                    selection = await page.evaluate("requests[16].params.structuredContent")
                    assert selection == {"selected_planet": planets[1], "prioritize_reward": True,
                                         "visit_minutes": 10, "subgroup_counts": values, "checklist": None}
                    assert await fish.input_value() == "0"
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="Skip rewards").click()
                    await page.wait_for_function("requests.length === 18")
                    skip = await page.evaluate("requests[17]")
                    assert skip["params"]["arguments"] == {**switched["params"]["arguments"], "prioritize_reward": False}
                    ordinary = await client.call_tool(**skip["params"])
                    assert not ordinary.isError
                    await deliver(id=skip["id"], result={"structuredContent": ordinary.structuredContent})
                    await page.wait_for_function("requests.length === 19")
                    assert await fish.input_value() == "" and await flowers.input_value() == ""
                    assert not await frame.get_by_role("button", name="Skip rewards").is_visible()

                    await page.evaluate("window.requests=[]")
                    await frame.get_by_text("Check a growing crop").click()
                    plot = frame.locator("#plot")
                    await plot.get_by_label("Crop (optional)").fill("Wheat")
                    await plot.get_by_label("Farming Skill (optional)").fill("2")
                    await plot.get_by_label("Watered this stage?").select_option("no")
                    await plot.get_by_label("Target grade").select_option("plump")
                    await plot.get_by_role("button", name="Check plot").click()
                    await page.wait_for_function("requests.length === 1")
                    check = await page.evaluate("requests[0]")
                    report = {"crop": "Wheat", "target_grade": "plump", "farming_skill": 2, "watered_this_stage": False}
                    assert check["params"]["arguments"] == {**skip["params"]["arguments"], "plot": report}
                    assert await plot.get_by_role("button", name="Check plot").is_disabled()
                    guide = {"sections": [
                        {"id": "grades", "rows": [{"grade": {"eng": "Plump"}, "level": 3, "how": {"eng": "Plant in groups."}}]},
                        {"id": "care", "rows": [{"check": {"eng": "The plot is watered"}, "effect": {"eng": "Water helps."}},
                                                 {"check": {"eng": "Pests are on the plant"}, "effect": {"eng": "Lower quality."}}]}]}
                    seeds = {"sections": [{"id": "crops", "rows": [{"crop": {"eng": "Wheat"}, "stages": 2, "seed_price": 7}]}]}
                    async def plot_plan(current):
                        answer = dict(ordinary.structuredContent)
                        answer["recommendations"] = list(answer["recommendations"])
                        with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {
                                "status": "ok", "data": guide if path == "/datasets/farming" else seeds}):
                            answer["plot_plan"] = await farming.include(answer["recommendations"], farming.Plot(**current), "eng")
                        return answer
                    checked = await plot_plan(report)
                    await deliver(id=check["id"], result={"structuredContent": checked})
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.plot") == report
                    await frame.get_by_role("heading", name="Wheat · Water this plot.").wait_for()
                    notes = await frame.locator("#plot-result").inner_text()
                    assert "Check the plant for pests." in notes and "Water this plot." not in notes
                    assert "Requires Farming Skill 3." in notes and "Growth stages · 2" in notes
                    await frame.get_by_text("Check a growing crop").click()
                    assert await plot.get_by_label("Watered this stage?").input_value() == "no"
                    assert await plot.get_by_label("Pests present?").input_value() == ""
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await plot.get_by_role("button", name="Remove plot").click()
                    await page.wait_for_function("requests.length === 3")
                    clear = await page.evaluate("requests[2]")
                    assert clear["params"]["arguments"] == {**skip["params"]["arguments"], "plot": None}
                    previous = await client.call_tool(**clear["params"])
                    await deliver(id=clear["id"], result={"structuredContent": previous.structuredContent})
                    await page.wait_for_function("requests.length === 4")
                    assert await page.evaluate("requests[3].params.structuredContent.plot") is None
                    assert await frame.locator("#plot-result").inner_text() == ""
                    assert await plot.get_by_label("Crop (optional)").input_value() == ""

                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"plot": report}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": [{"action": "Choose a planet."}], "matching_planets": planets,
                        "plot_plan": checked["plot_plan"]}})
                    await frame.get_by_role("heading", name="Choose a planet.").wait_for()
                    assert not await plot.is_visible()
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 5")
                    garden = await page.evaluate("requests[4]")
                    assert garden["params"]["arguments"] == {**planets[0], "plot": report}
                    await deliver(id=garden["id"], result={"structuredContent": {**checked, "matching_planets": planets[:1]}})
                    await page.wait_for_function("requests.length === 6")
                    for index, (label, fields) in enumerate([
                        ("I watered it", {"watered_this_stage": True}),
                        ("I see pests", {"pests_present": True}),
                        ("I cleared the pests", {"pests_present": False}),
                    ]):
                        button = frame.get_by_role("button", name=label)
                        await button.click()
                        count = 7 + index * 2
                        await page.wait_for_function(f"requests.length === {count}")
                        event = await page.evaluate("requests.at(-1)")
                        assert await button.is_disabled()
                        report = {**report, **fields}
                        assert event["params"]["arguments"] == {**planets[0], "plot": report}
                        updated_plan = await plot_plan(report)
                        await deliver(id=event["id"], result={"structuredContent": {**updated_plan, "matching_planets": planets[:1]}})
                        await page.wait_for_function(f"requests.length === {count + 1}")
                        assert await page.evaluate("requests.at(-1).params.structuredContent.plot") == report
                    await frame.get_by_text("You reported this stage watered and free of pests.").wait_for()
                    await frame.get_by_role("button", name="42 · hill").click()
                    await page.wait_for_function("requests.length === 13")
                    assert await page.evaluate("requests[12].params.arguments") == {**planets[1], "plot": None}

                    # A hint is public even without a planet. The player chooses when to see names.
                    await page.evaluate("window.requests=[]")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"minutes": 10}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": start.structuredContent})
                    outing = frame.locator("#outing")
                    await outing.get_by_text("What did I see?").click()
                    assert not await outing.get_by_label("Wanted creature or clue").is_visible()
                    await outing.get_by_label("Habitat").select_option("InlandRiver")
                    await outing.get_by_label("Shadow size").select_option("Small")
                    await outing.get_by_label("In-game hour").fill("0")
                    hints = outing.locator("#sighting-result")
                    secret = {"kind": "critter", "habitat": "InlandRiver", "spawn": [{"hours": [[18, 6]]}]}
                    rows = [{**secret, "name": f"Fin {n}", "id": f"critter.{n:02}",
                             "extra": [{"label": "Shadow size", "value": "Small"}]} for n in range(10)]
                    rows.append({**secret, "name": "Pebble dace", "id": "critter.10"})

                    async def sighting(click, count, offset=0, wrong=False):
                        await outing.get_by_role("button", name=click).click()
                        await page.wait_for_function(f"requests.length === {count}")
                        event = await page.evaluate("requests.at(-1)")
                        args = {"habitat": "InlandRiver", "planet_hour": 0, "shadow_size": "Small",
                                "language": "eng", "offset": offset}
                        if click != "Give me a hint":
                            args["reveal_names"] = True
                        assert event["params"] == {"name": "narrow_creature_sighting", "arguments": args}
                        with patch("petit_mcp.catalogue.current_season", return_value="winter"), \
                                patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": rows}):
                            data = await narrow_creature_sighting(**args)
                        if wrong:
                            data["report"]["planet_hour"] = 1
                        await deliver(id=event["id"], result={"structuredContent": data})

                    await sighting("Give me a hint", 1)
                    await hints.get_by_text("Fits your clues · 10 / Unconfirmed · 1").wait_for()
                    await hints.get_by_text("Season · winter, from the public calendar").wait_for()
                    assert "Fin 0" not in await hints.text_content()
                    await sighting("Show possible names", 2)
                    await hints.get_by_text("Fin 0").wait_for()
                    await sighting("Next names", 3, 10)
                    await hints.get_by_text("Pebble dace").wait_for()
                    await hints.get_by_text("Unconfirmed · shadow size").wait_for()
                    await sighting("Previous names", 4)
                    await hints.get_by_text("Fin 0").wait_for()
                    await hints.get_by_role("button", name="Hide names").click()
                    assert "Fin 0" not in await hints.text_content()
                    await sighting("Show possible names", 5, wrong=True)
                    await hints.get_by_text("Couldn’t confirm these clues. Try again.").wait_for()
                    await sighting("Give me a hint", 6)
                    await sighting("Show possible names", 7)
                    await hints.get_by_text("Fin 0").wait_for()
                    keep = outing.get_by_text("Keep these clues", exact=True)
                    await keep.click()
                    title = outing.get_by_label("Goal title")
                    await title.fill("   ")
                    save = outing.get_by_role("button", name="Save as a goal")
                    await save.click()
                    await outing.get_by_text("Give your clue a title first.").wait_for()
                    await title.fill("Look near the bridge")
                    assert await page.evaluate("requests.length") == 7
                    await page.evaluate("window.requests=[]")
                    await save.click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests.shift()")
                    clue_id = request["params"]["arguments"]["id"]
                    assert len(clue_id) == 32 and int(clue_id, 16) >= 0
                    assert request["params"] == {"name": "save_goal", "arguments": {
                        "id": clue_id, "title": "Look near the bridge", "bookmark": "hint river small 0"}}
                    assert await save.is_disabled()
                    await deliver(id=request["id"], result={"structuredContent": {"id": "other", "status": "saved"}})
                    await outing.get_by_text("Couldn’t confirm the save.", exact=False).wait_for()
                    await save.click()
                    await page.wait_for_function("requests.length === 1")
                    retry = await page.evaluate("requests.shift()")
                    assert retry["params"] == request["params"]
                    saved = await client.call_tool(**retry["params"])
                    assert not saved.isError
                    await deliver(id=retry["id"], result={"structuredContent": saved.structuredContent})
                    await outing.get_by_text("Saved “Look near the bridge”.", exact=False).wait_for()
                    assert not await save.is_visible()
                    await hints.get_by_role("button", name="Hide names").click()
                    assert not await save.is_visible()
                    await outing.get_by_label("Weather").select_option("rain")
                    assert not await hints.text_content()
                    assert not await keep.is_visible()
                    assert await page.evaluate("requests.length") == 0

                    # Check a bookmarked sighting without replacing the outing draft or sending the private title.
                    async def check_saved_clues(container, creatures):
                        await container.get_by_role("button", name="Check saved clues").click()
                        await page.wait_for_function("requests.length === 1")
                        check = await page.evaluate("requests.shift()")
                        filters = {"habitat": "InlandRiver", "shadow_size": "Small", "planet_hour": 0,
                                   "language": "eng", "offset": 0}
                        assert check["params"] == {"name": "narrow_creature_sighting", "arguments": filters}
                        with patch("petit_mcp.catalogue.current_season", return_value=None), patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": creatures}):
                            data = await narrow_creature_sighting(**filters)
                        await deliver(id=check["id"], result={"structuredContent": data})
                        await container.get_by_text("Fits your clues · 10 / Unconfirmed · 1").wait_for()
                        assert "Fin 0" not in await frame.locator("body").inner_text()
                        assert await page.evaluate("requests.length") == 0

                    async def find_saved(query, wrong=False):
                        search = frame.locator("#saved-goal-search")
                        if not await search.evaluate("e => e.open"):
                            await search.locator("summary").click()
                        await search.get_by_label("Words from a saved goal").fill(query)
                        await search.get_by_role("button", name="Show goals").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        assert request["params"] == {"name": "list_goals", "arguments": {"query": query}}
                        response = await client.call_tool(**request["params"])
                        assert not response.isError
                        data = response.structuredContent
                        if wrong:
                            data = {**data, "query": "other"}
                        await deliver(id=request["id"], result={"structuredContent": data})
                        return search

                    # The card predates this save. Search reads the journal without replanning.
                    clue_rows = rows
                    episode = await client.call_tool("edit_goal", {"id": saved.structuredContent["id"], "changes": {
                        "story_entry": {"kind": "attempt", "text": "Waited until dusk. No ripple by the bridge."}}})
                    assert not episode.isError
                    search = await find_saved("bridge", wrong=True)
                    await search.get_by_text("Couldn’t confirm these goals. Try again.").wait_for()
                    assert not await search.locator("li").count()
                    await find_saved("absent")
                    await search.get_by_text("No matching goals.", exact=False).wait_for()
                    await find_saved("no ripple")
                    await search.get_by_text("Story so far", exact=True).wait_for()
                    await search.get_by_text("Attempt ·", exact=False).wait_for()
                    await search.get_by_text("Waited until dusk. No ripple by the bridge.", exact=True).wait_for()
                    await find_saved("bridge 00:00")
                    await search.get_by_text("Look near the bridge", exact=True).wait_for()
                    await search.get_by_text("Inland river · Small shadow · 00:00").wait_for()
                    await search.get_by_text("Add to the story", exact=True).click()
                    entry = search.get_by_label("Story entry")
                    guess = "Maybe it only comes out after rain."
                    await entry.fill(guess)
                    for rejected in (True, False):
                        await search.get_by_role("button", name="Save guess").click()
                        await page.wait_for_function("requests.length === 1")
                        add = await page.evaluate("requests.shift()")
                        assert add["params"] == {"name": "edit_goal", "arguments": {"id": clue_id, "changes": {
                            "story_entry": {"kind": "guess", "text": guess}}}}
                        if rejected:
                            await deliver(id=add["id"], result={"structuredContent": {"id": "other", "status": "updated"}})
                            await search.get_by_text("Couldn’t confirm the save.", exact=False).wait_for()
                            assert await entry.input_value() == guess
                        else:
                            written = await client.call_tool(**add["params"])
                            assert not written.isError
                            await deliver(id=add["id"], result={"structuredContent": written.structuredContent})
                            await page.wait_for_function("requests.length === 1")
                            readback = await page.evaluate("requests.shift()")
                            assert readback["params"] == {"name": "list_goals", "arguments": {"goal_id": clue_id}}
                            updated = await client.call_tool(**readback["params"])
                            await deliver(id=readback["id"], result={"structuredContent": updated.structuredContent})
                            await search.get_by_text("Guess saved.", exact=True).wait_for()
                            await search.get_by_text(guess, exact=True).wait_for()
                            assert await entry.input_value() == ""
                            assert await search.get_by_label("Words from a saved goal").input_value() == "bridge 00:00"
                    await search.get_by_text("Edit note", exact=True).click()
                    assert await search.get_by_label("My note").is_editable()
                    assert not await search.locator("textarea[name=bookmark]").count()
                    await search.get_by_text("Ask about this goal").click()
                    draft = search.get_by_label("Question for your assistant")
                    text = await draft.input_value()
                    assert f"goal ID “{clue_id}”" in text and "Inland river" not in text
                    assert await page.evaluate("requests.length") == 0
                    send = search.get_by_role("button", name="Send to chat")
                    await draft.fill("   ")
                    await send.click()
                    await search.get_by_text("Enter a question first.").wait_for()
                    assert await page.evaluate("requests.length") == 0
                    question = text + " Keep names hidden."
                    await draft.fill(question)
                    for rejected in (True, False):
                        await send.click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        assert request["method"] == "ui/message"
                        assert request["params"] == {"role": "user", "content": [{"type": "text", "text": question}]}
                        assert await send.is_disabled()
                        await deliver(id=request["id"], result={"isError": True} if rejected else {})
                        if rejected:
                            await search.get_by_text("Couldn’t confirm delivery.", exact=False).wait_for()
                            assert await draft.input_value() == question
                    await search.get_by_text("Your chat accepted the question.").wait_for()
                    assert not await send.count()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await check_saved_clues(search, clue_rows)
                    assert await search.get_by_role("button", name="Try first this visit").is_visible()
                    assert await outing.get_by_label("Weather").input_value() == "rain"
                    await search.get_by_label("Minutes to resume Look near the bridge").fill("3")
                    await search.get_by_role("button", name="Try first this visit").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests.shift()")
                    assert request["params"] == {"name": "what_should_i_do_next", "arguments": {
                        "minutes": 10, "first_goal_id": clue_id, "visit_estimates": {clue_id: 3}}}
                    resumed = await client.call_tool(**request["params"])
                    assert resumed.structuredContent["session_plan"]["ordered_goal_ids"] == [clue_id, "water"]
                    await deliver(id=request["id"], result={"structuredContent": resumed.structuredContent})
                    await frame.get_by_role("heading", name="Look near the bridge").wait_for()
                    assert "7 of 10 min" in await frame.locator("#time").inner_text()
                    await page.wait_for_function("requests.length === 1")
                    assert await page.evaluate("requests.shift().params.structuredContent.first_goal_status") == "scheduled"

                    for field, label, action in (("paused", "Put away", "Return to plan"), ("done", "Finished", "Reopen goal")):
                        edited = await client.call_tool("edit_goal", {"id": clue_id, "changes": {field: True}})
                        assert not edited.isError
                        fresh = {"minutes": 10}
                        plan = await client.call_tool("what_should_i_do_next", fresh)
                        await deliver(method="ui/notifications/tool-input", params={"arguments": fresh})
                        restore = search.get_by_role("button", name=action + " · Look near the bridge")
                        for writable in (False, True):
                            await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                                **plan.structuredContent, "write_allowed": writable}})
                            await find_saved("bridge")
                            await search.get_by_text(label + " · No saved time").wait_for()
                            assert await restore.count() == int(writable)
                            assert not await search.get_by_role("button", name="Try first this visit").count()
                        await check_saved_clues(search, clue_rows)
                        for closing in (False, True):
                            update = {field: closing}
                            button = frame.get_by_role("button", name="Undo reopening") if closing else restore
                            await button.click()
                            await answer_tool("edit_goal", {"id": clue_id, "changes": update})
                            await answer_tool("what_should_i_do_next", fresh)
                            await page.wait_for_function("requests.length === 1")
                            context_update = await page.evaluate("requests.shift().params.structuredContent")
                            assert context_update["goal_update"] == {"id": clue_id, **update}
                            assert clue_id not in context_update.get("visit_estimates", {})
                            if not closing:
                                await find_saved("bridge")
                                await search.get_by_text("Open · No saved time").wait_for()
                                await check_saved_clues(search, clue_rows)
                        await find_saved("bridge")
                        await search.get_by_text(label + " · No saved time").wait_for()
                    assert not (await client.call_tool("edit_goal", {"id": clue_id, "changes": {"done": False}})).isError

                    for args in ({"minutes": 5}, {"minutes": 5, "first_goal_id": clue_id, "visit_estimates": {clue_id: 4}}):
                        lookup = await client.call_tool("what_should_i_do_next", args)
                        assert not lookup.isError
                        await deliver(method="ui/notifications/tool-input", params={"arguments": args})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": lookup.structuredContent})
                        await outing.get_by_text("What did I see?").click()
                        await outing.get_by_label("Weather").select_option("snow")
                        await outing.get_by_label("Habitat").select_option("Trees")
                        assert await page.evaluate("requests.length") == 0
                        await check_saved_clues(frame, clue_rows)
                        assert await outing.get_by_label("Weather").input_value() == "snow"
                        assert await outing.get_by_label("Habitat").input_value() == "Trees"
                    assert not (await client.call_tool("delete_goal", {"id": clue_id})).isError

                    # The directory can fail with a perfectly useful observation. Respect read-only workspaces.
                    for writable in (False, True):
                        await deliver(method="ui/notifications/tool-result",
                                      params={"structuredContent": {**start.structuredContent, "write_allowed": writable}})
                        await outing.get_by_text("What did I see?").click()
                        await outing.get_by_label("Habitat").select_option("Trees")
                        await outing.get_by_role("button", name="Give me a hint").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        with patch("petit_mcp.catalogue.current_season", return_value=None), patch("petit_mcp.catalogue.fetch", return_value={"status": "source_unavailable"}):
                            offline = await narrow_creature_sighting(**request["params"]["arguments"])
                        await deliver(id=request["id"], result={"structuredContent": offline})
                        await outing.get_by_text("Couldn’t check the creature directory.", exact=False).wait_for()
                        assert await keep.is_visible() == writable
                        assert await page.evaluate("requests.length") == 0

                    saved = await client.call_tool("record_collection_entry", {
                        **planets[0], "entry_id": "local.pond", "name": "Pond fish", "state": "wanted", "category": "creatures"})
                    assert not saved.isError
                    await page.evaluate("window.requests=[]")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": result.structuredContent})
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 1")
                    async def answer_visit():
                        request = await page.evaluate("requests.at(-1)")
                        response = await client.call_tool("what_should_i_do_next", request["params"]["arguments"])
                        assert not response.isError, response.content
                        await deliver(id=request["id"], result={"structuredContent": response.structuredContent})
                    await answer_visit()
                    await page.wait_for_function("requests.length === 2")
                    await frame.get_by_text("Plan a creature outing").click()
                    outing = frame.locator("#outing")
                    await outing.get_by_label("Weather").select_option("rain")
                    await outing.get_by_label("In-game hour").fill("0")
                    await outing.get_by_role("button", name="Check wanted creatures").click()
                    await page.wait_for_function("requests.length === 3")
                    conditions = {"weather": "rain", "planet_hour": 0, "offset": 0}
                    assert await page.evaluate("requests[2].params.arguments") == {**planets[0], "creature_outing": conditions}
                    fish = {"kind": "critter", "id": "critter.1", "name": "Pond fish",
                            "habitat": "InlandRiver", "extra": [{"label": "Shadow size", "value": "Large"}],
                            "spawn": [{"weather": ["rain"], "hours": [[18, 6]],
                                       "biomes": [{"id": hunting.STARSEA_ISLETS}]}]}
                    lake = {"kind": "islet", "id": "islet.1", "name": "Lake", "creatures": [fish]}
                    cove = {**lake, "id": "islet.2", "name": "Coral Cove", "unlock": {"game": "Take the ferry"}}
                    tables = {"/critter": [fish], "/islet": [lake, cove]}
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), patch(
                            "petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "data": tables[path]}):
                        trip = await what_should_i_do_next(**planets[0], creature_outing=hunting.Outing(**conditions))
                        directory = await plan_creature_outing(**planets[0], **conditions)
                    await deliver(id=await page.evaluate("requests[2].id"), result={"structuredContent": trip})
                    await frame.get_by_role("heading", name="Check Lake for Pond fish.").wait_for()
                    await frame.get_by_text("Pond fish · Inland river · Shadow size Large", exact=True).wait_for()
                    await page.wait_for_function("requests.length === 4")
                    assert await page.evaluate("requests[3].params.structuredContent.creature_outing") == conditions
                    await frame.get_by_text("rain · 0:00").wait_for()
                    assert await frame.get_by_text("rain · 0:00").count() == 1
                    compare = frame.get_by_role("button", name="Compare 2 islets")
                    assert (await compare.bounding_box())["height"] >= 44
                    for index, response in enumerate([{**directory, "role": planets[1]},
                                                       {**directory, "offset": 25}, directory], 4):
                        await compare.click()
                        await page.wait_for_function(f"requests.length === {index + 1}")
                        request = await page.evaluate("requests.at(-1)")
                        assert request["params"] == {"name": "plan_creature_outing", "arguments": {**planets[0], **conditions}}
                        await deliver(id=request["id"], result={"structuredContent": response})
                        if response is not directory:
                            await frame.get_by_text("Couldn’t confirm the islets for this outing. Try again.").wait_for()
                            assert not await frame.get_by_text("Access · Take the ferry").count()
                    await frame.get_by_text("Access · Take the ferry").wait_for()
                    assert await frame.get_by_text("Fits your report · Pond fish").count() == 2
                    await frame.get_by_role("button", name="Hide islets").click()
                    assert not await frame.get_by_text("Access · Take the ferry").is_visible()
                    await frame.get_by_role("button", name="Show islets").click()
                    await frame.get_by_text("Access · Take the ferry").wait_for()
                    assert await page.evaluate("requests.length") == 7
                    await frame.get_by_role("button", name="42 · hill").click()
                    await page.wait_for_function("requests.length === 8")
                    assert await page.evaluate("requests[7].params.arguments") == {**planets[1], "creature_outing": None}

                    # A what-if check stays beside the original plan. It never replaces reported conditions.
                    await page.evaluate("window.requests=[]")
                    report = {"weather": "rain", "season": "summer", "planet_hour": 12, "offset": 25}
                    current = {"matching_planets": planets[:1],
                               "recommendations": [{"action": "Look for Night fin.", "creature_outing": True}],
                               "outing_plan": {"report": report, "outside": [],
                                               "next_islet_check": {"planet_hour": 19, "next_day": False}}}
                    await deliver(method="ui/notifications/tool-input",
                                  params={"arguments": {**planets[0], "creature_outing": report, "minutes": 10}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": current})
                    preview = frame.get_by_role("button", name="Preview Starsea at 19:00 today")
                    await preview.click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    projected = {**report, "planet_hour": 19, "biome": "planetoid.starsea"}
                    assert request["params"] == {"name": "what_should_i_do_next",
                                                 "arguments": {**planets[0], "creature_outing": projected}}
                    assert await preview.is_disabled()
                    await deliver(id=request["id"], result={"structuredContent": current})
                    await frame.get_by_text("Couldn’t check that outing. Try again.").wait_for()
                    await preview.click()
                    await page.wait_for_function("requests.length === 2")
                    future = {"matching_planets": planets[:1],
                              "recommendations": [{"action": "Check Cove for Night fin.", "creature_outing": True}],
                              "outing_plan": {"report": projected, "outside": [], "stop": {"unlock": "Find the dock"},
                                              "field_notes": ["Night fin · Sea · Shadow size Small"],
                                              "journal_entries": [{"entry_id": "local.fin", "name": "Night fin",
                                                                   "note": "Behind the <bridge>"}]}}
                    await deliver(id=await page.evaluate("requests[1].id"), result={"structuredContent": future})
                    await frame.get_by_text("Starsea at 19:00 today · Check Cove for Night fin.").wait_for()
                    await frame.get_by_text("Night fin · Sea · Shadow size Small").wait_for()
                    await frame.get_by_text("Your note for Night fin: Behind the <bridge>").wait_for()
                    await frame.get_by_text("Access · Find the dock").wait_for()
                    assert await frame.locator("h1").inner_text() == "Look for Night fin."
                    assert await outing.get_by_label("In-game hour").input_value() == "12"
                    assert await page.evaluate("requests.map(r => r.method)") == ["tools/call", "tools/call"]
                    assert await frame.locator("body").evaluate("b => b.scrollWidth <= b.clientWidth")

                    # A local round start skips an actual journal entry without sending the visit to the model.
                    saved = await client.call_tool("record_neighbor_visit", {
                        **planets[0], "name": "Rue", "visited_at": "2026-03-02T08:00:00Z"})
                    assert not saved.isError
                    await page.evaluate("window.requests=[]")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": result.structuredContent})
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 1")
                    await answer_visit()
                    await page.wait_for_function("requests.length === 2")
                    panel = frame.locator("#round")
                    await panel.locator("summary").click()
                    start = panel.get_by_label("Round start in local time")
                    await start.fill("2026-03-01T10:00")
                    stamp = await page.evaluate("new Date('2026-03-01T10:00').toISOString()")
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await panel.get_by_role("button", name="Skip recorded visits").click()
                    await page.wait_for_function("requests.length === 3")
                    assert await start.is_disabled()
                    assert await page.evaluate("requests[2].params.arguments") == {**planets[0], "visits_since": stamp}
                    await answer_visit()
                    await page.wait_for_function("requests.length === 4")
                    assert await page.evaluate("requests[3].params.structuredContent") == {
                        "selected_planet": planets[0], "visits_since": stamp}
                    assert "Wrap up your Neighbor round." in await frame.locator("#card").text_content()
                    assert "0 left · 1 reported" in await panel.locator("summary").text_content()
                    assert await panel.evaluate("e => e.open && document.activeElement === e.querySelector('summary')")
                    await panel.get_by_text("Recorded this round · Rue").wait_for()
                    assert await start.input_value() == "2026-03-01T10:00"
                    await panel.get_by_role("button", name="Include everyone").click()
                    await page.wait_for_function("requests.length === 5")
                    assert await page.evaluate("requests[4].params.arguments") == {**planets[0], "visits_since": None}
                    await answer_visit()
                    await page.wait_for_function("requests.length === 6")
                    assert "Look for Rue for a Neighbor visit." in await frame.locator("#card").text_content()
                    assert not await panel.locator("#round-stops").text_content()

                    # The quick round uses the device day and the chosen planet. A new report at midnight counts.
                    midnight = await page.evaluate("new Date(new Date().setHours(0, 0, 0, 0)).toISOString()")
                    report = {**planets[0], "name": "Rue", "visited_at": midnight}
                    assert not (await client.call_tool("record_neighbor_visit", report)).isError
                    await page.evaluate("window.requests=[]")
                    quick = frame.locator("#first, #later").get_by_role("button", name="Who’s left today?")
                    opened_more = not await quick.is_visible()
                    if opened_more:
                        await frame.locator("#rest-title").click()
                    await quick.click()
                    await page.wait_for_function("requests.length === 1")
                    assert await page.evaluate("requests[0].params.arguments") == {**planets[0], "visits_since": midnight}
                    wrong_start = {"matching_planets": planets[:1], "recommendations": [{"action": "Outdated round"}],
                                   "neighbor_round": {"since": "2025-01-01T10:00:00Z", "birthdays": [],
                                                      "remaining": ["Rue"], "reported": []}}
                    await deliver(id=await page.evaluate("requests[0].id"), result={"structuredContent": wrong_start})
                    await frame.get_by_text("Couldn’t open that play plan.", exact=False).wait_for()
                    assert not await frame.get_by_text("Outdated round").count()
                    await quick.click()
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].method") == "tools/call"
                    await answer_visit()
                    await page.wait_for_function("requests.length === 3")
                    await panel.get_by_text("Recorded this round · Rue").wait_for()
                    assert "Today’s round · 0 left · 1 reported" in await panel.locator("summary").text_content()
                    assert await panel.evaluate("e => e.open && document.activeElement === e.querySelector('summary')")
                    assert await panel.get_by_text("Recorded this round · Rue").evaluate(
                        "e => e.getBoundingClientRect().top >= 0 && e.getBoundingClientRect().bottom <= innerHeight")
                    assert await page.evaluate("requests[2].params.structuredContent") == {
                        "selected_planet": planets[0], "visits_since": midnight}
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    if opened_more:
                        await frame.locator("#rest-title").click()

                    # The displayed game reset may cut through the local day.
                    human_reset = await page.evaluate("""() => {
                        const next = new Date(Date.now() + 23 * 3600_000);
                        next.setSeconds(0, 0);
                        return {stamp: next.toISOString(), local: new Date(next.getTime() - next.getTimezoneOffset() * 60000)
                            .toISOString().slice(0, 16), timeZone: Intl.DateTimeFormat().resolvedOptions().timeZone,
                            since: new Date(next.getTime() - 86400_000).toISOString(),
                            earlier: new Date(next.getTime() - 86400_001).toISOString()};
                    }""")
                    linden = {**planets[0], "visited_at": human_reset["since"], "name": "Linden"}
                    rue = {**planets[0], "visited_at": human_reset["earlier"], "name": "Rue"}
                    assert not (await client.call_tool("record_neighbor_visit", {**linden, "gift": "Wheat"})).isError
                    assert not (await client.call_tool("record_neighbor_visit", {**rue, "gift": "Wheat"})).isError
                    await page.evaluate("window.requests=[]")
                    initial_args = {**planets[0], "minutes": 10}
                    gift_task = {"action": "Give gifts to Neighbors",
                                 "follow_up": {"tool": "plan_neighbor_gift_round"}}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": initial_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "matching_planets": planets[:1], "recommendations": [gift_task]}})
                    gift_button = frame.get_by_role("button", name="Plan gift round")
                    await gift_button.click()
                    assert await page.evaluate("requests.length") == 0
                    await frame.get_by_label("Game server").select_option("reported")
                    await frame.get_by_label("Next reset in local time").fill(human_reset["local"])
                    assert (await gift_button.bounding_box())["height"] >= 44
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    if recipe_preview:
                        await page.screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-gift-reset-choice.png"))
                    await gift_button.click()
                    await page.wait_for_function("requests.length === 1")
                    assert await page.evaluate("requests[0].params.arguments") == {
                        **initial_args, "visits_since": None, "gifted_since": None,
                        "gift_clock": {"next_reset_at": human_reset["stamp"], "local_timezone": human_reset["timeZone"]}}
                    await answer_visit()
                    await panel.get_by_role("button", name="Check gifts for this round").wait_for()
                    assert await panel.evaluate("e => e.open && document.activeElement === e.querySelector('summary')")
                    assert await panel.get_by_role("button", name="Skip recorded gifts").is_visible()
                    assert not await panel.get_by_role("button", name="Who’s left today?").is_visible()
                    assert await panel.get_by_text("the reset you entered", exact=False).is_visible()
                    assert await panel.get_by_text("Rue", exact=True).is_visible()
                    assert await panel.get_by_text("Gifts recorded · Linden", exact=True).is_visible()
                    await page.wait_for_function("requests.length === 2")
                    context_out = await page.evaluate("requests[1].params.structuredContent")
                    assert context_out["gift_clock"] == {"next_reset_at": human_reset["stamp"],
                                                         "local_timezone": human_reset["timeZone"]}
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    if recipe_preview:
                        await page.screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-gift-round.png"))
                    await panel.get_by_role("button", name="Include everyone").click()
                    await page.wait_for_function("requests.length === 3")
                    assert await page.evaluate("requests[2].params.arguments.gift_clock") is None
                    await answer_visit()
                    assert not await panel.get_by_text("Gifts recorded · Linden", exact=True).is_visible()
                    for visit in (report, linden, rue):
                        assert not (await client.call_tool("forget_neighbor_visit", visit)).isError

                    # Check the literal game date and share the choice without copying roster or gift details.
                    await page.evaluate("window.requests=[]")
                    since = "2026-03-01T10:00:41+02:00"
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"visits_since": since}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": result.structuredContent})
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 1")
                    await answer_visit()
                    await page.wait_for_function("requests.length === 2")
                    await panel.locator("summary").click()
                    await panel.get_by_role("button", name="Skip recorded visits").click()
                    await page.wait_for_function("requests.length === 3")
                    assert await page.evaluate("requests[2].params.arguments.visits_since") == since
                    await answer_visit()
                    await page.wait_for_function("requests.length === 4")
                    await page.evaluate("requests.splice(0, 2)")
                    await frame.get_by_text("Plan birthday visits").click()
                    birthday = frame.locator("#birthdays")
                    await birthday.get_by_label("In-game date").fill("2026-03-01")
                    await birthday.get_by_role("button", name="Check birthdays").click()
                    await page.wait_for_function("requests.length === 3")
                    selection = {**planets[0], "birthdays_on": "2026-03-01", "visits_since": since}
                    assert await page.evaluate("requests[2].params.arguments") == selection
                    await deliver(id=await page.evaluate("requests[2].id"), result={"structuredContent": {
                        "matching_planets": planets[:1], "recommendations": [{"action": "Look for Vale."}],
                        "neighbor_round": {"since": since, "birthdays": ["Vale"], "remaining": ["Vale", "Rue"],
                                           "reported": ["June"], "candidate_source": "a sample roster", "unnamed_rows": 1,
                                           "roster_action": "The saved roster predates this round. Check the current resident names in game.",
                                           "stock_status": "counts_precede_round", "oldest_counted_at": "2026-03-01T07:42:00Z",
                                           "refresh_warnings": {"planet_card": {"status": "sign_in_required",
                                                                               "action": "Sign back in on the collector."}}},
                        "birthday_plan": {"starting": "2026-03-01", "unnamed_roster_rows": 1,
                            "suggestions": [{"name": "Vale", "gift": {"name": "Wheat", "reaction": "loved"}}]}}})
                    await page.wait_for_function("requests.length === 4")
                    assert await page.evaluate("requests[3].params.structuredContent") == {
                        "selected_planet": planets[0], "birthdays_on": "2026-03-01", "visits_since": since}
                    assert await panel.locator("li").all_text_contents() == ["Vale · Birthday", "Rue"]
                    assert "2 left · 1 reported" in await panel.locator("summary").text_content()
                    assert "Vale · Bring one Wheat · loved" in await birthday.inner_text()
                    assert "Unnamed residents · 1" in await birthday.inner_text()
                    await panel.locator("summary").click()
                    cautions = await panel.locator("#round-stops > p").all_text_contents()
                    assert cautions[0] == "Planet Card refresh needs sign-in. Sign back in on the collector."
                    assert cautions[1].startswith("The saved roster predates this round.")
                    assert cautions[2].startswith("Some bag counts predate this round.")
                    if recipe_preview:
                        await panel.screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-gift-evidence.png"))
                    check = panel.get_by_role("button", name="Check gifts for this round")
                    assert await check.evaluate("button => button.getBoundingClientRect().height >= 44")
                    await check.click()
                    await page.wait_for_function("requests.length === 5")
                    request = await page.evaluate("requests[4]")
                    assert request["params"] == {"name": "plan_neighbor_gift_round", "arguments": {
                        **planets[0], "since": since, "candidates": ["Vale", "Rue"], "limit": 2,
                        "keep_order": True, "language": "eng"}}
                    assert await check.is_disabled()
                    await deliver(id=request["id"], result={"structuredContent": {
                        "gift_status": "planned", "roster_status": "observed", "stock_status": "counts_precede_round",
                        "oldest_counted_at": "2026-03-01T06:42:00Z",
                        "reserve_checks": {"forage.1": {"requested": 4, "counted": 3, "shortfall": 1},
                                           "crop.2": {"requested": 5, "counted": 3, "recount": True, "minimum_shortfall": 2}},
                        "future_counts": [{"item_id": "crop.3", "quantity": 2, "observed_at": "2026-03-01T09:10:00Z"}],
                        "future_recipe_marks": [{"recipe_id": "recipe.3", "name": "Garden Soup", "observed_at": "2026-03-01T09:10:00Z"}],
                        "refresh_warnings": {"planet_card": {"status": "source_unavailable",
                                                               "action": "Try updating the current Planet Card."}},
                        "suggestions": [
                            {"name": "Vale", "gift": {"name": "Wheat", "reaction": "loved", "counted_quantity": 1,
                             "counted_at": "2026-03-01T07:42:00Z"}, "last_reported_visit": {"note": "Private clue"}},
                            {"name": "Rue", "gift_status": "recorded_stock_allocated_to_other_visits",
                             "check_bag_for": [{"name": "Pear"}], "category_hints": {
                                 "checked": "2026-12-17", "likes": ["desserts"]}}]}})
                    await panel.get_by_text("Other stops need the counted favorites. Check your bag for Pear.").wait_for()
                    fresh_evidence = await panel.locator("#round-stops > p").all_text_contents()
                    assert fresh_evidence.pop(0) == "forage.1 · 3 counted · 1 short of 4 reserved."
                    assert fresh_evidence.pop(0) == ("crop.2 · Recount before using. A gift may have come from the 3 counted. "
                                                     "5 reserved, at least 2 short.")
                    assert fresh_evidence[0] == "The last Planet Card refresh failed. Try updating the current Planet Card."
                    assert fresh_evidence[1].startswith("Some bag counts predate this round.")
                    assert fresh_evidence[1] != cautions[2]
                    assert fresh_evidence[2] == "Check the dates on counts recorded after this plan: crop.3."
                    assert fresh_evidence[3].startswith("Check recipe observations dated after this plan: Garden Soup")
                    assert not await panel.get_by_text("The saved roster predates", exact=False).count()
                    assert not await panel.get_by_text("Sign back in on the collector.", exact=False).count()
                    assert "Bring one Wheat (loved)." in await panel.inner_text()
                    assert "Community guides checked 2026-12-17. May like desserts." in await panel.inner_text()
                    assert "1 counted" in await panel.inner_text()
                    assert "Private clue" not in await panel.inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    if recipe_preview:
                        await panel.screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-gift-preview-current-evidence.png"))
                    await check.click()
                    await page.wait_for_function("requests.length === 6")
                    await deliver(id=await page.evaluate("requests[5].id"), result={"structuredContent": {
                        "gift_status": "planned", "stock_status": "needs_bag_counts", "suggestions": [{"name": "Rue"}]}})
                    await panel.get_by_text("The open stops changed. Update the round to check gifts.").wait_for()
                    assert "1 counted" not in await panel.inner_text()
                    assert await panel.get_by_text("Try updating the current Planet Card.", exact=False).is_visible()
                    assert not await panel.get_by_text("No bag counts are saved", exact=False).count()
                    pack = panel.get_by_role("button", name="Pack gifts and price surplus")
                    assert not await pack.count()
                    assert await panel.locator("li").all_text_contents() == ["Vale · Birthday", "Rue"]
                    await check.click()
                    await page.wait_for_function("requests.length === 7")
                    await deliver(id=await page.evaluate("requests[6].id"), error={"code": -32603, "message": "offline"})
                    await panel.get_by_text("Couldn’t check gifts. Try again.").wait_for()
                    assert await page.evaluate("requests.slice(4).map(r => r.method)") == ["tools/call"] * 3
                    await check.click()
                    await page.wait_for_function("requests.length === 8")
                    await deliver(id=await page.evaluate("requests[7].id"), result={"structuredContent": {
                        "gift_status": "rate_limited", "suggestions": [{"name": "Vale", "category_hints": {
                            "checked": "2026-12-17", "likes": ["desserts"], "avoids": ["fish"]}}, {"name": "Rue"}]}})
                    await panel.get_by_text("Item preferences are unavailable. Check individual gifts in game.").wait_for()
                    assert "Community guides checked 2026-12-17. May like desserts. May dislike fish." in await panel.inner_text()
                    assert not await pack.count()
                    await page.evaluate("requests.splice(4)")
                    await check.click()
                    await page.wait_for_function("requests.length === 5")
                    wheat = {"id": "crop.1", "name": "Wheat", "reaction": "loved", "counted_quantity": 1,
                             "counted_at": "2026-03-01T07:42:00Z"}
                    cooked = {"name": "Garden Soup", "reaction": "loved", "station": "Cooking Pot",
                              "ingredients_used": {"crop.1": 2}, "counts_used": [{"item_id": "crop.1", "name": "Wheat"}]}
                    stops = [{"name": "Vale", "gift": wheat}, {"name": "Rue", "cooking_gift": cooked}]
                    await deliver(id=await page.evaluate("requests[4].id"), result={"structuredContent": {
                        "gift_status": "planned", "suggestions": [{"name": "Vale"}, stops[1]]}})
                    await panel.get_by_text("Cook one Garden Soup (loved). Set aside 2 × Wheat.", exact=False).wait_for()
                    await pack.click()
                    await page.wait_for_function("requests.length === 6")
                    assert await page.evaluate("requests[5].params.arguments") == {**selection, "pack_round_gifts": True}
                    packed_plan = {
                        "matching_planets": planets[:1], "recommendations": [{"action": "Keep the wheat."}],
                        "neighbor_round": {"since": since, "birthdays": ["Vale"], "remaining": ["Vale", "Rue"],
                                           "reported": ["June"], "candidate_source": "a sample roster", "gift_stops": stops},
                        "recorded_harvest": {"role": planets[0], "round_reserve": [{**wheat, "pack_quantity": 1}],
                            "keep_breakdown": {"crop.1": {"keep_quantity": 3, "unallocated": 2, "recipes": [], "gift_quantity": 3,
                                "summary": "1 for Vale · 2 to cook Garden Soup for Rue"}}},
                        "birthday_plan": {"starting": "2026-03-01", "suggestions": [stops[0]]}}
                    stale = {**packed_plan, "neighbor_round": {**packed_plan["neighbor_round"], "gift_stops": stops[::-1]}}
                    await deliver(id=await page.evaluate("requests[5].id"), result={"structuredContent": stale})
                    await frame.locator("#planet-status").get_by_text("Couldn’t open", exact=False).wait_for()
                    assert await pack.is_enabled()
                    await pack.click()
                    await page.wait_for_function("requests.length === 7")
                    await deliver(id=await page.evaluate("requests[6].id"), result={"structuredContent": packed_plan})
                    await page.wait_for_function("requests.length === 8")
                    assert await page.evaluate("requests[7].params.structuredContent") == {
                        "selected_planet": planets[0], "birthdays_on": "2026-03-01", "visits_since": since,
                        "pack_round_gifts": True}
                    await panel.get_by_text("Gifts planned for 2 of 2 stops", exact=False).wait_for()
                    assert "Wheat · 3 for this round" in await frame.locator("#bag").text_content()
                    await frame.get_by_text("What to keep before selling").click()
                    assert await frame.get_by_text("1 for Vale · 2 to cook Garden Soup for Rue", exact=True).is_visible()
                    if recipe_preview:
                        await panel.screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-cooked-gifts.png"))
                        await frame.locator("#bag").screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-cooked-reserve.png"))
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await panel.get_by_role("button", name="Stop packing round gifts").click()
                    await page.wait_for_function("requests.length === 9")
                    assert await page.evaluate("requests[8].params.arguments") == {**selection, "pack_round_gifts": False}
                    await deliver(id=await page.evaluate("requests[8].id"), error={"code": -32603, "message": "offline"})
                    await panel.get_by_text("Gifts planned for 2 of 2 stops", exact=False).wait_for()
                    gift_check = panel.get_by_role("button", name="Check gifts still needed")
                    await gift_check.click()
                    await page.wait_for_function("requests.length === 10")
                    daily_request = await page.evaluate("requests[9]")
                    assert daily_request["params"] == {"name": "plan_neighbor_gift_round", "arguments": {
                        **planets[0], "gifted_since": since, "candidates": ["Vale", "Rue", "June"],
                        "limit": 3, "keep_order": True, "language": "eng"}}
                    day = {"gift_status": "planned", "gifted_since": "2026-03-01T08:00:41Z",
                           "roster_status": "observed", "stock_status": "counts_precede_round",
                           "oldest_counted_at": "2026-03-01T07:42:00Z",
                           "roster_action": "A newer roster could not be read.",
                           "suggestions": [{"name": "Rue", "gift_timing_uncertain": {"gifted_on": "2026-03-01",
                                            "time_zone": "UTC", "cutoff_uncertain": True},
                                            "gift_if_needed": {"id": "forage.1", "name": "Pear"}}, {"name": "June", "gift": wheat}],
                           "already_gifted_since": [{"name": "Vale", "gifted_on": "2026-03-01", "time_zone": "America/Anchorage",
                                                     "gift_day_start": "2026-03-01T09:00:00Z", "cutoff_uncertain": False}]}
                    await deliver(id=daily_request["id"], result={"structuredContent": day})
                    await panel.get_by_role("heading", name="2 to check or visit").wait_for()
                    daily_evidence = panel.get_by_text("A newer roster could not be read.", exact=True)
                    assert await daily_evidence.is_visible()
                    assert await daily_evidence.evaluate("e => Boolean(e.compareDocumentPosition(e.parentElement.querySelector('ul')) & Node.DOCUMENT_POSITION_FOLLOWING)")
                    await panel.get_by_text("Gift reported on 2026-03-01 (UTC). Check whether it counts for this round.").wait_for()
                    await panel.get_by_text("If a gift is still needed, consider one Pear.", exact=False).wait_for()
                    await panel.get_by_text("Gifts recorded · Vale", exact=True).wait_for()
                    assert "Wheat · 3 for this round" in await frame.locator("#bag").text_content()
                    await gift_check.click()
                    await page.wait_for_function("requests.length === 11")
                    await deliver(id=await page.evaluate("requests[10].id"), result={"structuredContent": {
                        **day, "gifted_since": "2026-03-02T08:00:41Z"}})
                    await panel.get_by_text("Couldn’t confirm the gifts for this round. Try again.").wait_for()
                    assert await panel.get_by_text("Gifts recorded · Vale", exact=True).is_visible()
                    await panel.get_by_role("button", name="Pack remaining gifts and price surplus").click()
                    await page.wait_for_function("requests.length === 12")
                    daily_pack = await page.evaluate("requests[11]")
                    assert daily_pack["params"]["arguments"] == {
                        **selection, "visits_since": None, "gifted_since": since, "pack_round_gifts": True,
                    }
                    daily_packed_plan = {**packed_plan, "recorded_harvest": {
                        "role": planets[0], "round_reserve": [{**wheat, "pack_quantity": 1}]}, "neighbor_round": {
                        "since": None, "gifted_since": since, "birthdays": [], "remaining": ["Rue", "June"],
                        "reported": ["Vale"], "candidate_source": "a sample roster", "gift_stops": day["suggestions"],
                        "gift_timing_uncertain": {"Rue": day["suggestions"][0]["gift_timing_uncertain"]},
                    }, "birthday_plan": {"starting": "2026-03-01", "suggestions": []}}
                    await deliver(id=daily_pack["id"], result={"structuredContent": daily_packed_plan})
                    await page.wait_for_function("requests.length === 13")
                    assert await page.evaluate("requests[12].params.structuredContent") == {
                        "selected_planet": planets[0], "birthdays_on": "2026-03-01", "visits_since": None,
                        "gifted_since": since, "pack_round_gifts": True,
                    }
                    await panel.get_by_text("Gifts planned for 1 of 2 stops", exact=False).wait_for()
                    assert "Gift round" in await panel.locator("summary").text_content()
                    assert "1 left · 1 reported · 1 to check" in await panel.locator("summary").text_content()
                    assert await panel.get_by_text("Gifts recorded · Vale", exact=True).is_visible()
                    assert await panel.get_by_text("The bag and sale still include these supplies.", exact=False).is_visible()
                    assert await frame.locator("#bag").get_by_text("Check possible gifts before cooking or selling.", exact=False).is_visible()
                    if recipe_preview:
                        await panel.screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-gift-timing.png"))
                    await page.evaluate("requests.splice(4)")
                    await panel.locator("summary").click()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="42 · hill").click()
                    await page.wait_for_function("requests.length === 5")
                    assert await page.evaluate("requests[4].params.arguments") == {
                        **planets[1], "birthdays_on": None, "visits_since": None, "gifted_since": None, "pack_round_gifts": False}
                    await answer_visit()
                    await page.wait_for_function("requests.length === 6")
                    assert "Vale" not in await birthday.inner_text()
                    await deliver(method="ui/notifications/tool-input", params={"arguments": selection})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "matching_planets": planets[:1], "recommendations": [{"action": "Check the date."}],
                        "birthday_plan": {"starting": "2026-03-01",
                            "future_counts": [{"item_id": "crop.4", "quantity": 3, "observed_at": "2026-03-01T10:00:00Z"}],
                            "suggestions": [
                            {"name": "Vale", "gift": {"name": "Wheat", "reaction": "loved",
                                                     "recount": "Recount Wheat before packing."}}]}}})
                    await birthday.get_by_text("Vale · Recount Wheat before packing.", exact=True).wait_for()
                    assert "Check the dates on counts recorded after this plan: crop.4." in await birthday.inner_text()
                    assert "Bring one Wheat" not in await birthday.inner_text()
                    await birthday.get_by_label("In-game date").fill("2026-03-02")
                    await birthday.get_by_role("button", name="Check birthdays").click()
                    await page.wait_for_function("requests.length === 7")
                    assert await page.evaluate("requests[6].params.arguments") == {
                        **planets[0], "birthdays_on": "2026-03-02", "visits_since": None}
                    await answer_visit()
                    await page.wait_for_function("requests.length === 8")
                    await frame.get_by_text("Plan birthday visits").click()
                    await birthday.get_by_role("button", name="Skip birthdays").click()
                    await page.wait_for_function("requests.length === 9")
                    assert await page.evaluate("requests[8].params.arguments.birthdays_on") is None

                    # Send the real card request to a second, offline practice journal across New Year.
                    practice = StdioServerParameters(command=sys.executable, args=[*params.args, "--sample"],
                                                      env={"PETIT_STATE_DIR": state})
                    async with stdio_client(practice) as pipes, ClientSession(*pipes) as sample:
                        await sample.initialize()
                        plan = await sample.call_tool("what_should_i_do_next", {})
                        await deliver(method="ui/notifications/tool-input", params={"arguments": {}})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": plan.structuredContent})
                        await frame.get_by_text("Plan birthday visits").click()
                        await birthday.get_by_label("In-game date").fill("2026-12-31")
                        await birthday.get_by_role("button", name="Preview seven days").click()
                        await page.wait_for_function("requests.length === 10")
                        request = await page.evaluate("requests[9]")
                        assert request["params"] == {"name": "plan_resident_birthdays", "arguments": {
                            "uid": "42", "server": "sample", "starting": "2026-12-31", "days": 7, "language": "eng"}}
                        saved = await sample.call_tool("record_bag_counts", {
                            "uid": "42", "server": "sample", "counts": {"crop.2": 1},
                            "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                        assert not saved.isError
                        week = await sample.call_tool(request["params"]["name"], request["params"]["arguments"])
                        await deliver(id=request["id"], result=week.model_dump(mode="json", by_alias=True))
                        preview = birthday.locator("#birthday-week")
                        await preview.get_by_text("Seven days from 2026-12-31").wait_for()
                        assert "crop.2" in await preview.locator(".round-evidence").inner_text()
                        assert await preview.locator(".round-evidence").evaluate(
                            "el => el.offsetTop < el.parentNode.querySelector('ol').offsetTop")
                        rows = await preview.locator("li").all_text_contents()
                        assert rows[0].startswith("2026-12-31 · Cove") and rows[1].startswith("2027-01-01 · Dawn")
                        assert all("Bring one Wheat (loved)." in row for row in rows)
                        assert "Unconfirmed birthdays · Vale" in await preview.inner_text()
                        assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                        await birthday.get_by_label("In-game date").fill("2027-01-02")
                        assert not await preview.inner_text()
                        assert await page.evaluate("requests.length") == 10
                        await birthday.get_by_role("button", name="Preview seven days").click()
                        await page.wait_for_function("requests.length === 11")
                        request = await page.evaluate("requests[10]")
                        await deliver(id=request["id"], result={"structuredContent": {
                            "status": "roster_observation_pending", "pending_roster_at": "2099-01-02T10:00:00Z",
                            "action": "Check the roster observation time or supply the names confirmed in game.",
                            "future_counts": [{"item_id": "crop.2", "quantity": 1, "observed_at": "2099-01-02T10:00:00Z"}]}})
                        await preview.get_by_text("Check the roster observation time", exact=False).first.wait_for()
                        assert "crop.2" in await preview.inner_text()
                        assert "No confirmed birthdays" not in await preview.inner_text()
                        assert not await preview.locator("li").count()

                    invitation = await client.call_tool("what_should_i_do_next", {
                        "snowfall_invitation": {"neighbor": "Heyu", "starsea_encounters": 0}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": invitation.structuredContent})
                    await frame.get_by_text("Heyu · Move-in requirements").wait_for()
                    first = await frame.locator("#first").inner_text()
                    assert "Starsea encounters · 0" in first and "Bond level · unknown" in first
                    assert "Season cutoff" in first and "Invalid Date" not in first

                    # Keep is a visit minimum. Editing the estimate must not change either planet's bag.
                    await page.evaluate("window.requests=[]")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": original})
                    two = await client.call_tool("what_should_i_do_next", original)
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": two.structuredContent})
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 1")
                    await answer_visit()
                    await page.wait_for_function("requests.length === 2")
                    bag = frame.locator("#bag")
                    await bag.locator("summary").click()
                    assert await bag.get_by_label("Bag item").input_value() == "crop.1"
                    amount = bag.get_by_role("spinbutton", name="Minimum to keep")
                    assert await amount.input_value() == "10"
                    await amount.fill("-1")
                    await bag.get_by_role("button", name="Update estimate").click()
                    assert await amount.evaluate("e => !e.validity.valid")
                    await amount.fill("3")
                    await amount.press("Enter")
                    await page.wait_for_function("requests.length === 3")
                    assert await amount.is_disabled()
                    assert await page.evaluate("requests[2].params.arguments") == {
                        **original, **planets[0], "keep_in_bag": {"crop.1": 3}}
                    await deliver(id=await page.evaluate("requests[2].id"), result={"structuredContent": {
                        "matching_planets": planets[:1], "recommendations": [{"action": "Use the wrong bag."}],
                        "recorded_harvest": {"role": planets[1]}}})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    assert await amount.input_value() == "3"
                    await bag.get_by_role("button", name="Update estimate").click()
                    await page.wait_for_function("requests.length === 4")
                    await answer_visit()
                    await page.wait_for_function("requests.length === 5")
                    assert await page.evaluate("requests[4].params.structuredContent.keep_in_bag") == {"crop.1": 3}
                    assert "Refresh the shop and board" in await frame.locator("#card").text_content()
                    await bag.locator("summary").click()
                    assert await amount.input_value() == "3"
                    assert "1 left after packing" in await bag.inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="42 · hill").click()
                    await page.wait_for_function("requests.length === 6")
                    assert await page.evaluate("requests[5].params.arguments") == {**original, **planets[1]}
                    await answer_visit()
                    await page.wait_for_function("requests.length === 7")
                    await bag.locator("summary").click()
                    assert "keep 9 of 9 counted" in await bag.inner_text()
                    assert await amount.input_value() == "10"
                    unchanged = await client.call_tool("what_should_i_do_next", {**original, **planets[0]})
                    assert unchanged.structuredContent["recorded_harvest"]["stacks"][0]["quantity"] == 4

                    # Four wheat cover two batches of buns. Only the public recipe is a fixture.
                    def buns(slug, crafts, language, **_):
                        assert slug == "buns"
                        slot = {"label": "Wheat", "quantity": crafts * 2,
                                "alternatives": [{"id": "crop.1", "name": "Wheat"}], "options_partial": False}
                        return {"status": "ok", "name": "Buns", "crafts": crafts, "requirements": [slot]}

                    batches = {**planets[0], "crafts_before_sale": {"buns": 3}}
                    await page.evaluate("window.requests=[]")
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), patch("petit_mcp.recipes.plan", side_effect=buns):
                        await deliver(method="ui/notifications/tool-input", params={"arguments": batches})
                        short = await what_should_i_do_next(**batches)
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": short})
                        await bag.locator("summary").click()
                        assert "2 × Wheat still unfilled" in await bag.inner_text()
                        assert "Try 2 × Buns instead of 3." in await bag.inner_text()
                        await bag.get_by_role("button", name="extra crafts · Buns from 3 to 2").click()
                        await page.wait_for_function("requests.length === 1")
                        reduce = await page.evaluate("requests[0]")
                        assert reduce["params"]["arguments"] == {**batches, "crafts_before_sale": {"buns": 2}}
                        packed = await what_should_i_do_next(**reduce["params"]["arguments"])
                        await deliver(id=reduce["id"], result={"structuredContent": packed})
                        await page.wait_for_function("requests.length === 2")
                        await bag.get_by_role("button", name="Restore original crafts").click()
                        await page.wait_for_function("requests.length === 3")
                        restore = await page.evaluate("requests[2]")
                        assert restore["params"]["arguments"] == batches
                        await deliver(id=restore["id"], result={"structuredContent": short})
                        await page.wait_for_function("requests.length === 4")
                        await page.evaluate("window.requests=[]")
                        await bag.locator("summary").click()
                        await bag.get_by_role("button", name="Find gathering stops").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        assert request["params"]["arguments"] == {**batches, "find_stops": True}
                        def locations(path, ids=None, langs=None, lang=None):
                            if path == "/search-index":
                                assert ids is None and lang == "eng"
                                return {"status": "ok", "data": [{"id": "crop.1", "name": "Wheat", "category": "crop"}]}
                            assert path == "/entities" and langs == "eng"
                            if ids == "crop.1":
                                return {"status": "ok", "data": [{"id": ids, "name": "Wheat", "locations": [{"id": "planetoid.farm"}]}]}
                            assert ids == "planetoid.farm"
                            return {"status": "ok", "data": [{"id": ids, "name": "Hill farm"}]}
                        with patch("petit_mcp.catalogue.fetch", side_effect=locations):
                            route = await what_should_i_do_next(**request["params"]["arguments"])
                        await deliver(id=request["id"], result={"structuredContent": route})
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.find_stops")
                        assert "Hill farm" in await bag.inner_text()
                        assert "Buns · 2 × Wheat" in await bag.inner_text()
                        assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                        await bag.get_by_role("button", name="Skip gathering stops").click()
                        await page.wait_for_function("requests.length === 3")
                        remove = await page.evaluate("requests[2]")
                        assert remove["params"]["arguments"] == {**batches, "find_stops": False}
                        await deliver(id=remove["id"], result={"structuredContent": short})
                        await page.wait_for_function("requests.length === 4")
                        assert not await page.evaluate("requests[3].params.structuredContent.find_stops")
                        await page.evaluate("window.requests=[]")
                        await deliver(method="ui/notifications/tool-input", params={"arguments": batches})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": short})
                        await bag.locator("summary").click()
                        crafts = bag.get_by_role("spinbutton", name="Crafts before selling")
                        assert await crafts.input_value() == "3"
                        await crafts.fill("2")
                        await bag.get_by_role("button", name="Recheck ingredients").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        assert request["params"]["arguments"] == {**batches, "crafts_before_sale": {"buns": 2}}
                        packed = await what_should_i_do_next(**request["params"]["arguments"])
                        await deliver(id=request["id"], result={"structuredContent": packed})
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.crafts_before_sale") == {"buns": 2}
                    await bag.locator("summary").click()
                    assert "4 for cooking" in await bag.inner_text()
                    assert "4 for Buns" in await bag.inner_text()
                    assert await bag.get_by_label("Recipe", exact=True).locator("option:checked").inner_text() == "Buns · 2 planned"
                    assert "Wheat · crop.1 · 4 counted" in await bag.get_by_label("Bag item").inner_text()
                    assert "keep 4 of 4 counted" in await bag.inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await crafts.fill("0")
                    await crafts.press("Enter")
                    await page.wait_for_function("requests.length === 3")
                    assert await page.evaluate("requests[2].params.arguments") == {
                        **planets[0], "keep_in_bag": {}, "crafts_before_sale": None}
                    await answer_visit()
                    await page.wait_for_function("requests.length === 4")
                    assert await page.evaluate("requests[3].params.structuredContent.crafts_before_sale") is None
                    await bag.locator("summary").click()
                    assert await crafts.input_value() == "0"

                    # The cooking goal uses the same visit budget as the rest of the plan.
                    added = await client.call_tool("save_goal", {"id": "bake", "title": "Bake a snack",
                                                                 "priority": 5, "minutes": 8})
                    assert not added.isError
                    # Untimed visits recommend three goals, but players can start with any open goal.
                    fourth = await client.call_tool("save_goal", {"id": "explore", "title": "Explore the shore",
                                                                  "priority": 1})
                    assert not fourth.isError
                    await page.evaluate("window.requests=[]")
                    unlimited = await client.call_tool("what_should_i_do_next", planets[0])
                    await deliver(method="ui/notifications/tool-input", params={"arguments": planets[0]})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": unlimited.structuredContent})
                    await frame.get_by_text("Choose a first goal", exact=True).click()
                    assert await picker.locator("option").count() == 4
                    await picker.select_option("explore")
                    assert "first three goals" in await order_preview.inner_text()
                    assert "Explore the shore" in await order_preview.inner_text()
                    assert await page.evaluate("requests.length") == 0
                    await frame.get_by_role("button", name="Try this goal first").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"]["arguments"] == {**planets[0], "first_goal_id": "explore"}
                    changed = await client.call_tool(**request["params"])
                    await deliver(id=request["id"], result={"structuredContent": changed.structuredContent})
                    await frame.get_by_role("heading", name="Explore the shore").wait_for()
                    await page.wait_for_function("requests.length === 2")
                    assert not (await client.call_tool("delete_goal", {"id": "explore"})).isError
                    # The automatic offer adds watering. Ask for the longer planting goal instead.
                    await page.evaluate("window.requests=[]")
                    limited = {**planets[0], "minutes": 8, "visit_estimates": {"plant": 11}}
                    trial = await client.call_tool("what_should_i_do_next", limited)
                    await deliver(method="ui/notifications/tool-input", params={"arguments": limited})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": trial.structuredContent})
                    await frame.get_by_text("Fit another goal", exact=True).click()
                    more = frame.locator("#longer-visit details")
                    assert "Plant fruit" in await more.inner_text()
                    assert "Water seedlings" not in await more.inner_text()
                    await more.get_by_role("button", name="Try 19 minutes").click()
                    await page.wait_for_function("requests.length === 1")
                    longer = await page.evaluate("requests[0]")
                    assert longer["params"]["arguments"] == {**limited, "minutes": 19}
                    expanded = await client.call_tool(**longer["params"])
                    assert expanded.structuredContent["session_plan"]["ordered_goal_ids"] == ["bake", "plant"]
                    await deliver(id=longer["id"], result={"structuredContent": expanded.structuredContent})
                    await page.wait_for_function("requests.length === 2")
                    linked = {**planets[0], "minutes": 8, "crafts_by_goal": {"bake": {"buns": 2}}}
                    await page.evaluate("window.requests=[]")
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), patch("petit_mcp.recipes.plan", side_effect=buns):
                        # The assistant linked two recipes for this visit without editing either saved goal.
                        temporary = {**linked, "crafts_by_goal": {"plant": {"buns": 1}, "bake": {"buns": 1}},
                                     "reserve_goal_ids": ["plant", "bake"]}
                        crowded = {**temporary, "crafts_by_goal": {"plant": {"buns": 1}, "bake": {"buns": 2}}}
                        # Finishing keeps both batches off the sale list, even when the goal link disappears.
                        held = {**temporary, "minutes": 10, "crafts_before_sale": {"buns": 1}, "first_goal_id": "bake"}
                        await deliver(method="ui/notifications/tool-input", params={"arguments": held})
                        cooking = await what_should_i_do_next(**held)
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": cooking})
                        await frame.get_by_role("button", name="Finish goal · Bake a snack").click()
                        await answer_tool("list_goals", {"goal_id": "bake"})
                        await frame.get_by_text("Ingredients stay set aside", exact=False).wait_for()
                        await frame.get_by_role("button", name="Mark finished").click()
                        await answer_tool("edit_goal", {"id": "bake", "changes": {"done": True}})
                        await page.wait_for_function("requests.length === 1")
                        update = await page.evaluate("requests.shift()")
                        kept = {**held, "minutes": 2, "first_goal_id": None, "visit_estimates": {},
                                "crafts_by_goal": {"plant": {"buns": 1}}, "reserve_goal_ids": ["plant"],
                                "crafts_before_sale": {"buns": 2}}
                        assert update["params"]["arguments"] == kept, update
                        packed = await what_should_i_do_next(**kept)
                        assert packed["recorded_harvest"]["goal_crafts"][0]["included"]
                        await deliver(id=update["id"], result={"structuredContent": packed})
                        await page.wait_for_function("requests.length === 1")
                        await page.evaluate("requests.shift()")
                        await bag.locator("summary").click()
                        assert "2 × Wheat still unfilled" in await bag.inner_text()
                        await frame.get_by_role("button", name="Undo finish").click()
                        await answer_tool("edit_goal", {"id": "bake", "changes": {"done": False}})
                        await page.wait_for_function("requests.length === 1")
                        undo = await page.evaluate("requests.shift()")
                        assert undo["params"]["arguments"] == {**held, "visit_estimates": {}}
                        await deliver(id=undo["id"], result={"structuredContent": cooking})
                        await page.wait_for_function("requests.length === 1")
                        await page.evaluate("requests.shift()")

                        # Putting a goal away releases its own order without spending minutes or touching extras.
                        search = await find_saved("Bake a snack")
                        pause = search.get_by_role("button", name="Put away for later · Bake a snack")
                        await pause.click()
                        await search.get_by_text("Remove from this visit’s packing list · 1 × buns").wait_for()
                        await search.get_by_role("button", name="Cancel", exact=True).click()
                        assert await page.evaluate("requests.length") == 0
                        await pause.click()
                        await search.get_by_role("button", name="Put goal away").click()
                        await answer_tool("edit_goal", {"id": "bake", "changes": {"paused": True}})
                        await page.wait_for_function("requests.length === 1")
                        change = await page.evaluate("requests.shift()")
                        released = {**kept, "minutes": 10, "crafts_before_sale": {"buns": 1}}
                        assert change["params"]["arguments"] == released, change
                        remaining = await what_should_i_do_next(**released)
                        assert remaining["recorded_harvest"]["recipe_reserve"]["quantities"] == {"crop.1": 4}
                        await deliver(id=change["id"], result={"structuredContent": remaining})
                        await page.wait_for_function("requests.length === 1")
                        update = await page.evaluate("requests.shift().params.structuredContent")
                        assert update["goal_update"] == {"id": "bake", "paused": True}
                        assert update["reserve_goal_ids"] == ["plant"]
                        await frame.get_by_role("button", name="Undo put away").click()
                        await answer_tool("edit_goal", {"id": "bake", "changes": {"paused": False}})
                        await page.wait_for_function("requests.length === 1")
                        undo = await page.evaluate("requests.shift()")
                        assert undo["params"]["arguments"] == {**held, "visit_estimates": {}}
                        await deliver(id=undo["id"], result={"structuredContent": cooking})
                        await page.wait_for_function("requests.length === 1")
                        assert await page.evaluate("requests.shift().params.structuredContent.goal_update") == {
                            "id": "bake", "paused": False}
                        await deliver(method="ui/notifications/tool-input", params={"arguments": crowded})
                        shortage = await what_should_i_do_next(**crowded)
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": shortage})
                        await bag.get_by_role("button", name="Bake a snack · Buns from 2 to 1").click()
                        await page.wait_for_function("requests.length === 1")
                        reduce = await page.evaluate("requests[0]")
                        assert reduce["params"]["arguments"] == temporary
                        reduced = await what_should_i_do_next(**temporary)
                        await deliver(id=reduce["id"], result={"structuredContent": reduced})
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.crafts_by_goal") == temporary["crafts_by_goal"]
                        await frame.get_by_role("button", name="Restore original batches · Bake a snack").click()
                        await page.wait_for_function("requests.length === 3")
                        original = await page.evaluate("requests[2]")
                        assert original["params"]["arguments"] == crowded
                        await deliver(id=original["id"], result={"structuredContent": shortage})
                        await page.wait_for_function("requests.length === 4")
                        await page.evaluate("window.requests=[]")
                        await deliver(method="ui/notifications/tool-input", params={"arguments": temporary})
                        both = await what_should_i_do_next(**temporary)
                        assert not both.get("saved_goal_crafts")
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": both})
                        goals = frame.locator("#saved-crafts")
                        await goals.get_by_text("Plant fruit · 1 × buns · This visit only").wait_for()
                        await goals.get_by_role("button", name="Unlink for this visit · Bake a snack").click()
                        await page.wait_for_function("requests.length === 1")
                        remove = await page.evaluate("requests[0]")
                        assert remove["params"]["arguments"] == {**temporary, "crafts_by_goal": {"plant": {"buns": 1}},
                                                                  "reserve_goal_ids": ["plant"]}
                        with patch("petit_mcp.catalogue.fetch", return_value={"status": "unavailable"}):
                            only_plant = await what_should_i_do_next(**remove["params"]["arguments"])
                        await deliver(id=remove["id"], result={"structuredContent": only_plant})
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.included_cooking_goals") == ["plant"]
                        assert "Bake a snack" not in await goals.inner_text()
                        await page.evaluate("window.requests=[]")
                        saved = await client.call_tool("edit_goal", {"id": "bake", "changes": {"crafts": {"buns": 2}}})
                        assert not saved.isError
                        unlinked = {**planets[0], "minutes": 8}
                        second = await client.call_tool("edit_goal", {"id": "plant", "changes": {"crafts": {"buns": 1}}})
                        assert not second.isError
                        shared = await client.call_tool("what_should_i_do_next", unlinked)
                        await deliver(method="ui/notifications/tool-input", params={"arguments": unlinked})
                        # The same four wheat cannot cover both orders. Search leaves the visit untouched.
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                            **shared.structuredContent, "write_allowed": False}})
                        search = await find_saved("buns")
                        await search.get_by_role("button", name="Check ingredients for “Bake a snack”").click()
                        await page.wait_for_function("requests.length === 1")
                        one = await page.evaluate("requests.shift()")
                        assert one["params"] == {"name": "plan_crafting_session", "arguments": {
                            **planets[0], "language": "eng", "goal_ids": ["bake"]}}
                        one_goal = await plan_crafting_session(**one["params"]["arguments"])
                        await deliver(id=one["id"], result={"structuredContent": one_goal})
                        await search.get_by_text("Counted stacks cover this", exact=True).wait_for()
                        await search.get_by_role("button", name="Check 2 matching goals together").click()
                        await page.wait_for_function("requests.length === 1")
                        pair = await page.evaluate("requests.shift()")
                        assert sorted(pair["params"]["arguments"]["goal_ids"]) == ["bake", "plant"]
                        both = await plan_crafting_session(**pair["params"]["arguments"])
                        await deliver(id=pair["id"], result={"structuredContent": both})
                        await search.get_by_text("3 × Buns", exact=True).wait_for()
                        await search.get_by_text("Short on ingredients", exact=True).wait_for()
                        keep_batches = "Keep these batches before selling"
                        assert await search.get_by_role("button", name=keep_batches).count() == 2
                        await search.get_by_role("button", name="Check ingredients for “Bake a snack”").click()
                        await page.wait_for_function("requests.length === 1")
                        stale = await page.evaluate("requests.shift()")
                        await deliver(id=stale["id"], result={"structuredContent": both})
                        await search.get_by_text("Couldn’t confirm the saved batches.", exact=False).wait_for()
                        await search.get_by_label("Words from a saved goal").fill("other")
                        assert not await search.get_by_text("3 × Buns", exact=True).count()
                        assert not await search.get_by_role("button", name="Check 2 matching goals together").count()
                        assert await page.evaluate("requests.length") == 0
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": shared.structuredContent})
                        await frame.get_by_label("Ingredient in saved recipes").fill("Wheat")
                        await goals.get_by_role("button", name="Find uses", exact=True).click()
                        await page.wait_for_function("requests.length === 1")
                        lookup = await page.evaluate("requests.shift()")
                        uses = await find_goals_by_ingredient(**lookup["params"]["arguments"])
                        await deliver(id=lookup["id"], result={"structuredContent": uses})
                        together = goals.get_by_role("button", name="Check 2 matching goals together")
                        await together.click()
                        await page.wait_for_function("requests.length === 1")
                        compare = await page.evaluate("requests.shift()")
                        requested = compare["params"]["arguments"]
                        assert sorted(requested["goal_ids"]) == ["bake", "plant"]
                        assert "crafts_by_recipe" not in requested
                        all_three = await plan_crafting_session(**requested)
                        assert all_three["recipes"][0]["crafts"] == 3
                        swapped = {"plant": {"buns": 2}, "bake": {"buns": 1}}
                        await deliver(id=compare["id"], result={"structuredContent": {**all_three, "crafts_by_goal": swapped}})
                        await goals.get_by_text("Couldn’t confirm the saved batches.", exact=False).wait_for()
                        await together.click()
                        await page.wait_for_function("requests.length === 1")
                        retry = await page.evaluate("requests.shift()")
                        await deliver(id=retry["id"], result={"structuredContent": all_three})
                        await goals.get_by_text("3 × Buns", exact=True).wait_for()
                        await goals.get_by_role("button", name="Try 2 × Buns").click()
                        await page.wait_for_function("requests.length === 1")
                        preview = await page.evaluate("requests.shift()")
                        reduced_args = preview["params"]["arguments"]
                        assert reduced_args == {**planets[0], "language": "eng", "crafts_by_recipe": {"buns": 2}}
                        reduced_list = await plan_crafting_session(**reduced_args)
                        await deliver(id=preview["id"], result={"structuredContent": reduced_list})
                        await goals.get_by_role("button", name="Check original quantities").click()
                        assert not await goals.get_by_role("button", name=keep_batches).count()
                        await page.wait_for_function("requests.length === 1")
                        restored = await page.evaluate("requests.shift()")
                        assert restored["params"]["arguments"] == requested
                        await deliver(id=restored["id"], result={"structuredContent": all_three})
                        await goals.get_by_role("button", name=keep_batches).click()
                        await page.wait_for_function("requests.length === 1")
                        packing = await page.evaluate("requests.shift()")
                        pack_args = packing["params"]["arguments"]
                        assert packing["params"]["name"] == "what_should_i_do_next"
                        assert sorted(pack_args["reserve_goal_ids"]) == ["bake", "plant"]
                        assert {**pack_args, "reserve_goal_ids": ["plant", "bake"]} == crowded
                        combined = await what_should_i_do_next(**pack_args)
                        await deliver(id=packing["id"], result={"structuredContent": combined})
                        await page.wait_for_function("requests.length === 1")
                        notice = await page.evaluate("requests.shift().params.structuredContent")
                        assert sorted(notice["included_cooking_goals"]) == ["bake", "plant"]
                        assert sorted(notice["reserve_goal_ids"]) == ["bake", "plant"]
                        next_check = next(row for row in combined["recommendations"] if row.get("bag_sale_status"))
                        assert next_check["action"] in await bag.inner_text()
                        assert "2 × Wheat still unfilled" in await bag.inner_text()
                        await bag.get_by_role("button", name="Undo packing change").click()
                        await page.wait_for_function("requests.length === 1")
                        unpack = await page.evaluate("requests.shift()")
                        assert unpack["params"]["arguments"] == {**unlinked, "crafts_by_goal": None, "reserve_goal_ids": []}
                        await deliver(id=unpack["id"], result={"structuredContent": shared.structuredContent})
                        await page.wait_for_function("requests.length === 1")
                        removed = await page.evaluate("requests.shift().params.structuredContent")
                        assert removed["reserve_goal_ids"] == removed["included_cooking_goals"] == []
                        assert removed["crafts_by_goal"] == {}
                        assert not await bag.get_by_role("button", name="Undo packing change").count()
                        clear = await client.call_tool("edit_goal", {"id": "plant", "changes": {"crafts": None}})
                        assert not clear.isError
                        initial = await client.call_tool("what_should_i_do_next", unlinked)
                        assert initial.structuredContent["saved_goal_crafts"] == linked["crafts_by_goal"]
                        assert not initial.structuredContent.get("recorded_harvest")
                        await deliver(method="ui/notifications/tool-input", params={"arguments": unlinked})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": initial.structuredContent})
                        pack = frame.get_by_role("button", name="Pack when scheduled · Bake a snack")
                        ingredients = frame.get_by_role("button", name="Check ingredients · Bake a snack")
                        ingredient = frame.get_by_label("Ingredient in saved recipes")
                        await ingredient.fill("Wheat")
                        await frame.get_by_role("button", name="Find uses", exact=True).click()
                        await page.wait_for_function("requests.length === 1")
                        lookup = await page.evaluate("requests.shift()")
                        assert lookup["params"] == {"name": "find_goals_by_ingredient",
                                                    "arguments": {"ingredient": "Wheat", "language": "eng", "offset": 0}}
                        wheat = buns("buns", 1, "eng")
                        wheat["requirements"][0]["alternatives"].append({"id": "crop.2", "name": "Plump Wheat"})
                        with patch("petit_mcp.recipes.plan", return_value=wheat):
                            uses = await find_goals_by_ingredient(**lookup["params"]["arguments"])
                        stale = {**uses, "crafts_by_goal": {"bake": {"buns": 2, "pie": 1}}}
                        await deliver(id=lookup["id"], result={"structuredContent": stale})
                        await frame.get_by_text("Couldn’t confirm the saved recipes.", exact=False).wait_for()
                        await frame.get_by_role("button", name="Find uses", exact=True).click()
                        await page.wait_for_function("requests.length === 1")
                        lookup = await page.evaluate("requests.shift()")
                        await deliver(id=lookup["id"], result={"structuredContent": uses})
                        summary = frame.get_by_text("Bake a snack · 2 × Buns · 4 × Wheat · 2 matching options", exact=True)
                        await summary.click()
                        await frame.get_by_text("Plump Wheat [crop.2]", exact=True).wait_for()
                        matched = goals.locator(".comparison").filter(has_text="Plump Wheat")
                        result = goals.locator(".comparison").filter(has_text="Bake a snack").get_by_role("status")
                        await matched.get_by_role("button", name="Check ingredients · Bake a snack").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        args = {**planets[0], "language": "eng", "crafts_by_recipe": {"buns": 2}}
                        assert request["params"] == {"name": "plan_crafting_session", "arguments": args}
                        wrong = await plan_crafting_session(**{**args, "crafts_by_recipe": {"buns": 1}})
                        await deliver(id=request["id"], result={"structuredContent": wrong})
                        await result.get_by_text("Couldn’t confirm the whole list", exact=False).wait_for()
                        await ingredient.fill("Pear")
                        assert await summary.count() == 0
                        assert "Bake a snack · 2 × buns" in await goals.inner_text()
                        await ingredients.click()
                        await page.wait_for_function("requests.length === 2")
                        retry = await page.evaluate("requests[1]")
                        assert retry["params"] == request["params"]
                        checked = await plan_crafting_session(**args)
                        await deliver(id=retry["id"], result={"structuredContent": checked})
                        await result.get_by_text("2 × Buns").wait_for()
                        assert "4 × Wheat" in await result.inner_text()
                        assert "Counted stacks cover this" in await result.inner_text()
                        assert await page.evaluate("requests.length") == 2
                        gift = {**planets[0], "name": "Dawn", "visited_at": datetime.now(UTC).isoformat()}
                        report = await client.call_tool("record_neighbor_visit", {**gift, "gift": "crop.1"})
                        assert not report.isError
                        await ingredients.click()
                        await page.wait_for_function("requests.length === 3")
                        recheck = await page.evaluate("requests[2]")
                        warned = await plan_crafting_session(**recheck["params"]["arguments"])
                        await deliver(id=recheck["id"], result={"structuredContent": warned})
                        await result.get_by_text("Recount after gifting", exact=True).wait_for()
                        assert "Recount Wheat [crop.1] before cooking" in await result.inner_text()
                        assert "Counted stacks cover this" not in await result.inner_text()
                        removed = await client.call_tool("forget_neighbor_visit", gift)
                        assert not removed.isError
                        await page.evaluate("window.requests=[]")
                        await pack.click()
                        await page.wait_for_function("requests.length === 1")
                        saved_request = await page.evaluate("requests[0]")
                        assert saved_request["params"]["arguments"] == linked
                        await deliver(id=saved_request["id"], result={"structuredContent": initial.structuredContent})
                        await frame.get_by_text("Couldn’t open that", exact=False).wait_for()
                        await page.evaluate("window.requests=[]")
                        await pack.click()
                        await page.wait_for_function("requests.length === 1")
                        check = await page.evaluate("requests[0]")
                        packed = await what_should_i_do_next(**check["params"]["arguments"])
                        await deliver(id=check["id"], result={"structuredContent": packed})
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.included_cooking_goals") == ["bake"]
                        await page.evaluate("window.requests=[]")

                        # Query this exact stack without applying a half-entered minimum or matching Plump Wheat.
                        await bag.get_by_text("What to keep before selling").click()
                        minimum = bag.get_by_role("spinbutton", name="Minimum to keep")
                        await minimum.fill("3")
                        find = bag.get_by_role("button", name="Find recipe goals")
                        await find.click()
                        await page.wait_for_function("requests.length === 1")
                        lookup = await page.evaluate("requests.shift()")
                        assert lookup["params"] == {"name": "find_goals_by_ingredient",
                                                    "arguments": {"ingredient": "crop.1", "language": "eng", "offset": 0}}
                        assert await ingredient.input_value() == "crop.1"
                        assert await goals.locator("h2").first.evaluate("e => e.ownerDocument.activeElement === e")
                        with patch("petit_mcp.recipes.plan", return_value=wheat):
                            exact = await find_goals_by_ingredient(**lookup["params"]["arguments"])
                        await deliver(id=lookup["id"], result={"structuredContent": exact})
                        await goals.get_by_text("Bake a snack · 2 × Buns · 4 × Wheat as an option", exact=True).wait_for()
                        assert "Plump Wheat" not in await goals.inner_text()
                        assert "Bake a snack · 2 × buns" not in await goals.inner_text()
                        await goals.get_by_role("button", name="Back to your bag").click()
                        assert await bag.get_by_label("Bag item").evaluate("e => e.ownerDocument.activeElement === e")
                        assert await minimum.input_value() == "3"
                        assert await page.evaluate("requests.length") == 0
                        assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                        await frame.get_by_role("button", name="Unlink for this visit · Bake a snack").click()
                        await page.wait_for_function("requests.length === 1")
                        remove = await page.evaluate("requests[0]")
                        assert remove["params"]["arguments"] == {**unlinked, "crafts_by_goal": None, "keep_in_bag": {}}
                        cleared = await what_should_i_do_next(**remove["params"]["arguments"])
                        await deliver(id=remove["id"], result={"structuredContent": cleared})
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.included_cooking_goals") == []
                        await pack.wait_for()
                        await page.evaluate("window.requests=[]")
                        # Skip an unlinked, saved recipe without briefly pricing the reserved wheat.
                        protect = frame.get_by_role("button", name="Skip and keep ingredients")
                        await protect.click()
                        await page.wait_for_function("requests.length === 1")
                        skip_keep = await page.evaluate("requests[0]")
                        protected_args = {**linked, "skip_goal_ids": ["bake"], "reserve_goal_ids": ["bake"], "keep_in_bag": {}}
                        assert skip_keep["params"]["arguments"] == protected_args, skip_keep
                        protected = await what_should_i_do_next(**protected_args)
                        await deliver(id=skip_keep["id"], result={"structuredContent": {**protected, "skipped_goals": []}})
                        await frame.get_by_text("Couldn’t open that", exact=False).wait_for()
                        await protect.click()
                        await page.wait_for_function("requests.length === 2")
                        retry = await page.evaluate("requests[1]")
                        assert retry["params"] == skip_keep["params"]
                        await deliver(id=retry["id"], result={"structuredContent": protected})
                        await frame.locator("#skipped").get_by_text("Ingredients on the packing list").wait_for()
                        await page.wait_for_function("requests.length === 3")
                        selection = await page.evaluate("requests[2].params.structuredContent")
                        assert selection["skip_goal_ids"] == selection["reserve_goal_ids"] == selection["included_cooking_goals"] == ["bake"]
                        assert selection["crafts_by_goal"] == {"bake": {"buns": 2}}
                        await bag.locator("summary").click()
                        assert "keep 4 of 4 counted" in await bag.inner_text()
                        await page.evaluate("window.requests=[]")

                        # Even an already skipped goal may have a separate reservation for later.
                        search = await find_saved("Bake a snack")
                        await search.get_by_role("button", name="Put away for later · Bake a snack").click()
                        await search.get_by_role("button", name="Put goal away").click()
                        await answer_tool("edit_goal", {"id": "bake", "changes": {"paused": True}})
                        await answer_tool("what_should_i_do_next", {
                            **unlinked, "first_goal_id": None, "skip_goal_ids": [], "visit_estimates": {},
                            "keep_in_bag": {}, "crafts_by_goal": None, "reserve_goal_ids": []})
                        await page.wait_for_function("requests.length === 1")
                        selection = await page.evaluate("requests.shift().params.structuredContent")
                        assert selection["skip_goal_ids"] == selection["reserve_goal_ids"] == []
                        await frame.get_by_text("Kept 4 → 0 · 4 left after packing.", exact=False).wait_for()
                        await frame.get_by_role("button", name="Review updated bag").click()
                        assert await bag.locator("details").evaluate("e => e.open")
                        await frame.get_by_role("button", name="Undo put away").click()
                        await answer_tool("edit_goal", {"id": "bake", "changes": {"paused": False}})
                        await page.wait_for_function("requests.length === 1")
                        undo = await page.evaluate("requests.shift()")
                        assert undo["params"]["arguments"] == {**protected_args, "first_goal_id": None, "visit_estimates": {}}
                        await deliver(id=undo["id"], result={"structuredContent": protected})
                        await page.wait_for_function("requests.length === 1")
                        restored = await page.evaluate("requests.shift().params.structuredContent")
                        assert restored["skip_goal_ids"] == restored["reserve_goal_ids"] == ["bake"]
                        await deliver(method="ui/notifications/tool-input", params={"arguments": linked})
                        plan = await what_should_i_do_next(**linked)
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": plan})
                        await bag.get_by_text("In this visit · Bake a snack · 2 × buns").wait_for()
                        await frame.get_by_role("button", name="Skip goal for now").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        assert request["params"]["arguments"] == {**linked, "skip_goal_ids": ["bake"]}
                        with patch("petit_mcp.catalogue.fetch", return_value={"status": "unavailable"}):
                            later = await what_should_i_do_next(**request["params"]["arguments"])
                        assert "recipe_reserve" not in later["recorded_harvest"]
                        await deliver(id=request["id"], result={"structuredContent": later})
                        await bag.get_by_text("Outside this visit · Bake a snack · 2 × buns").wait_for()
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.included_cooking_goals") == []
                        keep_later = bag.get_by_role("button", name="Keep ingredients for later · Bake a snack")
                        assert (await keep_later.bounding_box())["height"] >= 44
                        await page.evaluate("window.requests=[]")
                        await keep_later.click()
                        await page.wait_for_function("requests.length === 1")
                        await deliver(id=await page.evaluate("requests[0].id"), result={"structuredContent": later})
                        await frame.get_by_text("Couldn’t open that", exact=False).wait_for()
                        assert await page.evaluate("requests.length") == 1
                        await page.evaluate("window.requests=[]")
                        await keep_later.click()
                        await page.wait_for_function("requests.length === 1")
                        hold = await page.evaluate("requests[0]")
                        assert hold["params"]["arguments"] == {**linked, "skip_goal_ids": ["bake"], "reserve_goal_ids": ["bake"]}
                        held = await what_should_i_do_next(**hold["params"]["arguments"])
                        assert held["session_plan"] == later["session_plan"]
                        await deliver(id=hold["id"], result={"structuredContent": held})
                        await bag.get_by_text("Keeping for later · Bake a snack · 2 × buns").wait_for()
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.reserve_goal_ids") == ["bake"]
                        await bag.locator("summary").click()
                        assert "keep 4 of 4 counted" in await bag.inner_text()
                        await frame.get_by_role("button", name="Bring back").click()
                        await page.wait_for_function("requests.length === 3")
                        request = await page.evaluate("requests[2]")
                        restored = await what_should_i_do_next(**request["params"]["arguments"])
                        await deliver(id=request["id"], result={"structuredContent": restored})
                        await bag.get_by_text("In this visit · Bake a snack · 2 × buns").wait_for()
                        await page.wait_for_function("requests.length === 4")
                        assert await page.evaluate("requests[3].params.structuredContent.included_cooking_goals") == ["bake"]
                        await bag.locator("summary").click()
                        assert "keep 4 of 4 counted" in await bag.inner_text()
                        await bag.get_by_role("button", name="Keep only when scheduled · Bake a snack").click()
                        await page.wait_for_function("requests.length === 5")
                        release = await page.evaluate("requests[4]")
                        assert release["params"]["arguments"]["reserve_goal_ids"] == []
                        await deliver(id=release["id"], result={"structuredContent": plan})
                        await page.wait_for_function("requests.length === 6")
                        assert await page.evaluate("requests[5].params.structuredContent.reserve_goal_ids") == []

                    # Reprice just the seed list, preserving the planned recipe and the visit length.
                    order = {"crops": {"Rice": 4}, "available_dough": 9}
                    trip = {**linked, "seed_order": order}
                    await page.evaluate("window.requests=[]")

                    async def seed_visit(args):
                        prices = {"sections": [{"id": "crops", "rows": [
                            {"crop": {"eng": "Rice"}, "seed": [{"name": {"eng": "Rice Seeds"}}], "seed_price": 3, "limit": 6},
                            {"crop": {"eng": "Wheat"}, "seed": [{"name": {"eng": "Wheat Seeds"}}], "seed_price": 2, "limit": 4},
                            {"item": [{"ref": "crop.1", "name": {"eng": "Wheat"}}], "grade": {"eng": "Regular"}}]}]}
                        with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), patch("petit_mcp.recipes.plan", side_effect=buns), \
                                patch("petit_mcp.catalogue.fetch", side_effect=lambda *a, **k: {"status": "ok", "data": prices}):
                            return await what_should_i_do_next(**{**args, "seed_order": seed_shopping.Order(**args["seed_order"])})

                    await deliver(method="ui/notifications/tool-input", params={"arguments": trip})
                    initial = await seed_visit(trip)
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": initial})
                    await frame.get_by_text("4 × Rice · 12 Dough", exact=True).wait_for()
                    await frame.get_by_role("button", name="3 × Rice · 9 Dough total · 0 left").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    adjusted = {**linked, "seed_order": {**order, "crops": {"Rice": 3}}}
                    assert request["params"]["arguments"] == adjusted
                    await deliver(id=request["id"], result={"structuredContent": await seed_visit(adjusted)})
                    await frame.get_by_text("3 × Rice · 9 Dough", exact=True).wait_for()
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.seed_order") == adjusted["seed_order"]
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")

                    # Trim both crops without dropping the visit or packing instructions.
                    await page.evaluate("window.requests=[]")
                    mixed = {**linked, "seed_order": {"crops": {"Rice": 3, "Wheat": 3}, "available_dough": 5}}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": mixed})
                    shelf = {"observed_at": "2026-03-01T10:00:00Z", "facts": {"seeds": [{"name": "Wheat Seeds"}]}}
                    board = {"observed_at": "2026-03-02T10:00:00Z", "facts": {"entries": [
                        {"name": "Rice Seeds", "stale_period": False, "visit_code": "Garden"}]}}
                    readings = {"shop": {"status": "ok", **shelf}, "seed_list": board, "crop_list": {}}
                    with patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": readings[kind]):
                        visit = await seed_visit(mixed)
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": visit})
                    await frame.get_by_text("At home · Wheat", exact=True).wait_for()
                    await frame.get_by_text("Visit 1 · Garden · Rice", exact=True).wait_for()
                    await check_code_copy(frame, "Garden")
                    local_time = "stamp => new Date(stamp).toLocaleString(undefined, {dateStyle:'medium',timeStyle:'short'})"
                    for label, reading in (("Seen at home", shelf), ("Seed board", board)):
                        seen = await page.evaluate(local_time, reading["observed_at"])
                        await frame.get_by_text(f"{label} · {seen}", exact=True).wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="Try this smaller list").click()
                    await page.wait_for_function("requests.length === 1")
                    edit = await page.evaluate("requests[0]")
                    reduced = {**linked, "seed_order": {"crops": {"Rice": 1, "Wheat": 1}, "available_dough": 5}}
                    assert edit["params"]["arguments"] == reduced
                    await deliver(id=edit["id"], result={"structuredContent": await seed_visit(reduced)})
                    await frame.get_by_text("1 × Wheat · 2 Dough", exact=True).wait_for()
                    assert not await frame.get_by_text("Visit 1 · Garden · Rice").count()
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.seed_order") == reduced["seed_order"]
                    await page.evaluate("window.requests=[]")

                    # The best sale for the seed order and the full harvest can use different buyers.
                    deadline = await page.evaluate("Math.floor(Date.now() / 1000) + 600")
                    shop = {"status": "ok", "visit": "fixture", "observed_at": "2026-03-01T10:00:00Z",
                            "crop_period_expired": False, "facts": {"crop_refresh_end_unix": deadline, "crops": [
                                {"id": 1, "name": "Wheat", "unit_price": 5}, {"id": 2, "name": "Corn", "unit_price": 3}]}}
                    board = {"visit": "fixture", "observed_at": shop["observed_at"], "facts": {"entries": [
                        {"id": 1, "name": "Wheat", "unit_price": 9, "stale_period": False, "visit_code": "Garden"},
                        {"id": 2, "name": "Corn", "unit_price": 7, "stale_period": False, "visit_code": "Hill"}]}}
                    markets = {"shop": shop, "crop_list": board, "seed_list": {}}
                    # A zero budget prices the full order. Change several quantities and the sale together.
                    single = {**planets[0], "crop": "Wheat", "quantity": 5, "minutes": 15,
                              "seed_order": {"crops": {"Rice": 1, "Wheat": 1}, "available_dough": 5}}
                    edit_seeds = frame.get_by_text("Edit seed quantities or budget", exact=True)
                    funds = frame.get_by_label("Trip budget in Dough")
                    reprice = frame.get_by_role("button", name="Reprice seeds")
                    with patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": markets[kind]):
                        await deliver(method="ui/notifications/tool-input", params={"arguments": single})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": await seed_visit(single)})
                        await edit_seeds.click()
                        await frame.get_by_label("Rice", exact=True).fill("4")
                        await frame.get_by_label("Wheat", exact=True).fill("3")
                        await funds.fill("0")
                        await reprice.click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        changed = {**single, "seed_order": {"crops": {"Rice": 4, "Wheat": 3}, "available_dough": 0}}
                        assert request["params"]["arguments"] == changed
                        await deliver(id=request["id"], result={"structuredContent": await seed_visit(changed)})
                        await frame.get_by_text("18 Dough from the sale · covers the seed budget exactly").wait_for()
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.seed_order") == changed["seed_order"]
                        await edit_seeds.click()
                        assert await funds.input_value() == "0"
                        await funds.fill("")
                        await reprice.click()
                        await page.wait_for_function("requests.length === 3")
                        request = await page.evaluate("requests[2]")
                        blank = {**changed, "seed_order": {**changed["seed_order"], "available_dough": None}}
                        assert request["params"]["arguments"] == blank
                        await deliver(id=request["id"], result={"structuredContent": await seed_visit(blank)})
                        await page.wait_for_function("requests.length === 4")
                        assert "18 Dough from the sale" not in await frame.locator("#first").inner_text()
                    await page.evaluate("window.requests=[]")
                    report = {**planets[0], "name": "Rue", "visited_at": datetime.now().astimezone().isoformat()}
                    saved = await client.call_tool("record_neighbor_visit", {**report, "gift": "Wheat"})
                    assert not saved.isError
                    from_bag = {**planets[0], "keep_in_bag": {}, "seed_order": {"crops": {"Rice": 6}, "available_dough": 2}}
                    with patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": markets[kind]):
                        checked = await seed_visit(from_bag)
                    assert checked["recommendations"][0]["gift_matches"][0]["item_id"] == "crop.1"
                    await deliver(method="ui/notifications/tool-input", params={"arguments": from_bag})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": checked})
                    await frame.get_by_role("heading", name="Recount Regular Wheat before selling.").wait_for()
                    assert await frame.locator("#harvest").is_hidden()
                    assert "Gift reported" in await frame.locator("#first").inner_text()
                    sale_summary = frame.get_by_text("Check the sale and next steps", exact=True)
                    await iframe.evaluate("f => f.contentWindow.scrollTo(0,0)")
                    assert await sale_summary.evaluate("e => e.getBoundingClientRect().top >= 0 && e.getBoundingClientRect().bottom <= innerHeight")
                    await sale_summary.click()
                    assert "18 Dough from the sale" in await frame.locator("#later").inner_text()
                    await sale_summary.click()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    removed = await client.call_tool("forget_neighbor_visit", report)
                    assert not removed.isError
                    # An expired buyer board may still leave current home bids for the seed order.
                    await page.evaluate("window.requests=[]")
                    expired_board = {**board, "facts": {**board["facts"], "board_refresh_end_unix": 1}}
                    with patch("petit_mcp.server.get_market_observation",
                               side_effect=lambda kind="shop": expired_board if kind == "crop_list" else markets[kind]):
                        home_fallback = await seed_visit(from_bag)
                        await deliver(method="ui/notifications/tool-input", params={"arguments": from_bag})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": home_fallback})
                        await frame.get_by_text("Only home bids are included.", exact=False).first.wait_for()
                        travel = frame.locator("#sale-travel")
                        assert not await travel.get_by_role("button", name="Skip Garden").count()
                        await travel.get_by_role("button", name="Stay home this time").click(timeout=5000)
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        home_args = {**from_bag, "home_only": True}
                        assert request["params"]["arguments"] == home_args
                        await deliver(id=request["id"], result={"structuredContent": await seed_visit(home_args)})
                        await travel.get_by_text("Home bids only this visit", exact=True).wait_for()
                    stacks = [{"crop": "Wheat", "quantity": 2}, {"crop": "Corn", "quantity": 6}]
                    # A separate sale target can use a different buyer than the full harvest.
                    direct = {**planets[0], "harvest": stacks}
                    wheat_board = {**board, "facts": {**board["facts"], "filter_item_id": "1",
                                   "entries": [row for row in board["facts"]["entries"] if row["id"] == 1]}}
                    priced_stacks = [HarvestStack(**s) for s in stacks]
                    await page.evaluate("requests.length = 0")
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
                            patch("petit_mcp.server.get_market_observation",
                                  side_effect=lambda kind="shop": expired_board if kind == "crop_list" else markets[kind]):
                        expired_sale = await what_should_i_do_next(**planets[0], harvest=priced_stacks)
                        assert expired_sale["harvest_comparison"]["status"] == "needs_fresh_prices"
                        await deliver(method="ui/notifications/tool-input", params={"arguments": direct})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": expired_sale})
                        travel = frame.locator("#sale-travel")
                        await travel.get_by_role("button", name="Stay home this time").click(timeout=5000)
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        assert request["params"]["arguments"] == {**direct, "home_only": True}
                        home_sale = await what_should_i_do_next(**planets[0], harvest=priced_stacks, home_only=True)
                        await deliver(id=request["id"], result={"structuredContent": home_sale})
                        await travel.get_by_text("Home bids only this visit", exact=True).wait_for()
                        assert home_sale["harvest_comparison"]["home"]["total_proceeds"] == 28
                        assert not home_sale["harvest_comparison"]["complete_trips"]
                        await page.wait_for_function("requests.length === 2")
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
                            patch("petit_mcp.server.get_market_observation",
                                  side_effect=lambda kind="shop": wheat_board if kind == "crop_list" else markets[kind]):
                        filtered_sale = await what_should_i_do_next(**planets[0], harvest=priced_stacks)
                    await deliver(method="ui/notifications/tool-input", params={"arguments": direct})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": filtered_sale})
                    await frame.locator("#sale-travel").get_by_text("away bids unchecked for Corn", exact=False).wait_for()
                    await page.evaluate("window.requests=[]")
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
                            patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": markets[kind]):
                        full_sale = await what_should_i_do_next(**planets[0], harvest=priced_stacks)
                        await deliver(method="ui/notifications/tool-input", params={"arguments": direct})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": full_sale})
                        await frame.get_by_text("Raise a specific amount", exact=True).click()
                        amount = frame.get_by_role("spinbutton", name="Dough to raise")
                        await amount.fill("16")
                        await amount.press("Enter")
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        assert request["params"]["arguments"] == {**direct, "target_dough": 16}
                        smaller = await what_should_i_do_next(**planets[0], harvest=priced_stacks, target_dough=16)
                        await deliver(id=request["id"], result={"structuredContent": smaller})
                        await frame.get_by_text("18 Dough from the sale · 2 Dough above target").wait_for()
                        await frame.get_by_text("Left from the priced stacks · 6 × Corn").wait_for()
                        await check_code_copy(frame, "Garden")
                        backup = frame.get_by_text("Try Hill instead · 3 units", exact=True)
                        await backup.click()
                        await check_code_copy(frame, "Hill", denied=True)
                        assert not await frame.get_by_text("Copied Garden.", exact=True).count()
                        await frame.get_by_text("3 × Corn · buyer Hill · 7 each = 21 Dough").wait_for()
                        await frame.get_by_text("21 Dough from the sale · 5 Dough above target").wait_for()
                        await backup.click()
                        stay = frame.get_by_text("Stay home · 4 units instead of 2", exact=True)
                        await stay.click()
                        await frame.get_by_text("2 × Corn · home · 3 each = 6 Dough").wait_for()
                        await frame.get_by_text("16 Dough from the sale · exact target").wait_for()
                        await frame.get_by_text("Left from the priced stacks · 4 × Corn").wait_for()
                        assert "Visit code: Garden" in await frame.locator("#first").inner_text()
                        assert "Visit code: Hill" not in await frame.locator("#first").inner_text()
                        await frame.get_by_text("Compare selling all available stacks instead", exact=True).click()
                        await frame.get_by_text("For all priced stacks, check Hill. Choose one plan for these crops.").wait_for()
                        await frame.get_by_text("6 × Corn — Hill · 7 Dough each = 42 Dough").wait_for()
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.target_dough") == 16
                        await frame.get_by_text("Change sale target", exact=True).click()
                        assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                        await frame.get_by_role("button", name="Use full harvest").click()
                        await page.wait_for_function("requests.length === 3")
                        reset = await page.evaluate("requests[2]")
                        assert reset["params"]["arguments"] == {**direct, "target_dough": None}
                        await deliver(id=reset["id"], result={"structuredContent": full_sale})
                        await frame.get_by_text("Visit code: Hill", exact=True).wait_for()
                        away_quote = full_sale["harvest_comparison"]["complete_trips"][0]
                        slip = frame.locator(".worked-price-slip").first
                        await slip.get_by_text(f'{away_quote["total_proceeds"]} Dough', exact=True).wait_for()
                        assert await slip.get_by_text("buyer Hill", exact=False).count() == 1
                        await page.wait_for_function("requests.length === 4")
                        choices = frame.locator("#sale-travel")
                        await choices.get_by_role("button", name="Skip Hill").click()
                        await page.wait_for_function("requests.length === 5")
                        away = await page.evaluate("requests[4]")
                        assert away["params"]["arguments"] == {**direct, "target_dough": None, "skip_buyer_codes": ["Hill"]}
                        alternate = await what_should_i_do_next(**planets[0], harvest=priced_stacks, skip_buyer_codes=["Hill"])
                        await deliver(id=away["id"], result={"structuredContent": alternate})
                        await choices.get_by_text("Skipping Hill", exact=True).wait_for()
                        await page.wait_for_function("requests.length === 6")
                        await choices.get_by_role("button", name="Stay home this time").click()
                        await page.wait_for_function("requests.length === 7")
                        at_home = await page.evaluate("requests[6]")
                        assert at_home["params"]["arguments"] == {**away["params"]["arguments"], "home_only": True}
                        home_result = await what_should_i_do_next(**planets[0], harvest=priced_stacks,
                                                                  skip_buyer_codes=["Hill"], home_only=True)
                        await deliver(id=at_home["id"], result={"structuredContent": home_result})
                        await choices.get_by_text("Home bids only this visit").wait_for()
                        assert not home_result["harvest_comparison"]["complete_trips"]
                        priced_home = home_result["harvest_comparison"]["home"]
                        if not await slip.is_visible():
                            await frame.locator("#rest > summary").click()
                        await slip.get_by_text(f'{priced_home["total_proceeds"]} Dough', exact=True).wait_for()
                        assert await slip.get_by_text("At home", exact=True).count() == 1
                        await page.wait_for_function("requests.length === 8")
                        await choices.get_by_role("button", name="Compare all buyers").click()
                        await page.wait_for_function("requests.length === 9")
                        restored = await page.evaluate("requests[8]")
                        assert restored["params"]["arguments"] == {**direct, "target_dough": None, "home_only": False, "skip_buyer_codes": []}
                        await deliver(id=restored["id"], result={"structuredContent": full_sale})
                        await choices.get_by_role("button", name="Skip Hill").wait_for()
                        await page.wait_for_function("requests.length === 10")
                        # Price a fresh harvest, then disambiguate Wheat without retyping the Corn.
                        await page.evaluate("window.requests=[]")
                        await deliver(method="ui/notifications/tool-input", params={"arguments": planets[0]})
                        await deliver(method="ui/notifications/tool-result", params={
                            "structuredContent": await what_should_i_do_next(**planets[0])})
                        await frame.get_by_text("Compare a harvest", exact=True).click()
                        editor = frame.locator("#harvest")
                        names = editor.get_by_label("Crop or market ID")
                        units = editor.get_by_label("Units", exact=True)
                        await names.first.fill("Wheat")
                        await units.first.fill("2")
                        await editor.get_by_role("button", name="Add stack").click()
                        await names.last.fill("Corn")
                        await units.last.fill("6")
                        price = editor.get_by_role("button", name="Price harvest")
                        await price.click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        assert request["params"]["arguments"] == direct
                        board["facts"]["entries"].append({"id": 3, "name": "Wheat", "unit_price": 11,
                                                          "stale_period": False, "visit_code": "Brook"})
                        unclear = await what_should_i_do_next(**planets[0], harvest=priced_stacks)
                        await deliver(id=request["id"], result={"structuredContent": unclear})
                        grade = editor.get_by_label("Grade of Wheat")
                        await grade.wait_for()
                        assert await grade.input_value() == ""
                        assert await units.last.input_value() == "6"
                        assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                        await grade.select_option("3")
                        await units.first.fill("4")
                        await units.last.fill("0")
                        await price.click()
                        await page.wait_for_function("requests.length === 3")
                        request = await page.evaluate("requests[2]")
                        revised = [{"crop": "3", "quantity": 4}]
                        assert request["params"]["arguments"] == {**planets[0], "harvest": revised}
                        quote = await what_should_i_do_next(**planets[0], harvest=[HarvestStack(**revised[0])])
                        await deliver(id=request["id"], result={"structuredContent": quote})
                        await frame.get_by_text("Visit code: Brook", exact=True).wait_for()
                        await page.wait_for_function("requests.length === 4")
                        assert await page.evaluate("requests[3].params.structuredContent.harvest") == revised
                        board["facts"]["entries"].pop()
                        # Recounting a single crop keeps the target until every stack is removed.
                        single = {**planets[0], "crop": "Wheat", "quantity": 2, "target_dough": 16}
                        await page.evaluate("window.requests=[]")
                        await deliver(method="ui/notifications/tool-input", params={"arguments": single})
                        await deliver(method="ui/notifications/tool-result", params={
                            "structuredContent": await what_should_i_do_next(**single)})
                        await frame.get_by_text("Stay home · 6 Dough short on confirmed bids", exact=True).click()
                        assert not await backup.count()
                        await frame.get_by_text("10 Dough from the sale · 6 Dough still needed").wait_for()
                        edit = editor.get_by_text("Edit harvest stacks", exact=True)
                        await edit.click()
                        await units.fill("1")
                        await price.click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        one = [{"crop": "Wheat", "quantity": 1}]
                        assert request["params"]["arguments"] == {**single, "crop": None, "harvest": one}
                        quote = await what_should_i_do_next(**planets[0], harvest=[HarvestStack(**one[0])], target_dough=16)
                        await deliver(id=request["id"], result={"structuredContent": quote})
                        await page.wait_for_function("requests.length === 2")
                        await edit.click()
                        await units.fill("0")
                        await price.click()
                        await page.wait_for_function("requests.length === 3")
                        clear = await page.evaluate("requests[2]")
                        assert clear["params"]["arguments"] == {**single, "crop": None, "harvest": None, "target_dough": None}
                        await deliver(id=clear["id"], result={"structuredContent": await what_should_i_do_next(**planets[0])})
                        await page.wait_for_function("requests.length === 4")
                        assert await page.evaluate("requests[3].params.structuredContent.harvest") is None
                    trip = {**planets[0], "harvest": stacks, "seed_order": {"crops": {"Rice": 6}, "available_dough": 2}}
                    excessive = {**trip, "seed_order": {"crops": {"Rice": 8}, "available_dough": 2}}
                    await page.evaluate("window.requests=[]")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": excessive})
                    with patch("petit_mcp.server.get_market_observation", side_effect=lambda kind="shop": markets[kind]):
                        harvest = [HarvestStack(**s) for s in stacks]
                        over = await seed_visit({**excessive, "harvest": harvest})
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": over})
                        await frame.get_by_text("8 × Rice · 24 Dough · limit 6").wait_for()
                        assert "buyer Garden" not in await frame.locator("#first").inner_text()
                        quantity = frame.get_by_label("Rice", exact=True)
                        assert await quantity.input_value() == "8"
                        await quantity.fill("6")
                        await frame.get_by_role("button", name="Reprice seeds").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        assert request["params"]["arguments"] == trip
                        assert await quantity.is_disabled()
                        priced = await seed_visit({**trip, "harvest": harvest})
                        await deliver(id=request["id"], result={"structuredContent": priced})
                    await frame.get_by_text("2 × Wheat · buyer Garden · 9 each = 18 Dough").wait_for()
                    await frame.get_by_text("18 Dough from the sale · 2 Dough left after seeds").wait_for()
                    await check_code_copy(frame, "Garden")
                    await backup.click()
                    await check_code_copy(frame, "Hill")
                    await frame.get_by_text("21 Dough from the sale · 5 Dough left after seeds").wait_for()
                    await stay.click()
                    await frame.get_by_text("16 Dough from the sale · covers the seed budget exactly").wait_for()
                    assert not await frame.get_by_text("Visit code: Hill", exact=True).count()
                    other = frame.get_by_text("6 × Corn — Hill · 7 Dough each = 42 Dough")
                    assert not await other.is_visible()
                    await frame.get_by_text("Compare selling all available stacks instead").click()
                    await other.wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")

                    # The sale can expire while a player edits an order. Keep the edit and retire both buyers.
                    await edit_seeds.click()
                    await quantity.fill("5")
                    await page.clock.fast_forward(600_000)
                    closed = frame.get_by_text("The crop price window has closed.", exact=True)
                    await closed.wait_for(timeout=3000)
                    assert await quantity.input_value() == "5"
                    assert await quantity.evaluate("e => document.activeElement === e")
                    assert not await other.count()
                    assert not await stay.count()
                    assert not await backup.count()
                    assert not await frame.get_by_role("button", name="Copy code for Hill").count()
                    assert not await frame.get_by_role("button", name="Copy code for Garden").count()
                    assert "buyer Garden" not in await frame.locator("#first").text_content()
                    assert "18 Dough from the sale" not in await frame.locator("#first").text_content()
                    # Reopening an old result must also drop stale watch codes, without hiding other moves.
                    expired = {"recommendations": [
                        {"action": "Check your price watch for Wheat.", "expires_unix": deadline, "visit_code": "Old Hill"},
                        {"action": "Visit Rue."}]}
                    await page.evaluate("window.requests=[]")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": planets[0]})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": expired})
                    await frame.get_by_role("heading", level=1, name="Visit Rue.").wait_for()
                    assert not await frame.locator("#rest").is_visible()
                    assert await closed.is_visible()
                    assert "Old Hill" not in await frame.locator("#card").text_content()
                    assert await page.evaluate("requests.length === 0")
                    await frame.get_by_role("button", name="Recheck saved bids").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"] == {"name": "what_should_i_do_next", "arguments": planets[0]}
                    renewed = {"matching_planets": [planets[0]], "recommendations": [
                        {"action": "Check your price watch for Wheat.", "expires_unix": deadline + 3600,
                         "visit_code": "New Hill", "watch": {"status": "target_met", "location": "board",
                             "home_unit_bid": 17, "minimum_unit_bid": 16,
                             "backup_buyer": {"visit_code": "Brook", "unit_bid": 18}}}]}
                    await deliver(id=request["id"], result={"structuredContent": renewed})
                    await frame.get_by_text("Visit code: New Hill", exact=True).wait_for()
                    await frame.get_by_text("Home · 17 Dough each · also meets target").wait_for()
                    await check_code_copy(frame, "Brook")
                    assert not await closed.count()

                    # Checkpoints change on a saved card without requesting another plan or losing edits.
                    await page.evaluate("window.requests=[]")
                    now = await page.evaluate("Math.floor(Date.now() / 1000)")
                    goals = [{"source": "player goal", "action": "Water", "goal_id": "garden", "estimated_minutes": 3},
                             {"source": "player goal", "action": "Go fishing", "goal_id": "fish", "estimated_minutes": 10}]
                    match = {"status": "target_met", "crop": "Wheat", "location": "home", "unit_bid": 23,
                             "minimum_unit_bid": 20, "observed_at": datetime.fromtimestamp(now, UTC).isoformat()}
                    with patch("petit_mcp.market.datetime") as clock:
                        clock.now.return_value = datetime.fromtimestamp(now, UTC)
                        include_price_watches(goals, [{**match, "period_ends_unix": now + 600},
                                                      {**match, "crop": "Mint", "period_ends_unix": now + 1080}], None)
                    saved_plan = {"recommendations": goals, "matching_planets": [planets[0]]}
                    assert goals[0]["check_before_goal_id"] == "fish"
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": saved_plan})
                    first_move = frame.locator("#first")
                    await first_move.get_by_text("If you start now, check the bid before “Go fishing”.", exact=True).wait_for()
                    first_goal = first_move.get_by_text("First planned goal · Water · 3 min", exact=True)
                    assert await first_goal.is_visible()
                    assert "Mint" not in await first_move.inner_text()
                    await frame.locator("#minutes").fill("28")
                    await page.clock.fast_forward(480_000)
                    water = first_move.get_by_text("If you start now, check the bid before “Water”.", exact=True)
                    await water.wait_for(timeout=3000)
                    await first_move.get_by_text("Check your price watch for Mint. If you start now, check the bid before “Go fishing”.").wait_for()
                    assert await frame.locator("#minutes").input_value() == "28"
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": saved_plan})
                    await page.wait_for_function("!document.querySelector('iframe').contentDocument.querySelector('#minutes').value")
                    assert await water.is_visible()
                    assert "Check before “Go fishing”" not in await first_move.inner_text()
                    await page.clock.fast_forward(120_000)
                    await first_move.get_by_text("An earlier offer expired.", exact=False).wait_for(timeout=3000)
                    assert not await closed.count()
                    assert not await water.count()
                    assert await first_goal.is_visible()
                    await first_move.get_by_role("heading", level=1, name="Check your price watch for Mint.").wait_for()
                    assert "Wheat" not in await frame.locator("#card").text_content()
                    assert await frame.locator("#rest-title").inner_text() == "More in this plan (2)"
                    # Keep the user's expanded state across new results. Explicitly close the route for the preview.
                    if await frame.locator("#rest").evaluate("el => el.open"):
                        await frame.locator("#rest-title").click()
                    itinerary = frame.get_by_role("list", name="Next suggested moves")
                    assert await itinerary.get_by_role("button", name="Water 3 min").is_visible(), await frame.locator("#visit-preview").aria_snapshot()
                    fishing_shortcut = itinerary.get_by_role("button", name="Go fishing 10 min")
                    assert await fishing_shortcut.is_visible()
                    await fishing_shortcut.click()
                    fishing_heading = frame.locator("#later").get_by_role("heading", name="Go fishing", exact=True)
                    assert await fishing_heading.evaluate("el => document.activeElement === el")
                    assert not await itinerary.is_visible()
                    await frame.locator("#rest-title").click()
                    assert await fishing_shortcut.is_visible()
                    await frame.locator("#minutes").fill("24")
                    await page.clock.fast_forward(480_000)
                    await first_move.get_by_role("heading", level=1, name="Water", exact=True).wait_for(timeout=3000)
                    assert await closed.is_visible()
                    assert not await first_goal.count()
                    assert await frame.locator("#minutes").input_value() == "24"
                    assert await frame.locator("#rest-title").inner_text() == "More in this plan (1)"
                    assert not await itinerary.get_by_role("button", name="Water 3 min").is_visible()
                    assert await fishing_shortcut.is_visible()
                    assert await frame.get_by_role("button", name="Recheck saved bids").count() == 1
                    assert await first_move.get_by_role("button", name="Skip goal for now").is_visible()
                    assert await page.evaluate("requests.length === 0")

                    # A watch originally below both goals becomes urgent on a still-open card.
                    start = await page.evaluate("Math.floor(Date.now() / 1000)")
                    late = {**goals[-1], "expires_unix": start + 900}
                    delayed = {"recommendations": [goals[0], goals[1], goals[2], late],
                               "matching_planets": [planets[0]], "write_allowed": True}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": delayed})
                    await page.wait_for_function("!document.querySelector('iframe').contentDocument.querySelector('#minutes').value")
                    assert await first_move.get_by_role("heading", level=1, name="Water", exact=True).is_visible()
                    assert "Another offer in this plan is still open" in await first_move.inner_text()
                    assert not await closed.count()
                    await frame.get_by_role("button", name="Note or bookmark · Water", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    lookup = await page.evaluate("requests.shift()")
                    assert lookup["params"] == {"name": "list_goals", "arguments": {"goal_id": "garden"}}
                    await deliver(id=lookup["id"], result={"structuredContent": {"source": "player journal",
                        "goals": [{"id": "garden", "title": "Water", "done": False}]}})
                    draft = frame.get_by_label("Where I left it", exact=True)
                    await draft.fill("Return with a watering can")
                    await frame.locator("#rest-title").click()
                    fishing = frame.locator("#later li").filter(has_text="Go fishing").get_by_role("button", name="Skip goal for now")
                    await fishing.focus()
                    await page.clock.fast_forward(120_000)
                    await first_move.get_by_role("heading", level=1, name=late["action"]).wait_for(timeout=3000)
                    assert await first_goal.is_visible()
                    assert await draft.is_visible() and await draft.input_value() == "Return with a watering can"
                    assert await fishing.evaluate("e => document.activeElement === e")
                    await page.clock.fast_forward(780_000)
                    await first_move.get_by_role("heading", level=1, name="Water", exact=True).wait_for(timeout=3000)
                    assert await fishing.evaluate("e => document.activeElement === e")
                    assert await draft.is_visible() and await draft.input_value() == "Return with a watering can"
                    await frame.locator("#rest-title").click()
                    assert await page.evaluate("requests.length === 0")

                    # Remember the bridge, but not which planet the moth was on.
                    with TemporaryDirectory() as isolated, patch.dict(os.environ, {"PETIT_STATE_DIR": isolated}):
                        from petit_mcp.server import list_collection_entries, record_collection_entry
                        for planet, state_name in zip(planets, ("discovered", "wanted")):
                            record_collection_entry(**planet, entry_id="local.moth", name="Dusk moth",
                                                    state=state_name, category="creatures", note="Beside the bridge",
                                                    observed_at=datetime(2026, 3, 1, tzinfo=UTC))
                        for index in range(4):
                            record_collection_entry(**planets[0], entry_id=f"local.herb{index}", name=f"Herb {index}",
                                                    state="wanted", category="plants", note="Below the bridge",
                                                    observed_at=datetime(2026, 2, index + 1, tzinfo=UTC))
                        visit = {"minutes": 15}
                        await deliver(method="ui/notifications/tool-input", params={"arguments": visit})
                        await deliver(method="ui/notifications/tool-result", params={
                            "structuredContent": await what_should_i_do_next(**visit)})
                        await frame.get_by_role("button", name="42 · hill", exact=True).wait_for()
                        notes = frame.locator("#journal-notes")
                        await notes.locator("summary").click()
                        clue = notes.get_by_role("searchbox", name="Name or clue")
                        await clue.fill("  ")
                        assert not await notes.get_by_role("button").count()
                        await clue.fill(" bridge ")
                        assert await page.evaluate("requests.length") == 0

                        async def across(label, offset=0, missing_planet=False, **filters):
                            await notes.get_by_role("button", name=label, exact=True).click()
                            await page.wait_for_function("requests.length === 1")
                            request = await page.evaluate("requests.shift()")
                            args = {"limit": 5, "offset": offset, "query": "bridge", **filters}
                            assert request["params"] == {"name": "list_collection_entries", "arguments": args}
                            reports = list_collection_entries(**args)
                            if missing_planet:
                                del reports["entries"][0]["role"]
                            await deliver(id=request["id"], result={"structuredContent": reports})

                        await across("Search all planets", missing_planet=True)
                        await notes.get_by_text("Couldn’t confirm the planets for these notes. Try again.").wait_for()
                        assert not await notes.locator("li").count()
                        await across("Search all planets")
                        await notes.get_by_text("Discovered · 42 · garden").wait_for()
                        assert await notes.locator("li").count() == 5
                        await across("Next notes", offset=5)
                        await notes.get_by_text("Herb 0", exact=True).wait_for()
                        assert await notes.locator("li").count() == 1
                        await notes.get_by_label("Omnidex category").select_option("creatures")
                        assert not await notes.locator("li").count()
                        await across("Search all planets", category="creatures")
                        await notes.get_by_text("Wanted · 42 · hill").wait_for()
                        assert await notes.get_by_text("Dusk moth", exact=True).count() == 2
                        assert await notes.get_by_role("button", name="Plan outing").count() == 1
                        assert await notes.evaluate("el => el.scrollWidth <= el.clientWidth")
                        outing_link = notes.get_by_role("button", name="Plan outing · 42 · hill")
                        for target in planets:
                            await outing_link.click()
                            await page.wait_for_function("requests.length === 1")
                            request = await page.evaluate("requests.shift()")
                            assert request["params"] == {"name": "what_should_i_do_next", "arguments": {**visit, **planets[1]}}
                            await deliver(id=request["id"], result={
                                "structuredContent": await what_should_i_do_next(**visit, **target)})
                            if target == planets[0]:
                                await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                                assert not await frame.locator("#outing").evaluate("el => el.open")
                        await frame.locator("#planet-status").filter(has_text="Showing").wait_for()
                        assert await frame.get_by_label("Wanted creature or clue").input_value() == "bridge"
                        await page.wait_for_function("requests.length === 1")
                        assert await page.evaluate("requests.shift().params.structuredContent.selected_planet") == planets[1]

                    # The target is a player report. The choice of category comes from a dated card.
                    with TemporaryDirectory() as isolated, patch.dict(os.environ, {"PETIT_STATE_DIR": isolated}):
                        Journal(Path(isolated) / "companion.sqlite3").remember({
                            "role": planets[0], "source": "HoYoLAB Planet Card", "observed_at": "2026-03-01T10:00:00Z",
                            "facts": {"omnidex": {"categories": [{"type_id": 2, "collected": 4, "total": 5},
                                                                 {"type_id": 1, "collected": 2, "total": 30}]}}})
                        for index in range(6):
                            record_collection_entry(**planets[0], entry_id=f"local.herb{index}", name=f"Herb {index}",
                                                    state="wanted", category="plants", note=f"Trail {index}",
                                                    observed_at=datetime(2026, 2, index + 1, tzinfo=UTC))
                        record_collection_entry(**planets[0], entry_id="local.rose", name="Rose",
                                                state="discovered", category="plants", note="Beside the gate")
                        for name, category in [("Mint", "plants"), ("Koi", "creatures")]:
                            record_collection_entry(**planets[0], entry_id="local." + name.lower(), name=name,
                                                    state="wanted", category=category)
                        initial = {**planets[0], "minutes": 15}
                        await page.evaluate("window.requests=[]")
                        await deliver(method="ui/notifications/tool-input", params={"arguments": initial})
                        await deliver(method="ui/notifications/tool-result", params={
                            "structuredContent": await what_should_i_do_next(**initial)})
                        await frame.get_by_role("heading", name="Look for Mint.").wait_for()
                        async def read_notes(label, state, offset, wrong_role=False, category="plants", query=None):
                            await frame.get_by_role("button", name=label, exact=True).click()
                            await page.wait_for_function("requests.length === 1")
                            request = await page.evaluate("requests.shift()")
                            args = {**planets[0], "state": state, "limit": 5, "offset": offset}
                            if category:
                                args["category"] = category
                            if query:
                                args["query"] = query
                            assert request["params"] == {"name": "list_collection_entries", "arguments": args}
                            result = list_collection_entries(**args)
                            if wrong_role:
                                result["role"] = planets[1]
                            await deliver(id=request["id"], result={"structuredContent": result})

                        await read_notes("My notes · plants", "wanted", 0)
                        await frame.get_by_text("Trail 5", exact=True).wait_for()
                        await frame.get_by_text("More wanted plants in your journal", exact=True).wait_for()
                        assert not await frame.locator("#first li").filter(has_text="Mint").count()
                        await read_notes("Next notes", "wanted", 5)
                        await frame.get_by_text("Trail 0", exact=True).wait_for()
                        assert not await frame.get_by_text("Trail 5", exact=True).count()
                        await read_notes("See discovered", "discovered", 0, wrong_role=True)
                        await frame.get_by_text("Couldn’t confirm these notes for this planet. Try again.").wait_for()
                        assert not await frame.get_by_text("Beside the gate", exact=True).count()
                        await read_notes("See discovered", "discovered", 0)
                        await frame.get_by_text("Beside the gate", exact=True).wait_for()
                        await frame.get_by_role("button", name="Hide notes").click()
                        assert not await frame.get_by_text("Beside the gate", exact=True).count()
                        browser = frame.locator("#journal-notes")
                        await browser.locator("summary").click()
                        await read_notes("Show discovered", "discovered", 0, category=None)
                        await browser.get_by_text("Beside the gate", exact=True).wait_for()
                        await browser.locator("li").get_by_text("Plants", exact=True).wait_for()
                        phrase = browser.get_by_role("searchbox", name="Name or clue")
                        await phrase.fill(" Trail 0 ")
                        assert not await browser.locator("li").count()
                        assert await page.evaluate("requests.length") == 0
                        await read_notes("Show wanted", "wanted", 0, category=None, query="Trail 0")
                        await browser.get_by_text("Trail 0", exact=True).wait_for()
                        assert await browser.locator("li").count() == 1
                        assert not await browser.get_by_role("button", name="Plan an outing with this clue").count()
                        await phrase.fill("")
                        await browser.get_by_label("Omnidex category").select_option("creatures")
                        assert not await browser.get_by_text("Beside the gate", exact=True).count()
                        await read_notes("Show wanted", "wanted", 0, category="creatures")
                        koi = browser.locator("li").filter(has_text="Koi")
                        await koi.wait_for()
                        assert (await koi.inner_text()).startswith("Koi")
                        await phrase.fill("koi")
                        await read_notes("Show wanted", "wanted", 0, category="creatures", query="koi")
                        await browser.get_by_role("button", name="Plan an outing with this clue").click()
                        assert await frame.get_by_label("Wanted creature or clue").input_value() == "koi"
                        assert await frame.get_by_role("heading", name="Look for Mint.").is_visible()
                        assert await page.evaluate("requests.length") == 0
                        assert await browser.evaluate("el => el.scrollWidth <= el.clientWidth")
                        await frame.locator("#rest-title").click()
                        await frame.get_by_role("button", name="Try least explored · creatures").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests[0]")
                        changed = {**initial, "collection_focus": "least_complete"}
                        assert request["params"]["arguments"] == changed
                        await deliver(id=request["id"], result={"structuredContent": await what_should_i_do_next(**changed)})
                        await frame.get_by_role("heading", name="Look for Koi.").wait_for()
                        assert not await koi.count()
                        await page.wait_for_function("requests.length === 2")
                        assert await page.evaluate("requests[1].params.structuredContent.collection_focus") == "least_complete"
                        await frame.get_by_role("button", name="Try closest to finishing · plants").wait_for()
                        await frame.get_by_role("button", name="Check outing conditions").click()
                        outing = frame.locator("#outing")
                        assert await outing.get_by_label("Weather").evaluate("(el) => el === document.activeElement")
                        assert await outing.get_by_label("Wanted creature or clue").input_value() == ""
                        await outing.get_by_label("Wanted creature or clue").fill(" koi ")
                        assert await page.evaluate("requests.length") == 2
                        await outing.get_by_label("In-game hour").fill("22")
                        await outing.get_by_role("button", name="Check wanted creatures").click()
                        await page.wait_for_function("requests.length === 3")
                        report = {"offset": 0, "planet_hour": 22, "query": "koi"}
                        assert await page.evaluate("requests[2].params.arguments") == {**changed, "creature_outing": report}
                        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok", "data": []}):
                            trip = await what_should_i_do_next(**changed, creature_outing=hunting.Outing(**report))
                        await deliver(id=await page.evaluate("requests[2].id"), result={"structuredContent": trip})
                        await frame.get_by_text("No exact catalogue match.", exact=False).wait_for()
                        await frame.get_by_text("Wanted creatures matching “koi”", exact=True).wait_for()
                        assert not await frame.get_by_role("button", name="Check outing conditions").count()

                    source = (await client.read_resource("ui://petit-planet/seed-shopping-v1.html")).contents[0].text
                    await page.evaluate("window.ready=false; window.requests=[]")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    seed_table = [{"crop": {"eng": "Wheat"}, "seed": [{"name": {"eng": "Wheat Seeds"}}],
                                   "seed_price": 2, "limit": 4}]
                    shelf = {"observed_at": "2026-03-01T10:00:00Z", "facts": {"seeds": [{"name": "Wheat Seeds"}]}}
                    board = {"observed_at": "2026-03-02T10:00:00Z", "facts": {"filter_item_id": "041", "entries": [
                        {"name": "Wheat Seeds", "stale_period": False, "visit_code": "Garden"},
                        {"name": "Wheat Seeds", "stale_period": True, "visit_code": "Old Hill"}]}}

                    async def estimate(args):
                        with patch("petit_mcp.catalogue.fetch", return_value={"status": "ok",
                                   "data": {"sections": [{"id": "crops", "rows": seed_table}]}}):
                            data = await seed_shopping.plan(args["crops"], shelf, board, "eng",
                                                           available_dough=args["available_dough"])
                            return {**data, "shop_label": args["shop_label"]}

                    trip = {"crops": {"Wheat": 5, "Other": 2}, "shop_label": "orchard", "available_dough": 8}
                    wallet_role = {"uid": "43", "server": "seed-trip"}
                    saved = await client.call_tool("record_bag_counts", {
                        **wallet_role, "counts": {"currency.200002": 2},
                        "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                    assert not saved.isError
                    order_args = {"crops": {"Wheat": 3}, "planet": wallet_role}
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), patch(
                            "petit_mcp.catalogue.fetch", return_value={"status": "ok",
                            "data": {"sections": [{"id": "crops", "rows": seed_table}]}}):
                        waiting = await plan_seed_shopping(order_args["crops"], planet=PlanetRole(**wallet_role))
                    await deliver(method="ui/notifications/tool-input", params={"arguments": order_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": waiting})
                    await frame.get_by_text("dated after this plan", exact=False).wait_for()
                    assert "short by" not in await frame.locator("#funds").inner_text()
                    await deliver(method="ui/notifications/tool-input", params={"arguments": trip})
                    board["facts"]["board_refresh_end_unix"] = 1
                    shelf["facts"]["seed_refresh_end_unix"] = 4102444800
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **await estimate(trip), "market_scope": "Shop identity unconfirmed.",
                        "refresh_warnings": {"market": {"action": "Reconnect the market."}}}})
                    await frame.get_by_text("Shop identity unconfirmed.").wait_for()
                    await frame.get_by_text("Market refresh failed. Reconnect the market.").wait_for()
                    await frame.get_by_text("Seed board expired. Refresh the market to check again.").wait_for()
                    await frame.get_by_text("Home seed shelf refreshes", exact=False).wait_for()
                    assert "Garden" not in await frame.locator("#card").inner_text()
                    board["facts"].pop("board_refresh_end_unix")
                    shelf["facts"].pop("seed_refresh_end_unix")
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": await estimate(trip)})
                    await frame.get_by_text("At least 10 Dough · some prices unknown").wait_for()
                    assert await frame.locator(".worked-price-slip #funds").is_visible()
                    await frame.get_by_text("Shop identity unconfirmed.").wait_for(state="detached")
                    assert not await frame.locator("#market-notices").inner_text()
                    card = frame.locator("#card")
                    assert "short by at least 2" in await card.inner_text()
                    route_heading = await frame.get_by_role("heading", name="Where to check first").bounding_box()
                    order_heading = await frame.get_by_role("heading", name="Seed order").bounding_box()
                    assert route_heading and order_heading and route_heading["y"] < order_heading["y"]
                    assert "Exceeds listed limit of 4" in await card.inner_text()
                    assert "Seen at home" in await card.inner_text()
                    assert "At home · Wheat" in await card.inner_text()
                    assert "Still to locate · Other" in await card.inner_text()
                    assert "Check the seed board with its filter cleared for Other." in await card.inner_text()
                    assert "Visit 1" not in await card.inner_text()
                    assert "Seed board · " + await page.evaluate(local_time, board["observed_at"]) in await card.inner_text()
                    await frame.get_by_text("All listed visits (1)").click()
                    await check_code_copy(frame, "Garden", denied=True)
                    assert "Garden · Wheat" in await card.inner_text() and "Old Hill" not in await card.inner_text()
                    browser_now = await page.evaluate("Math.floor(Date.now() / 1000)")
                    board["facts"]["board_refresh_end_unix"] = browser_now + 60
                    shelf["facts"]["seed_refresh_end_unix"] = browser_now + 120
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": await estimate(trip)})
                    await frame.get_by_text("All listed visits (1)").click()
                    await frame.get_by_role("button", name="Copy code for Garden").wait_for()
                    await page.clock.fast_forward(61_000)
                    await frame.get_by_text("Seed board expired. Refresh the market to check again.").wait_for(timeout=3000)
                    assert not await frame.get_by_role("button", name="Copy code for Garden").count()
                    assert await frame.get_by_text("At home · Wheat", exact=True).is_visible()
                    await page.clock.fast_forward(60_000)
                    await frame.get_by_text("Home seed shelf expired. Refresh the market to check again.").wait_for(timeout=3000)
                    assert not await frame.get_by_text("At home · Wheat", exact=True).count()
                    assert await frame.get_by_text("At least 10 Dough · some prices unknown").is_visible()
                    assert await page.evaluate("requests.length") == 0
                    board["facts"].pop("board_refresh_end_unix")
                    shelf["facts"].pop("seed_refresh_end_unix")
                    await frame.get_by_text("Adjust quantities or budget").click()
                    await frame.get_by_label("Wheat", exact=True).fill("2")
                    await frame.get_by_label("Trip budget in Dough").fill("0")
                    await frame.get_by_role("button", name="Recalculate").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    adjusted = {**trip, "crops": {"Wheat": 2, "Other": 2}, "available_dough": 0}
                    assert request["params"] == {"name": "plan_seed_shopping", "arguments": adjusted}
                    await deliver(id=request["id"], result={"structuredContent": await estimate(trip)})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    await frame.get_by_role("button", name="Recalculate").click()
                    await page.wait_for_function("requests.length === 2")
                    await deliver(id=await page.evaluate("requests[1].id"), result={"structuredContent": await estimate(adjusted)})
                    await page.wait_for_function("requests.length === 3")
                    assert await page.evaluate("requests[2].params.structuredContent") == {
                        "selected_shop": "orchard", "crops": adjusted["crops"], "available_dough": 0}
                    assert "0 Dough available · short by at least 4" in await card.inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_label("Trip budget in Dough").fill("")
                    await frame.get_by_role("button", name="Recalculate").click()
                    await page.wait_for_function("requests.length === 4")
                    blank = await page.evaluate("requests[3]")
                    assert blank["params"]["arguments"] == {**adjusted, "available_dough": None}
                    await deliver(id=blank["id"], result={"structuredContent": await estimate(blank["params"]["arguments"])})
                    await frame.get_by_text("No budget supplied or recorded.").wait_for()
                    await page.wait_for_function("requests.length === 5")

                    seed_table.append({"crop": {"eng": "Rice"}, "seed_price": 3})
                    order = {**trip, "crops": {"Wheat": 3, "Rice": 2}, "available_dough": 9}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": order})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": await estimate(order)})
                    await frame.get_by_role("button", name="1 × Rice · 9 Dough total · 0 left").click()
                    await page.wait_for_function("requests.length === 6")
                    change = await page.evaluate("requests[5]")
                    cheaper = {**order, "crops": {"Wheat": 3, "Rice": 1}}
                    assert change["params"] == {"name": "plan_seed_shopping", "arguments": cheaper}
                    await deliver(id=change["id"], result={"structuredContent": await estimate(cheaper)})
                    await frame.get_by_text("9 Dough in total").wait_for()
                    assert not await frame.locator("#smaller button").count()
                    await page.wait_for_function("requests.length === 7")
                    assert await page.evaluate("requests[6].params.structuredContent.crops") == cheaper["crops"]

                    order = {**trip, "crops": {"Wheat": 1, "Rice": 1}, "available_dough": 2}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": order})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": await estimate(order)})
                    await frame.get_by_role("button", name="Skip Rice · 2 Dough total · 0 left").click()
                    await page.wait_for_function("requests.length === 8")
                    omit = await page.evaluate("requests[7]")
                    wheat = {**order, "crops": {"Wheat": 1}}
                    assert omit["params"]["arguments"] == wheat
                    await deliver(id=omit["id"], result={"structuredContent": await estimate(wheat)})
                    await frame.get_by_text("2 Dough in total").wait_for()
                    assert "Rice" not in await card.inner_text()
                    await page.wait_for_function("requests.length === 9")

                    large = {**trip, "crops": {"Wheat": 5, "Rice": 3}, "available_dough": 7}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": large})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": await estimate(large)})
                    await frame.get_by_text("2 × Wheat, 1 × Rice", exact=True).wait_for()
                    await frame.get_by_role("button", name="Try this smaller list").click()
                    await page.wait_for_function("requests.length === 10")
                    retry = await page.evaluate("requests[9]")
                    revised = {**large, "crops": {"Wheat": 2, "Rice": 1}}
                    assert retry["params"] == {"name": "plan_seed_shopping", "arguments": revised}
                    await deliver(id=retry["id"], result={"structuredContent": await estimate(revised)})
                    await frame.get_by_text("7 Dough in total").wait_for()
                    assert not await frame.locator("#smaller button").count()
                    await page.wait_for_function("requests.length === 11")
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    mixed = {**trip, "crops": {"Wheat": 2, "Rice": 1, "Mystery A": 1, "Mystery B": 1}}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": mixed})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": await estimate(mixed)})
                    more = frame.locator("#more-seeds")
                    await more.get_by_text("1 more seed", exact=True).wait_for()
                    assert await frame.locator("#order h3").count() == 3
                    assert not await more.get_by_role("heading").first.is_visible()
                    await more.get_by_text("1 more seed", exact=True).click()
                    assert await more.get_by_role("heading").first.is_visible()
                    assert "price unknown" in await more.inner_text()
                    refresh = frame.get_by_role("button", name="Refresh market", exact=True)
                    assert not await refresh.count()
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **await estimate(mixed), "market_refresh_available": True}})
                    await refresh.wait_for()
                    editor = frame.get_by_text("Adjust quantities or budget")
                    if not await frame.locator("#progress").evaluate("node => node.open"):
                        await editor.click()
                    draft = frame.get_by_label("Wheat", exact=True)
                    await draft.fill("8")
                    await refresh.click()
                    await page.wait_for_function("requests.length === 12")
                    market_request = await page.evaluate("requests.at(-1)")
                    assert market_request["params"] == {"name": "refresh_player_data", "arguments": {"source": "market"}}
                    await deliver(id=market_request["id"], result={"structuredContent": {
                        "source": "market", "status": "partial", "missing_boards": ["seed_list"]}})
                    await page.wait_for_function("requests.length === 13")
                    seed_request = await page.evaluate("requests.at(-1)")
                    assert seed_request["params"] == {"name": "plan_seed_shopping", "arguments": mixed}
                    await deliver(id=seed_request["id"], result={"structuredContent": {
                        **await estimate(mixed), "market_refresh_available": True}})
                    await frame.get_by_text("Shop refreshed. No new seed board was confirmed.", exact=True).wait_for()
                    assert await draft.input_value() == "8"
                    assert await frame.get_by_text("2 × Wheat · 4 Dough", exact=True).is_visible()
                    assert await page.evaluate("requests.length") == 13

                    source = (await client.read_resource("ui://petit-planet/snowfall-v1.html")).contents[0].text
                    await page.evaluate("window.ready=false; window.requests=[]")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    stage = {"neighbor": [{"name": {"eng": "Gale"}, "ref": "neighbor.7"}], "stage": 1}
                    tables = {
                        "/datasets/season-of-snowfall": {"sections": [{"id": "neighbor-keepsakes", "rows": [
                            {**stage, "track": {"eng": "Free"}, "cost": 6, "repeat": 3,
                             "reward": [{"name": {"eng": "Snow pear"}}]},
                            {**stage, "track": {"eng": "Travel Pass"}, "reward": [{"name": {"eng": "Frost lantern"}}]}]}]},
                        "/datasets/daily-tasks": {"sections": [{"id": "footprints", "rows": [
                            {"task": {"eng": "Garden"}, "goal": {"eng": "Water trees"},
                             "reward": [{"name": {"eng": "Snowspring Archiboo"}, "qty": 2}]}]}]}}
                    report = daily_tasks.Checklist(tasks=[{"board": "footprints", "title": "Garden"}])
                    dated_report = daily_tasks.Checklist(source="screenshot", observed_at="2026-12-12T18:20:00+01:00", tasks=[
                        {"board": "footprints", "title": "Garden", "done": False},
                        {"board": "footprints", "title": "Pond"}])
                    simulation_time = datetime.fromisoformat("2026-12-12T18:30:00+01:00")
                    keepsake = {"neighbor": "Gale", "completed_stage": 0, "remaining_for_next_stage": 5,
                                "available_archiboos": 2, "has_travel_pass": False,
                                "checklist": dated_report.model_dump(mode="json", exclude_unset=True)}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": keepsake})
                    with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "data": tables[path]}), patch(
                            "petit_mcp.snowfall.datetime", wraps=datetime) as clock:
                        clock.now.return_value = simulation_time
                        plan = await snowfall.plan("Gale", None, 0, 5, 2, False, "eng", dated_report)
                        partial = await snowfall.plan("Gale", "Snow pear", 0, None, 2, None, "eng")
                        uncertain = await snowfall.plan("Gale", "Snow pear", 0, None, 2, None, "eng", report)
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": plan})
                    await frame.get_by_role("heading", name="Snow pear").wait_for()
                    await frame.get_by_text("Extra copy · 3 Archiboos separately").wait_for()
                    picker = frame.get_by_role("combobox", name="Browse rewards")
                    await picker.select_option("1")
                    await frame.get_by_role("heading", name="Frost lantern").wait_for()
                    estimate = await frame.locator("#estimate").inner_text()
                    assert "Travel Pass required" in estimate and "3 more Archiboos to earn" in estimate
                    assert "1 more to earn" in estimate and "Extra copy" not in estimate
                    await frame.get_by_text("Open Footprints · 2 possible Archiboos").click()
                    await frame.get_by_text("Garden · 2").wait_for()
                    evidence = frame.locator("#footprints").get_by_text("Screenshot ·", exact=False)
                    assert "2026" in await evidence.inner_text()
                    assert "Check the current counters" in await evidence.inner_text()
                    await frame.get_by_text("The estimate uses tasks with a known open counter", exact=False).wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_text("Update your estimate").click()
                    stage_number = frame.get_by_label("Last completed stage")
                    assert await stage_number.input_value() == "0"
                    await stage_number.fill("")
                    recalculate = frame.get_by_role("button", name="Recalculate")
                    await recalculate.click()
                    assert await stage_number.evaluate("e => !e.validity.valid")
                    assert await page.evaluate("requests.length") == 0
                    await stage_number.fill("0")
                    await frame.get_by_label("Archiboos on hand").fill("3")
                    await frame.get_by_label("Travel Pass", exact=True).select_option("yes")
                    await picker.select_option("0")
                    assert await frame.get_by_label("Archiboos on hand").input_value() == "3"
                    await picker.select_option("1")
                    await recalculate.click()
                    await page.wait_for_function("requests.length === 1")
                    call = await page.evaluate("requests[0]")
                    assert call["params"] == {"name": "plan_snowfall_keepsake", "arguments": {
                        **keepsake, "neighbor": "neighbor.7", "available_archiboos": 3, "has_travel_pass": True}}, call["params"]
                    await deliver(id=call["id"], result={"structuredContent": {"status": "rate_limited"}})
                    await frame.get_by_text("Couldn’t open that Keepsake budget.", exact=False).wait_for()
                    assert await frame.get_by_label("Archiboos on hand").input_value() == "3"
                    await recalculate.click()
                    await page.wait_for_function("requests.length === 2")
                    retry = await page.evaluate("requests[1]")
                    with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "data": tables[path]}), patch(
                            "petit_mcp.snowfall.datetime", wraps=datetime) as clock:
                        clock.now.return_value = simulation_time
                        # The browser uses packaged HTML from stdio. Keep the synthetic catalogue in this process.
                        progress = retry["params"]["arguments"]
                        progress["checklist"] = daily_tasks.Checklist.model_validate(progress["checklist"])
                        updated = await plan_snowfall_keepsake(**progress)
                        neighbors = await plan_snowfall_keepsake()
                    await deliver(id=retry["id"], result={"structuredContent": updated})
                    await page.wait_for_function("requests.length === 3")
                    await frame.get_by_text("The listed Footprints rewards would cover the gap.").wait_for()
                    assert await picker.input_value() == "1"
                    assert "Travel Pass · reported owned" in await frame.locator("#estimate").inner_text()
                    assert await page.evaluate("requests[2].params.structuredContent.snowfall") == updated["player_report"]
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": neighbors})
                    await frame.get_by_role("button", name="Gale").click()
                    await page.wait_for_function("requests.length === 4")
                    assert await page.evaluate("requests[3].params.arguments") == {
                        "neighbor": "neighbor.7", "completed_stage": None, "remaining_for_next_stage": None}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"neighbor": "Gale", "reward": "Snow pear"}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": uncertain})
                    await frame.get_by_text("you may need up to 2 more Archiboos.", exact=False).wait_for()
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": partial})
                    await frame.get_by_text("0–4 more Archiboos to earn.", exact=False).wait_for()
                    assert not await picker.is_visible()
                    assert not await frame.locator("#footprints").inner_text()
                    assert await page.evaluate("requests.length") == 4

                    await frame.get_by_text("Find open Footprints").click()
                    await frame.get_by_label("Task, objective or board").fill("trees")
                    await frame.get_by_role("button", name="Search", exact=True).click()
                    await page.wait_for_function("requests.length === 5")
                    search = await page.evaluate("requests[4]")
                    assert search["params"] == {"name": "search_daily_tasks", "arguments": {"query": "trees", "language": "eng"}}
                    with patch("petit_mcp.catalogue.fetch", side_effect=lambda path, **k: {"status": "ok", "data": tables[path]}):
                        found = await daily_tasks.search("trees", "eng")
                    await deliver(id=search["id"], result={"structuredContent": found})
                    await frame.get_by_role("checkbox", name="Footprints · Garden", exact=False).check()
                    await frame.get_by_text("Water trees · 2 Archiboos").wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="Compare with this reward").click()
                    await page.wait_for_function("requests.length === 6")
                    compare = await page.evaluate("requests[5]")
                    args = compare["params"]["arguments"]
                    assert compare["params"]["name"] == "plan_snowfall_keepsake"
                    assert args["neighbor"] == "neighbor.7" and args["reward"] == "Snow pear"
                    assert args["available_archiboos"] == 2 and args["completed_stage"] == 0
                    assert daily_tasks.Checklist.model_validate(args["checklist"]) == report
                    await deliver(id=compare["id"], result={"structuredContent": uncertain})
                    await page.wait_for_function("requests.length === 7")
                    await frame.get_by_text("Open Footprints · 2 possible Archiboos").click()
                    await frame.get_by_role("button", name="Remove Garden from estimate").click()
                    await page.wait_for_function("requests.length === 8")
                    remove = await page.evaluate("requests[7]")
                    assert remove["params"]["arguments"] == {**args, "checklist": {"tasks": []}}, remove["params"]
                    await deliver(id=remove["id"], result={"structuredContent": partial})
                    await frame.get_by_text("0–4 more Archiboos to earn.", exact=False).wait_for()
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {**partial, "pass_period": "ended"}})
                    await frame.get_by_text("Redemption closed", exact=False).wait_for()
                    assert not await frame.locator("#task-search").is_visible()

                    # Preserve the linked report when rerunning it, then detach when testing a new balance.
                    snow_planet = {"uid": "42", "server": "garden"}
                    snow_id = uuid4()
                    snow_report = {"type": "snowfall", "neighbor": "Heyu", "source": "screenshot",
                                   "observed_at": dated_report.observed_at.isoformat(), "completed_stage": 0,
                                   "remaining_for_next_stage": 5, "available_archiboos": 2, "has_travel_pass": False}
                    stored = await client.call_tool("record_neighbor_report", {
                        **snow_planet, "report_id": str(snow_id), "report": snow_report})
                    assert not stored.isError, stored.content
                    saved_board = await client.call_tool("save_task_checklist", {
                        "planet": snow_planet, "checklist": dated_report.player_report()})
                    assert not saved_board.isError, saved_board.content
                    snow_args = {"planet": snow_planet, "saved_report_id": str(snow_id), "reward": "Snow pear",
                                 "use_saved_checklist": True}
                    heyu = {**stage, "neighbor": [{"name": {"eng": "Heyu"}, "ref": "neighbor.8"}],
                            "track": {"eng": "Free"}, "cost": 6, "reward": [{"name": {"eng": "Snow pear"}}]}
                    heyu_tables = {**tables, "/datasets/season-of-snowfall": {"sections": [{"id": "neighbor-keepsakes", "rows": [heyu]}]}}

                    async def heyu_estimate(arguments):
                        inputs = {**arguments, "planet": PlanetRole.model_validate(arguments["planet"])}
                        if "checklist" in inputs:
                            inputs["checklist"] = daily_tasks.Checklist.model_validate(inputs["checklist"])
                        with patch.dict("os.environ", {"PETIT_STATE_DIR": state}), patch(
                                "petit_mcp.catalogue.fetch", side_effect=lambda path, **_: {"status": "ok", "data": heyu_tables[path]}), patch(
                                "petit_mcp.snowfall.datetime", wraps=datetime) as clock:
                            clock.now.return_value = simulation_time
                            return await plan_snowfall_keepsake(**inputs)

                    saved_snow = await heyu_estimate(snow_args)
                    await page.evaluate("requests.length = 0")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": snow_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": saved_snow})
                    await frame.get_by_text("Saved screenshot report", exact=False).wait_for()
                    await frame.get_by_text("Update your estimate").click()
                    await recalculate.click()
                    await page.wait_for_function("requests.length === 1")
                    saved_call = await page.evaluate("requests.shift()")
                    assert saved_call["params"] == {"name": "plan_snowfall_keepsake",
                        "arguments": {**snow_args, "neighbor": "Heyu"}}, saved_call["params"]
                    await deliver(id=saved_call["id"], result={"structuredContent": saved_snow})
                    await page.wait_for_function("requests[0]?.method === 'ui/update-model-context'")
                    await page.evaluate("requests.length = 0")
                    await frame.get_by_text("Saved Footprints", exact=False).wait_for()
                    await frame.get_by_text("Open Footprints · 2 possible Archiboos").click()
                    await frame.get_by_role("button", name="Remove Garden from estimate").click()
                    await page.wait_for_function("requests.length === 1")
                    remove_saved = await page.evaluate("requests.shift()")
                    override_checklist = {**dated_report.player_report(), "tasks": [dated_report.player_report()["tasks"][1]]}
                    assert remove_saved["params"]["arguments"] == {**snow_args, "neighbor": "Heyu", "checklist": override_checklist}
                    changed = await heyu_estimate(remove_saved["params"]["arguments"])
                    await deliver(id=remove_saved["id"], result={"structuredContent": changed})
                    await frame.get_by_text("Open Footprints · 0 possible Archiboos").wait_for()
                    await frame.get_by_text("Saved Footprints", exact=False).wait_for(state="hidden")
                    await page.wait_for_function("requests[0]?.method === 'ui/update-model-context'")
                    await page.evaluate("requests.length = 0")
                    await frame.get_by_label("Archiboos on hand").fill("3")
                    await recalculate.click()
                    await page.wait_for_function("requests.length === 1")
                    override = await page.evaluate("requests.shift()")
                    edited_args = {**snow_args, "saved_report_id": None, "neighbor": "neighbor.8", "available_archiboos": 3,
                                   "completed_stage": 0, "remaining_for_next_stage": 5, "has_travel_pass": False,
                                   "checklist": override_checklist}
                    assert override["params"] == {"name": "plan_snowfall_keepsake", "arguments": edited_args}, override["params"]
                    edited = await heyu_estimate(edited_args)
                    await deliver(id=override["id"], result={"structuredContent": edited})
                    await frame.get_by_text("2 more Archiboos to earn.", exact=True).wait_for()
                    await frame.locator("#saved-progress").wait_for(state="hidden")
                    reopened = await client.call_tool("list_neighbor_reports", {**snow_planet, "report_id": str(snow_id)})
                    assert not reopened.isError, reopened.content
                    assert json.loads(reopened.content[0].text)["reports"] == [saved_snow["saved_report"]]
                    read_board = await client.call_tool("get_saved_task_checklist", {"planet": snow_planet})
                    assert read_board.structuredContent["board"] == saved_board.structuredContent["board"]

                    await page.evaluate("requests.length = 0")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": snow_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **neighbors, "saved_report": saved_snow["saved_report"]}})
                    await frame.get_by_role("button", name="Gale").click()
                    await page.wait_for_function("requests.some(request => request.method === 'tools/call')")
                    picked = await page.evaluate("requests.find(request => request.method === 'tools/call')")
                    assert picked["params"]["arguments"] == {**snow_args, "neighbor": "neighbor.7", "saved_report_id": None,
                        "completed_stage": None, "remaining_for_next_stage": None}, picked["params"]

                    save_visits(state)
                    catches = {f"fish.{i:02}": f"River fish {i:02}" for i in range(27)}
                    noted = await client.call_tool("record_collection_entry", {
                        **planets[0], "entry_id": "fish.00", "name": catches["fish.00"], "state": "wanted",
                        "category": "creatures", "note": "Downstream from the old bridge", "observed_at": "2026-03-01T10:00:00Z"})
                    assert not noted.isError
                    saved = await client.call_tool("record_collection_page", {
                        **planets[0], "state": "discovered", "category": "creatures", "entries": catches,
                        "observed_at": "2026-03-02T08:00:00Z"})
                    assert not saved.isError
                    source = (await client.read_resource("ui://petit-planet/changes-v1.html")).contents[0].text
                    await page.evaluate("window.ready=false; window.requests=[]; delete capabilities.message")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    # The totals return to their starting value across a history page boundary.
                    hill = {"uid": "42", "server": "hill"}
                    book = Journal(Path(state) / "companion.sqlite3")
                    for day, level in enumerate((1, 2, 1, 3), start=1):
                        book.remember({"role": hill, "observed_at": f"2026-02-0{day}T08:00:00Z",
                                       "source": "HoYoLAB Planet Card", "facts": {"profile": {"level": level}}})
                    book.finish_refresh("market", "sign_in_required")
                    summary = await client.call_tool("get_returning_player_brief", hill)
                    await deliver(method="ui/notifications/tool-input", params={"arguments": hill})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": summary.structuredContent})
                    await frame.locator("#refresh-notices").get_by_text("Market refresh failed").wait_for()
                    book.finish_refresh("market", "refreshed")
                    summary = await client.call_tool("get_returning_player_brief", hill)
                    assert not summary.isError and summary.structuredContent["refresh_warnings"] == {}, summary.content
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": summary.structuredContent})
                    await frame.locator("#refresh-notices p").wait_for(state="detached")

                    refreshable = {**summary.structuredContent, "market_refresh_available": True,
                                   "planet_card_refresh_available": True}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": refreshable})
                    await frame.get_by_text("Change start date", exact=True).click()
                    await frame.locator("#start-day").fill("2026-02-02")
                    await frame.get_by_role("button", name="Refresh market", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    refresh = await page.evaluate("requests.shift()")
                    assert refresh["params"] == {"name": "refresh_player_data", "arguments": {"source": "market"}}
                    await deliver(id=refresh["id"], result={"structuredContent": {
                        "source": "market", "status": "partial", "missing_boards": ["seed_list"]}})
                    await page.wait_for_function("requests.length === 1")
                    repeat = await page.evaluate("requests.shift()")
                    assert repeat["params"] == {"name": "get_returning_player_brief", "arguments": hill}
                    new_bids = {**refreshable["home_crop_bids"], "status": "ok", "changes": [
                        {"id": 1, "name": "Wheat", "before": 13, "after": 17}]}
                    await deliver(id=repeat["id"], result={"structuredContent": {
                        **refreshable, "home_crop_bids": new_bids}})
                    await frame.locator("#shop").get_by_text("Wheat · 13 → 17 Dough each", exact=True).wait_for()
                    await frame.locator("#summary-market-refresh").get_by_text(
                        "Shop refreshed. No new seed board was confirmed.", exact=True).wait_for()
                    assert await frame.locator("#start-day").input_value() == "2026-02-02"

                    await frame.get_by_role("button", name="Refresh Planet Card", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    refresh = await page.evaluate("requests.shift()")
                    assert refresh["params"] == {"name": "refresh_player_data", "arguments": {"source": "planet_card"}}
                    await deliver(id=refresh["id"], result={"structuredContent": {
                        "source": "planet_card", "status": "refreshed", "updated": ["hill/42"]}})
                    await page.wait_for_function("requests.length === 1")
                    repeat = await page.evaluate("requests.shift()")
                    assert repeat["params"] == {"name": "get_returning_player_brief", "arguments": hill}
                    new_progress = {**refreshable["planet_progress"], "status": "compared", "changes": [
                        {"field": "profile.level", "from": 3, "to": 4}]}
                    await deliver(id=repeat["id"], result={"structuredContent": {
                        **refreshable, "planet_progress": new_progress}})
                    await frame.locator("#planet").get_by_text("Profile / Level · 3 → 4", exact=True).wait_for()
                    await frame.locator("#summary-planet-refresh").get_by_text(
                        "Planet Card refreshed.", exact=True).wait_for()
                    assert await frame.locator("#start-day").input_value() == "2026-02-02"
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": summary.structuredContent})

                    async def history_request(label, expected):
                        await frame.get_by_role("button", name=label, exact=True).click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        assert request["params"] == {"name": "get_progress_timeline", "arguments": {**expected, "limit": 5}}
                        return request["id"]

                    first_id = await history_request("Show progress history", hill)
                    first = (await client.call_tool("get_progress_timeline", {**hill, "limit": 5})).structuredContent
                    await deliver(id=first_id, result={"structuredContent": first})
                    await frame.get_by_text("First saved reading", exact=True).wait_for()
                    await frame.get_by_text("Profile / Level · 3 → 1", exact=True).wait_for()
                    await frame.get_by_text("Compare two readings", exact=True).click()
                    start_date = frame.get_by_role("combobox", name="From reading", exact=True)
                    end_date = frame.get_by_role("combobox", name="To reading", exact=True)
                    await start_date.select_option("2026-02-04T08:00:00Z")
                    dates = frame.locator("#reading-coverage")
                    for mismatch in (True, False):
                        await frame.get_by_role("button", name="How fresh are my readings?").click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        assert request["params"] == {"name": "get_reading_coverage", "arguments": hill}
                        selected_role = {**hill, "server": "garden"} if mismatch else hill
                        coverage = (await client.call_tool("get_reading_coverage", selected_role)).structuredContent
                        await deliver(id=request["id"], result={"structuredContent": coverage})
                        if mismatch:
                            await dates.get_by_text("Couldn’t check reading dates.", exact=False).wait_for()
                            assert "Planet Card" not in await dates.inner_text()
                        else:
                            await dates.get_by_text("Profile · Omnidex categories", exact=True).wait_for()
                            await dates.get_by_text("Neighbor list", exact=True).wait_for()
                            assert coverage["sections"]["neighbors"] == {
                                "observed_at": "2026-03-02T08:00:00Z", "source": "HoYoLAB Planet Card", "empty": False}
                            assert "Battle Chronicle" in await dates.inner_text()
                            assert "Planet Card" in await dates.inner_text()
                            assert "Rue" not in await dates.inner_text()
                            assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                        await frame.get_by_role("button", name="Hide reading dates").click()
                        assert await start_date.input_value() == "2026-02-04T08:00:00Z"
                    later = {**hill, "since": "2026-03-01T08:00:00Z"}
                    next_id = await history_request("Later readings", later)
                    second = (await client.call_tool("get_progress_timeline", {**later, "limit": 5})).structuredContent
                    await deliver(id=next_id, result={"structuredContent": {**second, "role": {**hill, "server": "garden"}}})
                    await frame.get_by_text("Couldn’t open this page. Try again.", exact=True).wait_for()
                    assert await frame.get_by_text("First saved reading", exact=True).is_visible()
                    retry = await history_request("Later readings", later)
                    await deliver(id=retry, result={"structuredContent": second})
                    await frame.get_by_text("Progress history · Page 2", exact=True).wait_for()
                    await frame.get_by_text("Profile / Level · 1 → 2", exact=True).wait_for()
                    assert await start_date.input_value() == "2026-02-04T08:00:00Z"
                    await end_date.select_option("2026-03-02T08:00:00Z")
                    compare_selected = frame.get_by_role("button", name="Compare selected readings")
                    await compare_selected.click()
                    await page.wait_for_function("requests.length === 1")
                    interval = await page.evaluate("requests.shift()")
                    assert interval["params"] == {"name": "get_observed_changes", "arguments": {
                        **hill, "since": "2026-02-04T08:00:00Z", "until": "2026-03-02T08:00:00Z"}}
                    pair = (await client.call_tool(**interval["params"])).structuredContent
                    pair["record_card_omnidex_progress"] = {"from": "16/25", "to": None}
                    pair["profile_label_changes"] = [{"field": "planet", "from": "Fixture Cove", "to": "Fixture Bay"}]
                    await deliver(id=interval["id"], result={"structuredContent": pair})
                    await frame.get_by_text("Profile / Level · 3 → 2", exact=True).wait_for()
                    await frame.get_by_text("Record card · Omnidex progress · 16/25 → Not reported", exact=True).wait_for()
                    await frame.get_by_text("Planet name · Fixture Cove → Fixture Bay", exact=True).wait_for()
                    await start_date.select_option("2026-03-03T08:00:00Z")
                    await compare_selected.click()
                    await frame.get_by_text("Choose an end reading after the start.", exact=True).wait_for()
                    assert not await frame.get_by_text("Profile / Level · 3 → 2", exact=True).count()
                    assert not await frame.get_by_text("First saved reading", exact=True).count()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    back = await history_request("Earlier readings", hill)
                    await deliver(id=back, result={"structuredContent": first})
                    await frame.get_by_text("First saved reading", exact=True).wait_for()
                    await frame.get_by_role("button", name="Hide progress history").click()
                    assert not await frame.get_by_text("First saved reading", exact=True).is_visible()

                    since = {"since": "2026-03-01T09:00:00+01:00"}
                    result = await client.call_tool("get_returning_player_brief", since)
                    assert not result.isError
                    assert result.structuredContent["planet_progress"]["status"] == "choose_role"
                    await deliver(method="ui/notifications/tool-input", params={"arguments": since})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": result.structuredContent})
                    await frame.get_by_role("heading", level=1, name="Your saved shop readings changed").wait_for()
                    await frame.get_by_text("Wheat · 11 → 13 Dough each").wait_for()
                    await frame.get_by_text("Bid period ended").wait_for()
                    await frame.get_by_text("Possibly new · Mint").wait_for()
                    await frame.get_by_text("No saved shelf reading yet.").wait_for()
                    await frame.get_by_role("button", name="42 · hill").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"] == {"name": "get_returning_player_brief",
                        "arguments": {**since, "uid": "42", "server": "hill"}}
                    answer = await client.call_tool(**request["params"])
                    await deliver(id=request["id"], result={"structuredContent": answer.structuredContent})
                    await frame.get_by_role("heading", level=1, name="Planet and shop readings changed").wait_for()
                    assert await frame.locator("#visit-highlights li").count() == 3
                    await frame.get_by_text("Profile / Level · 1 → 3").wait_for()
                    await frame.get_by_text("These sources may count differently.", exact=False).wait_for()
                    assert "Unfinished collections" not in await frame.locator("#planet").inner_text()
                    await frame.get_by_text("Newly listed · Rue").wait_for()
                    await frame.get_by_text("Linden · Reported favor 0 → 1", exact=True).wait_for()
                    await frame.get_by_text("Unnamed entries · 1 earlier, 0 latest").wait_for()
                    dates = await frame.locator("#planet .comparison .source:first-of-type").all_text_contents()
                    assert len(dates) == 2 and dates[0] != dates[1], dates
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 3")
                    request = await page.evaluate("requests[2]")
                    answer = await client.call_tool(**request["params"])
                    await deliver(id=request["id"], result={"structuredContent": answer.structuredContent})
                    await frame.locator("#planet-status").filter(has_text="Showing").wait_for()
                    assert "1 → 3" not in await frame.locator("#planet").inner_text()
                    assert "Wheat · 11 → 13" in await frame.locator("#shop").inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await page.wait_for_function("requests.length === 4")
                    await page.evaluate("window.requests=[]")

                    await frame.get_by_role("button", name="HoYoLAB Planet Card").click()
                    await page.wait_for_function("requests.length === 1")
                    source_request = await page.evaluate("requests[0]")
                    assert source_request["params"]["arguments"] == {
                        **since, "uid": "42", "server": "garden", "source": "HoYoLAB Planet Card"}
                    cards = await client.call_tool(**source_request["params"])
                    await deliver(id=source_request["id"], result={"structuredContent": cards.structuredContent})
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.progress_source") == "HoYoLAB Planet Card"
                    assert "may count differently" not in await frame.locator("#planet").inner_text()
                    await frame.get_by_text("plants · 3 of 10", exact=True).wait_for()
                    assert "what you played in between" in await frame.locator("#planet").inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    assert "Wheat · 11 → 13" in await frame.locator("#shop").inner_text()
                    await page.evaluate("window.requests=[]")
                    selected = source_request["params"]["arguments"]
                    filtered_id = await history_request("Show progress history", selected)
                    timeline = (await client.call_tool("get_progress_timeline", selected)).structuredContent
                    await deliver(id=filtered_id, result={"structuredContent": timeline})
                    await frame.get_by_text("Shared counters stayed the same.", exact=True).wait_for()
                    assert "Battle Chronicle" not in await frame.locator("#planet").inner_text()
                    await frame.get_by_role("button", name="All sources").click()
                    await page.wait_for_function("requests.length === 1")
                    reset = await page.evaluate("requests[0]")
                    assert reset["params"]["arguments"]["source"] is None
                    await deliver(id=reset["id"], result={"structuredContent": answer.structuredContent})
                    await page.wait_for_function("requests.length === 2")
                    assert not await frame.get_by_text("Shared counters stayed the same.", exact=True).count()
                    assert "Unfinished collections" not in await frame.locator("#planet").inner_text()
                    await page.evaluate("window.requests=[]")

                    # The grade lookup has its own date window and stays independent of planet and source.
                    cutoff = await page.evaluate("Math.floor(Date.now() / 1000) + 600")
                    current = {**answer.structuredContent, "home_crop_bids": {
                        **answer.structuredContent["home_crop_bids"], "period_ends_unix": cutoff, "period_expired": False}}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": current})
                    await frame.get_by_text("Bid period ends ", exact=False).wait_for()
                    await frame.get_by_text("Home price history").click()
                    history = frame.locator("#price-history")
                    assert await history.get_by_label("Crop grade").input_value() == "1"
                    await history.get_by_role("button", name="Compare prices").click()
                    await page.wait_for_function("requests.length === 1")
                    lookup = await page.evaluate("requests[0]")
                    assert lookup["params"] == {"name": "get_crop_price_history", "arguments": {"crop": "1"}}
                    report = await client.call_tool(**lookup["params"])
                    assert not report.isError and report.structuredContent
                    await deliver(id=lookup["id"], result={"structuredContent": report.structuredContent})
                    await history.get_by_text("Observed low 11 · high 13 Dough per unit").wait_for()
                    assert report.structuredContent["price_periods"]["confirmed_periods"] == 2
                    await history.get_by_text("Earlier periods with a better bid · 0 of 1.", exact=False).wait_for()
                    await history.get_by_text("2 lower · 0 equal · 0 higher", exact=False).wait_for()
                    assert "13 Dough each" in await history.locator("li").first.inner_text()
                    assert "Period end" in await history.locator("li").first.inner_text()
                    await page.evaluate("window.requests=[]")
                    minimum = history.get_by_label("Try a minimum bid in Dough")
                    buyers = history.get_by_role("button", name="Check buyers too")
                    assert not await buyers.is_visible()
                    await minimum.fill("12")
                    assert await history.locator("li").count() == 0
                    await history.get_by_role("button", name="Compare prices").click()
                    await page.wait_for_function("requests.length === 1")
                    trial = await page.evaluate("requests[0]")
                    assert trial["params"]["arguments"] == {"crop": "1", "minimum_unit_bid": 12}
                    trial_report = await client.call_tool(**trial["params"])
                    assert not trial_report.isError
                    await deliver(id=trial["id"], result={"structuredContent": trial_report.structuredContent})
                    await history.get_by_text("At least 12 Dough · 1 of 2 confirmed home price periods").wait_for()
                    await history.get_by_text("Last seen at 13 Dough", exact=False).wait_for()

                    # Check a saved target against a paired board, then reuse the exact grade in home history.
                    await page.evaluate("window.requests=[]")
                    common = {"source": "Starmigo", "observed_at": datetime.now(UTC).isoformat(), "visit": "sample"}
                    shop_path, board_path = Path(state) / "shop.json", Path(state) / "crop_list.json"
                    shop_path.write_text(json.dumps({**common, "kind": "shop", "facts": {
                        "crop_refresh_end_unix": cutoff, "crops": [{"id": 1, "name": "Wheat", "unit_price": 13}]}}))
                    board_path.write_text(json.dumps({**common, "kind": "crop_list", "facts": {"entries": [
                        {"id": 1, "name": "Wheat", "unit_price": 21, "stale_period": False, "visit_code": "North Hill"},
                        {"id": 1, "name": "Wheat", "unit_price": 20, "stale_period": False, "visit_code": "South Farm"}]}}))
                    await minimum.fill("20")
                    await buyers.click()
                    await page.wait_for_function("requests.length === 1")
                    draft = await page.evaluate("requests[0]")
                    assert draft["params"] == {"name": "list_crop_watches",
                                               "arguments": {"crop": "1", "minimum_unit_bid": 20}}
                    trial_watch = await client.call_tool(**draft["params"])
                    assert not trial_watch.isError
                    await deliver(id=draft["id"], result={"structuredContent": trial_watch.structuredContent})
                    await history.get_by_text("Preview · not saved").wait_for()
                    await history.get_by_text("Visit code · North Hill").wait_for()
                    await check_code_copy(frame, "South Farm")
                    assert (await client.call_tool("list_crop_watches")).structuredContent["watches"] == []
                    await minimum.fill("")
                    assert not await buyers.is_visible()
                    assert "North Hill" not in await history.inner_text() and "South Farm" not in await history.inner_text()
                    await page.evaluate("window.requests=[]")
                    saved = await client.call_tool("watch_crop_price", {"crop": "Wheat", "minimum_unit_bid": 20})
                    assert not saved.isError
                    check = frame.get_by_role("button", name="Check my price watches")
                    paired_board = board_path.read_text()
                    board_path.write_text(json.dumps({**common, "kind": "crop_list", "facts": {
                        "filter_item_id": "2", "entries": []}}))
                    await check.click()
                    await page.wait_for_function("requests.length === 1")
                    filtered_check = await page.evaluate("requests[0]")
                    filtered = await client.call_tool(**filtered_check["params"])
                    assert not filtered.isError
                    assert filtered.structuredContent["watches"][0]["status"] == "needs_board_read"
                    await deliver(id=filtered_check["id"], result={"structuredContent": filtered.structuredContent})
                    await frame.get_by_text("Home below target · 13 Dough each at home", exact=True).wait_for()
                    await frame.get_by_text("The saved board filter leaves away bids unchecked for this grade.", exact=True).wait_for()
                    assert not await frame.get_by_text("No paired buyer board.", exact=True).count()
                    board_path.write_text(paired_board)
                    await page.evaluate("requests.length = 0")
                    await check.click()
                    await page.wait_for_function("requests.length === 1")
                    watches = await page.evaluate("requests[0]")
                    assert watches["params"] == {"name": "list_crop_watches", "arguments": {}}
                    matches = await client.call_tool(**watches["params"])
                    assert not matches.isError
                    await deliver(id=watches["id"], result={"structuredContent": matches.structuredContent})
                    await frame.get_by_text("Target met · 21 Dough each on the board").wait_for()
                    await frame.get_by_text("Visit code · North Hill").wait_for()
                    await check_code_copy(frame, "North Hill")
                    await frame.get_by_text("Home · 13 Dough each · 7 below target").wait_for()
                    assert (await frame.locator(".watch-offer").inner_text()).count("Observed ") == 1
                    await check_code_copy(frame, "South Farm")
                    shop_path.unlink()
                    board_path.unlink()
                    await frame.get_by_role("button", name="Try Wheat target at home").click()
                    await page.wait_for_function("requests.length === 2")
                    target = await page.evaluate("requests[1]")
                    assert target["params"] == {"name": "get_crop_price_history",
                                                "arguments": {"crop": "1", "minimum_unit_bid": 20}}
                    target_report = await client.call_tool(**target["params"])
                    assert not target_report.isError
                    await deliver(id=target["id"], result={"structuredContent": target_report.structuredContent})
                    await history.get_by_text("At least 20 Dough · 0 of 2 confirmed home price periods").wait_for()
                    assert await minimum.input_value() == "20"
                    assert await history.locator("summary").evaluate("e => e === document.activeElement")
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await page.clock.fast_forward(600_000)
                    await frame.get_by_text("Offer expired. Check a fresh reading.").wait_for(timeout=3000)
                    assert "North Hill" not in await frame.locator("#shop").inner_text()
                    assert "South Farm" not in await frame.locator("#shop").inner_text()
                    assert not await frame.get_by_role("button", name="Copy code for South Farm").count()
                    assert await page.evaluate("requests.length") == 2
                    await page.evaluate("window.requests=[]")
                    await client.call_tool("forget_crop_watch", {"crop": "Wheat"})
                    await check.click()
                    await page.wait_for_function("requests.length === 1")
                    empty = await client.call_tool("list_crop_watches", {})
                    await deliver(id=await page.evaluate("requests[0].id"), result={"structuredContent": empty.structuredContent})
                    await frame.get_by_text("No watches for this shop.", exact=False).wait_for()
                    await frame.get_by_text("Bid period ended", exact=True).wait_for(timeout=3000)
                    assert await history.locator("li").first.is_visible()
                    assert "Wheat · 11 → 13" in await frame.locator("#shop").inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    assert await page.evaluate("requests.length") == 1
                    await page.evaluate("window.requests=[]")

                    # Paging the collection must not close history or silently accept a mismatched page.
                    await frame.get_by_text("Discovered · River fish 00", exact=True).wait_for()
                    read_note = frame.get_by_role("button", name="Read my note for River fish 00")
                    note_text = frame.get_by_text("Downstream from the old bridge", exact=True)
                    assert not await note_text.count()
                    assert not await frame.get_by_role("button", name="Read my note for River fish 01").count()
                    note_args = {**planets[0], "entry_id": "fish.00"}
                    await read_note.click()
                    await page.wait_for_function("requests.length === 1")
                    ask = await page.evaluate("requests.shift()")
                    assert ask["params"] == {"name": "list_collection_entries", "arguments": note_args}
                    changed = (await client.call_tool(**ask["params"])).structuredContent
                    changed["entries"][0]["observed_at"] = "2026-03-04T10:00:00Z"
                    await deliver(id=ask["id"], result={"structuredContent": changed})
                    await frame.get_by_text("Couldn’t confirm the note for this report.", exact=False).wait_for()
                    assert not await note_text.count()
                    await read_note.click()
                    await answer_tool("list_collection_entries", note_args)
                    await note_text.wait_for()
                    await frame.get_by_role("button", name="Hide note for River fish 00").click()
                    assert not await note_text.count()
                    assert await page.evaluate("requests.length") == 0
                    await frame.get_by_role("button", name="Next reports").click()
                    await page.wait_for_function("requests.length === 1")
                    next_page = await page.evaluate("requests[0]")
                    assert next_page["params"] == {"name": "get_returning_player_brief", "arguments": {
                        **planets[0], **since, "source": None, "collection_offset": 25}}
                    page_two = await client.call_tool(**next_page["params"])
                    assert not page_two.isError
                    await deliver(id=next_page["id"], result={"structuredContent": page_two.structuredContent})
                    await frame.get_by_text("Discovered · River fish 26", exact=True).wait_for()
                    assert await history.locator("li").first.is_visible()
                    assert await page.evaluate("requests.length") == 1
                    await frame.get_by_role("button", name="Previous reports").click()
                    await page.wait_for_function("requests.length === 2")
                    prev = await page.evaluate("requests[1]")
                    assert prev["params"]["arguments"]["collection_offset"] == 0
                    await deliver(id=prev["id"], result={"structuredContent": page_two.structuredContent})
                    await frame.get_by_text("Couldn’t open this page. Try again.").wait_for()
                    assert await frame.get_by_text("Discovered · River fish 26", exact=True).is_visible()
                    await page.evaluate("window.requests=[]")

                    # Plan on the selected planet without losing either comparison or sending the preview to the model.
                    saved = await client.call_tool("edit_goal", {"id": "plant", "changes": {
                        "bookmark": "hint river small 0", "note": "Try the quiet bank"}})
                    assert not saved.isError
                    await frame.get_by_text("What should I do first?", exact=True).click()
                    preview = frame.locator("#visit-preview")
                    minutes = preview.get_by_role("spinbutton", name="Minutes for this visit")
                    await minutes.fill("5")
                    await minutes.press("Enter")
                    await page.wait_for_function("requests.length === 1")
                    visit = await page.evaluate("requests[0]")
                    assert visit["params"] == {"name": "what_should_i_do_next", "arguments": {**planets[0], "minutes": 5}}
                    first = await client.call_tool(**visit["params"])
                    assert not first.isError
                    await deliver(id=visit["id"], result={"structuredContent": first.structuredContent})
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    assert "4 min estimate" in await preview.inner_text()
                    assert await history.locator("li").first.is_visible()
                    assert await frame.get_by_text("Discovered · River fish 26", exact=True).is_visible()
                    await preview.get_by_text("With 3 more minutes, your first scheduled goal would be “Bake a snack”.").wait_for()
                    await page.evaluate("window.requests=[]")

                    async def try_move(label, duration, skip=None, estimates=None, preferred=None):
                        await preview.get_by_role("button", name=label, exact=True).click()
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        args = {**planets[0], "minutes": duration}
                        if preferred:
                            args["first_goal_id"] = preferred
                        if skip:
                            args["skip_goal_ids"] = skip
                        if estimates:
                            args["visit_estimates"] = estimates
                        assert request["params"] == {"name": "what_should_i_do_next", "arguments": args}
                        plan = await client.call_tool(**request["params"])
                        assert not plan.isError
                        await deliver(id=request["id"], result={"structuredContent": plan.structuredContent})

                    # Resume a bookmark in the private preview, keeping the comparison and saved order intact.
                    offer = preview.locator("#first-choice")
                    await offer.get_by_text("Inland river · Small shadow · 00:00").wait_for()
                    await offer.get_by_text("Try the quiet bank", exact=True).wait_for()
                    await check_saved_clues(offer, clue_rows)
                    resume_time = offer.get_by_role("spinbutton", name="Minutes to resume Plant fruit")
                    await resume_time.fill("6")
                    await offer.get_by_role("button", name="Resume this visit").click()
                    assert await page.evaluate("requests.length") == 0
                    await resume_time.fill("3")
                    await offer.get_by_role("button", name="Resume this visit").click()
                    await page.wait_for_function("requests.length === 1")
                    stale = await page.evaluate("requests.shift()")
                    trial = {"plant": 3}
                    regular = {**planets[0], "minutes": 5, "visit_estimates": trial}
                    assert stale["params"]["arguments"] == {**regular, "first_goal_id": "plant"}
                    wrong = await client.call_tool("what_should_i_do_next", regular)
                    await deliver(id=stale["id"], result={"structuredContent": wrong.structuredContent})
                    await preview.get_by_text("Couldn’t plan this visit.", exact=False).wait_for()
                    await try_move("Resume this visit", 5, estimates=trial, preferred="plant")
                    await preview.get_by_role("heading", name="Plant fruit").wait_for()
                    await preview.locator("#visit-move").get_by_text("Inland river · Small shadow · 00:00").wait_for()
                    await preview.locator("#visit-move").get_by_text("Try the quiet bank", exact=True).wait_for()
                    await check_saved_clues(preview.locator("#visit-move"), clue_rows)
                    await offer.get_by_role("button", name="Note or bookmark · Plant fruit").click()
                    await page.wait_for_function("requests.length === 1")
                    lookup = await page.evaluate("requests.shift()")
                    assert lookup["params"] == {"name": "list_goals", "arguments": {"goal_id": "plant"}}
                    clue = await client.call_tool(**lookup["params"])
                    await deliver(id=lookup["id"], result={"structuredContent": clue.structuredContent})
                    await offer.get_by_text("Edit note · Plant fruit", exact=True).wait_for()
                    assert not await offer.get_by_label("Where I left it", exact=True).count()
                    await offer.get_by_label("My note", exact=True).fill("Check beside the reeds")
                    await offer.get_by_role("button", name="Save changes").click()
                    await page.wait_for_function("requests.length === 1")
                    update = await page.evaluate("requests.shift()")
                    assert update["params"] == {"name": "edit_goal", "arguments": {
                        "id": "plant", "changes": {"note": "Check beside the reeds"}}}
                    saved_note = await client.call_tool(**update["params"])
                    await deliver(id=update["id"], result={"structuredContent": saved_note.structuredContent})
                    await page.wait_for_function("requests.length === 1")
                    refresh = await page.evaluate("requests.shift()")
                    assert refresh["params"] == {"name": "what_should_i_do_next",
                                                  "arguments": {**regular, "first_goal_id": "plant"}}
                    plan = await client.call_tool(**refresh["params"])
                    await deliver(id=refresh["id"], result={"structuredContent": plan.structuredContent})
                    await preview.get_by_text("Check beside the reeds", exact=True).wait_for()
                    await preview.get_by_text("Inland river · Small shadow · 00:00", exact=True).wait_for()
                    await offer.get_by_role("button", name="Finish goal · Plant fruit").click()
                    await answer_tool("list_goals", {"goal_id": "plant"})
                    assert await offer.get_by_label("Minutes left after this goal").input_value() == "2"
                    await offer.get_by_role("button", name="Mark finished").click()
                    await answer_tool("edit_goal", {"id": "plant", "changes": {"done": True}})
                    await answer_tool("what_should_i_do_next", {**planets[0], "minutes": 2})
                    assert await minutes.input_value() == "2"
                    await preview.get_by_role("button", name="Undo finish").click()
                    await answer_tool("edit_goal", {"id": "plant", "changes": {"done": False}})
                    await answer_tool("what_should_i_do_next", {**regular, "first_goal_id": "plant"})
                    await preview.get_by_text("Check beside the reeds", exact=True).wait_for()
                    assert await minutes.input_value() == "5"
                    assert await history.locator("li").first.is_visible()
                    search = await find_saved("Plant fruit")
                    await search.get_by_role("button", name="Put away for later · Plant fruit").click()
                    await search.get_by_role("button", name="Put goal away").click()
                    await answer_tool("edit_goal", {"id": "plant", "changes": {"paused": True}})
                    # The visit keeps all five minutes. Its temporary three-minute estimate belongs to the paused goal.
                    await answer_tool("what_should_i_do_next", {**planets[0], "minutes": 5})
                    assert await minutes.input_value() == "5"
                    await preview.get_by_role("button", name="Undo put away").click()
                    await answer_tool("edit_goal", {"id": "plant", "changes": {"paused": False}})
                    await answer_tool("what_should_i_do_next", {**regular, "first_goal_id": "plant"})
                    await preview.get_by_text("Check beside the reeds", exact=True).wait_for()
                    assert await history.locator("li").first.is_visible()
                    search = await find_saved("Bake a snack")
                    await search.get_by_role("button", name="Check ingredients for “Bake a snack”").click()
                    await page.wait_for_function("requests.length === 1")
                    bag_request = await page.evaluate("requests.shift()")
                    assert bag_request["params"] == {"name": "plan_crafting_session", "arguments": {
                        **planets[0], "language": "eng", "goal_ids": ["bake"]}}
                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), patch("petit_mcp.recipes.plan", side_effect=buns):
                        saved_dish = await plan_crafting_session(**bag_request["params"]["arguments"])
                    await deliver(id=bag_request["id"], result={"structuredContent": saved_dish})
                    await search.get_by_text("2 × Buns", exact=True).wait_for()
                    assert not await search.get_by_role("button", name=keep_batches).count()
                    assert await history.locator("li").first.is_visible()
                    assert await minutes.input_value() == "5"
                    assert await page.evaluate("requests.length") == 0
                    await minutes.fill("6")
                    assert await offer.inner_text() == ""
                    await try_move("Find first move", 6, estimates=trial, preferred="plant")
                    await try_move("Use usual goal order", 6, estimates=trial)
                    search = await find_saved("water")
                    await search.get_by_text("Water seedlings", exact=True).wait_for()
                    await search.get_by_text("Ask about this goal").click()
                    await search.get_by_text("Copy this question into your chat.").wait_for()
                    assert "goal ID “water”" in await search.get_by_label("Question for your assistant").input_value()
                    assert not await search.get_by_role("button", name="Send to chat").count()
                    await try_move("Try first this visit", 6, estimates=trial, preferred="water")
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    await offer.get_by_text("Keep an idea").click()
                    await offer.get_by_label("Idea title").fill("Blue tiles")
                    await offer.get_by_role("button", name="Save idea").click()
                    await page.wait_for_function("requests.length === 1")
                    write = await page.evaluate("requests.shift()")
                    tile_id = write["params"]["arguments"]["id"]
                    assert write["params"] == {"name": "save_goal", "arguments": {"id": tile_id, "title": "Blue tiles"}}
                    saved = await client.call_tool(**write["params"])
                    await deliver(id=write["id"], result={"structuredContent": saved.structuredContent})
                    await page.wait_for_function("requests.length === 1")
                    refresh = await page.evaluate("requests.shift()")
                    assert refresh["params"] == {"name": "what_should_i_do_next", "arguments": {
                        **planets[0], "minutes": 6, "visit_estimates": trial, "first_goal_id": "water"}}
                    plan = await client.call_tool(**refresh["params"])
                    await deliver(id=refresh["id"], result={"structuredContent": plan.structuredContent})
                    await preview.get_by_text("Saved “Blue tiles”.", exact=True).wait_for()
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    assert not (await client.call_tool("delete_goal", {"id": tile_id})).isError
                    assert await history.locator("li").first.is_visible()
                    await try_move("Use usual goal order", 6, estimates=trial)
                    await offer.get_by_text("Choose a first goal").click()
                    await offer.get_by_label("First goal for this visit").select_option("water")
                    await try_move("Try this goal first", 6, estimates=trial, preferred="water")
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    await try_move("Use usual goal order", 6, estimates=trial)
                    await preview.locator("#deferred summary").click()
                    await try_move("Use saved estimates", 6)
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    await preview.locator("#deferred summary").click()
                    await minutes.fill("5")
                    await try_move("Find first move", 5)
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    assert await history.locator("li").first.is_visible()
                    assert await frame.get_by_text("Discovered · River fish 26", exact=True).is_visible()
                    assert await page.evaluate("requests.length") == 0

                    # Trying a shorter step preserves the history, report page and saved goal.
                    times = preview.locator("#deferred")
                    await times.locator("summary").click()
                    picker = times.get_by_role("combobox", name="Goal to estimate")
                    await picker.select_option("bake")
                    duration = times.get_by_role("spinbutton", name="Minutes for one goal")
                    assert await duration.input_value() == "8"
                    await duration.fill("3")
                    trial = {"bake": 3}
                    await try_move("Try estimate", 5, estimates=trial)
                    await preview.get_by_role("heading", name="Bake a snack").wait_for()
                    assert "Bake a snack · 3 min this visit" in await times.inner_text()
                    await try_move("Skip goal for now", 5, ["bake"], trial)
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    await minutes.fill("6")
                    await try_move("Bring back Bake a snack", 6, estimates=trial)
                    await preview.get_by_role("heading", name="Bake a snack").wait_for()
                    await try_move("Use saved estimates", 6)
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    await picker.select_option("bake")
                    assert await duration.input_value() == "8"
                    assert await history.locator("li").first.is_visible()
                    assert await frame.get_by_text("Discovered · River fish 26", exact=True).is_visible()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await duration.fill("3")
                    await times.get_by_role("button", name="Try estimate").click()
                    await page.wait_for_function("requests.length === 1")
                    stale = await page.evaluate("requests.shift()")
                    wrong = await client.call_tool("what_should_i_do_next", {**planets[0], "minutes": 6})
                    await deliver(id=stale["id"], result={"structuredContent": wrong.structuredContent})
                    await preview.get_by_text("Couldn’t plan this visit.", exact=False).wait_for()
                    await minutes.fill("5")
                    await try_move("Find first move", 5)
                    await try_move("Skip goal for now", 5, ["water"])
                    restore = preview.get_by_role("button", name="Bring back Water seedlings")
                    await restore.wait_for()
                    assert not await preview.get_by_role("heading", name="Water seedlings").count()
                    await try_move("Try 8 minutes", 8, ["water"])
                    await preview.get_by_role("heading", name="Bake a snack").wait_for()
                    assert await restore.is_visible()
                    await minutes.fill("5")
                    await try_move("Bring back Water seedlings", 5)
                    await preview.get_by_role("heading", name="Water seedlings").wait_for()
                    assert not await restore.count()
                    assert await history.locator("li").first.is_visible()
                    assert await frame.get_by_text("Discovered · River fish 26", exact=True).is_visible()
                    assert await page.evaluate("requests.length") == 0
                    await preview.get_by_role("button", name="Try 8 minutes").click()
                    await page.wait_for_function("requests.length === 1")
                    assert await page.evaluate("requests[0].params.arguments.minutes") == 8
                    await deliver(id=await page.evaluate("requests[0].id"), result={"structuredContent": first.structuredContent})
                    await preview.get_by_text("Couldn’t plan this visit.", exact=False).wait_for()
                    await minutes.fill("7")
                    assert not await preview.locator("#visit-move").inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await page.evaluate("window.requests=[]")

                    # A different day starts at local midnight and returns to the first report page.
                    change_day = frame.get_by_text("Change start date", exact=True)
                    await change_day.click()
                    field = frame.get_by_label("Or choose a date")
                    await field.fill("2026-03-01")
                    midnight = await field.evaluate("e => new Date(2026, 2, 1).toISOString()")
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="Use date").click()
                    await page.wait_for_function("requests.length === 1")
                    pick = await page.evaluate("requests.shift()")
                    assert pick["params"] == {"name": "get_returning_player_brief", "arguments": {
                        **planets[0], "since": midnight, "source": None, "collection_offset": 0}}
                    assert await field.is_disabled()
                    await deliver(id=pick["id"], result={"structuredContent": page_two.structuredContent})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    assert await frame.get_by_text("Discovered · River fish 26", exact=True).is_visible()
                    assert await field.input_value() == "2026-03-01"
                    await frame.get_by_role("button", name="Use date").click()
                    await page.wait_for_function("requests.length === 1")
                    retry = await page.evaluate("requests.shift()")
                    dated = await client.call_tool(**retry["params"])
                    assert not dated.isError
                    await deliver(id=retry["id"], result={"structuredContent": dated.structuredContent})
                    await frame.get_by_text("Discovered · River fish 00", exact=True).wait_for()
                    await page.wait_for_function("requests.length === 1")
                    assert await page.evaluate("requests.shift().params.structuredContent.since") == dated.structuredContent["requested_since"]
                    assert await minutes.is_visible() and await minutes.input_value() == "7"
                    await change_day.click()
                    await frame.get_by_role("button", name="Latest two readings", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    latest = await page.evaluate("requests.shift()")
                    assert latest["params"]["arguments"]["since"] is None
                    pair = await client.call_tool(**latest["params"])
                    await deliver(id=latest["id"], result={"structuredContent": pair.structuredContent})
                    await frame.get_by_text("Latest two readings per section").wait_for()
                    await page.wait_for_function("requests.length === 1")
                    assert await page.evaluate("requests.shift().params.structuredContent.since === null")
                    assert not await frame.get_by_text("Your collection reports").count()

                    # Shared shops have labels but no role. Choosing one must preserve the other.
                    shared = {"requested_since": since["since"], "shop_status": "choose_shop",
                              "shops": [{"label": "orchard"}, {"label": "garden"}],
                              "planet_progress": result.structuredContent["planet_progress"]}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": since})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": shared})
                    await frame.get_by_text("Choose a shared shop to compare its bids and shelves.").wait_for()
                    assert not await history.count()
                    assert "Wheat" not in await frame.locator("#shop").inner_text()
                    await frame.get_by_role("button", name="42 · garden").click()
                    await page.wait_for_function("requests.length === 1")
                    shared["planet_progress"] = answer.structuredContent["planet_progress"]
                    await deliver(id=await page.evaluate("requests[0].id"), result={"structuredContent": shared})
                    await frame.locator("#planet-status").filter(has_text="Showing").wait_for()
                    assert "Neighbor names" not in await frame.locator("#planet").inner_text()
                    await frame.get_by_role("button", name="orchard").click()
                    await page.wait_for_function("requests.length === 3")
                    request = await page.evaluate("requests[2]")
                    chosen = {"uid": "42", "server": "garden"}
                    assert request["params"]["arguments"] == {**since, **chosen, "shop_label": "orchard"}
                    selected = {k: v for k, v in answer.structuredContent.items() if k != "neighbor_roster"}
                    selected.update(shop_label="orchard", shop_status="selected")
                    await deliver(id=request["id"], result={"structuredContent": selected})
                    await frame.get_by_text("Wheat · 11 → 13 Dough each").wait_for()
                    await page.wait_for_function("requests.length === 4")
                    assert await page.evaluate("requests[3].params.structuredContent") == {
                        "selected_planet": chosen, "selected_shop": "orchard", **since}
                    await frame.get_by_role("button", name="42 · hill").click()
                    await page.wait_for_function("requests.length === 5")
                    assert await page.evaluate("requests[4].params.arguments") == {
                        **since, "uid": "42", "server": "hill", "shop_label": "orchard"}
                    await deliver(id=await page.evaluate("requests[4].id"), result={"structuredContent": selected})
                    await frame.get_by_text("Choose again or ask your assistant.", exact=False).wait_for()
                    assert await frame.get_by_role("button", name="42 · garden").get_attribute("aria-pressed") == "true"
                    assert await frame.get_by_role("button", name="orchard").get_attribute("aria-pressed") == "true"
                    await frame.get_by_text("Home price history").click()
                    await history.get_by_role("button", name="Compare prices").click()
                    await page.wait_for_function("requests.length === 6")
                    lookup = await page.evaluate("requests[5]")
                    assert lookup["params"] == {"name": "get_crop_price_history",
                                                "arguments": {"crop": "1", "label": "orchard"}}
                    assert await frame.get_by_role("button", name="orchard").is_disabled()
                    await deliver(id=lookup["id"], result={"structuredContent": {**report.structuredContent, "label": "garden"}})
                    await history.get_by_text("Couldn’t compare this grade.", exact=False).wait_for()
                    assert "Observed low" not in await history.inner_text()
                    await history.get_by_role("button", name="Compare prices").click()
                    await page.wait_for_function("requests.length === 7")
                    await deliver(id=await page.evaluate("requests[6].id"),
                                  result={"structuredContent": {**report.structuredContent, "label": "orchard"}})
                    await history.get_by_text("Observed low 11 · high 13 Dough per unit").wait_for()
                    await page.evaluate("window.requests=[]")
                    await minimum.fill("20")
                    await buyers.click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"]["arguments"] == {"crop": "1", "label": "orchard", "minimum_unit_bid": 20}
                    wrong = {**trial_watch.structuredContent["preview"], "label": "garden"}
                    await deliver(id=request["id"], result={"structuredContent": {"preview": wrong}})
                    await history.get_by_text("Couldn’t check buyers", exact=False).wait_for()
                    assert "North Hill" not in await history.inner_text() and "South Farm" not in await history.inner_text()
                    await page.evaluate("window.requests=[]")
                    await check.click()
                    await page.wait_for_function("requests.length === 1")
                    shared_check = await page.evaluate("requests[0]")
                    assert shared_check["params"] == {"name": "list_crop_watches", "arguments": {"label": "orchard"}}
                    mixed = [{**row, "label": "garden"} for row in matches.structuredContent["watches"]]
                    await deliver(id=shared_check["id"], result={"structuredContent": {"watches": mixed}})
                    await frame.get_by_text("Couldn’t check watches for this shop.", exact=False).wait_for()
                    assert "North Hill" not in await frame.locator("#shop").inner_text()
                    assert "South Farm" not in await frame.locator("#shop").inner_text()
                    await check.click()
                    await page.wait_for_function("requests.length === 2")
                    correct = [{**row, "label": "orchard", "period_ends_unix": cutoff + 3600} for row in mixed]
                    await deliver(id=await page.evaluate("requests[1].id"), result={"structuredContent": {"watches": correct}})
                    await frame.get_by_text("Visit code · North Hill").wait_for()
                    await frame.get_by_text("Backup · South Farm · 20 Dough each").wait_for()
                    await frame.get_by_role("button", name="Try Wheat target at home").click()
                    await page.wait_for_function("requests.length === 3")
                    selected_target = await page.evaluate("requests[2]")
                    assert selected_target["params"]["arguments"] == {"crop": "1", "label": "orchard", "minimum_unit_bid": 20}
                    await deliver(id=selected_target["id"], result={"structuredContent": {**target_report.structuredContent,
                                                                                           "label": "orchard"}})
                    await history.get_by_text("At least 20 Dough · 0 of 2 confirmed home price periods").wait_for()
                    await page.evaluate("window.requests=[]")
                    await frame.get_by_text("What should I do first?", exact=True).click()
                    await minutes.fill("8")
                    await preview.get_by_role("button", name="Find first move").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"]["arguments"] == {**chosen, "minutes": 8, "shop_label": "orchard"}
                    assert await frame.get_by_role("button", name="42 · hill").is_disabled()
                    observed = await iframe.evaluate("f => f.contentWindow.Date.now() / 1000")
                    price = {"matching_planets": [chosen], "shop_label": "orchard", "session_plan": {"available_minutes": 8},
                             "recommendations": [{"action": "Check wheat", "visit_code": "PRIVATE", "note": "PRIVATE",
                                                  "watch": {"status": "target_met", "location": "board",
                                                            "backup_buyer": {"visit_code": "PRIVATE backup", "unit_bid": 20}},
                                                  "reason": "Wheat met the target.", "watch_summary": "Wheat met the target.",
                                                  "expires_unix": observed + 600},
                                                 {"action": "Water", "goal_id": "garden", "estimated_minutes": 5}]}
                    await deliver(id=request["id"], result={"structuredContent": price})
                    await preview.get_by_role("heading", name="Check wheat").wait_for()
                    assert "PRIVATE" not in await preview.inner_text()
                    assert not await preview.get_by_role("button", name="Copy code for PRIVATE").count()
                    await page.clock.fast_forward(180_000)
                    await preview.get_by_text("If you start now, the bid ends during your visit.").wait_for(timeout=3000)
                    await page.clock.fast_forward(420_000)
                    await preview.get_by_text("Bid period ended", exact=True).wait_for(timeout=3000)
                    assert "during your visit" not in await preview.inner_text()
                    assert await preview.get_by_role("heading", name="Water", exact=True).is_visible()
                    assert await preview.get_by_role("button", name="Skip goal for now").is_visible()
                    assert "PRIVATE" not in await preview.inner_text()
                    assert "Check wheat" not in await preview.inner_text()
                    assert await history.locator("li").first.is_visible()
                    assert await page.evaluate("requests.length") == 1

                    await page.evaluate("window.requests=[]")
                    await change_day.click()
                    await frame.get_by_role("button", name="Yesterday", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    yesterday = await page.evaluate("requests.shift().params.arguments")
                    assert yesterday["shop_label"] == "orchard" and yesterday["server"] == "garden"
                    assert yesterday["since"] == await iframe.evaluate("""f => {
                      const d = new f.contentWindow.Date();
                      return new Date(d.getFullYear(), d.getMonth(), d.getDate() - 1).toISOString();
                    }""")

                    source = (await client.read_resource("ui://petit-planet/web-check-in-v1.html")).contents[0].text
                    await page.evaluate("window.ready=false; window.requests=[]; window.capabilities.openLinks={}")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    calendar = [{"claim_number": i, "name": item, "amount": i} for i, item in
                                enumerate(["Tea", "Stone", "Tea", "Pear"], 1)]
                    observed = "2026-03-01T10:00:00Z"
                    report = {"observed_at": observed, "calendar": calendar, "next_reward": {"status": "needs_count"},
                              "refresh_warnings": {"web_check_in": {"action": "Sign back in to HoYoLAB."}},
                              "last_browser_reading": {"observed_at": observed, "days_claimed": 2, "checked_in": True}}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": report})
                    count = frame.get_by_label("Claims this month", exact=True)
                    await frame.get_by_text("How many have you claimed?").wait_for()
                    assert await count.input_value() == ""
                    await frame.get_by_role("heading", level=1, name="Checked in at your last reading.").wait_for()
                    await frame.get_by_text("Web check-in refresh failed. Sign back in to HoYoLAB.").wait_for()
                    open_check_in = frame.get_by_role("button", name="Open HoYoLAB check-in")
                    await open_check_in.click()
                    await page.wait_for_function("requests.length === 1")
                    opened = await page.evaluate("requests.shift()")
                    assert opened["method"] == "ui/open-link"
                    assert opened["params"] == {"url": "https://act.hoyolab.com/planet/mx-community/signin/index.html"
                                                       "#/pages/index?act_id=e202611201450041&biz=planet"}
                    assert await open_check_in.is_disabled()
                    await deliver(id=opened["id"], error={"code": -1, "message": "Link denied"})
                    await frame.get_by_text("Couldn’t open HoYoLAB here.", exact=False).wait_for()
                    assert await open_check_in.is_enabled()
                    assert await count.input_value() == ""
                    wanted = frame.get_by_label("Find a reward")
                    await wanted.select_option("Tea")
                    await frame.get_by_text("Claim 1 · First appearance this month").wait_for()
                    await count.fill("1")
                    await frame.get_by_role("heading", name="3 × Tea").wait_for()
                    await frame.get_by_text("Claim 3 · 2 more check-ins from your count").wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await count.fill("3")
                    await frame.get_by_text("No more Tea in this sequence").wait_for()
                    await count.fill("5")
                    await frame.get_by_text("Enter a whole count from 0 to 4").wait_for()
                    await count.fill("4")
                    await frame.get_by_text("That covers the whole sequence").wait_for()
                    estimate = {**report, "next_reward": {"days_claimed": 2, "count_source": "saved_browser",
                                "estimate": True, "count_observed_at": observed, "reward": calendar[2]}}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": estimate})
                    await frame.get_by_text("Claim 3 · Next in sequence from the saved count (estimate)").wait_for()
                    await frame.get_by_text("2 claimed then", exact=False).wait_for()
                    await frame.get_by_text("Checked in at your last reading.").wait_for()
                    live = {**report, "today": {"checked_in": True, "days_claimed": 1},
                            "next_reward": {"days_claimed": 1, "count_source": "live_status", "reward": calendar[1]}}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": live})
                    await frame.get_by_text("Claim 2 · Next in sequence from the live count").wait_for()
                    assert await frame.locator("#check-in-warning").is_hidden()
                    assert await wanted.input_value() == ""
                    assert await frame.locator("#last-reading").is_hidden()
                    await count.fill("0")
                    await frame.get_by_role("heading", name="1 × Tea").wait_for()
                    await frame.get_by_role("heading", level=1, name="You checked in today.").wait_for()
                    await frame.get_by_text("1 claimed this month", exact=False).wait_for()
                    unavailable = {**live, "calendar": None, "history": [{"amount": 1, "name": "Tea", "claimed_at": observed}]}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": unavailable})
                    await frame.get_by_text("Monthly calendar unavailable").wait_for()
                    assert await count.is_hidden()
                    await frame.get_by_text("Recent claims").click()
                    await frame.locator("#history li").get_by_text("1 × Tea").wait_for()
                    assert await page.evaluate("requests.length") == 0
                    assert not await frame.get_by_role("button", name="Refresh check-in").count()

                    # Check a delayed read without losing a player-supplied comparison.
                    refreshed_at = "2026-03-02T10:00:00Z"
                    refreshable = {**estimate, "web_check_in_refresh_available": True}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": refreshable})
                    await count.fill("1")
                    await wanted.select_option("Tea")
                    await frame.get_by_role("button", name="Refresh check-in").click()
                    await page.wait_for_function("requests.length === 1")
                    refresh = await page.evaluate("requests.shift()")
                    assert refresh["params"] == {"name": "refresh_player_data", "arguments": {"source": "web_check_in"}}
                    await deliver(id=refresh["id"], result={"structuredContent": {"source": "web_check_in",
                                  "status": "refresh_unconfirmed", "previous_attempt_at": None,
                                  "observed_at": {"web_check_in": observed}}})
                    await frame.get_by_role("button", name="Check for new readings").click()
                    await page.wait_for_function("requests.length === 1")
                    check = await page.evaluate("requests.shift()")
                    assert check["params"] == {"name": "get_connection_status", "arguments": {}}
                    await deliver(id=check["id"], result={"structuredContent": {"web_check_in_observed_at": refreshed_at}})
                    await page.wait_for_function("requests.length === 1")
                    read = await page.evaluate("requests.shift()")
                    assert read["params"]["name"] == "get_web_check_in"
                    updated = {**refreshable, "last_browser_reading": {"observed_at": refreshed_at,
                               "days_claimed": 3, "checked_in": False}, "refresh_warnings": {},
                               "next_reward": {**estimate["next_reward"], "days_claimed": 3}}
                    await deliver(id=read["id"], result={"structuredContent": updated})
                    await frame.get_by_text("New check-in reading saved.", exact=True).wait_for()
                    await frame.get_by_text("Claim 3 · 2 more check-ins from your count").wait_for()
                    await frame.get_by_text("3 claimed", exact=False).wait_for()
                    await frame.get_by_role("heading", level=1, name="Not checked in at your last reading.").wait_for()
                    assert await count.input_value() == "1"
                    assert await wanted.input_value() == "Tea"
                    assert await open_check_in.is_visible()

                    # The crop slip can change quantity without a tool call. Expiring the board removes
                    # the code and leaves the separately dated home bid until its own turnover.
                    buyer_tool = {tool.name: tool for tool in (await client.list_tools()).tools}["find_crop_buyers"]
                    source = (await client.read_resource(buyer_tool.meta["ui"]["resourceUri"])).contents[0].text
                    await page.evaluate("window.ready=false; window.requests=[]")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    now = await iframe.evaluate("f => Math.floor(f.contentWindow.Date.now() / 1000)")
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "status": "ok", "crop": "Wheat", "item_id": "14", "quantity": 3,
                        "home_unit_bid": 10, "home_period_ends_unix": now + 240, "home_observed_at": observed,
                        "board_compared": True, "board_display": {"period_ends_unix": now + 120},
                        "observed_at": refreshed_at, "best_with_visit_code": {"unit_bid": 14, "visit_code": "Sample"},
                    }})
                    await frame.get_by_role("heading", name="42 Dough on a visit").wait_for()
                    await frame.get_by_role("button", name="Sell one more").click()
                    await frame.get_by_role("heading", name="56 Dough on a visit").wait_for()
                    assert await frame.get_by_role("button", name="Copy code for Sample").is_visible()
                    await page.clock.fast_forward(130_000)
                    await frame.get_by_role("heading", name="40 Dough at home").wait_for()
                    assert not await frame.get_by_role("button", name="Copy code for Sample").count()
                    await page.clock.fast_forward(120_000)
                    await frame.get_by_role("heading", name="No current price confirmed").wait_for()
                    assert await frame.get_by_role("button", name="Sell one more").is_hidden()
                    assert await page.evaluate("requests.length") == 0

                    # The board alone cannot keep a paired comparison alive after the home price changes.
                    now = await iframe.evaluate("f => Math.floor(f.contentWindow.Date.now() / 1000)")
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "status": "ok", "crop": "Wheat", "item_id": "14", "quantity": 3,
                        "home_unit_bid": 10, "home_period_ends_unix": now + 120, "home_observed_at": observed,
                        "board_compared": True, "board_display": {"period_ends_unix": now + 240},
                        "observed_at": refreshed_at, "best_with_visit_code": {"unit_bid": 14, "visit_code": "Sample"},
                    }})
                    await frame.get_by_role("heading", name="42 Dough on a visit").wait_for()
                    await page.clock.fast_forward(130_000)
                    await frame.get_by_role("heading", name="No current price confirmed").wait_for()
                    assert not await frame.get_by_role("button", name="Copy code for Sample").count()
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "status": "needs_fresh_prices", "observation_pending": True, "quantity": 3,
                        "home_estimate": {"crop": "Wheat", "unit_bid": 10, "observed_at": observed, "period_ends_unix": now + 240},
                    }})
                    await frame.get_by_role("heading", name="30 Dough at home").wait_for()
                    await frame.get_by_text("Check the board observation time", exact=False).wait_for()
                    assert not await frame.get_by_role("button", name="Copy code for Sample").count()

                    # Check an empty bag, then browse, filter and scale one dish without changing any records.
                    role = {"uid": "123", "server": "garden"}
                    saved = await client.call_tool("record_bag_counts", {
                        **role, "counts": {"forage.8": 1}, "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                    assert not saved.isError
                    empty = await client.call_tool("find_dishes_from_my_bag", role)
                    assert empty.structuredContent["status"] == "needs_bag_counts"
                    tools = {t.name: t for t in (await client.list_tools()).tools}
                    uri = tools["find_dishes_from_my_bag"].meta["ui"]["resourceUri"]
                    assert tools["plan_dish_discoveries"].meta["ui"]["resourceUri"] == uri
                    assert tools["plan_recipe_from_journal"].meta["ui"]["resourceUri"] == uri
                    assert tools["plan_crafting_session"].outputSchema["type"] == "object"
                    source = (await client.read_resource(uri)).contents[0].text
                    await page.evaluate("window.ready=false; window.requests=[]")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": role})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": empty.structuredContent})
                    await frame.get_by_text("Record a positive count", exact=False).wait_for()
                    assert "forage.8" in await frame.locator("#menu-count-check").inner_text()

                    async def dish_request(number, name):
                        await page.wait_for_function("n=>requests.length===n", arg=number, timeout=5000)
                        message = await page.evaluate("requests.at(-1)")
                        assert message["params"]["name"] == name, message
                        return message["id"], message["params"]["arguments"]

                    await frame.get_by_text("Dish filters", exact=True).click()
                    await frame.get_by_label("Meal effect", exact=True).fill("Spreading Joy")
                    await frame.get_by_label("Kind of dish", exact=True).select_option("Dessert")
                    await frame.get_by_label("Order", exact=True).select_option("Best estimated sale first")
                    await frame.get_by_role("button", name="Apply filters").click()
                    request_id, args = await dish_request(1, "find_dishes_from_my_bag")
                    assert (args["meal_effect"], args["dish_type"], args["best_paid_first"]) == ("Spreading Joy", "Dessert", True)
                    effect_menu = {**empty.structuredContent["menu"], "meal_effect": "Spreading Joy", "dish_type": "Dessert",
                                   "best_paid_first": True}
                    await deliver(id=request_id, result={"structuredContent": {
                        "role": role, "menu": effect_menu, "status": "ok",
                        "matching_or_unconfirmed": 7, "next_offset": 6,
                        "future_recipe_marks": [{"recipe_id": "recipe.9", "name": "Pear Tart", "observed_at": "2026-03-01T10:00:00Z"}],
                        "dishes": [{"name": "Pear Tart", "recipe_id": "recipe.9", "journal_state": "pending",
                            "listed_min_sell_price": 26, "listed_max_sell_price": 36, "ingredients_sell_for": 18,
                            "cooking_sale": {"bonus_percent": 10, "dish_dough": [19.8, 19.8], "difference_dough": [1.8, 1.8]},
                            "recipe_evidence": {"state": "pending", "future_sources": ["recipe_book"],
                                                "recipe_book": {"mark": "learned", "observed_at": "2026-03-01T10:00:00Z"}},
                            "meal_effects": [
                            {"name": "Spreading Joy I", "when": "gifted", "chance_percent": 50,
                             "duration_or_gain": "+30 Strength"}]}]}})
                    await frame.get_by_text("Pear Tart", exact=True).click()
                    await frame.get_by_text("Spreading Joy I · When gifted · 50% chance", exact=True).wait_for()
                    assert await frame.get_by_text("Cooked ≈ 19.8 Dough", exact=False).is_visible()
                    assert await frame.get_by_text("Difference ≈ +1.8 Dough", exact=False).is_visible()
                    assert await frame.get_by_text("Catalogue base 26–36 Dough", exact=False).is_visible()
                    await frame.get_by_text("+30 Strength", exact=True).wait_for()
                    assert "Check recipe observations dated after this plan: Pear Tart" in await frame.locator("#menu-count-check").inner_text()
                    assert await frame.get_by_text("Check recipe time", exact=False).is_visible()
                    assert not await frame.get_by_text("Recipe book · learned", exact=False).count()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    if recipe_preview:
                        await page.screenshot(path=recipe_preview.with_name(recipe_preview.stem + "-effect.png"))
                    await frame.get_by_role("button", name="Next dishes").click()
                    request_id, args = await dish_request(2, "find_dishes_from_my_bag")
                    assert (args["meal_effect"], args["dish_type"], args["best_paid_first"], args["offset"]) == ("Spreading Joy", "Dessert", True, 6)
                    await deliver(id=request_id, result={"structuredContent": {
                        **empty.structuredContent, "menu": {**effect_menu, "offset": 6}}})
                    await frame.get_by_text("Record a positive count", exact=False).wait_for()
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": empty.structuredContent})
                    await frame.locator("#menu-summary").get_by_text("Each dish uses the last saved counts separately.", exact=True).wait_for()
                    await page.evaluate("window.requests=[]")

                    await frame.get_by_role("button", name="Only learned recipes").click()
                    request_id, args = await dish_request(1, "find_dishes_from_my_bag")
                    assert args["learned_only"] is True
                    learned_menu = {**empty.structuredContent["menu"], "learned_only": True}
                    learned_missing = {
                        "role": role, "menu": learned_menu, "status": "needs_learned_recipes",
                        "action": "Mark learned recipes in your journal."}
                    learned_dish = {"name": "Pear Tart", "recipe_id": "recipe.9", "slug": "pear-tart",
                                    "journal_state": "discovered"}
                    await deliver(id=request_id, result={"structuredContent": {**learned_missing, "status": "ok",
                        "dishes": [learned_dish], "matching_or_unconfirmed": 7, "next_offset": 6}})
                    await frame.get_by_role("button", name="Next dishes").click()
                    request_id, args = await dish_request(2, "find_dishes_from_my_bag")
                    assert args["learned_only"] is True and args["offset"] == 6
                    await deliver(id=request_id, result={"structuredContent": {
                        **learned_missing, "menu": {**learned_menu, "offset": 6}}})
                    await frame.get_by_text("Mark learned recipes in your journal.", exact=True).wait_for()
                    await frame.get_by_role("button", name="Compare all recipes").click()
                    request_id, args = await dish_request(3, "find_dishes_from_my_bag")
                    assert "learned_only" not in args
                    await deliver(id=request_id, result={"structuredContent": empty.structuredContent})
                    await frame.get_by_text("Record a positive count", exact=False).wait_for()
                    await page.evaluate("window.requests=[]")

                    await frame.get_by_role("button", name="Show discovery ideas").click()
                    request_id, args = await dish_request(1, "plan_dish_discoveries")
                    assert args == {**role, "limit": 8, "offset": 0, "language": "eng", "chef_level": None,
                                    "cookware": None, "ingredient_id": None}
                    menu = {**empty.structuredContent["menu"], "compare_bag": False, "limit": 8}
                    dish = {"name": "Pear Tart", "recipe_id": "recipe.9", "slug": "pear-tart", "journal_state": "wanted",
                            "chef_level": 2, "cookware": "Oven"}
                    ideas = {"role": role, "menu": menu, "status": "ok", "dishes": [dish], "matching_or_unconfirmed": 1}
                    await deliver(id=request_id, result={"structuredContent": ideas})
                    await frame.get_by_text("Dish filters", exact=True).click()
                    await frame.get_by_label("Dish tier", exact=True).select_option("Signature")
                    ingredient_field = "Food group, ingredient name or ID"
                    await frame.get_by_label(ingredient_field).fill("Fruit")
                    await frame.get_by_label("Chef Level", exact=True).fill("2")
                    await frame.get_by_label("Cookware", exact=True).fill("Oven")
                    await frame.get_by_role("button", name="Apply filters").click()
                    request_id, args = await dish_request(2, "plan_dish_discoveries")
                    assert args["ingredient_id"] == "Fruit"
                    await deliver(id=request_id, result={"structuredContent": {**ideas,
                        "menu": {**menu, "ingredient_id": "Fruit", "chef_level": 2, "cookware": "Oven", "category": "Signature"},
                        "ingredient": {"group": "Fruit", "examples": [{"name": "Pear", "where_to_get": [
                            {"label": "Grows on", "detail": "Sample Pear Tree"}]}]}}})
                    await frame.get_by_text("Pear · Grows on · Sample Pear Tree", exact=True).wait_for()
                    await frame.get_by_text("Dish filters", exact=True).click()
                    await frame.get_by_label(ingredient_field).fill("Pear")
                    await frame.get_by_role("button", name="Apply filters").click()
                    pear = {"id": "forage.7", "name": "Pear"}
                    request_id, args = await dish_request(3, "plan_dish_discoveries")
                    assert args["ingredient_id"] == "Pear" and args["chef_level"] == 2 and args["cookware"] == "Oven"
                    assert args["category"] == "Signature"
                    filtered = {**menu, "ingredient_id": pear["id"], "chef_level": 2, "cookware": "Oven",
                                "category": "Signature"}
                    await deliver(id=request_id, result={"structuredContent": {**ideas, "menu": filtered,
                        "ingredient": {"item": pear}, "dishes": [{**dish, "ingredient_match": "ingredient_label"}]}})
                    await frame.get_by_text("Pear Tart", exact=True).click()
                    await frame.get_by_text("Ingredient label only").wait_for()
                    await frame.get_by_label("How many batches of Pear Tart", exact=True).fill("2")
                    check = frame.get_by_role("button", name="Check my bag for Pear Tart")
                    await check.click()
                    request_id, args = await dish_request(4, "plan_recipe_from_journal")
                    assert args == {**role, "slug": "pear-tart", "crafts": 2, "language": "eng"}
                    stock = {"role": role, "status": "need_more_ingredients", "batch_capacity": {"crafts_from_counted_stacks": 1},
                             "records_used": [{"item_id": "forage.7", "name": "Pear", "observed_at": observed,
                                               "source": "screenshot", "quantity": 3},
                                              {"item_id": "forage.8", "name": "Apple", "observed_at": observed,
                                               "source": "player_report", "quantity": 0}],
                             "slots": [{"label": "Fruit", "needed": 4, "use": {"forage.7": 3}, "unfilled": 1,
                                        "minimum_short_from_recorded_counts": 1}]}
                    apple = {"id": "forage.8", "name": "Apple"}
                    batch = {"recipe_id": "recipe.9", "crafts": 2, "requirements": [{"label": "Fruit", "alternatives": [pear, apple]}],
                             "recipe_journal": {"state": "discovered", "source": "player collection journal", "observed_at": observed},
                             "station": "Oven", "cookware_unlock": {
                                 "talk_to": "Mobai", "memo_query": "Try Out New Kitchen Appliances"},
                             "recipe_source": {"type": "neighbor", "neighbor": {"name": {"eng": "Vale"}}}}
                    await deliver(id=request_id, result={"structuredContent": {**batch,
                        "stock_comparison": {**stock, "role": {**role, "server": "other"}}}})
                    await frame.get_by_text("Couldn’t confirm the recipe", exact=False).wait_for()
                    assert "Use 3" not in await frame.locator("#card").inner_text()
                    await check.click()
                    request_id, _ = await dish_request(5, "plan_recipe_from_journal")
                    await deliver(id=request_id, result={"structuredContent": {**batch, "stock_comparison": {
                        **stock, "set_aside": {"forage.8": 1},
                        "reserve_checks": {"forage.8": {"requested": 1, "counted": 0, "shortfall": 1}}}}})
                    await frame.get_by_text("forage.8 · 0 counted · 1 short of 1 reserved.").wait_for()
                    await frame.get_by_text("Batches from these counts · 1").wait_for()
                    await frame.get_by_text("You recorded this recipe as discovered", exact=False).wait_for()
                    assert "Use 3 × Pear" in await frame.locator("#card").inner_text()
                    assert await frame.get_by_text("Use 3 × Pear · Backpack screenshot", exact=False).count() == 1
                    assert await frame.get_by_text("0 × Apple · Player count", exact=False).count() == 1
                    assert await frame.get_by_text("Short", exact=True).count() == 1
                    assert "1 more needed" in await frame.locator("#card").inner_text()
                    assert "Ingredient label only" not in await frame.locator("#card").inner_text()
                    await frame.get_by_role("button", name="Find gathering stops").click()
                    request_id, args = await dish_request(6, "plan_recipe_from_journal")
                    assert args == {**role, "slug": "pear-tart", "crafts": 2, "language": "eng", "find_stops": True}
                    gap = {"recipe": "pear-tart", "label": "Fruit", "unfilled": 1}
                    guide = {"status": "planned", "coverage": "Choose one option for each gap.",
                             "places": [{"name": "Orchard", "slots": [{**gap, "option_summary": "Pear or Apple"}]}],
                             "without_location": [{**gap, "option_summary": "Plum (Grow from seed)"}]}
                    updated = {**stock, "records_used": stock["records_used"][:1],
                               "future_counts": empty.structuredContent["future_counts"],
                               "slots": [{**stock["slots"][0], "minimum_short_from_recorded_counts": None,
                                                  "unrecorded_options": ["forage.8"]}],
                               "status": "check_unrecorded_counts"}
                    await deliver(id=request_id, result={"structuredContent": {**batch, "stock_comparison": updated,
                                                                                "gathering": guide}})
                    await frame.get_by_text("Orchard", exact=True).wait_for()
                    assert "forage.8" in await frame.locator(".recipe-evidence").inner_text()
                    await frame.get_by_text("1 unaccounted for · Check your bag", exact=True).wait_for()
                    assert await frame.locator(".recipe-evidence-list").get_by_text("Check", exact=True).count() == 1
                    assert await frame.get_by_text("0 × Apple", exact=False).count() == 0
                    assert "1 more needed" not in await frame.locator("#card").inner_text()
                    await frame.get_by_text("1 × Fruit — Pear or Apple", exact=True).wait_for()
                    await frame.get_by_text("1 × Fruit — Plum (Grow from seed)", exact=True).wait_for()
                    assert "undefined" not in await frame.locator("#card").inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    count_preview = frame.get_by_role("group", name="Give a count for this check")
                    await count_preview.get_by_label("Ingredient").select_option("forage.8")
                    await count_preview.get_by_label("Quantity").fill("1")
                    await count_preview.get_by_role("button", name="Check this count").click()
                    request_id, args = await dish_request(7, "plan_recipe_from_journal")
                    assert args == {**role, "slug": "pear-tart", "crafts": 2, "language": "eng",
                                    "counts_for_this_check": {"forage.8": 1}}
                    preview = {**updated, "status": "covered_by_recorded_counts",
                               "future_counts": [],
                               "records_used": [*updated["records_used"], {"item_id": "forage.8", "name": "Apple",
                                                "source": "this_check", "quantity": 1}],
                               "slots": [{**updated["slots"][0], "use": {"forage.7": 3, "forage.8": 1}, "unfilled": 0}]}
                    await deliver(id=request_id, result={"structuredContent": {**batch, "stock_comparison": preview}})
                    await frame.get_by_text("Use 1 × Apple · Your count for this check", exact=True).wait_for()
                    assert "forage.8" not in await frame.locator(".recipe-evidence").inner_text()
                    await count_preview.get_by_label("Quantity").fill("")
                    await count_preview.get_by_role("button", name="Check this count").click()
                    request_id, args = await dish_request(8, "plan_recipe_from_journal")
                    assert "counts_for_this_check" not in args
                    await deliver(id=request_id, result={"structuredContent": {**batch, "stock_comparison": updated}})
                    await frame.get_by_text("1 unaccounted for · Check your bag", exact=True).wait_for()
                    await page.evaluate("requests.splice(6)")
                    # A recipe asked directly in chat opens the answer, without the discovery menu.
                    recipe_args = {**role, "slug": "pear-tart", "crafts": 2, "language": "eng",
                                   "counts_for_this_check": {"forage.8": 1}}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": recipe_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {**batch,
                        "name": "Pear Tart", "stock_comparison": preview}})
                    await frame.get_by_role("heading", level=1, name="Your counts cover this batch.").wait_for()
                    assert not await frame.locator("#card").is_visible()
                    answer = frame.locator("#recipe-answer")
                    await answer.get_by_text("2 × Pear Tart", exact=True).wait_for()
                    await answer.get_by_text("You recorded this recipe as discovered", exact=False).wait_for()
                    await answer.get_by_text("Listed cookware · Oven", exact=True).wait_for()
                    await answer.get_by_text("Still need the Oven?", exact=False).wait_for()
                    assert await answer.get_by_text("Talk to Mobai during “Try Out New Kitchen Appliances.”", exact=False).count() == 1
                    await answer.get_by_text("Catalogue recipe source · Vale", exact=True).wait_for()
                    await answer.get_by_text("Use 1 × Apple · Your count for this check", exact=True).wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    assert await answer.locator("input,select").count() == 0
                    await answer.get_by_role("button", name="Use saved counts").click()
                    request_id, args = await dish_request(7, "plan_recipe_from_journal")
                    assert "counts_for_this_check" not in args
                    await deliver(id=request_id, result={"structuredContent": {**batch,
                        "name": "Pear Tart", "stock_comparison": updated}})
                    await answer.get_by_role("heading", name="Check your bag for the missing counts.").wait_for()
                    if recipe_preview:
                        await answer.screenshot(path=str(recipe_preview))
                    await answer.get_by_role("button", name="0 × Apple").click()
                    request_id, args = await dish_request(8, "plan_recipe_from_journal")
                    assert args["counts_for_this_check"] == {"forage.8": 0}
                    await deliver(id=request_id, result={"structuredContent": {"status": "unavailable"}})
                    await answer.get_by_text("The earlier comparison is still shown.", exact=False).wait_for()
                    await answer.get_by_role("button", name="Undo").click()
                    await answer.get_by_text("Use 1 × Apple · Your count for this check", exact=True).wait_for()
                    await page.evaluate("requests.splice(6)")
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {**batch,
                        "name": "Other planet", "stock_comparison": {**preview, "role": {**role, "server": "other"}}}})
                    await frame.get_by_text("Couldn’t confirm the recipe and counts.", exact=False).wait_for()
                    assert not await answer.is_visible()
                    await deliver(method="ui/notifications/tool-input", params={"arguments": role})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {**ideas, "menu": filtered,
                        "ingredient": {"item": pear}, "dishes": [{**dish, "ingredient_match": "ingredient_label"}]}})
                    await frame.get_by_text("Pear Tart", exact=True).click()
                    await frame.get_by_label("How many batches of Pear Tart", exact=True).fill("2")
                    await check.click()
                    request_id, _ = await dish_request(7, "plan_recipe_from_journal")
                    await deliver(id=request_id, result={"structuredContent": {**batch, "stock_comparison": stock}})
                    await frame.get_by_text("Batches from these counts · 1").wait_for()
                    await page.evaluate("requests.splice(6)")
                    await frame.get_by_role("button", name="Compare with my bag").click()
                    request_id, args = await dish_request(7, "find_dishes_from_my_bag")
                    assert args["limit"] == 6 and args["ingredient_id"] == pear["id"] and args["category"] == "Signature"
                    await deliver(id=request_id, result={"structuredContent": ideas})
                    await frame.get_by_text("Couldn’t confirm this menu.", exact=False).wait_for()
                    await frame.get_by_text("Batches from these counts · 1").wait_for()
                    await frame.get_by_label("How many batches of Pear Tart", exact=True).fill("1")
                    assert "Orchard" not in await frame.locator("#card").inner_text()
                    assert await page.evaluate("requests.length") == 7

                    # Keep the first pick while changing menus, then share a single stack across dishes.
                    add_tart = frame.get_by_role("button", name="Add Pear Tart to cooking list")
                    await add_tart.click()
                    await frame.get_by_label("How many batches of Pear Tart", exact=True).fill("2")
                    await add_tart.click()
                    selected = frame.locator(".cooking-list")
                    await selected.get_by_text("2 × Pear Tart", exact=True).wait_for()
                    assert await selected.get_by_role("button", name="Remove Pear Tart").count() == 1
                    await frame.get_by_role("button", name="Compare with my bag").click()
                    request_id, args = await dish_request(8, "find_dishes_from_my_bag")
                    toast = {"recipe_id": "recipe.12", "slug": "toast", "name": "Toast"}
                    await deliver(id=request_id, result={"structuredContent": {**ideas,
                        "menu": {**filtered, "compare_bag": True, "limit": 6}, "dishes": [toast]}})
                    await frame.get_by_text("Toast", exact=True).click()
                    await frame.get_by_role("button", name="Add Toast to cooking list").click()
                    shared = selected.get_by_role("button", name="Check one bag for all")
                    await shared.click()
                    request_id, args = await dish_request(9, "plan_crafting_session")
                    together = {**role, "language": "eng", "crafts_by_recipe": {"pear-tart": 2, "toast": 1}}
                    assert args == together
                    tart = {**batch, "name": "Pear Tart", "slug": "pear-tart",
                            "requirements": [{**batch["requirements"][0], "stock": stock["slots"][0]}]}
                    shared_stock = {**stock, "smaller_batches": [{"slug": "pear-tart", "crafts": 1}]}
                    split = {"status": "ok", "stock_comparison": shared_stock, "recipes": [tart, {**toast, "crafts": 1,
                        "requirements": [{"label": "Fruit", "alternatives": [pear], "stock": {
                            "needed": 1, "use": {}, "unfilled": 1, "minimum_short_from_recorded_counts": 0,
                            "swap_to_check": {"instruction": "Check for an Apple to free a Pear."}}}]}]}
                    await deliver(id=request_id, result={"structuredContent": {**split, "recipes": [tart, tart]}})
                    await selected.get_by_text("Couldn’t confirm the whole list", exact=False).wait_for()
                    await shared.click()
                    request_id, _ = await dish_request(10, "plan_crafting_session")
                    await deliver(id=request_id, result={"structuredContent": split})
                    await selected.get_by_text("1 still needed in this split", exact=True).wait_for()
                    await selected.get_by_text("Check for an Apple to free a Pear.", exact=True).wait_for()
                    assert await selected.get_by_text("Use 3 × Pear", exact=False).count() == 1
                    await selected.get_by_role("button", name="Find gathering stops").click()
                    request_id, args = await dish_request(11, "plan_crafting_session")
                    assert args == {**together, "find_stops": True}
                    await selected.get_by_text("Finding gathering stops…", exact=True).wait_for()
                    assert await selected.get_by_text("1 still needed in this split", exact=True).is_visible()
                    await deliver(id=request_id, result={"isError": True})
                    await selected.get_by_text("Couldn’t find gathering stops.", exact=False).wait_for()
                    assert await selected.get_by_text("1 still needed in this split", exact=True).is_visible()
                    await selected.get_by_role("button", name="Find gathering stops").click()
                    request_id, args = await dish_request(12, "plan_crafting_session")
                    assert args == {**together, "find_stops": True}
                    groceries = {"shop": "Sample store", "subtotal_dough": 14, "coverage": "Check prices in game.",
                                 "items": [{"name": "Pear", "quantity": 2, "unit_dough": 7, "subtotal_dough": 14}]}
                    shopping = {**guide, "shopping_estimate": groceries, "without_location": [
                        {**gap, "option_summary": "Pear from Sample store", "in_shopping_estimate": True}]}
                    await deliver(id=request_id, result={"structuredContent": {**split, "gathering": shopping}})
                    await selected.get_by_text("Sample store · 14 Dough estimate", exact=True).wait_for()
                    await selected.get_by_text("2 × Pear at 7 Dough each · 14 Dough", exact=True).wait_for()
                    assert "Pear from Sample store" not in await selected.inner_text()
                    await selected.get_by_text("Pear Tart · 1 × Fruit — Pear or Apple", exact=True).wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await selected.get_by_role("button", name="Try 1 × Pear Tart").click()
                    request_id, args = await dish_request(13, "plan_crafting_session")
                    assert args == {**together, "crafts_by_recipe": {"pear-tart": 1, "toast": 1}}
                    def portion(dish, count):
                        filled = {"needed": count, "use": {"forage.7": count}, "unfilled": 0}
                        return {**dish, "crafts": 1, "requirements": [
                            {"label": "Fruit", "alternatives": [pear], "stock": filled}]}
                    covered = {**stock, "status": "covered_by_recorded_counts"}
                    preview = {"status": "ok", "stock_comparison": covered, "recipes": [portion(tart, 2), portion(toast, 1)]}
                    await deliver(id=request_id, result={"structuredContent": preview})
                    await selected.get_by_text("Preview only", exact=False).wait_for()
                    await selected.get_by_text("Counted stacks cover this", exact=True).wait_for()
                    await selected.get_by_text("2 × Pear Tart", exact=True).wait_for()
                    await selected.get_by_role("button", name="Check original quantities").click()
                    request_id, args = await dish_request(14, "plan_crafting_session")
                    assert args == together
                    await deliver(id=request_id, result={"structuredContent": split})
                    await selected.get_by_role("button", name="Try 1 × Pear Tart").click()
                    request_id, args = await dish_request(15, "plan_crafting_session")
                    await deliver(id=request_id, result={"structuredContent": preview})
                    await selected.get_by_role("button", name="Use preview in cooking list").click()
                    await selected.get_by_text("1 × Pear Tart", exact=True).wait_for()
                    await shared.click()
                    request_id, updated = await dish_request(16, "plan_crafting_session")
                    assert updated == args == {**together, "crafts_by_recipe": {"pear-tart": 1, "toast": 1}}
                    await deliver(id=request_id, result={"structuredContent": preview})
                    await selected.get_by_text("Counted stacks cover this", exact=True).wait_for()
                    assert "Preview only" not in await selected.inner_text()
                    await selected.get_by_role("button", name="Remove Pear Tart").click()
                    assert "Orchard" not in await selected.inner_text()
                    assert "Counted stacks cover this" not in await selected.inner_text()
                    assert await page.evaluate("requests.length") == 16

                    # Check one extra toast against the same picnic from the standalone dish guide and the play card.
                    saved = {"picnic": {"pear-tart": 2, "toast": 1}}
                    picnic_book = Journal(Path(state) / "picnic" / "companion.sqlite3")
                    picnic_book.save_goal("picnic", "Breakfast by the pond", 3, None, False, crafts=saved["picnic"])
                    picnic_book.record_ingredient(**role, item_id=pear["id"], quantity=4, observed_at=datetime.now(UTC))

                    def picnic_recipe(slug, crafts, language, **_):
                        item = {"pear-tart": dish, "toast": toast}[slug]
                        return {**item, "status": "ok", "requirements": [
                            {"label": "Fruit", "quantity": crafts, "alternatives": [pear], "options_partial": False}]}

                    async def picnic_call(operation, arguments):
                        with patch.dict(os.environ, {"PETIT_STATE_DIR": str(picnic_book.path.parent)}), \
                                patch("petit_mcp.recipes.plan", side_effect=picnic_recipe):
                            return await operation(**arguments)

                    await selected.get_by_role("button", name="Include saved goals").click()
                    request_id, args = await dish_request(17, "list_goals")
                    assert not args
                    await deliver(id=request_id, result={"isError": True})
                    await selected.get_by_text("Couldn’t read saved recipes", exact=False).wait_for()
                    await selected.get_by_role("button", name="Include saved goals").click()
                    request_id, _ = await dish_request(18, "list_goals")
                    entry = picnic_book.list_goals()[0]
                    opened = {"source": "player journal", "query": None, "goals": [
                        entry, {**entry, "id": "finished", "done": True}, {**entry, "id": "later", "paused": True}]}
                    await deliver(id=request_id, result={"structuredContent": opened})
                    picnic = selected.get_by_role("checkbox", name="Breakfast by the pond")
                    await picnic.check()
                    await shared.click()
                    request_id, args = await dish_request(19, "plan_crafting_session")
                    assert args == {**role, "language": "eng", "goal_ids": ["picnic"], "crafts_by_recipe": {"toast": 1}}
                    toast_check = await picnic_call(plan_crafting_session, args)
                    await deliver(id=request_id, result={"structuredContent": toast_check})
                    await selected.get_by_text("1 saved · 1 extra", exact=True).wait_for()
                    await selected.get_by_text("Counted stacks cover this", exact=True).wait_for()
                    assert not await selected.get_by_text("Keep list and goals before selling").count()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    refresh = selected.get_by_role("button", name="Refresh saved goals")
                    await refresh.click()
                    request_id, _ = await dish_request(20, "list_goals")
                    await deliver(id=request_id, result={"structuredContent": opened})
                    await selected.get_by_text("Counted stacks cover this").wait_for(state="hidden")
                    assert await picnic.is_checked()
                    await refresh.click()
                    request_id, _ = await dish_request(21, "list_goals")
                    changed = {**opened, "goals": [{**entry, "crafts": {"toast": 4}}]}
                    await deliver(id=request_id, result={"structuredContent": changed})
                    await selected.get_by_text("A goal changed or closed.", exact=False).wait_for()
                    assert not await picnic.is_checked()
                    await shared.click()
                    request_id, args = await dish_request(22, "plan_crafting_session")
                    assert args == {**role, "language": "eng", "crafts_by_recipe": {"toast": 1}}
                    await deliver(id=request_id, result={"structuredContent": await picnic_call(plan_crafting_session, args)})
                    await selected.get_by_text("Counted stacks cover this", exact=True).wait_for()

                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {**ideas,
                        "menu": filtered, "ingredient": {"item": pear}, "next_offset": 8}})
                    await frame.get_by_role("button", name="Next dishes").click()
                    request_id, args = await dish_request(23, "plan_dish_discoveries")
                    assert args["offset"] == 8 and args["category"] == "Signature"
                    await deliver(id=request_id, result={"structuredContent": {**ideas,
                        "menu": {**filtered, "offset": 8}, "ingredient": {"item": pear}}})
                    await frame.get_by_text("Dish filters", exact=True).click()
                    tier = frame.get_by_label("Dish tier", exact=True)
                    assert await tier.input_value() == "Signature"
                    await tier.select_option("")
                    await frame.get_by_role("button", name="Apply filters").click()
                    request_id, args = await dish_request(24, "plan_dish_discoveries")
                    assert args["offset"] == 0 and "category" not in args
                    unfiltered = {key: value for key, value in filtered.items() if key != "category"}
                    await deliver(id=request_id, result={"structuredContent": {**ideas,
                        "menu": unfiltered, "ingredient": {"item": pear}}})
                    await frame.get_by_text("Pear Tart", exact=True).wait_for()

                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": ideas})
                    await frame.get_by_text("Discover a dish", exact=True).wait_for()
                    assert await selected.is_hidden()

                    # Check a dish from a visit, keeping the time budget out of the recipe request.
                    source = (await client.read_resource("ui://petit-planet/play-plan-v1.html")).contents[0].text
                    await page.evaluate("window.ready=false; window.requests=[]")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    visit = {"matching_planets": [role], "recommendations": [
                        {"category": "dishes", "action": "Look for Pear Tart."},
                        {"category": "dishes", "action": "Check the Dishes category."}]}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"minutes": 15}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": visit})
                    browse = frame.get_by_role("button", name="Browse dish ideas")
                    await browse.click()
                    request_id, args = await dish_request(1, "plan_dish_discoveries")
                    brief = {**menu, "limit": 4}
                    assert args == {**role, **{k: v for k, v in brief.items() if k != "compare_bag"}}
                    await deliver(id=request_id, result={"structuredContent": {**ideas, "menu": brief, "role": planets[0]}})
                    await frame.get_by_text("Couldn’t confirm the dishes", exact=False).wait_for()
                    await browse.click()
                    request_id, _ = await dish_request(2, "plan_dish_discoveries")
                    await deliver(id=request_id, result={"structuredContent": {**ideas, "menu": brief}})
                    await frame.get_by_text("Pear Tart", exact=True).click()
                    await frame.get_by_label("How many batches of Pear Tart", exact=True).fill("2")
                    await check.click()
                    request_id, args = await dish_request(3, "plan_recipe_from_journal")
                    assert args == {**role, "slug": "pear-tart", "language": "eng", "crafts": 2}
                    await deliver(id=request_id, result={"structuredContent": {**batch, "stock_comparison": stock}})
                    await frame.get_by_text("1 more needed", exact=True).wait_for()
                    await add_tart.click()
                    await selected.get_by_text("2 × Pear Tart", exact=True).wait_for()
                    assert await page.evaluate("requests.length") == 3
                    reserve = selected.get_by_role("button", name="Keep these before selling")
                    await reserve.click()
                    request_id, args = await dish_request(4, "what_should_i_do_next")
                    extra = {"pear-tart": 2}
                    assert args == {**role, "minutes": 15, "crafts_before_sale": extra}
                    proposed = {**visit, "session_plan": {"available_minutes": 15, "remaining_minutes": 5}}
                    await deliver(id=request_id, result={"structuredContent": proposed})
                    await frame.get_by_text("Couldn’t open that", exact=False).wait_for()
                    await selected.get_by_text("2 × Pear Tart", exact=True).wait_for()
                    await reserve.click()
                    request_id, _ = await dish_request(5, "what_should_i_do_next")
                    await deliver(id=request_id, result={"structuredContent": {**proposed, "crafts_before_sale": extra, "recorded_harvest": {
                        "role": role, "status": "check_recipe_before_sale",
                        "crafting_plan": {"recipes": [tart]}}}})
                    await page.wait_for_function("requests.length === 6")
                    assert await page.evaluate("requests[5].params.structuredContent.crafts_before_sale") == extra
                    await bag.get_by_text("Before selling · 2 × Pear Tart", exact=True).wait_for()
                    await bag.locator("summary").click()
                    assert await crafts.input_value() == "2"
                    await bag.get_by_role("button", name="Restore original crafts").click()
                    request_id, args = await dish_request(7, "what_should_i_do_next")
                    assert args == {**role, "minutes": 15, "crafts_before_sale": None}
                    await deliver(id=request_id, result={"structuredContent": proposed})
                    await page.wait_for_function("requests.length === 8")
                    assert await page.evaluate("requests[7].params.structuredContent.crafts_before_sale") is None
                    assert "Before selling" not in await bag.inner_text()
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {"minutes": 15}})
                    milestone = {"action": "Try Pear Tart.", "milestones": [{"track": "dishes"}],
                                 "dish_to_check": {**dish, "status": "candidate", "check": "Check the recipe unlock."}}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **visit, "recommendations": [milestone, *visit["recommendations"]]}})
                    await frame.get_by_text("Check the recipe unlock.", exact=True).wait_for()
                    assert await frame.get_by_text("Pear Tart", exact=True).count() == 1
                    assert await frame.locator("#card").get_by_text("Browse dish ideas").count() == 1
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **visit, "matching_planets": planets}})
                    await frame.get_by_text("Look for Pear Tart.", exact=True).wait_for()
                    assert not await browse.count()

                    # The temporary cooking list adds to saved batches, even when both use the same recipe.
                    await page.evaluate("window.requests=[]")
                    meal = {**proposed, "saved_goal_crafts": saved,
                            "other_open_goals": [{"goal_id": "picnic", "title": "Breakfast by the pond"}],
                            "recommendations": [milestone]}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": meal})
                    await frame.get_by_text("Check the recipe unlock.", exact=True).wait_for()
                    assert await frame.locator(".cooking-list").count() == 1
                    # The picnic still has a menu when the first move is unrelated to cooking.
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **meal, "recommendations": [{"action": "Water the garden."}]}})
                    await frame.locator("#saved-crafts").get_by_role("button", name="Browse dish ideas").click()
                    request_id, args = await dish_request(1, "plan_dish_discoveries")
                    assert args == {**role, **{k: v for k, v in brief.items() if k != "compare_bag"}}
                    await deliver(id=request_id, result={"structuredContent": {**ideas, "menu": brief}})
                    await frame.get_by_text("Pear Tart", exact=True).click()
                    await page.evaluate("window.requests=[]")
                    await frame.get_by_label("How many batches of Pear Tart", exact=True).fill("2")
                    await add_tart.click()
                    await selected.get_by_text("Include saved goals").click()
                    picnic = selected.get_by_role("checkbox", name="Breakfast by the pond")
                    await picnic.check()
                    assert not await reserve.is_visible()
                    await shared.click()
                    request_id, args = await dish_request(1, "plan_crafting_session")
                    assert args == {**role, "language": "eng", "goal_ids": ["picnic"], "crafts_by_recipe": extra}
                    trial = await picnic_call(plan_crafting_session, args)
                    await deliver(id=request_id, result={"structuredContent": {**trial, "crafts_by_goal": {}}})
                    await selected.get_by_text("Couldn’t confirm the saved batches", exact=False).wait_for()
                    await shared.click()
                    request_id, _ = await dish_request(2, "plan_crafting_session")
                    await deliver(id=request_id, result={"structuredContent": trial})
                    await selected.get_by_text("2 saved · 2 extra", exact=True).wait_for()
                    await selected.get_by_text("1 saved", exact=True).wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await selected.get_by_role("button", name="Try 1 extra × Pear Tart").click()
                    request_id, reduced = await dish_request(3, "plan_crafting_session")
                    assert reduced == {**args, "crafts_by_recipe": {"pear-tart": 1}}
                    smaller = await picnic_call(plan_crafting_session, reduced)
                    await deliver(id=request_id, result={"structuredContent": smaller})
                    await selected.get_by_text("Counted stacks cover this", exact=True).wait_for()
                    await selected.get_by_text("2 saved · 1 extra", exact=True).wait_for()
                    keep_both = selected.get_by_role("button", name="Keep list and goals before selling")
                    assert not await keep_both.count()
                    await selected.get_by_role("button", name="Use preview in cooking list").click()
                    await selected.get_by_text("1 × Pear Tart", exact=True).wait_for()
                    await shared.click()
                    request_id, applied = await dish_request(4, "plan_crafting_session")
                    assert applied == reduced
                    await deliver(id=request_id, result={"structuredContent": smaller})
                    await keep_both.click()
                    request_id, pack = await dish_request(5, "what_should_i_do_next")
                    assert pack == {**role, "minutes": 15, "crafts_by_goal": saved, "reserve_goal_ids": ["picnic"],
                                    "crafts_before_sale": {"pear-tart": 1}}
                    packed_picnic = await picnic_call(what_should_i_do_next, pack)
                    assert packed_picnic["recorded_harvest"]["recipe_reserve"]["quantities"] == {pear["id"]: 4}
                    await deliver(id=request_id, result={"structuredContent": packed_picnic})
                    await bag.get_by_role("button", name="Undo packing change").click()
                    request_id, undo = await dish_request(7, "what_should_i_do_next")
                    assert undo == {**role, "minutes": 15, "crafts_before_sale": None, "crafts_by_goal": None,
                                    "reserve_goal_ids": []}
                    restored_picnic = await picnic_call(what_should_i_do_next, undo)
                    assert restored_picnic["saved_goal_crafts"] == saved and not restored_picnic.get("recorded_harvest")
                    await deliver(id=request_id, result={"structuredContent": restored_picnic})
                    await page.wait_for_function("requests.length === 8")
                    assert not await bag.get_by_role("button", name="Undo packing change").count()

                    # A recount replaces one stack. If the read fails, never offer the old sale or repeat the write.
                    role = {"uid": "82", "server": "garden"}
                    initial = {"crop.1": 9, "crop.2": 4}
                    saved = await client.call_tool("record_bag_counts", {**role, "counts": initial})
                    assert not saved.isError
                    no_shop = {**role, "minutes": 17, "keep_in_bag": {}}
                    preview = await client.call_tool("what_should_i_do_next", no_shop)
                    unpriced = preview.structuredContent["recorded_harvest"]
                    assert unpriced["status"] == "needs_fresh_prices" and "sale" not in unpriced
                    await deliver(method="ui/notifications/tool-input", params={"arguments": no_shop})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": preview.structuredContent})
                    await bag.get_by_text("What to keep before selling").click()
                    assert "crop.1 · 9 counted · No confirmed price" in await bag.inner_text()
                    assert await bag.locator("li p").filter(has_text="Counted ").count() == 2
                    await bag.get_by_label("Stack to correct").select_option("crop.2")
                    assert await bag.get_by_role("spinbutton", name="Current bag count").is_editable()
                    options = {**role, "minutes": 17, "keep_in_bag": initial, "home_only": True}
                    visit = await client.call_tool("what_should_i_do_next", options)
                    assert visit.structuredContent["write_allowed"]
                    await page.evaluate("window.requests=[]")
                    count = bag.get_by_role("spinbutton", name="Current bag count")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": {**options, "server": "other"}})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": visit.structuredContent})
                    await bag.get_by_text("What to keep before selling").click()
                    assert not await count.count()
                    await deliver(method="ui/notifications/tool-input", params={"arguments": options})
                    for writable in (False, True):
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                            **visit.structuredContent, "write_allowed": writable}})
                        await bag.get_by_text("What to keep before selling").click()
                        assert await count.count() == int(writable)
                    picker = bag.get_by_label("Stack to correct")
                    await picker.select_option("crop.1")
                    await count.fill("6")
                    await picker.select_option("crop.2")
                    assert await count.input_value() == ""
                    await count.fill("0")
                    await bag.get_by_role("button", name="Save count and replan").click()
                    request_id, args = await dish_request(1, "record_bag_counts")
                    assert args == {**role, "counts": {"crop.2": 0}}
                    assert await count.is_disabled()
                    result = await client.call_tool("record_bag_counts", args)
                    assert result.structuredContent["recorded"] == ["crop.2"]
                    assert json.loads(result.content[0].text) == result.structuredContent
                    await deliver(id=request_id, result={"structuredContent": result.structuredContent})
                    request_id, args = await dish_request(2, "what_should_i_do_next")
                    assert args == options
                    assert not await frame.locator("#card").is_visible()
                    await deliver(id=request_id, error={"code": -32603, "message": "Fixture unavailable"})
                    await frame.get_by_text("Saved 0 × crop.2 in this planet’s bag.", exact=False).wait_for()
                    await frame.get_by_role("button", name="Recheck plan").click()
                    request_id, args = await dish_request(3, "what_should_i_do_next")
                    assert args == options
                    updated = await client.call_tool("what_should_i_do_next", args)
                    await deliver(id=request_id, result={"structuredContent": updated.structuredContent})
                    await frame.get_by_text("Saved 0 × crop.2 in this planet’s bag.", exact=True).wait_for()
                    await bag.get_by_text("What to keep before selling").click()
                    assert "4 short of your minimum of 4" in await bag.inner_text()
                    assert "keep 9 of 9 counted" in await bag.inner_text()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    counts = await client.call_tool("list_ingredient_counts", role)
                    rows = json.loads(counts.content[0].text)["counts"]
                    assert {r["item_id"]: r["quantity"] for r in rows} == {"crop.1": 9, "crop.2": 0}

                    # Save a loose idea now and change only its stopping point on a later visit.
                    await page.evaluate("window.requests=[]")
                    idea = frame.get_by_text("Keep an idea", exact=True)
                    for writable in (False, True):
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                            **updated.structuredContent, "write_allowed": writable}})
                        assert await idea.count() == int(writable)
                    await idea.click()
                    await frame.get_by_label("Idea title").fill(" Reading corner ")
                    await frame.get_by_label("My note (optional)").fill("Under the pear tree")
                    await frame.get_by_label("Where I left it (optional)").fill("Choose a lamp")
                    submit = frame.get_by_role("button", name="Save idea")
                    await submit.click()
                    request_id, args = await dish_request(1, "save_goal")
                    key = args["id"]
                    assert len(key) == 32 and args == {"id": key, "title": "Reading corner",
                                                       "note": "Under the pear tree", "bookmark": "Choose a lamp"}
                    assert await submit.is_disabled()
                    await deliver(id=request_id, result={"structuredContent": {"id": "other", "status": "saved"}})
                    await frame.get_by_text("Couldn’t confirm the save.", exact=False).wait_for()
                    await submit.click()
                    request_id, retry = await dish_request(2, "save_goal")
                    assert retry == args
                    saved = await client.call_tool("save_goal", retry)
                    await deliver(id=request_id, result={"structuredContent": saved.structuredContent})
                    request_id, args = await dish_request(3, "what_should_i_do_next")
                    assert args == options
                    visit = await client.call_tool("what_should_i_do_next", args)
                    await deliver(id=request_id, result={"structuredContent": visit.structuredContent})
                    await frame.get_by_text("Saved “Reading corner”.", exact=True).wait_for()
                    await page.wait_for_function("requests.length === 4")
                    await page.evaluate("window.requests=[]")
                    extra = {"minutes": 7, "priority": 5}
                    assert not (await client.call_tool("edit_goal", {"id": key, "changes": extra})).isError
                    search = await find_saved("lamp")
                    await search.get_by_text("Edit note and bookmark").click()
                    assert await search.get_by_label("My note", exact=True).input_value() == "Under the pear tree"
                    await search.get_by_role("button", name="Save changes").click()
                    await search.get_by_text("No changes to save.").wait_for()
                    assert await page.evaluate("requests.length") == 0
                    mark = search.get_by_label("Where I left it", exact=True)
                    assert await mark.input_value() == "Choose a lamp"
                    await mark.fill("Lamp placed. Find a cushion.")
                    await search.get_by_role("button", name="Save changes").click()
                    request_id, args = await dish_request(1, "edit_goal")
                    assert args == {"id": key, "changes": {"bookmark": "Lamp placed. Find a cushion."}}
                    edited = await client.call_tool("edit_goal", args)
                    await deliver(id=request_id, result={"structuredContent": edited.structuredContent})
                    request_id, args = await dish_request(2, "what_should_i_do_next")
                    assert args == options
                    await deliver(id=request_id, error={"code": -32603, "message": "Fixture unavailable"})
                    await frame.locator("#status").filter(has_text="Updated “Reading corner”. Couldn’t refresh").wait_for()
                    await frame.get_by_role("button", name="Recheck plan").click()
                    request_id, args = await dish_request(3, "what_should_i_do_next")
                    assert args == options
                    visit = await client.call_tool("what_should_i_do_next", args)
                    await deliver(id=request_id, result={"structuredContent": visit.structuredContent})
                    await frame.get_by_text("Updated “Reading corner”.", exact=True).wait_for()
                    match = await client.call_tool("list_goals", {"goal_id": key})
                    entry, = match.structuredContent["goals"]
                    assert entry["bookmark"] == "Lamp placed. Find a cushion."
                    assert entry["note"] == "Under the pear tree"
                    assert all(entry[field] == value for field, value in extra.items())
                    await page.wait_for_function("requests.length === 4")
                    await page.evaluate("window.requests=[]")
                    # Preserve a multiline bookmark from another client, including its original date.
                    multiline = {"bookmark": "Lamp placed.\r\nFind a cushion."}
                    assert not (await client.call_tool("edit_goal", {"id": key, "changes": multiline})).isError
                    match = await client.call_tool("list_goals", {"goal_id": key})
                    entry, = match.structuredContent["goals"]
                    assert entry["bookmark"] == multiline["bookmark"]
                    search = await find_saved("cushion")
                    await search.get_by_text("Edit note and bookmark").click()
                    await search.get_by_label("My note", exact=True).fill("")
                    await search.get_by_role("button", name="Save changes").click()
                    request_id, args = await dish_request(1, "edit_goal")
                    assert args == {"id": key, "changes": {"note": None}}
                    edited = await client.call_tool("edit_goal", args)
                    await deliver(id=request_id, result={"structuredContent": edited.structuredContent})
                    request_id, args = await dish_request(2, "what_should_i_do_next")
                    visit = await client.call_tool("what_should_i_do_next", args)
                    await deliver(id=request_id, result={"structuredContent": visit.structuredContent})
                    await frame.get_by_text("Updated “Reading corner”.", exact=True).wait_for()
                    match = await client.call_tool("list_goals", {"goal_id": key})
                    after, = match.structuredContent["goals"]
                    assert after == {k: v for k, v in entry.items() if k != "note"}

                    # The first move is an older card. Open the exact current entry before editing it.
                    await page.wait_for_function("requests.length === 3")
                    await page.evaluate("window.requests=[]")
                    short = {**options, "first_goal_id": key, "visit_estimates": {key: 3}}
                    visit = await client.call_tool("what_should_i_do_next", short)
                    await deliver(method="ui/notifications/tool-input", params={"arguments": short})
                    shortcut = frame.get_by_role("button", name="Note or bookmark · Reading corner", exact=True)
                    for writable in (False, True):
                        await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                            **visit.structuredContent, "write_allowed": writable}})
                        assert await shortcut.count() == int(writable)
                    for number, (goals, message) in enumerate([
                        ([{"id": "other", "title": "Reading corner"}], "Couldn’t confirm this goal."),
                        ([], "This goal is no longer saved."),
                    ], 1):
                        await shortcut.click()
                        request_id, args = await dish_request(number, "list_goals")
                        assert args == {"goal_id": key}
                        await deliver(id=request_id, result={"structuredContent": {"source": "player journal", "goals": goals}})
                        await frame.get_by_text(message, exact=False).wait_for()
                        assert not await frame.get_by_role("button", name="Save changes").count()
                    changes = {"title": "Orchard nook", "bookmark": "Cushion placed", "note": "Soft light"}
                    assert not (await client.call_tool("edit_goal", {"id": key, "changes": changes})).isError
                    await shortcut.click()
                    request_id, args = await dish_request(3, "list_goals")
                    assert args == {"goal_id": key}
                    current = await client.call_tool("list_goals", args)
                    await deliver(id=request_id, result={"structuredContent": current.structuredContent})
                    await frame.get_by_text("Edit note and bookmark · Orchard nook", exact=True).wait_for()
                    mark = frame.get_by_label("Where I left it", exact=True)
                    assert await mark.input_value() == "Cushion placed"
                    await mark.fill("Find a rug")
                    await frame.get_by_role("button", name="Save changes").click()
                    request_id, args = await dish_request(4, "edit_goal")
                    assert args == {"id": key, "changes": {"bookmark": "Find a rug"}}
                    edited = await client.call_tool("edit_goal", args)
                    await deliver(id=request_id, result={"structuredContent": edited.structuredContent})
                    request_id, args = await dish_request(5, "what_should_i_do_next")
                    assert args == short
                    visit = await client.call_tool("what_should_i_do_next", args)
                    await deliver(id=request_id, result={"structuredContent": visit.structuredContent})
                    await frame.get_by_text("Updated “Orchard nook”.", exact=True).wait_for()
                    for text in ("Orchard nook", "Find a rug", "Soft light"):
                        await frame.locator("#first").get_by_text(text, exact=True).wait_for()
                    match = await client.call_tool("list_goals", {"goal_id": key})
                    assert match.structuredContent["goals"][0]["minutes"] == 7

                    # The time spent is a suggestion. The finish writes once even if replanning fails.
                    await page.wait_for_function("requests.length === 6")
                    await page.evaluate("window.requests=[]")
                    finish = frame.get_by_role("button", name="Finish goal · Orchard nook")
                    await finish.click()
                    request_id, args = await dish_request(1, "list_goals")
                    assert args == {"goal_id": key}
                    await deliver(id=request_id, result={"structuredContent": match.structuredContent})
                    remaining = frame.get_by_label("Minutes left after this goal")
                    assert await remaining.input_value() == "14"
                    await remaining.fill("9")
                    await frame.get_by_role("button", name="Mark finished").click()
                    request_id, args = await dish_request(2, "edit_goal")
                    assert args == {"id": key, "changes": {"done": True}}
                    done = await client.call_tool("edit_goal", args)
                    height = await frame.locator("main").evaluate("(surface) => surface.getBoundingClientRect().height")
                    await deliver(id=request_id, result={"structuredContent": done.structuredContent})
                    request_id, args = await dish_request(3, "what_should_i_do_next")
                    assert args == {**options, "first_goal_id": None, "visit_estimates": {}, "minutes": 9}
                    assert await frame.locator("#card").is_hidden()
                    assert await frame.locator("main").evaluate("(surface) => surface.getBoundingClientRect().height") >= height
                    await deliver(id=request_id, result={"isError": True})
                    await frame.get_by_text("Couldn’t refresh the plan.", exact=False).wait_for()
                    assert await frame.locator("#card").is_hidden()
                    assert await frame.locator("main").evaluate("(surface) => surface.getBoundingClientRect().height") < height
                    await frame.get_by_role("button", name="Recheck plan").click()
                    request_id, retry = await dish_request(4, "what_should_i_do_next")
                    assert retry == args
                    next_visit = await client.call_tool("what_should_i_do_next", retry)
                    assert all(row.get("goal_id") != key for row in next_visit.structuredContent["recommendations"])
                    await deliver(id=request_id, result={"structuredContent": next_visit.structuredContent})
                    await page.wait_for_function("requests.length === 5")
                    assert await page.evaluate("requests[4].params.structuredContent.goal_update") == {"id": key, "done": True}
                    await frame.get_by_role("button", name="Undo finish").click()
                    request_id, args = await dish_request(6, "edit_goal")
                    assert args == {"id": key, "changes": {"done": False}}
                    reopened = await client.call_tool("edit_goal", args)
                    await deliver(id=request_id, result={"structuredContent": reopened.structuredContent})
                    request_id, args = await dish_request(7, "what_should_i_do_next")
                    assert args == short
                    restored = await client.call_tool("what_should_i_do_next", args)
                    await deliver(id=request_id, result={"structuredContent": restored.structuredContent})
                    await frame.get_by_text("Reopened “Orchard nook”.", exact=True).wait_for()
                    await frame.locator("#first").get_by_text("Find a rug", exact=True).wait_for()
                    assert (await client.call_tool("list_goals", {"goal_id": key})).structuredContent == match.structuredContent

                    # Ending a visit must not fall through to an untimed plan.
                    await page.wait_for_function("requests.length === 8")
                    assert await page.evaluate("requests[7].params.structuredContent.goal_update") == {"id": key, "done": False}
                    await page.evaluate("window.requests=[]")
                    await finish.click()
                    request_id, args = await dish_request(1, "list_goals")
                    await deliver(id=request_id, result={"structuredContent": match.structuredContent})
                    await remaining.fill("0")
                    await frame.get_by_role("button", name="Mark finished").click()
                    request_id, args = await dish_request(2, "edit_goal")
                    done = await client.call_tool("edit_goal", args)
                    await deliver(id=request_id, result={"structuredContent": done.structuredContent})
                    more = frame.get_by_label("Visit complete. More minutes to play?")
                    await more.fill("6")
                    assert await frame.locator("#card").is_hidden()
                    assert await page.evaluate("requests.length") == 2
                    await frame.get_by_role("button", name="Continue visit").click()
                    request_id, args = await dish_request(3, "what_should_i_do_next")
                    assert args == {**retry, "minutes": 6}
                    continued = await client.call_tool("what_should_i_do_next", args)
                    await deliver(id=request_id, result={"structuredContent": continued.structuredContent})
                    await frame.locator("#card").wait_for()
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                    await frame.get_by_role("button", name="Undo finish").click()
                    request_id, args = await dish_request(5, "edit_goal")
                    assert args == {"id": key, "changes": {"done": False}}
                    reopened = await client.call_tool("edit_goal", args)
                    await deliver(id=request_id, result={"structuredContent": reopened.structuredContent})
                    request_id, args = await dish_request(6, "what_should_i_do_next")
                    assert args == short
                    await deliver(id=request_id, result={"structuredContent": restored.structuredContent})
                    await frame.get_by_text("Reopened “Orchard nook”.", exact=True).wait_for()

                    # The order switch must reach both the replanner and the chat.
                    await page.evaluate("requests.length = 0")
                    role = {"uid": "42", "server": "garden"}
                    options = {**role, "visits_since": "2026-03-01T00:00:00Z"}
                    route = {"since": options["visits_since"], "candidate_source": "sample roster",
                             "birthdays": [], "remaining": ["Rue", "Vale"], "reported": [], "favor_levels": {"Vale": 0}}
                    sample = {"matching_planets": [role], "recommendations": [{"action": "Visit Rue."}], "neighbor_round": route}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": options})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": sample})
                    panel = frame.locator("#round")
                    await panel.locator("summary").click()
                    await panel.get_by_role("button", name="Lowest favor first").click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"]["arguments"] == {**options, "lowest_favor_first": True}
                    await deliver(id=request["id"], result={"structuredContent": {
                        **sample, "recommendations": [{"action": "Visit Vale."}],
                        "neighbor_round": {**route, "remaining": ["Vale", "Rue"], "lowest_favor_first": True}}})
                    await page.wait_for_function("requests.length === 2")
                    assert await page.evaluate("requests[1].params.structuredContent.lowest_favor_first")
                    await panel.get_by_role("button", name="Use visit history").wait_for()
                    assert await panel.locator("li").all_text_contents() == ["Vale · Favor 0", "Rue · Favor unknown"]

                    await page.evaluate("requests.length = 0")
                    ready_args = {"minutes": 15}
                    open_until = await page.evaluate("Math.floor(Date.now() / 1000) + 60")
                    open_visit = {"recommendations": [{"action": "Check the orchard."}],
                                  "market_refresh_available": True, "home_crop_period": {
                                      "observed_at": "2026-03-01T08:00:00Z",
                                      "period_ends_unix": open_until, "period_expired": False}}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": ready_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": open_visit})
                    await frame.get_by_text("Check the orchard.", exact=True).wait_for()
                    assert not await frame.get_by_role("button", name="Refresh market", exact=True).count()
                    await page.clock.fast_forward(60_000)
                    await frame.locator("#first").get_by_text("Home crop bids have expired.", exact=False).wait_for(timeout=3000)
                    assert await page.evaluate("requests.length") == 0
                    await frame.locator("#first").get_by_role("button", name="Refresh market", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    refresh_request = await page.evaluate("requests[0]")
                    assert refresh_request["params"] == {"name": "refresh_player_data", "arguments": {"source": "market"}}
                    await deliver(id=refresh_request["id"], result={"structuredContent": {
                        "source": "market", "status": "sign_in_required", "action": "Sign in again on the collector."}})
                    await frame.locator("#first").get_by_text("Sign in again on the collector.", exact=True).wait_for()
                    await page.evaluate("requests.length = 0")
                    expired_visit = {**open_visit, "home_crop_period": {
                        **open_visit["home_crop_period"], "period_expired": True}}
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": expired_visit})
                    await frame.locator("#first").get_by_role("button", name="Refresh market", exact=True).wait_for()
                    assert await page.evaluate("requests.length") == 0
                    await frame.locator("#first").get_by_role("button", name="Refresh market", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    await deliver(id=request["id"], result={"structuredContent": {
                        "source": "market", "status": "refresh_unconfirmed", "updated": [],
                        "action": "No complete new market reading was confirmed."}})
                    await frame.get_by_text("No complete new market reading was confirmed.", exact=True).wait_for()
                    assert not await frame.get_by_role("button", name="Check for new readings").is_visible()
                    await page.evaluate("requests.length = 0")

                    sale_args = {"minutes": 15, "harvest": [{"crop": "41", "quantity": 8}],
                                 "target_dough": 40, "home_only": True}
                    answer = await client.call_tool("what_should_i_do_next", sale_args)
                    assert not answer.isError
                    plan = {**answer.structuredContent, "market_refresh_available": True}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": sale_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": plan})
                    refresh = frame.get_by_role("button", name="Refresh market", exact=True)
                    await refresh.click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"] == {"name": "refresh_player_data", "arguments": {"source": "market"}}
                    before = "2026-03-01T08:00:00Z"
                    await deliver(id=request["id"], result={"structuredContent": {
                        "source": "market", "status": "regular_chrome_sign_in_required", "action": "Sign in again on the collector.",
                        "finished_at": before, "observed_at": {"shop": before}}})
                    await frame.get_by_text("Sign in again on the collector.", exact=True).wait_for()
                    assert await page.evaluate("requests.length") == 1
                    check = frame.get_by_role("button", name="Check for new readings")
                    await check.click()
                    await page.wait_for_function("requests.length === 2")
                    request = await page.evaluate("requests[1]")
                    assert request["params"] == {"name": "get_connection_status", "arguments": {}}
                    await deliver(id=request["id"], result={"structuredContent": {
                        "market_views": {"shop": {"observed_at": before}}}})
                    await frame.get_by_text("No newer reading yet. Sign in again on the collector.", exact=True).wait_for()
                    await page.evaluate("requests.splice(1)")
                    await refresh.click()
                    await page.wait_for_function("requests.length === 2")
                    request = await page.evaluate("requests[1]")
                    await deliver(id=request["id"], result={"structuredContent": {
                        "source": "market", "status": "refresh_unconfirmed", "observed_at": {"shop": before},
                        "previous_attempt_at": before}})
                    await frame.get_by_text("The collector may still be working.", exact=False).wait_for()
                    await check.click()
                    await page.wait_for_function("requests.length === 3")
                    request = await page.evaluate("requests[2]")
                    assert request["params"] == {"name": "get_connection_status", "arguments": {}}
                    existing = {"finished_at": before, "status": "sign_in_required", "action": "Old sign-in failure."}
                    status = {"market_views": {"shop": {"observed_at": before}},
                              "collector_refresh": {"market": existing}}
                    await deliver(id=request["id"], result={"structuredContent": status})
                    await frame.get_by_text("No newer reading yet.", exact=False).wait_for()
                    await check.click()
                    await page.wait_for_function("requests.length === 4")
                    request = await page.evaluate("requests[3]")
                    assert request["params"]["name"] == "get_connection_status"
                    after = "2026-03-01T08:01:00Z"
                    status["local_refresh"] = {"market": {
                        "finished_at": after, "status": "regular_chrome_sign_in_required", "action": "Sign in again on the collector."}}
                    await deliver(id=request["id"], result={"structuredContent": status})
                    await frame.get_by_text("Sign in again on the collector.", exact=True).wait_for()
                    await check.click()
                    await page.wait_for_function("requests.length === 5")
                    request = await page.evaluate("requests[4]")
                    assert request["params"]["name"] == "get_connection_status"
                    await deliver(id=request["id"], result={"structuredContent": {"market_views": {
                        "shop": {"observed_at": after},
                        "crop_list": {"observed_at": after, "same_visit_as_shop": True},
                        "seed_list": {"observed_at": after, "same_visit_as_shop": True},
                    }}})
                    await page.wait_for_function("requests.length === 6")
                    replan = await page.evaluate("requests[5]")
                    assert replan["params"] == {"name": "what_should_i_do_next", "arguments": sale_args}
                    await deliver(id=replan["id"], result={"structuredContent": plan})
                    await frame.get_by_text("Market refreshed.", exact=True).wait_for()
                    await check.wait_for(state="hidden")
                    await page.wait_for_function("requests[6]?.method === 'ui/update-model-context'")
                    assert await page.evaluate("requests.filter(r => r.params?.name === 'refresh_player_data').length") == 2

                    await page.evaluate("requests.length = 0")
                    await refresh.click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    await deliver(id=request["id"], result={"structuredContent": {
                        "source": "market", "status": "refresh_unconfirmed", "finished_at": after,
                        "observed_at": {"shop": before}}})
                    finished_message = "The collector finished. No newer reading is available here yet."
                    await frame.get_by_text(finished_message, exact=True).wait_for()
                    await check.click()
                    await page.wait_for_function("requests.length === 2")
                    request = await page.evaluate("requests[1]")
                    assert request["params"] == {"name": "get_connection_status", "arguments": {}}
                    await deliver(id=request["id"], result={"structuredContent": {
                        "market_views": {"shop": {"observed_at": before}},
                        "collector_refresh": {"market": {"status": "refreshed", "finished_at": after}}}})
                    await frame.get_by_text(finished_message, exact=True).wait_for()
                    assert await page.evaluate("requests.length") == 2

                    await page.evaluate("requests.length = 0")
                    await refresh.click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    await deliver(id=request["id"], result={"structuredContent": {
                        "source": "market", "status": "partial", "updated": ["shop", "crop_list"],
                        "missing_boards": ["seed_list"]}})
                    await page.wait_for_function("requests.length === 2")
                    replan = await page.evaluate("requests[1]")
                    assert replan["params"] == {"name": "what_should_i_do_next", "arguments": sale_args}
                    await deliver(id=replan["id"], result={"structuredContent": plan})
                    await frame.get_by_text("Shop refreshed. No new seed board was confirmed.", exact=True).wait_for()

                    await page.evaluate("requests.length = 0")
                    card_args = {**sale_args, **role}
                    card_plan = {**plan, "matching_planets": [role], "planet_card_refresh_available": True}
                    await deliver(method="ui/notifications/tool-input", params={"arguments": card_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": card_plan})
                    await frame.get_by_role("button", name="Refresh Planet Card", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    assert request["params"] == {"name": "refresh_player_data", "arguments": {"source": "planet_card"}}
                    await deliver(id=request["id"], result={"structuredContent": {
                        "source": "planet_card", "status": "refreshed", "updated": ["hill/89"]}})
                    await page.wait_for_function("requests.length === 2")
                    replan = await page.evaluate("requests[1]")
                    assert replan["params"] == {"name": "what_should_i_do_next", "arguments": card_args}
                    await deliver(id=replan["id"], result={"structuredContent": card_plan})
                    await frame.get_by_text("Another Planet Card refreshed. No new reading was confirmed for this planet.",
                                            exact=True).wait_for()
                    await page.wait_for_function("requests[2]?.method === 'ui/update-model-context'")

                    await page.evaluate("requests.length = 0")
                    await frame.get_by_role("button", name="Refresh Planet Card", exact=True).click()
                    await page.wait_for_function("requests.length === 1")
                    request = await page.evaluate("requests[0]")
                    await deliver(id=request["id"], result={"structuredContent": {
                        "source": "planet_card", "status": "refresh_unconfirmed", "observed_at": {"garden/42": before},
                        "previous_attempt_at": None}})
                    await check.click()
                    await page.wait_for_function("requests.length === 2")
                    request = await page.evaluate("requests[1]")
                    assert request["params"]["name"] == "get_connection_status"
                    await deliver(id=request["id"], result={"structuredContent": {
                        "planet_cards": [
                            {**role, "snapshot_observed_at": after, "complete_planet_card_at": before},
                            {"server": "hill", "uid": "89", "complete_planet_card_at": after},
                        ],
                        "collector_refresh": {"planet_card": {"finished_at": after, "status": "refreshed"}},
                    }})
                    await frame.get_by_text("The collector finished. No newer reading is available here yet.",
                                            exact=True).wait_for()
                    await check.click()
                    await page.wait_for_function("requests.length === 3")
                    request = await page.evaluate("requests[2]")
                    await deliver(id=request["id"], result={"structuredContent": {"planet_cards": [
                        {**role, "complete_planet_card_at": after},
                    ]}})
                    await page.wait_for_function("requests.length === 4")
                    replan = await page.evaluate("requests[3]")
                    assert replan["params"] == {"name": "what_should_i_do_next", "arguments": card_args}
                    await deliver(id=replan["id"], result={"structuredContent": card_plan})
                    await frame.get_by_text("Planet Card refreshed.", exact=True).wait_for()

                    screenshot_report = {"source": "screenshot", "observed_at": "2026-03-03T08:00:00Z",
                                         "tasks": [{"board": "footprints", "title": "Wheel"}]}
                    screenshot = daily_tasks.Checklist(**screenshot_report)
                    with patch("petit_mcp.catalogue.fetch", side_effect=[
                            {"status": "ok", "data": table}, {"status": "source_unavailable"}]):
                        with_guide = await daily_tasks.plan(screenshot, "eng")
                        without_guide = await daily_tasks.plan(screenshot, "eng")
                    arguments = {"checklist": screenshot_report}
                    next_move = [{"action": "Check the orchard."}]
                    await deliver(method="ui/notifications/tool-input", params={"arguments": arguments})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": next_move, "daily_plan": with_guide}})
                    details = frame.locator("#checklist details")
                    await details.locator("summary").wait_for()
                    if not await details.evaluate("details => details.open"):
                        await details.locator("summary").click()
                    await details.get_by_text("Status unknown on Footprints.", exact=True).wait_for()
                    assert await details.get_by_text("No matching objective", exact=False).count() == 0
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": next_move, "daily_plan": without_guide}})
                    await details.get_by_text("Status unknown · Wheel", exact=False).wait_for()
                    source_label = details.get_by_text("Screenshot ·", exact=False)
                    assert "2026" in await source_label.inner_text()
                    assert "Check the current counters" in await source_label.inner_text()
                    await page.evaluate("requests.length = 0")
                    await details.get_by_role("button", name="Confirm open · Footprints · Wheel").click()
                    await page.wait_for_function("requests.length === 1")
                    updated = await page.evaluate("requests[0].params.arguments.checklist")
                    confirmation = await page.evaluate("new Date().getTime()")
                    confirmed_at = datetime.fromisoformat(updated["tasks"][0].pop("confirmed_at"))
                    assert abs(confirmed_at.timestamp() * 1000 - confirmation) < 5000
                    assert updated == {**screenshot_report, "tasks": [{**screenshot_report["tasks"][0], "done": False}]}

                    await deliver(method="ui/notifications/tool-input", params={"arguments": arguments})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        "recommendations": next_move, "daily_plan": with_guide}})
                    await frame.get_by_text("Find tasks for this visit").click()
                    await frame.get_by_text("Add a task by name").click()
                    form = frame.locator("#task-entry")
                    await form.get_by_label("Board", exact=True).select_option("footprints")
                    await form.get_by_label("Task title in game").fill("Garden")
                    await page.evaluate("requests.length = 0")
                    await form.get_by_role("button", name="Add this task").click()
                    await page.wait_for_function("requests.length === 1")
                    updated = await page.evaluate("requests[0].params.arguments.checklist")
                    added_at = datetime.fromisoformat(updated["tasks"][-1].pop("confirmed_at"))
                    assert abs(added_at.timestamp() * 1000 - await page.evaluate("Date.now()")) < 5000
                    assert updated == {**screenshot_report, "tasks": [
                        *screenshot_report["tasks"], {"board": "footprints", "title": "Garden", "done": False}]}

                    # A saved screenshot counter should survive the card and the next tool call.
                    await page.clock.set_fixed_time(datetime.now(UTC))
                    planet = {"uid": "42", "server": "garden"}
                    saved_report = {**screenshot_report, "skip_guide": True, "tasks": [
                        {"board": "footprints", "title": "Wheel", "done": False},
                        {"board": "footprints", "title": "Pond"}]}
                    existing = await client.call_tool("get_saved_task_checklist", {"planet": planet})
                    assert not existing.isError, existing.content
                    revision = existing.structuredContent["board"]["revision"]
                    stored = await client.call_tool("save_task_checklist", {
                        "planet": planet, "checklist": saved_report, "expected_revision": revision})
                    assert not stored.isError, stored.content
                    args = {**planet, "minutes": 15}
                    read = await client.call_tool("what_should_i_do_next", args)
                    assert not read.isError, read.content
                    await deliver(method="ui/notifications/tool-input", params={"arguments": args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **read.structuredContent, "write_allowed": False}})
                    await details.locator("summary").wait_for()
                    if not await details.evaluate("details => details.open"):
                        await details.locator("summary").click()
                    await details.get_by_text("Status unknown · Pond", exact=False).wait_for()
                    assert await details.get_by_role("button", name="Confirm open · Footprints · Wheel").count() == 0
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": read.structuredContent})
                    await details.get_by_text("Changes update your saved checklist.", exact=False).wait_for()
                    await page.evaluate("requests.length = 0")
                    await details.get_by_role("button", name="Confirm open · Footprints · Wheel").click()
                    await page.wait_for_function("requests.length === 1")
                    call = await page.evaluate("requests.shift()")
                    assert call["params"]["name"] == "save_task_checklist"
                    assert call["params"]["arguments"]["expected_revision"] == stored.structuredContent["board"]["revision"]
                    updated = await client.call_tool("save_task_checklist", call["params"]["arguments"])
                    assert not updated.isError, updated.content
                    await deliver(id=call["id"], result={"structuredContent": updated.structuredContent})
                    await answer_tool("what_should_i_do_next", {**args, "checklist": None, "use_saved_checklist": True})
                    await details.get_by_text("Open · Wheel", exact=False).wait_for()
                    await details.get_by_text("Status unknown · Pond", exact=False).wait_for()
                    saved_again = await client.call_tool("get_saved_task_checklist", {"planet": planet})
                    assert saved_again.structuredContent["board"] == updated.structuredContent["board"]
                    assert saved_again.structuredContent["board"]["checklist"]["observed_at"] == saved_report["observed_at"]

                    # The card can save a draft as the first record for an explicitly selected planet.
                    new_planet = {"uid": "77", "server": "garden"}
                    draft = {**screenshot_report, "skip_guide": True}
                    first_args = {**new_planet, "checklist": draft, "use_saved_checklist": False}
                    first_plan = await client.call_tool("what_should_i_do_next", first_args)
                    assert not first_plan.isError, first_plan.content
                    assert first_plan.structuredContent["matching_planets"] == []
                    await page.evaluate("requests.length = 0")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": first_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": {
                        **first_plan.structuredContent, "write_allowed": False}})
                    await details.get_by_text("Status unknown · Wheel", exact=False).wait_for()
                    save = details.get_by_role("button", name="Save checklist for 77 · garden")
                    assert await save.count() == 0
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": first_plan.structuredContent})
                    await save.click()
                    await answer_tool("save_task_checklist", {"planet": new_planet, "checklist": draft})
                    await answer_tool("what_should_i_do_next", {**new_planet, "checklist": None, "use_saved_checklist": True})
                    await frame.get_by_text("Checklist saved for future visits.", exact=True).wait_for()
                    await details.get_by_text("Status unknown · Wheel", exact=False).wait_for()
                    first_board = (await client.call_tool("get_saved_task_checklist", {"planet": new_planet})).structuredContent["board"]
                    assert first_board["checklist"]["observed_at"] == draft["observed_at"]
                    assert first_board["checklist"]["tasks"] == draft["tasks"]

                    # A different conversation can save the board while the visit draft is open.
                    other_planet = {"uid": "78", "server": "garden"}
                    other_args = {**other_planet, "checklist": draft}
                    other_plan = await client.call_tool("what_should_i_do_next", other_args)
                    assert not other_plan.isError, other_plan.content
                    await page.evaluate("requests.length = 0")
                    await deliver(method="ui/notifications/tool-input", params={"arguments": other_args})
                    await deliver(method="ui/notifications/tool-result", params={"structuredContent": other_plan.structuredContent})
                    already = {**draft, "tasks": [{"board": "footprints", "title": "Pond", "done": True}]}
                    earlier = await client.call_tool("save_task_checklist", {"planet": other_planet, "checklist": already})
                    assert not earlier.isError, earlier.content
                    await details.get_by_role("button", name="Save checklist for 78 · garden").click()
                    await page.wait_for_function("requests.length === 1")
                    attempt = await page.evaluate("requests.shift()")
                    assert attempt["params"] == {"name": "save_task_checklist", "arguments": {
                        "planet": other_planet, "checklist": draft}}
                    denied = await client.call_tool("save_task_checklist", attempt["params"]["arguments"])
                    assert denied.isError, denied.content
                    await deliver(id=attempt["id"], result=denied.model_dump(mode="json", by_alias=True, exclude_none=True))
                    await answer_tool("get_saved_task_checklist", {"planet": other_planet})
                    await details.get_by_text("A checklist is already saved.", exact=False).wait_for()
                    await details.get_by_text("Status unknown · Wheel", exact=False).wait_for()
                    await details.get_by_role("button", name="Open saved checklist").click()
                    await answer_tool("what_should_i_do_next", {**other_planet, "checklist": None, "use_saved_checklist": True})
                    await details.get_by_text("Pond", exact=False).first.wait_for()
                    unchanged = await client.call_tool("get_saved_task_checklist", {"planet": other_planet})
                    assert unchanged.structuredContent["board"] == earlier.structuredContent["board"]
                finally:
                    await context.close()


async def setup_browser_specimen(preview: Path | None = None):
    from playwright.async_api import async_playwright

    stamp = "2026-03-01T10:00:00Z"
    requirements = [gathering.SetupRequirement(name=name, quantity=quantity) for name, quantity in
                    [("Garden Bench", 2), ("Planter", 1), ("Flower Plant", 4), ("Lantern", 2), ("Reeds", 3)]]
    index = [{"id": "furniture.1", "name": "Garden Bench"}, {"id": "furniture.2", "name": "Planter"},
             {"id": "furniture.3", "name": "Lantern"}, {"id": "furniture.4", "name": "Lantern"},
             {"id": "forage.5", "name": "Reeds"}, {"id": "furniture.6", "name": "Bluebell pot"}]
    records = [{"item_id": item, "quantity": quantity, "observed_at": stamp} for item, quantity in
               [("furniture.1", 1), ("furniture.2", 2), ("forage.5", 5), ("furniture.4", 2), ("furniture.6", 4)]]
    place = {"id": "planetoid.fixture", "kind": "planetoid"}
    entities = [{"id": "furniture.1", "name": "Garden Bench", "locations": [place], "extra": [
                    {"label": {"eng": "Obtained from"}, "value": {"eng": "Redeemed at Giftarium"}},
                    {"label": {"eng": "How to get"}, "value": {"eng": "Glenn's Goods: 25 Dough"}}]},
                {"id": "forage.5", "name": "Reeds", "locations": [place]}]
    giftarium_offers = {"sections": [{"id": "giftarium", "rows": [
        {"item": [{"ref": "furniture.1"}], "price": [{"qty": 8, "name": {"eng": "Omni-Voucher"}}]},
    ]}]}
    role = {"uid": "42", "server": "fixture"}
    shop_data = {"sections": [{"id": "glenn-offers", "columns": [
        {"key": "item", "type": "items"}, {"key": "price"}, {"key": "currency"}],
        "rows": [{"item": [{"ref": "furniture.1"}], "price": 12, "currency": "Dough"}]}]}
    async def fixture_plan(rows, published=False):
        with patch("petit_mcp.catalogue.fetch", side_effect=[{"status": "ok", "data": index},
                {"status": "ok", "data": entities}, {"status": "ok", "data": giftarium_offers},
                {"status": "ok", "data": shop_data},
                {"status": "ok", "data": [{**place, "name": "Fixture Isle"}]}]):
            plan = await gathering.plan_setup(rows, records, "eng", None if published else datetime.fromisoformat(stamp), setup_name="Pocket Park",
                reference_read_at=datetime.fromisoformat(stamp) if published else None,
                reports=visits.GiftReports({"Reeds": datetime.fromisoformat("2026-03-01T11:00:00Z")}))
            return {**plan, "role": role}

    result = await fixture_plan(requirements)
    selected = [row.model_copy(update={"item_id": "furniture.4"}) if row.name == "Lantern" else row for row in requirements]
    selected_result = await fixture_plan(selected)
    category_rows = [row.model_copy(update={"item_id": "furniture.6"}) if row.name == "Flower Plant" else row for row in requirements]
    category_result = await fixture_plan(category_rows)
    published = await fixture_plan(requirements, published=True)
    published_selected = await fixture_plan(selected, published=True)
    request = {**role, "requirements": result["requirements"], "setup_name": "Pocket Park", "captured_at": stamp}

    with TemporaryDirectory() as state:
        entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
        args = [entry, "serve"] if entry else ["-m", "petit_mcp.server"]
        params = StdioServerParameters(command=sys.executable, args=args, env={"PETIT_STATE_DIR": state})
        async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
            await client.initialize()
            tool = next(t for t in (await client.list_tools()).tools if t.name == "plan_setup_requirements")
            assert tool.annotations.readOnlyHint
            uri = tool.meta["ui"]["resourceUri"]
            assert uri == "ui://petit-planet/setup-v1.html"
            saved_tool = next(t for t in (await client.list_tools()).tools if t.name == "plan_saved_setup_goal")
            assert saved_tool.annotations.readOnlyHint and saved_tool.meta["ui"]["resourceUri"] == uri
            source = (await client.read_resource(uri)).contents[0].text
            vignette_tool = next(t for t in (await client.list_tools()).tools if t.name == "plan_vignette")
            assert vignette_tool.annotations.readOnlyHint
            vignette_source = (await client.read_resource(vignette_tool.meta["ui"]["resourceUri"])).contents[0].text
            async with async_playwright() as pw:
                context = await pw.chromium.launch_persistent_context(str(Path(state) / "setup-browser"),
                    channel="msedge" if sys.platform == "win32" else "chrome", headless=True,
                    viewport={"width": 390, "height": 844})
                try:
                    page = await context.new_page()
                    failures = []
                    page.on("pageerror", lambda error: failures.append(str(error)))
                    await page.set_content("""<style>body{margin:0}iframe{width:100%;height:100vh;border:0}</style>
                        <script>window.calls=[];window.updates=[];window.messages=[];onmessage=e=>{const m=e.data;if(m.method==='ui/initialize')e.source.postMessage({
                        jsonrpc:'2.0',id:m.id,result:{hostCapabilities:{serverTools:{},message:{text:{}},updateModelContext:{structuredContent:{}}},hostContext:{theme:'light'}}},'*');
                        else if(m.method==='ui/notifications/initialized')window.ready=true;
                        else if(m.method==='tools/call')window.calls.push(m);
                        else if(m.method==='ui/update-model-context')window.updates.push(m);
                        else if(m.method==='ui/message')window.messages.push(m);
                        else if(m.method==='ui/notifications/size-changed')document.querySelector('iframe').style.height=m.params.height+'px';}</script><iframe sandbox="allow-scripts allow-same-origin"></iframe>""")
                    iframe = page.locator("iframe")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    async def deliver(data):
                        await iframe.evaluate("(f,data)=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/tool-result',params:{structuredContent:data}},'*')", data)

                    frame = page.frame_locator("iframe")
                    await iframe.evaluate("(f,args)=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/tool-input',params:{arguments:args}},'*')", request)
                    await deliver(result)
                    await frame.get_by_role("heading", name="Pocket Park").wait_for()
                    assert await frame.locator("h1").inner_text() == "Recount Reeds before gathering"
                    first_requirements = await frame.locator("#setup-first-items h2").all_text_contents()
                    assert first_requirements == ["Reeds", "Garden Bench", "Flower Plant"], first_requirements
                    assert not await frame.get_by_role("button", name="Choose Lantern furniture.4").is_visible()
                    assert await frame.get_by_text("1 covered by recorded counts · 1 short · 3 to check", exact=True).count() == 1
                    assert await frame.get_by_text("1 short", exact=True).count() == 1
                    assert await frame.get_by_text("Recount this item", exact=False).count() == 1
                    assert await frame.get_by_text("No exact catalogue match", exact=False).count() == 1
                    assert await frame.get_by_text("Several catalogue items match", exact=False).count() == 1
                    assert await frame.get_by_role("heading", name="Fixture Isle").count() == 1
                    assert await frame.locator("meter").count() == 2
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    assert await frame.locator("#setup-stops").evaluate("el=>el.getBoundingClientRect().top >= document.querySelector('#setup-items').getBoundingClientRect().bottom")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview))
                    await page.set_viewport_size({"width": 900, "height": 844})
                    await iframe.evaluate("f=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/host-context-changed',params:{theme:'dark'}},'*')")
                    await frame.locator("html[style*='dark']").wait_for()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    assert await frame.locator("#setup-stops").evaluate("el=>el.getBoundingClientRect().left >= document.querySelector('#setup-items').getBoundingClientRect().right")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview.with_name(preview.stem + "-dark.png")))
                    await frame.get_by_text("2 more requirements", exact=True).click()
                    async def choose_and_reply(label, response, expected):
                        await frame.get_by_role("button", name=label, exact=True).click()
                        await page.wait_for_function("calls.length===1")
                        call = await page.evaluate("calls.shift()")
                        assert call["params"] == {"name": "plan_setup_requirements", "arguments": expected}, call
                        await iframe.evaluate("(f,message)=>f.contentWindow.postMessage(message,'*')",
                            {"jsonrpc": "2.0", "id": call["id"], "result": {"structuredContent": response}})

                    selected_args = {**request, "requirements": selected_result["requirements"]}
                    await choose_and_reply("Choose Lantern furniture.4", {**selected_result, "role": {"uid": "43", "server": "fixture"}}, selected_args)
                    await frame.get_by_text("Couldn’t confirm that comparison", exact=False).wait_for()
                    assert await frame.get_by_text("1 covered by recorded counts · 1 short · 3 to check", exact=True).count() == 1
                    await choose_and_reply("Choose Lantern furniture.4", selected_result, selected_args)
                    await frame.get_by_text("2 covered by recorded counts · 1 short · 2 to check", exact=True).wait_for()
                    await page.wait_for_function("updates.length===1")
                    assert (await page.evaluate("updates.shift().params.structuredContent.setup_requirements")) == selected_result["requirements"]
                    assert await frame.locator("meter").count() == 3
                    await choose_and_reply("Clear item choice", result, request)
                    await frame.get_by_text("1 covered by recorded counts · 1 short · 3 to check", exact=True).wait_for()
                    await deliver(category_result)
                    await frame.get_by_text("Selected item · Bluebell pot · furniture.6", exact=True).wait_for()
                    assert await frame.get_by_text("Player-selected item for this requirement. Confirm it qualifies in game.", exact=True).count() == 1
                    assert await frame.get_by_text("2 covered by recorded counts · 1 short · 2 to check", exact=True).count() == 1
                    later = {"item_id": "furniture.1", "quantity": 2, "observed_at": "2027-01-01T10:00:00Z"}
                    bench_check = {"item_id": "furniture.1", "target": 2, "recorded": None, "needed": None, "future_count": later}
                    await deliver({**result, "gathering": {"items": [bench_check]}})
                    await frame.get_by_text("Check this count’s date", exact=False).wait_for()
                    assert not await frame.locator("meter").count()
                    await page.evaluate("updates.length=0")
                    await iframe.evaluate("(f,args)=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/tool-input',params:{arguments:args}},'*')",
                        {"goal_id": "park"})
                    await deliver({**result, "goal_id": "different"})
                    await frame.get_by_text("Couldn’t confirm this saved setup. Ask your assistant to reopen it.").wait_for()
                    await deliver({**result, "goal_id": "park"})
                    await choose_and_reply("Choose Lantern furniture.4", selected_result,
                                           {**selected_args, "language": "eng", "captured_at": result["captured_at"]})
                    await frame.get_by_text("Comparison updated. Save the revised choices to the goal through chat.").wait_for()
                    await page.wait_for_function("updates.length===1")
                    saved_context = await page.evaluate("updates.shift().params.structuredContent")
                    assert saved_context["setup_goal_id"] == "park"
                    assert saved_context["setup_requirements"] == selected_result["requirements"]
                    await iframe.evaluate("(f,args)=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/tool-input',params:{arguments:args}},'*')",
                        {"goal_id": "published-park"})
                    await deliver({**published, "goal_id": "published-park"})
                    await frame.get_by_text("Miracle Parade · Published checklist · Read", exact=False).wait_for()
                    await choose_and_reply("Choose Lantern furniture.4", published_selected,
                        {**role, "requirements": published_selected["requirements"], "language": "eng", "setup_name": "Pocket Park",
                         "reference_read_at": published["reference_read_at"]})
                    await frame.get_by_text("Comparison updated. Save the revised choices to the goal through chat.").wait_for()
                    await page.wait_for_function("updates.length===1")
                    context_record = await page.evaluate("updates.shift().params.structuredContent")
                    assert context_record["setup_reference_read_at"] == published["reference_read_at"]
                    assert context_record["setup_goal_id"] == "published-park"
                    await deliver({"requirements": result["requirements"], "setup_name": "Pocket Park", "status": "catalogue_unavailable",
                                   "coverage": result["coverage"]})
                    await frame.get_by_text("5 to check", exact=True).wait_for()
                    assert await frame.locator("h1").inner_text() == "Check the requirements in game"
                    assert await frame.locator("meter").count() == 0
                    await page.set_viewport_size({"width": 390, "height": 844})
                    await page.evaluate("window.ready=false")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", vignette_source)
                    await page.wait_for_function("window.ready")
                    vignette_args = {**role, "name": "Park"}
                    await iframe.evaluate("(f,args)=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/tool-input',params:{arguments:args}},'*')", vignette_args)
                    await deliver({"status": "choose_vignette", "role": role, "requested_name": "Park", "observed_at": stamp,
                                   "matches": [{"name": "Pocket Park"}, {"name": "Grand Park"}]})
                    await frame.get_by_role("button", name="Pocket Park").click()
                    await page.wait_for_function("calls.length===1")
                    call = await page.evaluate("calls.shift()")
                    assert call["params"] == {"name": "plan_vignette", "arguments": {**role, "name": "Pocket Park"}}
                    vignette = {"name": "Pocket Park", "size": "4 x 4", "stars": 2,
                                "rewards": [{"name": "Footprint", "qty": 300}],
                                "attracts": [{"name": "Sample Beetle"}],
                                "specific_items": [{"name": "Garden Bench", "qty": 2, "ref": "furniture.1"}],
                                "other_requirement": "Flower Plant x4"}
                    vignette_report = {"status": "ok", "requested_name": "Pocket Park", "role": role, "vignette": vignette,
                                       "observed_at": stamp, "gathering": {"items": [
                                           row for row in published["gathering"]["items"] if row["item_id"] == "furniture.1"],
                                           "shopping_estimate": published["gathering"]["shopping_estimate"],
                                           "giftarium_estimate": published["gathering"]["giftarium_estimate"],
                                           "places": [{"name": "Fixture Isle", "needed_items": ["furniture.1"]}]},
                                       "setup_draft": {"planet": role, "reference_read_at": stamp, "requirements": [
                                           {"name": "Garden Bench", "quantity": 2, "item_id": "furniture.1"},
                                           {"name": "Flower Plant", "quantity": 4, "flexible": True}]}}
                    await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", "id": call["id"],
                        "result": {"structuredContent": vignette_report}})
                    await frame.get_by_role("heading", name="You’re 1 short on Garden Bench.").wait_for()
                    assert await frame.get_by_text("4 x 4 area", exact=True).count() == 1
                    assert await frame.get_by_text("300 Footprint", exact=False).count() == 1
                    assert await frame.locator("#vignette-checklist").get_by_text("1 short", exact=False).count() == 1
                    assert await frame.get_by_text("Redeemed at Giftarium", exact=False).count() == 1
                    assert await frame.get_by_text("Glenn's Goods: 25 Dough", exact=False).count() == 1
                    assert await frame.get_by_text("25 Dough for the priced shortages", exact=False).count() == 1
                    assert await frame.get_by_text("8 Omni-Vouchers each", exact=False).count() == 1
                    assert await frame.get_by_text("8 Omni-Vouchers for recorded shortages", exact=False).count() == 1
                    assert await frame.get_by_text("12 Dough each if the offer is open", exact=False).count() == 1
                    assert await frame.get_by_text("Sample Beetle", exact=False).count() == 1
                    assert await frame.get_by_text("Flower Plant x4", exact=True).count() == 1
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    craft_button = frame.get_by_role("button", name="Check crafting")
                    await craft_button.click()
                    await page.wait_for_function("calls.length===1")
                    craft_call = await page.evaluate("calls.shift()")
                    assert craft_call["params"] == {"name": "plan_vignette", "arguments": {
                        **role, "name": "Pocket Park", "include_crafting": True}}
                    assert await frame.get_by_role("heading", name="Garden Bench", exact=True).is_visible()
                    await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", "id": craft_call["id"],
                        "result": {"structuredContent": {**vignette_report, "crafting": {"status": "rate_limited"}}}})
                    await frame.get_by_text("The previous checklist is still here.", exact=False).wait_for()
                    await craft_button.click()
                    await page.wait_for_function("calls.length===1")
                    craft_call = await page.evaluate("calls.shift()")
                    with_crafting = {**vignette_report, "crafting": {"status": "ok",
                        "items": [{"item_id": "furniture.1", "recipes": [
                            {"name": "Sample Bench Card", "slug": "bench", "crafts_for_recorded_shortage": 1}]}],
                        "material_plan": {"stock_comparison": {"status": "need_more_ingredients"}}}}
                    await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", "id": craft_call["id"],
                        "result": {"structuredContent": with_crafting}})
                    await frame.get_by_text("Craft 1 × Sample Bench Card", exact=False).wait_for()
                    assert await frame.get_by_text("The recorded bag is short on crafting materials.", exact=False).is_visible()
                    assert not await craft_button.is_visible()
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview.with_name("vignette-card.png")))
                    await page.set_viewport_size({"width": 900, "height": 844})
                    await iframe.evaluate("f=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/host-context-changed',params:{theme:'dark'}},'*')")
                    await frame.locator("html[style*='dark']").wait_for()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview.with_name("vignette-card-dark.png")))
                    await frame.get_by_role("button", name="Undo crafting check").click()
                    await frame.get_by_text("Previous checklist restored.").wait_for()
                    assert not await frame.get_by_text("Craft 1 × Sample Bench Card", exact=False).is_visible()
                    await frame.get_by_role("button", name="Add to my play plan").click()
                    await page.wait_for_function("messages.length===1")
                    message = await page.evaluate("messages.shift()")
                    assert "Pocket Park" in message["params"]["content"][0]["text"]
                    await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", "id": message["id"], "result": {"isError": False}})
                    await frame.get_by_text("Your chat accepted the save request.", exact=True).wait_for()

                    # The directory omitted a row even though the one readable exact requirement is covered.
                    await page.set_viewport_size({"width": 390, "height": 844})
                    await iframe.evaluate("f=>f.contentWindow.postMessage({jsonrpc:'2.0',method:'ui/notifications/host-context-changed',params:{theme:'light'}},'*')")
                    incomplete = {**vignette_report, "status": "partial",
                                  "vignette": {**vignette, "other_requirement": None},
                                  "unresolved_specific_items": [{"reason": "unreadable_specific_row", "row_index": 1}],
                                  "gathering": {"status": "partial", "items": [
                                      {"item_id": "furniture.1", "target": 2, "recorded": 2, "needed": 0, "observed_at": stamp}]}}
                    incomplete.pop("setup_draft")
                    await deliver(incomplete)
                    await frame.get_by_role("heading", name="Check the incomplete checklist.").wait_for()
                    assert await frame.locator("#vignette-incomplete").is_visible()
                    assert await frame.get_by_text("Covered by recorded counts", exact=False).is_visible()
                    assert await frame.get_by_text("Your recorded bag covers the listed pieces.", exact=True).count() == 0
                    assert await frame.get_by_role("button", name="Add to my play plan").is_hidden()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview.with_name("vignette-incomplete.png")))

                    await deliver({**incomplete, "gathering": {"items": [bench_check]}})
                    await frame.get_by_text("Check the count date", exact=False).wait_for()
                    assert not await frame.get_by_text("Covered by recorded counts", exact=False).count()
                    shortage = {**incomplete, "gathering": {"status": "planned", "items": [
                        {"item_id": "furniture.1", "target": 2, "recorded": 1, "needed": 1, "observed_at": stamp}]}}
                    await deliver(shortage)
                    await page.evaluate("window.updates=[]")
                    await frame.get_by_role("button", name="Check crafting").click()
                    await page.wait_for_function("calls.length===1")
                    craft_call = await page.evaluate("calls.shift()")
                    await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", "id": craft_call["id"],
                        "result": {"structuredContent": {**shortage, "crafting": with_crafting["crafting"]}}})
                    await frame.get_by_text("Crafting comparison updated.").wait_for()
                    assert await frame.locator("#vignette-incomplete").is_visible()
                    await page.wait_for_function("window.updates.length>0")
                    updated = await page.evaluate("window.updates.at(-1).params.structuredContent")
                    assert updated["status"] == "partial"
                    assert updated["unresolved_specific_items"] == incomplete["unresolved_specific_items"]
                    await frame.get_by_role("button", name="Undo crafting check").click()
                    await frame.get_by_text("Previous checklist restored.").wait_for()
                    assert await frame.locator("#vignette-incomplete").is_visible()
                    assert not failures, failures
                finally:
                    await context.close()


async def gift_browser_specimen(preview: Path | None = None):
    from playwright.async_api import async_playwright

    request = {"slug": "sample-neighbor", "language": "eng", "candidates": ["recipe.1", "furniture.2"], "bond_level": 2}
    loved = {"id": "recipe.1", "name": "Honey Cake", "catalogue_traits": {"dish type": "Dessert"}}
    unknown = {"id": "furniture.2", "name": "White Stool", "catalogue_traits": {"color": "White", "material": "Wood"},
               "catalogue_category_matches": {"likes": [{"hint": "Wood", "trait": "material"}], "avoids": []},
               "category_hint_matches": {"likes": [{"hint": "white", "trait": "color"}],
                                         "avoids": [{"hint": "wood", "trait": "material"}]}}
    lantern = {"id": "furniture.3", "name": "Blue Lantern", "catalogue_traits": {"color": "Blue"}}
    result = {"status": "ok", "source": "https://miracleparade.com", "observed_at": "2026-03-01T10:00:00Z",
              "neighbor": {"id": "sample.neighbor", "slug": request["slug"], "name": "Cove"}, "suggestion": loved,
              "gifts": {"loved": [loved], "liked": [], "disliked": [], "unlisted": [unknown], "conflicting": []},
              "category_hints": {"likes": ["Desserts", "White"], "avoids": ["Fish"], "checked": "2026-02-28"},
              "next_bond": {"status": "listed", "reported_bond_level": 2, "target_bond_level": 3,
                            "requirements": ["Help with the Orchard Fair"]}}
    compared = {**result, "gifts": {**result["gifts"], "unlisted": [unknown, lantern]}}
    with TemporaryDirectory() as state:
        entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
        args = [entry, "serve"] if entry else ["-m", "petit_mcp.server"]
        params = StdioServerParameters(command=sys.executable, args=args, env={"PETIT_STATE_DIR": state})
        async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
            await client.initialize()
            tools = {tool.name: tool for tool in (await client.list_tools()).tools}
            tool = tools["show_neighbor_gift_comparison"]
            assert tool.annotations.readOnlyHint and tool.meta["ui"]["resourceUri"] == "ui://petit-planet/neighbor-gifts-v1.html"
            assert "bond_level" in tool.inputSchema["properties"]
            assert not tools["plan_neighbor_visit"].meta
            source = (await client.read_resource(tool.meta["ui"]["resourceUri"])).contents[0].text
            async with async_playwright() as pw:
                context = await pw.chromium.launch_persistent_context(str(Path(state) / "gift-browser"),
                    channel="msedge" if sys.platform == "win32" else "chrome", headless=True,
                    viewport={"width": 390, "height": 844})
                try:
                    page = await context.new_page()
                    failures = []
                    page.on("pageerror", lambda error: failures.append(str(error)))
                    await page.set_content("""<style>body{margin:0}iframe{width:100%;height:100vh;border:0}</style>
                      <script>window.calls=[];window.updates=[];window.messages=[];onmessage=e=>{const m=e.data;if(m.method==='ui/initialize')e.source.postMessage({
                        jsonrpc:'2.0',id:m.id,result:{hostCapabilities:{serverTools:{},message:{text:{}},updateModelContext:{structuredContent:{}}},hostContext:{theme:'light'}}},'*');
                        else if(m.method==='ui/notifications/initialized')window.ready=true;
                        else if(m.method==='tools/call')calls.push(m);
                        else if(m.method==='ui/message')messages.push(m);
                        else if(m.method==='ui/update-model-context')updates.push(m)}</script><iframe sandbox="allow-scripts allow-same-origin"></iframe>""")
                    iframe = page.locator("iframe")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")

                    async def deliver(message):
                        await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", **message})

                    async def reply(name, arguments, report):
                        await page.wait_for_function("calls.length===1")
                        call = await page.evaluate("calls.shift()")
                        assert call["params"] == {"name": name, "arguments": arguments}, call
                        await deliver({"id": call["id"], "result": {"structuredContent": report}})

                    # Assistants ask by the name the player says.
                    await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": {**request, "slug": "Cove"}}})
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": result}})
                    frame = page.frame_locator("iframe")
                    await frame.get_by_role("heading", name="Honey Cake is a listed favorite.", level=1).wait_for()
                    assert not failures, failures
                    assert await frame.get_by_text("Gifts for Cove", exact=True).count() == 1
                    assert await frame.get_by_text("Miracle Parade · Catalogue read", exact=False).count() == 1
                    assert await frame.get_by_text("how they’ll react", exact=False).count() == 1
                    assert await frame.get_by_text("May like white", exact=False).count() == 1
                    assert await frame.get_by_text("May avoid wood", exact=False).count() == 1
                    assert await frame.get_by_text("Catalogue category · May like Wood", exact=True).count() == 1
                    assert await frame.get_by_text("To reach Bond Level 3 · Help with the Orchard Fair", exact=True).is_visible()
                    assert not await frame.get_by_role("searchbox").count()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview))
                    await frame.get_by_role("button", name="Put this gift on today’s plan").click()
                    await page.wait_for_function("messages.length===1")
                    message = await page.evaluate("messages.shift()")
                    assert "recipe.1" in message["params"]["content"][0]["text"]
                    await deliver({"id": message["id"], "result": {}})
                    await frame.get_by_text("Your chat accepted the request.", exact=False).wait_for()
                    more = {**request, "candidates": [*request["candidates"], "furniture.3"]}
                    await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": more}})
                    await frame.get_by_text("Updating the comparison…").wait_for()
                    assert await frame.get_by_role("heading", name="White Stool").is_visible()
                    assert not await frame.get_by_role("button", name="Put this gift on today’s plan").is_enabled()
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": compared}})
                    await frame.get_by_role("heading", name="Blue Lantern").wait_for()
                    await frame.get_by_text("Comparison updated.").wait_for()
                    assert await frame.get_by_text("how they’ll react", exact=False).count() == 2
                    assert await frame.locator("#gift-bond").is_visible()
                    await page.set_viewport_size({"width": 900, "height": 844})
                    await deliver({"method": "ui/notifications/host-context-changed", "params": {"theme": "dark"}})
                    await frame.locator("html[style*='dark']").wait_for()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview.with_name(preview.stem + "-dark.png")))
                    await frame.get_by_role("button", name="Undo comparison").click()
                    await frame.get_by_role("heading", name="Blue Lantern").wait_for(state="detached")
                    await frame.get_by_text("Previous comparison restored.").wait_for()
                    await page.wait_for_function("updates.length===1")
                    assert await page.evaluate("calls.length") == 0
                    previous = await page.evaluate("updates.pop().params.structuredContent.neighbor_gift_comparison")
                    assert previous["candidates"] == request["candidates"]
                    assert previous["next_bond"] == result["next_bond"]
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": {
                        "status": "source_unavailable", "category_hints": result["category_hints"]}}})
                    await frame.get_by_text("Individual gift reactions are unavailable.").wait_for()
                    assert await frame.get_by_text("May like Desserts, White", exact=False).count() == 1
                    await frame.get_by_role("button", name="Check catalogue again").click()
                    await reply("plan_neighbor_visit", request, {**result, "neighbor": {"slug": "different"}})
                    await frame.get_by_text("Couldn’t confirm a new reading.", exact=False).wait_for()
                    await frame.get_by_role("button", name="Check catalogue again").click()
                    await reply("plan_neighbor_visit", request, result)
                    await frame.get_by_role("heading", name="Honey Cake is a listed favorite.", level=1).wait_for()
                    board = {**compared, "gifts": {**compared["gifts"],
                             "liked": [{"id": "item.4", "name": "Sample Ribbon"}]}}
                    await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": {
                        "slug": request["slug"], "language": request["language"]
                    }}})
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": board}})
                    await frame.get_by_role("heading", name="Sample Ribbon").wait_for()
                    assert not await frame.locator("#gift-bond").is_visible()
                    assert await frame.get_by_role("heading", name="Blue Lantern").count() == 0
                    assert await frame.locator("#gift-list > li").count() == 3
                    assert await frame.get_by_text("1 more in this comparison.", exact=False).is_visible()
                    assert not failures, failures

                    # Render actual journal tool results using the same synthetic catalogue as the transport tests.
                    from petit_mcp.server import mcp
                    from test_neighbors import CookingCatalogue
                    fixture = CookingCatalogue()
                    journal_tool = tools["plan_neighbor_gift_from_journal"]
                    assert journal_tool.meta["ui"]["resourceUri"] == tool.meta["ui"]["resourceUri"]

                    async def journal_call(name, args):
                        _, answer = await mcp.call_tool(name, args)
                        return answer

                    with patch.dict(os.environ, {"PETIT_STATE_DIR": state}), \
                            patch("petit_mcp.catalogue.fetch", side_effect=fixture.fetch), \
                            patch("petit_mcp.neighbors.category_hints", return_value=fixture.guide):
                        await fixture.seed(journal_call)
                        promised = {**fixture.request, "keep_in_bag": {"forage.1": 3, "material.4": 1}}
                        preview = await journal_call("plan_neighbor_gift_from_journal", promised)
                        await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": promised}})
                        await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": preview}})
                        await frame.get_by_text("1 short of 3 reserved", exact=False).wait_for()
                        assert "Check the count for 1 reserved" in await frame.locator("#gift-date").inner_text()
                        first = await journal_call("plan_neighbor_gift_from_journal", fixture.request)
                        await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": fixture.request}})
                        # A late result from another planet must never paint the current card.
                        await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": {
                            **first, "role": {**fixture.role, "uid": "43"}}}})
                        await frame.get_by_text("Couldn’t confirm the gift choices", exact=False).wait_for()
                        await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": first}})
                        await frame.get_by_role("heading", level=1, name="No listed favorites in your recorded bag").wait_for()
                        named = frame.get_by_role("list", name="Named favorites to cook")
                        category = frame.get_by_role("list", name="Category clues to try")
                        assert await named.get_by_role("heading", name="Gericht 10").is_visible()
                        assert await category.get_by_role("heading", name="Gericht 23").is_visible()
                        assert await category.get_by_text("Category clue · reaction unknown", exact=False).count() == 8
                        assert await category.get_by_text("Covered by dated counts", exact=False).count() == 8
                        assert not await frame.get_by_role("button", name="Put this gift on today’s plan").is_visible()
                        assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                        await frame.get_by_role("button", name="More category clues").click()
                        next_args = {**fixture.request, "category_cooking_offset": 8}
                        second = await journal_call("plan_neighbor_gift_from_journal", next_args)
                        await reply("plan_neighbor_gift_from_journal", next_args, second)
                        await frame.get_by_text("Cooking choices updated.").wait_for()
                        await category.get_by_role("heading", name="Gericht 22").wait_for()
                        assert await category.get_by_text("Conflicting category clues · reaction unknown", exact=False).is_visible()
                        assert await category.get_by_text("May avoid Dishes containing fish", exact=False).is_visible()
                        assert await category.locator("li").last.get_by_role("heading", name="Gericht 22").is_visible()
                        assert not await frame.get_by_role("button", name="More category clues").count()
                        # All-recipe mode displays recorded locks and unknown unlocks honestly.
                        all_args = {**fixture.request, "learned_only": False, "include_cooking": True,
                                    "category_cooking_offset": 16, "gift_effect": "Joy"}
                        all_dishes = await journal_call("plan_neighbor_gift_from_journal", all_args)
                        await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": all_args}})
                        await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": all_dishes}})
                        await category.get_by_role("heading", name="Gericht 33").wait_for()
                        assert await category.get_by_text("Recorded locked", exact=False).is_visible()
                        assert await category.get_by_text("Unlock unknown", exact=False).count() >= 1
                        assert await category.get_by_text("When gifted · Joy · 50% chance", exact=True).count() >= 1
                        await page.set_viewport_size({"width": 390, "height": 844})
                        await journal_call("record_cooking_report", {"report": {**fixture.role, "report_id": "oven",
                            "observed_at": "2026-03-03T10:00:00Z", "locked_cookware": ["Oven"]}})
                        blocked = await journal_call("plan_neighbor_gift_from_journal", all_args)
                        await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": blocked}})
                        await named.get_by_text("The Oven was reported locked", exact=False).first.wait_for()
                        assert await category.get_by_text("Unlock it before cooking", exact=False).count() > 0
                        assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                        await journal_call("record_bag_counts", {
                            **fixture.role, "counts": {"forage.1": 2},
                            "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()})
                        await journal_call("record_recipe_book", {"entries": [{**fixture.role, "recipe_id": "recipe.1",
                            "name": "Dish 01", "mark": "learned", "observed_at": (datetime.now(UTC) + timedelta(seconds=90)).isoformat()}]})
                        later = await journal_call("plan_neighbor_gift_from_journal", all_args)
                        await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": later}})
                        await frame.get_by_text("forage.1", exact=False).first.wait_for()
                        assert "forage.1" in await frame.locator("#gift-date").inner_text()
                        assert "Check recipe observations dated after this plan: Dish 01" in await frame.locator("#gift-date").inner_text()
                        assert any(row["journal_state"] == "pending" for row in later["cooking"]["dishes"])
                        await named.get_by_text("Check recipe time", exact=False).wait_for()
                        assert not await category.get_by_text("Covered by dated counts", exact=False).count()
                        assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                        assert not failures, failures
                finally:
                    await context.close()


async def calendar_browser_specimen(preview: Path | None = None):
    from playwright.async_api import async_playwright

    request = {"starting": "2026-03-08", "language": "eng", "windows": 3}
    result = {"status": "ok", "source": "https://miracleparade.com", "observed_at": "2026-03-08T10:00:00Z",
              "starting": request["starting"], "market": [
                  {"start": "2026-03-08T06:00:00", "end": "2026-03-15T05:59:59", "featured_crops": ["Pear", "Wheat"]},
                  {"start": "2026-03-15T06:00:00", "end": "2026-03-22T05:59:59", "featured_crops": ["Rice"]}],
              "seasons": [{"start": "2026-03-01T06:00:00", "end": "2026-05-31T05:59:59", "season": "spring"}],
              "creatures_leaving": {"after": "spring", "count": 2, "fish": ["Sample Carp"], "bug": ["Sample Moth"]}}
    new_request = {**request, "starting": "2026-03-16"}
    updated = {**result, "starting": new_request["starting"], "market": result["market"][1:]}
    del updated["creatures_leaving"]
    with TemporaryDirectory() as state:
        entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
        args = [entry, "serve"] if entry else ["-m", "petit_mcp.server"]
        params = StdioServerParameters(command=sys.executable, args=args, env={"PETIT_STATE_DIR": state})
        async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
            await client.initialize()
            tools = {tool.name: tool for tool in (await client.list_tools()).tools}
            tool = tools["show_game_calendar"]
            assert tool.annotations.readOnlyHint and tool.meta["ui"]["resourceUri"] == "ui://petit-planet/game-calendar-v1.html"
            event_tool = tools["get_event_calendar"]
            assert event_tool.annotations.readOnlyHint and event_tool.meta["ui"]["resourceUri"] == tool.meta["ui"]["resourceUri"]
            source = (await client.read_resource(tool.meta["ui"]["resourceUri"])).contents[0].text
            async with async_playwright() as pw:
                context = await pw.chromium.launch_persistent_context(str(Path(state) / "calendar-browser"),
                    channel="msedge" if sys.platform == "win32" else "chrome", headless=True,
                    viewport={"width": 390, "height": 844}, locale="en-US", timezone_id="America/New_York")
                try:
                    page = await context.new_page()
                    await page.clock.set_fixed_time("2026-03-08T10:00:00Z")
                    failures = []
                    page.on("pageerror", lambda error: failures.append(str(error)))
                    await page.set_content("""<style>body{margin:0}iframe{width:100%;height:100vh;border:0}</style>
                      <script>window.calls=[];window.updates=[];window.links=[];onmessage=e=>{const m=e.data;if(m.method==='ui/initialize')e.source.postMessage({
                        jsonrpc:'2.0',id:m.id,result:{hostCapabilities:{serverTools:{},openLinks:{},updateModelContext:{structuredContent:{}}},hostContext:{theme:'light'}}},'*');
                        else if(m.method==='ui/notifications/initialized')window.ready=true;
                        else if(m.method==='tools/call')calls.push(m);
                        else if(m.method==='ui/open-link')links.push(m);
                        else if(m.method==='ui/update-model-context')updates.push(m)}</script><iframe sandbox="allow-scripts allow-same-origin"></iframe>""")
                    iframe = page.locator("iframe")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")

                    async def deliver(message):
                        await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", **message})

                    async def reply(report):
                        await page.wait_for_function("calls.length===1")
                        call = await page.evaluate("calls.shift()")
                        assert call["params"] == {"name": "get_game_calendar", "arguments": new_request}, call
                        await deliver({"id": call["id"], "result": {"structuredContent": report}})

                    await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": request}})
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": result}})
                    frame = page.frame_locator("iframe")
                    await frame.get_by_role("heading", name="Pear and Wheat are featured on this game date.").wait_for()
                    assert await frame.locator("#calendar-market li[data-overlap=true]").count() == 1
                    await frame.get_by_text("2 creatures leave when spring ends").click()
                    await frame.get_by_text("Sample Carp").wait_for()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview))
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": {
                        **result, "starting": "2026-03-15"}}})
                    await frame.get_by_role("heading", name="The featured crop window changes on this game date.").wait_for()
                    await frame.get_by_label("In-game date").fill(new_request["starting"])
                    await frame.get_by_role("button", name="Show date").click()
                    await reply(result)  # A stale reply cannot replace the requested date.
                    await frame.get_by_text("Couldn’t confirm the selected date. Previous windows are still shown.").wait_for()
                    assert await frame.get_by_role("heading", name="Pear · Wheat").count() == 1
                    await frame.get_by_role("button", name="Show date").click()
                    await reply(updated)
                    await frame.get_by_text("From Mar 16, 2026").wait_for()
                    await frame.get_by_role("heading", name="Rice is featured on this game date.").wait_for()
                    assert await frame.get_by_role("heading", name="Pear · Wheat").count() == 0
                    assert not await frame.locator("#calendar-leaving").is_visible()
                    await page.wait_for_function("updates.length===1")
                    assert await page.evaluate("updates.shift().params.structuredContent.game_calendar.starting") == new_request["starting"]
                    await page.set_viewport_size({"width": 900, "height": 844})
                    await deliver({"method": "ui/notifications/host-context-changed", "params": {"theme": "dark"}})
                    await frame.locator("html[style*='dark']").wait_for()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview.with_name(preview.stem + "-dark.png")))
                    event_request = {"starting": "2026-03-08", "limit": 20, "language": "eng"}
                    event_report = {"status": "ok", "starting": event_request["starting"], "observed_at": result["observed_at"],
                                    "coverage": "Check the original notice and personal eligibility.", "events": [
                        {"name": "Sample reward week", "starts": "2026-03-04", "ends": "2026-03-10T05:59:59+08:00", "window": "listed_current",
                         "when": "Available after daily reset", "rewards": "Sample gifts", "announcement_url": "https://planet.hoyoverse.com/en-us/news?detail=123"},
                        {"name": "Sample short event", "starts": "2026-03-09", "ends": "2026-03-09T01:00:00+08:00", "window": "upcoming"},
                        {"name": "Sample open festival", "starts": "2026-03-05", "ends": None, "window": "end_unknown"},
                        {"name": "Sample later week", "starts": "2026-03-05", "ends": "2026-03-17", "window": "listed_current", "when": "From 2026-03-05 to 2026-03-17"},
                        {"name": "Ongoing reward", "starts": "2026-03-04", "ends": None, "window": "listed_current", "until_claimed": True}]}
                    await page.set_viewport_size({"width": 390, "height": 844})
                    await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": event_request}})
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": event_report}})
                    await frame.get_by_role("heading", name="2 published deadlines in the next 7 game days.").wait_for()
                    week = frame.get_by_role("region", name="The next seven game days")
                    assert await week.get_by_role("heading").all_text_contents() == [
                        "Sample short event", "Sample reward week", "Sample open festival",
                    ]
                    assert await frame.get_by_text("One listed event has no published end date.").is_visible()
                    assert await week.get_by_text("Not started", exact=True).is_visible()
                    assert await week.get_by_text("Starts Mar 9, 2026", exact=True).is_visible()
                    assert not await frame.locator("#calendar-events").get_by_role("heading", name="Ongoing reward").is_visible()
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview.with_name("event-calendar-card.png")))
                    await frame.get_by_text("More event windows", exact=True).click()
                    assert await frame.locator("#calendar-events").get_by_role("heading", name="Ongoing reward").is_visible()
                    assert await frame.get_by_text("Ends Mar 9, 2026, 5:59 PM", exact=True).count() == 1
                    assert await frame.get_by_text("Available after daily reset", exact=True).is_visible()
                    assert await frame.get_by_text("From 2026-03-05 to 2026-03-17", exact=True).count() == 0
                    assert await frame.get_by_text("Ends Mar 17, 2026", exact=True).is_visible()
                    assert not await frame.locator("#calendar-rotations").is_visible()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    await frame.get_by_role("button", name="Read announcement").click()
                    await page.wait_for_function("links.length===1")
                    call = await page.evaluate("links.shift()")
                    assert call["params"]["url"] == event_report["events"][0]["announcement_url"]
                    await deliver({"id": call["id"], "result": {"isError": False}})
                    await frame.get_by_label("In-game date").fill("2026-03-12")
                    await frame.get_by_role("button", name="Show date").click()
                    await page.wait_for_function("calls.length===1")
                    call = await page.evaluate("calls.shift()")
                    assert call["params"] == {"name": "get_event_calendar", "arguments": {**event_request, "starting": "2026-03-12"}}
                    await deliver({"id": call["id"], "result": {"structuredContent": {**event_report, "starting": "2026-03-12", "events": event_report["events"][2:]}}})
                    await frame.get_by_text("From Mar 12, 2026").wait_for()
                    await frame.get_by_role("heading", name="1 published deadline in the next 7 game days.").wait_for()
                    assert await frame.get_by_role("heading", name="Sample reward week").count() == 0
                    await page.wait_for_function("updates.length===1")
                    assert await page.evaluate("updates.shift().params.structuredContent.event_calendar.starting") == "2026-03-12"
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": {
                        **event_report, "events": event_report["events"][3:], "total_matching": 5}}})
                    await frame.get_by_role("heading", name="See the published dates in this list.").wait_for()
                    assert not await week.is_visible()
                    assert not await frame.get_by_text("One listed event has no published end date.").is_visible()
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": {
                        **event_report, "events": event_report["events"][:1], "total_matching": 5, "week_deadline_count": 2}}})
                    await frame.get_by_role("heading", name="2 published deadlines in the next 7 game days.").wait_for()
                    assert await week.get_by_text("Showing 1 of 2 deadlines this week.").is_visible()
                    additional = [{"name": f"Extra deadline {index}", "ends": f"2026-03-{index:02}T00:00:00+08:00",
                                   "window": "listed_current"} for index in (11, 12, 13)]
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": {
                        **event_report, "events": event_report["events"] + additional, "week_deadline_count": 5}}})
                    await frame.get_by_role("heading", name="5 published deadlines in the next 7 game days.").wait_for()
                    assert await week.get_by_role("heading").all_text_contents() == [
                        "Sample short event", "Sample reward week", "Extra deadline 11",
                    ]
                    assert await frame.get_by_text("One listed event has no published end date.").is_visible()
                    await frame.get_by_text("More event windows", exact=True).click()
                    assert await frame.locator("#calendar-events").get_by_role("heading", name="Extra deadline 12").is_visible()
                    assert await frame.locator("#calendar-events").get_by_role("heading", name="Sample open festival").is_visible()
                    assert not failures, failures
                finally:
                    await context.close()


async def connection_browser_specimen(preview: Path | None = None):
    from playwright.async_api import async_playwright
    from petit_mcp.transfer import ingest_packet

    old = "2026-03-08T10:00:00Z"
    new = "2026-03-08T11:00:00Z"
    crop_end = int(datetime.fromisoformat("2026-03-08T11:01:00+00:00").timestamp())
    before = {"status": "has_observations", "planet_cards": [{"uid": "42", "server": "fixture",
        "complete_planet_card_at": old, "snapshot_observed_at": new, "source": "HoYoLAB Battle Chronicle",
        "section_readings": {"profile": {"observed_at": new, "source": "HoYoLAB Battle Chronicle"},
                             "neighbors": {"observed_at": old, "source": "HoYoLAB Planet Card"}}}], "market_views": {
            "shop": {"observed_at": old, "crops": {"period_expired": True}, "goods": {"period_expired": True},
                     "seeds": {"period_expired": False}},
            "crop_list": {"observed_at": old, "period_expired": True, "same_visit_as_shop": True},
            "seed_list": {"observed_at": old, "period_expired": True, "same_visit_as_shop": False}},
        "web_check_in_observed_at": old, "local_refresh": {}, "collector_refresh": {
             "planet_card": {"status": "regular_chrome_sign_in_required", "finished_at": new, "action": "Sign back in on the collector."},
             "web_check_in": {"status": "planet_card_unverified", "finished_at": new, "action": "Read the selected Planet Card."}},
        "refresh_options": {source: [{"tool": "refresh_player_data", "arguments": {"source": source}}]
                            for source in ("planet_card", "market", "web_check_in")},
        "coverage": "Saved readings do not establish a current login."}
    partial = {**before, "market_views": {**before["market_views"],
        "shop": {"observed_at": new, "crops": {"period_expired": False, "period_ends_unix": crop_end}},
        "crop_list": {"observed_at": new, "period_expired": False, "same_visit_as_shop": True}}}
    with TemporaryDirectory() as state:
        entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
        args = [entry, "serve"] if entry else ["-m", "petit_mcp.server"]
        params = StdioServerParameters(command=sys.executable, args=args, env={"PETIT_STATE_DIR": state})
        async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
            await client.initialize()
            tool = next(t for t in (await client.list_tools()).tools if t.name == "get_connection_status")
            assert tool.annotations.readOnlyHint
            resource = tool.meta["ui"]["resourceUri"]
            assert resource == "ui://petit-planet/connection-status-v1.html"
            html = (await client.read_resource(resource)).contents[0].text
            async with async_playwright() as pw:
                context = await pw.chromium.launch_persistent_context(str(Path(state) / "connection-browser"),
                    channel="msedge" if sys.platform == "win32" else "chrome", headless=True, viewport={"width": 390, "height": 844})
                try:
                    page = await context.new_page()
                    await page.clock.install(time=datetime.fromisoformat(new))
                    failures = []
                    page.on("pageerror", lambda error: failures.append(str(error)))
                    await page.set_content("""<style>body{margin:0}iframe{width:100%;height:100vh;border:0}</style>
                      <script>window.calls=[];window.updates=[];onmessage=e=>{const m=e.data;if(m.method==='ui/initialize')e.source.postMessage({
                      jsonrpc:'2.0',id:m.id,result:{hostCapabilities:{serverTools:{},updateModelContext:{structuredContent:{}}},hostContext:{theme:'light'}}},'*');
                      else if(m.method==='ui/notifications/initialized')window.ready=true;
                      else if(m.method==='tools/call')calls.push(m);else if(m.method==='ui/update-model-context')updates.push(m);
                      else if(m.method==='ui/notifications/size-changed')document.querySelector('iframe').style.height=m.params.height+'px';}
                      </script><iframe sandbox="allow-scripts allow-same-origin"></iframe>""")
                    iframe = page.locator("iframe")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", html)
                    await page.wait_for_function("window.ready")

                    async def deliver(message):
                        await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", **message})

                    async def reply(name, arguments, result):
                        await page.wait_for_function("calls.length===1")
                        call = await page.evaluate("calls.shift()")
                        assert call["params"] == {"name": name, "arguments": arguments}, call
                        await deliver({"id": call["id"], "result": {"structuredContent": result}})

                    await deliver({"method": "ui/notifications/tool-input", "params": {"arguments": {}}})
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": before}})
                    frame = page.frame_locator("iframe")
                    await frame.get_by_role("heading", name="Planet Card needs sign-in.").wait_for()
                    await frame.locator("#connection-overview").get_by_text("Last attempt needed sign-in", exact=True).wait_for()
                    card = frame.locator("#connection-overview li").filter(
                        has=frame.get_by_text("Planet Card", exact=True))
                    await card.get_by_text("1 hour old", exact=True).wait_for()
                    assert await card.locator("time").get_attribute("datetime") == old
                    assert await frame.locator("#connection-overview li").count() == 3
                    await frame.locator("#connection-overview").get_by_text("Waiting for Planet Card", exact=True).wait_for()
                    assert not await frame.locator("#connection-sources").is_visible()
                    assert await frame.get_by_text("Sign back in on the collector.", exact=True).is_visible()
                    if preview:
                        await frame.locator("main").screenshot(path=str(preview))
                    await frame.get_by_role("button", name="Reading details").click()
                    neighbor = frame.locator(".connection-record").filter(has_text="Neighbor list")
                    await neighbor.get_by_text("HoYoLAB Planet Card", exact=True).wait_for()
                    await frame.get_by_text("Different visit from shop", exact=False).wait_for()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    await frame.get_by_role("button", name="Refresh Starmigo market").click()
                    await reply("refresh_player_data", {"source": "market"}, {"source": "market", "status": "partial", "updated": ["shop", "crop_list"]})
                    await reply("get_connection_status", {}, partial)
                    await frame.get_by_text("New home reading confirmed. Some boards are still missing or from an earlier visit.").wait_for()
                    await page.wait_for_function("updates.length===1")
                    assert (await page.evaluate("updates.shift().params.structuredContent.connection_status.market_views.shop.observed_at")) == new
                    crop = frame.locator(".connection-record").filter(has_text="Home crop bids")
                    await crop.get_by_text("Period current at last check", exact=False).wait_for()
                    market = frame.locator("#connection-overview li").filter(has_text="Starmigo market")
                    await market.get_by_text("Just read", exact=True).wait_for()
                    await page.clock.fast_forward(61_000)
                    await crop.get_by_text("Expired", exact=False).wait_for(timeout=3000)
                    await market.get_by_text("1 min old", exact=True).wait_for(timeout=3000)
                    assert await market.locator("time").get_attribute("datetime") == new
                    await frame.locator("#connection-overview").get_by_text("Home crop bids expired", exact=True).wait_for()
                    assert await page.evaluate("calls.length") == 0
                    await frame.get_by_role("button", name="Refresh Planet Card").click()
                    await reply("refresh_player_data", {"source": "planet_card"}, {"source": "planet_card", "status": "regular_chrome_sign_in_required"})
                    await reply("get_connection_status", {}, partial)
                    await frame.get_by_text("Sign-in required. No new complete reading confirmed.").wait_for()
                    await frame.get_by_role("button", name="Check saved readings").click()
                    await reply("get_connection_status", {}, partial)
                    await frame.get_by_text("Saved reading dates checked.").wait_for()
                    grouped = {**before, "collector_refresh": {**before["collector_refresh"],
                        "market": {"status": "sign_in_required", "finished_at": new, "action": "Sign in to Starmigo."}},
                        "reconnect_actions": [{"attempts": "collector_refresh", "sources": ["planet_card", "market"],
                            "action": "Reconnect the Planet Card and Starmigo together."}]}
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": grouped}})
                    await frame.get_by_role("heading", name="Some sources need sign-in.").wait_for()
                    assert await frame.get_by_text("Reconnect the Planet Card and Starmigo together.", exact=True).is_visible()
                    assert await frame.locator("#connection-overview").get_by_text("Home crop bids expired", exact=True).is_visible()
                    recovered = {**grouped, "local_refresh": {
                        "market": {"status": "refreshed", "finished_at": "2026-03-08T11:02:00Z"}}}
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": recovered}})
                    await frame.get_by_role("heading", name="Planet Card needs sign-in.").wait_for()
                    assert await frame.get_by_text("Sign back in on the collector.", exact=True).is_visible()
                    assert await frame.get_by_text("Reconnect the Planet Card and Starmigo together.", exact=True).count() == 0
                    incomplete = {**recovered, "collector_refresh": {"market": grouped["collector_refresh"]["market"], "planet_card": {
                        "status": "no_complete_observation", "finished_at": new,
                        "action": "Check the selected planet and region on the collector.",
                    }}}
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": incomplete}})
                    await frame.get_by_role("heading", name="No complete Planet Card returned.").wait_for()
                    assert await frame.get_by_text("Check the selected planet and region on the collector.", exact=True).is_visible()
                    await deliver({"method": "ui/notifications/tool-result", "params": {
                        "structuredContent": {**incomplete, "local_refresh": {}}}})
                    await frame.get_by_role("heading", name="Starmigo market needs sign-in.").wait_for()
                    assert await frame.get_by_text("Sign in to Starmigo.", exact=True).is_visible()
                    assert await frame.get_by_text("Check the selected planet and region on the collector.", exact=True).is_visible()
                    missing_check_in = {**recovered,
                        "collector_refresh": {"web_check_in": {"status": "no_personal_reading", "finished_at": new,
                            "action": "Check for personal reward status on the rewards page."}}}
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": missing_check_in}})
                    await frame.get_by_role("heading", name="No personal web check-in returned.").wait_for()
                    check_in_row = frame.locator("#connection-overview li").filter(has_text="HoYoLAB web check-in")
                    assert await check_in_row.get_by_text("No personal reward status returned", exact=True).is_visible()
                    assert await check_in_row.locator("[data-known='true']").is_visible()
                    assert await frame.get_by_text("Check for personal reward status on the rewards page.", exact=True).is_visible()
                    newer = {**missing_check_in, "web_check_in_observed_at": "2026-03-08T11:03:00Z",
                        "collector_refresh": {"web_check_in": {**missing_check_in["collector_refresh"]["web_check_in"],
                                              "reading_after_attempt": True}}}
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": newer}})
                    await frame.get_by_role("heading", name="Here are your last saved readings.").wait_for()
                    await check_in_row.get_by_text("Newer reading saved", exact=True).wait_for()
                    assert await frame.locator("#connection-reconnect").is_hidden()

                    missing_market = {**before, "collector_refresh": {"market": {
                        "status": "no_complete_observation", "finished_at": new,
                        "action": "Open Starmigo and check that the home shop loads.",
                    }}}
                    await deliver({"method": "ui/notifications/tool-result", "params": {"structuredContent": missing_market}})
                    await frame.get_by_role("heading", name="No complete Starmigo market reading returned.").wait_for()
                    assert await market.get_by_text("No complete market reading returned", exact=True).is_visible()
                    assert await market.locator("[data-known='true']").is_visible()
                    assert await frame.get_by_text("Open Starmigo and check that the home shop loads.", exact=True).is_visible()

                    # Check the card with actual tool results while the fixture's shop and board advance separately.
                    path = Path(state)
                    ingest_packet({"format": "petit-readings-v1", "observations": [], "markets": {},
                                   "collector_refresh": {"market": {"status": "sign_in_required", "finished_at": new}}},
                                  path, from_pipe=True)
                    shop_at = "2026-03-08T11:00:30Z"
                    for kind, visit, stamp, heading in (
                        ("crop_list", "board-only", "2026-03-08T11:00:15Z", "Starmigo market needs sign-in."),
                        ("shop", "personal", shop_at, "Here are your last saved readings."),
                    ):
                        (path / f"{kind}.json").write_text(json.dumps({
                            "kind": kind, "source": "Starmigo", "visit": visit, "observed_at": stamp, "facts": {}}),
                            encoding="utf-8")
                        await frame.get_by_role("button", name="Check saved readings").click()
                        status = await client.call_tool("get_connection_status", {})
                        assert not status.isError, status.content
                        payload = status.structuredContent
                        assert payload and "market" in payload.get("collector_refresh", {}), payload
                        await reply("get_connection_status", {}, payload)
                        await frame.get_by_text("Saved reading dates checked.").wait_for()
                        assert await frame.locator("#connection-summary").text_content() == heading, payload
                    await market.get_by_text("Newer reading saved", exact=True).wait_for()
                    assert await market.locator("time").get_attribute("datetime") == shop_at
                    assert await frame.locator("#connection-reconnect").is_hidden()
                    await frame.get_by_text("Different visit from shop", exact=False).wait_for()
                    refresh = await client.call_tool("refresh_player_data", {"source": "market"})
                    assert not refresh.isError and refresh.structuredContent, refresh.content
                    assert refresh.structuredContent["source"] == "market"
                    assert refresh.structuredContent["status"] == "not_connected"
                    await page.set_viewport_size({"width": 900, "height": 844})
                    await deliver({"method": "ui/notifications/host-context-changed", "params": {"theme": "dark"}})
                    await frame.locator("html[style*='dark']").wait_for()
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    assert not failures, failures
                finally:
                    await context.close()


async def kept_page_browser_specimen(preview: Path | None = None):
    """The inline card uses real scoped MCP results, including the original image block."""
    from uuid import uuid4
    from playwright.async_api import async_playwright
    from test_journal_pages import GREEN_PNG, PNG

    with TemporaryDirectory() as state:
        entry = os.environ.get("PETIT_TEST_WINDOWS_ENTRY")
        args = [entry, "serve"] if entry else ["-m", "petit_mcp.server"]
        params = StdioServerParameters(command=sys.executable, args=args, env={"PETIT_STATE_DIR": state})
        async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
            await client.initialize()
            source, = (await client.read_resource("ui://petit-planet/kept-page-v1.html")).contents
            # The privacy check scans visible text, including dates that might contain a short number.
            key = {"entry_id": str(uuid4()), "planet": {"uid": "734619250887", "server": "fixture"}}
            words = {**key, "title": "First snow", "player_text": "Snow on the pear trees.",
                     "agent_note": "Footprints by the gate.", "pictures_base64": [PNG, GREEN_PNG]}
            save = await client.call_tool("remember_journal_page", words)
            receipt = save.structuredContent
            async with async_playwright() as pw:
                context = await pw.chromium.launch_persistent_context(str(Path(state) / "view-browser"),
                    channel="msedge" if sys.platform == "win32" else "chrome", headless=True,
                    viewport={"width": 390, "height": 844})
                try:
                    page = await context.new_page()
                    failures = []
                    page.on("pageerror", lambda error: failures.append(str(error)))
                    await page.set_content("""<style>body{margin:0}iframe{width:100%;height:100vh;border:0}</style>
                        <script>window.requests=[]; window.capabilities={serverTools:{},message:{text:{}}}; onmessage=e=>{const m=e.data;
                          if(m.method==='ui/initialize')e.source.postMessage({jsonrpc:'2.0',id:m.id,
                            result:{hostCapabilities:window.capabilities}},'*');
                          else if(m.method==='ui/notifications/initialized')window.ready=true;
                          else if(m.method==='tools/call')requests.push(m)};</script><iframe sandbox="allow-scripts allow-same-origin"></iframe>""")
                    iframe = page.locator("iframe")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source.text)
                    await page.wait_for_function("window.ready")
                    frame = page.frame_locator("iframe")

                    async def deliver(**message):
                        await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {"jsonrpc": "2.0", **message})

                    async def answer(name, arguments, *, denied=False, unavailable=False, changes=None):
                        await page.wait_for_function("requests.length === 1")
                        request = await page.evaluate("requests.shift()")
                        assert request["params"] == {"name": name, "arguments": arguments}, request
                        if denied:
                            await deliver(id=request["id"], error={"code": -32000, "message": "Fixture denied"})
                        else:
                            result = await client.call_tool(name, arguments)
                            assert bool(result.isError) == unavailable, result
                            reply = result.model_dump(mode="json", by_alias=True, exclude_none=True)
                            if changes:
                                reply["structuredContent"].update(changes)
                            await deliver(id=request["id"], result=reply)

                    async def open_saved(saved, *, denied=False):
                        target = {**key, "entry_id": saved["entry_id"]}
                        await answer("search_journal_pages", {**target, "limit": 1})
                        if saved.get("image_saved"):
                            await frame.get_by_text("Loading the saved original…").wait_for()
                            await answer("open_journal_picture", {**target, "expected_saved_at": saved["recorded_at"]}, denied=denied)

                    await deliver(method="ui/notifications/tool-result", params=save.model_dump(mode="json", by_alias=True))
                    await open_saved(receipt, denied=True)
                    await frame.get_by_text("The original picture could not be opened.", exact=False).wait_for()
                    await frame.get_by_text(words["player_text"], exact=True).wait_for()
                    await frame.get_by_text(words["agent_note"], exact=True).wait_for()
                    await frame.get_by_role("button", name="Open saved page").click()
                    await open_saved(receipt)
                    await frame.locator("#kept-original").wait_for(state="visible")
                    assert await frame.get_by_role("button", name="Open saved page").is_hidden()
                    assert await frame.locator("#kept-original").get_attribute("src") == "data:image/png;base64," + PNG
                    # Every ordered original can be opened in the card, and the last one returns to the first.
                    await frame.get_by_text("Original picture 1 of 2 · saved with this page", exact=True).wait_for()
                    for number, original in ((2, GREEN_PNG), (1, PNG)):
                        await frame.get_by_role("button", name="Next picture").click()
                        await answer("open_journal_picture", {**key, "expected_saved_at": receipt["recorded_at"],
                                                              **({"picture_number": number} if number > 1 else {})})
                        await frame.get_by_text(f"Original picture {number} of 2", exact=False).wait_for()
                        assert await frame.locator("#kept-original").get_attribute("src") == "data:image/png;base64," + original
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    view = {**key, "expected_saved_at": receipt["recorded_at"]}
                    opened = await client.call_tool("show_journal_page", view)
                    recalled = opened.model_dump(mode="json", by_alias=True)
                    # A connection that may only read has no use for the private choice.
                    await deliver(method="ui/notifications/tool-result", params=recalled)
                    await answer("show_journal_page", view, changes={"write_allowed": False})
                    await answer("open_journal_picture", {**key, "expected_saved_at": receipt["recorded_at"]})
                    await frame.get_by_text("From your journal.", exact=True).wait_for()
                    assert await frame.get_by_role("button", name="Keep just for me").is_hidden()
                    assert key["planet"]["uid"] not in await frame.locator("body").inner_text()
                    await deliver(method="ui/notifications/tool-result", params=recalled)
                    await answer("show_journal_page", view)
                    await answer("open_journal_picture", {**key, "expected_saved_at": receipt["recorded_at"]})
                    await frame.get_by_text("From your journal.", exact=True).wait_for()
                    assert await frame.get_by_role("button", name="Undo save").is_hidden()
                    assert await frame.get_by_role("heading", name=words["title"]).is_visible()
                    assert await frame.get_by_text(words["player_text"], exact=True).is_visible()
                    await frame.get_by_role("button", name="Next picture").click()
                    await answer("open_journal_picture", {**key, "expected_saved_at": receipt["recorded_at"], "picture_number": 2})
                    await frame.get_by_text("Original picture 2 of 2", exact=False).wait_for()
                    assert await frame.locator("#kept-original").get_attribute("src") == "data:image/png;base64," + GREEN_PNG
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    if preview is not None:
                        await frame.locator("main").screenshot(path=preview)
                    await page.set_viewport_size({"width": 720, "height": 844})
                    assert await frame.locator("body").evaluate("el=>el.scrollWidth <= window.innerWidth")
                    private = frame.get_by_role("button", name="Keep just for me")
                    await private.click()
                    request = {**key, "expected_saved_at": receipt["recorded_at"], "expected_storage": receipt["storage"]}
                    await answer("keep_journal_page_private", request, denied=True)
                    await frame.get_by_text("Couldn’t confirm the private choice.", exact=False).wait_for()
                    await private.click()
                    await answer("keep_journal_page_private", request)
                    await frame.get_by_text("Future assistant recall is off.", exact=False).wait_for()
                    assert await frame.locator("#kept-original").is_visible()
                    assert await frame.get_by_role("button", name="Just for me: on").is_disabled()
                    assert await frame.get_by_role("button", name="Undo save").is_hidden()
                    assert await frame.get_by_role("button", name="Next picture").is_hidden()
                    assert await frame.get_by_text(words["player_text"], exact=True).is_visible()
                    # A recalled card reopened after hiding does not revive its previous response.
                    await deliver(method="ui/notifications/tool-result", params=opened.model_dump(mode="json", by_alias=True))
                    await answer("show_journal_page", view, unavailable=True)
                    await frame.get_by_text("This earlier save could not be opened.", exact=False).wait_for()
                    assert await frame.get_by_text(words["title"], exact=True).count() == 0
                    assert await frame.get_by_text(words["player_text"], exact=True).count() == 0
                    assert await frame.locator("#kept-original").is_hidden()
                    # The prior receipt can arrive again, but the current search cannot rehydrate it.
                    await deliver(method="ui/notifications/tool-result", params=save.model_dump(mode="json", by_alias=True))
                    await answer("search_journal_pages", {**key, "limit": 1})
                    await frame.get_by_text("This earlier save could not be opened.", exact=False).wait_for()
                    assert await private.is_hidden()
                    assert await frame.locator("#kept-original").is_hidden()
                    assert await frame.get_by_text(words["player_text"], exact=True).count() == 0
                    # The normal text-only save still has its original scoped Undo and keep-again path.
                    next_key = {**key, "entry_id": str(uuid4())}
                    next_save = await client.call_tool("remember_journal_page", {**next_key, "player_text": "A second day"})
                    next_receipt = next_save.structuredContent
                    await deliver(method="ui/notifications/tool-result", params=next_save.model_dump(mode="json", by_alias=True))
                    await open_saved(next_receipt)
                    await frame.get_by_text("A second day", exact=True).wait_for()
                    await frame.get_by_role("button", name="Undo save").click()
                    await answer("undo_journal_save", {**next_key, "undo_id": next_receipt["undo_id"],
                        "expected_saved_at": next_receipt["recorded_at"]})
                    await frame.get_by_text("Save taken back.", exact=True).wait_for()
                    assert await frame.get_by_role("button", name="Keep it after all").is_visible()
                    assert await frame.get_by_text("A second day", exact=True).count() == 0
                    # A chat that only draws the card still says that a long page goes on.
                    await page.evaluate("window.ready=false; window.capabilities={}")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source.text)
                    await page.wait_for_function("window.ready")
                    recalled["structuredContent"]["text_preview"] = True
                    await deliver(method="ui/notifications/tool-result", params=recalled)
                    await frame.get_by_text("This is the beginning of a long page.", exact=False).wait_for()
                    await frame.get_by_text("This chat can’t show the picture.", exact=False).wait_for()
                    assert await frame.get_by_text(words["player_text"], exact=True).is_visible()
                    assert not failures, failures
                finally:
                    await context.close()


async def gift_surplus_browser_specimen():
    """Render the real offline sample sale through the typed planner card."""
    from playwright.async_api import async_playwright

    with TemporaryDirectory() as state:
        params = StdioServerParameters(command=sys.executable, args=["-m", "petit_mcp.stdio", "--sample"],
                                       env={"PETIT_STATE_DIR": state})
        async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
            await client.initialize()
            source = (await client.read_resource("ui://petit-planet/play-plan-v1.html")).contents[0].text
            options = {"uid": "42", "server": "sample", "minutes": 15,
                       "visits_since": "2026-12-31T10:00:00+00:00", "pack_round_gifts": True}
            plan = await client.call_tool("what_should_i_do_next", options)
            assert not plan.isError, plan.content

            async with async_playwright() as pw:
                context = await pw.chromium.launch_persistent_context(str(Path(state) / "view-browser"),
                    channel="msedge" if sys.platform == "win32" else "chrome", headless=True,
                    viewport={"width": 390, "height": 844})
                try:
                    page = await context.new_page()
                    await page.set_content("""<style>body{margin:0}iframe{width:100%;height:100vh;border:0}</style>
                        <script>window.requests=[]; window.capabilities={serverTools:{},message:{text:{}},updateModelContext:{structuredContent:{}}};
                        onmessage=e=>{const m=e.data;if(m.method==='ui/initialize')e.source.postMessage({
                          jsonrpc:'2.0',id:m.id,result:{hostCapabilities:capabilities}},'*');
                          else if(m.method==='ui/notifications/initialized')window.ready=true;
                          else if(['tools/call','ui/update-model-context','ui/message','ui/open-link'].includes(m.method))requests.push(m)}
                        </script><iframe sandbox="allow-scripts allow-same-origin"></iframe>""")
                    iframe = page.locator("iframe")
                    await iframe.evaluate("(f,html)=>f.srcdoc=html", source)
                    await page.wait_for_function("window.ready")
                    frame = page.frame_locator("iframe")
                    await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {
                        "jsonrpc": "2.0", "method": "ui/notifications/tool-input", "params": {"arguments": options}})
                    await iframe.evaluate("(f,m)=>f.contentWindow.postMessage(m,'*')", {
                        "jsonrpc": "2.0", "method": "ui/notifications/tool-result",
                        "params": {"structuredContent": plan.structuredContent}})
                    await frame.get_by_text("Gifts planned for 3 of 3 stops", exact=False).wait_for()
                    await frame.get_by_text("What to keep before selling").click()
                    bag = await frame.locator("#bag").inner_text()
                    assert "Wheat" in bag and "4" in bag and "3" in bag and "1 left after packing" in bag, bag
                    body = await frame.locator("body").inner_text()
                    assert "22 Dough" in body and "5 more than selling at home" in body, body
                    assert await frame.locator("html").evaluate("e => e.scrollWidth <= innerWidth")
                finally:
                    await context.close()


if __name__ == "__main__":
    asyncio.run(browser_specimen())
    asyncio.run(setup_browser_specimen())
    asyncio.run(gift_browser_specimen())
    asyncio.run(calendar_browser_specimen())
    asyncio.run(connection_browser_specimen())
    asyncio.run(kept_page_browser_specimen())
    asyncio.run(gift_surplus_browser_specimen())
