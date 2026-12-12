"""Normalize display data from the first-party Planet Card into a role-scoped observation."""

from urllib.parse import parse_qs, urlsplit

from .account import activity_fields, now
from .journal import Journal
from .progress import CATEGORY_NAMES, count

CARD_PAGE = "https://act.hoyolab.com/app/hyg-game-record/index.html"
CARD_PATH = "/event/game_record_hyg/api/hyg/"
SECTIONS = {"role/basicInfo": "profile", "index": "omnidex", "npc/basic": "neighbors"}


def card_request(url: str):
    uri = urlsplit(url)
    if uri.scheme != "https" or uri.netloc not in {"sg-act-public-api.hoyolab.com", "sg-act-public-api.hoyoverse.com"}:
        return None
    section = SECTIONS.get(uri.path.removeprefix(CARD_PATH)) if uri.path.startswith(CARD_PATH) else None
    query = parse_qs(uri.query)
    uid = query.get("uid", [""])[0]
    server = query.get("region", [""])[0]
    if section and uid.isascii() and uid.isdecimal() and server:
        return section, uid, server
    return None


def section_facts(section, data):
    if section == "profile" and "main_land_name" in data:
        profile = {key: data.get(field) for key, field in {
            "planet": "main_land_name", "galaxy": "galaxy_name", "level": "level",
            "tree_level": "planet_tree_level", "active_days": "cumulative_login_days"}.items()}
        profile.update(activity_fields(data.get("is_online"), data.get("register_time"), data.get("last_login_time")))
        return profile
    if section == "omnidex" and isinstance(data.get("codex"), dict):
        codex = data["codex"]
        total = codex.get("total_progress") or {}
        categories = codex.get("list")
        achievement = data.get("achievement") or {}
        return {"collected": count(total.get("cur")), "total": count(total.get("total")), "score": count(codex.get("codex_score")),
                "recent_score": count(codex.get("most_recent_score")),
                "recent_achievement_score": count(achievement.get("most_recent_score")) if isinstance(achievement, dict) else None,
                "categories": [{"id": c.get("id"), "type_id": c.get("codex_type"),
                                "type": CATEGORY_NAMES.get(count(c.get("codex_type")), "unknown"),
                                "collected": count(c.get("cur")), "total": count(c.get("total"))}
                               for c in categories if isinstance(c, dict)] if isinstance(categories, list) else None}
    if section == "neighbors" and isinstance(data.get("nap_list"), list):
        rows = data["nap_list"]
        return {"returned_count": len(rows),
                "entries": [{k: row[k] for k in ("id", "name", "npc_id", "npc_name", "level", "status") if k in row}
                            for row in rows if isinstance(row, dict)],
                "coverage": "Rows returned by Planet Card. Daily gift and interaction states have not been established."}
    return None


class CardVisit:
    def __init__(self, journal: Journal):
        self.journal = journal
        self.records = {}

    def remember_displayed_names(self, uid: str, server: str, names: list[str]) -> bool:
        """Attach visible names only to a uniquely matched role that has already supplied a card."""
        record = self.records.get((uid, server))
        if not record or record["status"] != "ok" or "neighbors" in record["facts"] or not names:
            return False
        if sum(role_uid == uid for role_uid, _ in self.records) != 1:
            return False
        record["facts"]["neighbors"] = {"returned_count": len(names), "entries": [{"name": name} for name in names],
                                       "source": "Planet Card displayed Resident Neighbors"}
        self.journal.remember(record)
        return True

    def record(self, request, envelope: dict) -> set[str]:
        if not isinstance(envelope, dict) or envelope.get("retcode") != 0 or not isinstance(envelope.get("data"), dict):
            return set()
        section, uid, server = request
        fields = section_facts(section, envelope["data"])
        if fields is None:
            return set()
        record = self.records.setdefault((uid, server), {
            "source": "HoYoLAB Planet Card", "role": {"uid": uid, "server": server},
            "observed_at": now(), "upstream_updated_at": None, "facts": {},
            "coverage": "Player-opened Planet Card. Omnidex totals do not identify individual missing entries.",
        })
        record["facts"][section] = fields
        complete = {"profile", "omnidex"}.issubset(record["facts"])
        record["status"] = "ok" if complete else "partial"
        self.journal.remember(record)
        return {section, "card"} if complete else {section}
