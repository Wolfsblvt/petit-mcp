"""Open a dedicated browser profile for first-party Starmigo sign-in and local reads."""

import argparse
import asyncio
import json
import os
from pathlib import Path
import tempfile
from uuid import uuid4

from .market import MARKET_PAGE, observation, response_kind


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


async def collect(directory: Path, channel: str, refresh: bool, page_url: str = MARKET_PAGE, fixture=None) -> bool:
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
    async with async_playwright() as driver:
        context = await driver.chromium.launch_persistent_context(
            str(directory / "browser"), channel=channel, headless=refresh,
            accept_downloads=False, args=["--disable-sync"],
        )
        try:
            page = context.pages[0] if context.pages else await context.new_page()
            if fixture:
                await fixture(page)

            async def capture(response):
                kind = response_kind(response.url)
                if not kind or response.request.method != "GET" or response.status != 200:
                    return
                try:
                    record = observation(kind, await response.json())
                    if record is None:
                        return
                    record["visit"] = visit
                    save(directory / (kind + ".json"), record)
                    saved.add(kind)
                    print(f"Saved {kind} observation.", flush=True)
                    changed.set()
                except (Error, ValueError, OSError):
                    errors.append("Could not read or save a market response.")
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
                if refresh:
                    async with asyncio.timeout(45):
                        while "shop" not in saved and not page.is_closed() and not errors:
                            changed.clear()
                            await changed.wait()
                    if "shop" in saved:
                        board = page.get_by_text("Greenmarket Board", exact=True).first
                        if await board.is_visible():
                            await board.click(timeout=5000)
                            async with asyncio.timeout(10):
                                while "crop_list" not in saved and not page.is_closed() and not errors:
                                    changed.clear()
                                    await changed.wait()
                else:
                    print("Sign in on the official page and open your shop. Open the crop board for listings. Close this window when finished.", flush=True)
                    while not page.is_closed() and not errors:
                        changed.clear()
                        await changed.wait()
            except (TimeoutError, Error):
                pass
            if pending:
                await asyncio.gather(*tuple(pending))
        finally:
            await context.close()
    if errors:
        print(errors[0], flush=True)
    return "shop" in saved


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, required=True, help="Private directory for this one player's dedicated browser profile and market observations")
    parser.add_argument("--channel", choices=("msedge", "chrome", "chromium"), default="msedge")
    parser.add_argument("--refresh", action="store_true", help="Refresh your shop without opening a window, using this profile")
    args = parser.parse_args()
    try:
        success = asyncio.run(collect(args.state_dir.resolve(), args.channel, args.refresh))
    except ModuleNotFoundError:
        parser.exit(2, "Install the browser extra first: uv sync --extra browser\n")
    except (OSError, RuntimeError):
        parser.exit(1, "Could not open private storage or the dedicated browser. Check the directory and browser installation.\n")
    if not success:
        parser.exit(1, "No new shop observation. Existing observations are preserved. Reopen the player connection to check sign-in and role selection.\n")
    print("Shop observation saved. Your MCP can read it from this private directory.")
