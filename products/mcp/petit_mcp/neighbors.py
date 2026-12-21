"""Use catalogue gift preferences to help a player choose what to bring on a visit."""

from collections import Counter
from datetime import date, datetime
import json
from pathlib import Path
import re

from . import catalogue, recipe_book, recipes, sample, visits
from .harvest import ConflictingHarvest
from .ingredients import compare_stock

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
}


def category_hints(slug: str) -> dict | None:
    """Use the same dated community notes as Planet Journal, never for packing."""
    path = Path(__file__).with_name("gift-hints.json")
    if not path.exists():  # Editable installs read the Swift package resource directly.
        path = path.parents[2] / "ios/Sources/PlanetCore/gift-hints.json"
    if not path.is_file():
        return None
    notes = json.loads(path.read_text(encoding="utf-8"))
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


async def public_gift_corpus(language: str) -> tuple[dict, list]:
    """Fetch fixed public collections, independently of any player's bag or roster."""
    items, sources = {}, []
    langs = language if language == "eng" else f"{language},eng"
    for kind in ("furniture", "clothing", "recipe", "forage", "item", "crop", "critter"):
        result = await catalogue.fetch(f"/{kind}", langs=langs)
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


def bag_category_evidence(records, reports, corpus, language, hints, source_hints, reactions):
    """Compare positive dated stock locally; never turn a clue into an allocation."""
    items, sources = corpus
    candidates = []
    for count in records:
        key = count["item_id"]
        reaction = reactions.get(key, "unknown")
        if count["quantity"] <= 0 or (key not in items and reaction not in {"disliked", "conflicting"}):
            continue
        item = items.get(key, {"id": key})
        traits = catalogue.gift_traits(item, "eng")
        guide = category_matches(traits, hints) if hints else {"likes": [], "avoids": []}
        published = category_matches(traits, source_hints)
        if not any((*guide.values(), *published.values())) and reaction not in {"disliked", "conflicting"}:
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
    uncovered = sorted({hint for group in (hints or {}, source_hints) for direction in ("likes", "avoids")
                        for hint in group.get(direction, [])
                        if HINT_ALIASES.get(catalogue.name_key(hint), catalogue.name_key(hint)) not in supported})
    return {"category_candidates": candidates, "category_reference": sources,
            "catalogue_category_hints": source_hints,
            "unsupported_category_hints": uncovered,
            "category_coverage": "Only documented color, material, style, type, dish type and required ingredient labels are compared. "
                                 "Other categories and missing traits remain unknown. Clues do not confirm reactions or reserve stock."}


def neighbor_profile(entry: dict, language: str) -> dict:
    """Project public encounter and profile facts from the already-fetched entry."""
    profile = {}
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
    return profile


async def gift_names(refs: list[dict], language: str, *, practice: bool) -> dict:
    """Sample gift references include their own names and must stay off the public catalogue."""
    if practice:
        return {ref["id"]: catalogue.item_summary(ref, language) for ref in refs}
    return await catalogue.describe_items(refs, language)


async def visit(slug: str, language: str, candidates: list[str] | None) -> dict:
    practice = sample.sample_active.get() and slug.startswith("sample-")
    result = sample.resident_guide(slug) if practice else await catalogue.detail("neighbor", slug, language)
    if result["status"] != "ok":
        if not practice and result["status"] in {"source_unavailable", "rate_limited"} and (hints := category_hints(slug)):
            return {**result, "category_hints": hints,
                    "coverage": "Only dated community category hints are available. Exact gift reactions and bag choices are unconfirmed."}
        return result
    entry = result.pop("data")
    parsed = preferences_for(entry)
    if parsed is None:
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    refs, preferences = parsed
    profile = neighbor_profile(entry, language)
    hints = None if practice else category_hints(entry.get("slug", slug))
    source_hints = None
    if not practice and candidates is not None:
        # Explicit public item lookups can describe unlisted candidates. Journal gift planning
        # never passes its private recorded bag here.
        public_candidates = [key for key in dict.fromkeys(candidates) if catalogue.PUBLIC_ITEM.fullmatch(key)]
        if public_candidates:
            facts = (profile if language == "eng" else neighbor_profile(entry, "eng")).get("facts", {})
            source_hints = {direction: [part.strip() for part in re.split(r"[,·;]", facts.get(label, "")) if part.strip()]
                            for direction, label in (("likes", "also likes"), ("avoids", "also dislikes"))}
            selected_refs = [ref for ref in refs if ref["id"] in candidates]
            selected_refs.extend({"id": key} for key in public_candidates if key not in preferences)
            descriptions = await catalogue.describe_items(selected_refs, language, include_gift_traits=True)
        else:
            descriptions = await gift_names(refs, language, practice=practice)
    else:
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
    return {**result, "neighbor": catalogue.item_summary(entry, language),
            "neighbor_profile": profile,
            "catalogue_category_hints": catalogue_hints(entry) if not practice else {"likes": [], "avoids": []},
            "category_hints": hints,
            "birthday": (entry.get("birthday") or {}).get("value"), "gifts": ranked,
            "suggestion": best[0] if best else None,
            "selection": "player-supplied candidates" if candidates is not None else "catalogue-listed gifts",
            "coverage": "Reference preferences and public profile facts for the named Neighbor. Category preferences do not establish individual reactions. Unlisted gifts have unknown reactions. Your roster, Bond, encounter progress and today's gift status are unknown."}


def check_gift_count(gift: dict, reports: visits.GiftReports) -> None:
    """Keep the original quantity visible and flag a later matching gift on the choice itself."""
    if gifted := reports.after_count(gift["id"], gift.get("name"), gift["counted_at"]):
        gift["gifted_at"] = gifted
        gift["recount"] = f"Recount {gift.get('name') or gift['id']} before packing. A matching gift was reported after this count."


async def gift_from_records(slug: str, language: str, records: list[dict], gift_times: dict[str, datetime]) -> dict:
    """Match listed favorites to dated bag counts, keeping journal data on this installation."""
    plan = await visit(slug, language, None)
    if plan["status"] != "ok":
        return plan
    counts = {row["item_id"]: row for row in records}
    reports = visits.GiftReports(gift_times)
    available, unchecked, counted_zero = [], [], []
    for reaction in ("loved", "liked"):
        for item in plan["gifts"][reaction]:
            gift = {**item, "reaction": reaction}
            count = counts.get(item["id"])
            if count is None:
                unchecked.append(gift)
                continue
            gift.update(quantity=count["quantity"], counted_at=count["observed_at"])
            if count.get("source") == "screenshot":
                gift["count_source"] = count["source"]
            if count["quantity"] > 0:
                check_gift_count(gift, reports)
                available.append(gift)
            else:
                counted_zero.append(gift)
    # Keep loved before liked within each group, but try a count clear of later gifts first.
    available.sort(key=lambda gift: "recount" in gift)
    result = {"status": "ok", "source": plan["source"], "observed_at": plan["observed_at"],
            "neighbor": plan["neighbor"], "birthday": plan["birthday"], "stock_source": "player-recorded bag counts",
            "neighbor_profile": plan["neighbor_profile"],
            "category_hints": plan["category_hints"],
            "catalogue_category_hints": plan["catalogue_category_hints"],
            "exact_avoid_items": {key: plan["gifts"][key] for key in ("disliked", "conflicting")},
            "suggestion": available[0] if available else None, "recorded_choices": available,
            "check_bag_for": unchecked, "recorded_zero": counted_zero,
            "coverage": "Positive stock is from the last count. Confirm it before visiting. Daily gift availability and Bond are unknown."}
    source_hints = plan["catalogue_category_hints"]
    if records and (plan["category_hints"] or any(source_hints.values())):
        reactions = {item["id"]: reaction for reaction, items in plan["gifts"].items() for item in items}
        corpus = await public_gift_corpus(language)
        result.update(bag_category_evidence(records, reports, corpus, language, plan["category_hints"], source_hints, reactions))
    return result


async def cooking_gifts(gifts: dict, role: dict, states: recipes.PlanningStates, records: list[dict],
                        gift_times: dict[str, datetime], language: str, offset: int, *, learned_only: bool = False,
                        gift_effect: str | None = None, category_offset: int | None = None) -> dict:
    """Compare listed favorites first, then offer qualified category alternatives separately."""
    reactions = {item["id"]: item["reaction"] for field in ("recorded_choices", "check_bag_for", "recorded_zero")
                 for item in gifts[field] if item["id"].startswith("recipe.")}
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
    page["learned_only"] = learned_only
    page["offset"] = offset
    if page["status"] not in {"ok", "no_listed_recipe_gifts", "no_learned_recipe_gifts_recorded"}:
        return page
    candidates = [{**dish, "reaction": reactions[dish["recipe_id"]]} for dish in page["dishes"]]
    page["dishes"] = await recipes.compare_dishes(candidates, records, role["uid"], role["server"], language,
                                                  reports=visits.GiftReports(gift_times))
    page["suggested_recipe_id"] = next((dish["recipe_id"] for dish in page["dishes"]
        if dish["journal_state"] == "discovered" and dish["stock_status"] == "covered_by_recorded_counts"), None)
    page["coverage"] = ("Dishes are individually listed as loved or liked and compared separately against dated counts. "
                        "A suggested recipe is marked learned and its counted ingredients cover one batch. "
                        "A listed gift effect is separate from the Neighbor's reaction. "
                        "Verify current quantities, cookware and gift eligibility in game.")
    guide = gifts.get("category_hints") or {"likes": [], "avoids": []}
    published = gifts.get("catalogue_category_hints") or {"likes": [], "avoids": []}
    if (not page["suggested_recipe_id"] or category_offset is not None) and (guide["likes"] or published["likes"]):
        page["category_cooking"] = await category_cooking_gifts(
                gifts, reactions, states, records, role, gift_times, language,
                category_offset if category_offset is not None else 0,
                guide, published, learned_only=learned_only, gift_effect=gift_effect)
    return page


async def category_cooking_gifts(gifts, reactions, states, records, role, gift_times, language, offset,
                                 guide, published, *, learned_only, gift_effect):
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
    dishes = await recipes.compare_dishes(dishes, records, role["uid"], role["server"], language,
                                         reports=visits.GiftReports(gift_times))
    dishes.sort(key=lambda dish: (not dish["plausible"], dish["journal_state"] != "discovered"))
    return {**page, "dishes": dishes, "offset": offset, "category_reference": result,
            "coverage": "Category clues suggest gifts to try. Individual reactions, current stock and cookware ownership remain unconfirmed. "
                        "Avoid clues remain visible. Each dish is compared independently; no allocation is made."}


async def pack_round(itinerary: dict, records: list[dict], language: str, gift_times: dict[str, datetime]) -> dict:
    """Allocate one eligible gift per upcoming visit against the same recorded bag."""
    answer = {**itinerary, "packing_list": []}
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
        return answer
    return await pack_stops(answer, by_name, refs, records, language, gift_times)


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
                    gift_times: dict[str, datetime], visited: dict[str, str] | None = None, *,
                    calendar_only: tuple | None = None) -> dict:
    """Select birthdays of dated residents before allocating gifts from this player's recorded bag."""
    if roster.get("status") != "observed":
        return roster
    names, unnamed = visits.roster_names(roster)
    answer = {"status": "planned", "roster_observed_at": roster["observed_at"], "starting": starting.isoformat(),
              "days": days, "unnamed_roster_rows": unnamed, "unresolved": [], "suggestions": [], "packing_list": []}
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
            if visited and name.casefold() in visited:
                answer.setdefault("already_visited", []).append({**stop, "visited_at": visited[name.casefold()]})
            else:
                answer["suggestions"].append(stop)
    answer["suggestions"].sort(key=lambda row: (row["days_until"], row["name"].casefold()))
    if calendar_only is not None or not answer["suggestions"]:
        return answer
    return await pack_stops(answer, by_name, refs, records, language, gift_times)


async def session_birthdays(roles: list[dict], day: date, language: str, visits_since: datetime | None,
                            records: list[dict], roster: dict, latest_visits: list[dict], gift_times: dict[str, datetime],
                            *, calendar_only: tuple | None = None,
                            gift_reports: dict[str, str] | None = None) -> dict:
    """Reserve today's gifts from the same bag snapshot used by the rest of the plan."""
    if not roles:
        return {"status": "no_matching_role", "message": "A birthday lookup needs a matching planet with a saved roster."}
    if len(roles) > 1:
        return {"status": "choose_role", "message": "Choose one saved planet to check its birthdays."}
    visited = gift_reports or {}
    if visits_since is not None:
        visited = {row["name"].casefold(): row["visited_at"] for row in latest_visits
                   if datetime.fromisoformat(row["visited_at"]) >= visits_since}
    result = await birthdays(roster, records, day, 1, language, gift_times, visited=visited, calendar_only=calendar_only)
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
                         records: list[dict], roster: dict, latest: list[dict], gift_times: dict[str, datetime],
                         *, pack_round: bool, lowest_favor_first: bool = False, gifted_since: datetime | None = None,
                         gift_reports: dict[str, str] | None = None) -> tuple[dict | None, dict | None, list[dict]]:
    """Pack birthdays and remaining stops together before the same bag goes to recipes and sales."""
    if since is not None and gifted_since is not None:
        raise ConflictingHarvest("Choose visits_since to skip visits or gifted_since to skip gifts.")
    if pack_round and since is None and gifted_since is None:
        raise ConflictingHarvest("Give visits_since or gifted_since to set aside gifts for this round.")
    index = await neighbor_index(language) if pack_round and len(roles) == 1 else None
    birthday = None
    if day is not None:
        birthday = await session_birthdays(roles, day, language, since, records, roster, latest, gift_times,
                                           calendar_only=index, gift_reports=gift_reports)
    moves = []
    route = visits.include(moves, latest, roster, since, birthday,
                           lowest_favor_first=lowest_favor_first, gifted_since=gifted_since,
                           gift_reports=gift_reports) if len(roles) == 1 else None
    if route is None or index is None:
        return birthday, route, moves

    reference, by_name, refs = index
    names = route["remaining"]
    if names and reference["status"] != "ok":
        raise GiftGuideUnavailable("Couldn’t check gifts. Retry before using the remaining bag for cooking or selling.")
    # Build from displayed names only. A visit note never belongs in the play card.
    stops = [{"name": name} for name in names]
    packed = await pack_stops({"suggestions": stops}, by_name, refs, records, language, gift_times) if stops else {}
    hints = []
    for stop in packed.get("suggestions", []):
        hint = {"name": stop["name"], "gift_status": stop["gift_status"]}
        if stop.get("gift"):
            hint["gift"] = stop["gift"]
        elif stop.get("check_bag_for"):
            hint["check_bag_for"] = stop["check_bag_for"][:1]
        if stop.get("category_hints"):
            hint["category_hints"] = stop["category_hints"]
        for field in ("category_candidates", "category_reference", "catalogue_category_hints", "category_coverage", "unsupported_category_hints", "exact_avoid_items"):
            if field in stop:
                hint[field] = stop[field]
        hints.append(hint)
    route["gift_stops"] = hints
    route["packing_list"] = packed.get("packing_list", [])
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
        if gift and gift.get("recount"):
            reason += f" {gift['recount']} If you still have one, it’s a {gift['reaction']} gift."
        elif gift:
            label = gift.get("name") or gift["id"]
            reason += f" Your bag record from {gift['counted_at']} supports bringing one {label} ({gift['reaction']})."
        else:
            reason += " Check your bag before choosing a gift."
        moves.append({"action": f"Look for {stop['name']} for a birthday visit.", "reason": reason,
                      "source": "dated Planet Card and Miracle Parade", "observed_at": plan["roster_observed_at"],
                      "note": "Confirm the birthday event and gift availability in game."})
    return moves


async def pack_stops(answer: dict, by_name: dict, refs: list, records: list[dict], language: str,
                     gift_times: dict[str, datetime]) -> dict:
    # Resolve the source's public gift list independently of who is on a player's roster or what is in their bag.
    descriptions = await gift_names(refs, language, practice=sample.sample_active.get())
    bag = {record["item_id"]: record for record in records}
    stops, options = [], []
    for stop in answer["suggestions"]:
        planned = dict(stop)
        stops.append(planned)
        matches = by_name.get(catalogue.name_key(stop["name"]), [])
        if len(matches) != 1:
            planned["gift_status"] = "choose_catalogue_neighbor" if matches else "unmatched_name"
            if matches:
                planned["catalogue_matches"] = [catalogue.item_summary(entry, language) for entry, _ in matches]
            continue
        entry, parsed = matches[0]
        planned["catalogue_neighbor"] = catalogue.item_summary(entry, language)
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
    packing = allocate_gifts(options, bag, descriptions, visits.GiftReports(gift_times))
    if not sample.sample_active.get():
        packed_quantities = {row["id"]: row["pack_quantity"] for row in packing}
        corpus = None
        for stop, _ in options:
            if stop.get("gift"):
                continue
            entry, parsed = by_name[catalogue.name_key(stop["name"])][0]
            slug = entry.get("slug")
            hints = category_hints(slug) if isinstance(slug, str) else None
            source_hints = catalogue_hints(entry)
            if hints:
                stop["category_hints"] = hints
            if records and (hints or any(source_hints.values())):
                if corpus is None:
                    corpus = await public_gift_corpus(language)
                reactions = {key: next(iter(labels)) if len(labels) == 1 else "conflicting"
                             for key, labels in parsed[1].items()}
                stop.update(bag_category_evidence(records, visits.GiftReports(gift_times), corpus, language,
                                                  hints, source_hints, reactions))
                for candidate in stop["category_candidates"]:
                    packed_quantity = packed_quantities.get(candidate["id"], 0)
                    candidate["planned_pack_quantity"] = packed_quantity
                    candidate["planned_remaining_quantity"] = candidate["quantity"] - packed_quantity
                stop["category_candidates"].sort(key=lambda row: (not row["plausible"],
                                                                  row["planned_remaining_quantity"] == 0))
    return {**answer, "suggestions": stops, "packing_list": packing, "gift_status": "planned",
            "gift_coverage": "One loved or liked item per named visit where recorded quantities allow. Check the dated "
                             "counts and today's gift eligibility in game. Planning leaves your recorded bag unchanged."}


def allocate_gifts(options, bag, descriptions, reports: visits.GiftReports):
    """Fill the matched stops and build the packing list from their shared stock."""
    quantities = {item: record["quantity"] for item, record in bag.items()}
    requests = [{"label": stop["name"], "quantity": 1, "alternatives": [{"id": item} for item in eligible]}
                for stop, eligible in options]
    allocation = compare_stock(requests, quantities, in_order=True)
    remaining = quantities.copy()
    for slot in allocation["slots"]:
        for item, amount in slot["use"].items():
            remaining[item] -= amount
    choices = {}
    for item in {key for _, eligible in options for key in eligible if quantities.get(key, 0) > 0}:
        record = bag[item]
        gift = {**descriptions.get(item, {"id": item}), "counted_quantity": record["quantity"],
                "counted_at": record["observed_at"], "count_source": record.get("source", "player_report")}
        check_gift_count(gift, reports)
        choices[item] = gift
    packed = {}
    for (stop, eligible), slot in zip(options, allocation["slots"]):
        if not slot["use"]:
            if any(quantities.get(item, 0) > 0 for item in eligible):
                stop["gift_status"] = "recorded_stock_allocated_to_other_visits"
            elif stop["check_bag_for"]:
                stop["gift_status"] = "check_unrecorded_favorites"
            else:
                stop["gift_status"] = "recorded_favorites_empty" if eligible else "no_listed_favorites"
            continue
        # Reconsider this stop's stack and any spare favorites without taking another stop's gift.
        remaining[next(iter(slot["use"]))] += 1
        item = min((key for key in eligible if remaining.get(key, 0) > 0),
                   key=lambda key: ("recount" in choices[key], eligible[key] != "loved"))
        remaining[item] -= 1
        gift = choices[item]
        stop.update(gift_status="recount_before_packing" if "recount" in gift else "packed_from_recorded_bag",
                    gift={**gift, "reaction": eligible[item]})
        if item not in packed:
            packed[item] = {**gift, "pack_quantity": 0}
        packed[item]["pack_quantity"] += 1
    return list(packed.values())
