"""Use catalogue gift preferences to help a player choose what to bring on a visit."""

import asyncio
from collections import Counter
from datetime import UTC, date, datetime
import re

from pydantic import BaseModel

from . import bag_names, catalogue, cooking_progress, ingredient_groups, neighbor_reports, recipe_book, recipes, reference_tables, sample, shared_files, starting, visits
from .collection import Name
from .harvest import ConflictingHarvest
from .ingredients import PlanetRole, compare_stock, reserve_checks

VISIT_GIFT_LIMIT = 5
VISIT_DESCRIPTION = """What gift does this Neighbor like? Look one up by the name the player uses, including shopkeepers
and other planet staff: who they are, birthday, encounter, voyage skills, secret recipe, BFF outfit, listed gifts, category
clues and their next Bond requirement. pastimes answers what they do all day and at which hours, for a player who can't
find them. Uses dated bag counts and gift reports on the selected planet. Give planet when several are saved.
Report counted gifts with their dates and keep the player's reactions beside public preferences.
If the player mentions an actual gift they just gave, pass its name and any reaction as gift_given. Use that reaction as player evidence even for unlisted gifts. Say nothing was saved by this lookup
and offer to remember it. Use record_neighbor_visit only on request, with the reaction in note.
Only pass explicitly requested public candidate IDs for item trait lookups. Keep positive and negative category
clues together. A gift absent from the public list can still have a player-reported reaction.
Pass bond_level for a current player report for this answer only."""
NO_GIFT_TASTES = ("None in the game data. This character is not one of the residents with gift tastes. Say so, and do not guess a dish, "
                  "color or material. A gift the player saw go well is the only lead.")
UNMATCHED_NAMES = 12
PREFERENCES = {"loved": "lovedGifts", "liked": "likedGifts", "disliked": "dislikedGifts"}
HINT_CATEGORIES = {
    "color": {"black", "blue", "brown", "green", "multicolored items", "orange", "red", "teal", "white", "yellow"},
    "material": {"bamboo", "glass", "metal", "natural fibers", "plastic", "stone", "wood"},
    "style": {"classic styles", "sporty styles"},
    "type": {"bathtubs", "glasses", "headwear", "laptops", "plush toys", "slippers"},
    "dish type": {"desserts", "drinks", "grilled food", "stews"},
}
HINT_ALIASES = {"multicolor": "multicolored items", "natural fiber": "natural fibers", "classic": "classic styles",
                "sporty": "sporty styles", "bathtub": "bathtubs", "laptop": "laptops", "plush toy": "plush toys",
                "dessert": "desserts", "drink": "drinks", "grilled dish": "grilled food", "grilled dishes": "grilled food",
                "stew": "stews"}
# Published traits whose readable likes use another word.
TASTE_WORDS = {"creature:aquatic-creature": ("fish",)}
INGREDIENT_HINTS = {
    "fish": "dishes containing fish",
    "freshwater fish": "dishes containing fish",
    "saltwater fish": "dishes containing fish",
    "seafood": "dishes containing seafood",
    "crab": "dishes containing seafood",
    "lobster": "dishes containing seafood",
    "sea urchin": "dishes containing seafood",
    "shellfish": "dishes containing seafood",
    "shrimp": "dishes containing seafood",
    # A dish whose required slot is a whole fruit class. Named fruits and "Fruit / Flower" stay unmatched.
    "fruit": "fruit dishes",
    "red fruit": "fruit dishes",
    "yellow fruit": "fruit dishes",
    "green fruit": "fruit dishes",
    "blue fruit": "fruit dishes",
}


class GiftGiven(BaseModel):
    """A gift and reaction from this conversation, for the current answer only."""

    gift: Name
    reaction: Name | None = None


def category_hints(slug: str) -> dict | None:
    """Use the same dated community notes as Planet Journal, never for packing."""
    notes = shared_files.read("gift-hints.json")
    if row := notes["neighbors"].get(slug):
        return {**row, "checked": row.get("checked", notes["checked"]), "sources": [notes["guide"], notes["wiki"] + slug + "/"],
                "coverage": "Dated community guide notes. Empty means unknown. Never infer an individual item's reaction from a category."}
    return None


def preferences_for(entry):
    """Keep conflicting reactions visible when the source lists an item more than once."""
    if not isinstance(entry, dict) or entry.get("kind") != "neighbor":
        return None
    refs = []
    preferences = {}
    for preference, field in PREFERENCES.items():
        rows = entry.get(field)
        if rows is None:
            continue
        if not isinstance(rows, list) or any(not isinstance(row, dict) or not isinstance(row.get("id"), str) for row in rows):
            return None
        for row in rows:
            refs.append(row)
            preferences.setdefault(row["id"], set()).add(preference)
    return refs, preferences


def category_matches(traits: dict, hints: dict) -> dict:
    """Compare documented traits with exact guide categories without assigning a reaction."""
    def category_key(label: str) -> str:
        key = catalogue.name_key(label)
        return HINT_ALIASES.get(key, key)

    matches = {}
    for field, categories in HINT_CATEGORIES.items():
        for token in re.split(r"[,·;]", traits.get(field, "")):
            category = category_key(token)
            if category in categories:
                matches.setdefault(category, field)
    for slot in traits.get("ingredients", "").split("+"):
        # Match complete required slot labels so alternatives do not imply an ingredient.
        ingredient = re.sub(r" \((?:common|uncommon|rare|stellar)\)$", "", catalogue.name_key(slot))
        if hint := INGREDIENT_HINTS.get(ingredient):
            matches[hint] = "ingredients"
    return {direction: [{"hint": hint, "trait": matches[key]} for hint in hints[direction]
                        if (key := category_key(hint)) in matches]
            for direction in ("likes", "avoids")}


def catalogue_hints(entry: dict) -> dict:
    facts = neighbor_profile(entry, "eng").get("facts", {})
    return {direction: [part.strip() for part in re.split(r"[,·;]", facts.get(label, "")) if part.strip()]
            for direction, label in (("likes", "also likes"), ("avoids", "also dislikes"))}


def taste_tags(entry: dict) -> dict[str, list[str]]:
    """The traits the catalogue publishes as liked or disliked, such as color:yellow. Some Neighbors list only these."""
    tags = {}
    for direction, field in (("likes", "likedTags"), ("avoids", "dislikedTags")):
        value = entry.get(field)
        value = value.get("value") if isinstance(value, dict) else None
        tags[direction] = [tag for tag in value if isinstance(tag, str) and ":" in tag] if isinstance(value, list) else []
    return tags


def with_trait_matches(matches: dict, tastes: dict, tags: dict[str, str]) -> dict:
    """Add published traits the item carries, such as a potato counting as a yellow vegetable, once per like."""
    def key(label: str) -> str:
        label = catalogue.name_key(label)
        return HINT_ALIASES.get(label, label)

    joined = {}
    for direction in ("likes", "avoids"):
        rows = list(matches[direction])
        seen = {key(row["hint"]) for row in rows}
        for tag in tastes[direction]:
            hint = tag.split(":", 1)[1].replace("-", " ")
            if tag in tags and key(hint) not in seen:
                rows.append({"hint": hint, "trait": tags[tag]})
        joined[direction] = rows
    return joined


async def public_gift_corpus(language: str, *, kinds: tuple[str, ...] = ("furniture", "clothing", "recipe", "forage",
                                                                          "item", "crop", "critter")) -> tuple[dict, list]:
    """Fetch fixed public collections, independently of any player's bag or roster."""
    items, sources = {}, []
    langs = language if language == "eng" else f"{language},eng"
    tables = await asyncio.gather(*(catalogue.fetch(f"/{kind}", langs=langs) for kind in kinds))
    for kind, result in zip(kinds, tables, strict=True):
        rows = result.get("data")
        source = {key: result[key] for key in ("source", "status", "observed_at", "retry_after") if key in result}
        source["kind"] = kind
        if result["status"] == "ok":
            if isinstance(rows, list) and all(isinstance(row, dict) and isinstance(row.get("id"), str)
                                              and row.get("kind") == kind for row in rows):
                items.update((row["id"], row) for row in rows)
                source["trait_fields"] = sorted({field for row in rows for field in catalogue.gift_traits(row, "eng")})
            else:
                source["status"] = "source_schema_changed"
        sources.append(source)
    return items, sources


def bag_category_evidence(records, reports, corpus, language, hints, source_hints, reactions, tastes):
    """Compare positive dated stock locally; never turn a clue into an allocation."""
    from .gift_finder import item_tags  # The item-first lookup builds on this module, so read its traits lazily.

    items, sources = corpus
    candidates, unmatched = [], []
    for count in records:
        key = count["item_id"]
        reaction = reactions.get(key, "unknown")
        if count["quantity"] <= 0 or (key not in items and reaction not in {"disliked", "conflicting"}):
            continue
        item = items.get(key, {"id": key})
        traits = catalogue.gift_traits(item, "eng")
        guide = category_matches(traits, hints) if hints else {"likes": [], "avoids": []}
        published = with_trait_matches(category_matches(traits, source_hints), tastes, item_tags(item))
        if not any((*guide.values(), *published.values())) and reaction not in {"disliked", "conflicting"}:
            if reaction == "unknown":
                unmatched.append(catalogue.localized(item.get("name"), language) or key)
            continue
        choice = {**catalogue.item_summary(item, language), "quantity": count["quantity"],
                  "counted_at": count["observed_at"], "count_source": count.get("source", "player_report"),
                  "exact_reaction": reaction, "catalogue_traits": catalogue.gift_traits(item, language),
                  "category_hint_matches": guide, "catalogue_category_matches": published}
        choice["plausible"] = (reaction not in {"disliked", "conflicting"}
                               and bool(guide["likes"] or published["likes"])
                               and not (guide["avoids"] or published["avoids"]))
        check_gift_count(choice, reports)
        candidates.append(choice)
    candidates.sort(key=lambda row: (not row["plausible"], "recount" in row, row.get("name") or row["id"]))
    observed_fields = {field for source in sources for field in source.get("trait_fields", [])}
    supported = set().union(*(categories for field, categories in HINT_CATEGORIES.items() if field in observed_fields))
    if "ingredients" in observed_fields:
        supported.update(INGREDIENT_HINTS.values())
    carried = {tag for item in items.values() for tag in item_tags(item)}
    for tag in {*tastes["likes"], *tastes["avoids"]} & carried:
        label = tag.split(":", 1)[1].replace("-", " ")
        supported |= {label, f"{label} clothes", *TASTE_WORDS.get(tag, ())}
    uncovered = sorted({hint for group in (hints or {}, source_hints) for direction in ("likes", "avoids")
                        for hint in group.get(direction, [])
                        if HINT_ALIASES.get(catalogue.name_key(hint), catalogue.name_key(hint)) not in supported})
    # Without this, a reply that names one stack reads as if the rest of the bag was never counted.
    others = {"also_counted_without_a_clue": sorted(unmatched)[:UNMATCHED_NAMES],
              **({"more_without_a_clue": len(unmatched) - UNMATCHED_NAMES} if len(unmatched) > UNMATCHED_NAMES else {})} if unmatched else {}
    return {"category_candidates": candidates, **others, "category_reference": sources,
            "catalogue_category_hints": source_hints,
            "unsupported_category_hints": uncovered,
            "category_coverage": "Only documented color, material, style, type, dish type, counts-as groups and required ingredient labels are compared. "
                                 "Other categories and missing traits remain unknown. Clues do not confirm reactions or reserve stock."}


def neighbor_profile(entry: dict, language: str) -> dict:
    """Project public encounter and profile facts from the already-fetched entry."""
    profile = {}
    if isinstance(about := catalogue.localized(entry.get("description"), language), str):
        profile["about"] = about
    galaxy = entry.get("galaxy")
    if isinstance(galaxy, dict) and isinstance(galaxy.get("value"), str):
        profile["galaxy"] = galaxy["value"]
    unlock = entry.get("unlock")
    if isinstance(unlock, dict):
        if value := catalogue.localized(unlock.get("value"), language):
            profile["encounter"] = value
    relevant = {"role", "also likes", "also dislikes", "bff outfit", "secret recipe",
                "voyage skills", "luca fruit", "seasonal neighbor", "favorite home style"}
    facts = {}
    rows = entry.get("extra")
    if isinstance(rows, list):
        for row in rows:
            if not isinstance(row, dict):
                continue
            label = catalogue.localized(row.get("label"), "eng")
            value = catalogue.localized(row.get("value"), language)
            if isinstance(label, str) and label.casefold() in relevant and isinstance(value, str) and value.strip():
                facts[label.casefold()] = value
    if facts:
        profile["facts"] = facts
    if catalogue.field_value(entry, "giftProfile") == "none":
        profile["gift_tastes"] = NO_GIFT_TASTES
    return profile


async def gift_names(refs: list[dict], language: str, *, practice: bool) -> dict:
    """Sample gift references include their own names and must stay off the public catalogue."""
    if practice:
        return {ref["id"]: catalogue.item_summary(ref, language) for ref in refs}
    return await catalogue.describe_items(refs, language)


async def named_entry(said: str, language: str) -> tuple[str, dict]:
    """Read one public entry by its slug, or by the name a player uses in their language or English."""
    slug = catalogue.name_key(said)
    result = await catalogue.detail("neighbor", slug, language) if catalogue.SEGMENT.fullmatch(slug) else {"status": "not_found"}
    if result["status"] != "not_found":
        return slug, result
    reference, by_name, _ = await neighbor_index(language)
    if reference["status"] != "ok":
        return slug, reference
    slugs = {entry.get("slug") for entry, _ in by_name.get(slug, [])}
    if len(slugs) == 1 and (known := slugs.pop()):
        return known, await catalogue.detail("neighbor", known, language)
    names = {catalogue.localized(entry.get("name"), language) for rows in by_name.values() for entry, _ in rows}
    return slug, {"status": "not_found", "source": catalogue.SOURCE, "listed_neighbors": sorted(names - {None}),
                  "coverage": "No listed Neighbor has this name. Ask the player which one they mean."}


async def visit(slug: str, language: str, candidates: list[str] | None, *,
                bag: list[dict] = (), gift_reports: visits.GiftReports | None = None) -> dict:
    plan, _ = await _visit_and_tastes(slug, language, candidates, bag=bag, gift_reports=gift_reports)
    return plan


def visit_bond(name: str, person: dict | None, saved: list[dict], level: int | None = None) -> dict:
    """Resolve the same dated Bond evidence for catalogue and bag-based visits."""
    person = person or {}
    keys = {catalogue.name_key(name)} | {catalogue.name_key(person.get(field)) for field in ("name", "id", "slug")}
    return neighbor_reports.bond_reading(keys, saved, datetime.now(UTC), level=level)


async def _visit_and_tastes(slug: str, language: str, candidates: list[str] | None, *,
                           bag: list[dict] = (), gift_reports: visits.GiftReports | None = None) -> tuple[dict, dict]:
    """The visit answer, and beside it the published traits a counted bag can be compared with."""
    unknown = {"likes": [], "avoids": []}
    practice = sample.sample_active.get() and slug.startswith("sample-")
    if practice:
        result = sample.resident_guide(slug)
    else:
        slug, result = await named_entry(slug, language)
    if result["status"] != "ok":
        if not practice and result["status"] in {"source_unavailable", "rate_limited"} and (hints := category_hints(slug)):
            return {**result, "category_hints": hints,
                    "coverage": "Only dated community category hints are available. Exact gift reactions and bag choices are unconfirmed."}, unknown
        return result, unknown
    entry = result.pop("data")
    parsed = preferences_for(entry)
    if parsed is None:
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}, unknown
    refs, preferences = parsed
    profile = neighbor_profile(entry, language)
    hints = None if practice else category_hints(entry.get("slug", slug))
    source_hints = None
    public_candidates = []
    if not practice and candidates is not None:
        # Explicit public item lookups can describe unlisted candidates. Journal gift planning
        # never passes its private recorded bag here.
        public_candidates = [key for key in dict.fromkeys(candidates) if catalogue.PUBLIC_ITEM.fullmatch(key)]
        if public_candidates:
            facts = (profile if language == "eng" else neighbor_profile(entry, "eng")).get("facts", {})
            source_hints = {direction: [part.strip() for part in re.split(r"[,·;]", facts.get(label, "")) if part.strip()]
                            for direction, label in (("likes", "also likes"), ("avoids", "also dislikes"))}
            # Always resolve the complete public list. Requests must stay the same with or without a saved bag.
            extra_refs = [{"id": key} for key in public_candidates if key not in preferences]
            descriptions = await catalogue.describe_items(refs + extra_refs, language, include_gift_traits=True)
    if not public_candidates:
        descriptions = await gift_names(refs, language, practice=practice)
    ranked = {key: [] for key in (*PREFERENCES, "conflicting", "unlisted")}
    for key in dict.fromkeys(preferences if candidates is None else candidates):
        info = dict(descriptions.get(key, {"id": key}))
        comparison_traits = info.pop("comparison_traits", info.get("catalogue_traits", {}))
        if hints and comparison_traits:
            matches = category_matches(comparison_traits, hints)
            if any(matches.values()):
                info["category_hint_matches"] = matches
        if source_hints and comparison_traits:
            matches = category_matches(comparison_traits, source_hints)
            if any(matches.values()):
                info["catalogue_category_matches"] = matches
        labels = preferences.get(key, set())
        if len(labels) == 1:
            preference, = labels
        else:
            preference = "conflicting" if labels else "unlisted"
        if preference == "unlisted" and not info.get("name") and not info.get("catalogue_traits"):
            info = {"id": key}
        ranked[preference].append(info)
    best = ranked["loved"] or ranked["liked"]
    bag_matches = []
    if bag:
        counts = {row["item_id"]: row for row in bag if row["quantity"] > 0}
        for key, reactions in preferences.items():
            count = counts.get(key)
            if count is None or reactions not in ({"loved"}, {"liked"}):
                continue
            reaction, = reactions
            gift = {"id": key, "name": descriptions[key]["name"], "reaction": reaction,
                    "quantity": count["quantity"], "counted_at": count["observed_at"]}
            if gift_reports:
                check_gift_count(gift, gift_reports)
            bag_matches.append(gift)
    return {**result, "neighbor": catalogue.item_summary(entry, language),
            "neighbor_profile": profile,
            "catalogue_category_hints": catalogue_hints(entry) if not practice else {"likes": [], "avoids": []},
            "category_hints": hints,
            "birthday": (entry.get("birthday") or {}).get("value"), "gifts": ranked,
            "suggestion": best[0] if best else None,
            "selection": "player-supplied candidates" if candidates is not None else "catalogue-listed gifts",
            **({"bag_gifts": bag_matches} if bag else {}),
            "coverage": "Reference preferences and public profile facts for the named Neighbor. Category preferences do not establish individual reactions. "
                        "Unlisted means the public table gives no individual reaction. Check today's gift eligibility in game."}, unknown if practice else taste_tags(entry)


def visit_names(slug: str, plan: dict) -> tuple[str, ...]:
    """Use only the requested name and exact identities returned by the public guide."""
    person = plan.get("neighbor") or {}
    return tuple(dict.fromkeys(value.strip().casefold() for value in (slug, person.get("name"), person.get("slug"), person.get("id")) if value))


def visit_journal(plan: dict, role: PlanetRole | None, choice: dict | None, bag: list[dict],
                  history: dict, gift_given: GiftGiven | None) -> dict:
    """Bring journal evidence beside the public lookup and describe a possible explicit save."""
    matches = plan.pop("bag_gifts", [])
    personal = dict(choice) if choice else {"status": "no_planet"}
    if role:
        gifts, gift_days = history.get("visits", []), history.get("gift_days", [])
        bag_status = "no_counts"
        if bag:
            bag_status = "preferences_unavailable" if plan["status"] != "ok" else "matched" if matches else "no_listed_gift"
        personal.update(status="saved" if bag or gifts or gift_days else "nothing_saved",
                        planet=role.model_dump(), bag_gifts=matches, bag_status=bag_status,
                        gifts=gifts, gift_days=gift_days)
        if bag_status == "no_listed_gift":
            latest = max(row["observed_at"] for row in bag)
            personal["bag_note"] = (f"The saved bag was checked. None of its {len(bag)} counted items is a listed loved or liked gift "
                                    f"(latest count {latest}). plan_neighbor_gift_from_journal compares the bag with their category tastes.")
        if history.get("next_offset") is not None or history.get("next_gift_day_offset") is not None:
            personal["more_gifts"] = "Read list_neighbor_visits with the saved Neighbor name for older entries."
    if gift_given:
        personal["gift_given"] = {"source": "player report in this conversation", **gift_given.model_dump(exclude_none=True),
                                  "saved_by_lookup": False}
        if role:
            person = plan.get("neighbor") or {}
            arguments = {**role.model_dump(), "gift": gift_given.gift}
            if name := person.get("name"):
                arguments["name"] = name
            if gift_given.reaction:
                arguments["note"] = gift_given.reaction
            personal["save_gift"] = {"tool": "record_neighbor_visit", "arguments": arguments,
                                     "action": "Offer to remember the gift. On request, use the Neighbor name and "
                                               "the reported time or local date and time zone."}
    return {**plan, "visit_journal": personal}


async def pastimes(neighbor_id: str, language: str) -> dict:
    """What one resident tends to do outside. Pastimes with fixed hours come first, as they help to plan a visit."""
    url = "https://miracleparade.com/data/neighbor-routines"
    guide = await catalogue.fetch("/datasets/neighbor-routines", langs="eng" if language == "eng" else f"{language},eng")
    if guide["status"] != "ok":
        return {"status": guide["status"], "url": url}
    sections = guide["data"].get("sections") if isinstance(guide["data"], dict) else None
    if not isinstance(sections, list):
        return {"status": "source_schema_changed", "url": url}
    section = next((part for part in sections if part.get("id") == neighbor_id.replace(".", "-")), None)
    if not section:
        return {"status": "not_listed", "url": url, "note": "Shopkeepers have no published pastimes."}
    timed, anytime = [], []
    for row in section.get("rows", []):
        entry = {field: value for field in ("activity", "hours", "likes", "avoids", "early", "close")
                 if (value := catalogue.localized(row.get(field), language))}
        if "activity" not in entry:
            continue
        has_hours = bool(re.search(r"\d", catalogue.localized(row.get("hours"), "eng") or ""))
        (timed if has_hours else anytime).append(entry)
    return {"status": "ok", "url": url, "observed_at": guide.get("observed_at"), "at_set_hours": timed[:6], "any_time": anytime[:4],
            "more": max(0, len(timed) - 6) + max(0, len(anytime) - 4),
            "note": "Tendencies in game time, not a timetable. likes and avoids are weather. early and close say how often, "
                    "at a new and at a close friendship. The table doesn't say where on the planet it happens."}


def check_gift_count(gift: dict, reports: visits.GiftReports) -> None:
    """Keep the original quantity visible and flag a later matching gift on the choice itself."""
    if gifted := reports.after_count(gift["id"], gift.get("name"), gift["counted_at"]):
        gift.update(gifted)
        gift["recount"] = f"Recount {gift.get('name') or gift['id']} before packing. A matching gift may have used this stack."


def repeat_evidence(gift: dict, last: dict | None) -> dict:
    """Distinguish a known repeat from a match to only some possible last gifts."""
    if not last:
        return {"repeats_last_reported_gift": False}
    labels = {catalogue.name_key(gift.get(field)) for field in ("id", "name")}
    matches = [catalogue.name_key(report["gift"]) in labels for report in last.get("possible_gifts", [last])]
    result = {"repeats_last_reported_gift": all(matches)}
    if any(matches) and not all(matches):
        result["may_repeat_last_reported_gift"] = True
    return result


def could_repeat(gift: dict) -> bool:
    return bool(gift.get("repeats_last_reported_gift") or gift.get("may_repeat_last_reported_gift"))


def last_gift_for(history: dict | None, name: str | None) -> dict | None:
    """Use the same case-insensitive displayed-name key as the visit journal."""
    return (history or {}).get((name or "").strip().casefold())


def gift_rank(gift: dict, last: dict | None, surplus: int) -> tuple:
    """Prefer usable surplus and variety; a reaction alone does not price scarcity."""
    return ("recount" in gift, -surplus, could_repeat(repeat_evidence(gift, last)), gift["reaction"] != "loved")


def distinct_gift_options(choices: list[dict], default_id: str | None = None) -> dict:
    """Offer distinct swaps that preserve the same shared-stock allocation."""
    usable = [gift for gift in choices if "recount" not in gift]
    if not usable:
        return {}
    options = {}
    default = next((gift for gift in usable if gift["id"] == default_id), None) if default_id else usable[0]
    surplus = usable[0]
    if could_repeat(surplus):
        varied = next((gift for gift in usable if not could_repeat(gift)), None)
        if varied is not None:
            options.update(variety_first=varied, surplus_first=surplus)
    default_price = default.get("normal_sell_price") if default else None
    affordable = next((gift for gift in sorted(
        usable, key=lambda row: (row.get("normal_sell_price", float("inf")),
                                 row.get("reaction") != "loved", -row.get("usable_quantity", 0), row["id"]))
                       if type(default_price) is int and type(gift.get("normal_sell_price")) is int
                       and gift["normal_sell_price"] < default_price and gift["id"] != default_id), None)
    if affordable is not None:
        affordable = {**affordable, "normal_sale_value_forgone": affordable["normal_sell_price"],
                      "remaining_after_substitution": affordable.get("remaining_if_substituted",
                                                                        affordable.get("quantity", 0) - 1)}
        options["affordable_first"] = affordable
    return {"gift_options": options} if options else {}


async def normal_gift_prices(item_ids: set[str], language: str) -> dict[str, int]:
    """Read public normal sale values without making the player's recorded counts part of the lookup."""
    if not item_ids:
        return {}
    try:
        reading = await catalogue.held_items(item_ids, language)
    except Exception:
        return {}
    if reading.get("status") != "ok":
        return {}
    return {item_id: price for item_id, item in reading.get("items", {}).items()
            if (price := starting.normal_unit_price(item)) is not None}


async def gift_budget(uid: str, server: str, language: str, records: list[dict], reports: visits.GiftReports,
                      goals: list[dict], *, keep_in_bag: dict | None = None, goal_ids: list[str] | None = None) -> dict:
    """Keep the chosen recipe goals and explicit reserves in one dated bag budget."""
    reserves = dict(keep_in_bag or {})
    budget = {"reserved_counts": reserves,
              "reserve_coverage": "Only supplied reserves and selected goal allocations are protected; confirm any other plans.",
              "competing_recipe_goals": [{"id": goal["id"], "title": goal["title"], "crafts": goal["crafts"]}
                                         for goal in goals if goal.get("crafts")]}
    if goal_ids:
        saved = recipes.saved_batches(goals, goal_ids)
        goal_plan = await recipes.plan_session(None, language, uid, server, records, set_aside=reserves,
                                               reports=reports, saved=saved)
        budget["competing_goal_plan"] = goal_plan
        if goal_plan["status"] == "ok":
            for item, amount in goal_plan["stock_comparison"]["allocated_counts"].items():
                reserves[item] = reserves.get(item, 0) + amount
    if checks := reserve_checks(records, reserves, visits.GiftReports.for_times(reports)):
        budget["reserve_checks"] = checks
    return budget


async def gift_from_records(slug: str, language: str, records: list[dict], gift_times: visits.GiftTimes, *,
                            history: dict | None = None, reserves: dict | None = None, bonds: list[dict] = ()) -> dict:
    """Match listed favorites to dated bag counts, keeping journal data on this installation."""
    plan, tastes = await _visit_and_tastes(slug, language, None)
    bond = visit_bond(slug, plan.get("neighbor"), bonds)
    if plan["status"] != "ok":
        if bond.get("bond_source"):
            plan["reported_bond"] = bond
        return plan
    counts = {row["item_id"]: row for row in records}
    reports = visits.GiftReports.for_times(gift_times)
    name = plan["neighbor"].get("name")
    last = last_gift_for(history, name)
    reserves = reserves or {}
    available, unchecked, counted_zero, reserved_choices = [], [], [], []
    for reaction in ("loved", "liked"):
        for item in plan["gifts"][reaction]:
            gift = {**item, "reaction": reaction}
            count = counts.get(item["id"])
            if count is None:
                unchecked.append(gift)
                continue
            gift.update(quantity=count["quantity"], counted_at=count["observed_at"])
            gift["reserved_quantity"] = reserves.get(item["id"], 0)
            gift["usable_quantity"] = max(0, gift["quantity"] - gift["reserved_quantity"])
            gift.update(repeat_evidence(gift, last))
            if count.get("source") == "screenshot":
                gift["count_source"] = count["source"]
            if gift["usable_quantity"] > 0:
                check_gift_count(gift, reports)
                gift["remaining_after_gift"] = gift["quantity"] - 1
                available.append(gift)
            elif gift["quantity"] > 0:
                reserved_choices.append(gift)
            else:
                counted_zero.append(gift)
    available.sort(key=lambda gift: gift_rank(gift, last, gift["usable_quantity"]))
    if available and not sample.sample_active.get():
        prices = await normal_gift_prices({gift["id"] for gift in available}, language)
        for gift in available:
            if gift["id"] in prices:
                gift["normal_sell_price"] = prices[gift["id"]]
    result = {"status": "ok", "source": plan["source"], "observed_at": plan["observed_at"],
            "neighbor": plan["neighbor"], "birthday": plan["birthday"], "stock_source": "player-recorded bag counts",
            "last_reported_gift": last,
            "neighbor_profile": plan["neighbor_profile"],
            "category_hints": plan["category_hints"],
            "catalogue_category_hints": plan["catalogue_category_hints"],
            "exact_avoid_items": {key: plan["gifts"][key] for key in ("disliked", "conflicting")},
            **distinct_gift_options(available, available[0]["id"] if available else None),
            "suggestion": available[0] if available else None, "recorded_choices": available,
            "check_bag_for": unchecked, "recorded_zero": counted_zero, "reserved_choices": reserved_choices,
            "coverage": "Positive stock is from the last count. Confirm it before visiting and check daily gift availability in game."}
    if bond.get("bond_source"):
        result["reported_bond"] = bond
    source_hints = plan["catalogue_category_hints"]
    guide = plan["category_hints"] or {}
    if not any(plan["gifts"][key] for key in ("loved", "liked")) and not any(
            hints.get(key) for hints in (guide, source_hints, tastes) for key in ("likes", "avoids")):
        result["taste_unknown"] = (f"No source lists anything {name or 'this Neighbor'} likes, so any gift is a test. Name the dishes_to_cook "
                                   "if there are any, or ask for a bag count. Save the reaction with record_neighbor_visit.")
    if records and (plan["category_hints"] or any(source_hints.values()) or any(tastes.values())):
        reactions = {item["id"]: reaction for reaction, items in plan["gifts"].items() for item in items}
        corpus = await public_gift_corpus(language)
        result.update(bag_category_evidence(records, reports, corpus, language, plan["category_hints"], source_hints, reactions, tastes))
        for choice in result["category_candidates"]:
            if held := reserves.get(choice["id"]):
                choice["reserved_quantity"] = held
                choice["usable_quantity"] = max(0, choice["quantity"] - held)
    return result


async def _compare_gift_dishes(candidates, records, role, language, gift_times, cookware):
    """Keep the ingredient comparison visible when a saved appliance report prevents cooking."""
    dishes = await recipes.compare_dishes(candidates, records, role["uid"], role["server"], language,
                                         reports=visits.GiftReports.for_times(gift_times))
    return _check_cookware(dishes, cookware)


def _check_cookware(dishes, cookware):
    for dish in dishes:
        station = dish.get("cookware")
        evidence = (cookware or {}).get(recipes.cookware_key(station))
        if evidence is not None:
            dish["cookware_evidence"] = evidence
        if action := cooking_progress.cookware_check(station, evidence):
            dish["cookware_action"] = action
            if dish["stock_status"] == "covered_by_recorded_counts":
                dish["stock_status"] = "check_cookware"
    return dishes


async def cooking_gifts(gifts: dict, role: dict, states: recipes.PlanningStates, records: list[dict],
                        gift_times: visits.GiftTimes, language: str, offset: int, *, learned_only: bool = False,
                        gift_effect: str | None = None, category_offset: int | None = None,
                        cookware: dict | None = None) -> dict:
    """Compare listed favorites first, then offer qualified category alternatives separately."""
    records, names = await bag_names.labelled(records, language)
    reactions = {item["id"]: item["reaction"] for field in ("recorded_choices", "check_bag_for", "recorded_zero", "reserved_choices")
                 for item in gifts.get(field, []) if item["id"].startswith("recipe.")}
    recipe_ids = set(reactions)
    if learned_only:
        recipe_ids = {key for key in recipe_ids if recipe_book.state_of(states.get(key, "unrecorded")) == "discovered"}
    if not recipe_ids:
        page = {"status": "no_learned_recipe_gifts_recorded" if learned_only else "no_listed_recipe_gifts",
                "dishes": [], "matching_or_unconfirmed": 0, "next_offset": None,
                "action": "No listed favorite dishes are marked learned for this planet. "
                          "Review a cooking book screenshot or compare all listed dishes." if learned_only
                          else "No individually listed favorite dishes are available."}
    else:
        page = await recipes.discoveries(states, None, None, language, 8, offset,
                                     include_discovered=True, recipe_ids=recipe_ids,
                                     meal_effect=gift_effect, gifted_effects_only=gift_effect is not None,
                                     recipe_priority={key: 0 if reactions[key] == "loved" else 1 for key in recipe_ids})
    if gift_effect:
        page["gift_effect"] = gift_effect
    if names:
        page["bag_names"] = names
    page["learned_only"] = learned_only
    if future_marks := recipe_book.future_recipe_marks(states):
        page["future_recipe_marks"] = future_marks
    page["offset"] = offset
    if page["status"] not in {"ok", "no_listed_recipe_gifts", "no_learned_recipe_gifts_recorded"}:
        return page
    candidates = [{**dish, "reaction": reactions[dish["recipe_id"]]} for dish in page["dishes"]]
    page["dishes"] = await _compare_gift_dishes(candidates, records, role, language, gift_times, cookware)
    last = gifts.get("last_reported_gift")
    for dish in page["dishes"]:
        dish.update(repeat_evidence({**dish, "id": dish["recipe_id"]}, last))
    # Keep the existing stock-status groups; choose plentiful, non-repeating learned dishes within them.
    def dish_rank(dish):
        counts = {row["item_id"]: row["quantity"] for row in dish.get("counts_used", [])}
        use = Counter()
        for slot in dish.get("slots", []):
            use.update(slot["use"])
        return (dish["journal_state"] != "discovered", dish["stock_status"] != "covered_by_recorded_counts",
                max((amount / counts[item] for item, amount in use.items() if counts.get(item)), default=1),
                could_repeat(dish), dish["reaction"] != "loved")
    page["dishes"].sort(key=dish_rank)
    page["suggested_recipe_id"] = next((dish["recipe_id"] for dish in page["dishes"]
        if dish["journal_state"] == "discovered" and dish["stock_status"] == "covered_by_recorded_counts"), None)
    page["coverage"] = ("Dishes are individually listed as loved or liked and compared separately against dated counts. "
                        "A suggested recipe is marked learned, its counted ingredients cover one batch, "
                        "and no saved report blocks its cookware. "
                        "A listed gift effect is separate from the Neighbor's reaction. "
                        "Verify current quantities, cookware and gift eligibility in game.")
    guide = gifts.get("category_hints") or {"likes": [], "avoids": []}
    published = gifts.get("catalogue_category_hints") or {"likes": [], "avoids": []}
    if (not page["suggested_recipe_id"] or category_offset is not None) and (guide["likes"] or published["likes"]):
        page["category_cooking"] = await category_cooking_gifts(
                gifts, reactions, states, records, role, gift_times, language,
                category_offset if category_offset is not None else 0,
                guide, published, learned_only=learned_only, gift_effect=gift_effect, cookware=cookware)
    return page


async def dishes_to_give(gifts: dict, role: dict, states: recipes.PlanningStates, records: list[dict],
                         gift_times: visits.GiftTimes, language: str, cookware: dict) -> dict:
    """When nothing counted is a likely gift, name up to three dishes the counted ingredients can make."""
    if gifts["status"] != "ok" or not records or gifts["recorded_choices"] or any(
            row["plausible"] and row.get("usable_quantity", row["quantity"]) for row in gifts.get("category_candidates", [])):
        return {}
    learned = any(recipe_book.state_of(state) == "discovered" for state in states.values())
    if gifts.get("taste_unknown"):
        labelled, _ = await bag_names.labelled(records, language)
        page = await recipes.pantry_dishes(states, labelled, role["uid"], role["server"], None, None, language, 6, 0,
                                           reports=visits.GiftReports.for_times(gift_times), learned_only=learned)
        avoided = {item["id"] for items in gifts["exact_avoid_items"].values() for item in items}
        candidates = _check_cookware([dish for dish in page.get("dishes", []) if dish["recipe_id"] not in avoided], cookware)
    else:
        page = await cooking_gifts(gifts, role, states, records, gift_times, language, 0, learned_only=learned, cookware=cookware)
        candidates = _all_dishes(page)
    names = {row["item_id"]: row.get("name", row["item_id"]) for dish in candidates for row in dish.get("counts_used", [])}
    dishes = []
    for dish in candidates:
        if dish["stock_status"] not in {"covered_by_recorded_counts", "check_ingredient_grades", "check_recent_gifts"}:
            continue
        if not dish.get("plausible", True) or "cookware_action" in dish or dish["journal_state"] == "locked":
            continue
        use = Counter()
        for slot in dish["slots"]:
            use.update(slot["use"])
        likes = [hint["hint"] for field in ("category_hint_matches", "catalogue_category_matches")
                 for hint in dish.get(field, {}).get("likes", [])]
        dishes.append({**{key: dish[key] for key in ("recipe_id", "slug", "name", "reaction", "cookware", "journal_state", "stock_status")
                          if key in dish},
                       "uses": [{"item_id": item, "name": names.get(item, item), "count": count} for item, count in use.items()],
                       **({"because_they_like": sorted({hint.casefold(): hint for hint in likes}.values())} if likes else {})})
    if not dishes:
        return {}
    if gifts.get("taste_unknown"):
        return {"dishes_to_cook": {"dishes": dishes[:3], "coverage":
            "Counted ingredients cover one of each dish, compared separately. Nothing connects these dishes to this Neighbor, "
            "so each is a test gift. Check counts, recipe, grades and cookware in game."}}
    return {"dishes_to_cook": {"dishes": dishes[:3], "coverage":
        "Counted ingredients cover one of each dish, compared separately. Unless a dish is marked loved or liked, it only fits "
        "something the Neighbor likes and the reaction is unknown. Check counts, recipe, grades and cookware in game. "
        "Set include_cooking for every comparison."}}


def _all_dishes(page: dict) -> list[dict]:
    """Listed favorites first, then dishes that fit a liked category."""
    return page["dishes"] + (page.get("category_cooking") or {}).get("dishes", [])


async def category_cooking_gifts(gifts, reactions, states, records, role, gift_times, language, offset,
                                 guide, published, *, learned_only, gift_effect, cookware=None):
    """Select public recipe clues locally, then compare their actual requirements against records."""
    langs = language if language == "eng" else f"{language},eng"
    source = await catalogue.fetch("/recipe", langs=langs)
    result = {"offset": offset, **{key: source[key] for key in ("status", "source", "observed_at", "retry_after") if key in source}}
    rows = source.get("data")
    if source["status"] != "ok":
        return result
    if not isinstance(rows, list):
        return {**result, "status": "source_schema_changed"}
    excluded = set(reactions) | {item["id"] for items in gifts["exact_avoid_items"].values() for item in items}
    clues = {}
    for row in rows:
        if not isinstance(row, dict) or row.get("kind") != "recipe" or not isinstance(row.get("id"), str):
            continue
        key = row["id"]
        if key in excluded:
            continue
        traits = catalogue.gift_traits(row, "eng")
        guide_matches = category_matches(traits, guide)
        published_matches = category_matches(traits, published)
        if guide_matches["likes"] or published_matches["likes"]:
            clues[key] = {"reaction": "unknown", "category_hint_matches": guide_matches,
                          "catalogue_category_matches": published_matches,
                          "plausible": not (guide_matches["avoids"] or published_matches["avoids"])}
    recipe_ids = {key for key in clues if not learned_only or recipe_book.state_of(states.get(key, "unrecorded")) == "discovered"}
    # Prefer plausible clues, then known unlocks within each group, before choosing a page.
    priority = {key: (0 if clues[key]["plausible"] else 2) +
                (0 if recipe_book.state_of(states.get(key, "unrecorded")) == "discovered" else 1) for key in recipe_ids}
    page = await recipes.discoveries(states, None, None, language, 8, offset, include_discovered=True,
                                     recipe_ids=recipe_ids, meal_effect=gift_effect, gifted_effects_only=gift_effect is not None,
                                     recipe_priority=priority)
    if page["status"] != "ok":
        return {**page, "offset": offset, "category_reference": result}
    dishes = [{**dish, **clues[dish["recipe_id"]]} for dish in page["dishes"]]
    dishes = await _compare_gift_dishes(dishes, records, role, language, gift_times, cookware)
    dishes.sort(key=lambda dish: (not dish["plausible"], dish["journal_state"] != "discovered"))
    return {**page, "dishes": dishes, "offset": offset, "category_reference": result,
            "coverage": "Category clues suggest gifts to try. Individual reactions, current stock and cookware ownership remain unconfirmed. "
                        "Avoid clues remain visible. Each dish is compared independently; no allocation is made."}


def gift_round_itinerary(uid: str, server: str, latest: list[dict], roster: dict, candidates: list[str] | None,
                         since: datetime | None, limit: int | None, *, keep_order: bool, lowest_favor_first: bool,
                         gifted_since: datetime | None, gifts: visits.GiftCutoffs | None) -> dict:
    """Keep the roster's scope and coverage with the stops selected for packing."""
    itinerary = visits.plan(latest, roster, candidates, since, limit, keep_order=keep_order,
                            lowest_favor_first=lowest_favor_first, gifted_since=gifted_since, gift_reports=gifts)
    if candidates is not None:
        levels = visits.favor_levels(roster)
        for stop in itinerary["suggestions"]:
            if (level := levels.get(stop["name"].casefold())) is not None:
                stop["favor_level"] = level
    itinerary.update(gift_round_roster(roster, gifted_since or since))
    itinerary["role"] = {"uid": uid, "server": server}
    if itinerary.get("already_gifted_count") and not itinerary["eligible_count"]:
        itinerary["next_round"] = "Everyone named already has a gift this round. Set for_tomorrow to pack for after the reset."
    return itinerary


def gift_round_roster(roster: dict, cutoff: datetime | None) -> dict:
    """Explain what the saved roster can establish about this round."""
    observed = roster.get("status") == "observed"
    unnamed = visits.roster_names(roster)[1] if observed else None
    result = {"roster_status": roster.get("status"), "unnamed_roster_rows": unnamed}
    if pending := roster.get("pending_roster_at"):
        result["pending_roster_at"] = pending
        result["roster_action"] = f"Check the observation time of the later roster ({pending}). "
        result["roster_action"] += ("Check that the earlier names still apply." if observed
                                    else "Confirm the names in game before packing gifts.")
    elif not observed:
        result["roster_action"] = "No dated roster is available. Check or report the current resident names."
    elif cutoff and (observed_at := roster.get("observed_at")) and datetime.fromisoformat(observed_at) < cutoff:
        result["roster_action"] = "The saved roster predates this round. Check the current resident names in game."
    elif unnamed:
        result["roster_action"] = "Check or report the current resident names before treating this as the whole roster."
    return result


def gift_round_stock(records: list[dict], cutoff: datetime | None) -> dict:
    """Describe the available bag evidence before any gift allocation."""
    oldest = None
    older_counts = False
    if records and cutoff is not None:
        oldest = min((row["observed_at"] for row in records), key=datetime.fromisoformat)
        older_counts = datetime.fromisoformat(oldest) < cutoff
    return {"stock_status": "needs_bag_counts" if not records else "counts_precede_round" if older_counts else "dated_counts",
            "stock_coverage": "Counts are dated player reports; confirm current stock. Uncounted items are unknown.",
            **({"oldest_counted_at": oldest} if older_counts else {})}


async def pack_round(itinerary: dict, records: list[dict], language: str, gift_times: visits.GiftTimes, *,
                     history: dict | None = None, reserves: dict | None = None, states: dict | None = None,
                     cookware: dict | None = None, bonds: list[dict] = ()) -> dict:
    """Allocate one eligible gift per upcoming visit against the same recorded bag."""
    records, names = await bag_names.labelled(records, language)
    if names:
        itinerary = {**itinerary, "bag_names": names}
    cutoff = itinerary.get("gifted_since") or itinerary.get("since")
    answer = {**gift_round_stock(records, datetime.fromisoformat(cutoff) if cutoff else None),
              "reserved_counts": reserves or {}, **itinerary, "packing_list": []}
    if history is not None:
        answer["suggestions"] = [{**stop, "last_reported_gift": last_gift_for(history, stop["name"])}
                                 for stop in itinerary["suggestions"]]
    if not itinerary["suggestions"]:
        return {**answer, "gift_status": "no_visits_to_pack"}
    reference, by_name, refs = await neighbor_index(language)
    answer["gift_reference"] = reference
    if reference["status"] != "ok":
        answer["gift_status"] = reference["status"]
        if not sample.sample_active.get() and reference["status"] in {"source_unavailable", "rate_limited"}:
            # Match complete known names only. A category hint cannot reserve an item.
            answer["suggestions"] = [
                {**stop, "category_hints": hints} if (hints := category_hints(stop["name"].strip().casefold())) else stop
                for stop in answer["suggestions"]
            ]
        include_visit_bonds(answer["suggestions"], bonds)
        return answer
    return await pack_stops(answer, by_name, refs, records, language, gift_times,
                            history=history, reserves=reserves, states=states, cookware=cookware, bonds=bonds)


async def neighbor_index(language: str) -> tuple[dict, dict, list]:
    """Fetch the same public table for every roster, including translated names and gift references."""
    if sample.sample_active.get():
        reference = sample.resident_guide()
    else:
        reference = await catalogue.fetch("/neighbor", langs=language if language == "eng" else f"{language},eng")
    entries = reference.pop("data", None)
    if reference["status"] != "ok":
        return reference, {}, []
    if not isinstance(entries, list) or not entries:
        return {**reference, "status": "source_schema_changed"}, {}, []
    by_name = {}
    refs = []
    for entry in entries:
        if not isinstance(entry, dict) or entry.get("kind") != "neighbor":
            return {**reference, "status": "source_schema_changed"}, {}, []
        parsed = preferences_for(entry)
        if parsed is not None:
            refs.extend(parsed[0])
        keys = catalogue.title_keys(entry.get("name"), language)
        keys.update(catalogue.name_key(entry.get(field)) for field in ("slug", "id"))
        for key in keys - {""}:
            by_name.setdefault(key, []).append((entry, parsed))
    return reference, by_name, refs


def birthday_in_window(entry: dict, starting: date, days: int) -> tuple[bool, date | None]:
    """Distinguish a missing/invalid calendar date from a known birthday outside the window."""
    birthday = entry.get("birthday")
    value = birthday.get("value") if isinstance(birthday, dict) else None
    if not isinstance(value, dict):
        return False, None
    month, day = value.get("month"), value.get("day")
    if type(month) is not int or type(day) is not int or not (1 <= month <= 12 and 1 <= day <= 31):
        return False, None
    try:
        date(2000, month, day)  # Leap-year validation admits February 29.
    except ValueError:
        return False, None
    for year in range(starting.year, min(starting.year + 1, date.max.year) + 1):
        try:
            occasion = date(year, month, day)
        except ValueError:
            continue
        if 0 <= (occasion - starting).days < days:
            return True, occasion
    return True, None


async def birthdays(roster: dict, records: list[dict], starting: date, days: int, language: str,
                    gift_times: visits.GiftTimes, visited: visits.GiftCutoffs | None = None, *,
                    calendar_only: tuple | None = None, history: dict | None = None) -> dict:
    """Select birthdays of dated residents before allocating gifts from this player's recorded bag."""
    if roster.get("status") == "roster_observation_pending":
        return {**roster, "starting": starting.isoformat(), "days": days, "suggestions": [], "packing_list": []}
    if roster.get("status") != "observed":
        return roster
    names, unnamed = visits.roster_names(roster)
    answer = {"status": "planned", "roster_observed_at": roster["observed_at"], "starting": starting.isoformat(),
              "days": days, "unnamed_roster_rows": unnamed, "unresolved": [], "suggestions": [], "packing_list": []}
    if pending := roster.get("pending_roster_at"):
        answer["pending_roster_at"] = pending
    if not names:
        return {**answer, "status": "no_named_residents"}
    reference, by_name, refs = calendar_only or await neighbor_index(language)
    answer["gift_reference"] = reference
    if reference["status"] != "ok":
        return {**answer, "status": reference["status"]}
    for name in names.values():
        matches = by_name.get(catalogue.name_key(name), [])
        if len(matches) != 1:
            answer["unresolved"].append({"name": name, "reason": "ambiguous_name" if matches else "unmatched_name"})
            continue
        known, occasion = birthday_in_window(matches[0][0], starting, days)
        if not known:
            answer["unresolved"].append({"name": name, "reason": "unknown_birthday"})
        elif occasion is not None:
            stop = {"name": name, "birthday_on": occasion.isoformat(), "days_until": (occasion - starting).days}
            timing = (visited or {}).get(name.casefold())
            if isinstance(timing, dict) and timing.get("cutoff_uncertain"):
                answer["suggestions"].append({**stop, "gift_timing_uncertain": timing})
            elif timing:
                evidence = timing if isinstance(timing, dict) else {"visited_at": timing}
                answer.setdefault("already_visited", []).append({**stop, **evidence})
            else:
                answer["suggestions"].append(stop)
    answer["suggestions"].sort(key=lambda row: (row["days_until"], row["name"].casefold()))
    if calendar_only is not None or not answer["suggestions"]:
        return answer
    return await pack_stops(answer, by_name, refs, records, language, gift_times, history=history)


async def session_birthdays(roles: list[dict], day: date, language: str, visits_since: datetime | None,
                            records: list[dict], roster: dict, latest_visits: list[dict], gift_times: visits.GiftTimes,
                            *, calendar_only: tuple | None = None,
                            gift_reports: visits.GiftCutoffs | None = None, history: dict | None = None) -> dict:
    """Reserve today's gifts from the same bag snapshot used by the rest of the plan."""
    if not roles:
        return {"status": "no_matching_role", "message": "A birthday lookup needs a matching planet with a saved roster."}
    if len(roles) > 1:
        return {"status": "choose_role", "message": "Choose one saved planet to check its birthdays."}
    visited = gift_reports or {}
    if visits_since is not None:
        visited = {row["name"].casefold(): row["visited_at"] for row in latest_visits
                   if datetime.fromisoformat(row["visited_at"]) >= visits_since}
    result = await birthdays(roster, records, day, 1, language, gift_times, visited=visited,
                             calendar_only=calendar_only, history=history)
    if result.get("already_visited"):
        names = ", ".join(row["name"] for row in result["already_visited"])
        activity = "gifts" if gift_reports is not None else "visits"
        result["message"] = f"Birthday {activity} already recorded this round: {names}."
        return result
    if not result.get("suggestions"):
        messages = {
            "no_neighbor_observation": "Share a roster for this planet to check birthdays.",
            "planned": "No birthday was confirmed among the residents matched to catalogue dates.",
            "no_named_residents": "Save a Planet Card with named residents to look up their birthdays.",
        }
        result["message"] = result.get("action") or messages.get(result["status"], "The community birthday catalogue could not be read. Try again later.")
    return result


class GiftGuideUnavailable(RuntimeError):
    """The player requested gift reservations that cannot be checked right now."""


async def session_visits(roles: list[dict], day: date | None, language: str, since: datetime | None,
                         records: list[dict], roster: dict, latest: list[dict], gift_times: visits.GiftTimes,
                         *, pack_round: bool, lowest_favor_first: bool = False, gifted_since: datetime | None = None,
                         gift_reports: visits.GiftCutoffs | None = None, history: dict | None = None,
                         recipe_states: recipes.PlanningStates | None = None,
                         cookware: dict | None = None, bonds: list[dict] = ()) -> tuple[dict | None, dict | None, list[dict]]:
    """Pack birthdays and remaining stops together before the same bag goes to recipes and sales."""
    if since is not None and gifted_since is not None:
        raise ConflictingHarvest("Choose visits_since to skip visits or gifted_since to skip gifts.")
    if pack_round and since is None and gifted_since is None:
        raise ConflictingHarvest("Give visits_since or gifted_since to set aside gifts for this round.")
    index = await neighbor_index(language) if pack_round and len(roles) == 1 else None
    birthday = None
    if day is not None:
        birthday = await session_birthdays(roles, day, language, since, records, roster, latest, gift_times,
                                           calendar_only=index, gift_reports=gift_reports, history=history)
    moves = []
    route = visits.include(moves, latest, roster, since, birthday,
                           lowest_favor_first=lowest_favor_first, gifted_since=gifted_since,
                           gift_reports=gift_reports) if len(roles) == 1 else None
    if route is None:
        return birthday, route, moves
    cutoff = gifted_since or since
    route.update(gift_round_roster(roster, cutoff), **gift_round_stock(records, cutoff))
    route["role"] = {"uid": roles[0]["uid"], "server": roles[0]["server"]}
    if index is None:
        if readings := readings_for_stops(route["remaining"], bonds):
            route["bond_readings"] = readings
        return birthday, route, moves

    reference, by_name, refs = index
    names = route["remaining"]
    if names and reference["status"] != "ok":
        raise GiftGuideUnavailable("Couldn’t check gifts. Retry before using the remaining bag for cooking or selling.")
    # Carry the displayed roster evidence without exposing visit notes in the play card.
    uncertain = route.get("gift_timing_uncertain", {})
    levels = route.get("favor_levels", {})
    stops = [{"name": name, **({"gift_timing_uncertain": uncertain[name]} if name in uncertain else {}),
              **({"favor_level": levels[name]} if name in levels else {})} for name in names]
    packed = await pack_stops({"suggestions": stops}, by_name, refs, records, language, gift_times,
                              history=history, states=recipe_states, cookware=cookware, bonds=bonds) if stops else {}
    hints = []
    for stop in packed.get("suggestions", []):
        hint = {"name": stop["name"], "gift_status": stop["gift_status"]}
        if stop.get("gift"):
            hint["gift"] = stop["gift"]
        elif stop.get("cooking_gift"):
            hint["cooking_gift"] = stop["cooking_gift"]
        elif stop.get("check_bag_for"):
            hint["check_bag_for"] = stop["check_bag_for"][:1]
        if stop.get("category_hints"):
            hint["category_hints"] = stop["category_hints"]
        for field in ("gift_timing_uncertain", "gift_if_needed", "cooking_gift_if_needed", "category_candidates", "category_reference",
                      "catalogue_category_hints", "category_coverage", "unsupported_category_hints", "exact_avoid_items",
                      "cookware_check", "recipe_card_check", "favor_level", "reported_bond", "next_bond"):
            if field in stop:
                hint[field] = stop[field]
        hints.append(hint)
    route["gift_stops"] = hints
    route["packing_list"] = packed.get("packing_list", [])
    if reserved := packed.get("cooking_ingredients_reserved"):
        route["cooking_ingredients_reserved"] = reserved
    route["gift_reference"] = reference
    if birthday and birthday.get("suggestions"):
        # A flexible birthday stop may have switched gifts to make room for a later visit.
        by_stop = {stop["name"]: stop for stop in packed["suggestions"]}
        birthday["suggestions"] = [{**row, **by_stop[row["name"]]} for row in birthday["suggestions"]]
        amounts = Counter(row["gift"]["id"] for row in birthday["suggestions"] if row.get("gift"))
        birthday["packing_list"] = [{**row, "pack_quantity": amounts[row["id"]]}
                                    for row in route["packing_list"] if row["id"] in amounts]
        birthday["gift_status"] = packed["gift_status"]
        birthday["gift_coverage"] = packed["gift_coverage"]
    return birthday, route, moves


def birthday_moves(plan: dict) -> list[dict]:
    """Make the matched birthdays actionable without treating a dated bag count as a fresh inventory."""
    moves = []
    for stop in plan.get("suggestions", []):
        gift = stop.get("gift")
        reason = f"Their catalogue birthday matches the in-game date you supplied ({stop['birthday_on']})."
        if stop.get("gift_timing_uncertain"):
            reason += " A date-only report overlaps the start of this round. Check whether a gift is still needed."
        elif gift and gift.get("recount"):
            reason += f" {gift['recount']} If you still have one, it’s a {gift['reaction']} gift."
        elif gift:
            label = gift.get("name") or gift["id"]
            reason += f" Your bag record from {gift['counted_at']} supports bringing one {label} ({gift['reaction']})."
        elif dish := stop.get("cooking_gift"):
            reason += f" Your recorded bag covers {dish.get('name') or dish['id']} as a cooked gift. Check the cookware in game."
        else:
            reason += " Check your bag before choosing a gift."
        moves.append({"action": f"Look for {stop['name']} for a birthday visit.", "reason": reason,
                      "source": "dated Planet Card and Miracle Parade", "observed_at": plan["roster_observed_at"],
                      "note": "Confirm the birthday event and gift availability in game."})
    return moves


def readings_for_stops(names: list[str], bonds: list[dict]) -> dict:
    now = datetime.now(UTC)
    return {name: reading for name in names
            if (reading := neighbor_reports.bond_reading({catalogue.name_key(name)}, bonds, now)).get("bond_source")}


def include_visit_bonds(stops: list[dict], bonds: list[dict]) -> None:
    readings = readings_for_stops([stop["name"] for stop in stops], bonds)
    for stop in stops:
        if stop["name"] in readings:
            stop["reported_bond"] = readings[stop["name"]]


async def pack_stops(answer: dict, by_name: dict, refs: list, records: list[dict], language: str,
                     gift_times: visits.GiftTimes, *, history: dict | None = None,
                     reserves: dict | None = None, states: dict | None = None, cookware: dict | None = None,
                     bonds: list[dict] = ()) -> dict:
    # Resolve the source's public gift list independently of who is on a player's roster or what is in their bag.
    descriptions = await gift_names(refs, language, practice=sample.sample_active.get())
    bag = {record["item_id"]: record for record in records}
    for item, record in bag.items():
        if item not in descriptions and record.get("name"):
            descriptions[item] = {"id": item, "name": record["name"]}
    stops, options = [], []
    for stop in answer["suggestions"]:
        planned = dict(stop)
        planned["last_reported_gift"] = last_gift_for(history, stop["name"])
        stops.append(planned)
        matches = by_name.get(catalogue.name_key(stop["name"]), [])
        if len(matches) != 1:
            planned["gift_status"] = "choose_catalogue_neighbor" if matches else "unmatched_name"
            if matches:
                planned["catalogue_matches"] = [catalogue.item_summary(entry, language) for entry, _ in matches]
            continue
        entry, parsed = matches[0]
        planned["catalogue_neighbor"] = catalogue.item_summary(entry, language)
        # These stops come from the player's own roster. Where a Neighbor was first met would send them off the planet.
        planned["neighbor_profile"] = {key: value for key, value in neighbor_profile(entry, language).items()
                                       if key not in ("encounter", "galaxy")}
        planned["where"] = "Already lives on this planet, by the saved roster. No voyage is needed to meet them."
        if parsed is None:
            planned["gift_status"] = "source_schema_changed"
            continue
        eligible = {item: reaction for reaction in ("loved", "liked") for item, labels in parsed[1].items()
                    if labels == {reaction}}
        planned["exact_avoid_items"] = {key: [descriptions.get(item, {"id": item}) for item, labels in parsed[1].items()
                                              if (labels == {"disliked"} if key == "disliked" else len(labels) > 1)]
                                        for key in ("disliked", "conflicting")}
        planned["check_bag_for"] = [{**descriptions.get(item, {"id": item}), "reaction": reaction}
                                   for item, reaction in eligible.items() if item not in bag]
        options.append((planned, eligible))
    priced_ids = {item for _, eligible in options for item in eligible if item in bag}
    if priced_ids and not sample.sample_active.get():
        prices = await normal_gift_prices(priced_ids, language)
        for item_id, price in prices.items():
            if item_id in descriptions:
                descriptions[item_id]["normal_sell_price"] = price
    reports = visits.GiftReports.for_times(gift_times)
    reserves = reserves or {}
    names = {item: row["name"] for item, row in descriptions.items() if row.get("name")}
    if checks := reserve_checks(records, reserves, reports, names):
        answer["reserve_checks"] = checks
    required = [(stop, eligible) for stop, eligible in options if not stop.get("gift_timing_uncertain")]
    pending = [(stop, eligible) for stop, eligible in options if stop.get("gift_timing_uncertain")]
    packing = allocate_gifts(required, bag, descriptions, reports, reserves)
    if states is not None:
        if future_marks := recipe_book.future_recipe_marks(states):
            answer["future_recipe_marks"] = future_marks
        answer.update(await cook_round(required, packing, bag, descriptions, reports, reserves, states, language, cookware=cookware))
    if pending:
        # Compare a fallback only after definite gifts. A possible gift uses no stock in the actual plan.
        unavailable = Counter(reserves)
        unavailable.update({gift["id"]: gift["pack_quantity"] for gift in packing})
        unavailable.update(answer.get("cooking_ingredients_reserved", {}))
        possible = allocate_gifts(pending, bag, descriptions, reports, unavailable)
        if states is not None:
            await cook_round(pending, possible, bag, descriptions, reports, unavailable, states, language, cookware=cookware)
        for stop, _ in pending:
            stop["gift_status"] = "check_prior_gift"
            if gift := stop.pop("gift", None):
                stop["gift_if_needed"] = gift
            if dish := stop.pop("cooking_gift", None):
                stop["cooking_gift_if_needed"] = dish
    for stop, _ in options:
        selected = stop.get("gift") or stop.get("gift_if_needed") or {}
        stop.update(distinct_gift_options(stop["recorded_choices"], selected.get("id")))
    if not sample.sample_active.get():
        now = datetime.now(UTC)
        for stop in stops:
            matches = by_name.get(catalogue.name_key(stop["name"]), [])
            keys = {catalogue.name_key(stop["name"])}
            if len(matches) == 1:
                entry, _ = matches[0]
                keys.update(catalogue.title_keys(entry.get("name"), language))
                keys.update(catalogue.name_key(entry.get(field)) for field in ("slug", "id"))
            reading = neighbor_reports.bond_reading(keys, bonds, now)
            if reading.get("bond_source"):
                stop["reported_bond"] = reading
            if reading["bond_level"] is not None and (neighbor_id := stop.get("catalogue_neighbor", {}).get("id")):
                stop["next_bond"] = await reference_tables.next_bond_requirement(neighbor_id, reading["bond_level"], language)
        packed_quantities = {row["id"]: row["pack_quantity"] for row in packing}
        corpus = None
        earlier_dishes = {}
        for stop, _ in options:
            entry, parsed = by_name[catalogue.name_key(stop["name"])][0]
            slug = entry.get("slug")
            hints = category_hints(slug) if isinstance(slug, str) else None
            source_hints, tastes = catalogue_hints(entry), taste_tags(entry)
            if hints:
                stop["category_hints"] = hints
            if records and (hints or any(source_hints.values()) or any(tastes.values())):
                if corpus is None:
                    corpus = await public_gift_corpus(language)
                reactions = {key: next(iter(labels)) if len(labels) == 1 else "conflicting"
                             for key, labels in parsed[1].items()}
                stop.update(bag_category_evidence(records, visits.GiftReports.for_times(gift_times), corpus, language,
                                                  hints, source_hints, reactions, tastes))
                for field in ("also_counted_without_a_clue", "more_without_a_clue"):
                    stop.pop(field, None)  # The same bag for every stop.
                for candidate in stop["category_candidates"]:
                    key = candidate["id"]
                    packed_quantity = packed_quantities.get(key, 0) + answer.get("cooking_ingredients_reserved", {}).get(key, 0)
                    candidate["planned_pack_quantity"] = packed_quantity
                    candidate["planned_remaining_quantity"] = candidate["quantity"] - packed_quantity
                    candidate["planned_usable_quantity"] = max(0, candidate["planned_remaining_quantity"] - (reserves or {}).get(key, 0))
                    candidate.update(repeat_evidence(candidate, stop["last_reported_gift"]))
                stop["category_candidates"].sort(key=lambda row: (not row["plausible"], "recount" in row,
                    -row["planned_usable_quantity"], could_repeat(row)))
                if (states is not None and "remaining_counts" in answer and not stop.get("gift")
                        and not stop.get("cooking_gift") and not stop.get("gift_timing_uncertain")):
                    if dish := await varied_dish_suggestion(stop, earlier_dishes, corpus[0], states, bag, answer["remaining_counts"],
                                                            reserves, language, cookware=cookware):
                        stop["liked_dish_suggestion"] = dish
                        earlier_dishes[stop["name"]] = Counter({row["item_id"]: row["quantity"] for row in dish["counts_used"]})
    return {**answer, "suggestions": stops, "packing_list": packing, "gift_status": "planned",
            "gift_coverage": "One loved or liked item per named stop without a gift report this round, where recorded quantities allow. "
                             "Check the dated counts and today's gift eligibility in game. Unallocated choices are substitutions. "
                             "A date-only report that overlaps the reset has possible choices from the remaining bag, without a gift "
                             "reservation. Planning leaves your recorded bag unchanged."}


LIKED_DISH_CANDIDATES = 6


def without_uses(remaining: dict, uses: Counter) -> dict:
    """Leave out what dishes suggested to earlier stops would use."""
    return {item: {**row, **{field: max(0, row[field] - uses[item]) for field in ("quantity", "usable_quantity")
                             if row.get(field) is not None}}
            for item, row in remaining.items()}


async def varied_dish_suggestion(stop: dict, earlier: dict[str, Counter], corpus_items: dict, states: dict, bag: dict,
                                 remaining: dict, reserves: dict, language: str, *, cookware: dict | None = None) -> dict | None:
    """Prefer a dish the bag still covers after the dishes suggested to earlier stops, and say when two compete."""
    async def suggest(left):
        return await liked_dish_suggestion(stop, corpus_items, states, bag, left, reserves, language, cookware=cookware)

    taken = sum(earlier.values(), Counter())
    dish = await suggest(without_uses(remaining, taken)) if taken else None
    if dish is None or dish["stock_status"] != "covered_by_recorded_counts":
        repeat = await suggest(remaining)
        if repeat and (dish is None or repeat["stock_status"] == "covered_by_recorded_counts"):
            dish = repeat
    if dish is None:
        return None
    short = {row["item_id"] for row in dish["counts_used"]
             if taken[row["item_id"]] + row["quantity"] > remaining[row["item_id"]]["quantity"]}
    competing = [name for name, uses in earlier.items() if short & uses.keys()]
    return {**dish, **({"competes_for_ingredients_with": competing} if competing else {})}


async def liked_dish_suggestion(stop: dict, corpus_items: dict, states: dict, bag: dict, remaining: dict,
                                reserves: dict, language: str, *, cookware: dict | None = None) -> dict | None:
    """Offer one learned dish that fits a documented like, checked against the bag left after the round.

    The Neighbor's reaction to the dish is unknown and nothing is set aside for it."""
    guide = stop.get("category_hints") or {"likes": [], "avoids": []}
    published = stop.get("catalogue_category_hints") or {"likes": [], "avoids": []}
    if not (guide["likes"] or published["likes"]):
        return None
    avoided = {item.get("id") for items in stop.get("exact_avoid_items", {}).values() for item in items}
    listed = {item.get("id") for field in ("check_bag_for", "recorded_choices", "cooking_choices", "unconfirmed_recipe_gifts")
              for item in stop.get(field, [])}
    clues = []
    for key, row in corpus_items.items():
        if row.get("kind") != "recipe" or key in avoided or key in listed:
            continue
        if recipe_book.state_of(states.get(key, "unrecorded")) != "discovered":
            continue
        traits = catalogue.gift_traits(row, "eng")
        matches = [category_matches(traits, hints) for hints in (guide, published)]
        likes = list({catalogue.name_key(match["hint"]): match["hint"] for found in matches for match in found["likes"]}.values())
        if likes and not any(found["avoids"] for found in matches):
            clues.append((key, row, likes))
    if not clues:
        return None
    usable = {item: row["usable_quantity"] for item, row in remaining.items() if row.get("usable_quantity") is not None}
    held = {item: row["quantity"] - min(reserves.get(item, 0), bag[item]["quantity"]) for item, row in remaining.items()}
    fallback = None
    for key, row, likes in sorted(clues, key=lambda clue: (catalogue.localized(clue[1].get("name"), language) or clue[0]))[:LIKED_DISH_CANDIDATES]:
        detail = await recipes.plan_dish_card(key, row.get("slug"), language, listed=ingredient_groups.holding(bag))
        if detail.get("status") != "ok" or not detail.get("requirements"):
            continue
        requirements = detail["requirements"]
        comparison = compare_stock(requirements, usable)
        recounts = []
        if comparison["status"] != "covered_by_recorded_counts":
            # A stack that a reported gift may have used can still cover the dish once recounted.
            comparison = compare_stock(requirements, held)
            if comparison["status"] != "covered_by_recorded_counts":
                continue
            recounts = sorted({item for slot in comparison["slots"] for item in slot["use"] if item not in usable})
        used = Counter()
        for slot in comparison["slots"]:
            used.update(slot["use"])
        station = detail.get("station")
        evidence = (cookware or {}).get(recipes.cookware_key(station))
        cookware_action = cooking_progress.cookware_check(station, evidence)
        grades = [slot["label"] for slot in requirements if slot.get("grade") and slot.get("options_partial") is not False]
        status = ("check_cookware" if cookware_action else "check_recent_gifts" if recounts
                  else "check_ingredient_grades" if grades else "covered_by_recorded_counts")
        suggestion = {"recipe_id": key, "name": detail.get("name") or catalogue.localized(row.get("name"), language),
                      "slug": row.get("slug"), "reaction": "unknown", "fits_documented_likes": likes,
                      "stock_status": status, "station": station,
                      "counts_used": [{"item_id": item, "name": bag[item].get("name"), "quantity": amount,
                                       "counted": bag[item]["quantity"], "counted_at": bag[item]["observed_at"]}
                                      for item, amount in used.items()],
                      **({"recount_before_cooking": [{"item_id": item, "name": bag[item].get("name"),
                                                      "action": f"Recount {bag[item].get('name') or item}. A gift reported after "
                                                                "this count may have used it."} for item in recounts]} if recounts else {}),
                      **({"check_grades_for": grades} if grades else {}),
                      **({"cookware_action": cookware_action} if cookware_action else {}),
                      "coverage": "A learned dish that fits a documented like. The Neighbor's reaction is unknown. "
                                  "It uses the bag left after this round and reserves nothing."}
        if status == "covered_by_recorded_counts":
            return suggestion
        fallback = fallback or suggestion
    return fallback


def allocate_gifts(options, bag, descriptions, reports: visits.GiftReports, reserves: dict):
    """Fill the matched stops and build the packing list from their shared stock."""
    quantities = {item: max(0, record["quantity"] - reserves.get(item, 0)) for item, record in bag.items()}
    choices = {}
    for item in {key for _, eligible in options for key in eligible if quantities.get(key, 0) > 0}:
        record = bag[item]
        gift = {**descriptions.get(item, {"id": item}), "counted_quantity": record["quantity"],
                "counted_at": record["observed_at"], "count_source": record.get("source", "player_report")}
        check_gift_count(gift, reports)
        choices[item] = gift
    requests = [{"label": stop["name"], "quantity": 1, "alternatives": [{"id": item} for item in eligible]}
                for stop, eligible in options]
    deferred = frozenset(item for item, gift in choices.items() if "recount" in gift)
    allocation = compare_stock(requests, quantities, in_order=True, deferred_items=deferred)
    remaining = quantities.copy()
    for slot in allocation["slots"]:
        for item, amount in slot["use"].items():
            remaining[item] -= amount
    packed = {}
    for (stop, eligible), slot in zip(options, allocation["slots"]):
        if not slot["use"]:
            if any(quantities.get(item, 0) > 0 for item in eligible):
                stop["gift_status"] = "recorded_stock_allocated_to_other_visits"
            elif stop["check_bag_for"]:
                stop["gift_status"] = "check_unrecorded_favorites"
            elif any(bag.get(item, {}).get("quantity", 0) > 0 for item in eligible):
                stop["gift_status"] = "recorded_favorites_reserved"
            else:
                stop["gift_status"] = "recorded_favorites_empty" if eligible else "no_listed_favorites"
            continue
        # Reconsider this stop's stack and any spare favorites without taking another stop's gift.
        remaining[next(iter(slot["use"]))] += 1
        item = min((key for key in eligible if remaining.get(key, 0) > 0),
                   key=lambda key: gift_rank({**choices[key], "reaction": eligible[key]},
                                             stop["last_reported_gift"], remaining[key]))
        remaining[item] -= 1
        gift = choices[item]
        stop.update(gift_status="recount_before_packing" if "recount" in gift else "packed_from_recorded_bag",
                    gift={**gift, "reaction": eligible[item], **repeat_evidence(gift, stop["last_reported_gift"])})
        if item not in packed:
            packed[item] = {**gift, "pack_quantity": 0}
        packed[item]["pack_quantity"] += 1
    for stop, eligible in options:
        selected = stop.get("gift", {}).get("id")
        alternatives = []
        for item, reaction in eligible.items():
            surplus = remaining.get(item, 0) + (item == selected)
            if surplus > 0:
                choice = {**choices[item], "reaction": reaction, "usable_quantity": surplus,
                          "remaining_after_round": remaining[item] + reserves.get(item, 0),
                          "remaining_if_substituted": surplus - 1 + reserves.get(item, 0),
                          "reserved_quantity": reserves.get(item, 0),
                          **repeat_evidence(choices[item], stop["last_reported_gift"])}
                alternatives.append(choice)
        alternatives.sort(key=lambda gift: gift_rank(gift, stop["last_reported_gift"], gift["usable_quantity"]))
        stop["recorded_choices"] = alternatives
        if selected:
            stop["gift"].update(remaining_after_round=remaining[selected] + reserves.get(selected, 0),
                                reserved_quantity=reserves.get(selected, 0))
    for item, gift in packed.items():
        gift["remaining_after_round"] = remaining[item] + reserves.get(item, 0)
    return list(packed.values())


def repack_unconfirmed_gifts(options, packing, bag, descriptions, reports, reserves, prepared) -> list[dict]:
    """Offer unused recount choices to open stops after confirming a cooked gift."""
    confirmed = [gift for gift in packing if "recount" not in gift]
    reserved = Counter(reserves)
    reserved.update({gift["id"]: gift["pack_quantity"] for gift in confirmed})
    reserved.update(prepared)
    open_stops = []
    for stop, eligible in options:
        if "recount" in stop.get("gift", {}):
            stop.pop("gift")
        if not stop.get("gift") and not stop.get("cooking_gift"):
            open_stops.append((stop, eligible))
    return confirmed + allocate_gifts(open_stops, bag, descriptions, reports, reserved)


async def cook_round(options, packing, bag, descriptions, reports, reserves, states, language, *, cookware=None) -> dict:
    """Offer learned dishes and allocate missing gifts from the stock left after packing."""
    def stock_after_packing(prepared: dict) -> dict[str, int]:
        held = Counter(reserves)
        held.update({gift["id"]: gift["pack_quantity"] for gift in packing})
        held.update(prepared)
        return {item: max(0, row["quantity"] - held[item]) for item, row in bag.items()}

    remaining = stock_after_packing({})
    # A later gift makes a count uncertain, so it cannot promise ingredients for a new dish.
    usable = {item: amount for item, amount in remaining.items()
              if not reports.after_count(item, descriptions.get(item, {}).get("name"), bag[item]["observed_at"])}
    learned = {item for _, eligible in options for item in eligible if item.startswith("recipe.")
               and recipe_book.state_of(states.get(item, "unrecorded")) == "discovered"}
    details = {}
    if learned:
        for item in sorted(learned):
            slug = descriptions.get(item, {}).get("slug")
            detail = await recipes.plan_dish_card(item, slug, language, listed=ingredient_groups.holding(bag))
            details[item] = detail
            for slot in detail.get("requirements", []):
                for ingredient in slot["alternatives"]:
                    key = ingredient["id"]
                    if key in usable and reports.after_count(key, ingredient.get("name"), bag[key]["observed_at"]):
                        usable.pop(key)

    def cooking_choices(stop, eligible, counts, remaining_counts):
        choices = []
        for item in eligible.keys() & learned:
            detail = details[item]
            gift = {**descriptions.get(item, {"id": item}), "reaction": eligible[item]}
            if detail["status"] != "ok":
                choices.append({**gift, "stock_status": detail["status"],
                                **({"action": detail["action"]} if detail.get("action") else {})})
                continue
            comparison = compare_stock(detail["requirements"], counts)
            ingredient_names = {option["id"]: option.get("name") for slot in detail["requirements"] for option in slot["alternatives"]}
            costs = Counter()
            for slot in comparison["slots"]:
                costs.update(slot["use"])
            # Exact items from a complete graded list can cover the slot.
            grade_checks = [slot["label"] for slot in detail["requirements"]
                            if slot.get("grade") and slot.get("options_partial") is not False]
            recounts = sorted({option["id"] for slot in detail["requirements"] for option in slot["alternatives"]
                               if option["id"] in bag and option["id"] not in counts})
            status = comparison["status"]
            station = detail.get("station")
            evidence = (cookware or {}).get(recipes.cookware_key(station))
            cookware_action = cooking_progress.cookware_check(station, evidence)
            if cookware_action and status == "covered_by_recorded_counts":
                status = "check_cookware"
            elif grade_checks and status == "covered_by_recorded_counts":
                status = "check_ingredient_grades"
            elif recounts and status == "check_unrecorded_counts":
                status = "check_recent_gifts"
            choices.append({**gift, "stock_status": status, "ingredients_used": dict(costs),
                            "ingredient_slots": comparison["slots"], "recount_before_cooking": recounts,
                            "check_grades_for": grade_checks, "station": station,
                            **({"cookware_evidence": evidence} if evidence is not None else {}),
                            **({"cookware_action": cookware_action} if cookware_action else {}),
                            **repeat_evidence(gift, stop["last_reported_gift"]),
                            "counts_used": [{**bag[key], "name": ingredient_names.get(key) or bag[key].get("name") or key,
                                             "remaining_if_cooked": remaining_counts[key] - amount + reserves.get(key, 0)}
                                            for key, amount in costs.items()]})
        choices.sort(key=lambda row: (row["stock_status"] != "covered_by_recorded_counts",
                                     could_repeat(row),
                                     max((amount / counts[key] for key, amount in row.get("ingredients_used", {}).items()), default=1),
                                     row["reaction"] != "loved", row["id"]))
        return choices

    prepared = Counter()
    replaced_recount = False
    for stop, eligible in options:
        choices = cooking_choices(stop, eligible, usable, remaining)
        stop["unconfirmed_recipe_gifts"] = [{**descriptions.get(item, {"id": item}), "reaction": reaction,
                                               "journal_state": recipe_book.state_of(states.get(item, "unrecorded"))}
                                              for item, reaction in eligible.items()
                                              if item.startswith("recipe.") and item not in learned]
        needs_recount = "recount" in stop.get("gift", {})
        if (not stop.get("gift") or needs_recount) and choices and choices[0]["stock_status"] == "covered_by_recorded_counts":
            selected = choices[0]
            stop.update(gift_status="cook_from_recorded_bag", cooking_gift=selected)
            replaced_recount |= needs_recount
            for item, amount in selected["ingredients_used"].items():
                usable[item] -= amount
                remaining[item] -= amount
                prepared[item] += amount
    if replaced_recount:
        packing[:] = repack_unconfirmed_gifts(options, packing, bag, descriptions, reports, reserves, prepared)
        remaining = stock_after_packing(prepared)
        usable = {item: remaining[item] for item in usable}
    # Recalculate alternatives against the final round, releasing only this stop's own reservation.
    for stop, eligible in options:
        swap_counts = usable.copy()
        swap_remaining = remaining.copy()
        own = stop.get("cooking_gift", {}).get("ingredients_used", {})
        selected = stop.get("gift", {}).get("id")
        if selected:
            own = {selected: 1}
        for item, amount in own.items():
            if item in swap_counts:
                swap_counts[item] += amount
            swap_remaining[item] += amount
        stop["cooking_choices"] = cooking_choices(stop, eligible, swap_counts, swap_remaining)
        if not selected and not stop.get("cooking_gift"):
            check = next((dish for dish in stop["cooking_choices"] if dish.get("cookware_action")), None)
            if check is not None:
                stop["cookware_check"] = {"dish": check.get("name") or check["id"], "action": check["cookware_action"],
                                          "evidence": check["cookware_evidence"]}
            card = next((dish for dish in stop["cooking_choices"] if dish.get("action")), None)
            if card is not None:
                stop["recipe_card_check"] = {"recipe_id": card["id"], "dish": card.get("name") or card["id"],
                                             "status": card["stock_status"], "action": card["action"]}
        if "cooking_gift" in stop:
            for row in stop["cooking_gift"]["counts_used"]:
                item = row["item_id"]
                row["remaining_if_cooked"] = remaining[item] + reserves.get(item, 0)
        for choice in stop["recorded_choices"]:
            item = choice["id"]
            choice["usable_quantity"] = swap_remaining[item]
            choice["remaining_after_round"] = remaining[item] + reserves.get(item, 0)
            choice["remaining_if_substituted"] = swap_remaining[item] - 1 + reserves.get(item, 0)
            choice["reserved_quantity"] = reserves.get(item, 0)
        stop["recorded_choices"] = [choice for choice in stop["recorded_choices"] if choice["usable_quantity"] > 0]
        stop["recorded_choices"].sort(key=lambda gift: gift_rank(gift, stop["last_reported_gift"], gift["usable_quantity"]))
        if selected:
            stop["gift"]["remaining_after_round"] = remaining[selected] + reserves.get(selected, 0)
            stop["gift"]["reserved_quantity"] = reserves.get(selected, 0)
    for gift in packing:
        gift["remaining_after_round"] = remaining[gift["id"]] + reserves.get(gift["id"], 0)
    # A cooking alternative is a conditional swap, never an additional reservation.
    return {"cooking_ingredients_reserved": dict(prepared),
            "remaining_counts": {item: {**({"name": bag[item]["name"]} if bag[item].get("name") else {}),
                                         "quantity": amount + min(reserves.get(item, 0), bag[item]["quantity"]),
                                         "usable_quantity": amount if item in usable else None,
                                         "counted_at": bag[item]["observed_at"],
                                         "recount_required": item not in usable}
                                 for item, amount in remaining.items()},
            "cooking_coverage": "Learned individually listed dishes use the shared remaining bag. Check cookware and grades in game. "
                                "Cooking choices are alternatives; only cooking_gift is allocated. Unknown recipes, counts and later gifts require checking."}
