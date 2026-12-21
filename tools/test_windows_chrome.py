"""Exercise the extracted Windows collector on synthetic local state and a disposable browser.

Run the browser journey only on an isolated Windows runner: it installs the
real current-user Chrome native messaging registration for the test duration.
The pipe-only journey does not touch the registry or launch a browser.
"""

import argparse
import asyncio
from io import BytesIO
import json
import os
from pathlib import Path
from queue import Queue
import runpy
import subprocess
import sys
import tempfile
from threading import Thread
from urllib.parse import urlsplit


ROOT = Path(sys.executable).resolve().parents[1]
ENTRY = ROOT / "companion.py"
CREATE_QUIET = subprocess.CREATE_NO_WINDOW
runpy.run_path(str(ENTRY))["load_packages"]()

from petit_mcp import chrome_collector, checkin, windows_chrome
from petit_mcp.connection_status import connection_status, request_collection
from petit_mcp.journal import Journal
from petit_mcp.market import MARKET_PAGE


def read_with_deadline(stream):
    result = Queue()

    def read():
        try:
            result.put(chrome_collector.read_message(stream))
        except Exception as exc:
            result.put(exc)

    Thread(target=read, daemon=True).start()
    value = result.get(timeout=15)
    if isinstance(value, Exception):
        raise value
    return value


def pipe_journey(state):
    origin = "chrome-extension://" + "a" * 32 + "/"
    script = ("import runpy,sys; runpy.run_path(sys.argv[1])['load_packages'](); "
              "from petit_mcp.chrome_collector import native_session; from pathlib import Path; "
              "native_session(Path(sys.argv[2]), {'uid':'42','server':'fixture'}, sys.argv[3], sys.argv[3])")
    cmd = [sys.executable, "-c", script, str(ENTRY), str(state), origin]
    with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, creationflags=CREATE_QUIET) as host:
        try:
            chrome_collector.write_message(host.stdin, {"operation": "listen"})
            assert read_with_deadline(host.stdout) == {"status": "listening"}
            frame = BytesIO()
            chrome_collector.write_message(frame, {"operation": "listen"})
            duplicate = subprocess.run(cmd, input=frame.getvalue(), capture_output=True, check=True,
                                       creationflags=CREATE_QUIET, timeout=15)
            assert chrome_collector.read_message(BytesIO(duplicate.stdout)) == {"status": "browser_unavailable"}
            windows_chrome.send_refresh(state, b"unknown\n")
            windows_chrome.send_refresh(state, b"market\n")
            assert read_with_deadline(host.stdout) == {"source": "market"}
            windows_chrome.send_refresh(state, b"web_check_in\n")
            assert read_with_deadline(host.stdout) == {"source": "web_check_in"}
            host.stdin.close()
            assert host.wait(timeout=10) == 0
        finally:
            if host.poll() is None:
                host.kill()
                host.wait()
    assert asyncio.run(request_collection(state, "market", wait_seconds=0))["status"] == "collector_unavailable"
    print("Packaged Windows pipe: fixed sources forwarded, EOF released listener, disconnected request reported unavailable")


def run_entry(state, *args, check=True):
    return subprocess.run([sys.executable, str(ENTRY), *args], env={**os.environ, "PETIT_STATE_DIR": str(state)},
                          check=check, capture_output=True, text=True, creationflags=CREATE_QUIET, timeout=30)


def run_shortcut(state, shortcut, replies):
    return subprocess.run([os.environ["COMSPEC"], "/d", "/c", shortcut], cwd=ROOT,
                          env={**os.environ, "PETIT_STATE_DIR": str(state)}, input=replies,
                          check=True, capture_output=True, text=True, creationflags=CREATE_QUIET, timeout=30)


def quiet_host_specimen(origin):
    """The launcher and its waiting embedded Python child must have no console."""
    import time
    import win32gui
    from win32com.client import GetObject

    foreground = win32gui.GetForegroundWindow()
    wmi = GetObject("winmgmts:")
    command = [str(ROOT / "ChromeHost.exe"), origin]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as host:
        try:
            for _ in range(50):
                children = list(wmi.ExecQuery(f"SELECT ProcessId, Name FROM Win32_Process WHERE ParentProcessId={host.pid}"))
                if children:
                    break
                time.sleep(.1)
            assert len(children) == 1 and children[0].Name.lower() == "python.exe", "Expected one Python child"
            # A separate no-console probe avoids changing the test runner's console attachment.
            probe = ("import ctypes,sys; k=ctypes.WinDLL('kernel32',use_last_error=True); "
                     "k.FreeConsole(); ctypes.set_last_error(0); "
                     "attached=k.AttachConsole(int(sys.argv[1])); error=ctypes.get_last_error(); "
                     "print(f'attach={attached}, error={error}',flush=True); "
                     "sys.exit(1 if attached or error != 6 else 0)")
            for name, pid in (("GUI launcher", host.pid), ("Python child", children[0].ProcessId)):
                result = subprocess.run([sys.executable, "-c", probe, str(pid)], capture_output=True, text=True,
                                        creationflags=CREATE_QUIET)
                assert result.returncode == 0, f"{name} console probe: {result.stdout} {result.stderr}"
            assert win32gui.GetForegroundWindow() == foreground, "Native host launch changed foreground window"
            chrome_collector.write_message(host.stdin, {"operation": "role"})
            assert read_with_deadline(host.stdout)["status"] == "ready"
            assert host.wait(timeout=10) == 0
        finally:
            if host.poll() is None:
                host.kill()
                host.wait()
    print("GUI host and embedded Python child have no console; foreground window unchanged during the direct launch")


async def browser_journey(state, profile, chrome):
    from playwright.async_api import async_playwright
    from mcp import ClientSession, StdioServerParameters
    from mcp.client.stdio import stdio_client

    card_page = "https://act.hoyolab.com/app/hyg-game-record/index.html"
    base = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/"
    urls = [base + section + "?uid=42&region=fixture" for section in ("role/basicInfo", "index")]
    level = 7
    signed_out = False
    market_reads = 0
    requested_paths = {}
    hold_market = False
    market_opened = asyncio.Event()
    resume_market = asyncio.Event()
    extension = ROOT / "Chrome Extension"
    html = ("<div class='record-page'><span class='uid-value'>UID: 42</span></div>"
            "<script>Promise.all(" + json.dumps(urls) + ".map(url => fetch(url)))</script>")

    async def route_request(route):
        nonlocal market_reads
        url = urlsplit(route.request.url)
        requested_paths[url.path] = requested_paths.get(url.path, 0) + 1
        default_origin = "https://act.hoyolab.com" if (url.hostname or "").endswith("hoyolab.com") else "https://act.hoyoverse.com"
        headers = {"access-control-allow-origin": route.request.headers.get("origin", default_origin),
                   "access-control-allow-credentials": "true"}
        if route.request.method == "OPTIONS":
            await route.fulfill(status=204, headers={**headers, "access-control-allow-methods": "GET",
                                                     "access-control-allow-headers": "x-rpc-signgame"})
            return
        if route.request.method != "GET":
            await route.abort()
            return
        if route.request.url == card_page:
            await route.fulfill(body=html, content_type="text/html")
            return
        if route.request.url == MARKET_PAGE:
            if hold_market:
                market_opened.set()
                await resume_market.wait()
            await route.fulfill(body="<h1>Synthetic shop</h1>", content_type="text/html")
            return
        if url.path.endswith("/role/basicInfo"):
            data = {"main_land_name": "Fixture garden", "level": level}
        elif url.path.endswith("/api/hyg/index"):
            data = {"npc_list": [], "codex": {"total_progress": {"cur": 10, "total": 20}, "list": []}}
        elif url.path == urlsplit(checkin.INFO).path:
            data = {"is_sign": False, "total_sign_day": 0}
        elif url.path.endswith("/shop/home"):
            market_reads += 1
            data = {"crops": [{"item_id": 1, "name": "Wheat", "price": 10}]}
        elif url.path.endswith("/market/list"):
            data = {"entries": []}
        else:
            await route.abort()
            return
        await route.fulfill(json={"retcode": -100 if signed_out else 0, "data": data}, headers=headers)

    async def wait_for(predicate, description):
        for _ in range(120):
            if await predicate():
                return
            await asyncio.sleep(.5)
        raise AssertionError(description)

    assert all(windows_chrome.registered_path(view) is None for view in windows_chrome.VIEWS)
    async with async_playwright() as playwright:
        context = await playwright.chromium.launch_persistent_context(
            str(profile), executable_path=str(chrome), headless=True,
            args=[f"--disable-extensions-except={extension}", f"--load-extension={extension}", "--disable-background-networking"])
        try:
            await context.route("**/*", route_request)
            worker = context.service_workers[0] if context.service_workers else await context.wait_for_event("serviceworker")
            worker.on("console", lambda message: print(f"Collector extension: {message.text}", flush=True))
            extension_id = urlsplit(worker.url).hostname
            run_shortcut(state, "Connect Petit Planet.cmd", f"{extension_id}\n42\nfixture\n\n")
            assert windows_chrome.registered_path(windows_chrome.VIEWS[0]) == str(state / windows_chrome.MANIFEST)
            manifest = json.loads((state / windows_chrome.MANIFEST).read_text(encoding="utf-8"))
            assert manifest["allowed_origins"] == [f"chrome-extension://{extension_id}/"]
            assert run_entry(state, "chrome-connect", extension_id, "42", "fixture", check=False).returncode != 0
            # A real native message must cross the registered Chrome host, not a JS double.
            response = await worker.evaluate("chrome.runtime.sendNativeMessage('com.wolfsblvt.petit_planet', {operation:'role'})")
            assert response["role"] == {"uid": "42", "server": "fixture"}
            request = BytesIO()
            chrome_collector.write_message(request, {"operation": "role"})
            wrong_id = "a" * 32 if extension_id != "a" * 32 else "b" * 32
            rejected = subprocess.run([str(ROOT / "ChromeHost.exe"), f"chrome-extension://{wrong_id}/"],
                                      input=request.getvalue(), capture_output=True, check=True,
                                      creationflags=CREATE_QUIET, timeout=15)
            assert chrome_collector.read_message(BytesIO(rejected.stdout)) == {"status": "browser_unavailable"}
            assert await worker.evaluate("chrome.alarms.get('read-planet-card')")
            print("Registered origin accepted by Chrome; other origin rejected by native launcher", flush=True)
            # The first explicit read uses the same worker functions as clicking the extension icon.
            await asyncio.wait_for(worker.evaluate("() => { connectRefresh(); return refresh(); }"), 180)
            first = connection_status(state)
            print(f"First explicit read outcomes: {first['local_refresh']}; fixture paths: {requested_paths}", flush=True)
            assert first["planet_cards"] and first["market_views"]["shop"].get("observed_at") and first["web_check_in_observed_at"]
            # Bring forward the actual alarm in this disposable profile rather than wait 15 minutes.
            await worker.evaluate("chrome.alarms.create('read-planet-card', {when: Date.now()+1000, periodInMinutes: 15})")

            async def complete():
                status = connection_status(state)
                return (status["planet_cards"][0]["complete_planet_card_at"] != first["planet_cards"][0]["complete_planet_card_at"]
                        and status["web_check_in_observed_at"] != first["web_check_in_observed_at"]
                        and status["market_views"]["shop"].get("observed_at") != first["market_views"]["shop"]["observed_at"])

            try:
                await wait_for(complete, "Automatic collection did not advance Card, market and check-in")
            except AssertionError:
                print(f"Automatic read outcomes: {connection_status(state)['local_refresh']}; fixture paths: {requested_paths}")
                print(await worker.evaluate("chrome.storage.session.get(null)"))
                raise
            assert market_reads > 0
            cards = [page for page in context.pages if page.url == card_page]
            assert len(cards) == 1 and not any(page.url == MARKET_PAGE for page in context.pages)

            params = StdioServerParameters(command=sys.executable, args=[str(ENTRY), "serve"],
                                           env={"PETIT_STATE_DIR": str(state)})
            async with stdio_client(params) as (rx, tx), ClientSession(rx, tx) as client:
                await client.initialize()
                level = 8
                for source in ("planet_card", "market", "web_check_in"):
                    result = await client.call_tool("refresh_player_data", {"source": source})
                    assert not result.isError, result
                    data = json.loads(result.content[0].text)
                    assert data["status"] == "refreshed", data
                assert Journal(state / "companion.sqlite3").latest("42", "fixture")["facts"]["profile"]["level"] == 8
                assert [page for page in context.pages if page.url == card_page] == cards
                assert not any(page.url == MARKET_PAGE for page in context.pages)
                signed_out = True
                response = await client.call_tool("refresh_player_data", {"source": "planet_card"})
                assert json.loads(response.content[0].text)["status"] == "regular_chrome_sign_in_required"
                assert Journal(state / "companion.sqlite3").latest("42", "fixture")["facts"]["profile"]["level"] == 8
                signed_out = False
                hold_market = True
                request = asyncio.create_task(client.call_tool("refresh_player_data", {"source": "market"}))
                try:
                    await asyncio.wait_for(market_opened.wait(), 10)
                    adopted = await worker.evaluate("""async page => {
                        const tab = (await chrome.tabs.query({})).find(t => t.url === page || t.pendingUrl === page);
                        await chrome.tabs.update(tab.id, {active: true});
                        return tab.id;
                    }""", MARKET_PAGE)
                finally:
                    resume_market.set()
                response = await request
                assert json.loads(response.content[0].text)["status"] == "browser_in_use"
                assert (await worker.evaluate("id => chrome.tabs.get(id)", adopted))["active"]
            print("Registered Chrome: alarm, three MCP refreshes, one retained Card, market tab closure and takeover, sign-in failure preserves readings")
            quiet_host_specimen(f"chrome-extension://{extension_id}/")
        finally:
            await context.close()
            if (ROOT / windows_chrome.SETTINGS).is_file():
                run_shortcut(state, "Disconnect regular Chrome.cmd", "\n\n")
    assert all(windows_chrome.registered_path(view) is None for view in windows_chrome.VIEWS)
    assert not (state / windows_chrome.MANIFEST).exists() and not (ROOT / windows_chrome.SETTINGS).exists()
    assert (state / "companion.sqlite3").is_file()
    print("Chrome closed; exact registration and connection files removed; saved journal retained")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--isolated-chrome", type=Path, help="Chrome for Testing executable on disposable Windows runner")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=ROOT.parent) as temp:
        state = Path(temp) / "fixture journal"
        state.mkdir()
        pipe_journey(state)
        if args.isolated_chrome:
            asyncio.run(browser_journey(state, Path(temp) / "fixture profile", args.isolated_chrome.resolve()))
