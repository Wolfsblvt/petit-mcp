# Player tests

## Meaning

A player test lets a small AI model be a person who wants something, hands it the real product and records what happens. It finds places where people get stuck before real players do. It doesn't show that players like the app, and its results are never quoted as player feedback.

## One visit

The tester gets a person to be, a situation and one thing they want. Then they get the product as it is:

- **The app** runs on an iPhone simulator, freshly installed. The tester sees the screen and can tap, hold, swipe, type and go to the Home Screen.
- **A chat** is an ordinary assistant with the private server connected and an invented planet.
- **A chat app** shows the same assistant on a phone-sized screen, with our cards inside the conversation. The cards get only the permissions every chat app has to give them, so a button that depends on more fails here too.
- **The typed companion** is the text window behind the Windows shortcuts, in an unused folder. The tester types lines and reads what comes back.
- **The website** opens in a phone-sized browser. Visitors can follow links to other sites and read there, but nothing they fill in is ever sent.

Nobody explains the product. The tester doesn't see documentation, code, earlier visits or the reason for the test. If the app needs an introduction, it has to give one itself. People may give up, and that is a result.

Afterwards they write a message about how it went, in their own words. Only then come one or two plain questions, such as what a strawberry sells for. These have a known answer and show whether someone who felt successful was also right.

## From a visit to a change

A letter is a lead. Before anything changes, someone reads the recording and sorts what it shows:

| What it is | How it is established | What follows |
| --- | --- | --- |
| **Broken** | The recording shows a wrong fact, a dead end, lost words, a crash or an unreadable screen. One visit is enough once it can be repeated or seen in the code | Fix it |
| **Stuck** | At least two people miss the same thing in the same place, with both models among them | Fix the place. Keep what it does |
| **Taste** | Someone dislikes a color, a word, a feature or the amount of something | Goes on a list for the maintainer. Nothing changes because of it |
| **Test fault** | The tester left the role, tapped beside a clearly visible button or the setup failed | Repair the test. The visit doesn't count |

A tester's own explanation or suggested solution isn't evidence for either. The recording decides what happened. Whoever sorts it names the screen or message that shows it, so that anyone can check.

## Keeping AI from agreeing with itself

These rules matter more than the number of visits:

1. **No model scores another.** There is no rating, no automatic summary and no vote. Known answers are compared with the public game data or the saved planet.
2. **Testers are strangers.** Each visit starts without memory. A retest uses the same words as the first time and doesn't mention that something changed.
3. **The same build is tried more than once.** It stays frozen during a round. Two people already differ on an unchanged build. A change counts only when it does better than that difference.
4. **Some goals stay in reserve.** They are never read while choosing a fix. They run afterwards, to see whether the product got better or only better at the known goals.
5. **Some goals can't succeed.** A turnip has no price in this game. A tester who comes back with one shows a fault in the product or in the test.
6. **One change per place and round.** After two rounds on the same place, the maintainer looks at it before a third.
7. **Taste never adds up.** Ten models that want more color are still one opinion from similar training.

A finding that would remove or shrink something the app is meant to do goes to the maintainer.

## Running it

`tools/player_tests/scenarios.json` holds the people and goals. `play.py` runs visits, writes down every request's cost and stops at the given limit. It needs `ANTHROPIC_API_KEY` and `OPENAI_API_KEY` in its own environment only.

```bash
uv run tools/player_tests/play.py tools/player_tests/scenarios.json --only web-first \
  --page http://127.0.0.1:8791/ --out ../visits --ledger ../ledger.jsonl --limit 5
```

For chats and the chat app, pass `--server` with the path of `petit-mcp` and `--planets` with a folder of invented planets. The typed companion needs only `--server`. For the app, start the **Lend a phone to testers** workflow with the SHA-256 of a random key. Its `desk-…` artifact names the address. Pass that as `--phone`, with the key in `PLAYER_DESK_KEY`. Keys for the models never go to the runner.

Keep recordings and letters outside the repository. Use invented planets and words only: screens and chats go to both model providers.

Each visit leaves `visit.jsonl` with every action, the screens it saw, `letter.md` and `result.json`.

## Words for a question field

A visit shows whether one question found its answer. It says little about the hundred other ways to ask. For a field that has to understand people, `typed.py` collects those first: each person gets a situation from `situations.json`, never the words for it, and types one question.

```bash
uv run tools/player_tests/typed.py tools/player_tests/situations.json --out ../typed --ledger ../ledger.jsonl --limit 5
```

The answers land in two halves. `learn.jsonl` may be read while improving the field. `check.jsonl` comes from other people and is only counted, once the work is done. Whoever improves the field doesn't see it. If the first half does much better than the second, the field learned sentences instead of the language.

New people alone aren't enough. In the first round here, new people got the right answer for 227 of 240 questions about situations the field knew, and for 8 of 112 about situations it didn't. So add situations of your own before each count, and decide beforehand which answer is right for each. Count wrong answers apart from missing ones: a wrong answer sends people the wrong way, while a missing one can still offer a choice. Two rounds of changes are enough. After that, it's time to try the app itself.

## What it can't show

Models read small print, don't get tired and know a lot about apps. They miss what a real thumb, a noisy bus or a slow phone does. The simulator also has no camera, notifications from outside or on-device model. It also spends several seconds loading iOS before the app’s own code starts, so a dark first screen says nothing about the app. A quiet wave means that these goals worked for these testers.
