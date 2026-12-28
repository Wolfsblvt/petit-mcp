"""Compare a dated tree level and a player's Luca budget with the public Arbor table."""

from . import catalogue
from .farming import named, rows


def select_planet(roles, planet):
    """Use an explicitly selected planet or the sole saved one; keep reference-only play available."""
    if planet is not None:
        return planet.model_dump(), None
    if len(roles) == 1:
        return {key: roles[0][key] for key in ("uid", "server")}, None
    if roles:
        return None, {"status": "choose_planet", "planets": roles}
    return None, None


def next_reward(table, current_level, language):
    if current_level is None:
        return {"status": "level_unknown"}
    level = current_level + 1
    matches = [r for r in rows(table, "level-rewards") if r.get("level") == level]
    if len(matches) == 1:
        rewards = named(matches[0].get("reward"), language)
        if rewards and all(r["name"] and type(r.get("qty")) is int for r in rewards):
            return {"status": "listed", "level": level, "rewards": rewards}
    return {"status": "no_confirmed_reward", "level": level}


FRUITS = ("Luca pays for nodes. A Luca Fruit is something else: it goes into a fruit slot of the tree and restyles the planet's "
          "grass, rivers, beaches, cliffs, reefs or sky. Look up table luca-fruits for each fruit and where it comes from.")


def luca_costs(options, language):
    """Every listed price per node, so the cheapest next step is visible before a node is chosen."""
    prices = {}
    for row in options:
        name, cost = catalogue.localized(row.get("node"), language), named(row.get("cost"), "eng")
        if name and len(cost) == 1 and cost[0]["name"] == "Luca" and type(cost[0].get("qty")) is int and cost[0]["qty"] >= 0:
            prices.setdefault(name, []).append(cost[0]["qty"])
    return [{"node": name, "luca": sorted(amounts)} for name, amounts in sorted(prices.items(), key=lambda entry: min(entry[1]))]


def node_costs(table, node, available_luca, language):
    options = rows(table, "nodes")
    choices = list(dict.fromkeys(name for row in options if (name := catalogue.localized(row.get("node"), language))))
    if not node:
        return {"status": "choose_node" if choices else "no_listings", "nodes": choices,
                "luca_costs": luca_costs(options, language), "luca_fruits": FRUITS}
    key = node.strip().casefold()
    listings = []
    for row in options:
        labels = [catalogue.localized(row.get(field), lang) for field in ("node", "milestone") for lang in (language, "eng")]
        if not any(label and label.casefold() == key for label in labels):
            continue
        cost = named(row.get("cost"), language)
        listing = {"node": labels[0], "milestone": labels[2], "cost": cost or None}
        english = named(row.get("cost"), "eng")
        if available_luca is not None and len(english) == 1 and len(row["cost"]) == 1:
            item, = english
            if item["name"] == "Luca" and type(item.get("qty")) is int and item["qty"] >= 0:
                listing["additional_luca_needed"] = max(0, item["qty"] - available_luca)
        if listing not in listings:
            listings.append(listing)
    if listings:
        return {"status": "listed", "listings": listings}
    return {"status": "node_not_found", "nodes": choices}


async def plan(level, node, available_luca, language):
    """Fetch one fixed table. All matching and budget arithmetic stays on the companion."""
    guide = await catalogue.fetch("/datasets/luca-arbor", langs="eng" if language == "eng" else f"{language},eng")
    table = guide.pop("data", {})
    answer = {"level_evidence": level, "reported_available_luca": available_luca, "reference": guide,
              "coverage": "Level rewards and node costs are separate tables. Check prerequisites, purchases and "
                          "which milestone is open in-game. An unlisted cost is unknown."}
    if guide["status"] != "ok":
        return {**answer, "status": guide["status"]}
    return {**answer, "status": "ok" if rows(table, "nodes") or rows(table, "level-rewards") else "source_schema_changed",
            "next_level_reward": next_reward(table, level.get("level"), language),
            "node_options": node_costs(table, node, available_luca, language)}
