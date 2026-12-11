"""Read bound global Petit Planet roles and their Battle Chronicle."""

import asyncio
import os
from datetime import UTC, datetime

import genshin
from aiohttp import ClientError
from pydantic import ValidationError


def now() -> str:
    return datetime.now(UTC).isoformat()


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


async def snapshot(client, uid: str | None) -> dict:
    available = await roles(client)
    if available["status"] != "ok":
        return available
    candidates = available["roles"]
    if uid is None and len(candidates) != 1:
        return {"status": "choose_role", "roles": candidates}
    selected = next((role for role in candidates if uid is None or uid == role["uid"]), None)
    if selected is None:
        return {"status": "role_unavailable"}
    number = int(selected["uid"])
    (profile_status, profile), (stats_status, stats) = await asyncio.gather(
        read(client.get_planet_user(number)), read(client.get_planet_stats(number)))
    facts = {}
    if profile is not None:
        facts["profile"] = {
            "planet": profile.main_land_name, "galaxy": profile.galaxy_name,
            "level": profile.level, "tree_level": profile.planet_tree_level, "active_days": profile.login_days,
        }
    if stats is not None:
        codex = stats.codex
        facts["omnidex"] = {
            "collected": codex.progress.collected, "total": codex.progress.total,
            "score": codex.score, "recent_achievement_score": stats.achievement.most_recent_score,
            "categories": [{"id": c.id, "type": c.type.name.lower(), "collected": c.collected, "total": c.total}
                           for c in codex.categories],
        }
    return {"status": "ok" if len(facts) == 2 else "partial" if facts else "unavailable",
            "source": "HoYoLAB Battle Chronicle", "role": selected, "observed_at": now(),
            "upstream_updated_at": None, "profile_status": profile_status, "progress_status": stats_status,
            "coverage": "Category totals only. Inventory, individual discoveries and daily tasks are unknown.",
            "facts": facts}
