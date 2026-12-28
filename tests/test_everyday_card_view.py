"""Exercise the everyday MCP Apps resources in a synthetic assistant frame.

Run directly with the browser extra and the project's installed Chrome or Edge.
Pass a directory to keep screenshots of the exercised states.
"""

import asyncio
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

from petit_mcp import server


HOST = """
<style>body{margin:0}iframe{display:block;width:100%;height:100vh;border:0}</style>
<iframe title="Petit Planet answer"></iframe>
<script>
let ready = false;
let calls = [];
let capabilities = {serverTools:{}};
function deliver(message) {
  document.querySelector("iframe").contentWindow.postMessage({jsonrpc:"2.0", ...message}, "*");
}
window.addEventListener("message", ({data}) => {
  if (data.method === "ui/initialize") deliver({id:data.id, result:{hostCapabilities:capabilities}});
  if (data.method === "ui/notifications/initialized") ready = true;
  if (data.method === "tools/call") calls.push(data);
  if (data.method === "ui/notifications/size-changed") {
    document.querySelector("iframe").style.height = data.params.height + "px";
  }
});
</script>
"""


async def browser_specimen(preview: Path | None = None):
    from playwright.async_api import async_playwright, expect

    tools = {tool.name: tool for tool in await server.mcp.list_tools()}
    if preview:
        preview.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory() as profile:
        async with async_playwright() as pw:
            context = await pw.chromium.launch_persistent_context(profile, headless=True,
                channel="msedge" if sys.platform == "win32" else "chrome",
                viewport={"width": 390, "height": 860}, locale="en-US", timezone_id="UTC")
            try:
                page = await context.new_page()
                page.set_default_timeout(5_000)
                errors = []
                page.on("pageerror", lambda error: errors.append(str(error)))
                await page.clock.install(time="2026-12-28T19:00:00Z")
                await page.set_content(HOST)
                iframe = page.locator("iframe")
                card = page.frame_locator("iframe")
                heading = card.get_by_role("heading", level=1)

                async def show(name, data, args=None, *, calls=True):
                    uri = tools[name].meta["ui"]["resourceUri"]
                    resource, = await server.mcp.read_resource(uri)
                    await page.evaluate("canCall => { ready=false; capabilities=canCall ? {serverTools:{}} : {}; }", calls)
                    await iframe.evaluate("(node, html) => node.srcdoc = html", resource.content)
                    await page.wait_for_function("ready")
                    await page.evaluate("args => deliver({method:'ui/notifications/tool-input', params:{arguments:args}})", args or {})
                    await page.evaluate("data => deliver({method:'ui/notifications/tool-result', params:{structuredContent:data}})", data)

                async def request(name, args, data=None):
                    await page.wait_for_function("calls.length === 1")
                    message = await page.evaluate("calls.shift()")
                    assert message["params"] == {"name": name, "arguments": args}, message
                    reply = {"result": {"structuredContent": data}} if data else {"error": {"code": -32603, "message": "Fixture failed"}}
                    await page.evaluate("reply => deliver(reply)", {"id": message["id"], **reply})

                async def picture(name):
                    assert await iframe.evaluate(
                        "f => f.contentDocument.documentElement.scrollWidth <= f.clientWidth"), name
                    if preview:
                        await card.locator("main").screenshot(path=preview / f"{name}.png")

                planet = {"uid": "42", "server": "sample"}
                observed = "2026-12-20T12:00:00Z"
                ends = 1798484460  # 19:01 UTC on the fixture's day
                catches = {"status": "ok", "role": planet, "observed_at": observed, "retrieval": "saved_copy",
                    "asked": {"habitat": "River", "planet_hour": 19}, "matching": 4, "next_offset": 3,
                    "creatures": [
                        {"id": "critter.1", "name": "Lantern Minnow", "fit": "listed",
                         "you": {"status": "new_to_you", "evidence": [{"kind": "wanted", "observed_at": observed}]}},
                        {"id": "critter.2", "name": "Pebble Darter", "fit": "unconfirmed", "you": {"status": "unknown"}},
                        {"id": "critter.3", "name": "Copper Eel", "you": {"status": "donated"}},
                    ]}
                catch_args = {"planet": planet, "language": "eng", "limit": 3, "planet_hour": 19}
                await show("find_what_to_catch", catches, catch_args)
                await expect(card.get_by_role("heading", name="Still needed")).to_be_visible()
                await expect(card.get_by_role("heading", name="No saved mark")).to_be_visible()
                await expect(card.get_by_role("heading", name="Already discovered or donated")).to_be_visible()
                await expect(card.get_by_text("Saved reference · Dec 20")).to_be_visible()
                await picture("catches-collection-light-390")
                await page.keyboard.press("Tab")
                await expect(card.get_by_role("button", name="Record Lantern Minnow as caught")).to_be_focused()
                await card.get_by_role("spinbutton", name="Game hour").fill("20")
                await card.get_by_label("Weather").select_option("rain")
                await card.get_by_role("button", name="Check these conditions").press("Enter")
                await request("find_what_to_catch", {**catch_args, "planet_hour": 20, "weather": "rain", "offset": 0},
                    {**catches, "asked": {"planet_hour": 20, "weather": "rain"}})
                await expect(heading).to_be_focused()
                await card.get_by_role("button", name="Next catch page").click()
                await request("find_what_to_catch", {**catch_args, "planet_hour": 20, "weather": "rain", "offset": 3})
                await expect(card.get_by_role("status").filter(has_text="previous answer")).to_be_visible()
                await card.get_by_role("button", name="Next catch page").click()
                await request("find_what_to_catch", {**catch_args, "planet_hour": 20, "weather": "rain", "offset": 3},
                    {**catches, "creatures": catches["creatures"][:1], "next_offset": None})
                await expect(card.get_by_role("button", name="Next catch page")).to_have_count(0)
                await card.get_by_role("button", name="Record Lantern Minnow as caught").click()
                await request("record_catch", {"planet": planet, "names": ["Lantern Minnow"], "language": "eng"},
                    {"status": "ok", "planet": planet, "catches": [
                        {"catalogue_id": "critter.1", "name": "Lantern Minnow", "status": "discovered"}]})
                await expect(card.get_by_role("status").filter(has_text="Recorded Lantern Minnow")).to_be_visible()
                await expect(card.get_by_role("button", name="Update collection marks")).to_be_visible()
                await show("find_what_to_catch", {"status": "ok", "creatures": []}, calls=False)
                await expect(heading).to_have_text("No catches on this page")
                await expect(card.get_by_text("Choose a planet in chat")).to_be_visible()
                assert await card.get_by_role("button").count() == 0

                await show("browse_shops", {"status": "no_listed_match", "action": "Answer with its cost.", "houses": [
                    {"house": "Sample Cottage", "home_rating": 350, "cost": [{"name": "Dough", "quantity": 5000}],
                     "build_days": 1, "interior": "10 x 10 tiles", "storage": 150}]})
                await expect(heading).to_have_text("Houses you can order")
                await expect(card.get_by_text("5,000 Dough")).to_be_visible()
                await expect(card.get_by_text("Home Rating 350 needed")).to_be_visible()
                await expect(card.get_by_text("Answer with its cost")).to_have_count(0)
                await picture("shops-house-light-390")
                await show("browse_shops", {"status": "no_listed_match", "in_catalogue": [{"name": "Moss Bench"}],
                    "action": "Ask whether the player means one of these."})
                await expect(card.get_by_text("Similar names in the catalogue · Moss Bench")).to_be_visible()
                await expect(card.get_by_text("Ask whether the player")).to_have_count(0)
                await show("find_what_to_catch", {"status": "ok", "creatures": [],
                    "islets_only": "3 only on Starsea islets. Use plan_starsea_voyage to choose one."})
                await expect(card.get_by_text("3 only on Starsea islets. Ask your assistant which islet to visit.")).to_be_visible()

                purse = {"status": "known", "amount": 500, "currency": "Footprint", "observed_at": observed,
                    "source": "Saved balance"}
                shop = {"status": "ok", "budget": purse, "next_offset": 2, "entries": [
                    {"shop": "Sample Square", "name": "Paper Lantern", "price": 320, "currency": "Footprint",
                     "home_sighting": {"observed_at": observed, "period_ends_unix": ends, "source": "Starmigo"}}],
                    "conditional_offers": [{"shop": "Sample Pop-up", "name": "Pearl Lamp", "temporary": True}],
                    "unread_shelf": "The sample voucher shelf could not be read."}
                await page.set_viewport_size({"width": 740, "height": 860})
                await page.emulate_media(color_scheme="dark", reduced_motion="reduce")
                await show("browse_shops", shop, {"currency": "Footprint", "shop_label": "sample"})
                await expect(card.get_by_text("Price unknown", exact=True)).to_be_visible()
                await expect(card.get_by_text("End time unconfirmed")).to_be_visible()
                await expect(card.get_by_text("Recorded shelf refresh · Dec 28, 2026, 7:01 PM")).to_be_visible()
                await picture("shops-conditions-dark-740")
                await card.get_by_role("spinbutton", name="Budget").fill("200")
                await card.get_by_role("button", name="Check budget").press("Enter")
                await request("browse_shops", {"currency": "Footprint", "shop_label": "sample", "budget": 200, "offset": 0},
                    {**shop, "status": "nothing_within_budget", "entries": [], "conditional_offers": [],
                     "budget": {**purse, "amount": 200}, "next_offset": None})
                await expect(heading).to_have_text("Nothing listed within this budget")
                await show("browse_shops", shop)
                await expect(card.get_by_text("Recorded shelf refresh")).to_be_visible()
                await page.clock.fast_forward(62_000)
                await expect(card.get_by_text("Saved shelf period ended")).to_be_visible()
                await picture("shops-shelf-ended-dark-740")

                await page.clock.set_fixed_time("2026-12-28T19:00:00Z")
                dough = {"minutes": 15, "role": planet, "market": {"period_ends_unix": ends}, "sell": [
                    {"name": "Sample Wheat", "unit_dough": 17, "price": "visit", "quantity": 3, "observed_at": observed}],
                    "catch": [{"name": "Copper Eel", "one_star_dough": 90}],
                    "gather": [{"name": "River Ore", "normal_dough": 15}],
                    "cook_instead": [{"recipe_id": "recipe.1", "name": "Pear Tart", "raw_dough": 32,
                                      "cooking_sale": {"dish_dough": [34, 40]}}]}
                await show("plan_earn_dough", dough, {"minutes": 15})
                await expect(card.get_by_text("About 34–40 Dough per dish")).to_be_visible()
                await expect(card.get_by_text("17 Dough each · Bid ends Dec 28, 2026, 7:01 PM")).to_be_visible()
                await picture("dough-comparison-dark-740")
                await page.clock.set_fixed_time("2026-12-28T19:02:00Z")
                await iframe.evaluate("f => f.contentDocument.dispatchEvent(new Event('visibilitychange'))")
                await expect(card.get_by_text("Bid expired · Was 17 Dough each")).to_be_visible()
                await show("plan_earn_dough", {"incomplete": "Some tables failed.", "unavailable": ["critter"], "gather": dough["gather"]})
                await expect(card.get_by_text("Some tables failed. Unavailable: critter.")).to_be_visible()
                await expect(card.get_by_text("River Ore")).to_be_visible()

                await page.clock.set_fixed_time("2026-12-28T19:00:00Z")
                await page.set_viewport_size({"width": 320, "height": 860})
                await page.emulate_media(color_scheme="light")
                reset = {"local_timezone": "Europe/Berlin", "minutes_available": 10,
                    "reset": {"next_local": "2026-12-28T20:01:00+01:00", "basis": "player_report"},
                    "actions": [{"action": "Recheck the sample crop bid.", "deadline_local": "2026-12-28T20:00:30+01:00"},
                                {"action": "Check the sample garden.", "deadline_local": "2026-12-28T20:01:00+01:00"},
                                {"action": "Look for unclaimed rewards."}]}
                await show("plan_before_reset", reset, {"minutes": 10})
                await expect(heading).to_contain_text("8:01 PM")
                items = await card.locator("ol > li").all_inner_texts()
                assert [line.splitlines()[0] for line in items] == [step["action"] for step in reset["actions"]]
                await expect(card.get_by_text("Deadline unknown")).to_be_visible()
                assert "listitem:" in await card.get_by_role("list").aria_snapshot()
                await picture("reset-deadline-order-light-320")
                await page.clock.set_fixed_time("2026-12-28T19:02:00Z")
                await iframe.evaluate("f => f.contentDocument.dispatchEvent(new Event('visibilitychange'))")
                await expect(heading).to_contain_text("Reset passed")
                await expect(card.get_by_text("Deadline passed")).to_have_count(2)
                await picture("reset-deadlines-passed-light-320")
                await show("plan_before_reset", {"actions": reset["actions"][-1:]}, calls=False)
                await expect(heading).to_have_text("Reset time unknown")
                assert not errors, errors
            finally:
                await context.close()


if __name__ == "__main__":
    asyncio.run(browser_specimen(Path(sys.argv[1]) if len(sys.argv) > 1 else None))
