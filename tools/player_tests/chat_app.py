"""A small chat app with a real assistant and the real cards, for one person at a time.

It stands in for the chat apps that show our cards inside a conversation. The assistant and the cards talk to the same
server with the same invented planet, as they would for a player.
"""

import asyncio
import base64
from collections.abc import Callable
import contextlib
import json
from pathlib import Path
import socket
import threading

from markdown_it import MarkdownIt
from mcp import ClientSession
from mcp.client.streamable_http import streamablehttp_client
from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import HTMLResponse, JSONResponse
from starlette.routing import Route
import uvicorn

PAGE = Path(__file__).with_name("chat_app.html")


def card_page(html: str, meta: dict) -> str:
    """Give a card no more of the network than a chat app would."""
    allowed = meta.get("ui", {}).get("csp", {})
    pictures = " ".join(["data:", "blob:", *allowed.get("resourceDomains", [])])
    network = " ".join(allowed.get("connectDomains", [])) or "'none'"
    policy = (f"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src {pictures}; "
              f"font-src {pictures}; connect-src {network}")
    return html.replace("<head>", f'<head><meta http-equiv="Content-Security-Policy" content="{policy}">', 1)


class ChatApp:
    def __init__(self, server: str, answer: Callable[[str], list[dict]], files: Path):
        self.server, self.answer, self.files = server, answer, files
        self.failure: Exception | None = None
        self.history: list[dict] = []
        self.views: dict[str, str] = {}
        self.started = threading.Event()
        self.markdown = MarkdownIt("commonmark", {"html": False}).enable("table")
        self.listener = socket.create_server(("127.0.0.1", 0))
        self.address = f"http://127.0.0.1:{self.listener.getsockname()[1]}/"
        app = Starlette(lifespan=self.connected, routes=[
            Route("/", lambda _: HTMLResponse(PAGE.read_text(encoding="utf-8"))),
            Route("/history", lambda _: JSONResponse(self.history)),
            Route("/say", self.say, methods=["POST"]),
            Route("/call", self.call, methods=["POST"]),
            Route("/save", self.save, methods=["POST"]),
        ])
        self.web = uvicorn.Server(uvicorn.Config(app, log_level="warning"))
        self.thread = threading.Thread(target=lambda: self.web.run(sockets=[self.listener]), daemon=True)

    def open(self) -> str:
        self.thread.start()
        if not self.started.wait(60):
            raise ConnectionError("The chat app did not start.")
        return self.address

    def close(self) -> None:
        self.web.should_exit = True
        self.thread.join(20)

    @contextlib.asynccontextmanager
    async def connected(self, _):
        """Cards call tools themselves, so they get their own connection to the same server."""
        async with streamablehttp_client(self.server) as (read, write, _), ClientSession(read, write) as self.session:
            await self.session.initialize()
            cursor = None
            while True:
                tools = await self.session.list_tools(cursor)
                for tool in tools.tools:
                    if view := (tool.meta or {}).get("ui", {}).get("resourceUri"):
                        self.views[tool.name] = view
                if not (cursor := tools.nextCursor):
                    break
            self.started.set()
            yield

    async def card(self, used: dict) -> dict | None:
        """The card for one answered tool call. Unanswered and failed calls show none."""
        view = self.views.get(used["tool"])
        if view is None or used["result"] is None:
            return None
        page = (await self.session.read_resource(view)).contents[0]
        return {"html": card_page(page.text, page.meta or {}), "arguments": used["arguments"], "result": used["result"]}

    async def say(self, request: Request) -> JSONResponse:
        words = await request.json()
        self.history.append({"me": words["text"]})
        noted = f"(Chosen in the card above: {json.dumps(words['chosen'], ensure_ascii=False)})\n\n" if words.get("chosen") else ""
        parts = []
        try:
            for part in await asyncio.to_thread(self.answer, noted + words["text"]):
                if "text" in part:
                    parts.append({"html": self.markdown.render(part["text"])})
                elif card := await self.card(part):
                    parts.append({"card": card})
        except Exception as error:
            # The visit has to end as a broken test. The person must not take it for the product's fault.
            self.failure = error
            raise
        self.history.append({"parts": parts})
        return JSONResponse(self.history[-1])

    async def save(self, request: Request) -> JSONResponse:
        """Keep a file the person saved from a card, so that it can be opened after the visit."""
        file = await request.json()
        self.files.mkdir(exist_ok=True)
        content = base64.b64decode(file["blob"]) if "blob" in file else file["text"].encode()
        (self.files / Path(file["name"]).name).write_bytes(content)
        return JSONResponse({})

    async def call(self, request: Request) -> JSONResponse:
        asked = await request.json()
        result = await self.session.call_tool(asked["name"], asked.get("arguments") or {})
        return JSONResponse(result.model_dump(mode="json", by_alias=True, exclude_none=True))


def answer_parts(recording: str) -> list[dict]:
    """Read one recorded answer as text and answered tool calls, in the order they were shown."""
    calls, parts = {}, []
    for line in recording.splitlines():
        event = json.loads(line)
        if event["type"] == "assistant":
            for block in event["message"]["content"]:
                if block["type"] == "tool_use":
                    calls[block["id"]] = {"tool": block["name"].rpartition("__")[2], "arguments": block["input"], "result": None}
                    parts.append(calls[block["id"]])
                elif block["type"] == "text" and block["text"].strip():
                    parts.append({"text": block["text"]})
        elif event["type"] == "user":
            result = event.get("tool_use_result")
            for block in event["message"]["content"]:
                if block["type"] == "tool_result" and not block.get("is_error") and isinstance(result, dict) and block["tool_use_id"] in calls:
                    content = result.get("content")
                    if isinstance(content, str):
                        content = [{"type": "text", "text": content}]
                    calls[block["tool_use_id"]]["result"] = {**result, "content": content}
    return parts
