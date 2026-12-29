"""Tool answers without indentation, so a long plan fits more of an assistant's reading limit."""

import json
import re

from mcp.server.fastmcp import FastMCP
from mcp.types import CallToolResult, TextContent

from .catalogue import language_code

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

    async def list_tools(self):
        """Many clients put every tool in front of the model in each conversation, so the list says each thing once."""
        tools = await super().list_tools()
        for tool in tools:
            tool.inputSchema = plain_schema(tool.inputSchema)
            tool.outputSchema = tool.outputSchema and plain_schema(tool.outputSchema, answer=True)
        return tools

    async def call_tool(self, name, arguments):
        answer = await super().call_tool(name, arguments)
        if isinstance(answer, CallToolResult):
            return answer
        language = language_code(arguments.get("language"))  # The call still holds what was typed, such as de-DE.
        if isinstance(answer, tuple):
            content, structured = answer
            names = money_names(structured, language)
            if names:
                structured = {"money_names": names, **structured}
                content = [TextContent(type="text", text=_plain(structured))]
            return [_without_indentation(block) for block in content], structured
        return [_without_indentation(block, language) for block in answer]


def plain_schema(schema, *, answer=False):
    """Drop what the SDK adds for every field and a model doesn't need: a title repeating the field's name,
    and "or null" where leaving the field out already means that. A call that sends null anyway still works.
    An answer does contain null, and clients check it against its schema, so there only the titles go."""
    if isinstance(schema, list):
        return [plain_schema(part, answer=answer) for part in schema]
    if not isinstance(schema, dict):
        return schema
    # Inside these two, the keys are the player's fields. One of them may be called title or default.
    kept = {key: {name: plain_schema(field, answer=answer) for name, field in value.items()} if key in ("properties", "$defs")
            else value if key in ("default", "enum", "const", "examples") else plain_schema(value, answer=answer)
            for key, value in schema.items() if key != "title"}
    choices = kept.get("anyOf")
    if not answer and choices and {"type": "null"} in choices and "default" in kept and kept["default"] is None:
        del kept["default"]
        choices = [choice for choice in choices if choice != {"type": "null"}]
        if len(choices) > 1:
            return {**kept, "anyOf": choices}
        del kept["anyOf"]
        return {**choices[0], **kept}
    return kept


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
