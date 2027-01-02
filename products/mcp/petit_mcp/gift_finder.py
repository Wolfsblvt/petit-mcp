"""Start from an item and show which Neighbors are known to love, like or dislike it, and why."""

import asyncio
import re
from dataclasses import dataclass
from typing import Any

from . import catalogue, gift_tips, ingredient_groups, neighbors, sample, visits
from .catalogue import singular_forms

PUBLIC_ITEM = catalogue.PUBLIC_ITEM
COLOR_GROUP = re.compile(r"^([a-z]+)-(?:fruit|vegetable)$")
SEAFOOD_HINT = "dishes containing seafood"
FRUIT_HINT = "fruit dishes"
CREATURE_TAGS = {"fish": "creature:aquatic-creature", "critter": "creature:shore-dweller"}
REACTION_ORDER = {"loved": 0, "liked": 1, "mixed": 2, "disliked": 3, "unknown": 4}
CLOSE_NAMES = 6
BAG_IDEAS = 6
DESCRIPTION = (
    "Start from one item and see which Neighbors are known to love, like or dislike it, and why. Use it for “Who should "
    "I give my strawberries to?”, “Wem schenke ich diese Erdbeeren?” or “does anyone like this?”. Pass the item as the player "
    "says it, or its public id. The reason is either an exact gift listing or a liked trait such as a colour or an ingredient, "
    "and the two are shown apart. Give planet to put the Neighbors on it first with their dated Favor level; add clock "
    "(game server or next reset) to see which gifts are already reported today. A Neighbor with no listed reaction is unknown. "
    "Show the normal sale value when listed. Keep sourced_gift_tips separate from confirmed reactions. "
    "The player's bag and roster stay on this server. To compare gifts from the saved bag, use plan_neighbor_gift_from_journal.")


def plural_pick(said: str, candidates) -> dict | None:
    """"Erdbeeren" for "Erdbeere": the one name the player's word extends is what they mean."""
    key = catalogue.name_key(said)
    extended = [row for row in candidates if len(row["name"]) > 3 and key.startswith(catalogue.name_key(row["name"]))]
    return extended[0] if len(extended) == 1 else None


def tag_label(tag: str) -> str:
    return tag.split(":", 1)[1].replace("-", " ")


def _listed(value) -> list[str]:
    """Namespaced tags a furniture or clothing row carries, written either as one tag or a list."""
    value = value.get("value") if isinstance(value, dict) else None
    return [t for t in (value if isinstance(value, list) else [value]) if isinstance(t, str) and ":" in t]


def dish_ingredient_tags(ingredients: str) -> dict[str, str]:
    """Whole-class slots only. A named fruit or 'Fruit / Flower' stays unmatched, as in the Neighbor visit planner."""
    tags = {}
    for slot in ingredients.split("+"):
        label = re.sub(r" \((?:common|uncommon|rare|stellar)\)$", "", catalogue.name_key(slot))
        hint = neighbors.INGREDIENT_HINTS.get(label)
        if hint == FRUIT_HINT:
            tags["ingredient:contains-fruit"] = f"needs a {label} slot"
        elif hint == SEAFOOD_HINT:
            tags["ingredient:contains-seafood"] = f"needs a {label} slot"
        elif label == "tomato":
            tags["ingredient:contains-tomato"] = "needs a tomato slot"
    return tags


def item_tags(row: dict) -> dict[str, str]:
    """The published traits an item can be compared on, each with where it came from. Anything else is not compared."""
    tags: dict[str, str] = {}
    for field in ("colors", "materials", "styles", "subType", "leafType"):
        for tag in _listed(row.get(field)):
            tags.setdefault(tag, "listed in the catalogue")
    for group in row.get("countsAs") or []:
        key = group.get("key") if isinstance(group, dict) else None
        if not isinstance(key, str):
            continue
        name = catalogue.localized(group.get("name"), "eng") or key
        if match := COLOR_GROUP.match(key):
            tags.setdefault("color:" + match[1], f"counts as {name}")
        tags.setdefault("plant:" + key, f"counts as {name}")
    facts = {catalogue.localized(extra.get("label"), "eng"): catalogue.localized(extra.get("value"), "eng")
             for extra in row.get("extra") or [] if isinstance(extra, dict)}
    if isinstance(dish := facts.get("Dish type"), str) and dish.strip():
        kind = dish.split("·")[0].strip().casefold().replace(" ", "-")
        tags.setdefault("dish:" + kind, f"is a {dish.split('·')[0].strip().lower()}")
    if isinstance(ingredients := facts.get("Ingredients"), str):
        for tag, via in dish_ingredient_tags(ingredients).items():
            tags.setdefault(tag, via)
    if creature := CREATURE_TAGS.get(row.get("category")) if row.get("kind") == "critter" else None:
        tags.setdefault(creature, "its kind of creature")
    if row.get("kind") == "critter" and row.get("category") == "bug":
        name = catalogue.localized(row.get("name"), "eng") or ""
        if "beetle" in catalogue.name_key(name).split():
            tags.setdefault("creature:beetle", "the catalogue names it as a beetle")
    return tags


def has_preferences(entry: dict) -> bool:
    """Whether the catalogue publishes any gift preference for this Neighbor, listed gifts or traits."""
    parsed = neighbors.preferences_for(entry)
    return bool(parsed and parsed[0]) or any(neighbors.taste_tags(entry).values())


def reaction(entry: dict, item_id: str, tags: dict[str, str]) -> dict:
    """One Neighbor's listed reaction to the item, separating an exact gift listing from a liked or disliked trait."""
    parsed = neighbors.preferences_for(entry)
    listed = parsed[1].get(item_id, set()) if parsed else set()
    why = [{"basis": f"listed_{kind}"} for kind in ("loved", "liked", "disliked") if kind in listed]
    tastes = neighbors.taste_tags(entry)
    for direction, basis in (("likes", "liked_trait"), ("avoids", "disliked_trait")):
        why += [{"basis": basis, "trait": tag_label(tag), "tag": tag, "item_is": tags[tag]}
                for tag in tastes[direction] if tag in tags]
    positive = any(row["basis"] in ("listed_loved", "listed_liked", "liked_trait") for row in why)
    negative = any(row["basis"] in ("listed_disliked", "disliked_trait") for row in why)
    if positive and negative:
        verdict = "mixed"
    elif positive:
        verdict = "loved" if "loved" in listed else "liked"
    elif negative:
        verdict = "disliked"
    else:
        verdict = "unknown"
    return {"reaction": verdict, "why": why}


def _gift_today(name: str, gifted: dict | None) -> dict | None:
    """What the player has reported giving this Neighbor since the reset. No report is not the same as no gift."""
    if gifted is None:
        return None
    seen = gifted.get(name.casefold())
    if isinstance(seen, dict) and seen.get("cutoff_uncertain"):
        return {"status": "timing_uncertain", **seen}
    if seen:
        return {"status": "reported", **(seen if isinstance(seen, dict) else {"at": seen})}
    return {"status": "none_reported"}


async def resolve_item(text: str, language: str) -> dict:
    """Find one public item from the player's words by comparing them locally with the public name index."""
    text = text.strip()
    if PUBLIC_ITEM.fullmatch(text):
        return {"status": "ok", "item": {"id": text}}
    labels = list(dict.fromkeys([text, *singular_forms(text)]))
    indexes = [language] if language == "eng" else [language, "eng"]
    candidates: dict[str, dict] = {}
    for index in indexes:
        found = await catalogue.match_names(labels, index, inventory_only=True, close=CLOSE_NAMES)
        if found["status"] != "ok":
            return found
        matched = [found["matched"][label] for label in labels if label in found["matched"]]
        if matched:
            return {"status": "ok", "item": matched[0]}
        for row in found["unresolved"]:
            candidates.update((c["id"], c) for c in row["candidates"])
        if plural := plural_pick(text, candidates.values()):
            return {"status": "ok", "item": plural}
    return {"status": "choose_item" if candidates else "item_not_found", "candidates": list(candidates.values())[:CLOSE_NAMES * 2],
            "action": "Ask which one the player means, then pass its id as item." if candidates else
                      "Try the item's name as it appears in the game, or its catalogue id."}


async def practice_item(text: str, refs: list[dict]) -> dict:
    """In practice mode only the fictional gifts can be asked about, and nothing is requested from the public catalogue."""
    named = {row["id"]: row for row in refs if isinstance(row, dict) and isinstance(row.get("id"), str)}
    wanted = {catalogue.name_key(text), *map(catalogue.name_key, singular_forms(text))}
    for key, row in named.items():
        if key in wanted or wanted & catalogue.title_keys(row.get("name"), "eng"):
            return {"status": "ok", "item": {**row, "name": catalogue.localized(row.get("name"), "eng")}, "row": row}
    return {"status": "item_not_found", "candidates": [], "action": "Practice mode only knows its fictional gifts."}


async def item_row(item: dict, language: str) -> dict:
    """Read the item's whole public table, so the source never learns which item the player asked about."""
    kind = item["id"].split(".")[0]
    langs = "eng" if language == "eng" else f"{language},eng"
    table = await catalogue.fetch(f"/{kind}", langs=langs)
    rows = table.pop("data", None)
    if table["status"] == "ok" and not isinstance(rows, list):
        table["status"] = "source_schema_changed"
    if table["status"] != "ok":
        return table
    row = next((r for r in rows if isinstance(r, dict) and r.get("id") == item["id"]), None)
    return {**table, "row": row} if row else {"status": "item_not_found", "source": catalogue.SOURCE}


def unique_entries(by_name: dict) -> list[dict]:
    seen = {}
    for matches in by_name.values():
        for entry, _ in matches:
            seen.setdefault(entry.get("id"), entry)
    return list(seen.values())


def on_planet(roster: dict | None, by_name: dict) -> tuple[dict, list[str]]:
    """Match the dated roster's names to catalogue Neighbors locally. Returns (by Neighbor id, unmatched names)."""
    if not roster or roster.get("status") != "observed":
        return {}, []
    names, _ = visits.roster_names(roster)
    levels = visits.favor_levels(roster)
    here, unmatched = {}, []
    for key, name in names.items():
        matches = by_name.get(catalogue.name_key(name), [])
        ids = {entry.get("id") for entry, _ in matches}
        if len(ids) == 1:
            here[next(iter(ids))] = {"roster_name": name, **({"favor_level": levels[key]} if key in levels else {})}
        else:
            unmatched.append(name)
    return here, unmatched


def _line(entry: dict, language: str, verdict: dict, here: dict | None, gifted: dict | None) -> dict:
    name = catalogue.localized(entry.get("name"), language)
    line = {"name": name, "slug": entry.get("slug"), **verdict}
    if verdict["reaction"] == "unknown":
        line["preferences_published"] = has_preferences(entry)
    if here is not None:
        if "favor_level" in here:
            line["favor_level"] = here["favor_level"]
        if (today := _gift_today(here["roster_name"], gifted)) is not None:
            line["gift_today"] = today
    return line


def _order(line: dict) -> tuple:
    exact = any(row["basis"].startswith("listed_") for row in line["why"])
    return REACTION_ORDER[line["reaction"]], not exact, line["name"] or ""


@dataclass(frozen=True)
class CatchGiftContext:
    """Local evidence for a catch-and-gift question, possibly with no saved planet."""

    roster: dict | None = None
    gifted: visits.GiftCutoffs | None = None


def _gift_priority(line: dict) -> int:
    status = line.get("gift_today", {}).get("status")
    return {"timing_uncertain": 1, "reported": 2}.get(status, 0)


def catch_gift_order(catch: dict) -> tuple:
    """Rank credible catches by usable gift, then resident, then strength of the preference."""
    recipients = catch.get("gift_recipients", {})
    best = min(((_gift_priority(line), group, *_order(line)[:2])
                for group, key in enumerate(("on_your_planet", "other_neighbors"))
                for line in recipients.get(key, [])), default=(3,))
    return catch.get("fit") == "unconfirmed", best


async def add_catch_recipients(catches: list[dict], rows: list, language: str, context: CatchGiftContext) -> dict:
    """Attach positive reactions to the matching catches using one whole Neighbor table."""
    reference, by_name, _ = await neighbors.neighbor_index(language)
    if reference["status"] != "ok":
        return reference
    here, unmatched = on_planet(context.roster, by_name)
    entries = unique_entries(by_name)
    # A visit can be recorded before there is a Planet Card, or under a different language from the roster.
    reported = {}
    for name in context.gifted or {}:
        ids = {entry.get("id") for entry, _ in by_name.get(catalogue.name_key(name), [])}
        if len(ids) == 1:
            neighbor_id = next(iter(ids))
            today = _gift_today(name, context.gifted)
            if neighbor_id not in reported or today["status"] == "reported":
                reported[neighbor_id] = today

    public_items = {row["id"]: row for row in rows if isinstance(row, dict) and isinstance(row.get("id"), str)}
    for catch in catches:
        tags = item_tags(public_items[catch["id"]])
        local, other = [], []
        for entry in entries:
            verdict = reaction(entry, catch["id"], tags)
            if verdict["reaction"] not in ("loved", "liked"):
                continue
            neighbor_id = entry.get("id")
            mine = here.get(neighbor_id)
            line = _line(entry, language, verdict, mine, context.gifted)
            if neighbor_id in reported:
                line["gift_today"] = reported[neighbor_id]
            (local if mine is not None else other).append(line)
        catch["gift_recipients"] = {
            "on_your_planet": sorted(local, key=lambda line: (_gift_priority(line), *_order(line))),
            "other_neighbors": sorted(other, key=lambda line: (_gift_priority(line), *_order(line))),
        }

    roster = context.roster or {}
    return {**reference, "roster": {"status": roster.get("status", "no_planet_selected"),
                                    "observed_at": roster.get("observed_at"), "names_not_matched": unmatched},
            "no_preferences_published": sorted({
                name for entry in entries if (entry.get("role") != "npc" or entry.get("id") in here)
                and not has_preferences(entry) and (name := catalogue.localized(entry.get("name"), language))
            }),
            "coverage": "Exact gift listings and likely reactions from published traits are shown separately in why. "
                        "Conflicting or missing preferences do not qualify as recommendations. Other Neighbors are public "
                        "matches whose residence here is unconfirmed. No gift report is not proof that none was given."}


async def bag_ideas(records: list[dict], language: str, reserves: dict[str, int] | None = None) -> dict[str, Any]:
    """With no resident known, start from the counted bag: which stacks are somebody's listed favorite."""
    spare = {row["item_id"]: row["quantity"] - (reserves or {}).get(row["item_id"], 0) for row in records}
    spare = {key: count for key, count in spare.items() if count > 0}
    if not spare or sample.sample_active.get():
        return {}
    (reference, by_name, _), lookup = await asyncio.gather(
        neighbors.neighbor_index(language), catalogue.held_items(set(spare), language if language == "eng" else f"{language},eng"))
    if reference["status"] != "ok" or lookup["status"] != "ok":
        return {}
    observed = {row["item_id"]: row["observed_at"] for row in records}
    ideas = []
    for key, item in lookup["items"].items():
        reactions = [(catalogue.localized(entry.get("name"), language), reaction(entry, key, item_tags(item)))
                     for entry in unique_entries(by_name)]
        fans = {verdict: sorted(name for name, found in reactions if name and found["reaction"] == verdict)
                for verdict in ("loved", "liked")}
        if any(fans.values()):
            ideas.append({"item_id": key, "name": catalogue.localized(item.get("name"), language), "spare": spare[key],
                          "counted_at": observed[key], **{f"{verdict}_by": names for verdict, names in fans.items() if names}})
    ideas.sort(key=lambda idea: (-len(idea.get("loved_by", [])), -len(idea.get("liked_by", [])), idea["name"] or ""))
    return {"ideas_from_bag": ideas[:BAG_IDEAS],
            "action": "No residents are saved for this planet. Name these counted stacks and who likes them, "
                      "then ask which of those Neighbors live here."} if ideas else {}


async def who_likes(text: str, language: str, roster: dict | None = None, gifted: dict | None = None) -> dict[str, Any]:
    """Who is known to love, like or dislike this item, with the reason. A Neighbor with no listed reaction stays unknown."""
    practice = sample.sample_active.get()
    reference, by_name, refs = await neighbors.neighbor_index(language)
    if reference["status"] != "ok":
        return reference
    found = await practice_item(text, refs) if practice else await resolve_item(text, language)
    if found["status"] != "ok":
        return {**found, "source": catalogue.SOURCE}
    item = found["item"]
    observed_at = reference.get("observed_at")
    tags: dict[str, str] = {}
    summary = {"id": item["id"], "name": item.get("name")}
    if not practice:
        table = await item_row(item, language)
        if table["status"] != "ok":
            return {**table, "item": item}
        tags = item_tags(table["row"])
        summary = {**catalogue.item_summary(table["row"], language),
                   "traits": [{"tag": tag, "label": tag_label(tag), "item_is": via} for tag, via in tags.items()]}
        # A dish's finished price depends on what went into it.
        if not item["id"].startswith("recipe.") and (price := ingredient_groups.sell_price(table["row"])) is not None:
            summary["normal_sell_price"] = price
            summary["sale_currency"] = "Moneten" if language == "deu" else "Dough"
        observed_at = table.get("observed_at") or observed_at

    entries = unique_entries(by_name)
    here, unmatched = on_planet(roster, by_name)
    known, unmatched_prefs, no_prefs, local = [], [], [], []
    for entry in entries:
        verdict = reaction(entry, item["id"], tags)
        mine = here.get(entry.get("id"))
        line = _line(entry, language, verdict, mine, gifted)
        if mine is not None:
            local.append(line)
        elif verdict["reaction"] == "unknown":
            # Shopkeepers and other staff have no gift preferences. Naming them here reads as if they might take one.
            if line["preferences_published"] or entry.get("role") != "npc":
                (unmatched_prefs if line["preferences_published"] else no_prefs).append(line["name"])
        else:
            known.append(line)
    local.sort(key=_order)
    known.sort(key=_order)
    result = {"status": "ok", "source": reference.get("source", catalogue.SOURCE), "observed_at": observed_at, "item": summary,
              "neighbors": known,
              "no_listed_reaction": sorted(n for n in unmatched_prefs if n),
              "no_preferences_published": sorted(n for n in no_prefs if n)}
    result["sourced_gift_tips"] = [] if practice else gift_tips.for_item(item["id"], language, known + local)
    if roster is None and not practice:
        result["next"] = "Give planet, when one is known, to put its Neighbors first with their Favor and today's reported gifts."
    if roster is not None:
        result["on_your_planet"] = local
        result["roster"] = {"status": roster.get("status"), "observed_at": roster.get("observed_at"),
                            "names_not_matched": unmatched}
        if roster.get("status") != "observed":
            result["roster"]["action"] = roster.get("action") or "Share a Planet Card with this planet's Neighbors to put them first."
    result["coverage"] = (
        "Reactions come from the catalogue's per-gift lists and its published liked and disliked traits. A trait match says why "
        "a Neighbor probably reacts that way and is shown apart from an exact gift listing. Only colours, materials, styles, "
        "kinds of furniture or clothing, plants, dish types and a few dish ingredients are compared; other traits and other "
        "grades of the same crop are not. A Neighbor with no listed reaction is unknown, not neutral. Favor levels are dated "
        "Planet Card readings, and no report of a gift is not proof that none was given.")
    return result
