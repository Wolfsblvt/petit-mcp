"""Share one player-selected Planet Card, shop, crop board or seed board with their workspace."""

import argparse
import asyncio
import json
import logging
import os
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit

import httpx
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client

from .journal import Journal
from .visits import favor_levels
from .connect import refresh_once
from .market import latest_market
from .collector_metadata import client_metadata, document
from .share_auth import BrowserConsent, CollectorLogin, CollectorOAuth
from .submitted import BoardDisplay, Role, SubmittedBoard, SubmittedCard, SubmittedRoster, SubmittedSeedBoard, SubmittedShop

Reading = SubmittedCard | SubmittedRoster | SubmittedShop | SubmittedBoard | SubmittedSeedBoard


class ShareError(Exception):
    """A message prepared for the player, with no raw provider response."""


class RefreshError(ShareError):
    """A fixed collector outcome that may be reported to the approved workspace."""

    def __init__(self, reason: str):
        self.reason = reason
        if reason == "profile_in_use":
            super().__init__("The dedicated collector profile is in use. Finish the open sign-in or refresh, then retry. No reading was uploaded.")
            return
        super().__init__(f"Collector refresh ended with {reason}. No reading was uploaded.")


def roster_reading(role, observed_at, section, *, include_favor=False) -> SubmittedRoster:
    entries = section.get("entries")
    if not isinstance(entries, list):
        raise RefreshError("selected_reading_unavailable")
    names = []
    for row in entries:
        if isinstance(row, dict):
            name = row.get("npc_name") or row.get("name")
            if isinstance(name, str) and name.strip():
                names.append(name.strip())
    levels = None
    if include_favor:
        matched = favor_levels(section)
        levels = {name: matched[name.casefold()] for name in names if name.casefold() in matched}
    return SubmittedRoster(role=role, observed_at=observed_at, names=names, favor_levels=levels,
                           unnamed_rows=max(len(entries), section.get("returned_count", len(entries))) - len(names))


def local_card(directory: Path, uid: str | None, region: str | None, *, roster=False, include_favor=False) -> SubmittedCard | SubmittedRoster:
    book = Journal(directory / "companion.sqlite3")
    if not book.path.is_file():
        raise ShareError("Open petit-connect --planet-card to save a Planet Card first.")
    roles = [r for r in book.saved_roles() if (uid is None or uid == r["uid"]) and (region is None or region == r["server"])]
    if not roles:
        raise ShareError("No matching saved Planet Card. Check the directory and role selection.")
    if len(roles) > 1:
        choices = ", ".join(json.dumps([r["uid"], r["server"]]) for r in roles)
        raise ShareError("Choose --uid and --region from the saved roles: " + choices)
    role = roles[0]
    if roster:
        reading = book.observed_neighbors(role["uid"], role["server"])
        if reading["status"] != "observed" or reading["source"] != "HoYoLAB Planet Card":
            raise ShareError("This planet has no saved Planet Card Neighbor section. Open the Neighbor view in the collector.")
        return roster_reading(role, reading["observed_at"], reading, include_favor=include_favor)
    card = book.latest(role["uid"], role["server"], profile_or_omnidex=True)
    if card is None:
        raise ShareError("This planet has no saved profile or Omnidex reading to share.")
    return SubmittedCard.model_validate(card)


def system_vault():
    if sys.platform == "win32":
        from keyring.backends.Windows import WinVaultKeyring
        return WinVaultKeyring()
    if sys.platform == "darwin":
        from keyring.backends.macOS import Keyring
        return Keyring()
    from keyring.backends.SecretService import Keyring
    return Keyring()


def local_shop(directory: Path, label: str) -> SubmittedShop:
    book = Journal(directory / "companion.sqlite3")
    shop = latest_market(directory, "shop", book.imported_market("shop"))
    if not shop:
        raise ShareError("Open your home shop with petit-connect and save a reading first.")
    return SubmittedShop.model_validate({**shop, "label": label})


async def tool(session: ClientSession, name: str, args: dict) -> dict:
    response = await session.call_tool(name, args)
    if response.isError or not response.content:
        raise ShareError("The community service could not complete " + name + ".")
    data = json.loads(response.content[0].text)
    if not isinstance(data, dict):
        raise ShareError("The community service returned an unexpected response.")
    return data


def paired_board(label: str, shop: dict | None, board: dict | None) -> SubmittedBoard:
    if (not shop or not board or not shop.get("visit") or shop["visit"] != board.get("visit")
            or shop.get("source") != "Starmigo" or board.get("source") != "Starmigo"
            or shop.get("kind") != "shop" or board.get("kind") != "crop_list"):
        raise RefreshError("selected_reading_unavailable")
    return SubmittedBoard(label=label, home_observed_at=shop["observed_at"], board_observed_at=board["observed_at"],
                          **BoardDisplay.model_validate(board["facts"]).display_facts(),
                          crop_refresh_end_unix=shop["facts"].get("crop_refresh_end_unix"),
                          home_bids=shop["facts"].get("crops"), listings=board["facts"]["entries"])


def seed_board(label: str, row: dict | None) -> SubmittedSeedBoard:
    if not row or row.get("source") != "Starmigo" or row.get("kind") != "seed_list" or not isinstance((row.get("facts") or {}).get("entries"), list):
        raise RefreshError("selected_reading_unavailable")
    return SubmittedSeedBoard(label=label, board_observed_at=row["observed_at"], listings=row["facts"]["entries"],
                              **BoardDisplay.model_validate(row["facts"]).display_facts())


async def fresh_reading(directory: Path, selected: Reading) -> Reading:
    """Project only a matching reading that this visit actually saved."""
    source = "planet_card" if isinstance(selected, (SubmittedCard, SubmittedRoster)) else "market"
    channel = os.environ.get("PETIT_BROWSER_CHANNEL", "msedge" if sys.platform == "win32" else "chrome")
    completed = []
    if isinstance(selected, SubmittedRoster):
        outcome = await refresh_once(directory, channel, "neighbor_roster", completed_readings=completed,
                                     roster_role=(selected.role.uid, selected.role.server))
    else:
        outcome = await refresh_once(directory, channel, source, completed_readings=completed)
    if outcome["status"] != "refreshed":
        raise RefreshError(outcome["status"])
    if isinstance(selected, SubmittedBoard):
        views = {row.get("kind"): row for row in completed}
        return paired_board(selected.label, views.get("shop"), views.get("crop_list"))
    for row in completed:
        if isinstance(selected, SubmittedSeedBoard) and row.get("kind") == "seed_list":
            return seed_board(selected.label, row)
        if isinstance(selected, SubmittedShop) and row.get("kind") == "shop":
            return SubmittedShop.model_validate({**row, "label": selected.label})
        if isinstance(selected, SubmittedCard) and row.get("role") == selected.role.model_dump():
            return SubmittedCard.model_validate(row)
        if isinstance(selected, SubmittedRoster) and row.get("role") == selected.role.model_dump() and row.get("source") == "HoYoLAB Planet Card":
            section = row.get("facts", {}).get("neighbors")
            if isinstance(section, dict) and isinstance(section.get("entries"), list):
                return roster_reading(selected.role, row["observed_at"], section,
                                      include_favor=selected.favor_levels is not None)
    raise RefreshError("selected_reading_unavailable")


async def share_to_workspace(session, login, reading: Reading, confirm, *, refresh_directory: Path | None = None) -> str:
    workspace = await tool(session, "get_workspace", {})
    workspace_id = workspace.get("workspace_id")
    if not isinstance(workspace_id, str) or not re.fullmatch(r"[a-f0-9]{64}", workspace_id):
        raise ShareError("The service could not identify a destination workspace.")
    if workspace.get("write_allowed") is not True:
        raise ShareError("Authorize planet.write before sharing a reading.")
    if not isinstance(reading, SubmittedCard):
        # A colon cannot appear in a label, region or UID. Approvals remain specific to each display.
        if isinstance(reading, SubmittedRoster):
            with_levels = reading.favor_levels is not None
            if with_levels and workspace.get("supports_favor_levels") is not True:
                raise ShareError("This workspace does not support favor levels yet. No roster was sent.")
            prefix = "roster-favor" if with_levels else "roster"
            approval_key = f"{prefix}:{reading.role.uid}:{reading.role.server}"
            name, argument = "share_neighbor_roster", "roster"
        elif isinstance(reading, SubmittedSeedBoard):
            approval_key, name, argument = "seed:" + reading.label, "share_seed_board", "board"
        elif isinstance(reading, SubmittedBoard):
            approval_key, name, argument = "board:" + reading.label, "share_crop_board", "board"
        else:
            approval_key, name, argument = reading.label, "share_home_shop", "shop"
        if not login.display_approved(workspace_id, approval_key):
            if not confirm(workspace, reading):
                return "cancelled"
            login.approve_display(workspace_id, approval_key)
    else:
        if not login.approved(workspace_id, reading.role):
            if not confirm(workspace, reading):
                return "cancelled"
            login.approve(workspace_id, reading.role)
        name, argument = "share_planet_observation", "card"
    if refresh_directory is not None:
        try:
            reading = await fresh_reading(refresh_directory, reading)
        except RefreshError as error:
            if isinstance(reading, SubmittedRoster):
                raise ShareError(f"{error} The workspace keeps its previously submitted Neighbor roster.") from None
            if isinstance(reading, (SubmittedBoard, SubmittedSeedBoard)):
                raise ShareError(f"{error} The workspace keeps its previously submitted board.") from None
            selector = {"shop_label": reading.label} if isinstance(reading, SubmittedShop) else {"planet": reading.role.model_dump()}
            try:
                report = await tool(session, "report_collector_failure", {
                    "expected_workspace": workspace_id, "reason": error.reason, **selector})
            except Exception:
                raise ShareError(f"{error} Delivery of the failure report is unconfirmed.") from None
            if report.get("status") == "reported":
                raise ShareError(f"{error} The workspace recorded this failed attempt.") from None
            raise ShareError(f"{error} The workspace has no confirmed failure report for this reading.") from None
    result = await tool(session, name, {
        argument: reading.model_dump(mode="json", exclude_none=True), "expected_workspace": workspace_id})
    if result.get("status") not in {"saved", "already_saved", "extended", "newer_board_preserved", "newer_roster_preserved"}:
        raise ShareError("The service could not merge this reading. Your original remains in the local journal.")
    return result["status"]


async def run(args):
    resource = urlsplit(args.server)
    if resource.scheme != "https" or not resource.hostname or resource.path != "/mcp" or resource.username or resource.password or resource.fragment or resource.query:
        raise ShareError("Enter the HTTPS /mcp URL of your community service.")
    login_path = args.state_dir / "community-login.sqlite3"
    market_label = args.home_shop or args.crop_board or args.seed_board
    if market_label and (args.uid or args.region):
        raise ShareError("Choose either a Planet Card role or a home shop label. Starmigo supplies no role for this shop.")
    if args.forget:
        if args.neighbor_roster:
            if not args.uid or not args.region:
                raise ShareError("Choose --uid and --region to forget repeat sharing for that planet's Neighbor roster.")
            role = Role(uid=args.uid, server=args.region)
            CollectorLogin.forget_display(login_path, args.server, f"roster:{role.uid}:{role.server}")
            CollectorLogin.forget_display(login_path, args.server, f"roster-favor:{role.uid}:{role.server}")
            return "Local repeat-sharing permission cleared for this Neighbor roster and service."
        if market_label:
            prefix = "board:" if args.crop_board else "seed:" if args.seed_board else ""
            approval_key = prefix + market_label
            CollectorLogin.forget_display(login_path, args.server, approval_key)
            return "Local repeat-sharing permission cleared for the selected reading, label and service."
        if login_path.is_file():
            CollectorLogin.forget(login_path, args.server, system_vault())
        return "Local sign-in and sharing permissions cleared for this service."
    if args.crop_board:
        book = Journal(args.state_dir / "companion.sqlite3")
        try:
            reading = paired_board(args.crop_board,
                latest_market(args.state_dir, "shop", book.imported_market("shop")),
                latest_market(args.state_dir, "crop_list", book.imported_market("crop_list")))
        except RefreshError:
            raise ShareError("Open the shop and Greenmarket Board in one collector visit to save a paired reading.") from None
        if not args.non_interactive:
            print("Selected home bids and crop listings, including the displayed visit codes:")
            print(reading.model_dump_json(indent=2, exclude_none=True))
    elif args.seed_board:
        book = Journal(args.state_dir / "companion.sqlite3")
        try:
            reading = seed_board(args.seed_board, latest_market(args.state_dir, "seed_list", book.imported_market("seed_list")))
        except RefreshError:
            raise ShareError("Open the seed listings with petit-connect and save a reading first.") from None
        if not args.non_interactive:
            print("Selected seed listings and their displayed visit codes:")
            print(reading.model_dump_json(indent=2, exclude_none=True))
    elif args.home_shop:
        reading = local_shop(args.state_dir, args.home_shop)
        if not args.non_interactive:
            print(f"Home shop {json.dumps(reading.label)} from {reading.observed_at.isoformat()}. "
                  "Use a separate collector directory for each player.")
            print(json.dumps(reading.facts.model_dump(exclude_none=True), indent=2))
    else:
        reading = local_card(args.state_dir, args.uid, args.region, roster=args.neighbor_roster,
                             include_favor=args.include_favor_levels)
        if not args.non_interactive and isinstance(reading, SubmittedRoster):
            print("Selected Neighbor roster, planet and observation time:")
            print(reading.model_dump_json(indent=2, exclude_none=True))
        elif not args.non_interactive:
            sections = ", ".join(reading.projected_facts())
            print(f"Selected planet {json.dumps(reading.role.uid)} on {json.dumps(reading.role.server)}. "
                  f"Reading from {reading.observed_at.isoformat()}. Sharing {sections}.")
    if args.preview:
        return "preview"
    if args.non_interactive and not login_path.is_file():
        raise ShareError("Run petit-share interactively once to authorize this workspace and planet.")
    login = CollectorLogin(login_path, args.server, system_vault())
    if args.non_interactive and not await login.get_tokens():
        raise ShareError("Run petit-share interactively to authorize this workspace.")
    consent = BrowserConsent()
    async def open_consent(url):
        if args.non_interactive:
            raise ShareError("Open petit-share interactively to reconnect to your workspace.")
        await consent.redirect(url)
    auth = CollectorOAuth(args.server, client_metadata(), login, open_consent, consent.callback,
                          client_metadata_url=document(args.server)["client_id"])
    def confirm(workspace, reading):
        if args.non_interactive:
            return False
        print(f"Destination {json.dumps(args.server)}, workspace {workspace['workspace_id'][:12]}.")
        if isinstance(reading, SubmittedRoster):
            description = "planet's displayed Neighbor names"
            if reading.favor_levels is not None:
                description += " and available favor levels"
        elif isinstance(reading, SubmittedBoard):
            description = "crop board, home bids and listed visit codes"
        elif isinstance(reading, SubmittedSeedBoard):
            description = "seed board and listed visit codes"
        else:
            description = "home shop under this label" if isinstance(reading, SubmittedShop) else "planet's selected readings"
        return input(f"Share this {description} with this workspace now and on future runs? [y/N] ").strip().lower() in {"y", "yes"}
    try:
        async with httpx.AsyncClient(auth=auth, follow_redirects=False, timeout=30) as http:
            async with streamable_http_client(args.server, http_client=http) as (read, write, _):
                async with ClientSession(read, write) as session:
                    await session.initialize()
                    return await share_to_workspace(session, login, reading, confirm,
                                                    refresh_directory=args.state_dir if args.refresh_first else None)
    finally:
        await consent.close()


async def repeat_share(args):
    """Reconnect to the destination and check the approval on each unattended visit."""
    while True:
        try:
            outcome = await run(args)
            print(outcome, flush=True)
            if outcome == "cancelled":
                raise ShareError("No current approval for this destination and reading. Run petit-share interactively.")
        except ShareError as error:
            print(str(error), file=sys.stderr, flush=True)
        except Exception:
            print("Sharing could not finish. Check the service, local credential store and collector.", file=sys.stderr, flush=True)
        await asyncio.sleep(args.interval_minutes * 60)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", required=True, help="Trusted community service HTTPS /mcp URL")
    parser.add_argument("--state-dir", required=True, type=Path, help="Private directory used by petit-connect")
    parser.add_argument("--uid")
    parser.add_argument("--region")
    market = parser.add_mutually_exclusive_group()
    market.add_argument("--neighbor-roster", action="store_true", help="Share only the displayed Neighbor names for the selected planet")
    parser.add_argument("--include-favor-levels", action="store_true", help="Include matched favor levels with --neighbor-roster")
    market.add_argument("--home-shop", metavar="LABEL", help="Share this directory's latest home shop under a name you choose (e.g. garden)")
    market.add_argument("--crop-board", metavar="LABEL", help="Share paired home bids and crop listings, including listed visit codes")
    market.add_argument("--seed-board", metavar="LABEL", help="Share seed listings, including their displayed visit codes")
    parser.add_argument("--refresh-first", action="store_true", help="Visit the approved source and send a matching new reading or a failure status")
    parser.add_argument("--interval-minutes", type=int, help="Repeat an approved --non-interactive --refresh-first run until stopped")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--preview", action="store_true", help="Describe the selected local reading without connecting")
    mode.add_argument("--non-interactive", action="store_true", help="Use an already approved workspace and planet")
    mode.add_argument("--forget", action="store_true", help="Remove this service's saved sign-in and permissions on this device")
    args = parser.parse_args()
    if args.include_favor_levels and not args.neighbor_roster:
        parser.error("--include-favor-levels requires --neighbor-roster")
    if any(label is not None and not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", label)
           for label in (args.crop_board, args.seed_board, args.home_shop)):
        parser.error("Use a short lowercase shop label containing letters, digits and hyphens.")
    if args.refresh_first and (args.preview or args.forget):
        parser.error("--refresh-first applies to an upload; use it alone or with --non-interactive")
    if args.interval_minutes is not None and (args.interval_minutes < 1 or not args.non_interactive or not args.refresh_first):
        parser.error("--interval-minutes requires a positive whole number, --non-interactive and --refresh-first")
    if args.interval_minutes is not None and not (args.crop_board or args.seed_board or args.home_shop or (args.uid and args.region)):
        parser.error("Select a market label or both --uid UID and --region REGION")
    # SDK and transport debug output can include OAuth redirect parameters.
    logging.disable(logging.CRITICAL)
    try:
        if args.interval_minutes is not None:
            asyncio.run(repeat_share(args))
            return
        outcome = asyncio.run(run(args))
    except KeyboardInterrupt:
        parser.exit(130, "Collector stopped. Saved readings remain available.\n")
    except ShareError as error:
        parser.exit(1, str(error) + "\n")
    except Exception:
        parser.exit(1, "Sharing could not finish. Check the service, OS credential store, authorization and local reading. "
                       "The local reading is still available. You can retry it.\n")
    if outcome == "cancelled":
        parser.exit(1, "Sharing cancelled before upload.\n")
    print(outcome)


if __name__ == "__main__":
    main()
