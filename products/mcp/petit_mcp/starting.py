"""Help a player who starts with only a conversation.

A player can describe their bag, name their planet and ask about selling before any collector reading exists.
Counts said in chat answer one question and are not saved. A planet the player names is marked as told by the
player and carries no reading date or profile. Public catalogue prices stand in for a missing market reading and
always say that today's shop or a buyer may pay differently.
"""

from datetime import UTC, datetime
from typing import Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict

from . import bag_names, catalogue, ingredient_groups, market_weeks, recipe_book, recipes
from .galaxy import Galaxy
from .before_reset import REGIONS
from .collection import Name
from .ingredients import PlanetRole, PlanetUid, plan_from_records
from .planning import is_open_goal, known_planets

TOLD = "told by the player"
# No listed dish has more than four ingredient slots.
ENOUGH_FOR_ONE_DISH = 4
SAID = "said in this chat"
GameServer = Literal["america", "europe", "asia", "tw_hk_mo"]
NO_PLANET_YET = ("No planet is known yet. Answer from what the player tells you; nothing needs connecting first. "
                 "For a new player's first steps, use search_game_guides for the beginner guide. "
                 "For counts they mention, use find_dishes_from_my_bag or find_crafts_from_my_bag with said_counts. "
                 "If they ask you to keep something, ask for the UID and game server shown in game and use remember_my_planet. "
                 "Connecting a collector is an optional later step that adds dated readings to the same planet.")
NORMAL_PRICE_CAVEAT = ("These are the catalogue's normal sell prices, not a current bid. "
                       "Today's shop or a visiting buyer may pay differently.")
MAX_KEEP_DISHES = 12


class ToldPlanet(BaseModel):
    """A planet the player names themselves. The UID and game server let a later connection join the same planet."""

    model_config = ConfigDict(extra="forbid")
    uid: PlanetUid
    game_server: GameServer
    name: Name | None = None
    galaxy: Galaxy | None = None

    @property
    def server(self) -> str:
        return REGIONS[self.game_server]


class SavedPlanetName(PlanetRole):
    """A named planet as a full player backup carries it, with the date the player told it."""

    model_config = ConfigDict(extra="forbid")
    name: Name | None = None
    galaxy: Galaxy | None = None
    told_at: AwareDatetime

    def values(self) -> tuple:
        return self.uid, self.server, self.name, self.told_at.astimezone(UTC).isoformat(), self.galaxy


def told_row(uid: str, server: str, name: str | None, galaxy: str | None = None) -> dict:
    """List a told planet without inventing a reading date or profile."""
    return {"uid": uid, "server": server, **({"name": name} if name else {}),
            **({"galaxy": galaxy} if galaxy else {}), "source": TOLD, "readings": "none yet"}


def merge_planets(roles: list[dict], told: list[dict]) -> list[dict]:
    """Keep one row per UID and region. A connected or observed planet keeps its readings and gains the told name."""
    names = {(row["uid"], row["server"]): row for row in told}
    merged = []
    for role in roles:
        key = (role["uid"], role["server"])
        if key in names:
            saved = names.pop(key)
            told_name = saved.get("name")
            role = {**role, "told_by_player": True, **({"told_name": told_name} if told_name else {}),
                    **({"told_galaxy": saved["galaxy"]} if saved.get("galaxy") else {})}
        merged.append(role)
    merged.extend(told_row(uid, server, row.get("name"), row.get("galaxy")) for (uid, server), row in names.items())
    return sorted(merged, key=lambda row: (row["uid"], row["server"]))


def planet_list(roles: list[dict], told: list[dict], records: list[dict], status: str | None = None) -> dict:
    """List readings, told planets and planets known only from saved records. Say plainly when there is none yet."""
    rows = known_planets(merge_planets(roles, told), records)
    connection = {"connection_status": status} if status not in {None, "ok", "observed_roles"} else {}
    if not rows:
        return {"status": "no_planet_yet", "roles": [], "next": NO_PLANET_YET, **connection}
    if not roles:
        return {"status": "told_by_player" if told else "player_records", "roles": rows, **connection}
    return {"status": status or "observed_roles", "roles": rows}


def _singular(name: str) -> str | None:
    """English plural labels such as 'potatoes' or 'berries'. Other languages keep exact matching."""
    lowered = name.casefold()
    for suffix, replacement in (("ies", "y"), ("oes", "o"), ("ches", "ch"), ("shes", "sh"), ("s", "")):
        if lowered.endswith(suffix) and len(lowered) > len(suffix) + 1:
            return name[:len(name) - len(suffix)] + replacement
    return None


async def said_counts(readings: bag_names.Readings | bag_names.SaidCounts, language: str) -> dict:
    """Resolve the names a player says in chat against the public index. Nothing is saved or sent as player text."""
    reference = await catalogue.match_names([reading.name for reading in readings], language, inventory_only=True, close=5)
    if reference["status"] != "ok":
        return reference
    matched = dict(reference["matched"])
    retry = {row["name"]: singular for row in reference["unresolved"]
             if language == "eng" and row["reason"] == "no_exact_match" and (singular := _singular(row["name"]))}
    if retry:
        second = await catalogue.match_names(list(dict.fromkeys(retry.values())), language, inventory_only=True)
        for name, singular in retry.items():
            if singular in second.get("matched", {}):
                matched[name] = second["matched"][singular]
    unresolved = [row for row in reference["unresolved"] if row["name"] not in matched]
    by_item: dict[str, set[int | None]] = {}
    for reading in readings:
        if reading.name in matched:
            by_item.setdefault(matched[reading.name]["id"], set()).add(reading.quantity)
    counts, named = {}, []
    for item_id, quantities in by_item.items():
        quantities.discard(None)
        if not quantities:
            named.append(item_id)
        elif len(quantities) == 1:
            counts[item_id] = quantities.pop()
        else:
            unresolved.append({"item_id": item_id, "reason": "conflicting_quantities", "quantities": sorted(quantities)})
    return {"status": "ok", "source": reference.get("source"), "counts": counts, "matched": matched, "unresolved": unresolved,
            **({"named": named} if named else {})}


def check_only(only: bool, readings) -> None:
    if only and readings is None:
        raise ValueError("Pass what the player has as said_counts with only_said_counts.")


def said_records(counts: dict[str, int], records: list[dict] | None = None, at: datetime | None = None) -> list[dict]:
    """Use counts said in this chat for this answer. They replace saved counts for the same item."""
    stamp = (at or datetime.now(UTC)).isoformat()
    kept = [row for row in records or [] if row["item_id"] not in counts]
    return kept + [{"item_id": item_id, "quantity": quantity, "observed_at": stamp, "source": SAID}
                   for item_id, quantity in counts.items()]


async def dishes_from_said_counts(readings: bag_names.SaidCounts, states: dict, records: list[dict] | None,
                                  uid: str | None, server: str | None, language: str, page, only: bool = False) -> dict:
    """Compare dishes with counts the player just said, plus any saved counts for a chosen planet."""
    resolved = await said_counts(readings, language)
    if resolved.get("status") != "ok":
        return {**resolved, "said_counts": "unresolved",
                "action": "The public catalogue is unavailable. Try again shortly, or name a dish to check by hand."}
    named = resolved.get("named", [])
    if only:
        records = [row for row in records or [] if row["item_id"] in named]
    assumed = [key for key in named if key not in {row["item_id"] for row in records or []}]
    counts = {**resolved["counts"], **dict.fromkeys(assumed, ENOUGH_FOR_ONE_DISH)}
    result = await page(states, said_records(counts, records), uid, server, {*counts, *named})
    said = {"source": SAID, "saved": False, "counts": counts, "matched": resolved["matched"]}
    if assumed:
        said["assumed_amounts"] = {"items": assumed, "quantity": ENOUGH_FOR_ONE_DISH, "why": "No amount was given. Say so and ask."}
    if resolved["unresolved"]:
        said["unresolved"] = resolved["unresolved"]
        said["action"] = "Ask which item each unresolved name means, or use its exact in-game name."
    if uid is None:
        result.pop("role", None)
    return {**result, "said_counts": said,
            "saving": "Nothing was saved. If the player asks to keep these counts, save them for their planet."}


def normal_unit_price(item: dict) -> int | None:
    price = item.get("sellPrice", item.get("sell_price"))
    if isinstance(price, dict):
        price = price.get("value", price.get("game"))
    return price if type(price) is int and price >= 0 else None


async def _dish_uses(slug: str, recipe_id: str | None, batches: int, records: list[dict], language: str) -> dict | None:
    listed = ingredient_groups.holding({row["item_id"] for row in records})
    detail = await recipes.plan(slug, 1, language, dish_only=True, listed=listed)
    if detail.get("status") != "ok" or (recipe_id and detail.get("recipe_id") != recipe_id):
        return None
    comparison = plan_from_records(detail, None, None, records)["stock_comparison"]
    uses: dict[str, int] = {}
    for slot in comparison.get("slots", []):
        for item_id, amount in slot.get("use", {}).items():
            uses[item_id] = uses.get(item_id, 0) + amount * batches
    return {"name": detail.get("name") or slug, "uses": uses}


async def keep_reasons(records: list[dict], states: dict, goals: list[dict], language: str) -> dict:
    """Suggest keeping enough for one cook of each learned dish and every recipe linked to an open goal.

    Each dish is matched against the bag separately, so shared ingredients may be counted more than once.
    That errs toward keeping. The player decides."""
    learned = [key for key, state in states.items() if recipe_book.state_of(state) == "discovered"]
    orders: list[tuple[str, str | None, int, str]] = []
    if learned:
        lookup = await catalogue.held_items(set(learned[:MAX_KEEP_DISHES]), language)
        slugs = {key: row["slug"] for key, row in lookup.get("items", {}).items() if isinstance(row.get("slug"), str)}
        orders += [(slugs[key], key, 1, "learned dish") for key in learned[:MAX_KEEP_DISHES] if key in slugs]
    for goal in goals:
        if is_open_goal(goal):
            orders += [(slug, None, count, f"goal: {goal['title']}") for slug, count in (goal.get("crafts") or {}).items()]
    keep: dict[str, dict] = {}
    unchecked = []
    for slug, recipe_id, batches, reason in orders[:MAX_KEEP_DISHES * 2]:
        uses = await _dish_uses(slug, recipe_id, batches, records, language)
        if uses is None:
            unchecked.append(slug)
            continue
        for item_id, amount in uses["uses"].items():
            row = keep.setdefault(item_id, {"quantity": 0, "for": []})
            row["quantity"] += amount
            row["for"].append(f"{uses['name']} ({reason})")
    result = {"keep": keep, "learned_dishes_known": len(learned)}
    if unchecked:
        result["unchecked_recipes"] = unchecked
    if len(learned) > MAX_KEEP_DISHES:
        result["learned_dishes_not_checked"] = len(learned) - MAX_KEEP_DISHES
    return result


async def normal_price_guide(stacks: list[dict], language: str, keep: dict | None = None, region: str | None = None) -> dict:
    """Rank what is worth more at normal public prices when no market reading is available.

    stacks hold item_id and quantity. keep maps item IDs to {"quantity", "for"} from keep_reasons."""
    keep = keep or {}
    positive = [row for row in stacks if row.get("quantity", 0) > 0]
    if not positive:
        return {"status": "nothing_to_price"}
    lookup = await catalogue.held_items({row["item_id"] for row in positive}, language)
    if lookup["status"] != "ok":
        return lookup
    items = lookup["items"]
    rows, unpriced = [], []
    for stack in positive:
        item = items.get(stack["item_id"], {})
        unit = normal_unit_price(item)
        held = keep.get(stack["item_id"], {})
        keep_quantity = min(stack["quantity"], max(held.get("quantity", 0), stack.get("keep_quantity", 0)))
        row = {"item_id": stack["item_id"], "name": catalogue.localized(item.get("name"), language) or stack.get("name"),
               "quantity": stack["quantity"], "keep": keep_quantity, "sell": stack["quantity"] - keep_quantity,
               **({"keep_for": held["for"]} if held.get("for") else {})}
        if unit is None:
            unpriced.append(row)
            continue
        rows.append({**row, "normal_unit_price": unit, "normal_value_of_sell": unit * row["sell"]})
    rows.sort(key=lambda row: (-row["normal_value_of_sell"], -row["normal_unit_price"], row["item_id"]))
    result = {"status": "ok", "source": f"{catalogue.SOURCE} normal sell prices", "observed_at": lookup.get("observed_at"),
              "currency": "Dough", "stacks": rows, "normal_total_if_sold": sum(row["normal_value_of_sell"] for row in rows),
              "caveat": NORMAL_PRICE_CAVEAT}
    if unpriced:
        result["no_public_price"] = unpriced
    named = {row["name"] or row["item_id"]: [row["name"], items.get(row["item_id"], {}).get("slug")] for row in rows}
    return {**result, **await market_weeks.featured(named, region)}


NO_LIVE_PRICES = frozenset({"needs_fresh_prices", "needs_joint_refresh"})


async def harvest_guide(harvest: list, language: str) -> dict:
    """Price a player-supplied harvest at normal public prices. Stacks are named by in-game name or catalogue ID."""
    by_id = {stack.crop: stack.quantity for stack in harvest if catalogue.PUBLIC_ITEM.fullmatch(stack.crop)}
    named = [bag_names.StackReading(name=stack.crop, quantity=stack.quantity) for stack in harvest if stack.crop not in by_id]
    unresolved = []
    if named:
        resolved = await said_counts(named, language)
        if resolved.get("status") != "ok":
            return {"status": resolved.get("status", "source_unavailable"), "source": catalogue.SOURCE}
        by_id.update(resolved["counts"])
        unresolved = resolved["unresolved"]
    guide = await normal_price_guide([{"item_id": key, "quantity": value} for key, value in by_id.items()], language)
    return {**guide, **({"unresolved": unresolved} if unresolved else {})}

