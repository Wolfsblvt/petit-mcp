"""Help a player who starts with only a conversation.

A player can describe their bag, name their planet and ask about selling before any collector reading exists.
Counts said in chat answer one question and are not saved. A planet the player names is marked as told by the
player and carries no reading date or profile. Public catalogue prices stand in for a missing market reading and
always say that today's shop or a buyer may pay differently.
"""

import asyncio
from dataclasses import replace
from datetime import UTC, datetime
from typing import Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict

from . import bag_names, catalogue, ingredient_groups, market_weeks
from .galaxy import Galaxy
from .before_reset import REGIONS
from .collection import Name
from .ingredients import PlanetRole, PlanetUid
from .planning import known_planets

TOLD = "told by the player"
SAID = "said in this chat"
GameServer = Literal["america", "europe", "asia", "tw_hk_mo"]
NO_PLANET_YET = ("No planet is known yet. Answer from what the player tells you; nothing needs connecting first. "
                 "For a new player's first days, call what_should_i_do_next without a planet; first_days holds the beginner guides. "
                 "For food or materials they mention, even just 'a few fish and some vegetables', call find_dishes_from_my_bag or "
                 "find_crafts_from_my_bag with said_counts before asking for names or amounts. "
                 "If they ask you to keep something, ask for the UID and game server shown in game and use remember_my_planet. "
                 "Connecting a collector is an optional later step that adds dated readings to the same planet.")
NORMAL_PRICE_CAVEAT = ("These are the catalogue's normal sell prices, not a current bid. "
                       "Today's shop or a visiting buyer may pay differently.")

# Each question reaches a different section of the public beginner pages.
FIRST_DAYS = ("Choices you cannot undo", "Mistakes to avoid on day one", "first week daily habits beginner",
              "beginner guide first Dough and what to spend it on")
FIRST_DAYS_PAGES = tuple(f"{catalogue.SOURCE}/guides/{slug}" for slug in ("beginner-guide", "things-you-cannot-undo"))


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


async def first_days() -> dict:
    """Read the public beginner pages for a player with nothing saved. Only fixed questions are sent.

    The English pages are split into sections. Other languages return little more than a page title."""
    found = await asyncio.gather(*(catalogue.search_guides(question, 4, "eng") for question in FIRST_DAYS))
    passages, seen = [], set()
    for row in (row for result in found for row in result.get("passages", ())):
        if row["url"].startswith(FIRST_DAYS_PAGES) and row["excerpt"] not in seen:
            seen.add(row["excerpt"])
            passages.append(row)
    if not passages:
        return {}
    return {"first_days": {
        "for": "A player who has just started. Skip it for someone who has played for a while.",
        "use": "Start with what cannot be undone, then the first Dough and daily habits. Answer in the player's language "
               "and link the page. These are players' reports, not the game's own text.",
        "passages": passages}}


def _singular(name: str) -> str | None:
    """English plural labels such as 'potatoes' or 'berries'. Other languages keep exact matching."""
    lowered = name.casefold()
    for suffix, replacement in (("ies", "y"), ("oes", "o"), ("ches", "ch"), ("shes", "sh"), ("s", "")):
        if lowered.endswith(suffix) and len(lowered) > len(suffix) + 1:
            return name[:len(name) - len(suffix)] + replacement
    return None


async def said_counts(readings: bag_names.Readings | bag_names.SaidCounts, language: str) -> dict:
    """Resolve chat counts for callers that need exact stacks, such as selling or gifting."""
    resolved, _ = await _spoken_counts(readings, language)
    return resolved


async def _spoken_counts(readings: bag_names.Readings | bag_names.SaidCounts,
                         language: str, *, cooking: bool = False) -> tuple[dict, tuple[ingredient_groups.SpokenAmount, ...]]:
    """Resolve the names a player says in chat against the public index. Nothing is saved or sent as player text."""
    reference = await catalogue.match_names([reading.name for reading in readings], language, inventory_only=True, close=5)
    if reference["status"] != "ok":
        return reference, ()
    matched = dict(reference["matched"])
    unknown = {row["name"] for row in reference["unresolved"] if row["reason"] == "no_exact_match"}
    retry = {}
    for row in reference["unresolved"]:
        if row["reason"] != "no_exact_match":
            continue
        name = row["name"]
        forms = [name] if cooking else []
        if (language == "eng" or cooking) and (singular := _singular(name)):
            forms.append(singular)
        if cooking and language == "deu":
            forms.extend(name[:-len(suffix)] for suffix in ("n", "en", "e") if name.casefold().endswith(suffix))
        if forms:
            retry[name] = forms
    if retry:
        forms = list(dict.fromkeys(form for values in retry.values() for form in values))
        for lang in dict.fromkeys((language, "eng")):
            second = await catalogue.match_names(forms, lang, inventory_only=True)
            for name, variants in retry.items():
                options = {item["id"]: item for form in variants if (item := second.get("matched", {}).get(form))}
                if name not in matched and len(options) == 1:
                    matched[name] = next(iter(options.values()))
    unknown -= matched.keys()
    pantry = await ingredient_groups.read_pantry(language) if cooking and unknown else None
    by_kind: dict[str | None, list[ingredient_groups.SpokenAmount]] = {}
    recognized = set()
    by_item: dict[str, set[int | None]] = {}
    for reading in readings:
        if reading.name in matched:
            by_item.setdefault(matched[reading.name]["id"], set()).add(reading.quantity)
        elif reading.name in unknown and pantry and (group := pantry.spoken_group(reading.name, reading.quantity)):
            by_kind.setdefault(group.kind, []).append(group)
            recognized.add(reading.name)
    unresolved = [row for row in reference["unresolved"] if row["name"] not in matched and row["name"] not in recognized]
    groups = []
    for kind, mentions in by_kind.items():
        amounts = {stock.quantity for stock in mentions if stock.quantity is not None}
        if len(amounts) > 1:
            unresolved.append({"name": mentions[0].name, "group": kind,
                               "reason": "conflicting_quantities", "quantities": sorted(amounts)})
        else:
            groups.append(replace(mentions[0], quantity=next(iter(amounts), None)))
    counts, named = {}, []
    for item_id, quantities in by_item.items():
        quantities.discard(None)
        if not quantities:
            named.append(item_id)
        elif len(quantities) == 1:
            counts[item_id] = quantities.pop()
        else:
            unresolved.append({"item_id": item_id, "reason": "conflicting_quantities", "quantities": sorted(quantities)})
    return ({"status": "ok", "source": reference.get("source"), "counts": counts, "matched": matched, "unresolved": unresolved,
             **({"named": named} if named else {})}, tuple(groups))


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
    resolved, groups = await _spoken_counts(readings, language, cooking=True)
    if resolved.get("status") != "ok":
        return {**resolved, "said_counts": "unresolved",
                "action": "The public catalogue is unavailable. Try again shortly, or name a dish to check by hand."}
    named = set(resolved.get("named", []))
    counts = resolved["counts"]
    closed_bag = only or not records
    group_members = set().union(*(group.members for group in groups))
    fresh_members = set().union(*(group.members for group in groups if group.quantity is not None))
    if only:
        records = [row for row in records or [] if row["item_id"] in named | group_members]
    records = [row for row in records or [] if row["item_id"] not in fresh_members]
    known = {row["item_id"]: row["quantity"] for row in records} | counts
    names = {item["id"]: name for name, item in resolved["matched"].items()}
    spoken = [ingredient_groups.SpokenAmount(names[key], frozenset({key}), None)
              for key in sorted(named - known.keys() - fresh_members)]
    # Exact stacks and narrower reports may already be included in a broader total.
    accounted = [(frozenset({key}), count) for key, count in known.items() if key in named | counts.keys()]
    for group in sorted(groups, key=lambda group: len(group.members)):
        quantity = group.quantity
        if quantity is not None:
            quantity = max(0, quantity - sum(count for members, count in accounted if group.members & members))
            accounted.append((group.members, quantity))
        spoken.append(replace(group, members=group.members - known.keys(), quantity=quantity))
    result = await page(states, said_records(counts, records), uid, server, {*counts, *named, *group_members},
                        spoken=tuple(spoken), closed_bag=closed_bag)
    said = {"source": SAID, "saved": False, "counts": counts, "matched": resolved["matched"]}
    if groups:
        said["groups"] = [{"name": group.name, "kind": group.kind, "quantity": group.quantity} for group in groups]
    if unknown_amounts := [stock.name for stock in spoken if stock.quantity is None]:
        said["unknown_amounts"] = unknown_amounts
    if resolved["unresolved"]:
        said["unresolved"] = resolved["unresolved"]
        said["action"] = "Ask which item each unresolved name means, or use its exact in-game name."
    if result["status"] == "needs_bag_counts":
        result["action"] = said.get("action", "Name an ingredient you have. You can leave its amount open.")
    if uid is None:
        result.pop("role", None)
    return {**result, "said_counts": said,
            "saving": "Nothing was saved. If the player asks to keep these counts, save them for their planet."}


def normal_unit_price(item: dict) -> int | None:
    price = item.get("sellPrice", item.get("sell_price"))
    if isinstance(price, dict):
        price = price.get("value", price.get("game"))
    return price if type(price) is int and price >= 0 else None


async def normal_price_guide(stacks: list[dict], language: str, keep: dict | None = None, region: str | None = None) -> dict:
    """Rank what is worth more at normal public prices when no market reading is available.

    stacks hold item_id and quantity. keep maps item IDs to {"quantity", "for"} from spare.set_aside, or to
    {"recount"} when a gift may have used the stack since it was counted."""
    keep = keep or {}
    positive = [row for row in stacks if row.get("quantity", 0) > 0]
    if not positive:
        return {"status": "nothing_to_price"}
    lookup = await catalogue.held_items({row["item_id"] for row in positive}, language)
    if lookup["status"] != "ok":
        return lookup
    items = lookup["items"]
    rows, unpriced, recount = [], [], []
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
        if held.get("recount"):
            recount.append({**{key: row[key] for key in ("item_id", "name", "quantity")}, "normal_unit_price": unit,
                            "gift": held["recount"]})
            continue
        rows.append({**row, "normal_unit_price": unit, "normal_value_of_sell": unit * row["sell"]})
    rows.sort(key=lambda row: (-row["normal_value_of_sell"], -row["normal_unit_price"], row["item_id"]))
    result = {"status": "ok", "source": f"{catalogue.SOURCE} normal sell prices", "observed_at": lookup.get("observed_at"),
              "currency": "Dough", "stacks": rows, "normal_total_if_sold": sum(row["normal_value_of_sell"] for row in rows),
              "caveat": NORMAL_PRICE_CAVEAT}
    if unpriced:
        result["no_public_price"] = unpriced
    if recount:
        result["recount_before_sale"] = recount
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

