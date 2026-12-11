"""Share a selected local Planet Card or home shop with a player's hosted companion workspace."""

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
from .connect import refresh_once
from .market import latest_market
from .collector_metadata import client_metadata, document
from .share_auth import BrowserConsent, CollectorLogin, CollectorOAuth
from .submitted import SubmittedCard, SubmittedShop


class ShareError(Exception):
    """A message prepared for the player, with no raw provider response."""


class RefreshError(ShareError):
    """A fixed collector outcome that may be reported to the approved workspace."""

    def __init__(self, reason: str):
        self.reason = reason
        super().__init__(f"Collector refresh ended with {reason}. No reading was uploaded.")


def local_card(directory: Path, uid: str | None, region: str | None) -> SubmittedCard:
    book = Journal(directory / "companion.sqlite3")
    if not book.path.is_file():
        raise ShareError("Open petit-connect --planet-card to save a Planet Card first.")
    roles = [r for r in book.saved_roles() if (uid is None or uid == r["uid"]) and (region is None or region == r["server"])]
    if not roles:
        raise ShareError("No matching saved Planet Card. Check the directory and role selection.")
    if len(roles) > 1:
        choices = ", ".join(json.dumps([r["uid"], r["server"]]) for r in roles)
        raise ShareError("Choose --uid and --region from the saved roles: " + choices)
    return SubmittedCard.model_validate(book.latest(roles[0]["uid"], roles[0]["server"]))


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


async def fresh_reading(directory: Path, selected: SubmittedCard | SubmittedShop) -> SubmittedCard | SubmittedShop:
    """Project only a matching reading that this visit actually saved."""
    shop = isinstance(selected, SubmittedShop)
    source = "market" if shop else "planet_card"
    channel = os.environ.get("PETIT_BROWSER_CHANNEL", "msedge" if sys.platform == "win32" else "chrome")
    completed = []
    outcome = await refresh_once(directory, channel, source, completed_readings=completed)
    if outcome["status"] != "refreshed":
        raise RefreshError(outcome["status"])
    for row in completed:
        if shop and row.get("kind") == "shop":
            return SubmittedShop.model_validate({**row, "label": selected.label})
        if not shop and row.get("role") == selected.role.model_dump():
            return SubmittedCard.model_validate(row)
    raise RefreshError("selected_reading_unavailable")


async def share_to_workspace(session, login, reading: SubmittedCard | SubmittedShop, confirm, *, refresh_directory: Path | None = None) -> str:
    workspace = await tool(session, "get_workspace", {})
    workspace_id = workspace.get("workspace_id")
    if not isinstance(workspace_id, str) or not re.fullmatch(r"[a-f0-9]{64}", workspace_id):
        raise ShareError("The service could not identify a destination workspace.")
    if workspace.get("write_allowed") is not True:
        raise ShareError("Authorize planet.write before sharing a reading.")
    if isinstance(reading, SubmittedShop):
        if not login.shop_approved(workspace_id, reading.label):
            if not confirm(workspace, reading):
                return "cancelled"
            login.approve_shop(workspace_id, reading.label)
        name, argument = "share_home_shop", "shop"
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
    if result.get("status") not in {"saved", "already_saved", "extended"}:
        raise ShareError("The service could not merge this reading. Your original remains in the local journal.")
    return result["status"]


async def run(args):
    resource = urlsplit(args.server)
    if resource.scheme != "https" or not resource.hostname or resource.path != "/mcp" or resource.username or resource.password or resource.fragment or resource.query:
        raise ShareError("Enter the HTTPS /mcp URL of your community service.")
    login_path = args.state_dir / "community-login.sqlite3"
    if args.home_shop and (args.uid or args.region):
        raise ShareError("Choose either a Planet Card role or a home shop label. Starmigo supplies no role for this shop.")
    if args.forget:
        if args.home_shop:
            CollectorLogin.forget_shop(login_path, args.server, args.home_shop)
            return "Local repeat-sharing permission cleared for this shop label and service."
        if login_path.is_file():
            CollectorLogin.forget(login_path, args.server, system_vault())
        return "Local sign-in and sharing permissions cleared for this service."
    if args.home_shop:
        reading = local_shop(args.state_dir, args.home_shop)
        if not args.non_interactive:
            print(f"Home shop {json.dumps(reading.label)} from {reading.observed_at.isoformat()}. "
                  "Use a separate collector directory for each player.")
            print(json.dumps(reading.facts.model_dump(exclude_none=True), indent=2))
    else:
        reading = local_card(args.state_dir, args.uid, args.region)
        if not args.non_interactive:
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
        print(f"Destination {json.dumps(args.server)}, account {json.dumps(workspace['display'])}.")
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
    parser.add_argument("--home-shop", metavar="LABEL", help="Share this directory's latest home shop under a name you choose (e.g. garden)")
    parser.add_argument("--refresh-first", action="store_true", help="Visit the approved source and send a matching new reading or a failure status")
    parser.add_argument("--interval-minutes", type=int, help="Repeat an approved --non-interactive --refresh-first run until stopped")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--preview", action="store_true", help="Describe the selected local reading without connecting")
    mode.add_argument("--non-interactive", action="store_true", help="Use an already approved workspace and planet")
    mode.add_argument("--forget", action="store_true", help="Remove this service's saved sign-in and permissions on this device")
    args = parser.parse_args()
    if args.refresh_first and (args.preview or args.forget):
        parser.error("--refresh-first applies to an upload; use it alone or with --non-interactive")
    if args.interval_minutes is not None and (args.interval_minutes < 1 or not args.non_interactive or not args.refresh_first):
        parser.error("--interval-minutes requires a positive whole number, --non-interactive and --refresh-first")
    if args.interval_minutes is not None and not (args.home_shop or (args.uid and args.region)):
        parser.error("Choose the reading to repeat with --home-shop LABEL or --uid UID --region REGION")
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
