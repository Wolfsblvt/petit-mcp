"""Trace Miracle Parade flower pairs against whole plants reported in the garden."""

from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import UTC, datetime

from . import catalogue, neighbors, reference_tables, spare
from .ingredients import bag_counts_at, compare_stock
from .planning import goals_for_planet

TITLE = "Breed flowers and check my parents"
DESCRIPTION = (
    "How do I start breeding flowers? Which flowers do I need for a purple one, and do I already have the parents? "
    "Pass target as a flower, color or catalogue ID, and language for game names. Show all choices for a color. "
    "Omit target to check which new colors your whole plants in the garden can breed. "
    "Give plants_in_bed as flower catalogue IDs and whole-plant counts; saved bag counts are picked flowers only. "
    "Omit planet for the only saved planet. "
    "Explain dates, reservations, unknown counts, seed purchases and pairs in order. "
    "Give beginner bed steps even when counts are unknown. "
    "Breeding can take several tries."
)
GUIDE = "https://miracleparade.com/data/flower-breeding"
NOTE = "Community guide. Breeding can take several tries. Check seed stock and unlocks in game."
BED_GUIDANCE = (
    "Community planting guidance: plant two flowers of the same species next to each other, leave an empty space beside them, "
    "and water both flowers each day. A new color may grow in the open space on a later day; this is a chance, not a schedule. "
    "Picked flowers in the bag are not whole plants and do not count as breeding parents. "
    "A whole-flower transplant is another route; the HoYoLAB source is from Final Beta, so check the current game. "
    "Grow a spare before picking a rare color for gifts or dye. The plant can still breed after picking, "
    "but its color may revert. "
)
BED_GUIDANCE_DE = (
    "Pflanze zwei Blumen derselben Art nebeneinander, lass daneben ein Feld frei und gieße beide täglich. "
    "Auf dem freien Feld kann später eine neue Farbe wachsen. Wann das klappt, ist Glückssache. "
    "Für die Zucht brauchst du ganze Pflanzen. Gepflückte Blüten im Rucksack zählen nicht. "
    "Du kannst eine ganze Pflanze umsetzen. Der HoYoLAB-Artikel stammt aus der letzten Beta. Prüfe das im Spiel. "
    "Zieh erst eine zweite Pflanze heran, bevor du eine seltene Farbe für Geschenke oder Haarfarbe pflückst. "
    "Die Pflanze kann sich danach weiter kreuzen, aber ihre Farbe kann sich zurückbilden. "
)
BED_SOURCES = (
    "https://gamewith.jp/petitplanet/582799 · https://wiki.biligame.com/xbgd/%E6%9D%82%E4%BA%A4 · "
    "https://www.hoyolab.com/article/46890496"
)
GENERIC_FLOWER_WORDS = {"flower", "flowers", "blume", "blumen"}
GERMAN_BLUE_FORMS = {"blaue", "blauer", "blaues", "blauen", "blauem"}

SEED_ONLY = "Starting color. It grows from seeds, and the guide lists no pair that breeds it."
HEXIA_SEED_PAGES = {
    "forage.52061": "https://starnook.ccslemon.com/items/yellow-bellflower-seeds?lang=en",
    "forage.50217": "https://starnook.ccslemon.com/items/teal-bellflower-seeds?lang=en",
}


def _unlisted_seed(key, shop_checked, language):
    if language == "deu":
        status = "Kein veröffentlichtes Shopangebot gefunden." if shop_checked else "Shopangebote konnten nicht geprüft werden."
        transplant = "Wenn du im Sternenmeer eine ganze Pflanze findest, prüfe, ob du sie ausgraben und zu Hause einpflanzen kannst."
        hexia = "Diese Samen können in Hexias Starsea-Voyage-Überraschungstruhe sein. Der Fund ist nicht garantiert."
    else:
        status = "No published shop listing found." if shop_checked else "Shop listings could not be checked."
        transplant = "If you find a whole plant on a Starsea outing, check whether you can dig it up and replant it at home."
        hexia = "StarNook lists these seeds as a chance find in Hexia's Starsea Voyage Surprise Chest, not a guaranteed drop."
    source = HEXIA_SEED_PAGES.get(key)
    return f"{status} {transplant}" + (f" {hexia} {source}" if source else "")


@dataclass(frozen=True)
class Flower:
    name: str
    english: str
    seed: str | None
    seed_english: str | None


def _item(row, key):
    items = row[key]
    if len(items) != 1 or not isinstance(items[0], dict):
        raise ValueError
    return items[0]


def _guide(table: dict, language: str):
    sections = {section["id"]: section["rows"] for section in table["sections"]}
    flowers = {}
    for row in sections["colours"]:
        item = _item(row, "colour")
        key = item["ref"]
        english = item["name"]["eng"]
        name = catalogue.localized(item["name"], language)
        if not all(isinstance(value, str) and value.strip() for value in (key, name, english)) or key in flowers:
            raise ValueError
        seed = _item(row, "seed")["name"] if row.get("seed") else {}
        sold = row.get("obtained", {}).get("eng") == "Seeds" or bool(seed)
        seed_name = (catalogue.localized(seed, language) or name) if sold else None
        flowers[key] = Flower(name, english, seed_name, seed.get("eng"))
    pairs = defaultdict(list)
    for row in sections["pairs"]:
        result, first, second = (_item(row, field)["ref"] for field in ("result", "parentA", "parentB"))
        if not {result, first, second} <= flowers.keys():
            raise ValueError
        if not flowers[result].seed:
            pairs[result].append((first, second))
    if not flowers or not pairs:
        raise ValueError
    return flowers, pairs


def _matches(target: str, flowers: dict[str, Flower]) -> list[str]:
    query = catalogue.name_key(target)
    words = query.split()
    specific_words = ["blau" if word in GERMAN_BLUE_FORMS else word
                      for word in words if word not in GENERIC_FLOWER_WORDS]
    if specific_words and specific_words != words:
        query = " ".join(specific_words)
    words = query.split()
    exact, partial, loose = [], [], []
    for key, flower in flowers.items():
        names = [catalogue.name_key(name) for name in (flower.name, flower.english)]
        if query == key or query in names:
            exact.append(key)
        elif any(query in name for name in names):
            partial.append(key)
        elif words and any(all(catalogue.name_key(word) in name for word in words) for name in names):
            loose.append(key)
    return exact or partial or loose


async def flower_bag(planet, records, goals, reports, flowers, language, *, fetch_recipes=True):
    """Use the same open-goal allocation as the bag review, without sending any goal or stack IDs."""
    current, future = bag_counts_at(records, datetime.now(UTC))
    stock, evidence = {}, {}
    for row in current:
        key = row["item_id"]
        flower = flowers.get(key)
        aliases = [flower.name, flower.english] if flower else []
        gift = reports.after_count(key, row.get("name"), row["observed_at"], aliases=aliases) if row["quantity"] else None
        if flower:
            evidence[key] = {"quantity": row["quantity"], "counted_at": row["observed_at"]}
            if gift:
                evidence[key].update(check="recount_after_gift", gift=gift)
        if not gift:
            stock[key] = row["quantity"]
    for row in future:
        key = row["item_id"]
        if key in flowers:
            evidence[key] = {"quantity": row["quantity"], "counted_at": row["observed_at"], "check": "future_count"}
    counts = {key: stock[key] for key in flowers if key in stock}

    selected = goals_for_planet(goals, planet.uid, planet.server, []) if planet else []
    cards, slots = {}, {}
    if not counts:
        return counts, evidence
    if fetch_recipes and any(goal.get("crafts") for goal in selected):
        items, _ = await neighbors.public_gift_corpus(language)
        cards, slots = spare.public_requirements(items, {row["item_id"] for row in current}, language)
    needs, unchecked = spare.commitments(selected, {}, cards, slots, {}, language)
    uncertain = any(row.get("issue") == "incomplete_requirements" for row in unchecked)
    reserved = Counter()
    if needs:
        for slot in compare_stock(needs, stock)["slots"]:
            reserved.update(slot["use"])
    for key, quantity in counts.items():
        evidence[key]["reserved"] = reserved[key]
        if uncertain:
            evidence[key]["check"] = "check_open_recipe_requirements"
        else:
            counts[key] = quantity - reserved[key]
            evidence[key]["available"] = counts[key]
    if uncertain:
        counts.clear()
    return counts, evidence


def _path(target, flowers, pairs, counts):
    """Walk dependencies once. Parents can be reused across crosses, but a self-pair needs two."""
    order, chosen, visiting = [], {}, set()

    def visit(key):
        if key in visiting:
            raise ValueError
        if key in order:
            return
        visiting.add(key)
        if key in pairs:
            def shortage(pair):
                return sum(max(0, need - counts.get(parent, 0)) for parent, need in Counter(pair).items())

            chosen[key] = min(pairs[key], key=shortage)
            for parent in chosen[key]:
                visit(parent)
        visiting.remove(key)
        order.append(key)

    visit(target)
    required = {target: 1}
    for key in reversed(order):
        if key in chosen and counts.get(key, 0) < required.get(key, 0):
            for parent, amount in Counter(chosen[key]).items():
                required[parent] = max(required.get(parent, 0), amount)
    return [(key, required[key], chosen.get(key)) for key in order if key in required]


async def plan(target, language, planet, records, goals, reports, plants_in_bed=None):
    langs = "eng" if language == "eng" else f"{language},eng"
    source = await catalogue.fetch("/datasets/flower-breeding", langs=langs)
    if source["status"] != "ok":
        return source
    try:
        flowers, pairs = _guide(source["data"], language)
    except (KeyError, TypeError, ValueError, AttributeError):
        return reference_tables.source_changed()

    plants_in_bed = plants_in_bed or {}
    unknown_plants = plants_in_bed.keys() - flowers.keys()
    if unknown_plants:
        return {"status": "invalid_plants_in_bed", "unknown_ids": sorted(unknown_plants),
                "message": "plants_in_bed accepts only flower catalogue IDs from this guide."}
    _, evidence = await flower_bag(planet, records, goals, reports, flowers, language)
    guidance = BED_GUIDANCE_DE if language == "deu" else BED_GUIDANCE
    answer = {"source": GUIDE, "note": NOTE, "planting_guidance": guidance + BED_SOURCES,
              "planet": planet.model_dump() if planet else None}

    def describe(key):
        return {"id": key, "name": flowers[key].name,
                "picked_in_bag": evidence.get(key, {"check": "uncounted"}),
                **({"plants_in_bed": plants_in_bed[key]} if key in plants_in_bed else {})}

    if target is None:
        ready, used = [], set()
        for result, options in pairs.items():
            if plants_in_bed.get(result, 0) > 0:
                continue
            for pair in options:
                if all(plants_in_bed.get(key, 0) >= needed for key, needed in Counter(pair).items()):
                    ready.append({"result": describe(result), "parents": list(pair)})
                    used.update(pair)
        return {**answer, "status": "ok" if ready else "no_confirmed_pairs", "can_breed": ready,
                "parents": [describe(key) for key in flowers if key in used],
                "coverage": "Only whole plants explicitly reported in the garden qualify. Picked flowers in the bag do not confirm a parent pair."}

    matches = _matches(target, flowers)
    if not matches:
        return {**answer, "status": "no_match", "action": "Try the in-game flower name or a color."}
    try:
        routes = [_path(key, flowers, pairs, plants_in_bed) for key in matches]
    except ValueError:
        return reference_tables.source_changed()
    seeds = {key for route in routes for key, needed, _ in route
             if flowers[key].seed and plants_in_bed.get(key, 0) < needed}
    offers = {}
    if seeds:
        shop, listings = await reference_tables.read_shops(language)
        answer["shops"] = shop
        for key in seeds:
            flower = flowers[key]
            if flower.seed_english:
                offers[key] = [listing.offer() for listing in listings if not listing.temporary
                               and catalogue.name_key(listing.english_name) == catalogue.name_key(flower.seed_english)]

    plans = []
    for route in routes:
        steps = []
        for key, needed, pair in route:
            step = {**describe(key), "needed": needed}
            if key in plants_in_bed:
                step["short_by"] = max(0, needed - plants_in_bed[key])
            if flowers[key].seed:
                step["seed"] = flowers[key].seed
                step["origin"] = SEED_ONLY
                if key in seeds:
                    step["offers"] = offers.get(key, [])
                    if not step["offers"]:
                        step["seed_source"] = _unlisted_seed(key, answer["shops"]["status"] == "ok", language)
            if plants_in_bed.get(key, 0) >= needed:
                step["action"] = "use_garden_plants"
            elif flowers[key].seed:
                if step["offers"]:
                    step["action"] = "buy_seeds" if key in plants_in_bed else "check_before_buying"
                else:
                    step["action"] = "check_plant_or_seed_sources"
            elif pair:
                step.update(action="breed" if key in plants_in_bed else "check_before_breeding", parents=list(pair))
                if len(pairs[key]) > 1:
                    step["other_pairs"] = [[flowers[parent].name for parent in option]
                                           for option in pairs[key] if option != pair]
            else:
                step["action"] = "no_pair_listed"
            steps.append(step)
        plans.append({"target": route[-1][0], "steps": steps})
    return {**answer, "status": "choose_flower" if len(plans) > 1 else "ok", "plans": plans}
