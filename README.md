# Dear Little Planet

> [!WARNING]
> **EARLY DEVELOPMENT — NO PUBLIC PLAYER SIGN-UP OR APP STORE RELEASE YET.**
> The project is taking shape in public. Account coverage and client compatibility are still being tested. Please keep player IDs, screenshots with identifying details, and login material out of public issues.

![Development stage: pre-alpha](https://img.shields.io/badge/stage-pre--alpha-da692b) [![Test player companion](https://github.com/Wolfsblvt/petit-mcp/actions/workflows/test.yml/badge.svg)](https://github.com/Wolfsblvt/petit-mcp/actions/workflows/test.yml)

**“I have 15 minutes on my planet. What should I do first?”**

Water the orchard. You gave it top priority and estimated ten minutes. The cake needs eight, so save it for later. If you have time on the way back, your fishing note says to try the pond near home.

Dear Little Planet is an independent, open-source companion for Petit Planet. It builds answers like this from your goals, notes and dated game readings. Explore a sample planet in the native iPhone and iPad app, or connect an assistant through **Petit Planet MCP**.

**[Try a short play session](#try-a-short-play-session)** · [Try Dear Little Planet in Xcode](#try-dear-little-planet-in-xcode) · [Connect an assistant](#connect-an-assistant)

<p align="center">
  <a href="docs/private-origin.md#read-a-play-plan"><img src="docs/images/assistant-play-plan.png" width="300" alt="The play card puts watering first, leaves five minutes free and shows the fishing note."></a>
  <a href="docs/images/iphone-first-visit.png"><img src="docs/images/iphone-first-visit.png" width="223" alt="The first screen of the app: a small planet at night with a cottage, and the choice between Find my planet, Sample planet and Write a page."></a>
</p>
<p align="center"><em>An assistant card with sample data, and the app’s first screen on an iPhone simulator.</em></p>

## Try a short play session

You can start without a game account or an assistant. On Windows x64, [build the portable folder](docs/DEVELOPMENT.md#portable-windows-build) and open **Try a Sample Planet.cmd**. Use **My Play Plan.cmd** for goals you want to keep and **Connect Petit Planet.cmd** for your own planet and shop readings.

Or start from source with Git, [uv](https://docs.astral.sh/uv/) and Python 3.12+.

```sh
git clone https://github.com/Wolfsblvt/petit-mcp.git
cd petit-mcp
uv sync --locked
uv run --locked petit-plan --sample --interactive
```

The sample starts with the orchard and cake from the example. Closing it discards your changes.

1. Watering comes first, with five minutes left. Type `skip` to try baking instead. Now you have seven minutes left and both goals are still open.
2. Type `back 1` to bring watering back, then `18` to see both goals fit.
3. Type `changes` to find out who joined the planet. Type `round` to plan a visit.

Ready to keep a goal? Run `uv run --locked petit-plan --interactive` and type `add` to save it in your [local player folder](docs/DEVELOPMENT.md#your-first-play-plan).

## Try Dear Little Planet in Xcode

<img align="right" width="72" height="72" src="brand/bundle/planet-journal/assets/icon-application/universal.svg" alt="Dear Little Planet app icon with a smiling sprout above an open book">

**Dear Little Planet** runs on the device without a companion server. It speaks English and German and can show game names [in the language you play in](docs/planet-journal/README.md#start-here). On a Mac, open `products/ios/PlanetJournal.xcodeproj`, choose the **PlanetJournal** scheme and run it on an iPhone or iPad simulator. Try these offline examples.

- **Explore a sample planet** shows seven of eight dishes recorded. Tap **Discover a dish → Ingredient → Wheat** and add **Sample Garden Loaf** to your wanted list. The count alone can’t tell you which dish is missing.
- From that planet, open **Recipe guide for this planet → Try a sample cooking goal**. Count ten Wheat and tap **Price the remaining harvest**. Four go into the Sample Garden Loaf and the remaining six would earn 126 Dough at Sample Garden.
- From the main screen, open **Home crop bids → Explore a sample shop** and enter eight units. Compare 136 Dough at home with 168 at Sample Garden.
- To keep a picture of your own, open **Add screenshots**. A scene can become a journal page, or you can keep a quest screenshot beside your next steps. [Add a game screenshot](docs/planet-journal/README.md#add-a-game-screenshot)

**Chat on this device** needs a compatible iPhone with Apple Intelligence ready. Live sign-in and model conversations still need verification on a physical phone.

**[Dear Little Planet player guide](docs/planet-journal/README.md)** · [Build and test](docs/DEVELOPMENT.md#native-game-operations) · [Native companion design](docs/ios-companion.md) · [Identity and voice](docs/BRANDING.md)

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

To practice first, append `"--sample"` after `"petit-mcp"` in the arguments. Restart the server and ask **“I have 15 minutes. What should I do first? What if I bake first instead?”** The sample has two goals, fictional buyers and a new Neighbor. Your practice edits disappear when the server stops. Remove `"--sample"` and restart to use your own journal.

Ask about a crop or recipe to look up reference data from [Miracle Parade](https://miracleparade.com).

In **Codex**, add the local server directly or connect to your hosted MCP URL. **ChatGPT web** uses a private plugin in an eligible workspace. Mobile tool availability still needs a live check. [Connect and verify your first reading](docs/private-origin.md#connect-your-assistant) · [Preview the interactive play card](docs/private-origin.md#read-a-play-plan)

| What you can ask | Where the answer comes from |
| --- | --- |
| What changed since I last played? | Planet counters, crop bids, seeds and goods, each compared with its own previous reading |
| What can I catch tonight, and what leaves when winter ends? | Published seasons, hours, weather and places, minus the catches you recorded |
| How do I earn the most Dough in 20 minutes? | Your counted bag and saved bids, plus published prices |
| Which lanterns and chairs would suit a cozy corner? | The furniture catalogue's colors, styles, sizes and prices |
| Which collection could I finish soon? | Omnidex category counts and your own notes about individual discoveries |
| Where could I gather ingredients for one more batch? | Your dated bag counts, recipe alternatives and known gathering locations |
| Whose birthday is next and what should I bring? | Residents on your Planet Card matched to catalogue birthdays and gift preferences |
| How little wheat can I sell to afford these seeds? | Your order, Dough budget, available harvest and matching home and Greenmarket bids |

Check the price and availability in the game before trading. [Source coverage](docs/source-coverage.md) explains how fresh each answer can be and what the game reveals.

[Run locally or in Docker](docs/DEVELOPMENT.md) · [Set up a community server](docs/community-origin.md) · [Build the website preview](website/README.md) · [Read the product vision](docs/VISION.md)

Petit Planet and its game content belong to their respective owners. This independent project has no affiliation with HoYoverse.

## License

The project's original code is licensed under [AGPL-3.0-or-later](LICENSE), preserving access to modified source for people who use the software over a network.
