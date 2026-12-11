"""Bounded read-only access to the Miracle Parade community catalogue."""

import re
from typing import Any

import httpx

from .account import now

BASE = "https://api.miracleparade.com/v1"
SOURCE = "https://miracleparade.com"
SEGMENT = re.compile(r"[a-z0-9][a-z0-9-]{0,119}")


async def fetch(path: str, **params) -> dict[str, Any]:
    async with httpx.AsyncClient(timeout=12, headers={"User-Agent": "PetitPlanetMCP/0.1 (+https://github.com/Wolfsblvt/petit-mcp)"}) as client:
        try:
            response = await client.get(BASE + path, params=params)
            if response.status_code == 429:
                return {"status": "rate_limited", "retry_after": response.headers.get("Retry-After")}
            if response.status_code == 404:
                return {"status": "not_found"}
            response.raise_for_status()
            return {"status": "ok", "source": SOURCE, "observed_at": now(),
                    "upstream_updated_at": None, "data": response.json()}
        except (httpx.HTTPError, ValueError):
            return {"status": "source_unavailable", "source": SOURCE}


async def search(query: str, limit: int, language: str) -> dict:
    result = await fetch("/search", q=query, limit=limit, lang=language, langs=language)
    if result["status"] != "ok":
        return result
    raw = result.pop("data")
    groups = raw.get("groups") if isinstance(raw, dict) else None
    if not isinstance(groups, list):
        return {"status": "source_schema_changed", "source": SOURCE}
    matches = [{key: row.get(key) for key in ("id", "kind", "slug", "name", "href")}
               for group in groups if isinstance(group, dict) for row in group.get("results", []) if isinstance(row, dict)]
    result.update(matches=matches[:limit], provider_total=raw.get("total"), coverage="Reference matches across returned groups")
    return result


async def detail(kind: str, slug: str, language: str) -> dict:
    if not SEGMENT.fullmatch(kind) or not SEGMENT.fullmatch(slug):
        raise ValueError("Use the kind and slug returned by catalogue search.")
    result = await fetch(f"/{kind}/{slug}", langs=language)
    if result["status"] == "ok":
        result["coverage"] = "Community reference entry. Sell prices are static vendor references."
    return result
