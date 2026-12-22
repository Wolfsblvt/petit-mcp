"""Exercise the extracted Windows collector on synthetic local state and a disposable browser.

Run the browser journey only on an isolated Windows runner: it installs the
real current-user Chrome native messaging registration for the test duration.
The pipe-only journey does not touch the registry or launch a browser.
"""

import argparse
import asyncio
from contextlib import AsyncExitStack, contextmanager
from datetime import datetime, timedelta, UTC
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import json
import os
from pathlib import Path
from queue import Queue
import runpy
import ssl
import subprocess
import sys
import tempfile
from threading import Event, Thread
from urllib.parse import urlsplit


ROOT = Path(sys.executable).resolve().parents[1]
ENTRY = ROOT / "companion.py"
CREATE_QUIET = subprocess.CREATE_NO_WINDOW
runpy.run_path(str(ENTRY))["load_packages"]()

from petit_mcp import chrome_collector, checkin, windows_chrome
from petit_mcp.connection_status import connection_status, request_collection
from petit_mcp.journal import Journal
from petit_mcp.market import MARKET_PAGE

PROVIDER_HOSTS = ("act.hoyolab.com", "act.hoyoverse.com", "sg-act-public-api.hoyolab.com", "sg-act-public-api.hoyoverse.com")


@contextmanager
def synthetic_https(directory, respond):
    """Serve fixture bytes from loopback even before a new tab's CDP route attaches."""
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import NameOID

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Isolated collector fixture")])
    now = datetime.now(UTC)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(minutes=1))
            .not_valid_after(now + timedelta(hours=1))
            .add_extension(x509.SubjectAlternativeName([x509.DNSName(host) for host in PROVIDER_HOSTS]), False)
            .sign(key, hashes.SHA256()))
    cert_path, key_path = directory / "fixture-cert.pem", directory / "fixture-key.pem"
    cert_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    key_path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                           serialization.NoEncryption()))

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.reply()

        def do_OPTIONS(self):
            self.reply()

        def reply(self):
            status, headers, body = respond(self.command, self.headers, self.path)
            self.send_response(status)
            for name, value in headers.items():
                self.send_header(name, value)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cert_path, key_path)
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        port = server.server_address[1]
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            mapping = ",".join(f"MAP {host} 127.0.0.1:{port}" for host in PROVIDER_HOSTS)
            yield [f"--host-resolver-rules={mapping},MAP * ~NOTFOUND", "--no-proxy-server", "--ignore-certificate-errors"]
        finally:
            server.shutdown()
            thread.join()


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
    cmd = [str(ROOT / "Runtime" / "pythonw.exe"), "-c", script, str(ENTRY), str(state), origin]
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


def client_impersonation_specimen(state):
    """An alternate server at the known pipe name can read only an identification token."""
    import pywintypes
    import win32api
    import win32con
    import win32file
    import win32pipe
    import win32security
    import winerror

    result = Queue()
    with windows_chrome.managed_handle(win32pipe.CreateNamedPipe(
        windows_chrome.pipe_name(state), win32pipe.PIPE_ACCESS_INBOUND | windows_chrome.FILE_FLAG_FIRST_PIPE_INSTANCE,
        win32pipe.PIPE_TYPE_MESSAGE | win32pipe.PIPE_READMODE_MESSAGE, 1, 0, 32, 0, None
    )) as pipe:
        def receive():
            try:
                try:
                    win32pipe.ConnectNamedPipe(pipe, None)
                except pywintypes.error as exc:
                    if exc.winerror != winerror.ERROR_PIPE_CONNECTED:
                        raise
                _, message = win32file.ReadFile(pipe, 32)
                win32security.ImpersonateNamedPipeClient(pipe)
                try:
                    with windows_chrome.managed_handle(win32security.OpenThreadToken(
                        win32api.GetCurrentThread(), win32con.TOKEN_QUERY, True
                    )) as token:
                        level = win32security.GetTokenInformation(token, win32security.TokenImpersonationLevel)
                finally:
                    win32security.RevertToSelf()
                result.put((bytes(message), level))
            except Exception as exc:
                result.put(exc)

        worker = Thread(target=receive, daemon=True)
        worker.start()
        windows_chrome.send_refresh(state, b"market\n")
        observed = result.get(timeout=15)
        if isinstance(observed, Exception):
            raise observed
        assert observed == (b"market\n", win32security.SecurityIdentification), observed
        worker.join(timeout=5)
        assert not worker.is_alive()
    print("Alternate pipe server received the refresh message with SecurityIdentification only")


def run_entry(state, *args, check=True):
    return subprocess.run([sys.executable, str(ENTRY), *args], env={**os.environ, "PETIT_STATE_DIR": str(state)},
                          check=check, capture_output=True, text=True, creationflags=CREATE_QUIET, timeout=30)


@contextmanager
def synthetic_alerts():
    messages = []

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            message = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            messages.append(message)
            receipt = json.dumps({**message, "event": "message", "id": "fixture"}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(receipt)))
            self.end_headers()
            self.wfile.write(receipt)

        def log_message(self, *_):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield {"PETIT_NTFY_SERVER": f"http://127.0.0.1:{server.server_port}",
                   "PETIT_NTFY_TOPIC": "fixture", "PETIT_NTFY_TOKEN": "", "NO_PROXY": "127.0.0.1"}, messages
        finally:
            server.shutdown()
            thread.join()


def alert_command(state, destination, *, network=None, repeat=True):
    args = ["collector", "--notify-watches", "--refresh"]
    if repeat:
        args += ["--interval-minutes", "30"]
    command = [sys.executable, str(ENTRY), *args]
    env = {**os.environ, **destination, "PETIT_STATE_DIR": str(state)}
    if network is not None:
        # Only the test browser's network settings are supplied by the specimen.
        # The retained dedicated collector, package CLI and notification code run unchanged.
        script = """
import json, runpy, sys
from unittest.mock import patch
entry, network, *args = sys.argv[1:]
launcher = runpy.run_path(entry)
launcher['load_packages']()
from playwright.async_api import BrowserType
launch = BrowserType.launch_persistent_context
async def isolated(self, *args, **kwargs):
    kwargs['args'] = [*kwargs.get('args', []), *json.loads(network)]
    return await launch(self, *args, **kwargs)
with patch.object(BrowserType, 'launch_persistent_context', isolated), patch.object(sys, 'argv', [entry, *args]):
    launcher['main']()
"""
        command = [sys.executable, "-c", script, str(ENTRY), json.dumps(network), *args]
    if not repeat:
        return subprocess.run(command, env=env, capture_output=True, text=True, creationflags=CREATE_QUIET, timeout=150)
    with subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                          creationflags=CREATE_QUIET) as process:
        lines = Queue()

        def read():
            for line in process.stdout:
                lines.put(line)
            lines.put(None)

        Thread(target=read, daemon=True).start()
        observed = []
        try:
            while True:
                line = lines.get(timeout=150)
                assert line is not None, f"Collector exited before dispatch: {observed}"
                try:
                    result = json.loads(line)
                except ValueError:
                    continue
                observed.append(result)
                if "watches_checked" in result:
                    assert any(row.get("source") == "market" and row.get("status") == "refreshed" for row in observed)
                    assert result["attempts"] == [{"crop": "Wheat", "status": "accepted"}], result
                    return
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=10)


def run_shortcut(state, shortcut, replies):
    return subprocess.run([os.environ["COMSPEC"], "/d", "/c", shortcut], cwd=ROOT,
                          env={**os.environ, "PETIT_STATE_DIR": str(state)}, input=replies,
                          check=True, capture_output=True, text=True, creationflags=CREATE_QUIET, timeout=30)


def quiet_host_specimen():
    """The actual Chrome-launched listener and its embedded child must have no console."""
    import time
    from win32com.client import GetObject

    wmi = GetObject("winmgmts:")
    for _ in range(50):
        launchers = [row for row in wmi.ExecQuery("SELECT ProcessId, ExecutablePath FROM Win32_Process WHERE Name='ChromeHost.exe'")
                     if row.ExecutablePath and Path(row.ExecutablePath) == ROOT / "ChromeHost.exe"]
        if len(launchers) == 1:
            break
        time.sleep(.1)
    assert len(launchers) == 1, "Expected one Chrome refresh listener"
    host_pid = launchers[0].ProcessId
    children = list(wmi.ExecQuery(f"SELECT ProcessId, Name FROM Win32_Process WHERE ParentProcessId={host_pid}"))
    assert len(children) == 1 and children[0].Name.lower() == "pythonw.exe", "Expected one windowless Python child"
    # A separate no-console probe avoids changing the test runner's console attachment.
    probe = ("import ctypes,sys; k=ctypes.WinDLL('kernel32',use_last_error=True); "
             "k.FreeConsole(); ctypes.set_last_error(0); "
             "attached=k.AttachConsole(int(sys.argv[1])); error=ctypes.get_last_error(); "
             "print(f'attach={attached}, error={error}',flush=True); "
             "sys.exit(1 if attached or error != 6 else 0)")
    for name, pid in (("GUI launcher", host_pid), ("Python child", children[0].ProcessId)):
        result = subprocess.run([sys.executable, "-c", probe, str(pid)], capture_output=True, text=True,
                                creationflags=CREATE_QUIET)
        assert result.returncode == 0, f"{name} console probe: {result.stdout} {result.stderr}"
    print("Chrome-launched GUI host and embedded Python child have no console")


async def browser_journey(state, profile, chrome):
    from playwright.async_api import async_playwright
    from mcp import ClientSession, StdioServerParameters
    from mcp.client.stdio import stdio_client
    import win32gui

    card_page = "https://act.hoyolab.com/app/hyg-game-record/index.html"
    base = "https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/"
    urls = [base + section + "?uid=42&region=fixture" for section in ("role/basicInfo", "index")]
    level = 7
    signed_out = False
    market_reads = 0
    requested_paths = {}
    hold_market = False
    dedicated = False
    deadline = int(datetime.now(UTC).timestamp()) + 3600
    market_opened = asyncio.Event()
    resume_market = Event()
    loop = asyncio.get_running_loop()
    extension = ROOT / "Chrome Extension"
    html = ("<div class='record-page'><span class='uid-value'>UID: 42</span></div>"
            "<script>Promise.all(" + json.dumps(urls) + ".map(url => fetch(url)))</script>")

    def fixture_response(method, request_headers, path):
        nonlocal market_reads
        url = urlsplit(f"https://{request_headers['Host']}{path}")
        requested_paths[url.path] = requested_paths.get(url.path, 0) + 1
        default_origin = "https://act.hoyolab.com" if (url.hostname or "").endswith("hoyolab.com") else "https://act.hoyoverse.com"
        headers = {"access-control-allow-origin": request_headers.get("Origin", default_origin),
                   "access-control-allow-credentials": "true"}
        if method == "OPTIONS":
            return 204, {**headers, "access-control-allow-methods": "GET", "access-control-allow-headers": "x-rpc-signgame"}, b""
        if url.geturl() == card_page:
            return 200, {"Content-Type": "text/html"}, html.encode("utf-8")
        if url.geturl() == MARKET_PAGE:
            if hold_market:
                loop.call_soon_threadsafe(market_opened.set)
                resume_market.wait(15)
            if dedicated:
                api = "https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market"
                page = (f"<button onclick=\"fetch('{api}/market/list?type=crop&filter_item_id=0');"
                        f"fetch('{api}/market/list?type=seed&filter_item_id=0')\">Greenmarket Board</button>"
                        f"<script>fetch('{api}/shop/home')</script>")
                return 200, {"Content-Type": "text/html"}, page.encode()
            return 200, {"Content-Type": "text/html"}, b"<h1>Synthetic shop</h1>"
        if url.path.endswith("/role/basicInfo"):
            data = {"main_land_name": "Fixture garden", "level": level}
        elif url.path.endswith("/api/hyg/index"):
            data = {"npc_list": [], "codex": {"total_progress": {"cur": 10, "total": 20}, "list": []}}
        elif url.path == urlsplit(checkin.INFO).path:
            data = {"is_sign": False, "total_sign_day": 0}
        elif url.path.endswith("/shop/home"):
            market_reads += 1
            data = {"crops": [{"item_id": 1, "name": "Wheat", "price": 10}],
                    "crop_countdown": {"refresh_end_time": deadline}}
        elif url.path.endswith("/market/list"):
            data = {"entries": [], "cur_refresh_end_time": deadline}
        else:
            return 404, {}, b""
        return 200, {**headers, "Content-Type": "application/json"}, json.dumps({"retcode": -100 if signed_out else 0, "data": data}).encode("utf-8")

    async def wait_for(predicate, description):
        for _ in range(120):
            if await predicate():
                return
            await asyncio.sleep(.5)
        raise AssertionError(description)

    assert all(windows_chrome.registered_path(view) is None for view in windows_chrome.VIEWS)
    async with AsyncExitStack() as stack:
        network = stack.enter_context(synthetic_https(profile.parent, fixture_response))
        playwright = await stack.enter_async_context(async_playwright())
        context = await playwright.chromium.launch_persistent_context(
            str(profile), executable_path=str(chrome), headless=True,
            args=[f"--disable-extensions-except={extension}", f"--load-extension={extension}", "--disable-background-networking", *network])
        try:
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
            foreground = win32gui.GetForegroundWindow()
            # The first explicit read uses the same worker functions as clicking the extension icon.
            await asyncio.wait_for(worker.evaluate("() => { connectRefresh(); return refresh(); }"), 180)
            first = connection_status(state)
            print(f"First explicit read outcomes: {first['local_refresh']}; fixture paths: {requested_paths}", flush=True)
            assert first["planet_cards"] and first["market_views"]["shop"].get("observed_at") and first["web_check_in_observed_at"]
            assert requested_paths.get(urlsplit(card_page).path) and requested_paths.get(urlsplit(MARKET_PAGE).path)
            assert win32gui.GetForegroundWindow() == foreground, "Native collector changed the foreground window"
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

            # The documented repeating command must request a new regular-Chrome
            # market reading before sending the synthetic watch notification.
            Journal(state / "companion.sqlite3").watch_crop("Wheat", 7)
            prior = connection_status(state)["market_views"]["shop"]["observed_at"]
            with synthetic_alerts() as (destination, messages):
                await asyncio.to_thread(alert_command, state, destination)
                assert len(messages) == 1 and "Wheat reached 10" in messages[0]["message"]
            assert connection_status(state)["market_views"]["shop"]["observed_at"] != prior
            assert not (state / "browser").exists(), "Regular Chrome alert journey created a dedicated profile"
            print("Packaged regular-Chrome repeating refresh and crop watch delivered to loopback")
            manual = await asyncio.to_thread(run_entry, state, "refresh")
            assert {row["source"] for row in map(json.loads, manual.stdout.splitlines()) if row["status"] == "refreshed"} == {
                "market", "planet_card", "web_check_in"}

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
                before_tabs = await worker.evaluate("chrome.tabs.query({}).then(tabs=>tabs.map(tab=>tab.id))")
                request = asyncio.create_task(client.call_tool("refresh_player_data", {"source": "market"}))
                try:
                    await asyncio.wait_for(market_opened.wait(), 10)
                    adopted = await worker.evaluate("""async before => {
                        const tab = (await chrome.tabs.query({})).find(t => !before.includes(t.id));
                        await chrome.tabs.update(tab.id, {active: true});
                        return tab.id;
                    }""", before_tabs)
                finally:
                    resume_market.set()
                response = await request
                assert json.loads(response.content[0].text)["status"] == "browser_in_use"
                assert (await worker.evaluate("id => chrome.tabs.get(id)", adopted))["active"]
            print("Registered Chrome: alarm, three MCP refreshes, one retained Card, market tab closure and takeover, sign-in failure preserves readings")
            quiet_host_specimen()
            await context.close()
            # With a selected connection and a dormant alternate profile,
            # browser shutdown must leave previous data and alerts alone.
            (state / "browser").mkdir(exist_ok=True)
            previous = connection_status(state)["local_refresh"]
            with synthetic_alerts() as (destination, messages):
                result = await asyncio.to_thread(alert_command, state, destination, network=network, repeat=False)
                assert result.returncode != 0 and '"status": "collector_unavailable"' in result.stdout, result.stdout
                assert not messages and connection_status(state)["local_refresh"] == previous
                assert not any((state / "browser").iterdir())
            print("Closed regular collector reported unavailable without falling back or sending an alert")
        finally:
            await context.close()
            if (ROOT / windows_chrome.SETTINGS).is_file():
                run_shortcut(state, "Disconnect regular Chrome.cmd", "\n\n")
        dedicated_state = profile.parent / "dedicated journal"
        (dedicated_state / "browser").mkdir(parents=True)
        dedicated = True
        hold_market = False
        signed_out = False
        Journal(dedicated_state / "companion.sqlite3").watch_crop("Wheat", 7)
        with synthetic_alerts() as (destination, messages):
            await asyncio.to_thread(alert_command, dedicated_state, destination, network=network)
            assert len(messages) == 1 and "Wheat reached 10" in messages[0]["message"]
        assert connection_status(dedicated_state)["market_views"]["shop"].get("observed_at")
        print("Packaged dedicated Edge repeating refresh and crop watch delivered to loopback")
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
        client_impersonation_specimen(state)
        if args.isolated_chrome:
            asyncio.run(browser_journey(state, Path(temp) / "fixture profile", args.isolated_chrome.resolve()))
