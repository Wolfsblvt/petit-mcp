"""Read bound global Petit Planet roles and their Battle Chronicle."""

import asyncio
import os
from datetime import UTC, datetime, timedelta

import genshin
from aiohttp import ClientError
from genshin.models import planet
from pydantic import ValidationError

from .progress import count


def now() -> str:
    return datetime.now(UTC).isoformat()


def activity_fields(online, registered, last_login) -> dict:
    """Keep the upstream login times and dated presence separate from the time of collection."""
    activity = {}
    epoch = datetime(1970, 1, 1, tzinfo=UTC)
    if type(online) is bool:
        activity["online_at_observation"] = online
    for key, value in (("registered_at", registered), ("last_login_at", last_login)):
        if isinstance(value, datetime) and value.utcoffset() is not None:
            stamp = value.astimezone(UTC)
        else:
            if isinstance(value, str) and value.isascii() and value.isdecimal() and len(value) <= 12:
                value = int(value)
            if type(value) is not int or value <= 0:
                continue
            try:
                stamp = epoch + timedelta(seconds=value)
            except OverflowError:
                continue
        if stamp > epoch:
            activity[key] = stamp.isoformat()
    return {"activity": activity} if activity else {}


def connected_client() -> genshin.Client | None:
    session = os.environ.get("PETIT_HOYOLAB_SESSION")
    if session:
        return genshin.Client(cookies=session, game=genshin.Game.PETIT_PLANET)
    return None


async def read(call):
    """Keep upstream diagnostics and authentication material out of tool results."""
    try:
        async with asyncio.timeout(25):
            return "ok", await call
    except genshin.errors.InvalidCookies:
        return "reconnect_needed", None
    except genshin.errors.DataNotPublic:
        return "private_record", None
    except genshin.errors.AccountNotFound:
        return "role_unavailable", None
    except (genshin.errors.TooManyRequests, genshin.errors.VisitsTooFrequently):
        return "rate_limited", None
    except (genshin.errors.GenshinException, ClientError, TimeoutError, ValidationError, ValueError):
        return "source_unavailable", None


async def roles(client) -> dict:
    if client is None:
        return {"status": "not_connected", "roles": []}
    status, records = await read(client.get_game_accounts())
    bound = [{"uid": str(role.uid), "server": role.server, "nickname": role.nickname}
             for role in (records or []) if role.game == genshin.Game.PETIT_PLANET]
    return {"status": "no_bound_planet" if status == "ok" and not bound else status, "roles": bound}


async def record_card(client, role: dict):
    """Read the connected HoYoLAB user's cards and project only the matching game role."""
    if client.hoyolab_id is None:
        return "hoyolab_account_id_unavailable", None
    try:
        status, cards = await read(client.get_record_cards(lang="en-us", raw=True))
    except (KeyError, TypeError):
        # The SDK reads the envelope's list before returning even in raw mode.
        return "source_schema_changed", None
    if status != "ok":
        return status, None
    if not isinstance(cards, dict) or not isinstance(cards.get("list"), list):
        return "source_schema_changed", None
    matches = [card for card in cards["list"] if isinstance(card, dict) and card.get("game_id") == 10
               and str(card.get("game_role_id")) == role["uid"] and card.get("region") == role["server"]]
    if not matches:
        return "no_matching_card", None
    if len(matches) != 1:
        return "ambiguous_card", None
    card, = matches
    fields = {"level": count(card.get("level"))}
    entries = []
    labels = {"active days": "active_days", "days active": "active_days", "residents": "residents",
              "acquaintances": "acquaintances", "home rating": "home_rating", "omnidex progress": "omnidex_progress"}
    rows = card.get("data")
    for row in rows if isinstance(rows, list) else []:
        if not isinstance(row, dict) or not isinstance(row.get("name"), str) or type(row.get("value")) not in (str, int):
            continue
        # Keep the displayed label even when the SDK's positional layout changes.
        entries.append({"label": row["name"], "value": row["value"]})
        key = labels.get(row["name"].strip().casefold())
        if key:
            fields[key] = row["value"] if key == "omnidex_progress" else count(row["value"])
    fields = {k: v for k, v in fields.items() if v is not None}
    if not fields and not entries:
        return "no_displayed_fields", None
    return "ok", {"source": "HoYoLAB record card", **fields, "display_fields": entries}


async def planet_section(client, endpoint, role, model):
    data = await client.request_game_record(endpoint, game=genshin.Game.PETIT_PLANET,
        params={"uid": int(role["uid"]), "region": role["server"]})
    return model.model_validate(data)


async def snapshot(client, uid: str | None, server: str | None = None) -> dict:
    available = await roles(client)
    if available["status"] != "ok":
        return available
    candidates = [role for role in available["roles"] if (uid is None or uid == role["uid"])
                  and (server is None or server == role["server"])]
    if not candidates:
        return {"status": "role_unavailable"}
    if len(candidates) > 1:
        return {"status": "choose_role", "roles": candidates}
    selected, = candidates
    (profile_status, profile), (stats_status, stats), (card_status, card) = await asyncio.gather(
        read(planet_section(client, "role/basicInfo", selected, planet.PlanetUser)),
        read(planet_section(client, "index", selected, planet.PlanetStats)), record_card(client, selected))
    facts = {}
    if card is not None:
        facts["record_card"] = card
    if profile is not None:
        facts["profile"] = {
            "planet": profile.main_land_name, "galaxy": profile.galaxy_name,
            "level": profile.level, "tree_level": profile.planet_tree_level, "active_days": profile.login_days,
            **activity_fields(profile.is_online, profile.register_time, profile.last_login_time),
        }
    if stats is not None:
        codex = stats.codex
        facts["omnidex"] = {
            "collected": codex.progress.collected, "total": codex.progress.total,
            "score": codex.score, "recent_score": codex.most_recent_score,
            "recent_achievement_score": stats.achievement.most_recent_score,
            "categories": [{"id": c.id, "type": c.type.name.lower(), "collected": c.collected, "total": c.total}
                           for c in codex.categories],
        }
    differences = []
    if profile is not None and card:
        for field in ("level", "active_days"):
            if field in card and card[field] != facts["profile"][field]:
                differences.append({"field": field, "profile": facts["profile"][field], "record_card": card[field]})
    return {"status": "ok" if {"profile", "omnidex"} <= facts.keys() else "partial" if facts else "unavailable",
            "source": "HoYoLAB Battle Chronicle", "role": selected, "observed_at": now(),
            "upstream_updated_at": None, "profile_status": profile_status, "progress_status": stats_status,
            "record_card_status": card_status, "source_differences": differences,
            "coverage": "Profile values come from the planet profile. The record card shows its own values. Resident counts do not identify individual Neighbors.",
            "facts": facts}
