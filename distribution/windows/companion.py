"""Player entry point inside the portable Windows folder."""

import json
import os
from pathlib import Path
import site
import sys


def load_packages():
    """Run the bundled wheels' .pth setup without loading a user's other Python packages."""
    site.addsitedir(str(Path(sys.executable).parent / "Lib" / "site-packages"))


def choose_share(directory: Path) -> list[str]:
    """Choose one reading to pass to the existing workspace consent flow."""
    from petit_mcp.journal import Journal
    from petit_mcp.market import latest_market

    book = Journal(directory / "companion.sqlite3")
    choices = []
    for role in book.saved_roles() if book.path.is_file() else []:
        uid, region = role["uid"], role["server"]
        label = f"{json.dumps(uid)} on {json.dumps(region)}"
        selector = ["--uid", uid, "--region", region]
        if book.latest(uid, region, profile_or_omnidex=True):
            choices.append((f"Planet Card profile and Omnidex for {label}", selector))
        roster = book.observed_neighbors(uid, region)
        if roster["status"] == "observed" and roster["source"] == "HoYoLAB Planet Card":
            choices.append((f"Displayed Neighbor names for {label}", [*selector, "--neighbor-roster"]))
    shop = latest_market(directory, "shop", book.imported_market("shop"))
    if shop:
        choices.append(("Home shop", ["--home-shop"]))
        board = latest_market(directory, "crop_list", book.imported_market("crop_list"))
        if board and shop.get("visit") and shop["visit"] == board.get("visit"):
            choices.append(("Home bids and Greenmarket Board, including listed visit codes", ["--crop-board"]))
    if latest_market(directory, "seed_list", book.imported_market("seed_list")):
        choices.append(("Seed board, including listed visit codes", ["--seed-board"]))
    if not choices:
        raise SystemExit("Open Connect Petit Planet first to save a Planet Card, shop or seed board.")
    numbered = {str(index): option for index, option in enumerate(choices, 1)}
    for index, (name, _) in numbered.items():
        print(f"{index}. {name}")
    choice = input("Which reading do you want to share? Enter a number, or press Enter to cancel: ").strip()
    if not choice:
        raise SystemExit("Cancelled.")
    if choice not in numbered:
        raise SystemExit("Choose a listed number.")
    _, selection = numbered[choice]
    if selection in (["--home-shop"], ["--crop-board"], ["--seed-board"]):
        label = input("Name this shop for your assistant (for example garden): ").strip()
        if not label:
            raise SystemExit("Cancelled.")
        selection.append(label)
    server = input("Enter the HTTPS /mcp address from your workspace operator, or press Enter to cancel: ").strip()
    if not server:
        raise SystemExit("Cancelled.")
    return ["--server", server, *selection]


def main():
    load_packages()
    root = Path(__file__).resolve().parent
    directory = Path(os.environ.get("PETIT_STATE_DIR", root / "Player")).resolve()
    if sys.argv[1:2] == ["chrome-stage"]:
        from petit_mcp.chrome_collector import stage_extension
        stage_extension(Path(sys.argv[2]), root / "Chrome Extension")
        return
    if sys.argv[1:2] == ["chrome-native"]:
        from petit_mcp.windows_chrome import native
        native(root, sys.argv[2])
        return
    if sys.argv[1:2] == ["chrome-disconnect"]:
        from petit_mcp.windows_chrome import disconnect
        try:
            disconnect(root)
        except (ValueError, OSError) as exc:
            raise SystemExit(str(exc)) from None
        print("Regular Chrome disconnected. Your Player journal is still here.")
        return
    if sys.argv[1:2] == ["chrome-connect"]:
        from petit_mcp.windows_chrome import register
        args = sys.argv[2:]
        if not args:
            from petit_mcp.journal import Journal
            print(f"Private journal: {directory}")
            print(f"In regular Chrome, open chrome://extensions, enable Developer mode, then Load unpacked:\n{root / 'Chrome Extension'}")
            print("Open your official Planet Card in that Chrome profile and check the planet UID and exact server.")
            book = Journal(directory / "companion.sqlite3")
            for role in book.saved_roles() if book.path.is_file() else []:
                print(f"Previously saved UID {role['uid']} | server {role['server']}")
            args = [input("Extension ID: ").strip(), input("Planet UID: ").strip(), input("Server identifier: ").strip()]
        if len(args) != 3:
            raise SystemExit("Supply the extension ID, numeric Planet UID and exact server identifier.")
        extension, uid, server = args
        try:
            register(root, directory, uid, server, extension)
        except (ValueError, OSError) as exc:
            raise SystemExit(str(exc)) from None
        print("Registered. Reload the extension in chrome://extensions, then click its icon for the first read.")
        print("Keep Chrome open for automatic and MCP-requested readings. Check the icon and saved dates for results.")
        return
    if sys.argv[1:2] == ["export-readings"]:
        from petit_mcp.transfer import main as transfer
        transfer(["export-readings", "--state-dir", str(directory), *sys.argv[2:]])
        return
    if sys.argv[1:2] == ["plan"]:
        from petit_mcp.play import main as plan
        plan(["--state-dir", str(directory), *sys.argv[2:]])
        return
    if sys.argv[1:2] == ["collector"]:
        from petit_mcp.connect import main as collect
        sys.argv = ["petit-connect", "--state-dir", str(directory), *sys.argv[2:]]
        collect()
        return
    if len(sys.argv) < 2 or sys.argv[1] not in {"connect", "refresh", "serve", "share"}:
        raise SystemExit("Choose chrome-connect, chrome-disconnect, connect, refresh, serve, share, plan --help, collector --help or export-readings --help.")
    operation = sys.argv[1]
    if operation not in {"share", "serve"} and len(sys.argv) != 2:
        raise SystemExit("Additional options are available for share, serve, plan and collector.")
    os.environ["PETIT_STATE_DIR"] = str(directory)
    if operation == "share":
        from petit_mcp.share import main as share
        args = sys.argv[2:] or choose_share(directory)
        sys.argv = ["petit-share", "--state-dir", str(directory), *args]
        share()
        return
    if operation == "serve":
        from petit_mcp.stdio import main as serve
        serve(sys.argv[2:])
        return
    if operation == "refresh":
        from petit_mcp.connection_status import regular_collector_configured
        if regular_collector_configured(directory):
            import asyncio
            from petit_mcp.connect import refresh_sources
            if not asyncio.run(refresh_sources(directory, "msedge", ["market", "planet_card", "web_check_in"], None)):
                raise SystemExit("Check the collector result above. Saved readings remain available.")
            return
    from petit_mcp.connect import main as collect
    print(f"Your private player folder: {directory}", flush=True)
    sys.argv = ["petit-connect", "--all", "--state-dir", str(directory)]
    if operation == "refresh":
        sys.argv.append("--refresh")
    collect()


if __name__ == "__main__":
    main()
