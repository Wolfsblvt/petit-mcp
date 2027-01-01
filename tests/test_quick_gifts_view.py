"""Exercise the quick gift MCP App through its registered local tool and resource."""

import asyncio
import os
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

from petit_mcp import server


HOST = """
<style>body{margin:0}iframe{display:block;width:100%;height:100vh;border:0}</style>
<iframe title="Quick Neighbor gift"></iframe>
<script>
let ready = false;
let hostCapabilities = {serverTools:{},openLinks:true};
const calls = [];
const opened = [];
function deliver(message) {
  document.querySelector("iframe").contentWindow.postMessage({jsonrpc:"2.0", ...message}, "*");
}
window.addEventListener("message", ({data}) => {
  if (data.method === "ui/initialize") deliver({id:data.id, result:{hostCapabilities}});
  if (data.method === "ui/notifications/initialized") ready = true;
  if (data.method === "tools/call") calls.push(data);
  if (data.method === "ui/open-link") opened.push(data);
  if (data.method === "ui/notifications/size-changed") {
    document.querySelector("iframe").style.height = data.params.height + "px";
  }
});
</script>
"""


async def quick_gift_browser_specimen():
    from playwright.async_api import async_playwright

    tools = {tool.name: tool for tool in await server.mcp.list_tools()}
    tool = tools["find_easy_neighbor_gifts"]
    assert tool.meta["ui"]["resourceUri"] == "ui://petit-planet/quick-gifts-v1.html"
    resource, = await server.mcp.read_resource(tool.meta["ui"]["resourceUri"])

    with (TemporaryDirectory() as profile, TemporaryDirectory() as state,
          patch.dict(os.environ, {"PETIT_STATE_DIR": state})):
        async with async_playwright() as pw:
            context = await pw.chromium.launch_persistent_context(profile, headless=True,
                channel="msedge" if sys.platform == "win32" else "chrome",
                viewport={"width": 320, "height": 740}, timezone_id="Pacific/Honolulu")
            try:
                page = await context.new_page()
                page.set_default_timeout(5_000)
                errors = []
                page.on("pageerror", lambda error: errors.append(error.stack or str(error)))
                await page.set_content(HOST)
                iframe = page.locator("iframe")
                card = page.frame_locator("iframe")
                await iframe.evaluate("(node, html) => node.srcdoc = html", resource.content)
                await page.wait_for_function("ready")

                async def call_tool(name, arguments):
                    _, report = await server.mcp.call_tool(name, arguments)
                    assert report["status"] == "ok", report
                    return report

                async def deliver_result(report):
                    await page.evaluate("report => deliver({method:'ui/notifications/tool-result', params:{structuredContent:report}})", report)

                async def exercise(language):
                    start = {"neighbor": "Manna", "language": language}
                    await page.evaluate("args => deliver({method:'ui/notifications/tool-input', params:{arguments:args}})", start)
                    await deliver_result(await call_tool("find_easy_neighbor_gifts", start))
                    await card.get_by_role("heading", name="Weiße Blume" if language == "deu" else "White Flower").wait_for()
                    assert await card.locator("#quick-neighbor-choice").input_value() == "Manna"
                    assert await card.locator("#quick-neighbor-choice").evaluate(
                        "el => Boolean(el.compareDocumentPosition(document.querySelector('#quick-answer')) & Node.DOCUMENT_POSITION_FOLLOWING)")
                    reaction = "Beliebte Kategorie" if language == "deu" else "Liked category"
                    assert await card.locator("#quick-reaction").get_by_text(reaction, exact=True).is_visible()
                    assert await card.get_by_text("your bag" if language == "eng" else "Rucksack", exact=False).is_visible()
                    assert await iframe.evaluate("f => f.contentDocument.documentElement.scrollWidth <= f.clientWidth")
                    sources = card.locator("#quick-sources")
                    if not await sources.evaluate("el => el.open"):
                        await sources.locator("summary").click()
                    source = card.locator("#quick-sources button").first
                    await source.click()
                    await page.wait_for_function("opened.length === 1")
                    link = await page.evaluate("opened.shift()")
                    assert link["method"] == "ui/open-link" and link["params"]["url"].startswith("https://")
                    assert await card.locator("#quick-neighbor-choice").is_disabled()
                    await page.evaluate("id => deliver({id, result:{}})", link["id"])

                    await card.locator("#quick-neighbor-choice").select_option("Yunguo")
                    await page.wait_for_function("calls.length === 1")
                    request = await page.evaluate("calls.shift()")
                    assert await source.is_disabled()
                    await source.evaluate("button => button.click()")
                    expected = {"neighbor": "Yunguo", "language": language}
                    assert request["params"] == {"name": "find_easy_neighbor_gifts", "arguments": expected}
                    switched = await call_tool("find_easy_neighbor_gifts", expected)
                    await page.evaluate("reply => deliver({id:reply.id, result:{structuredContent:reply.report}})",
                                        {"id": request["id"], "report": switched})
                    await card.get_by_role("heading", name="Apple" if language == "eng" else "Apfel").wait_for()
                    assert await card.locator("#quick-neighbor-choice").is_enabled()
                    assert await card.locator("#quick-sources button").first.is_enabled()
                    assert await page.evaluate("opened.length === 0")
                    await card.locator("#quick-feedback").get_by_text(
                        "Showing gifts for Yunguo." if language == "eng" else "Geschenke für Yunguo werden angezeigt.", exact=True).wait_for()
                    reaction = "Exact favorite · loved" if language == "eng" else "Exakter Favorit · geliebt"
                    assert await card.locator("#quick-reaction").get_by_text(reaction, exact=True).is_visible()
                    assert await card.get_by_text("Normal sale value: 2 Dough." if language == "eng" else "Normaler Verkaufswert: 2 Moneten.", exact=True).is_visible()
                    assert await iframe.evaluate("f => f.contentDocument.documentElement.scrollWidth <= f.clientWidth")

                await exercise("eng")
                await exercise("deu")
                await exercise_failed_switch(page, iframe, card, deliver_result)
                planet = {"uid": "42", "server": "garden"}
                await server.mcp.call_tool("record_neighbor_visit", {
                    **planet, "name": "Manna", "gift": "White Flower", "gifted_on": "2026-03-08",
                    "time_zone": "America/New_York", "note": "Manna mentioned a lamp."})
                await server.mcp.call_tool("record_neighbor_visit", {
                    **planet, "name": "Manna", "visited_at": "2026-03-08T06:00:00Z",
                    "note": "Manna asked about the orchard."})
                for language in ("eng", "deu"):
                    await exercise_recorded_notes(page, card, call_tool, deliver_result, language)
                assert await iframe.evaluate("f => f.contentDocument.documentElement.scrollWidth <= f.clientWidth")
                prep = {"neighbor": "Msafiri", "language": "deu", "planet": {"uid": "42", "server": "garden"},
                        "selected_gifts": [{"id": "recipe.2010311", "quantity": 3},
                                           {"id": "forage.30161", "quantity": 2}]}
                await page.evaluate("args => deliver({method:'ui/notifications/tool-input', params:{arguments:args}})", prep)
                await deliver_result(await call_tool(tool.name, prep))
                await card.locator("#quick-prep").get_by_text("3 × Saftige Fruchtspieße").wait_for()
                assert await card.get_by_text("6 × Frucht").is_visible()
                apples = card.locator("#quick-prep li").filter(has_text="2 × Apfel")
                assert await apples.get_by_text("Schüttle einen Apfelbaum", exact=False).is_visible()
                assert await iframe.evaluate("f => f.contentDocument.documentElement.scrollWidth <= f.clientWidth")
                assert await card.locator("#quick-note").is_hidden()
                await card.locator("#quick-neighbor-choice").select_option("Manna")
                await page.wait_for_function("calls.length === 1")
                request = await page.evaluate("calls.shift()")
                assert request["params"]["arguments"] == {"neighbor": "Manna", "language": "deu"}
                reply = await call_tool(tool.name, request["params"]["arguments"])
                await page.evaluate("r => deliver({id:r.id, result:{structuredContent:r.report}})",
                                    {"id": request["id"], "report": reply})
                await card.locator("#quick-prep").wait_for(state="hidden")
                await exercise_unknown_name(page, card)
                await exercise_without_card_tools(page, iframe, card, resource.content, deliver_result)
                assert not errors, errors
            finally:
                await context.close()


async def exercise_recorded_notes(page, card, call_tool, deliver_result, language):
    planet = {"uid": "42", "server": "garden"}
    args = {"neighbor": "Manna", "language": language, "planet": planet, "local_timezone": "Pacific/Honolulu"}
    tool = "find_easy_neighbor_gifts"
    await page.evaluate("args => deliver({method:'ui/notifications/tool-input', params:{arguments:args}})", args)
    await deliver_result(await call_tool(tool, args))
    note = card.locator("#quick-note")
    await note.get_by_text("Manna mentioned a lamp.", exact=False).wait_for()
    rendered = await note.inner_text()
    assert ("Mar 8, 2026" if language == "eng" else "08.03.2026") in rendered
    assert ("date only" if language == "eng" else "nur Datum") in rendered
    assert "America/New_York" in rendered
    assert "Manna asked about the orchard." in rendered
    assert "Pacific/Honolulu" in rendered
    assert ("Which note came last is unclear." if language == "eng" else
            "Die Reihenfolge deiner Notizen ist unklar.") in rendered

    for neighbor in ("Yunguo", "Manna"):
        await card.locator("#quick-neighbor-choice").select_option(neighbor)
        await page.wait_for_function("calls.length === 1")
        request = await page.evaluate("calls.shift()")
        expected = {**args, "neighbor": neighbor}
        assert request["params"] == {"name": tool, "arguments": expected}
        report = await call_tool(tool, expected)
        await page.evaluate("reply => deliver({id:reply.id, result:{structuredContent:reply.report}})",
                            {"id": request["id"], "report": report})
        if neighbor == "Yunguo":
            await note.wait_for(state="hidden")
            assert not await note.inner_text()
        else:
            await note.wait_for()
            assert await note.inner_text() == rendered


async def exercise_failed_switch(page, iframe, card, deliver_result):
    args = {"neighbor": "Manna", "language": "eng", "planet": {"uid": "42", "server": "garden"},
            "local_timezone": "Europe/Berlin"}
    report = {"status": "ok", "neighbor": "Manna", "first_pick": {
        "item": "Honey Cake", "basis": "exact", "reaction": "loved", "how": "Cook one cake.",
        "why": "An exact favorite.", "sources": ["https://example.com/gift-guide"]},
        "alternatives": [
            {"item": "Yellow Flower", "basis": "category", "reaction": "liked", "how": "Pick one.",
             "why": "Yellow is a listed color category."},
            {"item": "Sample dish", "basis": "guide_only", "reaction": "guide_only", "how": "Check first.",
             "why": "A community guide suggests it."}],
        "other_neighbors": [{"neighbor": "Yunguo", "first_pick": "Apple"}],
        "last_visit_note": {"note": "Manna likes the cake warm.", "visited_at": "2026-02-28T23:05:00Z",
                            "local_date": "2026-03-01", "local_timezone": "Europe/Berlin"}}
    await page.evaluate("args => deliver({method:'ui/notifications/tool-input', params:{arguments:args}})", args)
    await deliver_result(report)
    await card.get_by_role("heading", name="Honey Cake").wait_for()
    assert await card.locator("#quick-reaction").get_by_text("Exact favorite · loved", exact=True).is_visible()
    assert await card.get_by_text("Liked category", exact=True).is_visible()
    assert await card.get_by_text("Community guide tip · reaction unlisted", exact=True).is_visible()
    note = card.locator("#quick-note")
    assert "Mar 1, 2026" in await note.inner_text()
    assert await note.evaluate(
        "el => Boolean(el.compareDocumentPosition(document.querySelector('#quick-list')) & Node.DOCUMENT_POSITION_FOLLOWING)")
    assert await note.get_by_text("Manna likes the cake warm.", exact=False).is_visible()

    await card.locator("#quick-neighbor-choice").select_option("Yunguo")
    await page.wait_for_function("calls.length === 1")
    request = await page.evaluate("calls.shift()")
    assert request["params"] == {"name": "find_easy_neighbor_gifts", "arguments": {
        **args, "neighbor": "Yunguo"}}
    await page.evaluate("id => deliver({id, error:{code:-32603, message:'fixture failure'}})", request["id"])
    await card.locator("#quick-feedback").get_by_text("Couldn’t confirm Yunguo. Still showing gifts for Manna.", exact=True).wait_for()
    assert await card.locator("#quick-neighbor").get_by_text("Gifts for Manna", exact=True).is_visible()
    assert await card.locator("#quick-neighbor-choice").input_value() == "Manna"
    assert await card.locator("#quick-sources button").first.is_enabled()
    assert await note.get_by_text("Manna likes the cake warm.", exact=False).is_visible()

    await card.locator("#quick-neighbor-choice").select_option("Yunguo")
    await page.wait_for_function("calls.length === 1")
    request = await page.evaluate("calls.shift()")
    next_report = {"status": "ok", "neighbor": "Yunguo", "first_pick": {
        "item": "Apple", "basis": "exact", "reaction": "loved", "how": "Pick an apple.",
        "why": "A listed favorite."}, "alternatives": [],
        "other_neighbors": [{"neighbor": "Manna", "first_pick": "Honey Cake"}]}
    await page.evaluate("reply => deliver({id:reply.id, result:{structuredContent:reply.report}})",
                        {"id": request["id"], "report": next_report})
    await card.get_by_role("heading", name="Apple").wait_for()
    assert await card.locator("#quick-neighbor-choice").input_value() == "Yunguo"
    assert await card.locator("#quick-note").is_hidden()


async def exercise_unknown_name(page, card):
    args = {"neighbor": "Yun", "language": "eng"}
    await page.evaluate("args => deliver({method:'ui/notifications/tool-input', params:{arguments:args}})", args)
    _, report = await server.mcp.call_tool("find_easy_neighbor_gifts", args)
    await page.evaluate("report => deliver({method:'ui/notifications/tool-result', params:{structuredContent:report}})", report)
    await card.locator("#status").get_by_text("I couldn’t match", exact=False).wait_for()
    assert await card.locator("#status").get_by_text("Manna", exact=False).is_visible()


async def exercise_without_card_tools(page, iframe, card, source, deliver_result):
    await page.evaluate("() => { ready=false; hostCapabilities={}; }")
    await iframe.evaluate("(node, html) => node.srcdoc = html", source)
    await page.wait_for_function("ready")
    args = {"neighbor": "Manna", "language": "eng"}
    report = {"status": "ok", "neighbor": "Manna", "first_pick": {
        "item": "Apple", "basis": "exact", "reaction": "loved", "how": "Pick an apple.",
        "why": "A listed favorite."}, "alternatives": [],
        "other_neighbors": [{"neighbor": "Yunguo", "first_pick": "Apple"}]}
    await page.evaluate("args => deliver({method:'ui/notifications/tool-input', params:{arguments:args}})", args)
    await deliver_result(report)
    await card.get_by_role("heading", name="Apple").wait_for()
    await card.locator("#quick-neighbor-choice").select_option("Yunguo")
    await card.locator("#quick-feedback").get_by_text("Ask your assistant for gifts for Yunguo", exact=False).wait_for()
    assert await card.locator("#quick-neighbor").get_by_text("Gifts for Manna", exact=True).is_visible()
    assert await card.locator("#quick-neighbor-choice").input_value() == "Manna"


if __name__ == "__main__":
    asyncio.run(quick_gift_browser_specimen())
