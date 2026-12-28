"""Content-free operational events for the community resource server."""

from contextvars import ContextVar
from datetime import UTC, datetime
import json
import logging
from uuid import uuid4


logger = logging.getLogger("petit_mcp.community.events")
request_context: ContextVar[tuple[str, str] | None] = ContextVar("community_request", default=None)


def configure() -> None:
    """Write only this service's structured events to the operator's stderr stream."""
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("%(message)s"))
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)
    logger.propagate = False


def emit(event: str, outcome: str, *, workspace: str | None = None,
         reason: str | None = None, error_type: str | None = None, status: int | None = None) -> None:
    """Record fixed event fields. Never pass request contents or exception messages."""
    level = logging.ERROR if outcome == "unavailable" else logging.INFO if outcome == "success" else logging.WARNING
    record = {"timestamp": datetime.now(UTC).isoformat(), "service": "petit-community",
              "severity": logging.getLevelName(level), "event": event, "outcome": outcome}
    if context := request_context.get():
        record["request_id"] = context[0]
    for key, value in (("workspace_id", workspace), ("reason", reason), ("error_type", error_type), ("http_status", status)):
        if value is not None:
            record[key] = value
    logger.log(level, json.dumps(record, separators=(",", ":")))


class RequestEvents:
    """Observe the transport's final denials without inspecting URLs, headers or body data."""

    def __init__(self, app, issuer: str):
        self.app = app
        self.issuer = issuer

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        token = request_context.set((uuid4().hex, self.issuer))

        async def observed_send(message):
            if message["type"] == "http.response.start":
                status = message["status"]
                if status in (401, 403):
                    emit("http.authorization", "denied", status=status)
                elif status == 429:
                    emit("http.capacity", "rejected", status=status)
                elif status == 503:
                    emit("http.service", "unavailable", status=status)
            await send(message)

        try:
            await self.app(scope, receive, observed_send)
        finally:
            request_context.reset(token)
