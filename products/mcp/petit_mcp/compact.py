"""Tool answers without indentation, so a long plan fits more of an assistant's reading limit."""

import json

from mcp.server.fastmcp import FastMCP
from mcp.types import CallToolResult, TextContent


class CompactMCP(FastMCP):
    """The SDK indents the text copy of every structured answer. Players' clients read it as data, not as a page."""

    async def call_tool(self, name, arguments):
        answer = await super().call_tool(name, arguments)
        if isinstance(answer, CallToolResult):
            return answer
        if isinstance(answer, tuple):
            content, structured = answer
            return [_without_indentation(block) for block in content], structured
        return [_without_indentation(block) for block in answer]


def _without_indentation(block):
    """Pictures and written text stay as they are."""
    if not isinstance(block, TextContent) or not block.text.startswith(("{\n", "[\n")):
        return block
    return block.model_copy(update={"text": json.dumps(json.loads(block.text), ensure_ascii=False, separators=(",", ":"))})
