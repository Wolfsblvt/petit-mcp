# Petit Planet MCP

> [!WARNING]
> **EARLY DEVELOPMENT — NO PUBLIC PLAYER SIGN-UP OR APP STORE RELEASE YET.**
> The project is taking shape in public. Account coverage and client compatibility are still being tested. Please keep player IDs, screenshots with identifying details, and login material out of public issues.

![Development stage: pre-alpha](https://img.shields.io/badge/stage-pre--alpha-da692b) [![Test player companion](https://github.com/Wolfsblvt/petit-mcp/actions/workflows/test.yml/badge.svg)](https://github.com/Wolfsblvt/petit-mcp/actions/workflows/test.yml)

**What should I do first when I land on my planet?** Petit Planet MCP is an unofficial companion that aims to help your assistant answer that with your own planet, your plans, and the opportunities available today. A harvest to sell and a collection you want to finish deserve different answers.

Try a personal play plan on your computer, or [open the iPhone journal in Xcode](#try-the-iphone-journal-in-xcode) to plan a visit, look up a recipe or explore a sample planet offline.

## Try a short play session

On Windows x64, the portable build includes **Connect Petit Planet.cmd** and **My Play Plan.cmd**. Connect once, then open My Play Plan to see a suggested first move, why it matters, and when its supporting data was observed. The development build is available from source. [Windows build and player setup](docs/DEVELOPMENT.md#portable-windows-build).

With [uv](https://docs.astral.sh/uv/) and Python 3.12+ installed, you can get a personal plan from the terminal before connecting a game account or an assistant.

```sh
git clone https://github.com/Wolfsblvt/petit-mcp.git
cd petit-mcp
uv sync --locked
uv run --locked petit-plan goal set garden "Plan my garden" --estimate 10 --priority 5
uv run --locked petit-plan --minutes 15
```

The plan puts your garden first and leaves five minutes free. Replace the example with your own activity. Use `petit-plan goal finish garden` through the same `uv run --locked` command when you finish. [Local goals and player folders](docs/DEVELOPMENT.md#your-first-play-plan).

To use the same journal with an assistant, add this configuration in a client that supports MCP stdio servers. Replace the directory with the absolute path to your checkout.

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

Ask **“Remember that planning my garden is a high-priority ten-minute goal. I have fifteen minutes. What should I do first?”** The assistant can save the goal, recommend it and recover it after a restart. Ask it to look up a crop or recipe to see reference data from [Miracle Parade](https://miracleparade.com).

If you already use Docker, you can build the server from source and keep your player journal in a named volume. [Local Docker setup](docs/DEVELOPMENT.md#run-the-local-mcp-server-in-a-container).

| What you can ask | Where the answer comes from |
| --- | --- |
| What fits the time I have? | Your saved goals, priorities and time estimates |
| What is this crop used for? | Community catalogue entries and related recipes |
| What should I gather to cook three of these? | A recipe shopping list with quantities, grades and ingredient alternatives from the community catalogue |
| I already have some ingredients. What am I short of? | Your dated bag counts for this planet, allocated across alternatives once per stack |
| Which of these gifts should I bring a Neighbor? | The named Neighbor's catalogue preferences matched to the items you offer |
| Is a resident’s birthday coming up? | Named residents on your dated Planet Card matched locally to catalogue birthdays and gifts |
| What would this harvest earn at these two prices? | Your supplied quantities and bids |
| What did my shop show? | A dated observation from the optional Starmigo connector |
| Where could I sell this harvest? | Your home bid compared with matching non-stale listings returned by the Greenmarket Board |
| Is any crop at the price I’m waiting for? | Your saved price targets checked against current-period shop and board observations |
| How has my planet progressed? | Your first-party Planet Card profile and Omnidex observations. Aggregate totals have no item-level ownership information. |
| What's changed since I last played? | Your planet counters, home crop bids, seeds and goods, each compared with its own earlier reading |

[Connect a local source and run the checks](docs/DEVELOPMENT.md). See [source coverage](docs/source-coverage.md) for what each answer can tell you. The longer-term destination includes a hosted service for players who want to connect without running a server. [Read the product direction](docs/VISION.md).

If you operate a community development installation, players can share a saved Planet Card directly from their own computer and use it in their workspace. [Community setup and collector guide](docs/community-origin.md).

Petit Planet and its game content belong to their respective owners. This independent project has no affiliation with HoYoverse.

## Try the iPhone journal in Xcode

Run `products/ios/PlanetJournal.xcodeproj` in Xcode. Open **Home crop bids → Explore a sample shop** and enter eight units. The sample wheat earns 136 Dough at home or 168 at Sample Garden. Open a readings file from your own shop and crop board to compare the bids from that visit.

Open **Neighbor gift guide** before signing in to look up a Neighbor’s birthday and gift preferences. On-device chat can look them up, too.

Open **Recipe guide**, search for a dish and tap **Add cooking goal**. In **My play plan**, give it a ten-minute estimate and set **Time available** to fifteen minutes. The plan leaves five minutes free. Recipe searches use Miracle Parade. The dish’s saved ingredients, options and cooking station stay available offline.

Choose **Explore a sample planet → Ask about this planet → What should I do next?** The sample has seven of eight dishes, so the journal suggests opening Dishes in the Omnidex and shows the dated reading behind its answer. Open **View Omnidex progress** to switch between the category closest to finishing and the least explored. Each saved planet remembers its own focus and play plan.

On a compatible iPhone with Apple Intelligence ready, **Chat on this device** lets the model ask the same local tools about the planet you opened. The simulator tests cover the chat screen and model availability. A first conversation on physical hardware and direct HoYoLAB sign-in are still being tested. [Run the iPhone app](docs/DEVELOPMENT.md#native-game-operations) · [Native companion design](docs/ios-companion.md)

<a href="docs/images/iphone-sample-planet.png"><img src="docs/images/iphone-sample-planet.png" width="270" alt="iPhone simulator showing the sample planet’s Dishes recommendation, changes since its previous reading and its dated sources"></a>

## License

The project's original code is licensed under [AGPL-3.0-or-later](LICENSE), preserving access to modified source for people who use the software over a network.
