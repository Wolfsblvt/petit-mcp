"""Compare the last roster with Miracle Parade's Bond table, using only reported Bond levels."""

import asyncio
from datetime import UTC, datetime
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, PastDatetime, StrictBool

from . import catalogue, farming, move_in, neighbor_reports, recipe_book, visits
from .collection import Name
from .ingredients import ItemCount

DESCRIPTION = ("Which of my neighbors should I raise friendship with first and what do I unlock? "
               "What do I get from Glenn next? Compare all residents or name one. "
               "Use progress for reported Bond levels, reward for a named outfit or recipe, "
               "or aim=neglected for visits. Show only the next Memo unless asked for later ones.")
Aim = Literal["quickest", "neglected"]
BFF = 8  # Miracle Parade's Bond Levels introduction sets the BFF threshold for both gifts.
LANGS = ",".join(catalogue.LANGUAGES)
SCALE = ("The Planet Card shows favor. We cannot confirm it uses the same scale as Bond. Check Bond in Starcove. "
         "next_favor reads the published favor ladder from the level on the card.")
GROWS = "Bond grows from chats, one gift a day and requests"
REFERENCE = "https://miracleparade.com/data/bond-levels"


class Report(BaseModel):
    """A reading for this answer only. Omit the date for a current report."""

    model_config = ConfigDict(extra="forbid")
    neighbor: Name
    bond_level: ItemCount
    observed_at: Annotated[AwareDatetime, PastDatetime] | None = None


Reports = Annotated[list[Report], Field(max_length=50)]


def aliases(value: dict | str) -> set[str]:
    labels = value.values() if isinstance(value, dict) else [value]
    return {catalogue.name_key(label) for label in labels if isinstance(label, str) and label.strip()}


def reward_names(value: dict | str) -> set[str]:
    # The table can prefix the dish with a localized "Secret Recipe:" label.
    names = aliases(value)
    return names | {name.partition(":")[2].strip() for name in names if ":" in name}


def saved_reports(entries: list[dict]) -> list[dict]:
    return [entry["report"] for entry in neighbor_reports.choose(entries, "snowfall")
            if entry["report"].get("bond_level") is not None]


def reading(keys: set[str], progress: list[Report], saved: list[dict], now: datetime) -> dict:
    supplied = [item for item in progress if catalogue.name_key(item.neighbor) in keys]
    if len(supplied) > 1:
        raise ValueError(f"Give one Bond level for {supplied[0].neighbor}.")
    if supplied and supplied[0].observed_at is None:
        return {"bond_level": supplied[0].bond_level, "bond_source": "Player report for this answer"}
    reports = [(item.observed_at, item.bond_level, "Player report for this answer") for item in supplied]
    for item in saved:
        if catalogue.name_key(item["neighbor"]) in keys and item.get("observed_at"):
            at = recipe_book.instant(item["observed_at"])
            if at <= now:
                reports.append((at, item["bond_level"], "Saved Snowfall report"))
    if not reports:
        return {"bond_level": None}
    latest = max(at for at, _, _ in reports)
    current = [(level, source) for at, level, source in reports if at == latest]
    if len({level for level, _ in current}) > 1:
        return {"bond_level": None, "bond_source": "Conflicting reports. Check Bond in game."}
    level, source = current[0]
    return {"bond_level": level, "bond_source": source, "bond_observed_at": latest.isoformat()}


def gift(row: dict, kind: str, language: str, owned: set[str], level: int | None, target: str) -> dict:
    items = row.get(kind)
    if not isinstance(items, list) or len(items) != 1 or not isinstance(items[0], dict):
        return {"status": "not_listed"}
    item = items[0]
    name = catalogue.localized(item.get("name"), language)
    ref = item.get("ref")
    if not name or not isinstance(ref, str):
        return {"status": "not_listed"}
    names = reward_names(item["name"])
    recorded = ref in owned or any(f"{kind}:{label}" in owned for label in names)
    result = {"name": name, "id": ref, "ownership": "owned" if recorded else "unknown",
              "bond_required": BFF, "levels_remaining": max(0, BFF - level) if level is not None else None}
    if target and (target == ref or any(target in label for label in names)):
        result["matches_reward"] = True
    return result


def requirements(rows: list[dict], level: int | None, language: str, later: bool) -> dict:
    if level is None:
        return {"next_step": "Check Bond in Starcove to identify the next requirement."}
    if level >= BFF:
        return {"next_step": "Check the BFF gifts in game."}
    steps = []
    for row in rows:
        number = row.get("level")
        if type(number) is not int or not level < number <= BFF or (not later and number != level + 1):
            continue
        if title := catalogue.localized(row.get("memo"), language):
            steps.append({"bond_level": number, "requirement": title,
                          "kind": "Starsea encounter" if number == 2 else "Bond Memo"})
    steps.sort(key=lambda step: step["bond_level"])
    result = {"next_requirement": next((step for step in steps if step["bond_level"] == level + 1), None)}
    if later:
        result["later_requirements"] = [step for step in steps if step["bond_level"] > level + 1]
    return result


def next_favor(level: int | None, ladder: dict[int, dict], perks: list[dict], staff: bool, language: str) -> dict:
    """What the published favor ladder and this Neighbor's own perks add after the level on the card."""
    if level is None or not ladder:
        return {}
    own = sorted(({"level": row["level"], "name": catalogue.localized(row.get("perk"), language),
                   "effect": catalogue.localized(row.get("effect"), language)}
                  for row in perks if type(row.get("level")) is int and row["level"] > level), key=lambda row: row["level"])
    step = ladder.get(level + 1)
    found = {"level": level + 1, "stage": catalogue.localized(step.get("stage"), language),
             "unlocks": catalogue.localized(step.get("unlocks"), language)} if step else {
                 "note": "The ladder lists no level after this one."}
    if own:
        found["own_perks"] = own
    if staff:
        found["check"] = "The ladder describes Neighbors in general. Planet staff may differ, so check this in game."
    return {"next_favor": found}


def suggest(rows: list[dict], aim: Aim, target: str) -> dict:
    """Rank documented gaps, keeping a check for missing progress distinct from a recommendation."""
    candidates = [row for row in rows if row.get("listed")]
    if target:
        matches = [(row, item) for row in candidates for item in row["rewards"].values() if item.get("matches_reward")]
        if not matches:
            return {"reason": "No matching reward listed here. Check the name or choose another aim."}
        if len(matches) > 1:
            return {"choices": [item["name"] for _, item in matches], "reason": "Which reward do you mean?"}
        row, item = matches[0]
        if item["ownership"] == "owned":
            return {"name": row["name"], "reason": f"You already recorded {item['name']}."}
        return {"name": row["name"], "reason": f"Look here for {item['name']}. Check Bond 8 and ownership in game."}
    if not candidates:
        if any("next_favor" in row for row in rows):
            return {"reason": "The Bond table lists nobody here. next_favor shows what the level on the card leads to."}
        return {"reason": "Check the roster and Bond in Starcove. No listed route to compare here."}
    if aim == "neglected":
        first = min(candidates, key=lambda row: recipe_book.instant(row["last_visit"]) if row["last_visit"]
                    else datetime.min.replace(tzinfo=UTC))
        reason = ("No saved visit for this Neighbor. Check when you last saw them." if not first["last_visit"]
                  else "Oldest last recorded visit among the listed Neighbors.")
        return {"name": first["name"], "reason": reason}
    eligible = [row for row in candidates if any(item.get("ownership") == "unknown" for item in row["rewards"].values())]
    if not eligible:
        return {"reason": "No outstanding listed reward to compare. Try a visit or check the game for more."}
    known = [row for row in eligible if row["bond_level"] is not None]
    if known:
        first = max(known, key=lambda row: row["bond_level"])
        gap = max(0, BFF - first["bond_level"])
        reason = (f"Fewest levels to BFF among reported Bonds with a reward to check. {gap} left to Bond 8."
                  if gap else "Already at the listed BFF level. Check the unconfirmed gifts in game.")
        return {"name": first["name"], "reason": reason}
    first = max(eligible, key=lambda row: row["favor_level"] if row["favor_level"] is not None else -1)
    return {"check_first": first["name"], "reason": "No reported Bond levels to compare. "
            + ("Highest displayed favor. " if first["favor_level"] is not None else "")
            + "Check Bond in Starcove before choosing the quickest reward."}


async def plan(roster: dict, language: str, neighbor: str | None, aim: Aim, reward: str | None,
               progress: list[Report] | None, later_memos: bool, *, reports: list[dict] = (),
               recipes: dict | None = None, discoveries: list[dict] = (), history: list[dict] = ()) -> dict:
    """Fetch only the three complete multilingual tables. All player joins happen here."""
    names, unnamed = visits.roster_names(roster) if "entries" in roster else ({}, 0)
    favor = visits.favor_levels(roster)
    answer = {"catalogue": "Miracle Parade", "reference_url": REFERENCE, "scale": SCALE, "aim": aim,
              "roster": {key: value for key, value in roster.items() if key != "entries"}, "unnamed_rows": unnamed}
    # Without a roster, compare the Neighbors the player gave a level for, or everyone the table lists gifts for.
    everyone = not names and not neighbor
    told = {catalogue.name_key(item.neighbor) for item in progress or []}
    people_source, bond_source, favor_source = await asyncio.gather(*(
        catalogue.fetch(path, langs=LANGS) for path in ("/neighbor", "/datasets/bond-levels", "/datasets/friendship")))
    people = people_source.get("data")
    table = bond_source.get("data")
    answer["sources"] = {name: {key: value for key, value in source.items() if key != "data"}
                         for name, source in (("neighbors", people_source), ("bond_levels", bond_source),
                                              ("favor_levels", favor_source))}
    if (people_source.get("status") != "ok" or bond_source.get("status") != "ok"
            or not isinstance(people, list) or not people or not isinstance(table, dict)
            or not isinstance(table.get("sections"), list)):
        return {**answer, "status": "reference_unavailable", "action": "Check the public tables again later."}
    memos = move_in.by_neighbor(table, "bond-memos")
    gifts = move_in.by_neighbor(table, "bff-gifts")
    friendship = favor_source.get("data")
    perks = move_in.by_neighbor(friendship, "perks")
    ladder = {row["level"]: row for row in farming.rows(friendship, "favor-levels") if type(row.get("level")) is int}
    if not memos and not gifts:
        return {**answer, "status": "reference_unavailable", "action": "No readable Bond rows. Check the table."}
    now = datetime.now(UTC)
    owned = {key for key, value in (recipes or {}).items() if recipe_book.state_of(value) == "discovered"}
    for entry in discoveries:
        if recipe_book.instant(entry["observed_at"]) <= now:
            owned.add(entry["entry_id"])
            if entry["entry_id"].startswith("local."):
                kind = "outfit" if entry["category"] == "clothing" else "recipe"
                owned.add(f"{kind}:{catalogue.name_key(entry['name'])}")
    saved = saved_reports(reports)
    target = catalogue.name_key(reward)
    rows = []
    used = set()
    for person in people:
        if not isinstance(person, dict) or not isinstance(key := person.get("id"), str) or not person.get("name"):
            continue
        keys = aliases(person.get("name")) | aliases(person.get("slug")) | {key}
        shown = [name for name in names if catalogue.name_key(name) in keys]
        if everyone:
            if not (keys & told if told else gifts[key]):
                continue
        elif (neighbor and catalogue.name_key(neighbor) not in keys) or (not neighbor and not shown):
            continue
        used.update(shown)
        row = {"name": catalogue.localized(person["name"], language), "id": key, "on_card": bool(shown),
               "favor_level": favor.get(shown[0]) if len(shown) == 1 else None,
               **reading(keys, progress or [], saved, now)}
        row.update(next_favor(row["favor_level"], ladder, perks[key], person.get("role") == "npc", language))
        if aim == "neglected":
            row["last_visit"] = max((item["visited_at"] for item in history if catalogue.name_key(item["name"]) in keys),
                                    key=recipe_book.instant, default=None)
        if not memos[key] and not gifts[key]:
            row["listed"] = False
            row["note"] = "No rows listed for this person in the Bond table."
            if "next_favor" not in row:
                row["note"] += " Check in game for unlocks."
        else:
            row["listed"] = True
            row.update(requirements(memos[key], row["bond_level"], language, later_memos))
            items = gifts[key][0] if len(gifts[key]) == 1 else {}
            row["rewards"] = {kind: gift(items, kind, language, owned, row["bond_level"], target)
                              for kind in ("outfit", "recipe")}
        rows.append(row)
    if neighbor and len(rows) != 1:
        return {**answer, "status": "choose_neighbor", "choices": [row["name"] for row in rows],
                "action": "Check the name against the Neighbor list."}
    if not neighbor:
        for name in names:
            if name in used:
                continue
            rows.append({"name": names[name], "favor_level": favor.get(name),
                         **reading({catalogue.name_key(name)}, progress or [], saved, now),
                         "note": "No matching catalogue name. Check the spelling in game."})
    if everyone and not told:
        gave = {} if not target else {"suggestion": suggest(rows, aim, target)}
        return {**answer, "status": "no_roster", **gave,
                "neighbors": [{"name": row["name"], "id": row["id"], "bond_8_gifts": {
                    kind: item["name"] for kind, item in row["rewards"].items() if "name" in item}} for row in rows],
                "coverage": "Both gifts come at Bond 8 for every Neighbor listed here. The tables don't say that anyone is "
                            f"harder to befriend: {GROWS}, and each level "
                            "waits for that Neighbor's own Bond Memo.",
                "action": "Help the player pick by the outfit or dish they like. "
                          "Bond levels they know can go in progress for the quickest one."}
    if everyone:
        found = {name for person in people if isinstance(person, dict)
                 for name in aliases(person.get("name") or "") | aliases(person.get("slug") or "")}
        rows.extend({"name": item.neighbor, "bond_level": item.bond_level,
                     "note": "No matching catalogue name. Check the spelling in game."}
                    for item in progress if catalogue.name_key(item.neighbor) not in found)
    if neighbor:
        answer["how_it_grows"] = GROWS + ". No source says how much each one adds."
    return {**answer, "status": "ok", "neighbors": rows, "suggestion": suggest(rows, aim, target),
            "coverage": "Only recorded discoveries and learned recipes count as owned. Check unknown gifts in game."}
