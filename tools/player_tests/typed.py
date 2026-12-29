# /// script
# requires-python = ">=3.12"
# dependencies = [
#     "anthropic==2.25.0", "markdown-it-py==4.0.0", "mcp==1.30.0", "openai==3.76.1", "pillow==13.0.0", "playwright==1.66.1",
#     "starlette==1.10.0", "uvicorn==0.56.0",
# ]
# ///
"""Collect what people would type into an empty question field, before deciding which words it understands.

Each person gets a situation, never the words for it. The answers land in two files. learn.jsonl may be read while
improving the field. check.jsonl is only counted, and only after the work is done.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path

import play

KEYBOARD = [play.tool("type", "Type on the open keyboard.", text="What you type")]


def ask(model: str, person: str, scene: str, effort: str) -> tuple[str, float]:
    said, calls, dollars = play.PEOPLE[model](play.BE + "\n\n" + person, KEYBOARD, effort).turn(scene)
    return (calls[0]["text"] if calls else said).strip(), dollars


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("situations", type=Path)
    parser.add_argument("--out", type=Path, required=True, help="A folder outside the repository")
    parser.add_argument("--ledger", type=Path, required=True)
    parser.add_argument("--limit", type=float, required=True, help="Dollars the whole ledger may reach")
    parser.add_argument("--models", default="sonnet,luna")
    parser.add_argument("--effort", default="low")
    args = parser.parse_args()

    plan = json.loads(args.situations.read_text(encoding="utf-8"))
    purse = play.Purse(args.ledger, args.limit)
    args.out.mkdir(parents=True, exist_ok=True)

    def one(half: str, language: str, situation: dict, model: str) -> tuple[str, dict | None]:
        words = plan["languages"][language]
        try:
            purse.check()
            typed, dollars = ask(model, words["people"][half], words["scene"].format(situation=situation[language]), args.effort)
        except (play.SpentUp, play.Declined) as reason:
            # One missing answer must not throw away the ones already paid for.
            print(f"no answer · {situation['id']} · {language} · {model} · {reason}")
            return half, None
        purse.pay(f"typed-{args.out.name}-{half}-{situation['id']}-{language}-{model}", model, dollars)
        return half, {"id": situation["id"], "language": language, "model": model, "typed": typed}

    jobs = [(half, language, situation, model) for half in ("learn", "check") for language in plan["languages"]
            for situation in plan["situations"] for model in args.models.split(",")]
    answers: dict[str, list[dict]] = {"learn": [], "check": []}
    with ThreadPoolExecutor(8) as pool:
        for half, answer in pool.map(lambda job: one(*job), jobs):
            if answer:
                answers[half].append(answer)
    for half, rows in answers.items():
        (args.out / f"{half}.jsonl").write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows), encoding="utf-8")
    print(", ".join(f"{len(rows)} in {half}.jsonl" for half, rows in answers.items()), f"· ${purse.spent():.2f} spent")


if __name__ == "__main__":
    main()
