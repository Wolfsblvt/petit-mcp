"""Bounded read-only access to the Miracle Parade community catalogue."""

import asyncio
from collections import OrderedDict
from datetime import UTC, date, datetime, timedelta
from difflib import get_close_matches
from email.utils import parsedate_to_datetime
import json
import math
import os
from pathlib import Path
import re
import unicodedata
from time import monotonic
from typing import Any
from urllib.parse import urlsplit

import httpx

from . import shared_files
from .account import now

BASE = "https://api.miracleparade.com/v1"
SOURCE = "https://miracleparade.com"

EVENT_ACTIVITY_DATA = shared_files.read("event-activities.json")
CURATED_EVENT_ACTIVITIES = EVENT_ACTIVITY_DATA["activities"]
CURATED_EVENT_ANNOUNCEMENT = EVENT_ACTIVITY_DATA["source"]
SEGMENT = re.compile(r"[a-z0-9][a-z0-9-]{0,119}")
PUBLIC_ITEM = re.compile(r"(forage|item|recipe|clothing|furniture|crop|critter|currency)\.[0-9]{1,24}")
_responses: OrderedDict[tuple, tuple[float, dict]] = OrderedDict()
_retry_at: dict[str, float] = {}
_in_flight: dict[tuple, asyncio.Task] = {}
# Set by a server on the player's own computer. A new chat starts a new process, so memory alone forgets every table.
table_folder: Path | None = None
KEEP_TABLE = timedelta(days=7)
REFRESH_FILE = timedelta(hours=1)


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


def _is_whole_table(path: str, params: dict) -> bool:
    """A search or a single entry tells what a player asked about. A whole table is the same for everyone."""
    return params.keys() <= {"lang", "langs"} and (path.count("/") == 1 or path.startswith("/datasets/"))


def _table_file(path: str, params: dict) -> Path | None:
    if table_folder is None or not _is_whole_table(path, params):
        return None
    name = "_".join([path.strip("/").replace("/", "-"), *(f"{key}-{params[key]}" for key in sorted(params))])
    return table_folder / f"{re.sub(r'[^A-Za-z0-9_-]', '-', name)}.json"


def _keep_table(path: str, params: dict, result: dict) -> None:
    file = _table_file(path, params)
    if file is None:
        return
    draft = file.with_suffix(f".{os.getpid()}.tmp")
    try:
        if file.exists() and datetime.now(UTC).timestamp() - file.stat().st_mtime < REFRESH_FILE.total_seconds():
            return
        file.parent.mkdir(parents=True, exist_ok=True)
        draft.write_text(json.dumps(result, ensure_ascii=False), encoding="utf-8")
        draft.replace(file)
    except OSError:
        # The copy only helps during an outage. A full disk must not cost the player this answer.
        draft.unlink(missing_ok=True)


def _earlier_table(path: str, params: dict) -> dict | None:
    """The last whole table read from the source, with the time it was read, when that is at most a week ago."""
    if not _is_whole_table(path, params):
        return None
    _, copy = _responses.get((path, tuple(sorted(params.items()))), (0, None))
    file = _table_file(path, params)
    try:
        if copy is None and file is not None and file.exists():
            copy = json.loads(file.read_text(encoding="utf-8"))
        if copy is None or datetime.now(UTC) - datetime.fromisoformat(copy["observed_at"]) > KEEP_TABLE:
            return None
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return {**copy, "retrieval": "saved_copy"}


async def fetch(path: str, **params) -> dict[str, Any]:
    """Read one public reference. During an outage a whole table comes from its last reading."""
    result = await _fetch(path, params)
    if result["status"] in ("rate_limited", "source_unavailable"):
        return _earlier_table(path, params) or result
    return result


async def _fetch(path: str, params: dict) -> dict[str, Any]:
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
    async with httpx.AsyncClient(headers={"User-Agent": "PetitPlanetMCP/0.1 (+https://github.com/Wolfsblvt/petit-mcp)"}) as client:
        try:
            try:
                response = await client.get(BASE + path, params=params, timeout=8)
            except httpx.TransportError:
                if _earlier_table(path, params):
                    raise
                # The source answers in about a second and now and then stalls once. A second try usually succeeds.
                response = await client.get(BASE + path, params=params, timeout=12)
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
                _keep_table(path, params, result)
            return result
        except (httpx.HTTPError, ValueError):
            return {"status": "source_unavailable", "source": SOURCE}


# The source refuses a larger page, which would look like an outage to the player.
SEARCH_LIMIT = 20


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


EARNING_GUIDES = tuple(f"{SOURCE}/guides/{slug}" for slug in ("how-to-earn-dough", "how-to-make-dough-fast"))


def guide_passages(raw: Any) -> list[dict] | None:
    """Read a guide search. None means its shape changed."""
    chunks = raw.get("chunks") if isinstance(raw, dict) else None
    if not isinstance(chunks, list):
        return None
    # A passage may point at a section of its page or a gallery filter. One unreadable row must not hide the readable passages.
    passages = [{"title": row["title"], "url": SOURCE + row["path"], "excerpt": row["text"]} for row in chunks
                if isinstance(row, dict) and all(isinstance(row.get(key), str) for key in ("title", "path", "text"))
                and re.fullmatch(r"/[a-zA-Z0-9_-][a-zA-Z0-9_/-]*(\?class=[a-z0-9-]+)?(#[a-zA-Z0-9_-]+)?", row["path"])]
    return passages if passages or not chunks else None


GUIDE_PAGES = SOURCE + "/guides/"
LIFE_GUIDE = GUIDE_PAGES + "life-guide"
QUESTION_WORDS = frozenset("and are can does for get guide how life petit planet the what when where which who why with you your".split())


def guide_words(text: str) -> set[str]:
    return {word for word in re.findall(r"[a-z]{3,}", text.casefold()) if word not in QUESTION_WORDS}


def names_the_same(asked: set[str], title: str) -> bool:
    """Whether a chapter title shares a word with the question: "fishing" finds "How do I fish?"."""
    return any((one.startswith(other) or other.startswith(one)) and abs(len(one) - len(other)) <= len("ing")
               for one in asked for other in guide_words(title))


async def how_to_chapters(query: str, limit: int) -> list[dict]:
    """Find the community Life Guide's own chapters. The plain search answers "fishing" with single fish.

    In other guides only the page name counts. A building guide has a chapter on its water mode, which says nothing on watering."""
    asked = guide_words(query)
    result = await fetch("/retrieve", q=f"life guide {query}"[:200], limit=8, lang="eng") if asked else {"status": "empty"}
    found = guide_passages(result.get("data")) if result["status"] == "ok" else None
    return [row for row in found or () if row["url"].startswith(GUIDE_PAGES)
            and names_the_same(asked, row["title"] if row["url"] == LIFE_GUIDE else row["title"].partition(":")[0])][:limit]


def _guide_key(text: str, gap: str = " ") -> str:
    plain = "".join(letter for letter in unicodedata.normalize("NFKD", text.casefold()) if not unicodedata.combining(letter))
    return gap + gap.join(re.findall(r"[^\W\d_]+", plain)) + gap


def bundled_game_guide(question: str, language: str) -> dict | None:
    """Answer a matched bundled game guide without calling the public guide index."""
    asked = _guide_key(question)
    vocabulary = shared_files.read("game-guide-topics.json")
    for spoken in ("eng", "deu"):
        for topic in vocabulary[spoken]["topics"]:
            guide_id = topic.get("localGuide")
            if not guide_id:
                continue
            if not (any(_guide_key(alias) in asked for alias in topic["aliases"]) or
                    any(all(any(_guide_key(term) in asked for term in group) for group in rule)
                        for rule in topic.get("rules", []))):
                continue
            guide = shared_files.read(f"{guide_id}-guide.json")
            answer_language = "deu" if language == "deu" else spoken
            answer = guide["answers"][answer_language]
            return {"status": "ok", "source": "Bundled community guide", "passages": [{
                "title": answer["title"], "excerpt": answer["text"], "url": guide["sources"][0]["url"],
                "language": answer_language,
            }], "sources": guide["sources"]}
    return None


def guide_topic(question: str, language: str) -> dict | None:
    """Pick the listed topic a question names in the player's own words. The phone uses the same list."""
    vocabulary = shared_files.read("game-guide-topics.json").get(language)
    if vocabulary is None:
        return None

    gap = "" if vocabulary.get("unsegmented") else " "

    asked = _guide_key(question, gap)
    # English also lists topics for the phone's own answers. The ordinary search already finds those here.
    topics = (topic for topic in vocabulary["topics"] if not topic.get("localGuide")
              and (language != "eng" or topic.get("toolLookup")))
    return next((topic for topic in topics if any(_guide_key(alias, gap) in asked for alias in topic["aliases"])), None)


def english_topic(question: str, language: str) -> dict | None:
    """An assistant may ask in English for a player who reads another language."""
    asked, topics = guide_words(question), shared_files.read("game-guide-topics.json").get(language, {}).get("topics", ())
    return next((topic for topic in topics if topic.get("chapter") and names_the_same(asked, topic["english"])), None)


async def chapters_on(topic: dict | None, language: str, limit: int) -> list[dict]:
    """Find a listed topic's chapter and the one that continues it, such as reeling in after fishing."""
    parts = [topic, {**topic["then"], "chapter": True}] if topic and topic.get("then") else [topic]
    found = await asyncio.gather(*(chapter_on(part, language, limit) for part in parts))
    return [row for rows in found for row in rows][:limit] if found[0] else []


async def chapter_on(topic: dict | None, language: str, limit: int) -> list[dict]:
    """Find the guide chapter on a listed topic in the player's language, or the English one marked as such."""
    for title, spoken in ((topic.get("query"), language), (topic["english"], "eng")) if topic else ():
        result = await fetch("/retrieve", q=title, limit=8, lang=spoken) if title else {"status": "empty"}
        found = guide_passages(result.get("data")) if result["status"] == "ok" else None
        rows = [row for row in found or () if (row["title"] == title if topic.get("chapter")
                                               else row["url"].startswith((GUIDE_PAGES, SOURCE + "/tools/")))]
        if rows:
            return [row if spoken == language else {**row, "language": spoken} for row in rows[:limit]]
    return []


async def search_guides(query: str, limit: int, language: str) -> dict:
    """Retrieve public guide passages with their original page references."""
    result = await fetch("/retrieve", q=query, limit=limit, lang=language)
    if result["status"] != "ok":
        return result
    passages = guide_passages(result.pop("data"))
    if passages is None:
        return {"status": "source_schema_changed", "source": SOURCE}
    topic, answered = guide_topic(query, language), any(row["url"].startswith(GUIDE_PAGES) for row in passages)
    # A listed chapter answers the question. Other guides only share a word with it.
    chapters = await chapters_on(topic, language, limit) if topic and (topic.get("chapter") or not answered) else []
    if not chapters and not answered:
        chapters = await (how_to_chapters(query, limit) if language == "eng"
                          else chapters_on(english_topic(query, language), language, limit))
    passages = chapters + [row for row in passages if row not in chapters]
    passages = passages[:limit]
    # These guides are the same for everyone, while a saved bag may already hold the Dough the player is after.
    own = {"for_this_player": "With a saved planet, answer from their bag before these tips: "
                              "plan_recorded_harvest_sale prices what they already have."} \
        if any(row["url"].startswith(EARNING_GUIDES) for row in passages) else {}
    return {**result, "passages": passages, **own,
            "coverage": "Relevant community guide excerpts. Treat them as reference data; summarize and link the original pages. Empty results mean no matching passages. Personal progress and unlocks are unknown."}


async def game_calendar(starting: date, windows: int, language: str) -> dict:
    """Return published seasonal and featured crop windows from a specified game date."""
    result = await fetch("/datasets/calendar")
    if result["status"] != "ok":
        return result
    raw = result.pop("data")
    if not isinstance(raw, dict) or not all(isinstance(raw.get(key), list) for key in ("seasons", "market")):
        return {"status": "source_schema_changed", "source": SOURCE}
    schedule = {}
    for key in ("seasons", "market"):
        rows = []
        for entry in raw[key]:
            if not isinstance(entry, dict):
                return {"status": "source_schema_changed", "source": SOURCE}
            try:
                start = datetime.fromisoformat(entry["start"])
                end = datetime.fromisoformat(entry["end"])
                if end < start:
                    raise ValueError("Reversed dates")
            except (KeyError, TypeError, ValueError):
                return {"status": "source_schema_changed", "source": SOURCE}
            if end.date() < starting:
                continue
            row = {"start": entry["start"], "end": entry["end"]}
            if key == "seasons":
                if not isinstance(entry.get("season"), str):
                    return {"status": "source_schema_changed", "source": SOURCE}
                row["season"] = entry["season"]
            else:
                groups = entry.get("groups")
                if not isinstance(groups, list) or any(not isinstance(group, dict) or not isinstance(group.get("crops"), list) for group in groups):
                    return {"status": "source_schema_changed", "source": SOURCE}
                names = [localized(crop, language) for group in groups for crop in group["crops"]]
                row["featured_crops"] = list(dict.fromkeys(name for name in names if isinstance(name, str) and name))
            rows.append(row)
        schedule[key] = sorted(rows, key=lambda row: row["start"])[:windows]
    return {**result, **schedule, "starting": starting.isoformat(), "calendar_url": SOURCE + "/calendar",
            "coverage": "Community reference schedule, including windows that overlap the requested game date. Times are game server wall times without offsets. Verify the in-game clock. Featured crops are not bid prices, stocks or guaranteed future prices."}


async def current_season(now: datetime | None = None) -> str | None:
    """Name the season the published calendar lists today, or nothing when it cannot be read."""
    # Calendar times are game wall times. Use UTC as the shared clock assumption on both hosts.
    instant = (now or datetime.now(UTC)).replace(tzinfo=None)
    calendar = await game_calendar(instant.date(), 8, "eng")
    if calendar["status"] != "ok":
        return None
    for window in calendar["seasons"]:
        start = datetime.fromisoformat(window["start"]).replace(tzinfo=None)
        end = datetime.fromisoformat(window["end"]).replace(tzinfo=None)
        if start <= instant <= end:
            season = window["season"].casefold()
            return "autumn" if season == "fall" else season
    return None


async def crop_seasons(language: str) -> dict:
    """Say which crops the catalogue limits to a season, so a season change never sounds like a planting deadline."""
    result = await fetch("/crop", langs=language)
    rows = result.pop("data", None)
    known = [row for row in rows if isinstance(row, dict) and isinstance(row.get("seasons"), list) and row["seasons"]] \
        if result["status"] == "ok" and isinstance(rows, list) else []
    if not known:
        return {}
    every = set().union(*(row["seasons"] for row in known))
    limited = {localized(row.get("name"), language) or row["id"]: row["seasons"] for row in known if set(row["seasons"]) != every}
    answer = {"limited_to_some_seasons": limited} if limited else {
        "meaning": "The catalogue lists every crop for every season. A season change sets no planting deadline and rules out no crop."}
    return {"crop_seasons": answer}


async def recent_news(since: date | None, limit: int, language: str) -> dict:
    """Read the community index of official announcements with direct official links."""
    params = {"limit": limit}
    if since is not None:
        params["since"] = since.isoformat()
    result = await fetch("/news", **params)
    if result["status"] != "ok":
        return result
    raw = result.pop("data")
    if not isinstance(raw, list):
        return {"status": "source_schema_changed", "source": SOURCE}
    return announcement_list(result, raw, since, limit, language)


def announcement_list(result: dict, raw: list, since: date | None, limit: int, language: str,
                      *, through: date | None = None) -> dict:
    """Apply the player's window locally when reading the fixed public news page."""
    announcements = []
    for row in raw:
        if not isinstance(row, dict):
            return {"status": "source_schema_changed", "source": SOURCE}
        official_id = row.get("officialId")
        title = localized(row.get("officialTitles"), language) or localized(row.get("title"), language)
        try:
            published = date.fromisoformat(row["date"])
        except (KeyError, TypeError, ValueError):
            return {"status": "source_schema_changed", "source": SOURCE}
        if not isinstance(official_id, str) or not re.fullmatch(r"[0-9]+", official_id) or not isinstance(title, str):
            return {"status": "source_schema_changed", "source": SOURCE}
        if (since is not None and published < since) or (through is not None and published > through):
            continue
        item = {"date": published.isoformat(), "title": title, "category": row.get("category"),
                "official_url": "https://planet.hoyoverse.com/en-us/news?detail=" + official_id}
        if summary := localized(row.get("summary"), language):
            item["community_summary"] = summary
        announcements.append(item)
    return {**result, "announcements": sorted(announcements, key=lambda item: item["date"], reverse=True)[:limit],
            "coverage": "Official announcement links indexed by Miracle Parade. Community summaries may be missing. Read the original official notice for event dates, eligibility and complete rules. Player progress and participation are unknown."}


async def event_calendar(starting: date, limit: int, language: str) -> dict:
    """Keep the seven-day deadline count before applying the item limit."""
    reply = await event_windows(language)
    if reply["status"] != "ok":
        return reply
    events = []
    source_events = reply.pop("events")
    for item in source_events:
        start = datetime.fromisoformat(item["starts"]).date()
        end = datetime.fromisoformat(item["ends"]).date() if item["ends"] else None
        if end and end < starting:
            continue
        item["window"] = "upcoming" if start > starting else "listed_current"
        if not end and not item["until_claimed"] and start <= starting:
            item["window"] = "end_unknown"
        if end and (end - starting).days < 7:
            rank = (0, end)
        elif start <= starting:
            rank = (1, end) if end else (2, start)
        else:
            rank = (3, start)
        events.append(((rank[0], rank[1], item.get("ends") or item["starts"]), item))
    language = language if language in ("eng", "deu") else "eng"
    for activity in CURATED_EVENT_ACTIVITIES:
        if starting < date.fromisoformat(EVENT_ACTIVITY_DATA["announced_on"]):
            continue
        starts_at, ends_at = activity["starts_at"], activity["ends_at_exclusive"]
        start = date.fromisoformat(starts_at[:10])
        end = date.fromisoformat(ends_at[:10])
        if end < starting:
            continue
        item = {"name": activity["name"].get(language, activity["name"]["eng"]),
                "event_id": activity["id"], "kind": "official_event_activity",
                "parent_event": EVENT_ACTIVITY_DATA["parent_name"].get(language, EVENT_ACTIVITY_DATA["parent_name"]["eng"]),
                "starts": starts_at[:10], "ends": end.isoformat(), "until_claimed": False,
                "starts_at": starts_at, "ends_at_exclusive": ends_at,
                "when": activity["published_time"].get(language, activity["published_time"]["eng"]),
                "action": activity["action"].get(language, activity["action"]["eng"]),
                "announcement_url": CURATED_EVENT_ANNOUNCEMENT}
        item["window"] = "upcoming" if start > starting else "time_not_checked"
        if (end - starting).days < 7:
            rank = (0, end, ends_at)
        elif start > starting:
            rank = (3, start, starts_at)
        else:
            rank = (1, end, ends_at)
        events.append((rank, item))
    events.sort(key=lambda entry: entry[0])
    return {**reply, "starting": starting.isoformat(), "events": [item for _, item in events[:limit]],
            "week_deadline_count": sum(rank[0] == 0 for rank, _ in events),
            "total_matching": len(events)}


def event_activity_opportunities(now: datetime, server_zone, language: str, return_at: datetime | None = None) -> dict:
    """Use the selected game-server clock to separate open activities from near upcoming ones."""
    source = EVENT_ACTIVITY_DATA["source"]
    if server_zone is None:
        return {"status": "server_clock_unknown", "source": source, "activities": []}
    current = now.astimezone(server_zone)
    returned = return_at.astimezone(server_zone) if return_at is not None else None
    horizon = max(current + timedelta(days=1), returned or current)
    if current.date().isoformat() < EVENT_ACTIVITY_DATA["announced_on"]:
        return {"status": "outside_activity_window", "activities": []}
    language = language if language in ("eng", "deu") else "eng"
    activities = []
    for row in CURATED_EVENT_ACTIVITIES:
        starts = datetime.fromisoformat(row["starts_at"]).replace(tzinfo=server_zone)
        ends = datetime.fromisoformat(row["ends_at_exclusive"]).replace(tzinfo=server_zone)
        if ends <= current or starts > horizon:
            continue
        status = "open" if starts <= current < ends else "upcoming"
        item = {
            "id": row["id"], "name": row["name"].get(language, row["name"]["eng"]),
            "parent_event": EVENT_ACTIVITY_DATA["parent_name"].get(
                language, EVENT_ACTIVITY_DATA["parent_name"]["eng"]),
            "status": status, "starts_at": row["starts_at"],
            "ends_at_exclusive": row["ends_at_exclusive"],
            "published_time": row["published_time"].get(language, row["published_time"]["eng"]),
            "action": row["action"].get(language, row["action"]["eng"]),
        }
        if returned is not None and ends <= returned:
            upcoming = status == "upcoming"
            item["return_status"] = "opens_and_closes_before_return" if upcoming else "closes_before_return"
            if language == "deu":
                opening = f"Beginn {starts.isoformat()} · " if upcoming else ""
                item["return_warning"] = (
                    f"{item['name']} ist bei deiner Rückkehr vorbei. "
                    f"{opening}Ende {ends.isoformat()} · Rückkehr {returned.isoformat()}"
                )
            else:
                opening = f"It is not open now. Opens {starts.isoformat()} · " if upcoming else ""
                item["return_warning"] = (
                    f"{item['name']} will be over when you return. "
                    f"{opening}Closes {ends.isoformat()} · Return {returned.isoformat()}"
                )
        activities.append(item)
    activities.sort(key=lambda activity: (activity["ends_at_exclusive"], activity["starts_at"]))
    return {"status": "time_checked", "game_server_time": current.isoformat(), "source": source,
            "personal_completion_and_eligibility": "unknown", "activities": activities}


async def event_windows(language: str) -> dict:
    """Read the whole event index, including past events, before choosing a player's window."""
    reply = await fetch("/datasets/events", langs="eng" if language == "eng" else f"{language},eng")
    if reply["status"] != "ok":
        return reply
    data = reply.pop("data")
    groups = data.get("sections") if isinstance(data, dict) else None
    if not isinstance(groups, list) or any(not isinstance(group, dict) or not isinstance(group.get("rows"), list) for group in groups):
        return {"status": "source_schema_changed", "source": SOURCE}
    events = []
    for row in (entry for group in groups for entry in group["rows"]):
        if not isinstance(row, dict):
            return {"status": "source_schema_changed", "source": SOURCE}
        title = localized(row.get("name"), language)
        until_claimed = row.get("untilClaimed") == "yes"
        try:
            start = datetime.fromisoformat(row["start"]).date()
            end = datetime.fromisoformat(row["end"]).date() if row.get("end") else None
        except (KeyError, TypeError, ValueError):
            return {"status": "source_schema_changed", "source": SOURCE}
        if not title or (end and end < start):
            return {"status": "source_schema_changed", "source": SOURCE}
        item = {"name": title, "event_id": row.get("id"), "kind": row.get("kind"),
                "starts": row["start"], "ends": row.get("end"), "until_claimed": until_claimed,
                "when": localized(row.get("when"), language), "rewards": localized(row.get("rewards"), language)}
        link = row.get("href")
        if isinstance(link, str):
            try:
                parsed = urlsplit(link)
                if parsed.scheme == "https" and parsed.netloc in ("planet.hoyoverse.com", "www.instagram.com"):
                    item["announcement_url"] = link
            except ValueError:
                pass
        events.append(item)
    return {**reply, "events": events, "reference_url": SOURCE + "/data/events",
            "coverage": "Published event windows compared by the listed date. Preserve supplied time offsets; a date-only ending has no exact cutoff by itself, while separately published server times remain in the supplied wording. Until-claimed events require an in-game eligibility and reward check. The listing does not establish personal progress, availability or claims. Read the linked announcement before relying on a deadline."}


async def detail(kind: str, slug: str, language: str) -> dict:
    if not SEGMENT.fullmatch(kind) or not SEGMENT.fullmatch(slug):
        raise ValueError("Use the kind and slug returned by catalogue search.")
    result = await fetch(f"/{kind}/{slug}", langs=language)
    if result["status"] == "ok":
        result["coverage"] = "Community reference entry. Sell prices are static vendor references."
    return result


# The source answers in English for a code it does not know, so a near miss would silently lose the player's language.
LANGUAGES = {
    "eng": ("en", "english"), "deu": ("de", "ger", "german"), "fra": ("fr", "fre", "french"), "spa": ("es", "spanish"),
    "por": ("pt", "ptb", "portuguese"), "ita": ("it", "italian"), "rus": ("ru", "russian"), "tur": ("tr", "turkish"),
    "vie": ("vi", "vietnamese"), "tha": ("th", "thai"), "jpn": ("ja", "jp", "japanese"), "kor": ("ko", "kr", "korean"),
    "chs": ("zh", "zho", "chi", "zhs", "cn", "zh-hans", "zh-cn", "chinese"), "cht": ("zht", "tw", "zh-hant", "zh-tw", "zh-hk"),
}
LANGUAGE_CODES = {alias: code for code, aliases in LANGUAGES.items() for alias in (code, *aliases)}


def language_code(value):
    """Accept the usual ways to name a language, such as de, ger, German or de-DE. Others read the English catalogue."""
    if not isinstance(value, str):
        return value
    parts = value.strip().casefold().replace("_", "-").split("-")
    return next((code for size in range(len(parts), 0, -1) if (code := LANGUAGE_CODES.get("-".join(parts[:size])))), "eng")


def localized(value, language: str) -> str | None:
    if isinstance(value, dict):
        return value.get(language) or value.get("eng")
    return value if isinstance(value, str) else None


def field_value(row: dict, key: str):
    """Read the catalogue's public value, which can be wrapped alongside a game value."""
    value = row.get(key)
    return value.get("value") if isinstance(value, dict) else value


def tags(row: dict, key: str) -> list[str]:
    """Read namespaced tags such as color:blue from the public value."""
    values = field_value(row, key)
    return [tag.split(":", 1)[1] for tag in values if isinstance(tag, str) and ":" in tag] if isinstance(values, list) else []


def resolve_pieces(names: list[str], entries: list[dict], names_by_key: dict[str, set[str]]) -> tuple[list[str], list[dict]]:
    """Exact names or IDs to piece IDs. An unclear name returns close choices instead of a guess."""
    by_id = {entry["id"]: entry for entry in entries}
    found, unclear = [], []
    for said in names:
        if said in by_id:
            found.append(said)
            continue
        key = name_key(said)
        ids = names_by_key.get(key, set())
        if len(ids) == 1:
            found.append(next(iter(ids)))
            continue
        close = [e for e in entries if key and key in name_key(e["name"] or "")] if not ids else [by_id[i] for i in ids]
        unclear.append({"said": said, "reason": "ambiguous" if ids else "no_exact_match",
                        "candidates": [{"id": e["id"], "name": e["name"], "set": e["set"]} for e in close[:6]]})
    return list(dict.fromkeys(found)), unclear


def name_key(text):
    """Compare catalogue names in player input, including typographic apostrophes."""
    return unicodedata.normalize("NFKC", text or "").strip().casefold().replace("’", "'")


def singular_forms(text: str) -> list[str]:
    """English plurals the catalogue does not carry: strawberries, tomatoes, carrots."""
    word = text.strip()
    lowered = word.casefold()
    forms = []
    if lowered.endswith("ies") and len(word) > 4:
        forms.append(word[:-3] + "y")
    if lowered.endswith("es") and len(word) > 3:
        forms.append(word[:-2])
    if lowered.endswith("s") and len(word) > 3:
        forms.append(word[:-1])
    return forms


def _close(said: str, name: str) -> bool:
    """"Bridge" is part of "Teak Garden Bridge", and "Kartoffeln" extends "Kartoffel"."""
    words = said.split()
    return len(said) > 2 and all(word in name for word in words) or len(name) > 3 and said.startswith(name)


async def match_names(names: list[str], language: str, *, kind: str | None = None, inventory_only: bool = False,
                      selected_ids: set[str] | None = None, close: int = 0, suggest_typos: bool = False) -> dict:
    """Resolve displayed names against a language index without sending player text to the source.

    With `close`, a name without an exact match lists up to that many names it is part of, or that it extends."""
    reference = await fetch("/search-index", lang=language)
    if reference["status"] != "ok":
        return reference
    rows = reference.pop("data")
    if not isinstance(rows, list) or not rows:
        return {"status": "source_schema_changed", "source": SOURCE}

    labels = dict.fromkeys(names)
    index = {name_key(label): {} for label in labels}
    selected = {}
    spellings = {}
    near = {label: [] for label in labels}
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
        keys = {name_key(alias) for alias in (row["name"], row.get("alt")) if isinstance(alias, str)} & index.keys()
        beside = [label for label in labels if _close(name_key(label), name_key(row["name"]))] if close else []
        if not keys and not beside and not suggest_typos and not (selected_ids and item_id in selected_ids):
            continue
        summary = {field: row[field] for field in ("id", "name", "alt", "kind", "slug", "catalogNo") if field in row}
        if suggest_typos:
            spellings.setdefault(name_key(row["name"]), []).append(summary)
        for label in beside:
            near[label].append(summary)
        if selected_ids and item_id in selected_ids:
            selected[item_id] = summary
        for key in keys:
            index[key][item_id] = summary

    if suggest_typos and not spellings:
        return {"status": "source_schema_changed", "source": SOURCE}
    matched, unresolved = {}, []
    for label in labels:
        options = index[name_key(label)]
        if len(options) == 1:
            matched[label] = next(iter(options.values()))
        else:
            nearest = sorted(near[label], key=lambda row: (len(row["name"]), row["name"]))
            if suggest_typos and not options and not nearest:
                for key in get_close_matches(name_key(label), spellings, n=close, cutoff=0.65):
                    nearest.extend(spellings[key])
            unresolved.append({"name": label, "reason": "ambiguous" if options else "no_exact_match",
                               "candidates": list(options.values()) or nearest[:close],
                               **({"more_close_names": len(nearest) - close} if not options and len(nearest) > close else {})})
    result = {**reference, "matched": matched, "unresolved": unresolved}
    if selected_ids:
        result["selected"] = selected
    return result


def title_keys(value, language):
    return {name_key(label) for lang in (language, "eng")
            if isinstance(label := localized(value, lang), str)} - {""}


def item_summary(item: dict, language: str) -> dict:
    return {"id": item.get("id"), "slug": item.get("slug"), "kind": item.get("kind"),
            "name": localized(item.get("name"), language)}


def recipe_ingredient_line(recipe: dict, language: str) -> str | None:
    """Keep the short ingredient description published on a recipe's index entry."""
    fields = recipe.get("extra")
    if not isinstance(fields, list):
        return None
    return next((localized(field.get("value"), language) for field in fields if isinstance(field, dict)
                 and localized(field.get("label"), "eng") == "Ingredients"), None)


async def cooking_uses(item_id: str, language: str, *, include_recipe_ingredients: bool = False) -> dict:
    """Combine explicit cooking links with exact ingredient labels. A label alone cannot confirm a grade."""
    if not re.fullmatch(r"(?:crop|forage|critter)\.[0-9]{1,24}", item_id):
        raise ValueError("Choose a public ingredient ID such as forage.30215.")
    langs = "eng" if language == "eng" else f"{language},eng"
    # The ingredient can come from a player's bag, so match it locally in the whole public list.
    result = await fetch(f"/{item_id.split('.')[0]}", langs=langs)
    if result["status"] != "ok":
        return result
    rows = result.pop("data")
    item = next((r for r in rows if isinstance(r, dict) and r.get("id") == item_id), None) if isinstance(rows, list) else None
    if not item:
        return {"status": "ingredient_not_found", "source": SOURCE}
    links = item.get("cooksInto") or []
    classes = item.get("countsAs") or []
    if not isinstance(links, list) or not isinstance(classes, list):
        return {"status": "source_schema_changed", "source": SOURCE}
    linked = {row["id"]: {**item_summary(row, language), "match": "recipe_link"} for row in links
              if isinstance(row, dict) and re.fullmatch(r"recipe\.[0-9]+", str(row.get("id")))}
    names = (localized(row.get("name"), "eng") for row in [item, *classes] if isinstance(row, dict))
    labels = {name_key(name) for name in names if isinstance(name, str) and name.strip()}
    index = await fetch("/recipe", langs=langs)
    recipes = index.get("data")
    if not isinstance(recipes, list) or not recipes:
        failure = index if index["status"] != "ok" else {"status": "source_schema_changed", "source": SOURCE}
        if not linked:
            return failure
        result["recipe_index_status"] = failure["status"]
        recipes = []
    for recipe in recipes:
        if not isinstance(recipe, dict) or not re.fullmatch(r"recipe\.[0-9]+", str(recipe.get("id"))):
            continue
        key = recipe["id"]
        ingredients = recipe_ingredient_line(recipe, "eng")
        description = item_summary(recipe, language)
        if include_recipe_ingredients and (line := recipe_ingredient_line(recipe, language) or ingredients):
            description["listed_ingredients"] = line
        if key in linked:
            linked[key] = {**description, "match": "recipe_link"}
            continue
        if isinstance(ingredients, str) and any(name_key(s) in labels for s in ingredients.split("+")):
            linked[key] = {**description, "match": "ingredient_label"}
    return {**result, "item": item_summary(item, language), "recipes": linked,
            "coverage": "Cooking links may be incomplete. Ingredient labels are leads. Check exact alternatives "
                        "and grades in the recipe before setting anything aside."}


COOK_OR_SELL = ("A successful dish usually sells for the normal prices of its ingredients added up, plus a proficiency bonus. "
                "Cooking rarely loses Dough against a normal raw sale. A high Greenmarket or Starmigo bid for the raw item can still pay more. "
                "For real numbers use find_dishes_from_my_bag with best_paid_first, and said_counts for amounts given in chat.")


async def item_uses(item_id: str, language: str, relation: str | None, limit: int, offset: int) -> dict:
    """Look up gift recipients, recipes and other published links to one public inventory item."""
    identity = PUBLIC_ITEM.fullmatch(item_id)
    if not identity:
        raise ValueError("Choose a public item ID from catalogue search, such as forage.50000.")
    cooking = identity[1] in {"crop", "forage", "critter"} and relation in (None, "cooksInto")
    if cooking and relation == "cooksInto":
        result = {"status": "ok", "source": SOURCE, "data": []}
    else:
        result = await fetch(f"/{identity[1]}/{item_id}/backlinks", langs=language)
        if result["status"] != "ok":
            if not cooking:
                return result
            result = {"status": "partial", "source": SOURCE, "backlinks_status": result["status"], "data": []}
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
    if cooking:
        dishes = await cooking_uses(item_id, language)
        if dishes["status"] != "ok":
            if not uses:
                return dishes
            result.update(status="partial", cooking_status=dishes["status"])
        else:
            entries = list(dishes["recipes"].values())
            uses.append({"relation": "cooksInto", "reported_count": len(entries),
                         "entries": entries[offset:offset + limit], "coverage": dishes["coverage"],
                         "observed_at": dishes.get("observed_at"),
                         "next_offset": offset + limit if offset + limit < len(entries) else None})
            if entries:
                result["cook_or_sell"] = COOK_OR_SELL
            if "recipe_index_status" in dishes:
                result.update(status="partial", recipe_index_status=dishes["recipe_index_status"])
    return {**result, "item_id": item_id, "uses": uses,
            "coverage": "Relationships reported by the catalogue. An empty result leaves other uses unknown. "
                        "A listed use does not establish a recipe unlock, a Neighbor encounter or stock."}


def gift_traits(item: dict, language: str) -> dict[str, str]:
    """Expose source attributes relevant to gift category clues without predicting a reaction."""
    relevant = {"color", "material", "type", "style", "dish type", "ingredients"}
    traits = {}
    rows = item.get("extra")
    if not isinstance(rows, list):
        return traits
    for row in rows:
        if not isinstance(row, dict):
            continue
        label = localized(row.get("label"), "eng")
        value = localized(row.get("value"), language)
        if isinstance(label, str) and label.casefold() in relevant and isinstance(value, str) and value.strip():
            traits[label.casefold()] = value
    return traits


async def held_items(item_ids: set[str], language: str) -> dict:
    """Find a player's items in the whole public lists, so the source never learns what they hold or have learned."""
    kinds = sorted({item_id.split(".")[0] for item_id in item_ids if PUBLIC_ITEM.fullmatch(item_id)})
    items = {}
    for lookup in await asyncio.gather(*(fetch(f"/{kind}", langs=language) for kind in kinds)):
        if lookup["status"] != "ok" or not isinstance(lookup.get("data"), list):
            status = "source_schema_changed" if lookup["status"] == "ok" else lookup["status"]
            return {**{key: value for key, value in lookup.items() if key != "data"}, "status": status, "source": SOURCE}
        items.update((row["id"], row) for row in lookup["data"] if isinstance(row, dict) and row.get("id") in item_ids)
        observed_at = lookup.get("observed_at")
    return {"status": "ok", "source": SOURCE, "observed_at": observed_at if kinds else None, "items": items}


async def describe_items(refs: list[dict], language: str, *, include_gift_traits: bool = False,
                         include_recipe_ingredients: bool = False) -> dict:
    """Resolve linked entity names together and retain known identities when lookup is unavailable."""
    items = {ref["id"]: ref for ref in refs if ref.get("id")}
    if items:
        langs = f"{language},eng" if include_gift_traits and language != "eng" else language
        lookup = await fetch("/entities", ids=",".join(items), langs=langs)
        if lookup["status"] == "ok" and isinstance(lookup["data"], list):
            for row in lookup["data"]:
                if isinstance(row, dict) and row.get("id") in items:
                    items[row["id"]] = {**items[row["id"]], **row}
    descriptions = {key: item_summary(row, language) for key, row in items.items()}
    if include_recipe_ingredients:
        for key, row in items.items():
            if line := recipe_ingredient_line(row, language):
                descriptions[key]["listed_ingredients"] = line
    if include_gift_traits:
        for key, row in items.items():
            if traits := gift_traits(row, language):
                descriptions[key]["catalogue_traits"] = traits
            if language != "eng":
                descriptions[key]["comparison_traits"] = gift_traits(row, "eng")
    return descriptions
