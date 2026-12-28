"""Published Starboat upgrades, selected without sending the player's question."""

import re

from . import catalogue

TABLE = catalogue.SOURCE + "/data/upgrades"
STARS = catalogue.SOURCE + "/guides/islet-health-and-puzzles"
BOAT_NAMES = (
    "starboat", "star boat", "sternenboot", "barca estelar", "barco estelar", "vaisseau stellaire",
    "bateau stellaire", "barca stellare", "звёздная лодка", "звездная лодка", "yıldız teknesi", "thuyền sao",
)
PARTS = ("battery pack", "akkupaket", "lumia booster", "lumia triebwerk", "propulseur lumia", "lumiapropulsor",
         "nitro lúmia", "propulsore lumia", "wandering star", "wandering stars", "wandernder stern",
         "wandernde sterne", "estrella viajera")
UNSEGMENTED = ("เรือแห่งดวงดาว", "スターボート", "별하늘 조각배", "星空小舟", "旅行漂流星", "ルミアブースター")
BOATS = {"boat", "boot", "barco", "barca", "bateau", "navire", "nave", "лодка", "tekne", "thuyền"}
UPGRADES = {
    "upgrade", "upgrades", "further", "farther", "range", "boost", "boosts", "booster", "battery",
    "verbessern", "reichweite", "weiter", "aufrüsten", "améliorer", "portée", "loin",
    "mejorar", "alcance", "lejos", "melhorar", "longe", "migliorare", "lontano",
    "улучшить", "дальность", "yükseltme", "menzil", "nâng", "xa",
}


def asked_about(query: str) -> bool:
    """Recognize upgrade questions in ordinary words and in-game terminology."""
    query = catalogue.name_key(query)
    tokens = re.findall(r"[^\W\d_]+", query)
    text = " ".join(tokens)
    phrase = f" {text} "
    if text in BOAT_NAMES or any(f" {part} " in phrase for part in PARTS) \
            or any(term in query for term in UNSEGMENTED):
        return True
    return bool(set(tokens) & UPGRADES and
                (set(tokens) & BOATS or any(f" {boat} " in phrase for boat in BOAT_NAMES)))


async def guide(language: str) -> dict:
    """Read the fixed public table and return each step's stated result and cost."""
    reference = await catalogue.fetch("/datasets/upgrades", langs=language if language == "eng" else f"{language},eng")
    stars = {"how_to_get": "Listen to Traveler’s Audio Logs at En Root Signs on Starsea Islets and solve their puzzles.",
             "url": STARS}
    answer = {"url": TABLE, "wandering_stars": stars,
              "coverage": "Steps follow the published sequence. Check your current step in game. "
                          "The table gives cells and charges and leaves their effects in play unspecified."}
    if reference["status"] != "ok":
        return {**answer, "status": reference["status"]}
    data = reference.get("data")
    sections = data.get("sections") if isinstance(data, dict) else None
    rows = next((section.get("rows") for section in sections if isinstance(section, dict)
                 and section.get("id") == "starboat"), None) if isinstance(sections, list) else None
    steps = []
    for row in rows if isinstance(rows, list) else []:
        if not isinstance(row, dict) or type(row.get("step")) is not int:
            continue
        fields = {key: catalogue.localized(row.get(key), language) for key in ("upgrade", "part", "result")}
        costs = row.get("cost")
        if not all(fields.values()) or not isinstance(costs, list) or not costs:
            continue
        cost = [{"quantity": item["qty"], "name": catalogue.localized(item.get("name"), language)}
                for item in costs if isinstance(item, dict) and type(item.get("qty")) is int
                and item["qty"] > 0 and catalogue.localized(item.get("name"), language)]
        if len(cost) == len(costs):
            steps.append({"step": row["step"], **fields, "cost": cost})
    steps.sort(key=lambda row: row["step"])
    return {**answer, "status": "ok" if steps and len(steps) == len(rows) else "source_schema_changed",
            "observed_at": reference.get("observed_at"), "steps": steps}
