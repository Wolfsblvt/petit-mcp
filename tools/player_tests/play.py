# /// script
# requires-python = ">=3.12"
# dependencies = [
#     "anthropic==2.25.0", "markdown-it-py==4.0.0", "mcp==1.30.0", "openai==3.76.1", "pillow==13.0.0", "playwright==1.66.1",
#     "starlette==1.10.0", "uvicorn==0.56.0",
# ]
# ///
"""Let someone with a goal use the product, and keep what happened.

Each visit is one small model playing one person. The person sees a screen or a chat and nothing else: no docs, no code,
no earlier visits. docs/player-tests.md says how to read the results.
"""

import argparse
import base64
from datetime import datetime
import http.client
import io
import json
import os
from pathlib import Path
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid

import anthropic
import openai
from PIL import Image

from chat_app import ChatApp, answer_parts

MODELS = {
    # Dollars per million tokens: new input, cache writes, cache reads, output.
    "sonnet": ("claude-sonnet-5-6", 2.00, 2.50, 0.10, 10.00),
    "luna": ("gpt-6-luna", 0.10, 0.125, 0.01, 0.50),
}
SHOWN_WIDTH = 603
BE = (
    "You are the person described here, a human being with your own life, mood and patience. You are never an assistant and you "
    "help nobody. You want something for yourself, and you do, think and say only what this person would."
)
LETTER = (
    "It's later that day. The person who makes this asked how it went for you, so write them a message. Tell it from the "
    "start: what you were after, what you saw and did, where it went well or didn't, how that felt, and what you ended up "
    "with. Say it the way it was. They don't need compliments and they don't need a list of complaints. Take your time and "
    "write it like a message to a person, in your own language."
)


class SpentUp(Exception):
    pass


class Declined(Exception):
    """The model would not play this person. That says nothing about the product."""


class Purse:
    """Every request is written down with its price, and nobody starts another one above the limit."""

    def __init__(self, path: Path, limit: float):
        self.path, self.limit = path, limit
        path.parent.mkdir(parents=True, exist_ok=True)

    def spent(self) -> float:
        if not self.path.exists():
            return 0
        return sum(json.loads(line)["dollars"] for line in self.path.read_text(encoding="utf-8").splitlines())

    def check(self) -> None:
        if (spent := self.spent()) >= self.limit:
            raise SpentUp(f"${spent:.2f} of ${self.limit:.2f} is spent.")

    def pay(self, visit: str, what: str, dollars: float) -> float:
        with self.path.open("a", encoding="utf-8") as ledger:
            ledger.write(json.dumps({"at": round(time.time()), "visit": visit, "what": what, "dollars": round(dollars, 6)}) + "\n")
        return dollars


def tool(name: str, description: str, **fields: str) -> dict:
    return {"name": name, "description": description, "schema": {
        "type": "object", "additionalProperties": False, "required": list(fields),
        "properties": {key: {"type": "string" if key == "text" else "number", "description": value} for key, value in fields.items()}}}


HANDS = [
    tool("tap", "Tap the screen.", x="Pixels from the left", y="Pixels from the top"),
    tool("hold", "Press and hold.", x="Pixels from the left", y="Pixels from the top"),
    tool("swipe", "Put a finger down, move it, lift it.", x="Start, from the left", y="Start, from the top",
         to_x="End, from the left", to_y="End, from the top"),
    tool("type", "Type on the open keyboard.", text="What you type"),
    tool("home", "Go to the Home Screen."),
    tool("wait", "Just look for a moment.", seconds="How long"),
    tool("put_away", "Put the phone away. You're done, or you've had enough."),
]
CHAT = [
    tool("write", "Write to the assistant in the chat app.", text="What you type to it"),
    tool("put_away", "Close the chat. You're done, or you've had enough."),
]

KEYBOARD = [
    tool("type_line", "Type a line in the window and press Enter.", text="What you type. Leave it empty to only press Enter."),
    tool("put_away", "Close the window. You're done, or you've had enough."),
]


class Sonnet:
    def __init__(self, system: str, tools: list[dict], effort: str):
        self.client, self.messages, self.pending = anthropic.Anthropic(max_retries=5), [], None
        self.fixed = {"model": MODELS["sonnet"][0], "max_tokens": 6000, "system": system, "output_config": {"effort": effort},
                      "tools": [{"name": t["name"], "description": t["description"], "input_schema": t["schema"]} for t in tools]}

    def turn(self, text: str, picture: bytes | None = None, act: bool = True) -> tuple[str, list[dict], float]:
        content = []
        if picture:
            content.append({"type": "image", "source": {"type": "base64", "media_type": "image/jpeg",
                                                        "data": base64.standard_b64encode(picture).decode()}})
        if text:
            content.append({"type": "text", "text": text})
        if self.pending:
            first, *others = self.pending
            blocks = [{"type": "tool_result", "tool_use_id": first, "content": content}]
            blocks += [{"type": "tool_result", "tool_use_id": other, "content": "Not done yet."} for other in others]
        else:
            blocks = content
        self.messages.append({"role": "user", "content": blocks})
        reply = self.client.messages.create(
            **self.fixed, messages=self.messages, cache_control={"type": "ephemeral"},
            tool_choice={"type": "auto", "disable_parallel_tool_use": True} if act else {"type": "none"})
        if reply.stop_reason == "refusal":
            raise Declined(str(getattr(reply.stop_details, "category", None)))
        self.messages.append({"role": "assistant", "content": reply.content})
        calls = [{"name": b.name, **b.input} for b in reply.content if b.type == "tool_use"] if reply.stop_reason == "tool_use" else []
        self.pending = [b.id for b in reply.content if b.type == "tool_use"]
        _, new, write, read, out = MODELS["sonnet"]
        u = reply.usage
        dollars = (u.input_tokens * new + (u.cache_creation_input_tokens or 0) * write
                   + (u.cache_read_input_tokens or 0) * read + u.output_tokens * out) / 1e6
        return "\n".join(b.text for b in reply.content if b.type == "text"), calls, dollars


class Luna:
    def __init__(self, system: str, tools: list[dict], effort: str):
        self.client, self.items, self.pending = openai.OpenAI(max_retries=5), [], None
        self.fixed = {"model": MODELS["luna"][0], "instructions": system, "reasoning": {"effort": effort}, "store": False,
                      "include": ["reasoning.encrypted_content"], "parallel_tool_calls": False, "max_output_tokens": 6000,
                      "prompt_cache_key": uuid.uuid4().hex,
                      "tools": [{"type": "function", "name": t["name"], "description": t["description"],
                                 "parameters": t["schema"], "strict": True} for t in tools]}

    def turn(self, text: str, picture: bytes | None = None, act: bool = True) -> tuple[str, list[dict], float]:
        content = []
        if picture:
            data = base64.standard_b64encode(picture).decode()
            content.append({"type": "input_image", "image_url": f"data:image/jpeg;base64,{data}", "detail": "high"})
        if text:
            content.append({"type": "input_text", "text": text})
        if self.pending:
            first, *others = self.pending
            self.items.append({"type": "function_call_output", "call_id": first, "output": content})
            self.items += [{"type": "function_call_output", "call_id": other, "output": "Not done yet."} for other in others]
        else:
            self.items.append({"role": "user", "content": content})
        reply = self.client.responses.create(**self.fixed, input=self.items, tool_choice="auto" if act else "none")
        self.items += [item.model_dump(exclude_none=True) for item in reply.output]
        found = [item for item in reply.output if item.type == "function_call"]
        self.pending = [item.call_id for item in found]
        _, new, _, read, out = MODELS["luna"]
        cached = reply.usage.input_tokens_details.cached_tokens or 0
        dollars = ((reply.usage.input_tokens - cached) * new + cached * read + reply.usage.output_tokens * out) / 1e6
        return reply.output_text, [{"name": item.name, **json.loads(item.arguments)} for item in found], dollars


PEOPLE = {"sonnet": Sonnet, "luna": Luna}


class LentPhone:
    """A phone from phone_desk.py."""

    def __init__(self, address: str, key: str):
        self.address, self.key = address.rstrip("/"), key

    def post(self, path: str, body: dict) -> tuple[bytes, str]:
        request = urllib.request.Request(self.address + path, json.dumps(body).encode(), {
            "X-Desk-Key": self.key, "Content-Type": "application/json", "User-Agent": "player-tests"})
        try:
            with urllib.request.urlopen(request, timeout=240) as answer:
                return answer.read(), answer.headers.get("X-Desk-Note", "")
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError) as error:
            raise ConnectionError(f"The phone did not answer: {error}") from error

    def start(self) -> bytes:
        # Starting over changes nothing for anyone, so a phone that got stuck between visits gets more tries.
        for wait in (20, 60):
            try:
                return self.post("/fresh", {})[0]
            except ConnectionError:
                time.sleep(wait)
        return self.post("/fresh", {})[0]

    def do(self, call: dict) -> tuple[bytes, str]:
        return self.post("/act", call)

    def close(self) -> None:
        pass  # The next person uses the same phone.


class WebPage:
    """A page in a phone-sized browser, for the website and for the chat app."""

    def __init__(self, address: str, own: bool = False):
        from playwright.sync_api import sync_playwright
        self.address, self.own = address, own
        self.driver = sync_playwright().start()
        self.browser = self.driver.chromium.launch(channel="chrome", headless=True)

    def start(self) -> bytes:
        context = self.browser.new_context(viewport={"width": 402, "height": 874}, device_scale_factor=3, is_mobile=True, has_touch=True, service_workers="block")
        # Visitors follow links to real pages. They may read there, but a made-up person never sends a real form.
        context.route("**/*", lambda route: route.continue_() if self.may_send(route.request) else route.abort())
        context.on("page", self.show)
        self.page = context.new_page()
        self.page.goto(self.address)
        return self.picture()

    def may_send(self, request) -> bool:
        return request.method in ("GET", "HEAD") or (self.own and request.url.startswith(self.address))

    def show(self, page) -> None:
        """A link may open its own tab, which a phone brings to the front."""
        self.page = page

    def picture(self) -> bytes:
        self.page.wait_for_timeout(700)
        self.page.wait_for_function("!window.busy", timeout=420_000)
        self.page.wait_for_timeout(300)
        return self.page.screenshot(type="jpeg", quality=75)

    def do(self, call: dict) -> tuple[bytes, str]:
        x, y = 402 * call.get("x", 0), 874 * call.get("y", 0)
        if call["kind"] in ("tap", "hold"):
            self.page.touchscreen.tap(x, y)
        elif call["kind"] == "swipe":
            self.page.mouse.move(x, y)
            self.page.mouse.wheel(x - 402 * call["toX"], y - 874 * call["toY"])
        elif call["kind"] == "type":
            self.page.keyboard.type(call["text"])
        elif call["kind"] == "home":
            self.page.goto(self.address)
        elif call["kind"] == "wait":
            self.page.wait_for_timeout(1000 * min(call["seconds"], 10))
        return self.picture(), ""

    def close(self) -> None:
        self.browser.close()
        self.driver.stop()


class Window:
    """The typed companion as its Windows shortcuts open it, in a folder that nobody has used before."""

    def __init__(self, planner: Path, options: list[str]):
        self.home = Path(tempfile.mkdtemp(prefix="petit-planet-"))
        self.running = subprocess.Popen(
            [planner.absolute(), *options, "--interactive"], cwd=self.home, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, env={"PATH": os.environ["PATH"], "HOME": str(self.home), "PYTHONUNBUFFERED": "1",
                                           "PYTHONIOENCODING": "utf-8", "PETIT_STATE_DIR": str(self.home / "Player")})

    def read(self) -> str:
        """Everything up to the next pause at a prompt. A lookup may take a while before it."""
        shown, limit = b"", time.monotonic() + 90
        while time.monotonic() < limit:
            if select.select([self.running.stdout], [], [], 1.0)[0]:
                if not (part := os.read(self.running.stdout.fileno(), 65536)):
                    break
                shown += part
            elif shown and not shown.endswith(b"\n"):
                break
        return shown.decode(errors="replace")

    def write(self, line: str) -> str:
        self.running.stdin.write(line.replace("\n", " ").encode() + b"\n")
        self.running.stdin.flush()
        return self.read()

    @property
    def closed(self) -> bool:
        return self.running.poll() is not None

    def close(self) -> None:
        self.running.kill()
        self.running.wait(20)
        shutil.rmtree(self.home)


def shrink(picture: bytes) -> tuple[bytes, int]:
    image = Image.open(io.BytesIO(picture)).convert("RGB")
    height = round(image.height * SHOWN_WIDTH / image.width)
    small = io.BytesIO()
    image.resize((SHOWN_WIDTH, height), Image.Resampling.LANCZOS).save(small, "JPEG", quality=85)
    return small.getvalue(), height


class Visit:
    def __init__(self, scenario: dict, model: str, folder: Path, purse: Purse, effort: str, steps: int):
        self.scenario, self.model, self.purse, self.limit = scenario, model, purse, steps
        self.name = f"{scenario['id']}-{model}-{uuid.uuid4().hex[:6]}"
        self.folder = folder / self.name
        self.folder.mkdir(parents=True)
        self.dollars = 0.0
        self.taken = 0
        self.ended = "ran out of time"
        self.last_words = ""
        place, tools = {
            "chat": ("You're at your computer, in a chat app where an AI assistant answers what you write.", CHAT),
            "window": ("You're at your computer. A window with text is open, and you can type a line into it.", KEYBOARD),
        }.get(scenario["place"], ("You're holding your iPhone. You see its screen, and you use it with your fingers.", HANDS))
        # Who and what, as a person would know it. Nothing about the product may be added here.
        # Without a date, a model may believe that the player's pages come from the future.
        today = f"Today is {datetime.now().astimezone():%A, %-d %B %Y}."
        self.person = PEOPLE[model](f"{BE}\n\n{scenario['who']}\n\n{today} {place} You don't have any passwords with you, so you don't sign in anywhere.",
                                    tools, effort)

    def ask(self, text: str, picture: bytes | None = None, act: bool = True) -> tuple[str, list[dict]]:
        self.purse.check()
        said, calls, dollars = self.person.turn(text, picture, act)
        self.dollars += self.purse.pay(self.name, self.model, dollars)
        return said, calls

    def note(self, **entry) -> None:
        with (self.folder / "visit.jsonl").open("a", encoding="utf-8") as record:
            record.write(json.dumps(entry, ensure_ascii=False) + "\n")

    def next_call(self, said: str, calls: list[dict]) -> dict | None:
        """People sometimes only talk. Let them, once, and then show the same thing again."""
        if not calls:
            self.note(said=said)
            said, calls = self.ask("(You're still looking at the same thing.)")
        return calls[0] if calls else None

    def on_screen(self, screen, check=lambda: None) -> None:
        picture = screen.start()
        opening = self.scenario["situation"] + "\n\nPut the phone away when you're done, or when you've had enough."
        text = opening
        while True:
            (self.folder / f"{self.taken:03}.jpg").write_bytes(picture)
            small, height = shrink(picture)
            call = self.next_call(*self.ask(text, small))
            if call is None:
                self.ended = "stopped talking"
                return
            self.note(step=self.taken, **call)
            if call["name"] == "put_away":
                self.ended = "put it away"
                return
            if self.taken >= self.limit:
                return
            action = {"kind": call["name"]}
            for here, there, size in (("x", "x", SHOWN_WIDTH), ("y", "y", height), ("to_x", "toX", SHOWN_WIDTH), ("to_y", "toY", height)):
                if here in call:
                    action[there] = min(max(call[here] / size, 0.001), 0.999)
            action |= {key: call[key] for key in ("text", "seconds") if key in call}
            picture, trouble = screen.do(action)
            check()
            text = "Nothing is open to type into." if trouble == "no keyboard" else ""
            self.taken += 1

    def in_chat(self, assistant) -> None:
        text = self.scenario["situation"] + "\n\nClose the chat when you're done, or when you've had enough."
        while True:
            call = self.next_call(*self.ask(text))
            if call is None:
                self.ended = "stopped talking"
                return
            self.note(step=self.taken, **call)
            if call["name"] == "put_away":
                self.ended = "put it away"
                return
            if self.taken >= self.limit:
                return
            answer, dollars, used = assistant.answer(call["text"])
            self.dollars += self.purse.pay(self.name, "assistant", dollars)
            self.note(step=self.taken, assistant=answer, used=used)
            text = f"The assistant wrote back:\n\n{answer}"
            self.taken += 1

    def in_window(self, window: Window) -> None:
        shown = window.read()
        text = self.scenario["situation"] + "\n\nClose the window when you're done, or when you've had enough."
        while True:
            self.note(step=self.taken, window=shown)
            call = self.next_call(*self.ask(f"{text}\n\nThe window shows:\n\n{shown}".strip()))
            if call is None:
                self.ended = "stopped talking"
                return
            self.note(step=self.taken, **call)
            if call["name"] == "put_away":
                self.ended = "put it away"
                return
            if self.taken >= self.limit:
                return
            shown, text = window.write(call["text"]), ""
            self.taken += 1
            if window.closed:
                self.note(step=self.taken, window=shown)
                self.ended, self.last_words = "the window closed", shown.strip()
                return

    def in_chat_app(self, assistant) -> None:
        """The same assistant as in a plain chat, seen on a phone together with its cards."""
        def answer(text: str) -> list[dict]:
            said, dollars, used = assistant.answer(text)
            self.dollars += self.purse.pay(self.name, "assistant", dollars)
            self.note(step=self.taken, me=text, assistant=said, used=used)
            return assistant.parts()

        def check() -> None:
            if app.failure:
                raise app.failure

        app = ChatApp(assistant.server, answer, self.folder / "saved")
        try:
            screen = WebPage(app.open(), own=True)
            try:
                self.on_screen(screen, check)
            finally:
                screen.close()
        finally:
            app.close()

    def afterwards(self) -> None:
        """The letter comes first. Questions with a known answer come last, so that they cannot steer it."""
        opening = {"ran out of time": "You have to go now; no more time for this.\n\n",
                   "the window closed": (f"The window showed:\n\n{self.last_words}\n\nThen it closed.\n\n" if self.last_words
                                         else "The window has closed.\n\n")}.get(self.ended, "")
        letter, _ = self.ask(opening + LETTER, act=False)
        (self.folder / "letter.md").write_text(letter + "\n", encoding="utf-8")
        answers = {}
        for question in self.scenario.get("ask_after", []):
            answers[question], _ = self.ask(question + " (One or two sentences. If you don't know, say so.)", act=False)
        result = {"visit": self.name, "scenario": self.scenario["id"], "model": self.model, "ended": self.ended, "steps": self.taken,
                  "dollars": round(self.dollars, 4), "answers": answers, "expected": self.scenario.get("expected")}
        (self.folder / "result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(json.dumps(result, ensure_ascii=False), flush=True)


class Assistant:
    """An ordinary assistant with the private server connected, as a player would have it."""

    def __init__(self, folder: Path, server: Path, planet: Path, purse: Purse, cards: bool):
        self.purse, self.session, self.started = purse, str(uuid.uuid4()), False
        self.folder, self.turns = folder, 0
        # Answers can name a file, so its folder must not say that this is a test.
        self.home = Path(tempfile.mkdtemp(prefix="petit-planet-"))
        self.empty = self.home / "chat"
        self.empty.mkdir()
        shutil.copytree(planet, self.home / "planet")
        self.config = self.home / "mcp.json"
        # One server for the whole conversation: a finished book waits in its memory until the card's button collects it.
        with socket.socket() as free:
            free.bind(("127.0.0.1", 0))
            port = free.getsockname()[1]
        self.server = f"http://127.0.0.1:{port}/mcp"
        with (folder / "server.log").open("w") as log:
            self.running = subprocess.Popen(
                [server.absolute().with_name("python"), Path(__file__).with_name("chat_server.py"), str(port),
                 *([] if cards else [str(self.home / "planet" / "books")])], cwd=self.empty,
                env={"PATH": os.environ["PATH"], "PETIT_STATE_DIR": str(self.home / "planet")}, stdout=log, stderr=log)
        limit = time.monotonic() + 60
        while True:
            try:
                socket.create_connection(("127.0.0.1", port), 1).close()
                break
            except OSError:
                if self.running.poll() is not None or time.monotonic() > limit:
                    self.running.kill()
                    raise SystemExit(f"The server did not start. See {folder / 'server.log'}.") from None
                time.sleep(0.2)
        self.config.write_text(json.dumps({"mcpServers": {"petit-planet": {"type": "http", "url": self.server}}}), encoding="utf-8")

    def answer(self, message: str) -> tuple[str, float, list[str]]:
        self.purse.check()
        which = ["--resume", self.session] if self.started else ["--session-id", self.session]
        self.started = True
        done = subprocess.run(
            ["claude", "-p", *which, "--model", MODELS["sonnet"][0], "--effort", "medium", "--setting-sources", "",
             "--strict-mcp-config", "--mcp-config", str(self.config), "--allowedTools", "mcp__petit-planet",
             "--disallowedTools", "Bash,Read,Write,Edit,Glob,Grep,WebFetch,WebSearch,Agent,Task",
             "--output-format", "stream-json", "--verbose", "--system-prompt",
             "You are a helpful assistant in a chat app. The person you are talking to connected the Petit Planet server. Answer in chat.",
             message], cwd=self.empty, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=400)
        # Tool answers stay with the visit: they show whether a wrong sentence came from the product.
        self.turns += 1
        (self.folder / f"assistant-{self.turns}.jsonl").write_text(done.stdout, encoding="utf-8")
        used, text, dollars = [], "(The assistant didn't answer.)", 0.0
        for line in done.stdout.splitlines():
            event = json.loads(line)
            if event["type"] == "assistant":
                used += [b["name"].removeprefix("mcp__petit-planet__") for b in event["message"]["content"] if b["type"] == "tool_use"]
            elif event["type"] == "result":
                text, dollars = event.get("result") or text, event.get("total_cost_usd", 0.0)
        return text, dollars, used

    def parts(self) -> list[dict]:
        """The last answer with its tool calls, for an app that shows cards."""
        return answer_parts((self.folder / f"assistant-{self.turns}.jsonl").read_text(encoding="utf-8"))

    def close(self) -> None:
        self.running.terminate()
        self.running.wait(20)
        shutil.copytree(self.home / "planet", self.folder / "planet")
        shutil.rmtree(self.home)


def main() -> None:
    options = argparse.ArgumentParser(description=__doc__)
    options.add_argument("scenarios", type=Path)
    options.add_argument("--only", help="Scenario ids separated by commas")
    options.add_argument("--models", default="luna,sonnet")
    options.add_argument("--times", type=int, default=1, help="Different people per scenario and model")
    options.add_argument("--out", type=Path, required=True)
    options.add_argument("--ledger", type=Path, required=True)
    options.add_argument("--limit", type=float, required=True, help="Dollars for everything in the ledger")
    options.add_argument("--steps", type=int, default=60)
    options.add_argument("--effort", default="low")
    options.add_argument("--phone", help="Address from desk.json. The key comes from PLAYER_DESK_KEY.")
    options.add_argument("--page", help="Address of a web page")
    options.add_argument("--server", type=Path, help="The petit-mcp command for chats and the typed companion")
    options.add_argument("--planets", type=Path, help="Folder with the synthetic planets that chats start from")
    chosen = options.parse_args()
    purse = Purse(chosen.ledger, chosen.limit)
    wanted = set(chosen.only.split(",")) if chosen.only else None
    scenarios = [s for s in json.loads(chosen.scenarios.read_text(encoding="utf-8")) if wanted is None or s["id"] in wanted]
    if wanted and (missing := wanted - {s["id"] for s in scenarios}):
        sys.exit(f"Unknown scenarios: {', '.join(sorted(missing))}")
    failed = False
    for _ in range(chosen.times):
        for scenario in scenarios:
            for model in chosen.models.split(","):
                visit = Visit(scenario, model, chosen.out, purse, chosen.effort, chosen.steps)
                try:
                    if scenario["place"] in ("chat", "chat app"):
                        assistant = Assistant(visit.folder, chosen.server, chosen.planets / scenario["planet"], purse,
                                              cards=scenario["place"] == "chat app")
                        try:
                            (visit.in_chat if scenario["place"] == "chat" else visit.in_chat_app)(assistant)
                        finally:
                            assistant.close()
                    elif scenario["place"] == "window":
                        window = Window(chosen.server.with_name("petit-plan"), scenario["options"])
                        try:
                            visit.in_window(window)
                        finally:
                            window.close()
                    else:
                        screen = LentPhone(chosen.phone, os.environ["PLAYER_DESK_KEY"]) if scenario["place"] == "phone" else WebPage(chosen.page)
                        try:
                            visit.on_screen(screen)
                        finally:
                            screen.close()
                    visit.afterwards()
                except SpentUp as error:
                    sys.exit(str(error))
                except (ConnectionError, Declined, anthropic.APIError, openai.APIError, subprocess.SubprocessError, BrokenPipeError) as error:
                    # A broken test is not a finding about the product.
                    failed = True
                    visit.note(broken=f"{type(error).__name__}: {error}"[:500])
                    print(json.dumps({"visit": visit.name, "broken": type(error).__name__, "why": str(error)[:300]}), flush=True)
    print(f"Spent ${purse.spent():.2f} of ${purse.limit:.2f}.")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
