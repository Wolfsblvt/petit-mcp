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
<iframe title="Petit Planet answer" sandbox="allow-scripts allow-same-origin"></iframe>
<script>
let ready = false;
let calls = [];
let said = [];
let capabilities = {serverTools:{}};
function deliver(message) {
  document.querySelector("iframe").contentWindow.postMessage({jsonrpc:"2.0", ...message}, "*");
}
window.addEventListener("message", ({data}) => {
  if (data.method === "ui/initialize") deliver({id:data.id, result:{hostCapabilities:capabilities}});
  if (data.method === "ui/notifications/initialized") ready = true;
  if (data.method === "tools/call") calls.push(data);
  if (data.method === "ui/message") said.push(data.params);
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

                async def show(name, data, args=None, *, calls=True, talks=False):
                    uri = tools[name].meta["ui"]["resourceUri"]
                    resource, = await server.mcp.read_resource(uri)
                    await page.evaluate("can => { ready=false; capabilities=can; }",
                                        {**({"serverTools": {}} if calls else {}), **({"message": {"text": {}}} if talks else {})})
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
                await card.get_by_text("1 more catch", exact=True).press("Enter")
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
                await show("find_what_to_catch", {**catches, "gone_next_season": {"after": "winter"}}, catch_args)
                await expect(heading).to_have_text("Gone when winter ends")
                leaving = [{"id": f"critter.{n}", "name": f"Snow Fish {n}", "fit": "listed", "sell_price": 40 + n, "habitat": "Sea",
                            "windows": [{"regions": ["Hexia", "Taffeh", "Starsea"], "seasons": ["winter"], "hours": [[18, 6]],
                                         "weather": ["snow"]}]} for n in range(8)]
                await show("find_what_to_catch", {"status": "ok", "asked": {"season": "winter"}, "matching": 34, "next_offset": 8,
                                                  "gone_next_season": {"after": "winter"}, "creatures": leaving}, {"limit": 8})
                await expect(card.get_by_role("listitem").first).to_have_text("Snow Fish 040 DoughSea · 18:00–6:00 · snow")
                await expect(card.get_by_role("heading", name="No saved mark")).to_have_count(0)
                await card.get_by_text("31 more catches", exact=True).press("Enter")
                await picture("catches-leaving-390")
                # Ranked by price, the heading no longer names the season, so the line below it does.
                await show("find_what_to_catch", {"status": "ok", "asked": {"season": "winter"}, "matching": 8, "next_offset": None,
                                                  "ranked_by": "normal_shop_price", "gone_next_season": {"after": "winter"},
                                                  "creatures": leaving}, {"limit": 8})
                await expect(heading).to_have_text("Highest known shop prices")
                await expect(card.locator("#answer-context")).to_contain_text("winter")
                uncertain = [{"id": f"critter.{n}", "name": f"Maybe Fish {n}", "fit": "unconfirmed",
                              "you": {"status": "new_to_you"}} for n in range(3)]
                there = [{"id": "critter.8", "name": "Night Fish", "fit": "open", "you": {"status": "unknown"},
                          "windows": [{"regions": ["Hexia"], "hours": [[18, 6]]}, {"regions": ["Starsea"], "hours": [[6, 18]]}]},
                         {"id": "critter.9", "name": "Season Fish", "fit": "listed", "also_needs": ["season", "weather"],
                          "you": {"status": "unknown"}, "windows": [{"seasons": ["summer"], "hours": [[18, 6]], "weather": ["rain"]}]}]
                await show("find_what_to_catch", {**catches, "matching": 5, "next_offset": None, "creatures": uncertain + there}, catch_args)
                night = card.get_by_role("listitem").filter(has_text="Night Fish")
                await expect(night).to_contain_text("Hexia · 18:00–6:00 / Starsea · 6:00–18:00")
                await expect(night).not_to_contain_text("Any season")
                await expect(card.get_by_role("listitem").filter(has_text="Season Fish")).to_contain_text("if the season and weather fit")
                await expect(card.get_by_text("Maybe Fish 0", exact=True)).to_be_visible()
                await expect(card.get_by_text("Maybe Fish 1", exact=True)).not_to_be_visible()
                await show("find_what_to_catch", {"status": "ok", "creatures": []}, calls=False)
                await expect(heading).to_have_text("No catches on this page")
                await expect(card.get_by_text("Choose a planet in chat")).to_be_visible()
                assert await card.get_by_role("button").count() == 0

                await page.set_viewport_size({"width": 390, "height": 860})
                paid_catches = {**catches, "ranked_by": "normal_shop_price", "role": {"uid": "42", "server": "os_euro"},
                    "asked": {"kind": "fish", "season": "winter", "planet_hour": 5},
                    "server_clock": {"game_server": "europe", "server_time": "2026-12-29T05:40+01:00",
                                     "holds_until": "2026-12-29T06:00+01:00"},
                    "price_basis": "Listed normal shop price in Dough for a one-star catch.",
                    "unknown_prices": {"count": 1, "examples": ["Pebble Darter"]},
                    "creatures": [
                        {**catches["creatures"][2], "sell_price": 220, "fit": "listed", "habitat": "Sea", "also_needs": ["weather"],
                         "clues": {"islets": "Sample Islet"},
                         "windows": [{"regions": ["Starsea"], "hours": [[18, 6]], "weather": ["snow"], "seasons": ["winter"]}]},
                        {**catches["creatures"][0], "sell_price": 85, "habitat": "Inland river", "fit": "open",
                         "windows": [{"regions": ["Hexia"]}]},
                        catches["creatures"][1],
                        {"id": "critter.4", "name": "Glass Carp", "fit": "unconfirmed", "sell_price": 500},
                    ]}
                paid_args = {**catch_args, "best_paid_first": True, "planet_hour": "now", "limit": 4}
                paid_catches.update(matching=5, next_offset=4)
                await show("find_what_to_catch", paid_catches, paid_args)
                await expect(heading).to_have_text("Highest known shop prices")
                await expect(card.get_by_role("listitem").filter(has_text="Copper Eel")).to_contain_text("220 Dough")
                await expect(card.get_by_text("Only on a Starsea voyage · Sample Islet")).to_be_visible()
                await expect(card.get_by_text("Out now if the weather fits")).to_be_visible()
                await expect(card.get_by_role("listitem").filter(has_text="Lantern Minnow")).to_contain_text("Only in Hexia")
                await expect(card.get_by_text("05:40")).to_be_visible()
                await expect(card.get_by_text("Planet 42 · Europe")).to_be_visible()
                await expect(card.get_by_text("Price unknown for 1 catch")).to_be_visible()
                await expect(card.get_by_text("Glass Carp", exact=True)).not_to_be_visible()
                await picture("fishing-price-first-390")
                await card.get_by_text("3 more catches", exact=True).press("Enter")
                await expect(card.get_by_role("listitem").filter(has_text="Glass Carp")).to_contain_text("Conditions unconfirmed")
                await expect(card.get_by_role("listitem").filter(has_text="Pebble Darter")).to_contain_text("Price unknown")
                await card.get_by_role("button", name="Next catch page").click()
                await request("find_what_to_catch", {**paid_args, "offset": 4},
                    {**paid_catches, "creatures": [paid_catches["creatures"][2]], "next_offset": None})
                await expect(heading).to_be_focused()
                await expect(card.get_by_role("listitem").filter(has_text="Pebble Darter")).to_be_visible()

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
                await show("browse_shops", {"status": "ok", "entries": [
                    {"shop": "Sample Square", "name": f"Sock {n}", "price": 100, "currency": "Dough"} for n in range(1, 9)]})
                await expect(card.get_by_text("Sock 5", exact=True)).to_be_visible()
                await expect(card.get_by_text("Sock 6", exact=True)).not_to_be_visible()
                await card.get_by_text("3 more offers", exact=True).press("Enter")
                await expect(card.get_by_text("Sock 8", exact=True)).to_be_visible()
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
                await expect(heading).to_have_text("About 51 Dough from the spare stacks shown")
                await expect(card.get_by_text("17 Dough each · Bid ends Dec 28, 2026, 7:01 PM")).to_be_visible()
                await expect(card.get_by_text("About 34–40 Dough per dish")).not_to_be_visible()
                await card.get_by_text("Cook", exact=True).press("Enter")
                await expect(card.get_by_text("About 34–40 Dough per dish")).to_be_visible()
                await expect(card.get_by_text("17 Dough each · Bid ends Dec 28, 2026, 7:01 PM")).to_be_visible()
                await picture("dough-comparison-dark-740")
                await page.clock.set_fixed_time("2026-12-28T19:02:00Z")
                await iframe.evaluate("f => f.contentDocument.dispatchEvent(new Event('visibilitychange'))")
                await expect(heading).to_have_text("The sale bids expired")
                await expect(card.get_by_text("Bid expired · Was 17 Dough each")).to_be_visible()
                await show("plan_earn_dough", {"incomplete": "Some tables failed.", "unavailable": ["critter"], "gather": dough["gather"]})
                await expect(card.get_by_text("Some tables failed. Unavailable: critter.")).to_be_visible()
                await expect(card.get_by_text("River Ore")).to_be_visible()

                await page.clock.set_fixed_time("2026-12-28T19:00:00Z")
                await page.set_viewport_size({"width": 320, "height": 860})
                await page.emulate_media(color_scheme="light")
                reset = {"local_timezone": "Europe/Berlin", "minutes_available": 40,
                    "reset": {"next_local": "2026-12-28T20:19:30+01:00", "basis": "player_report",
                              "display_clock": "Europe/Berlin"},
                    "return_at_local": "2026-12-28T20:19:30+01:00",
                    "event_activities": {"activities": [
                        {"status": "upcoming", "return_warning": "The beach show will be over when you return."},
                        {"status": "open", "return_warning": "Duplicate of an open deadline."}]},
                    "actions": [
                        {"kind": "footprints", "action": "Recheck the open Footprints and their rewards in game.",
                         "deadline_local": "2026-12-28T20:19:30+01:00",
                         "expires_before_return": True,
                         "board_observation": {"observed_at": "2026-12-27T18:00:00+01:00"},
                         "footprints_at_stake": [
                            {"task": name, "listed_rewards": [{"qty": 1, "name": "Snowspring Archiboo"}], "needs_recheck": True}
                            for name in ("Give a Neighbor a gift", "Cook a dish", "Spin the Magic Wheel")]},
                        {"kind": "market", "action": "Use the sample crop bid.", "deadline_local": "2026-12-28T21:00:00+01:00",
                         "expires_before_return": False},
                        {"action": "Refresh the sample shop."}]}
                await show("plan_before_reset", reset, {"minutes": 40, "return_at": "2026-12-28T20:19:30+01:00"})
                await expect(heading).to_have_text("19 min until reset")
                await expect(card.get_by_text("8:19 PM · Europe/Berlin")).to_be_visible()
                await expect(card.get_by_text("Listed reward: 1 Snowspring Archiboo")).to_have_count(3)
                await expect(card.get_by_text("Earlier report", exact=False)).to_have_count(3)
                await expect(card.get_by_text("Deadline at or before your return", exact=False)).to_have_count(1)
                await expect(card.get_by_text("Deadline after your return", exact=False)).to_have_count(1)
                await expect(card.get_by_text("Deadline unknown")).to_be_visible()
                await expect(card.get_by_text("Still available when you return")).to_have_count(0)
                await expect(card.get_by_text("The beach show will be over when you return.")).to_be_visible()
                await expect(card.get_by_text("Duplicate of an open deadline.")).to_have_count(0)
                assert await card.locator(".answer-group h2").all_text_contents() == [
                    "At risk before reset", "Later deadlines", "Timing to check"]
                await expect(card.get_by_role("spinbutton", name="Your play budget")).to_have_value("40")
                await expect(card.get_by_text("Deadline unknown")).to_be_visible()
                await picture("reset-countdown-first-320")
                await card.get_by_role("spinbutton", name="Your play budget").fill("5")
                await card.get_by_role("button", name="Update budget").click()
                await request("plan_before_reset", {"minutes": 5, "return_at": "2026-12-28T20:19:30+01:00"},
                    {**reset, "minutes_available": 5})
                await expect(heading).to_have_text("19 min until reset")
                budget = card.get_by_role("spinbutton", name="Your play budget")
                await budget.focus()
                await page.clock.set_fixed_time("2026-12-28T19:01:00Z")
                await page.clock.run_for(31000)
                await expect(heading).to_have_text("18 min until reset")
                await expect(budget).to_be_focused()
                await page.clock.set_fixed_time("2026-12-28T19:20:00Z")
                await iframe.evaluate("f => f.contentDocument.dispatchEvent(new Event('visibilitychange'))")
                await expect(heading).to_contain_text("Reset passed")
                await expect(card.get_by_text("Deadline passed")).to_have_count(1)
                utc_reset = {**reset["reset"], "display_clock": "UTC (player time zone unknown)"}
                await show("plan_before_reset", {**reset, "local_timezone": "UTC", "reset": utc_reset}, calls=False)
                await expect(card.get_by_text("UTC (player time zone unknown)")).to_be_visible()
                await show("plan_before_reset", {"actions": reset["actions"][-1:]}, calls=False)
                await expect(heading).to_have_text("Reset time unknown")
                no_return = {key: value for key, value in reset.items() if key != "return_at_local"}
                await show("plan_before_reset", no_return, {"minutes": 40}, calls=False)
                await expect(card.get_by_text("The beach show will be over when you return.")).to_have_count(0)
                await expect(card.get_by_text("Deadline at or before your return")).to_have_count(0)
                await expect(card.get_by_text("Deadline after your return")).to_have_count(0)

                # An assistant may leave out the only saved planet. The answer names it, and the card's next question keeps it.
                used = "The player's only saved planet: UID 42, game server sample."
                menu = {"status": "ok", "role": planet, "planet_used": used, "menu": {"compare_bag": True, "offset": 0},
                        "dishes": [{"name": "Pear Tart", "recipe_id": "recipe.9", "slug": "pear-tart"}]}
                await show("find_dishes_from_my_bag", menu, {"limit": 5})
                await expect(card.get_by_role("heading", name="What can I cook?")).to_be_visible()
                await show("plan_recipe_from_journal", {"status": "ok", "name": "Pear Tart", "recipe_id": "recipe.9", "crafts": 1,
                    "planet_used": used, "requirements": [{"label": "Pear", "quantity": 1, "alternatives": [{"id": "forage.1", "name": "Pear"}]}],
                    "stock_comparison": {"status": "check_unrecorded_counts", "role": planet, "records_used": [],
                        "slots": [{"label": "Pear", "needed": 1, "use": {}, "unfilled": 1, "unrecorded_options": ["forage.1"]}]}},
                    {"slug": "pear-tart"})
                await expect(heading).to_have_text("Check your bag for the missing counts.")
                await card.get_by_role("button", name="1 × Pear").click()
                await request("plan_recipe_from_journal", {**planet, "slug": "pear-tart", "crafts": 1,
                    "counts_for_this_check": {"forage.1": 1}})
                await show("plan_vignette", {"status": "ok", "role": planet, "planet_used": used, "requested_name": "Sample Nook",
                    "vignette": {"name": "Sample Nook", "specific_items": []}}, {"name": "Sample Nook"})
                await expect(heading).to_have_text("Check the published setup in game.")

                menu = {"compare_bag": True, "chef_level": None, "cookware": None, "language": "eng",
                        "ingredient_id": None, "limit": 1, "offset": 0}
                said = {"said_counts": [{"name": "Pear", "quantity": 2}], "only_said_counts": True}
                menu_answer = {"status": "ok", "menu": menu, "matching_or_unconfirmed": 2, "next_offset": 1,
                               "said_counts": {"counts": {"forage.1": 2}, "saved": False}, "dishes": [
                                   {"name": "Pear Tart", "stock_status": "check_unrecorded_counts",
                                    "slots": [{"ingredient": "Pear", "needed": 2}, {"ingredient": "Milk", "needed": 1}],
                                    "listed_min_sell_price": 99}]}
                await show("find_dishes_from_my_bag", menu_answer, said)
                await expect(heading).to_have_text("What can I cook?")
                await expect(card.get_by_text("2 × Pear & 1 × Milk", exact=True)).to_be_visible()
                await expect(card.get_by_text("Some ingredient counts are unknown")).to_be_visible()
                await expect(card.get_by_text("Catalogue base from 99 Dough")).not_to_be_visible()
                await card.locator(".dish-list summary").press("Enter")
                await expect(card.get_by_text("Catalogue base from 99 Dough")).to_be_visible()
                await card.get_by_role("button", name="Next dishes").press("Enter")
                await request("find_dishes_from_my_bag", {**said, **{k: v for k, v in menu.items() if k != "compare_bag"}, "offset": 1},
                              {**menu_answer, "menu": {**menu, "offset": 1}, "next_offset": None})
                await expect(heading).to_be_focused()
                await picture("dishes-chat-counts-light-320")
                # The same ingredient in two slots is one amount for the pot.
                soup = {"name": "Mushroom Soup", "recipe_id": "recipe.2", "stock_status": "covered_by_recorded_counts",
                        "slots": [{"ingredient": "Any mushroom", "needed": 1, "unfilled": 0, "use": {"forage.1": 1}}] * 2
                                 + [{"ingredient": "Herb", "needed": 1, "unfilled": 1, "use": {}}],
                        "counts_used": [{"item_id": "forage.1", "name": "Shiitake Mushroom", "quantity": 2}]}
                await show("find_dishes_from_my_bag", {**menu_answer, "dishes": [soup]}, said)
                await expect(card.get_by_text("2 × Shiitake Mushroom & 1 × Herb", exact=True)).to_be_visible()
                # A sentence written for assistants can carry a full timestamp. The card shows a date.
                shown = await card.locator("body").evaluate(
                    "() => element('p', 'Board reported 2026-12-27T12:25:33.401977+00:00. Check in game.').textContent")
                assert "Dec 27, 2026" in shown and "T12" not in shown and shown.endswith("Check in game."), shown
                await show("find_dishes_from_my_bag", {**menu_answer,
                    "said_counts": {"unknown_amounts": ["mushrooms", "potatoes"]},
                    "dishes": [
                        {"name": "Sample Skillet", "stock_status": "check_spoken_ingredients", "slots": [
                            {"ingredient": "Mushroom", "needed": 2, "unfilled": 0},
                            {"ingredient": "Potato", "needed": 1, "unfilled": 0}]},
                        {"name": "Sample Chowder", "stock_status": "need_more_ingredients", "slots": [
                            {"ingredient": "Fish", "needed": 1, "unfilled": 1}]},
                        {"name": "Sample Platter", "stock_status": "need_more_ingredients",
                         "check_grades_for": [{"ingredient": "Fish (Stellar)", "grade": "stellar"}],
                         "slots": [{"ingredient": "Fish (Stellar)", "needed": 2, "unfilled": 2}]}]},
                    {"said_counts": [{"name": "mushrooms"}, {"name": "potatoes"}]})
                await expect(card.locator(".dish-list summary").first).to_contain_text("Sample Skillet")
                await expect(card.get_by_text("2 × Mushroom & 1 × Potato", exact=True)).to_be_visible()
                await expect(card.get_by_text("Uses what you named · check amounts or kinds")).to_be_visible()
                await expect(card.get_by_text("Still needed: 1 × Fish", exact=True)).to_be_visible()
                await expect(card.get_by_text("2 × Fish (Stellar)", exact=True)).to_be_visible()

                # Without any counts, or with several planets to choose from, the card explains the next step.
                for tool in ("find_dishes_from_my_bag", "plan_dish_discoveries", "plan_recipe_from_journal", "plan_vignette",
                             "plan_setup_requirements", "plan_neighbor_gift_from_journal"):
                    await show(tool, {"status": "no_saved_planet", "action": "Connect a planet."}, {"slug": "pear-tart", "name": "Sample Nook"})
                    await expect(card.locator("#status")).to_contain_text("Your planet isn’t saved yet.")
                await picture("no-saved-planet-light-320")
                several = {"status": "choose_planet", "planet_choice": "Several planets have saved records and none was used.",
                           "planets": [planet, {"uid": "43", "server": "garden"}]}
                await show("find_dishes_from_my_bag", several, {}, calls=False)
                await expect(card.locator("#status")).to_contain_text("43 · garden")
                await show("find_dishes_from_my_bag", several, {}, talks=True)
                await card.get_by_role("button", name="43 · garden").click()
                await page.wait_for_function("said.length === 1")
                assert await page.evaluate("said[0].content[0].text") == "Use my planet 43 on garden."
                await picture("choose-planet-light-320")
                assert not errors, errors
            finally:
                await context.close()


if __name__ == "__main__":
    asyncio.run(browser_specimen(Path(sys.argv[1]) if len(sys.argv) > 1 else None))
