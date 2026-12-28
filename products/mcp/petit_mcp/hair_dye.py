"""Compare Miracle Parade's salon pairs locally. Each pair is a separate possible dye."""

from collections import defaultdict
from dataclasses import dataclass

from . import catalogue, flower_breeding, reference_tables

TITLE = "What hair color can I dye with my flowers?"
DESCRIPTION = (
    "How do I get lavender hair? What can I dye with my flowers? Which color do 40 white lilies and 30 red roses give? "
    "Use target for a hair family or shade, language for game names and said_counts with name and quantity for this "
    "answer only. Otherwise check the dated bag. Show the pair, amounts, gaps and unknowns. Flowers dye the base, "
    "Spellbubbles the highlights. Name the inferred family and explain the random shade. Ask about unclear flowers."
)
GUIDE = "https://miracleparade.com/data/hair-dye"
COST = {"Common": 30, "Uncommon": 3, "Rare": 2, "Stellar": 1}
SHADES = {"lavender": "Purple", "lilac": "Purple", "violet": "Purple", "mauve": "Purple",
          "lavendel": "Purple", "lavande": "Purple", "lavanda": "Purple", "ラベンダー": "Purple",
          "라벤더": "Purple", "薰衣草": "Purple", "薰衣草色": "Purple", "lavender hair": "Purple"}


@dataclass(frozen=True)
class Flower:
    name: str
    english: str
    colors: tuple[str, ...]
    tier: str


def _table(data, language):
    sections = {section["id"]: section["rows"] for section in data["sections"]}
    # The guide publishes quantities in prose, not numeric fields. Check the current rule before quoting a cost.
    rules = {row["fact"]["eng"]: row["value"] for row in sections["rules"]}
    cost = rules["Flowers per dye"]
    if not all(f"{amount} {tier}" in cost["eng"] for tier, amount in COST.items()):
        raise ValueError
    colors, families, pairs, flowers = {}, {}, [], {}
    for row in sections["combinations"]:
        a, b, family = (row[key]["eng"] for key in ("flowerA", "flowerB", "dye"))
        for key in ("flowerA", "flowerB"):
            colors[row[key]["eng"]] = catalogue.localized(row[key], language)
        families[family] = catalogue.localized(row["dye"], language)
        if a == b or any({a, b} == {left, right} for left, right, _ in pairs):
            raise ValueError
        pairs.append((a, b, family))
    for row in sections["flowers"]:
        item = flower_breeding._item(row, "colour")
        key, english = item["ref"], item["name"]["eng"]
        name = catalogue.localized(item["name"], language)
        groups = tuple(part.strip() for part in row["countsAs"]["eng"].split(","))
        tier = row["tier"]["eng"]
        if not key or not english or not name or key in flowers or tier not in COST or not set(groups) <= colors.keys():
            raise ValueError
        flowers[key] = Flower(name, english, groups, tier)
    if not pairs or not flowers or not all(colors.values()) or not all(families.values()) or not families.keys() <= colors.keys():
        raise ValueError
    return colors, families, pairs, flowers, catalogue.localized(cost, language)


def _family(target, colors, families):
    query = catalogue.name_key(target)
    for family, label in families.items():
        if query in map(catalogue.name_key, (family, label, colors[family])):
            return family
    return SHADES.get(query)


def _spoken(readings, flowers, colors):
    """Use a color clue for a tentative pair, never as proof of the flower's identity or tier."""
    quantities = defaultdict(set)
    clues, checks = set(), []
    for row in readings:
        query = catalogue.name_key(row.name)
        forms = {query, *catalogue.singular_forms(query)}
        matches = [key for key, flower in flowers.items()
                   if forms.intersection(map(catalogue.name_key, (key, flower.name, flower.english)))]
        if len(matches) == 1:
            quantities[matches[0]].add(row.quantity)
            continue
        check = {"name": row.name, "quantity": row.quantity, "check": "Give the exact flower name or catalogue ID."}
        if len(matches) > 1:
            check["choices"] = [flowers[key].name for key in matches]
        else:
            for color, label in colors.items():
                if any(query.startswith(catalogue.name_key(word) + " ") for word in (color, label)):
                    clues.add(color)
                    check["if_color"] = label
                    check["examples"] = [flower.name for flower in flowers.values() if color in flower.colors][:3]
                    break
        checks.append(check)
    counts, evidence = {}, {}
    for key, values in quantities.items():
        if len(values) == 1:
            counts[key] = values.pop()
            evidence[key] = {"said_now": counts[key]}
        else:
            checks.append({"name": flowers[key].name, "check": "Conflicting quantities. Check this stack."})
    return counts, evidence, clues, checks


def _side(color, flowers, counts, evidence):
    options = []
    examples = {}
    for key, flower in flowers.items():
        if color not in flower.colors:
            continue
        if key not in evidence:
            examples.setdefault(flower.tier, flower.name)
            continue
        need = COST[flower.tier]
        option = {"id": key, "name": flower.name, "tier": flower.tier, "need": need, **evidence[key]}
        if key in counts:
            option["short_by"] = max(0, need - counts[key])
        options.append(option)
    options.sort(key=lambda option: option.get("short_by", float("inf")))
    return {"checked": options, "uncounted_examples": examples, "other_flowers": "unknown"}


def _pair(a, b, family, sides, clues):
    # A two-color flower can cover either side. Never spend the same type twice.
    ready = [[option for option in sides[color]["checked"] if option.get("short_by") == 0] for color in (a, b)]
    choices = [(left, right) for left in ready[0] for right in ready[1] if left["id"] != right["id"]]
    same_tier = next((pair for pair in choices if pair[0]["tier"] == pair[1]["tier"]), None)
    if same_tier:
        status = "ready"
    elif choices:
        status = "check_mixed_rarities"
    elif all(ready):
        status = "check_second_flower_type"
    elif all(options or color in clues for options, color in zip(ready, (a, b))):
        status = "if_confirmed"
    else:
        status = "check_bag"
    result = {"family": family, "pair": [a, b], "status": status}
    if same_tier:
        result["use"] = [f'{option["need"]} × {option["name"]}' for option in same_tier]
    return result


async def plan(target, language, said_counts, planet=None, records=(), goals=(), reports=None):
    """Only the public table and language go to Miracle Parade. Chat counts stand alone."""
    langs = "eng" if language == "eng" else f"{language},eng"
    source = await catalogue.fetch("/datasets/hair-dye", langs=langs)
    if source["status"] != "ok":
        return source
    try:
        colors, families, pairs, flowers, cost = _table(source["data"], language)
    except (KeyError, TypeError, ValueError, AttributeError):
        return reference_tables.source_changed()

    answer = {
        "source": GUIDE, "salon": "Nimue's Spellbound Salon",
        "rule": "Flowers dye the base color. Spellbubbles dye highlights. The shade is random, equally likely within the family.",
        "salon_cost": cost, "per_matching_color": COST, "limit": "Up to two flower types per dye. Mixing rarities is unclear.",
        "coverage": "Each pair is a separate try. A shortfall applies to that stack only. Uncounted flowers are unknown.",
        "grow": "For a flower you need, try plan_flower_breeding with its name or color.",
    }
    family = _family(target, colors, families) if target else None
    if target and family not in families:
        return {**answer, "status": "choose_family", "families": list(families.values()),
                "action": "Which family do you mean? Try the in-game color name."}
    if family:
        answer.update(target=target, interpreted_family=families[family], interpretation="A family, never a guaranteed shade.")
    clues = set()
    if said_counts:
        counts, evidence, clues, checks = _spoken(said_counts, flowers, colors)
        answer.update(bag="This answer uses only the counts you gave now. Nothing was saved.", checks=checks)
    else:
        counts, evidence = await flower_breeding.flower_bag(
            planet, records, goals, reports, flowers, language, fetch_recipes=False)
        answer["planet"] = planet.model_dump() if planet else None
    known = {color for key in evidence for color in flowers[key].colors} | clues
    if not family and not known:
        return {**answer, "status": "need_counts", "action": "Give flower names and counts or ask for a hair color."}
    if family:
        selected = [(a, b, dye) for a, b, dye in pairs if dye == family]
    else:
        selected = [(a, b, dye) for a, b, dye in pairs if a in known and b in known]
        if not selected:
            selected = [(a, b, dye) for a, b, dye in pairs if a in known or b in known]
    needed = {color for a, b, _ in selected for color in (a, b)}
    sides = {label: _side(color, flowers, counts, evidence) for color, label in colors.items() if color in needed}
    local_clues = {colors[color] for color in clues}
    options = [_pair(colors[a], colors[b], families[dye], sides, local_clues) for a, b, dye in selected]
    order = ("ready", "if_confirmed", "check_mixed_rarities", "check_second_flower_type", "check_bag")
    options.sort(key=lambda option: order.index(option["status"]))
    return {**answer, "status": "ok", "pairs": options, "flowers_by_color": sides}
