"""Published Event Center rules without player or web check-in claims."""

from datetime import UTC, datetime
import json
from pathlib import Path


def guide(now: datetime | None = None) -> dict:
    """Keep the original event deadline and show where to check now."""
    at = now if now is not None else datetime.now(UTC)
    path = Path(__file__).with_name("launch-rewards.json")
    if not path.is_file():
        path = path.parents[2] / "ios/Sources/PlanetCore/launch-rewards.json"
    report = json.loads(path.read_text(encoding="utf-8"))
    for event in report["events"]:
        end = event.get("ends_exclusive")
        event["check_now"] = event["after"] if end and at >= datetime.fromisoformat(end) else (
            "Check the " + event["where"] + " in game."
        )
    return {**report, "as_of": at.isoformat(),
            "coverage": "Published in-game event rules. Player eligibility, counters and claims are unknown. "
                        "HoYoLAB web check-in is a separate activity."}
