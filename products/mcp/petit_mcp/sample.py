"""A disposable player journal for trying the ordinary planner before connecting a planet."""

from contextlib import contextmanager
from contextvars import ContextVar
from datetime import UTC, datetime, timedelta
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from .collection import CollectionEntry
from .journal import Journal
from .planning import PlayPreferences

sample_active = ContextVar("sample_active", default=False)
SAMPLE_WHEAT_ID = "forage.1"


def crop_grades() -> dict:
    """Return the one fictional, exact grade needed to price the offline practice bag."""
    return {"sections": [{"id": "practice", "rows": [{
        "item": [{"ref": SAMPLE_WHEAT_ID, "name": {"eng": "Wheat"}}],
        "grade": {"eng": "Regular"}, "sell": 17, "market_low": 10, "market_high": 30,
    }]}]}


def resident_guide(slug: str | None = None) -> dict:
    """Keep practice birthdays and favorites fictional, including when a client follows a sample slug."""
    guide = {"source": "Fictional sample calendar", "observed_at": datetime.now(UTC).isoformat()}
    wheat = {"id": SAMPLE_WHEAT_ID, "name": {"eng": "Wheat"}}
    residents = []
    for name, birthday in [("Cove", {"month": 12, "day": 31}), ("Dawn", {"month": 1, "day": 1}), ("Vale", None)]:
        key = "sample-" + name.lower()
        residents.append({"kind": "neighbor", "id": key, "slug": key, "name": {"eng": name},
                          "birthday": {"value": birthday}, "lovedGifts": [wheat]})
        if name == "Cove":
            residents[-1]["likedGifts"] = [{"id": "crop.2", "name": {"eng": "Sample beans"}}]
    if slug is None:
        return {**guide, "status": "ok", "data": residents}
    for resident in residents:
        if resident["slug"] == slug:
            return {**guide, "status": "ok", "data": resident}
    return {**guide, "status": "not_found"}


def _populate(directory: Path) -> None:
    now = datetime.now(UTC)
    role = {"uid": "42", "server": "sample"}
    book = Journal(directory / "companion.sqlite3")
    book.update_preferences(PlayPreferences(default_minutes=15))
    book.save_goal("orchard", "Water the orchard", 5, 10, False)
    book.save_goal("cake", "Make a cake", 3, 8, False)
    for when, level, found, names in [
        (now - timedelta(days=1), 8, 5, ["Cove", "Vale"]),
        (now, 9, 7, ["Cove", "Dawn", "Vale"]),
    ]:
        book.remember({"role": role, "source": "Sample Planet Card", "observed_at": when.isoformat(),
                       "facts": {"profile": {"level": level},
                                 "omnidex": {"categories": [{"type_id": 1, "collected": found, "total": 10}]},
                                 "neighbors": {"entries": [{"name": name} for name in names]}}})
    book.record_collection(CollectionEntry(**role, entry_id="local.pond", name="Pond fish", state="wanted",
                                           category="creatures", note="Try the pond near home.", observed_at=now))
    book.record_ingredient(**role, item_id=SAMPLE_WHEAT_ID, quantity=4, observed_at=now)
    shop = {"crops": [{"id": 1, "name": "Wheat", "unit_price": 17}],
            "crop_refresh_end_unix": int((now + timedelta(hours=2)).timestamp())}
    board = {"entries": [{"id": 1, "unit_price": 22, "visit_code": "Sample Garden", "stale_period": False},
                         {"id": 1, "unit_price": 20, "visit_code": "Sample Hill", "stale_period": False}]}
    for kind, facts in [("shop", shop), ("crop_list", board)]:
        reading = {"kind": kind, "source": "Starmigo", "visit": "sample", "observed_at": now.isoformat(),
                   "facts": facts}
        (directory / (kind + ".json")).write_text(json.dumps(reading), encoding="utf-8")


@contextmanager
def temporary_planet():
    """Run a single-player process on fresh data, even if it normally has a connected account."""
    with TemporaryDirectory(prefix="petit-sample-") as directory:
        _populate(Path(directory))
        previous = os.environ.get("PETIT_STATE_DIR")
        connection = os.environ.pop("PETIT_HOYOLAB_SESSION", None)
        token = sample_active.set(True)
        try:
            os.environ["PETIT_STATE_DIR"] = directory
            yield
        finally:
            sample_active.reset(token)
            if previous is None:
                del os.environ["PETIT_STATE_DIR"]
            else:
                os.environ["PETIT_STATE_DIR"] = previous
            if connection is not None:
                os.environ["PETIT_HOYOLAB_SESSION"] = connection
