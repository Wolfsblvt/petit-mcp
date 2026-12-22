"""Use Chrome Native Messaging to save selected Petit Planet readings locally."""

import argparse
import asyncio
from datetime import datetime
import errno
import json
import os
from pathlib import Path
import re
import select
import shlex
import shutil
import signal
import socket
import sqlite3
import stat
import struct
import sys
from uuid import uuid4

from . import checkin
from .account import now
from .connect import save_market
from .connection_status import REFRESH_SOCKET, request_collection
from .journal import Journal
from .market import API_HOST, API_PREFIX, MARKET_PAGE, observation
from .transfer import ingest_packet, player_packet

HOST = "com.wolfsblvt.petit_planet"
SOURCE = "HoYoLAB Planet Card"
READER_END = """
const permitRequest = typeof permissionHandler === "string"
    ? () => window.webkit.messageHandlers[permissionHandler].postMessage(null)
    : null;
return JSON.stringify(await readDisplayedCard(expectedRole, typeof retainedCard === "boolean" && retainedCard, null, Date.now() + 18000, permitRequest));"""
MAX_MESSAGE = 1024 * 1024
RELAY_WAIT_SECONDS = 120
REQUESTS = {b"planet_card\n": "planet_card", b"market\n": "market", b"web_check_in\n": "web_check_in"}
READ_FAILURES = {
    "browser_in_use": "browser_in_use",
    "browser_unavailable": "browser_unavailable",
    "sign_in_required": "regular_chrome_sign_in_required",
    "different_planet": "different_planet",
    "card_changed": "different_planet",
    "unavailable": "no_complete_observation",
    "no_complete_observation": "no_complete_observation",
    "page_load_timed_out": "page_load_timed_out",
    "reader_timed_out": "reader_timed_out",
    "card_not_displayed": "card_not_displayed",
    "card_region_unavailable": "card_region_unavailable",
}


def read_message(stream):
    """Read Chrome's one-request framing without copying malformed data to diagnostics."""
    header = stream.read(4)
    if len(header) != 4:
        raise ValueError("Invalid native message.")
    size, = struct.unpack("=I", header)
    if not 0 < size <= MAX_MESSAGE:
        raise ValueError("Invalid native message size.")
    payload = stream.read(size)
    if len(payload) != size:
        raise ValueError("Incomplete native message.")
    data = json.loads(payload)
    if not isinstance(data, dict):
        raise ValueError("Invalid native message.")
    return data


def write_message(stream, response):
    payload = json.dumps(response, ensure_ascii=False).encode("utf-8")
    stream.write(struct.pack("=I", len(payload)))
    stream.write(payload)
    stream.flush()


def read_role(uid: str, server: str) -> dict:
    if not re.fullmatch(r"[0-9]{1,20}", uid) or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", server):
        raise ValueError("Use the numeric Planet UID and its exact server identifier.")
    return {"uid": uid, "server": server}


def numbers(row: dict, keys: tuple[str, ...]) -> dict:
    return {key: row[key] for key in keys if type(row.get(key)) is int and 0 <= row[key] < 2**53}


def display_name(value) -> bool:
    return isinstance(value, str) and bool(value.strip()) and len(value) <= 200 and value.isprintable()


def projected_facts(facts: dict) -> dict:
    """Keep only the visible Card fields understood by the companion."""
    kept = {}
    if "profile" in facts:
        profile = facts["profile"]
        details = numbers(profile, ("level", "tree_level", "active_days"))
        details.update({key: profile[key].strip() for key in ("planet", "galaxy") if display_name(profile.get(key))})
        activity = {}
        if isinstance(raw := profile.get("activity"), dict):
            if type(raw.get("online_at_observation")) is bool:
                activity["online_at_observation"] = raw["online_at_observation"]
            for key in ("registered_at", "last_login_at"):
                if isinstance(stamp := raw.get(key), str):
                    try:
                        if datetime.fromisoformat(stamp).utcoffset() is not None:
                            activity[key] = stamp
                    except ValueError:
                        continue
        if activity:
            details["activity"] = activity
        if details:
            kept["profile"] = details
    if "omnidex" in facts:
        omnidex = facts["omnidex"]
        details = numbers(omnidex, ("collected", "total", "score", "recent_score", "recent_achievement_score"))
        if isinstance(categories := omnidex.get("categories"), list):
            details["categories"] = [numbers(row, ("type_id", "collected", "total"))
                                      for row in categories if isinstance(row, dict)]
        if details:
            kept["omnidex"] = details
    if "neighbors" in facts and isinstance(rows := facts["neighbors"].get("entries"), list):
        residents = [{"name": row["name"].strip(), **numbers(row, ("favor_level",))}
                     for row in rows if isinstance(row, dict) and display_name(row.get("name"))]
        if residents:
            kept["neighbors"] = {"entries": residents, "returned_count": len(residents)}
    return kept


def record(message: dict, role: dict, journal: Journal) -> dict:
    """Publish only a dated observation for the explicitly selected role."""
    operation = message.get("operation")
    if operation == "role":
        return {"status": "ready", "role": role,
                "check_in": {"page": checkin.PAGE, "info": checkin.INFO, "event": checkin.EVENT_ID},
                "market": {"page": MARKET_PAGE, "api": f"https://{API_HOST}{API_PREFIX}"}}
    result = message.get("result")
    if operation not in {"record", "record_check_in", "record_market"} or not isinstance(result, dict):
        raise ValueError("Unknown native operation.")
    outcome = result.get("status")
    if not isinstance(outcome, str):
        raise ValueError("Invalid observation outcome.")
    if operation == "record_check_in":
        return record_check_in(result, outcome, journal)
    if operation == "record_market":
        return record_market(result, outcome, journal)
    if outcome in READ_FAILURES:
        return journal.finish_refresh("planet_card", READ_FAILURES[outcome])
    reading = result.get("reading")
    if outcome != "ok" or not isinstance(reading, dict) or reading.get("source") != SOURCE:
        raise ValueError("Invalid Planet Card reading.")
    if reading.get("role") != role:
        return journal.finish_refresh("planet_card", "different_planet")
    facts = reading.get("facts")
    allowed = {"profile", "omnidex", "neighbors"}
    if not isinstance(facts, dict) or not facts or not facts.keys() <= allowed or not all(
        isinstance(section, dict) and section for section in facts.values()
    ):
        raise ValueError("Invalid Planet Card sections.")
    facts = projected_facts(facts)
    if not facts:
        return journal.finish_refresh("planet_card", "no_complete_observation")
    complete = {"profile", "omnidex"} <= facts.keys()
    journal.remember({
        "role": role, "source": SOURCE, "facts": facts, "observed_at": now(),
        "status": "ok" if complete else "partial",
        "coverage": "Player-selected Planet Card in regular Chrome. Omnidex totals do not identify individual missing entries.",
    })
    return journal.finish_refresh("planet_card", "refreshed" if complete else "no_complete_observation")


def record_check_in(result: dict, outcome: str, journal: Journal) -> dict:
    """Keep the check-in observation account-level and separate from the Planet Card."""
    if outcome == "planet_card_unverified":
        return journal.finish_refresh("web_check_in", outcome)
    if outcome in READ_FAILURES:
        return journal.finish_refresh("web_check_in", READ_FAILURES[outcome])
    if outcome != "ok":
        raise ValueError("Invalid web check-in result.")
    with journal.open() as db:
        db.execute("BEGIN IMMEDIATE")
        checkin.remember(db, {"observed_at": now(), "checked_in": result.get("checked_in"),
                              "days_claimed": result.get("days_claimed")})
    return journal.finish_refresh("web_check_in", "refreshed")


def record_market(result: dict, outcome: str, journal: Journal) -> dict:
    """Publish one Starmigo visit. A board left from an older visit cannot match its home quote."""
    if outcome in READ_FAILURES:
        return journal.finish_refresh("market", READ_FAILURES[outcome])
    if outcome != "ok":
        raise ValueError("Invalid market result.")
    home = observation("shop", {"retcode": 0, "data": result.get("shop")})
    if not home or home["facts"]["crops"] is None:
        return journal.finish_refresh("market", "no_complete_observation")
    visit = uuid4().hex
    directory = journal.path.parent
    home["visit"] = visit
    for kind in ("crop_list", "seed_list"):
        board = observation(kind, {"retcode": 0, "data": result.get(kind)}, request_url="?filter_item_id=0")
        if board is not None:
            board["visit"] = visit
            save_market(directory, journal, board)
    # The MCP uses a newer home quote as the sign that this market visit can be read.
    save_market(directory, journal, home)
    return journal.finish_refresh("market", "refreshed")


def stage_extension(root: Path, destination: Path) -> None:
    """Stage an unpacked extension from the existing first-party Card reader."""
    source = (root / "products/ios/App/read-planet-card.js").read_text(encoding="utf-8").rstrip()
    if not source.endswith(READER_END):
        raise ValueError("The Planet Card reader entry point has changed.")
    destination.mkdir(parents=True, mode=0o700)
    for name in ("manifest.json", "collector.js", "read-market.js"):
        shutil.copyfile(root / "products/chrome" / name, destination / name)
    (destination / "read-planet-card.js").write_text(source.removesuffix(READER_END) + "\n", encoding="utf-8")


def register_host(config: Path, state: Path, origin: str, role: dict, refresh_state: Path | None = None) -> None:
    """Write Linux Chrome's extension-scoped manifest and a private executable launcher."""
    if not config.is_dir() or not state.is_dir() or (refresh_state is not None and not refresh_state.is_dir()):
        raise ValueError("Choose the existing Chrome user-data directory and private collector directory.")
    manifest = config / "NativeMessagingHosts" / (HOST + ".json")
    launcher = state / "petit-chrome-host"
    if manifest.exists() or launcher.exists():
        raise ValueError("The collector is already registered. Inspect its current configuration before replacing it.")
    manifest.parent.mkdir(mode=0o700, exist_ok=True)
    command = [sys.executable, "-m", "petit_mcp.chrome_collector", "native",
               str(state), role["uid"], role["server"], origin]
    if refresh_state is not None:
        command.extend(("--refresh-state", str(refresh_state)))
    with open(launcher, "x", encoding="utf-8", newline="\n", opener=private_file(0o700)) as handle:
        handle.write("#!/bin/sh\nexec " + shlex.join(command) + ' "$@"\n')
    try:
        with open(manifest, "x", encoding="utf-8", opener=private_file(0o600)) as handle:
            json.dump({"name": HOST, "description": "Dear Little Planet Collector", "path": str(launcher),
                       "type": "stdio", "allowed_origins": [origin]}, handle)
    except OSError:
        launcher.unlink()
        raise


def private_file(mode: int):
    return lambda path, flags: os.open(path, flags, mode)


def bind_refresh_socket(receiver: socket.socket, path: Path) -> None:
    """Recover a socket orphaned by a killed host while holding the directory lock."""
    try:
        receiver.bind(str(path))
        return
    except OSError as error:
        if error.errno != errno.EADDRINUSE:
            raise

    stale = path.lstat()
    if not stat.S_ISSOCK(stale.st_mode) or stale.st_uid != os.getuid():
        raise ValueError("Unexpected object at the refresh socket path.")
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as probe:
        try:
            probe.connect(str(path))
        except ConnectionRefusedError:
            pass
        else:
            raise ValueError("A collector is already accepting refresh requests.")
    if not os.path.samestat(stale, path.lstat()):
        raise ValueError("The refresh socket changed while reconnecting.")
    path.unlink()
    receiver.bind(str(path))


def forward_refreshes(directory: Path, incoming, outgoing) -> None:
    """Forward only fixed source names while Chrome keeps the native messaging pipe open."""
    if sys.platform == "win32":
        from .windows_chrome import serve_refreshes as serve_windows
        serve_windows(directory, incoming, outgoing)
        return
    import fcntl  # Chrome native messaging is registered on Linux only.

    descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        directory_stat = os.fstat(descriptor)
        if directory_stat.st_uid != os.getuid() or stat.S_IMODE(directory_stat.st_mode) & 0o077:
            raise ValueError("Use a private state directory owned by the Chrome user.")
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        serve_refreshes(directory / REFRESH_SOCKET, incoming, outgoing)
    finally:
        os.close(descriptor)


def serve_refreshes(path: Path, incoming, outgoing) -> None:
    """Serve the private refresh socket until Chrome closes the pipe."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as receiver:
        mask = os.umask(0o177)
        try:
            bind_refresh_socket(receiver, path)
        finally:
            os.umask(mask)
        owned = path.stat()
        try:
            write_message(outgoing, {"status": "listening"})
            while True:
                ready, _, _ = select.select([receiver, incoming], [], [])
                if incoming in ready:
                    return  # The host accepts no further payloads on this channel.
                source = REQUESTS.get(receiver.recv(32))
                if source is not None:
                    write_message(outgoing, {"source": source})
        finally:
            try:
                if os.path.samestat(owned, path.lstat()):
                    path.unlink()
            except FileNotFoundError:
                pass


def publish_readings(journal: Journal, destination: Path) -> None:
    """Use the existing same-player transfer for a separate state directory on this host."""
    packet, _ = player_packet(journal.path.parent, readings_only=True)
    packet["collector_refresh"] = journal.refresh_status()
    ingest_packet(packet, destination, from_pipe=True)


def stop_listener(_number, _frame):
    raise SystemExit(0)


def native_session(state: Path, role: dict, expected_origin: str, caller: str,
                   refresh_state: Path | None = None) -> None:
    """Serve exactly the selected origin, role and journal over Chrome's binary streams."""
    try:
        if caller != expected_origin:
            raise ValueError("Unexpected caller.")
        message = read_message(sys.stdin.buffer)
        if message.get("operation") == "listen":
            signal.signal(signal.SIGTERM, stop_listener)
            forward_refreshes(refresh_state or state, sys.stdin.buffer, sys.stdout.buffer)
            return
        journal = Journal(state / "companion.sqlite3")
        response = record(message, role, journal)
        if message.get("operation") != "role" and refresh_state is not None and refresh_state != state:
            publish_readings(journal, refresh_state)
    except (ValueError, OSError, sqlite3.Error):
        response = {"status": "browser_unavailable"}
    write_message(sys.stdout.buffer, response)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    stage = commands.add_parser("stage")
    stage.add_argument("checkout", type=Path)
    stage.add_argument("destination", type=Path)
    register = commands.add_parser("register")
    register.add_argument("chrome_config", metavar="CHROME_USER_DATA", type=Path)
    register.add_argument("state", type=Path)
    register.add_argument("uid")
    register.add_argument("server")
    register.add_argument("extension_id")
    register.add_argument("--refresh-state", type=Path)
    request = commands.add_parser("request", help="Ask a running local Chrome collector to refresh one source")
    request.add_argument("state", type=Path)
    request.add_argument("source", choices=("planet_card", "market", "web_check_in"))
    native = commands.add_parser("native")
    native.add_argument("state", type=Path)
    native.add_argument("uid")
    native.add_argument("server")
    native.add_argument("expected_origin")
    native.add_argument("caller")
    native.add_argument("--refresh-state", type=Path)
    args = parser.parse_args()
    if args.command == "native":
        try:
            role = read_role(args.uid, args.server)
        except ValueError:
            write_message(sys.stdout.buffer, {"status": "browser_unavailable"})
            return
        native_session(args.state, role, args.expected_origin, args.caller, args.refresh_state)
        return
    try:
        if args.command == "stage":
            stage_extension(args.checkout.resolve(), args.destination.resolve())
        elif args.command == "request":
            if not args.state.is_dir():
                raise ValueError("Choose the existing private Chrome collector directory.")
            # The MCP can answer sooner. The operating relay still needs the eventual receipt to transfer it.
            result = asyncio.run(request_collection(args.state.resolve(), args.source, wait_seconds=RELAY_WAIT_SECONDS))
            status = result["status"]
            print(json.dumps({"source": args.source, "status": status}))
            if status not in {"refreshed", "partial"}:
                raise SystemExit(1)
        else:
            if not sys.platform.startswith("linux") or not re.fullmatch(r"[a-p]{32}", args.extension_id):
                raise ValueError("Register with the loaded Chrome extension ID on Linux.")
            role = read_role(args.uid, args.server)
            origin = "chrome-extension://" + args.extension_id + "/"
            register_host(args.chrome_config.resolve(), args.state.resolve(), origin, role,
                          args.refresh_state.resolve() if args.refresh_state else None)
    except (ValueError, OSError) as exc:
        parser.exit(1, str(exc) + "\n")


if __name__ == "__main__":
    main()
