"""Publish explicitly enabled crop watches to one operator-selected ntfy topic."""

from dataclasses import dataclass
from datetime import UTC, datetime
from hashlib import sha256
import os
from pathlib import Path
import re
import time

import httpx

from .catalogue import retry_seconds
from .journal import Journal
from .market import saved_market, watch_result


@dataclass(frozen=True, repr=False)
class Destination:
    server: httpx.URL
    topic: str
    token: str | None = None

    @classmethod
    def configured(cls):
        """Resolve the destination only on the collector where the player enabled delivery."""
        try:
            url = httpx.URL(os.environ.get("PETIT_NTFY_SERVER", ""))
        except httpx.InvalidURL:
            raise ValueError("Set PETIT_NTFY_SERVER to your trusted ntfy origin.") from None
        local = url.host in {"localhost", "127.0.0.1", "::1"} and url.scheme == "http"
        if (not url.host or not (url.scheme == "https" or local) or url.userinfo or url.query
                or url.fragment or url.path != "/"):
            raise ValueError("Set PETIT_NTFY_SERVER to your trusted HTTPS ntfy origin (HTTP is allowed on loopback).")
        topic = os.environ.get("PETIT_NTFY_TOPIC", "")
        if not re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", topic):
            raise ValueError("Set PETIT_NTFY_TOPIC to your chosen topic name.")
        token = os.environ.get("PETIT_NTFY_TOKEN") or None
        if token and (not token.isascii() or not token.isprintable() or any(c.isspace() for c in token)):
            raise ValueError("Supply the ntfy access token through the collector's private environment.")
        return cls(url, topic, token)

    @property
    def fingerprint(self) -> str:
        return sha256(f"{self.server}/{self.topic}".encode()).hexdigest()


def publish(client: httpx.Client, dest: Destination, match: dict) -> tuple[str, float]:
    deadline = datetime.fromtimestamp(match["period_ends_unix"], UTC).isoformat()
    message = (f"{match['crop']} reached {match['unit_bid']} per unit at {match['location']} "
               f"(target {match['minimum_unit_bid']}). Observed {match['observed_at']}. Period ends {deadline}.")
    headers = {"Authorization": f"Bearer {dest.token}"} if dest.token else {}
    try:
        response = client.post(dest.server, headers=headers,
                               json={"topic": dest.topic, "title": "Petit Planet crop watch", "message": message})
        if response.status_code in {400, 401, 403, 404, 413, 429}:
            return "rejected", retry_seconds(response.headers.get("Retry-After"))
        response.raise_for_status()
        receipt = response.json()
        if (isinstance(receipt, dict) and receipt.get("event") == "message" and receipt.get("topic") == dest.topic
                and receipt.get("id") and receipt.get("message") == message):
            return "accepted", 0
    except (httpx.ConnectError, httpx.ConnectTimeout, httpx.PoolTimeout):
        return "unreachable", 0
    except (httpx.HTTPError, ValueError):
        pass
    # A timeout after sending can hide a successful publish. Leave that period unconfirmed.
    return "unconfirmed", 0


def dispatch(directory: Path, dest: Destination) -> dict:
    """Evaluate the last market visit. Claim each threshold and price period before publishing."""
    book = Journal(directory / "companion.sqlite3")
    watches = book.crop_watches()
    shop = saved_market(directory, "shop", book.imported_market("shop"))
    board = saved_market(directory, "crop_list", book.imported_market("crop_list"))
    results = []
    with httpx.Client(timeout=8, follow_redirects=False) as client:
        for watch in watches:
            match = watch_result(watch, shop, board)
            if match["status"] != "target_met":
                continue
            cutoff = match["period_ends_unix"]
            if not (datetime.fromisoformat(match["observed_at"]).timestamp() <= time.time() < cutoff <= 253402300799):
                continue
            key = (dest.fingerprint, watch["crop"].casefold(), watch["minimum_unit_bid"], cutoff)
            stamp = datetime.now(UTC).isoformat()
            with book.open() as db:
                claimed = db.execute("""INSERT INTO watch_deliveries
                    (destination,crop_key,minimum_unit_bid,period_end,crop,unit_bid,observed_at,attempted_at,status,retry_at)
                    SELECT ?,?,?,?,?,?,?,?,'unconfirmed',0 FROM crop_watches WHERE crop_key=? AND minimum_unit_bid=?
                    ON CONFLICT(destination,crop_key,minimum_unit_bid,period_end) DO UPDATE SET
                    status='unconfirmed',unit_bid=excluded.unit_bid,observed_at=excluded.observed_at,attempted_at=excluded.attempted_at
                    WHERE watch_deliveries.status IN ('unreachable','rejected') AND watch_deliveries.retry_at<=?""",
                    (*key, watch["crop"], match["unit_bid"], match["observed_at"], stamp, key[1], key[2], time.time())).rowcount
            if not claimed:
                continue
            status, delay = publish(client, dest, match)
            with book.open() as db:
                db.execute("""UPDATE watch_deliveries SET status=?,retry_at=?
                    WHERE destination=? AND crop_key=? AND minimum_unit_bid=? AND period_end=?""",
                    (status, time.time() + delay, *key))
            results.append({"crop": watch["crop"], "status": status})
    return {"watches_checked": len(watches), "attempts": results}
