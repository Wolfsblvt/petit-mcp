"""Dated community reports of free game codes and the player-operated redemption link."""

import re
from datetime import UTC, date, datetime

from . import catalogue, reference_tables

DATASET = "/datasets/redeem-codes"
SOURCE = "https://miracleparade.com/redeemable-codes"
OFFICIAL = "https://planet.hoyoverse.com/en-us/redeem"
CODE = re.compile(r"[A-Z0-9]+", re.ASCII)
PAYS_DOUGH = re.compile(r"\bDough\s*[×x]\s*([\d,]+)")
DAY = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")


def _reported_day(value: object) -> date | None:
    if not isinstance(value, str) or not DAY.fullmatch(value):
        return None
    try:
        return date.fromisoformat(value)
    except ValueError:
        return None


def _deadline(value: object) -> datetime | None:
    if not isinstance(value, str):
        return None
    try:
        moment = datetime.fromisoformat(value)
    except ValueError:
        return None
    return moment if moment.utcoffset() is not None else None


def _report(row: dict, moment: datetime, language: str) -> dict:
    code = row["code"]
    checked = _reported_day(row.get("checked"))
    verified = _reported_day(row.get("verified"))
    if checked and verified and verified > checked:
        verified = None
    expiry = _deadline(row.get("until"))
    label = catalogue.localized(row.get("status"), "eng")
    flags = {value for value in (row.get("state"), label) if isinstance(value, str)}
    if (expiry and moment >= expiry) or flags & {"expired", "Expired"}:
        status = "expired"
    elif flags & {"exhausted", "fully_claimed", "Fully claimed"}:
        status = "fully_claimed"
    elif label == "Verified working" and verified:
        status = "previously_verified"
    else:
        status = "unconfirmed"
    return {
        "code": code, "reward": catalogue.localized(row.get("reward"), language),
        "status": status, "last_checked_on": checked.isoformat() if checked else None,
        "last_verified_on": verified.isoformat() if verified else None,
        "expires_at": expiry.isoformat() if expiry else None,
        "expiry_evidence": "published" if expiry else "unclear" if row.get("until") else "unlisted",
        "redemption_url": f"{OFFICIAL}?code={code}" if status in {"previously_verified", "unconfirmed"} else None,
    }


async def for_dough() -> dict:
    """Codes still worth trying that pay Dough. A new player has no other money before the first sale."""
    listed = await list_codes(None, False, "eng")
    if listed["status"] != "ok":
        return {"status": listed["status"], "source_url": SOURCE}
    codes = [{"code": entry["code"], "dough": int(paid[1].replace(",", "")), "status": entry["status"],
              "last_checked_on": entry["last_checked_on"], "expires_at": entry["expires_at"]}
             for entry in listed["entries"] if (paid := PAYS_DOUGH.search(entry["reward"] or ""))]
    return {"status": "ok", "up_to_dough": sum(row["dough"] for row in codes), "codes": codes,
            "redeem_at": OFFICIAL, "source_url": SOURCE,
            "coverage": "Community reports. Any code may have run out or already be used on this account. "
                        "list_redeem_codes has the other rewards."}


async def list_codes(code: str | None, include_closed: bool, language: str,
                     *, at: datetime | None = None) -> dict:
    """Fetch the fixed table and interpret dates at the current instant for every lookup."""
    code = code.strip().upper() if code is not None else None
    if code is not None and not CODE.fullmatch(code):
        raise ValueError("Enter the letters and digits of one redeem code.")
    result = await catalogue.fetch(DATASET, langs="eng" if language == "eng" else f"{language},eng")
    if result["status"] != "ok":
        return {**result, "source_url": SOURCE, "official_redemption_url": OFFICIAL}
    raw = result.pop("data")
    groups = raw.get("sections") if isinstance(raw, dict) else None
    if not isinstance(groups, list):
        return reference_tables.source_changed() | {"source_url": SOURCE}
    sections = [section for section in groups if isinstance(section, dict) and section.get("id") == "codes"]
    rows = sections[0].get("rows") if len(sections) == 1 else None
    if not isinstance(rows, list) or not all(isinstance(row, dict) and isinstance(row.get("code"), str)
                                            and CODE.fullmatch(row["code"]) for row in rows):
        return reference_tables.source_changed() | {"source_url": SOURCE}
    if len({row["code"] for row in rows}) != len(rows):
        return reference_tables.source_changed() | {"source_url": SOURCE}
    moment = at if at is not None else datetime.now(UTC)
    entries = [_report(row, moment, language) for row in rows if code is None or row["code"] == code]
    if code is None and not include_closed:
        entries = [entry for entry in entries if entry["status"] not in {"expired", "fully_claimed"}]
    entries.sort(key=lambda entry: ({"previously_verified": 0, "unconfirmed": 1, "fully_claimed": 2, "expired": 3}[entry["status"]],
                                    entry["expires_at"] is None, _deadline(entry["expires_at"]) or moment, entry["code"]))
    return {
        **result, "source_url": SOURCE, "official_redemption_url": OFFICIAL,
        "evaluated_at": moment.isoformat(), "entries": entries,
        "coverage": "Community reports with dates. A past confirmation is not proof of current redemption, "
                    "remaining capacity, eligibility or prior use on your account. "
                    "Check and redeem on the official page or in game. Rewards arrive in in-game mail.",
    }
