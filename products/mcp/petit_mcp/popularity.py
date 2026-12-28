"""How a planet's Popularity moves its Vibe Beacon through the published stages."""

import re

from . import catalogue
from .farming import rows

URL = catalogue.SOURCE + "/data/upgrades"
# The words the game uses for Popularity and the Vibe Beacon, and the plain English way to ask for more guests.
ASKED = re.compile(r"popularit|popularid|beliebtheit|популярност|popülerlik|độ hot|ความนิยม|活気度|인기도|热度|熱度"
                   r"|vibe beacon|leuchtturm der eindr|phare des impr|faro del?le? impr|faro de impr|farol das impr|маяк впеч"
                   r"|izlenimler feneri|hải đăng ấn|ประภาคาร|印象灯塔|印象燈塔|印象灯台|메모리 등대"
                   r"|\b(more|get|attract|receive) (\w+ )?visitors\b")
HOW = ("Visitors raise it. Nothing published says how much a visit, a message on the beacon or anything else adds, "
       "so watch the number in game.")
INVITE = ("Turn on your Star Code in Multiplayer Settings and share it. Those visits don't count toward the visiting limit. "
          "plan_friend_visit lists what to set out for guests.")


async def asked_about(query: str, language: str) -> dict:
    """The passage search answers a visitor question with trading pages, so it also gets the beacon's table."""
    if not ASKED.search(query.casefold()):
        return {}
    guide = await catalogue.fetch("/datasets/upgrades", langs="eng" if language == "eng" else f"{language},eng")
    facts = {"how_it_rises": HOW, "invite": INVITE, "changes_show": "At 06:00 the next day.", "url": URL}
    if guide["status"] != "ok":
        return {"vibe_beacon": {"status": guide["status"], **facts}}
    stages = [{"stage": row["stage"], "shape": catalogue.localized(row.get("motif"), language),
               "popularity_to_next": row.get("popularity")}
              for row in rows(guide.get("data"), "vibe-beacon") if type(row.get("stage")) is int]
    stages.sort(key=lambda row: row["stage"])
    return {"vibe_beacon": {"status": "ok" if stages else "source_schema_changed", "observed_at": guide.get("observed_at"),
                            **facts, "stages": stages,
                            "reading": "popularity_to_next is what the table lists for that one stage. A stage without a number is the last."}}
