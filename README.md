# Petit Planet MCP

> [!WARNING]
> **EARLY DEVELOPMENT — NO PUBLIC PLAYER SIGN-UP OR APP STORE RELEASE YET.**
> The project is taking shape in public. Account coverage and client compatibility are still being tested. Please keep player IDs, screenshots with identifying details, and login material out of public issues.

![Development stage: pre-alpha](https://img.shields.io/badge/stage-pre--alpha-da692b) [![Test player companion](https://github.com/Wolfsblvt/petit-mcp/actions/workflows/test.yml/badge.svg)](https://github.com/Wolfsblvt/petit-mcp/actions/workflows/test.yml)

**“I have 15 minutes on my planet. What should I do first?”**

Water the orchard. You gave it top priority and estimated ten minutes. The cake needs eight, so save it for later. If you have time on the way back, your fishing note says to try the pond near home.

Petit Planet MCP is an unofficial companion that builds answers like this from your goals, notes and dated game readings. Start with a local journal, use it with an assistant, or explore a sample planet in the standalone iPhone app.

**[Try a short play session](#try-a-short-play-session)** · [Try the iPhone journal in Xcode](#try-the-iphone-journal-in-xcode) · [Connect an assistant](#connect-an-assistant)

<p align="center">
  <a href="docs/private-origin.md#read-a-play-plan"><img src="docs/images/assistant-play-plan.png" width="300" alt="The play card puts watering first, leaves five minutes free and shows the fishing note."></a>
  <a href="docs/images/iphone-sample-planet.png"><img src="docs/images/iphone-sample-planet.png" width="223" alt="The sample planet shows seven of eight dishes recorded and offers Discover a dish below the dated reading."></a>
</p>
<p align="center"><em>Assistant card preview and iPhone simulator, both using sample data.</em></p>

## Try a short play session

You can start without a game account or an assistant. On Windows x64, [build the portable folder](docs/DEVELOPMENT.md#portable-windows-build), open **My Play Plan.cmd** and enter `15` for a fifteen-minute visit. Use **Connect Petit Planet.cmd** later to bring in planet and shop readings.

Or start from source with Git, [uv](https://docs.astral.sh/uv/) and Python 3.12+.

```sh
git clone https://github.com/Wolfsblvt/petit-mcp.git
cd petit-mcp
uv sync --locked
uv run --locked petit-plan --interactive --minutes 15
```

Try the two goals from the example in a fresh journal. These stay in your [local player folder](docs/DEVELOPMENT.md#your-first-play-plan).

1. Type `add`. Enter **Water the orchard**, `10` minutes and priority `5`. Press Enter to skip the note.
2. Type `add` again. Enter **Make a cake** and `8` minutes. Press Enter twice to accept the default priority and skip the note.
3. Watering comes first, with five minutes left. Type `skip` to try baking instead. Now you have seven minutes left and both goals are still open.
4. Type `back 1` to bring watering back, then `18` to see both goals fit.

## Try the iPhone journal in Xcode

<img align="right" width="72" height="72" src="brand/bundle/planet-journal/assets/icon-application/universal.svg" alt="Planet Journal app icon with a smiling sprout above an open book">

**Planet Journal** runs on the phone without a companion server. On a Mac, open `products/ios/PlanetJournal.xcodeproj`, choose the **PlanetJournal** scheme and run it on an iPhone simulator. Try these offline examples.

- **Explore a sample planet** shows seven of eight dishes recorded. Tap **Discover a dish → Ingredient → Wheat** and add **Sample Garden Loaf** to your wanted list. The count alone can’t tell you which dish is missing.
- From that planet, open **Recipe guide for this planet → Try a sample cooking goal**. Count ten Wheat and tap **Price the remaining harvest**. Four go into the Sample Garden Loaf and the remaining six would earn 126 Dough at Sample Garden.
- From the main screen, open **Home crop bids → Explore a sample shop** and enter eight units. Compare 136 Dough at home with 168 at Sample Garden.

**Chat on this device** needs a compatible iPhone with Apple Intelligence ready. Live sign-in and model conversations still need verification on a physical phone.

**[Planet Journal player guide](docs/planet-journal/README.md)** · [Build and test](docs/DEVELOPMENT.md#native-game-operations) · [Native companion design](docs/ios-companion.md)

## Connect an assistant

To use the terminal planner’s journal with an assistant, add this configuration in a client that supports MCP stdio servers. Replace the directory with the absolute path to your checkout. The iPhone app keeps its own journal.

```json
{
  "mcpServers": {
    "petit-planet": {
      "command": "uv",
      "args": ["--directory", "/absolute/path/to/petit-mcp", "run", "--locked", "petit-mcp"]
    }
  }
}
```

Try **“I have 15 minutes. What should I do first? What if I bake first instead?”** Ask about a crop or recipe to look up reference data from [Miracle Parade](https://miracleparade.com).

For **ChatGPT web or mobile**, the development route requires your own authenticated remote MCP server. In a compatible client, the play card lets you try different priorities, time budgets and harvest sales. [Preview the card and set up a private connection](docs/private-origin.md#read-a-play-plan).

| What you can ask | Where the answer comes from |
| --- | --- |
| What changed since I last played? | Planet counters, crop bids, seeds and goods, each compared with its own previous reading |
| Which collection could I finish soon? | Omnidex category counts and your own notes about individual discoveries |
| Where could I gather ingredients for one more batch? | Your dated bag counts, recipe alternatives and known gathering locations |
| Whose birthday is next and what should I bring? | Residents on your Planet Card matched to catalogue birthdays and gift preferences |
| How little wheat can I sell to afford these seeds? | Your order, Dough budget, available harvest and matching home and Greenmarket bids |

Check the price and availability in the game before trading. [Source coverage](docs/source-coverage.md) explains how fresh each answer can be and what the game reveals.

[Run locally or in Docker](docs/DEVELOPMENT.md) · [Set up a community server](docs/community-origin.md) · [Read the product vision](docs/VISION.md)

Petit Planet and its game content belong to their respective owners. This independent project has no affiliation with HoYoverse.

## License

The project's original code is licensed under [AGPL-3.0-or-later](LICENSE), preserving access to modified source for people who use the software over a network.
