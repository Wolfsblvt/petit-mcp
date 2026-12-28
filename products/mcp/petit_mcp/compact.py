"""Tool answers without indentation, so a long plan fits more of an assistant's reading limit."""

import json
import re

from mcp.server.fastmcp import FastMCP
from mcp.types import CallToolResult, TextContent

# Plans name amounts in English fields such as total_dough. These are the names players see, from Miracle Parade's
# currency list, so an assistant can tell that a German shop's Moneten and a plan's Dough are the same money.
MONEY = {
    "Dough": {"deu": "Moneten", "fra": "Sous", "spa": "Monedas", "por": "Dindim", "ita": "Moneta",
              "rus": "Монетка", "tur": "Jeton", "vie": "Xu", "tha": "เงินโด", "jpn": "コイン", "kor": "코인",
              "chs": "碎钱", "cht": "碎錢"},
    "Footprint": {"deu": "Fußspuren", "fra": "Empreinte", "spa": "Huellas", "por": "Pegada", "ita": "Impronte",
                  "rus": "Веха", "tur": "Ayak İzi", "vie": "Dấu Chân", "tha": "รอยเท้า", "jpn": "トレイル",
                  "kor": "발자취", "chs": "足迹", "cht": "足跡"},
    "Omni-Voucher": {"deu": "Omni-Gutschein", "fra": "Omni-bon", "spa": "Omnicupón", "por": "Omnicupom",
                     "ita": "Omnicoupon", "rus": "Купон Биосферикума", "tur": "Çok Amaçlı Kupon",
                     "vie": "Voucher Vạn Tượng", "tha": "คูปองโอมนิ", "jpn": "万象チケット", "kor": "만물 바우처",
                     "chs": "万象礼券", "cht": "萬象禮券"},
}


class CompactMCP(FastMCP):
    """The SDK indents the text copy of every structured answer. Players' clients read it as data, not as a page."""

    async def call_tool(self, name, arguments):
        answer = await super().call_tool(name, arguments)
        if isinstance(answer, CallToolResult):
            return answer
        language = arguments.get("language")
        if isinstance(answer, tuple):
            content, structured = answer
            names = money_names(structured, language)
            if names:
                structured = {"money_names": names, **structured}
                content = [TextContent(type="text", text=_plain(structured))]
            return [_without_indentation(block) for block in content], structured
        return [_without_indentation(block, language) for block in answer]


def money_names(answer, language):
    """The player's words for money an answer names only in English. They lead the answer, where a reader sees them."""
    if not isinstance(answer, dict):
        return {}
    told = json.dumps(answer, ensure_ascii=False)
    if '"sell_price' in told:
        told += " Dough"  # The game buys items for Dough even where a price stands alone.
    return {word: names[language] for word, names in MONEY.items()
            if language in names
            # A price already in the player's word needs no reminder, unless a note beside it still says Dough.
            and (names[language] not in told or re.search(rf"(?<![A-Za-z_-]){word}(?![a-z])", told))
            and re.search(rf"(?<![a-z]){word.replace('-', '[-_ ]')}s?(?![a-z])", told, re.IGNORECASE)}


def _without_indentation(block, language=None):
    """Pictures and written text stay as they are."""
    if not isinstance(block, TextContent) or not block.text.startswith(("{\n", "[\n")):
        return block
    answer = json.loads(block.text)
    names = money_names(answer, language)
    return block.model_copy(update={"text": _plain({"money_names": names, **answer} if names else answer)})


def _plain(answer):
    return json.dumps(answer, ensure_ascii=False, separators=(",", ":"))
