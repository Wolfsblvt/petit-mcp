"""Say whether a furniture piece can be dyed, how, and which sets can. The whole table is read, so no piece is named."""

import re

from . import catalogue
from .farming import rows

URL = "https://miracleparade.com/data/furniture-dyeing"
DYE = re.compile(r"\bdy(?:e|es|ed|eing|ing|eable|able)\b|\brecolou?r|färb|\btein(?:d|t)|\bteñi|\btingi|"
                 r"перекрас|\bboya|nhuộm|ย้อม|染|염색")
HAIR = re.compile(r"\bhair|haar|salon|cheveu|cabell?o|\bpelo|capell|волос|\bsaç|\btóc\b|ผม|髪|头发|染发|髮|머리")


async def asked_about(query: str, language: str) -> dict:
    """Every dyeable piece for a guide question about dyeing furniture. Hair dye has its own tool."""
    words = query.casefold()
    return {"furniture_dyeing": await answer([], language, whole=True)} if DYE.search(words) and not HAIR.search(words) else {}


async def answer(pieces: list[str], language: str, *, whole: bool = False) -> dict:
    guide = await catalogue.fetch("/datasets/furniture-dyeing", langs="eng" if language == "eng" else f"{language},eng")
    if guide["status"] != "ok":
        return {"status": guide["status"], "url": URL}
    table = guide.get("data")
    dyeable = {piece["ref"]: catalogue.localized(piece.get("name"), language)
               for row in rows(table, "dyeable") for piece in row.get("pieces") or [] if piece.get("ref")}
    if not dyeable:
        return {"status": "source_schema_changed", "url": URL}
    sets = [f"{name} ({row.get('count')})" for row in rows(table, "dyeable")
            if (name := catalogue.localized(row.get("set"), language))]
    if whole:
        listed = {catalogue.localized(row.get("set"), language) or "": [dyeable[piece["ref"]] or piece["ref"]
                  for piece in row.get("pieces") or [] if piece.get("ref")] for row in rows(table, "dyeable")}
        return {"status": "ok", "answer": f"Only these {len(dyeable)} pieces can be dyed. A piece missing here can't.",
                "url": URL, "observed_at": guide.get("observed_at"), "dyeable_pieces": listed,
                "how": [rule for row in rows(table, "how-it-works") if (rule := catalogue.localized(row.get("rule"), language))]}
    how = [rule for row in rows(table, "how-it-works") if (rule := catalogue.localized(row.get("rule"), language))]
    can = [name or key for key in dict.fromkeys(pieces) if (name := dyeable.get(key)) or key in dyeable]
    answer = f"Can be dyed: {', '.join(can)}." if can else \
        f"No. None of the furniture named here is among the {len(dyeable)} pieces that can be dyed. " \
        "Look for one in the wanted color with plan_decorating."
    return {"status": "ok", "answer": answer, "url": URL, "observed_at": guide.get("observed_at"),
            "dyeable_sets": sets, "how": how if can else how[:1]}


async def with_dyeing(found: dict, language: str) -> dict:
    """Join the dyeing facts to a furniture answer for the piece, or for the pieces to choose from."""
    if found["status"] == "choose_furniture":
        pieces = [row["id"] for name in found["unresolved"] for row in name.get("candidates") or []]
    else:
        pieces = [key] if (key := (found.get("furniture") or {}).get("id")) else []
    return {**found, "dyeing": await answer(pieces, language)} if pieces else found
