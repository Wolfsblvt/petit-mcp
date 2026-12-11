"""Bounded read-only access to the Miracle Parade community catalogue."""

import asyncio
from collections import OrderedDict
from datetime import UTC, datetime
from email.utils import parsedate_to_datetime
import math
import re
import unicodedata
from time import monotonic
from typing import Any

import httpx

from .account import now

BASE = "https://api.miracleparade.com/v1"
SOURCE = "https://miracleparade.com"
SEGMENT = re.compile(r"[a-z0-9][a-z0-9-]{0,119}")
PUBLIC_ITEM = re.compile(r"(forage|item|recipe|clothing|furniture|crop|critter|currency)\.[0-9]{1,24}")
_responses: OrderedDict[tuple, tuple[float, dict]] = OrderedDict()
_retry_at: dict[str, float] = {}
_in_flight: dict[tuple, asyncio.Task] = {}


def retry_seconds(value: str | None) -> float:
    if not value:
        return 0
    if value.isascii() and value.isdecimal():
        return int(value)
    try:
        moment = parsedate_to_datetime(value)
        return max(0, (moment - datetime.now(UTC)).total_seconds())
    except (ValueError, TypeError, OverflowError):
        return 0


def cache_seconds(headers: httpx.Headers) -> int:
    directives = {part.strip().lower() for part in headers.get("cache-control", "").split(",")}
    if "public" not in directives or directives & {"no-cache", "no-store", "private"}:
        return 0
    max_age = next((v.removeprefix("max-age=") for v in directives if v.startswith("max-age=")), "")
    age = headers.get("age", "0")
    if not max_age.isascii() or not max_age.isdecimal() or not age.isascii() or not age.isdecimal():
        return 0
    return max(0, int(max_age) - int(age))


async def fetch(path: str, **params) -> dict[str, Any]:
    key = path, tuple(sorted(params.items()))
    cached = _responses.get(key)
    if cached and monotonic() < cached[0]:
        _responses.move_to_end(key)
        return {**cached[1], "retrieval": "cached"}
    # The source counts calls by endpoint. Varying a query or an entity slug
    # should not cause the assistant to immediately repeat a throttled request.
    endpoint = "/{kind}/{slug}" if path.count("/") == 2 else path
    if path.endswith("/backlinks"):
        endpoint = "/{kind}/{id}/backlinks"
    elif path.startswith("/datasets/"):
        endpoint = "/datasets/{key}"
    delay = _retry_at.get(endpoint, 0) - monotonic()
    if delay > 0:
        return {"status": "rate_limited", "source": SOURCE, "retry_after": str(math.ceil(delay))}
    pending_key = asyncio.get_running_loop(), key
    task = _in_flight.get(pending_key)
    if task is None:
        task = asyncio.create_task(_read_public_reference(path, params, key, endpoint))
        _in_flight[pending_key] = task
        task.add_done_callback(lambda _: _in_flight.pop(pending_key, None))
    # One disconnected client must not cancel an identical lookup another player is using.
    # Callers project different views and can pop top-level fields from their own result.
    return (await asyncio.shield(task)).copy()


async def _read_public_reference(path: str, params: dict, key: tuple, endpoint: str) -> dict:
    async with httpx.AsyncClient(timeout=12, headers={"User-Agent": "PetitPlanetMCP/0.1 (+https://github.com/Wolfsblvt/petit-mcp)"}) as client:
        try:
            response = await client.get(BASE + path, params=params)
            if response.status_code == 429:
                retry = response.headers.get("Retry-After")
                seconds = retry_seconds(retry)
                if seconds > 0:
                    _retry_at[endpoint] = max(_retry_at.get(endpoint, 0), monotonic() + seconds)
                return {"status": "rate_limited", "source": SOURCE, "retry_after": retry}
            if response.status_code == 404:
                return {"status": "not_found"}
            response.raise_for_status()
            result = {"status": "ok", "source": SOURCE, "observed_at": now(),
                      "upstream_updated_at": None, "data": response.json()}
            ttl = cache_seconds(response.headers)
            if ttl:
                _responses[key] = (monotonic() + ttl, result.copy())
                _responses.move_to_end(key)
                if len(_responses) > 128:
                    _responses.popitem(last=False)
            return result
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


def localized(value, language: str) -> str | None:
    if isinstance(value, dict):
        return value.get(language) or value.get("eng")
    return value if isinstance(value, str) else None


def name_key(text):
    """Compare catalogue names in player input, including typographic apostrophes."""
    return unicodedata.normalize("NFKC", text or "").strip().casefold().replace("’", "'")


async def match_names(names: list[str], language: str, *, kind: str | None = None, inventory_only: bool = False) -> dict:
    """Resolve displayed names against a language index without sending player text to the source."""
    reference = await fetch("/search-index", lang=language)
    if reference["status"] != "ok":
        return reference
    rows = reference.pop("data")
    if not isinstance(rows, list) or not rows:
        return {"status": "source_schema_changed", "source": SOURCE}

    labels = dict.fromkeys(names)
    index = {name_key(label): {} for label in labels}
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str):
            return {"status": "source_schema_changed", "source": SOURCE}
        item_id = row["id"]
        if kind is not None and row.get("kind") != kind:
            continue
        if inventory_only and not PUBLIC_ITEM.fullmatch(item_id):
            continue
        if not isinstance(row.get("name"), str) or not row["name"].strip():
            return {"status": "source_schema_changed", "source": SOURCE}
        for alias in (row["name"], row.get("alt")):
            if isinstance(alias, str) and (key := name_key(alias)) in index:
                index[key][item_id] = {field: row[field] for field in ("id", "name", "alt", "kind", "slug", "catalogNo")
                                       if field in row}

    matched, unresolved = {}, []
    for label in labels:
        options = index[name_key(label)]
        if len(options) == 1:
            matched[label] = next(iter(options.values()))
        else:
            unresolved.append({"name": label, "reason": "ambiguous" if options else "no_exact_match",
                               "candidates": list(options.values())})
    return {**reference, "matched": matched, "unresolved": unresolved}


def title_keys(value, language):
    return {name_key(localized(value, lang)) for lang in (language, "eng")} - {""}


def item_summary(item: dict, language: str) -> dict:
    return {"id": item.get("id"), "slug": item.get("slug"), "kind": item.get("kind"),
            "name": localized(item.get("name"), language)}


async def item_uses(item_id: str, language: str, relation: str | None, limit: int, offset: int) -> dict:
    """Look up gift recipients, recipes and other published links to one public inventory item."""
    identity = PUBLIC_ITEM.fullmatch(item_id)
    if not identity:
        raise ValueError("Choose a public item ID from catalogue search, such as forage.50000.")
    result = await fetch(f"/{identity[1]}/{item_id}/backlinks", langs=language)
    if result["status"] != "ok":
        return result
    groups = result.pop("data")
    if not isinstance(groups, list):
        return {"status": "source_schema_changed", "source": SOURCE}
    uses = []
    for group in groups:
        if not isinstance(group, dict) or not isinstance(group.get("relation"), str) or not isinstance(group.get("entities"), list):
            return {"status": "source_schema_changed", "source": SOURCE}
        if relation and group["relation"] != relation:
            continue
        rows = group["entities"]
        if any(not isinstance(row, dict) or not row.get("id") for row in rows):
            return {"status": "source_schema_changed", "source": SOURCE}
        uses.append({"relation": group["relation"], "reported_count": len(rows),
                     "entries": [item_summary(row, language) for row in rows[offset:offset + limit]],
                     "next_offset": offset + limit if offset + limit < len(rows) else None})
    return {**result, "item_id": item_id, "uses": uses,
            "coverage": "Relationships reported by the catalogue. An empty result leaves other uses unknown. "
                        "A listed use does not establish a recipe unlock, a Neighbor encounter or stock."}


async def describe_items(refs: list[dict], language: str) -> dict:
    """Resolve linked entity names together and retain known identities when lookup is unavailable."""
    items = {ref["id"]: ref for ref in refs if ref.get("id")}
    if items:
        lookup = await fetch("/entities", ids=",".join(items), langs=language)
        if lookup["status"] == "ok" and isinstance(lookup["data"], list):
            for row in lookup["data"]:
                if isinstance(row, dict) and row.get("id") in items:
                    items[row["id"]] = {**items[row["id"]], **row}
    return {key: item_summary(row, language) for key, row in items.items()}
