"""Open a dedicated browser profile for first-party Starmigo sign-in and local reads."""

import argparse
import asyncio
from contextlib import asynccontextmanager, contextmanager
import errno
import json
import os
from pathlib import Path
import socket
import sqlite3
import subprocess
import tempfile
import sys
from uuid import uuid4

try:
    import fcntl
except ImportError:
    fcntl = None
try:
    import msvcrt
except ImportError:
    msvcrt = None

from .market import MARKET_PAGE, observation, response_kind
from .card import CARD_PAGE, CardVisit, card_request
from .journal import Journal
from . import price_history, shop_stock


class CollectorBrowserError(RuntimeError):
    """A browser launch outcome and safe recovery message for a player."""

    def __init__(self, status: str, action: str):
        self.status = status
        super().__init__(action)


CARD_LOGIN_ACTION = ("HoYoLAB showed Log In on the Planet Card. On the collector, use its reconnect launcher "
                     "or run petit-connect --planet-card --state-dir PATH with its existing private state directory. "
                     "On Linux, add --sign-in-browser /usr/bin/google-chrome (or the installed Chrome path). "
                     "Sign in and choose your role, then close the window and refresh planet_card. "
                     "Keep using dated readings until then.")
MARKET_LOGIN_ACTION = ("Starmigo showed its guest login screen. On the collector, open its existing market profile "
                       "with petit-connect --state-dir PATH. On Linux, add --sign-in-browser /usr/bin/google-chrome "
                       "(or the installed Chrome path) to sign in through regular Chrome. Close the window, then "
                       "refresh the shop and both boards before relying on current listings.")


def save(path: Path, payload: dict) -> None:
    """Publish a complete file even if a later page interaction fails."""
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        temp = Path(handle.name)
        try:
            json.dump(payload, handle, ensure_ascii=False)
            handle.flush()
            os.fsync(handle.fileno())
        except BaseException:
            handle.close()
            temp.unlink(missing_ok=True)
            raise
    try:
        temp.replace(path)
    finally:
        temp.unlink(missing_ok=True)


def save_market(directory: Path, journal: Journal, record: dict) -> None:
    """Keep the saved Starmigo display and its home history consistent across collectors."""
    kind = record["kind"]
    path = directory / (kind + ".json")
    if kind == "shop":
        with journal.open() as db:
            if path.is_file():
                previous = json.loads(path.read_text(encoding="utf-8"))
                price_history.remember(db, previous)
                shop_stock.remember(db, shop_stock.from_shop(previous))
            price_history.remember(db, record)
            shop_stock.remember(db, shop_stock.from_shop(record))
    save(path, record)


@contextmanager
def reserve_browser_profile(directory: Path):
    """Keep managed sign-in and automated visits from launching against the same profile."""
    if fcntl is None and msvcrt is None:
        yield
        return
    with (directory / "browser-profile.lock").open("a+b") as lock:
        try:
            if fcntl is not None:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            else:
                lock.seek(0)
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError as error:
            if error.errno in (errno.EACCES, errno.EAGAIN, errno.EDEADLK):
                raise CollectorBrowserError("profile_in_use", "Close the collector browser or let the current refresh finish.") from None
            raise
        yield


@asynccontextmanager
async def open_profile(driver, directory: Path, channel: str, *, headless: bool, block_workers: bool = False):
    """Open the collector's dedicated profile with the browser's normal credential protection."""
    from playwright.async_api import Error

    profile = directory / "browser"
    options = dict(channel=channel, headless=headless, accept_downloads=False, chromium_sandbox=True,
                   service_workers="block" if block_workers else "allow",
                   ignore_default_args=["--password-store=basic", "--use-mock-keychain"])
    with reserve_browser_profile(directory), collector_launch_args(profile, channel) as args:
        try:
            context = await driver.chromium.launch_persistent_context(str(profile), args=args, **options)
        except Error as error:
            # Chromium 21 means PROFILE_IN_USE and 24 means an existing browser received the launch.
            if any(f"<process did exit: exitCode={code}," in str(error) for code in (21, 24)):
                raise CollectorBrowserError("profile_in_use", "The dedicated collector profile is in use. "
                    "Finish the open sign-in or refresh, then retry. Saved readings are available in the meantime.") from None
            raise CollectorBrowserError("browser_unavailable", "Check the selected browser installation on the collector host.") from None
        try:
            yield context
        finally:
            await context.close()


def supports_session_restore(channel: str) -> bool:
    return (sys.platform.startswith("linux") and channel == "chrome") or (
        sys.platform == "win32" and channel in {"chrome", "msedge"})


@contextmanager
def collector_launch_args(profile: Path, channel: str):
    """Retain the dedicated profile's browser session while opening only the current visit."""
    args = ["--disable-sync"]
    if not supports_session_restore(channel):
        yield args
        return

    # Chrome independently restores session cookies and its saved tab session. The collector's
    # disposable navigation files must be retired while the dedicated profile is reserved and closed.
    sessions = profile / "Default" / "Sessions"
    if any(path.is_symlink() or path.is_junction() for path in (profile, sessions.parent, sessions)):
        raise CollectorBrowserError("browser_unavailable", "Use the dedicated collector browser profile without symlinks or junctions.")
    require_available_chrome_profile(profile)
    profile.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="retired-tabs-", dir=profile) as temporary:
        previous = Path(temporary) / "Sessions"
        if sessions.is_dir():
            sessions.rename(previous)
        try:
            yield [*args, "--profile-directory=Default", "--restore-last-session"]
        except BaseException:
            if previous.exists() and not sessions.exists():
                previous.rename(sessions)
            raise


def require_available_chrome_profile(profile: Path) -> None:
    """Leave lock cleanup to Chrome and never open sign-in in another running collector."""
    if sys.platform == "win32":
        try:
            # Chromium denies write access to this file while its profile process is running.
            # Request access without reading, writing or removing the browser-owned lock.
            with (profile / "lockfile").open("r+b"):
                pass
        except FileNotFoundError:
            pass
        except PermissionError:
            raise CollectorBrowserError("profile_in_use", "Close the collector browser or let the current refresh finish.") from None
        return
    try:
        lock = str((profile / "SingletonLock").readlink())
    except FileNotFoundError:
        return
    host, _, pid = lock.rpartition("-")
    if host == socket.gethostname() and pid.isdecimal() and int(pid) > 0:
        try:
            os.kill(int(pid), 0)
        except ProcessLookupError:
            return
        except PermissionError:
            pass
    raise CollectorBrowserError("profile_in_use", "Close the collector browser or let the current refresh finish.")


def sign_in_browser(directory: Path, executable: Path, pages: list[str], *, channel: str) -> None:
    """Open the ordinary browser for player-controlled sign-in and wait for it to close."""
    if not executable.is_absolute() or not executable.is_file() or not os.access(executable, os.X_OK):
        raise CollectorBrowserError("browser_unavailable", "Supply the absolute path to the installed browser executable.")
    profile = directory / "browser"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with reserve_browser_profile(directory), collector_launch_args(profile, channel) as args:
        print("Sign in on the official pages. Close the collector browser when those pages show your data.", flush=True)
        result = subprocess.run(
            [str(executable), f"--user-data-dir={profile}", *args, "--no-first-run",
             "--new-window", *pages],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
        )
        if result.returncode:
            raise CollectorBrowserError("browser_unavailable", "The collector browser closed unsuccessfully. Check it before retrying.")
        require_available_chrome_profile(profile)


async def displayed_residents(page, uid: str) -> list[dict]:
    """Read the selected Planet Card's visible names and portraits in the same render."""
    from playwright.async_api import Error

    try:
        result = await page.wait_for_function(r"""({uid, url}) => {
            if (location.origin + location.pathname !== url) return false;
            const cards = [...document.querySelectorAll('.record-page')].filter(e => e.getClientRects().length);
            if (cards.length !== 1) return false;
            const label = cards[0].querySelector('.uid-value')?.textContent.trim();
            const selected = label?.normalize('NFKC').replace(/^UID\s*:\s*/i, '');
            if (selected !== uid) return false;
            const rows = [...cards[0].querySelectorAll('section .neighbors .neighbor')].filter(e => e.getClientRects().length);
            const residents = rows.map(row => {
                const avatar = row.querySelector('img.neighbor-avatar, .neighbor-avatar img');
                return {name: row.querySelector('.neighbor-name')?.innerText.trim(),
                        icon: avatar?.currentSrc || avatar?.src || null};
            });
            return residents.length && residents.every(r => r.name) ? residents : false;
        }""", arg={"uid": uid, "url": CARD_PAGE}, timeout=5000)
        return await result.json_value()
    except Error:
        # A partial card or a closed sign-in window still leaves the provider observations usable.
        return []


async def collect(directory: Path, channel: str, refresh: bool, page_url: str = MARKET_PAGE,
                  fixture=None, advance_when_saved: bool = False, completed_readings: list[dict] | None = None,
                  roster_role: tuple[str, str] | None = None) -> bool:
    from playwright.async_api import Error, async_playwright

    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    # Exercise the actual atomic commit path before asking anyone to sign in.
    with tempfile.TemporaryDirectory(dir=directory) as probe:
        checkpoint = Path(probe) / "probe.json"
        save(checkpoint, {"writable": True})
        if json.loads(checkpoint.read_text()) != {"writable": True}:
            raise OSError("Could not verify local storage.")
    saved: set[str] = set()
    changed = asyncio.Event()
    errors: list[str] = []
    pending = set()
    visit = uuid4().hex
    card_mode = page_url == CARD_PAGE
    expected = "selected_roster" if roster_role else ("card" if card_mode else "shop")
    card = CardVisit(Journal(directory / "companion.sqlite3"))
    roster_attempted = set()
    market_views = {}
    # Both the Planet Card and historical home bids commit to the journal.
    with card.journal.open() as db:
        db.execute("BEGIN IMMEDIATE")
    async with async_playwright() as driver:
        async with open_profile(driver, directory, channel, headless=refresh) as context:
            page = context.pages[0] if context.pages else await context.new_page()
            if fixture:
                await fixture(page)

            async def capture(response):
                kind = response_kind(response.url)
                request = card_request(response.url) if card_mode else None
                if (not kind and not request) or response.request.method != "GET" or response.status != 200:
                    return
                try:
                    if request:
                        sections = card.record(request, await response.json())
                        if sections:
                            saved.update(sections)
                            if request[1:] == roster_role and "neighbors" in sections:
                                saved.add("selected_roster")
                            print(f"Saved Planet Card {request[0]}.", file=sys.stderr, flush=True)
                            changed.set()
                            role = request[1:]
                            if "card" in sections and "neighbors" not in card.records[role]["facts"] and role not in roster_attempted:
                                roster_attempted.add(role)
                                rows = await displayed_residents(page, role[0])
                                if card.remember_residents(*role, rows):
                                    saved.add("neighbors")
                                    if role == roster_role:
                                        saved.add("selected_roster")
                                    changed.set()
                        return
                    record = observation(kind, await response.json(), request_url=response.url)
                    if record is None:
                        return
                    record["visit"] = visit
                    save_market(directory, card.journal, record)
                    if completed_readings is not None and kind in {"shop", "crop_list", "seed_list"}:
                        market_views[kind] = record
                    saved.add(kind)
                    print(f"Saved {kind} observation.", file=sys.stderr, flush=True)
                    changed.set()
                except (Error, ValueError, OSError, sqlite3.Error):
                    errors.append("Could not read or save an observation.")
                    changed.set()

            def received(response):
                task = asyncio.create_task(capture(response))
                pending.add(task)
                task.add_done_callback(pending.discard)

            page.on("response", received)
            page.on("close", lambda *_: changed.set())
            context.on("close", lambda *_: changed.set())
            try:
                await page.goto(page_url, wait_until="domcontentloaded", timeout=45000)
                if refresh or advance_when_saved:
                    async with asyncio.timeout(45 if refresh else None):
                        while expected not in saved and not page.is_closed() and not errors:
                            changed.clear()
                            if refresh and not saved:
                                # Allow the account page to settle before interpreting its login prompt.
                                try:
                                    await asyncio.wait_for(changed.wait(), timeout=8)
                                except TimeoutError:
                                    prompt = (page.get_by_text("Log In", exact=True) if card_mode else
                                              page.locator(".pc-guest__btn", has_text="Log In"))
                                    if await prompt.first.is_visible() and not saved:
                                        raise CollectorBrowserError("sign_in_required",
                                                                    CARD_LOGIN_ACTION if card_mode else MARKET_LOGIN_ACTION)
                            else:
                                await changed.wait()
                    if card_mode and expected in saved and "neighbors" not in saved:
                        async with asyncio.timeout(5):
                            while "neighbors" not in saved and not page.is_closed() and not errors:
                                changed.clear()
                                await changed.wait()
                    if not card_mode and "shop" in saved:
                        board = page.get_by_text("Greenmarket Board", exact=True).first
                        # The shop response can arrive before the page mounts the board button.
                        await board.click(timeout=5000)
                        async with asyncio.timeout(10):
                            while not {"crop_list", "seed_list"}.issubset(saved) and not page.is_closed() and not errors:
                                changed.clear()
                                await changed.wait()
                else:
                    print("Sign in on the official Planet Card and choose your role." if card_mode else
                          "Sign in on the official page and open your shop. Open the crop board for listings.", flush=True)
                    print("Close this dedicated window when finished.", flush=True)
                    while not page.is_closed() and not errors:
                        changed.clear()
                        await changed.wait()
            except (TimeoutError, Error):
                pass
            if pending:
                await asyncio.gather(*tuple(pending))
    if errors:
        print(errors[0], file=sys.stderr, flush=True)
    if completed_readings is not None and expected in saved:
        if card_mode:
            if roster_role:
                completed_readings.append(card.records[roster_role])
            else:
                completed_readings.extend(row for row in card.records.values() if row["status"] == "ok")
        else:
            completed_readings.extend(market_views.values())
    return expected in saved


async def refresh_once(directory: Path, channel: str, source: str, *, completed_readings: list[dict] | None = None,
                       roster_role: tuple[str, str] | None = None) -> dict:
    """Try one headless visit and preserve the outcome for the next assistant session."""
    book = Journal(directory / "companion.sqlite3")
    if not (directory / "browser").is_dir():
        return book.finish_refresh(source, "not_connected")
    if source == "web_check_in":
        from . import checkin
        result = await checkin.browser_status(directory, channel)
        if result["status"] != "ok":
            return {**book.finish_refresh(source, result["status"]), "action": result.get("action")}
        record = {"observed_at": result["observed_at"], **result["today"]}
        with book.open() as db:
            db.execute("BEGIN IMMEDIATE")
            checkin.remember(db, record)
        return {**book.finish_refresh(source, "refreshed"), "reading": record}
    try:
        from playwright.async_api import Error as BrowserError
    except ImportError:
        return book.finish_refresh(source, "browser_extra_required")
    try:
        saved = await collect(directory, channel, True, page_url=CARD_PAGE if source in {"planet_card", "neighbor_roster"} else MARKET_PAGE,
                              completed_readings=completed_readings, roster_role=roster_role)
    except CollectorBrowserError as error:
        return {**book.finish_refresh(source, error.status), "action": str(error)}
    except (BrowserError, OSError):
        return book.finish_refresh(source, "browser_unavailable")
    return book.finish_refresh(source, "refreshed" if saved else "no_complete_observation")


async def refresh_sources(directory: Path, channel: str, sources: list[str], interval_minutes: int | None,
                          notification_destination=None):
    """Refresh each selected page in sequence, optionally repeating until the operator stops it."""
    from .connection_status import regular_collector_configured, request_collection
    from .chrome_collector import RELAY_WAIT_SECONDS

    # Keep the user's selected Windows route for the lifetime of this command,
    # including when Chrome closes or the connection is removed between passes.
    regular_chrome = sys.platform == "win32" and regular_collector_configured(directory)
    while True:
        results = []
        check_watches = not sources
        for source in sources:
            if regular_chrome:
                result = await request_collection(directory, source, wait_seconds=RELAY_WAIT_SECONDS)
            else:
                result = await refresh_once(directory, channel, source)
            print(json.dumps(result), flush=True)
            results.append(result["status"])
            if source == "market" and result["status"] in {"refreshed", "partial"}:
                check_watches = True
        if notification_destination is not None and check_watches:
            from .alerts import dispatch
            delivery = await asyncio.to_thread(dispatch, directory, notification_destination)
            print(json.dumps(delivery), flush=True)
            if any(row["status"] != "accepted" for row in delivery["attempts"]):
                results.append("notification_problem")
        if interval_minutes is None:
            return all(status in {"refreshed", "partial"} for status in results)
        await asyncio.sleep(interval_minutes * 60)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, required=True, help="Private directory for this one player's dedicated browser profile and market observations")
    parser.add_argument("--channel", choices=("msedge", "chrome", "chromium"),
                        default="msedge" if sys.platform == "win32" else "chrome")
    parser.add_argument("--refresh", action="store_true",
                        help="Refresh the selected source through the configured collector")
    parser.add_argument("--interval-minutes", type=int, help="With --refresh or --notify-watches, repeat after this many minutes until stopped")
    parser.add_argument("--notify-watches", action="store_true",
                        help="Send matching market watches to your configured ntfy topic. Alone, check saved prices once.")
    parser.add_argument("--sign-in-browser", type=Path, metavar="BROWSER",
                        help="Open Chrome on Linux or Edge/Chrome on Windows at this absolute path for sign-in")
    sources = parser.add_mutually_exclusive_group()
    sources.add_argument("--status", action="store_true", help="Show what this collector saved and when, without opening a browser")
    sources.add_argument("--planet-card", action="store_true", help="Open the official HoYoLAB Planet Card for profile, progress and available Neighbor data")
    sources.add_argument("--all", action="store_true",
                         help="Read the shop and Planet Card in sequence. With --sign-in-browser, open the shop, Planet Card and web check-in for sign-in.")
    sources.add_argument("--web-check-in", action="store_true",
                        help="Select the web check-in page. Reads check-in status unless opening the browser for sign-in.")
    args = parser.parse_args()
    if args.sign_in_browser is not None:
        if not supports_session_restore(args.channel):
            parser.error("--sign-in-browser requires Chrome on Linux or Edge/Chrome on Windows")
        if sys.platform == "win32":
            expected = "msedge.exe" if args.channel == "msedge" else "chrome.exe"
            if args.sign_in_browser.name.lower() != expected:
                parser.error(f"--sign-in-browser must point to {expected} for --channel {args.channel}")
        if args.status or args.refresh or args.notify_watches or args.interval_minutes is not None:
            parser.error("--sign-in-browser opens sign-in only. Run a separate refresh after closing the browser.")
    if args.status and (args.refresh or args.notify_watches or args.interval_minutes is not None):
        parser.error("--status reads saved observations and cannot be combined with refresh or notifications")
    if args.interval_minutes is not None and (not (args.refresh or args.notify_watches) or args.interval_minutes < 1):
        parser.error("--interval-minutes requires --refresh or --notify-watches and a positive whole number of minutes")
    destination = None
    if args.notify_watches:
        if args.web_check_in or args.planet_card or (args.all and not args.refresh):
            parser.error("--notify-watches works on saved market readings or with a market refresh")
        from .alerts import Destination
        try:
            destination = Destination.configured()
        except ValueError as error:
            parser.error(str(error))
    pages = [MARKET_PAGE, CARD_PAGE] if args.all else [CARD_PAGE if args.planet_card else MARKET_PAGE]
    try:
        directory = args.state_dir.resolve()
        if args.sign_in_browser is not None:
            if args.web_check_in or args.all:
                from .checkin import PAGE
                pages = [PAGE] if args.web_check_in else [*pages, PAGE]
            sign_in_browser(directory, args.sign_in_browser, pages, channel=args.channel)
            print("Collector browser closed. Run the collector and verify the saved observation times.")
            return
        if args.status:
            from .connection_status import connection_status
            result = connection_status(directory, include_section_dates=True)
            # A console receipt needs the reading times and sections, without account identifiers.
            cards = [{"observed_at": card["snapshot_observed_at"],
                      "complete_planet_card_at": card["complete_planet_card_at"],
                      "sections": card["sections"]} for card in result["planet_cards"]]
            receipt = {"status": result["status"], "planet_cards": cards, "market_views": result["market_views"],
                       "web_check_in_observed_at": result["web_check_in_observed_at"],
                       "local_refresh": result["local_refresh"], "collector_refresh": result["collector_refresh"]}
            if "reconnect_actions" in result:
                receipt["reconnect_actions"] = result["reconnect_actions"]
            print(json.dumps(receipt, indent=2))
            return
        if args.refresh or args.web_check_in or destination is not None:
            sources = ["web_check_in"] if args.web_check_in else ["planet_card" if page == CARD_PAGE else "market" for page in pages]
            if destination is not None and not args.refresh:
                sources = []
            complete = asyncio.run(refresh_sources(directory, args.channel, sources, args.interval_minutes, destination))
            if not complete:
                parser.exit(1, "Check the collector result above. Saved readings remain available.\n")
        else:
            book = Journal(directory / "companion.sqlite3")
            missing = []
            for page in pages:
                saved = asyncio.run(collect(directory, args.channel, False, page_url=page, advance_when_saved=args.all))
                if saved:
                    # Preserve a successful reconnect even if the player closes the next page early.
                    book.finish_refresh("planet_card" if page == CARD_PAGE else "market", "refreshed")
                else:
                    missing.append("Planet Card" if page == CARD_PAGE else "Starmigo shop")
            if missing:
                parser.exit(1, f"No complete new reading for {', '.join(missing)}. "
                            "Other saved readings remain available. Check sign-in and role selection on the missing page.\n")
    except KeyboardInterrupt:
        parser.exit(130, "Collector stopped. Saved readings remain available.\n")
    except ModuleNotFoundError:
        parser.exit(2, "Install the browser extra first: uv sync --extra browser\n")
    except CollectorBrowserError as error:
        parser.exit(1, f"{error}\n")
    except (OSError, RuntimeError, sqlite3.Error):
        parser.exit(1, "Could not open private storage or the dedicated browser. Check the directory and browser installation.\n")
    if destination is None or args.refresh:
        print("Observation saved. Your MCP can read it from this private directory.")
