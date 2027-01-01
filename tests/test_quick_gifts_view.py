"""Exercise the quick gift MCP App through its registered local tool and resource."""

import asyncio
import sys
from tempfile import TemporaryDirectory

from petit_mcp import server


HOST = """
<style>body{margin:0}iframe{display:block;width:100%;height:100vh;border:0}</style>
<iframe title="Quick Neighbor gift"></iframe>
<script>
let ready = false;
const calls = [];
function deliver(message) {
  document.querySelector("iframe").contentWindow.postMessage({jsonrpc:"2.0", ...message}, "*");
}
window.addEventListener("message", ({data}) => {
  if (data.method === "ui/initialize") deliver({id:data.id, result:{hostCapabilities:{serverTools:{}}}});
  if (data.method === "ui/notifications/initialized") ready = true;
  if (data.method === "tools/call") calls.push(data);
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

    with TemporaryDirectory() as profile:
        async with async_playwright() as pw:
            context = await pw.chromium.launch_persistent_context(profile, headless=True,
                channel="msedge" if sys.platform == "win32" else "chrome",
                viewport={"width": 320, "height": 740})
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
                    reaction = "Beliebte Kategorie" if language == "deu" else "Liked category"
                    assert await card.locator("#quick-reaction").get_by_text(reaction, exact=True).is_visible()
                    assert await card.get_by_text("your bag" if language == "eng" else "Tasche", exact=False).is_visible()
                    assert await iframe.evaluate("f => f.contentDocument.documentElement.scrollWidth <= f.clientWidth")

                    await card.locator("#quick-neighbor-choice").select_option("Yunguo")
                    await card.get_by_role("button", name="Geschenke anzeigen" if language == "deu" else "Show gifts").click()
                    await page.wait_for_function("calls.length === 1")
                    request = await page.evaluate("calls.shift()")
                    expected = {"neighbor": "Yunguo", "language": language}
                    assert request["params"] == {"name": "find_easy_neighbor_gifts", "arguments": expected}
                    switched = await call_tool("find_easy_neighbor_gifts", expected)
                    await page.evaluate("reply => deliver({id:reply.id, result:{structuredContent:reply.report}})",
                                        {"id": request["id"], "report": switched})
                    await card.get_by_role("heading", name="Apple" if language == "eng" else "Apfel").wait_for()
                    await card.locator("#quick-feedback").get_by_text(
                        "Showing gifts for Yunguo." if language == "eng" else "Geschenke für Yunguo werden angezeigt.", exact=True).wait_for()
                    reaction = "Listed as loved" if language == "eng" else "Als geliebt gelistet"
                    assert await card.locator("#quick-reaction").get_by_text(reaction, exact=True).is_visible()
                    assert await card.get_by_text("Normal sale value: 2 Dough." if language == "eng" else "Normaler Verkaufswert: 2 Moneten.", exact=True).is_visible()
                    assert await iframe.evaluate("f => f.contentDocument.documentElement.scrollWidth <= f.clientWidth")

                await exercise("eng")
                await exercise("deu")
                assert not errors, errors
            finally:
                await context.close()


if __name__ == "__main__":
    asyncio.run(quick_gift_browser_specimen())
