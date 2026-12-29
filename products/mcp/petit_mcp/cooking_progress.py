"""Dated cooking-screen reports and a shared-pantry progression plan."""

from datetime import UTC, datetime
from difflib import SequenceMatcher
import re
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, model_validator

from . import bag_names, catalogue, gathering, harvest, ingredient_groups, memos, recipe_book, recipes, visits
from .before_reset import ClockReport, VisitClock
from .collection import Name
from .ingredients import (BagSource, ItemCount, PlanetRole, available_counts, bag_counts_at, check_observation_time,
                          compare_stock, largest_batch, observation_time, plan_from_records, reserve_checks)

ReportId = Annotated[str, Field(pattern=r"^[a-zA-Z0-9_-]{1,80}$")]
Percent = Annotated[int, Field(ge=0, le=100, strict=True)]
Tier = Annotated[int, Field(ge=1, le=4, strict=True)]


class DishProgress(BaseModel):
    model_config = ConfigDict(extra="forbid")
    proficiency_percent: Percent | None = None
    proficiency_tier: Tier | None = None
    cooked_today: ItemCount | None = None
    daily_cap_reached: bool | None = None
    remaining_today: ItemCount | None = None

    @model_validator(mode="after")
    def consistent_cap(self):
        if self.daily_cap_reached is True and self.remaining_today not in (None, 0):
            raise ValueError("A reached cap cannot have remaining proficiency cooks.")
        if self.daily_cap_reached is False and self.remaining_today == 0:
            raise ValueError("A zero remaining count conflicts with an unreached cap.")
        return self


class CookingReport(PlanetRole):
    """One confirmed screen or player report. Omitted observations are unknown."""

    model_config = ConfigDict(extra="forbid")
    report_id: ReportId
    observed_at: AwareDatetime | None = Field(None, description="Omit for progress the player reports now. A screenshot needs its capture time.")
    source: BagSource = "player_report"
    chef_level: recipes.ChefLevel | None = None
    chef_xp: ItemCount | None = None
    chef_xp_target: ItemCount | None = None
    chef_xp_basis: Literal["into_level", "cumulative", "displayed_unknown"] | None = None
    learned_total: ItemCount | None = None
    cooked_total: ItemCount | None = None
    proficient_total: ItemCount | None = None
    # This is the player's identified game day, independent of civil midnight.
    game_day: Name | None = None
    repeat_xp_cap_reached: bool | None = None
    cookware: list[recipes.Cookware] | None = None
    locked_cookware: list[recipes.Cookware] | None = None
    milestone_notes: Name | None = None
    dishes: dict[recipe_book.RecipeId, DishProgress] = Field(default_factory=dict, max_length=200)

    @model_validator(mode="after")
    def valid_observation_time(self):
        self.observed_at = observation_time(self.source, self.observed_at)
        check_observation_time(self.observed_at)
        return self

    def values(self) -> tuple:
        return self.uid, self.server, self.report_id, self.model_dump_json(exclude_none=True)


def report_view(reports: list[dict], game_day: str | None, clock: VisitClock | None = None, *,
                now: datetime | None = None) -> dict:
    """Retain the latest observation of each independent fact across partial screenshots."""
    facts, dishes, last_daily, cookware = {}, {}, {}, {}
    future_reports = []
    instant = clock.now if clock else now or datetime.now(UTC)
    daily_fields = {"cooked_today", "daily_cap_reached", "remaining_today"}
    day_start = clock.day_start if clock else None
    for report in sorted(reports, key=lambda row: datetime.fromisoformat(row["observed_at"])):
        stamp = {"observed_at": report["observed_at"], "report_id": report["report_id"], "source": report["source"]}
        observed = datetime.fromisoformat(report["observed_at"])
        if observed > instant:
            future_reports.append(stamp)
            # A future-only appliance reading needs a check before a dish can use it.
            for field in ("cookware", "locked_cookware"):
                for appliance in report.get(field) or ():
                    cookware.setdefault(recipes.cookware_key(appliance), {**stamp, "value": "pending"})
            continue
        for field in ("chef_level", "chef_xp", "chef_xp_target", "chef_xp_basis", "learned_total", "cooked_total", "proficient_total",
                      "cookware", "locked_cookware", "milestone_notes"):
            if field in report:
                _observe(facts, field, report[field], stamp)
        # A partial report only updates the appliances it explicitly names.
        for field, status in (("cookware", "available"), ("locked_cookware", "locked")):
            for appliance in report.get(field) or ():
                _observe(cookware, recipes.cookware_key(appliance), status, stamp)
        daily_stamp = {**stamp, "game_day": report.get("game_day")}
        if clock is not None:
            today = day_start is not None and day_start <= observed
        else:
            today = game_day is not None and report.get("game_day") == game_day
        if "repeat_xp_cap_reached" in report:
            _observe(last_daily.setdefault("chef", {}), "repeat_xp_cap_reached", report["repeat_xp_cap_reached"], daily_stamp)
            if today:
                _observe(facts, "repeat_xp_cap_reached", report["repeat_xp_cap_reached"], daily_stamp)
        for recipe_id, entry in report.get("dishes", {}).items():
            dish = dishes.setdefault(recipe_id, {})
            for field, value in entry.items():
                if field in daily_fields:
                    _observe(last_daily.setdefault(recipe_id, {}), field, value, daily_stamp)
                if field not in daily_fields or today:
                    _observe(dish, field, value, stamp)
    return {"facts": facts, "dishes": dishes, "cookware": cookware, "game_day": game_day,
            **({"future_reports": future_reports} if future_reports else {}),
            "last_daily_observations": last_daily,
            "daily_coverage": ("Daily counters apply only to reports captured in the current game reset window. "
                               "Earlier counters remain historical." if clock else
                               "Only reports tied to the selected, confirmed game day affect today's rotation. "
                               "Other timed cap readings remain historical.")}


def chef_level_evidence(supplied: int | None, reports: list[dict]) -> dict | None:
    """Prefer a level given in the question, then the latest saved report, and name where it came from."""
    if supplied is not None:
        return {"level": supplied, "source": "player_supplied"}
    fact = report_view(reports, None)["facts"].get("chef_level")
    if fact is None:
        return None
    if fact["value"] is None:
        return {"level": None, "source": "conflicting_saved_reports", "observed_at": fact["observed_at"],
                "report_ids": fact.get("conflicting_reports", [fact["report_id"]]),
                "action": "Saved cooking reports from the same moment give different Chef Levels. Check the level in game."}
    return {"level": fact["value"], "source": "saved_cooking_report", "report_id": fact["report_id"],
            "observed_at": fact["observed_at"], "reported_as": fact["source"],
            "coverage": "The level you saved at that time. Raise it in game or give a newer level if it has changed."}


def _observe(facts: dict, field: str, reading, stamp: dict) -> None:
    prior = facts.get(field)
    if prior and datetime.fromisoformat(prior["observed_at"]) == datetime.fromisoformat(stamp["observed_at"]):
        if prior.get("value") != reading:
            reports = prior.get("conflicting_reports", [prior["report_id"]])
            facts[field] = {"value": None, **stamp, "conflicting_reports": [*reports, stamp["report_id"]]}
        return
    facts[field] = {"value": reading, **stamp}


def value(facts: dict, key: str):
    return facts.get(key, {}).get("value")


def cookware_check(station: str | None, evidence: dict | None) -> str | None:
    """Explain why an appliance needs a check before cooking."""
    if not station or evidence is None or evidence["value"] == "available":
        return None
    if evidence["value"] == "locked":
        return f"The {station} was reported locked. Unlock it before cooking."
    if evidence["value"] == "pending":
        return f"The {station} report is dated after this plan. Check its time and the appliance in game before cooking."
    return f"Reports disagree about the {station}. Check it in game before cooking."


async def visit_dish(role: dict, language: str, states: dict, records: list[dict], reports: list[dict],
                     gift_reports, *, bag: dict | None, keep: dict | None, gifts: dict | None, batches: dict | None) -> dict:
    """Compare a reward dish against the same commitments as the rest of the visit."""
    if batches and not (bag or {}).get("recipe_reserve"):
        return {"status": "check_reservations",
                "action": "Check the ingredients for your planned recipes before choosing another dish for the reward."}
    cooking = report_view(reports, None)
    result = await recipes.reward_dish(states, language, records, role["uid"], role["server"],
                                     reports=gift_reports, set_aside=harvest.reward_reserves(bag, keep, gifts),
                                     cookware=cooking["cookware"], chef_level=value(cooking["facts"], "chef_level"))
    if cooking.get("future_reports"):
        result["future_reports"] = cooking["future_reports"]
    return result


FOOTPRINT_DISH_CANDIDATES = 24


async def footprint_dish(role: dict, states: dict, cooking_reports: list[dict], records: list[dict], gift_reports,
                         bag: dict | None, clock: VisitClock, language: str) -> dict:
    """Name a learned dish for an open cooking Footprint from the stock left after gifts, goals and reserves."""
    if bag is not None and "stacks" not in bag and bag.get("status") in {"check_recipe_before_sale", "review_recipe_reserves"}:
        return {"status": "check_recipe_reserves",
                "action": "Check the ingredients for your planned recipes before choosing a dish for the Footprint."}
    learned = {key for key, state in states.items() if recipe_book.state_of(state) == "discovered"}
    if not learned:
        return {"status": "needs_learned_recipes",
                "action": "Cook any dish you know in game. Saving your recipe book lets the plan pick one from your bag."}
    records, _ = bag_counts_at(records, clock.now)
    if not any(row["quantity"] > 0 for row in records):
        return {"status": "needs_bag_counts", "action": "Cook any dish you know in game, or count your bag so the plan can pick one."}
    records, names = await bag_names.labelled(records, language)
    set_aside = {item: row["keep_quantity"] for item, row in ((bag or {}).get("keep_breakdown") or {}).items() if row.get("keep_quantity")}
    view = report_view(cooking_reports, None, clock)
    capped = {key for key, dish in view["dishes"].items()
              if value(dish, "daily_cap_reached") is True or value(dish, "remaining_today") == 0}
    level = value(view["facts"], "chef_level")
    reports = visits.GiftReports.for_times(gift_reports)
    best = None
    for group, is_capped in ((learned - capped, False), (learned & capped, True)):
        if not group:
            continue
        page = await recipes.discoveries(states, level, None, language, FOOTPRINT_DISH_CANDIDATES, 0, include_discovered=True,
                                         recipe_ids=group, prefer_low_cost=True)
        if page["status"] != "ok":
            return {"status": page["status"], "action": "The recipe list could not be read. Cook any dish you know in game."}
        candidates = [row for row in page["dishes"]
                      if cookware_check(row.get("cookware"), view["cookware"].get(recipes.cookware_key(row.get("cookware")))) is None]
        if not candidates:
            continue
        ranked = await recipes.compare_dishes(candidates, records, role["uid"], role["server"], language, first_covered=True,
                                              reports=reports, set_aside=set_aside)
        chosen = ranked[0]
        if chosen["stock_status"] in {"covered_by_recorded_counts", "check_ingredient_grades", "check_recent_gifts"}:
            best = (chosen, is_capped)
            break
        best = best or (chosen, is_capped)
    if best is None:
        return {"status": "check_cookware", "action": "Every learned dish needs an appliance a report shows locked or uncertain. Check your cookware."}
    dish, is_capped = best
    name = dish.get("name") or dish["recipe_id"]
    used = ", ".join(f"{row.get('name') or row['item_id']} ×{sum(slot['use'].get(row['item_id'], 0) for slot in dish['slots'])}"
                     for row in dish.get("counts_used", []) if any(row["item_id"] in slot["use"] for slot in dish["slots"]))
    covered = dish["stock_status"] in {"covered_by_recorded_counts", "check_ingredient_grades"}
    if covered and not is_capped:
        status, action = "dish_named", f"Cook {name}. It is learned, and your counted bag covers it ({used})"
        action += " after the stock set aside for gifts, goals and minimums." if set_aside else "."
        if dish["stock_status"] == "check_ingredient_grades":
            action += " Check the ingredient grades first."
    elif covered:
        status = "daily_cap_reported"
        action = (f"{name} is covered by your bag, but today's cooking report shows its daily cap. "
                  "Check in game whether cooking it still counts, or cook a different dish you know.")
    elif dish["stock_status"] == "check_recent_gifts":
        recount = "; ".join(row["action"] for row in dish.get("recount_before_cooking", []))
        status, action = "recount_first", f"{name} could work. {recount}"
    else:
        status = "no_covered_dish"
        action = ("No learned dish is covered by your counted bag after the stock set aside for gifts, goals and minimums. "
                  "Count the stacks you have, or cook any dish you know in game.")
    return {"status": status, "action": action, "dish": dish, **({"set_aside": set_aside} if set_aside else {}),
            **({"bag_names": names} if names else {}),
            "coverage": "Learned dishes from your saved recipe book, compared with dated counts left after protected stock. "
                        "Today's caps come from cooking reports made since the last reset. Check counts and cookware in game."}


def proficiency_level(dish: dict, tiers: list[dict]) -> int | None:
    tier_reading = dish.get("proficiency_tier")
    percent_reading = dish.get("proficiency_percent")
    tier = value(dish, "proficiency_tier")
    percent = value(dish, "proficiency_percent")
    from_percent = max((row["level"] for row in tiers if type(row.get("level")) is int
                        and type(row.get("from_percent")) is int and percent is not None
                        and percent >= row["from_percent"]), default=None)
    if tier_reading and percent_reading:
        tier_at = datetime.fromisoformat(tier_reading["observed_at"])
        percent_at = datetime.fromisoformat(percent_reading["observed_at"])
        if (tier is None and tier_at >= percent_at) or (percent is None and percent_at >= tier_at):
            return None
        if tier is not None and from_percent is not None and tier != from_percent:
            if tier_at == percent_at:
                return None
            return tier if tier_at > percent_at else from_percent
    return tier if tier is not None else from_percent


MECHANICS = {
    "checked": "2026-12-22",
    "source": "https://miracleparade.com/data/cooking",
    "daily_cap": "Per-dish gains are capped. Stop progressing a dish when its game screen reports the cap, and work on other dishes. Verify the reset in game.",
    "daily_cap_source": "https://gamewith.ai/petitplanet/en/articles/cooking-skill",
    "xp": "Published cumulative XP thresholds disagree (Lv. 7: 980 vs 960; Lv. 8: 1430 vs 1340). Use the displayed XP and target. AskPetitPlanet reports a separate repeat-cooking XP limit and XP from first discoveries after that limit. A per-dish cap alone does not establish whether Chef XP can still rise. Check both game indicators.",
    "xp_sources": ["https://askpetitplanet.com/guides/cooking-leveling", "https://petitplanet.life/cooking-level-guide/"],
    "proficiency": "Community guides disagree on daily cap magnitude and tier names. Use the numeric proficiency tier, the table's percentage and the actual promotion counter. Do not promise cooks or days to rank up.",
    "proficiency_source": "https://gamertagmythras.com/blog/petit-planet/petit-planet-cooking-guide",
    "official_launch_note": "https://www.hoyolab.com/article/47586862",
    "official_coverage": "Launch overview is cited by the community guide as confirming progressive rank requirements and proficiency sale bonuses. The original article did not render its body on the verification date; numerical limits remain community evidence.",
}


def _allocation(requirements: list[dict], counts: dict[str, int]) -> dict:
    # Preserve the allocator's ability to swap overlapping slots, preferring abundant stacks.
    ordered = [{**slot, "alternatives": sorted(slot["alternatives"],
                key=lambda item: (item.get("sell_price", 0) / max(1, counts.get(item["id"], 0)),
                                  -counts.get(item["id"], 0)))} for slot in requirements]
    return compare_stock(ordered, counts)


def _rotation(candidates: list[dict], counts: dict[str, int]) -> dict:
    """Give each eligible dish a chance before allocating additional confirmed daily cooks."""
    chosen, slots = [], []
    for row in candidates:
        if row["when"] != "today_check" or not row.get("requirements"):
            continue
        combined = slots + row["requirements"]
        if _allocation(combined, counts)["status"] == "covered_by_recorded_counts":
            chosen.append((row, 1))
            slots = combined
    for index, (row, crafts) in enumerate(chosen):
        remaining = row["remaining_proficiency_cooks"]
        if row["action"] != "raise_proficiency" or remaining is None or remaining <= crafts:
            continue
        fixed = [slot for other_index, (other, amount) in enumerate(chosen) if other_index != index
                 for slot in _scaled(other["requirements"], amount)]
        amount = largest_batch(row["requirements"], counts, 1, upper=remaining, alongside=fixed)
        if amount > crafts:
            chosen[index] = (row, amount)
    slots = [slot for row, amount in chosen for slot in _scaled(row["requirements"], amount)]
    allocation = _allocation(slots, counts)
    used = {}
    allocations = iter(allocation["slots"])
    actions = []
    for row, crafts in chosen:
        assigned = [next(allocations) for _ in row["requirements"]]
        for slot in assigned:
            for item, quantity in slot["use"].items():
                used[item] = used.get(item, 0) + quantity
        actions.append({"recipe_id": row["recipe_id"], "name": row["name"], "slug": row["slug"],
                        "action": row["action"], "crafts": crafts,
                        "slots": [{"label": slot["label"], "use": slot["use"]} for slot in assigned]})
    return {"actions": actions, "allocated_counts": used,
            "coverage": "One trial per dish before additional cooks with explicitly reported remaining daily capacity. Check the game after each cook; stop at the cap or target. Alternative rotations use the same starting stock independently."}


def _scaled(requirements: list[dict], amount: int) -> list[dict]:
    return [{**slot, "quantity": slot["quantity"] * amount} for slot in requirements]


def _daily_limit(dish: dict) -> tuple[str, list[str]]:
    """Use the latest cap evidence. Simultaneous contradictions need a check before a trial."""
    readings = [(key, dish[key]) for key in ("daily_cap_reached", "remaining_today") if key in dish]
    if not readings:
        return "today_check", []
    latest = max(datetime.fromisoformat(row["observed_at"]) for _, row in readings)
    current = [(key, row) for key, row in readings if datetime.fromisoformat(row["observed_at"]) == latest]
    capped = {row["value"] is True if key == "daily_cap_reached" else row["value"] == 0 for key, row in current}
    if len(capped) > 1 or any(row["value"] is None for _, row in current):
        ids = {report for _, row in current for report in row.get("conflicting_reports", [row["report_id"]])}
        return "check_daily_limit", sorted(ids)
    return ("later_reset" if True in capped else "today_check"), []


def _remaining_proficiency_cooks(dish: dict) -> int | None:
    """A later cap flag or cook count can supersede an exact remaining count."""
    remaining = dish.get("remaining_today")
    if remaining is None:
        return None
    observed_at = datetime.fromisoformat(remaining["observed_at"])
    for field in ("daily_cap_reached", "cooked_today"):
        if field in dish and datetime.fromisoformat(dish[field]["observed_at"]) > observed_at:
            return None
    return remaining["value"]


def _ingredients(requirements: list[dict], stock: dict, counts: dict[str, int], recount: dict[str, int]) -> list[dict]:
    """One line per distinct slot: its need, the counted stacks that fit and a few cheap others.

    Slots that accept the same items share a line, so a dish asking for two Grains reads as one need of two.
    A stack in recount was counted before a gift of the same item. It is neither held nor missing until recounted.
    """
    groups: dict[tuple, dict] = {}
    for slot, allocation in zip(requirements, stock["slots"], strict=True):
        key = slot["label"], slot.get("grade"), tuple(item["id"] for item in slot["alternatives"])
        line = groups.get(key)
        if line is None:
            groups[key] = {"slot": slot, "needed": slot["quantity"], "use": dict(allocation["use"]),
                           "unfilled": allocation["unfilled"]}
            continue
        for field, amount in (("needed", slot["quantity"]), ("unfilled", allocation["unfilled"])):
            line[field] = None if line[field] is None or amount is None else line[field] + amount
        for item, quantity in allocation["use"].items():
            line["use"][item] = line["use"].get(item, 0) + quantity
    lines = []
    for group in groups.values():
        slot = group["slot"]
        line = {"slot": slot["label"], "needed": group["needed"]}
        if slot.get("grade"):
            line["grade"] = slot["grade"]
        held = [f"{item.get('name') or item['id']} [{item['id']}] ×{counts[item['id']]}"
                + (f" · use {group['use'][item['id']]}" if group["use"].get(item["id"]) else "")
                for item in slot["alternatives"] if counts.get(item["id"])]
        if held:
            line["held"] = held
        if unsure := [f"{item.get('name') or item['id']} [{item['id']}] ×{recount[item['id']]} before a reported gift"
                      for item in slot["alternatives"] if item["id"] in recount]:
            line["recount_first"] = unsure
        if group["unfilled"] is None or group["unfilled"] > 0:
            line["unfilled"] = group["unfilled"]
        if cheap := [item.get("name") or item["id"] for item in slot["alternatives"]
                     if not counts.get(item["id"]) and item["id"] not in recount]:
            line["cheap_options"] = cheap
        if slot.get("other_fits"):
            line["more_fits"] = slot["other_fits"]
        if slot.get("options_partial"):
            line["more_may_fit"] = True
        lines.append(line)
    return lines


# Dishes are ranked best first, so the leaders earn every slot's detail and the rest a summary of what they lack.
DETAILED_DISHES = 8


def _candidate_view(row: dict, counts: dict[str, int], recount: dict[str, int], detailed: bool) -> dict:
    """Show a dish once: its slots with their allocation, not the same list twice."""
    hidden = {"requirements", "stock", "reference_details", "cookware_unlock"}
    view = {key: value for key, value in row.items() if key not in hidden}
    # A default says nothing, so only a dish's actual exceptions take space in the answer.
    for key, default in (("unconfirmed_conditions", []), ("reported_dish", {}), ("blocked_cookware", False),
                         ("daily_cap_unknown", False), ("detail_status", "ok")):
        if view.get(key) == default:
            del view[key]
    source = view.get("recipe_source")
    if isinstance(source, dict) and source == {"type": "chef", "chefLevel": view.get("chef_level")}:
        del view["recipe_source"]
    if "meal_effects" in view:
        view["meal_effects"] = [effect["name"] for effect in view["meal_effects"]]
    view["stock_status"] = row["stock"]["status"]
    lines = _ingredients(row["requirements"], row["stock"], counts, recount)
    if detailed:
        return {**view, "ingredients": lines}
    return {**view, "slots_still_unfilled": [line["slot"] for line in lines if "unfilled" in line]}


def _hoisted_cookware_unlock(*rows: dict) -> dict:
    """Appliance guidance repeats for every dish that needs the appliance, so show it once by appliance."""
    return {row["cookware"]: row["cookware_unlock"] for row in rows if row.get("cookware") and row.get("cookware_unlock")}


async def progression(uid: str, server: str, reports: list[dict], states: dict, records: list[dict],
                      language: str, game_day: str | None, target_level: int, set_aside: dict | None,
                      gift_reports=None, offset: int = 0, *, clock: ClockReport | None = None,
                      previous_game_day_start: datetime | None = None) -> dict:
    now = datetime.now(UTC)
    records, future_counts = bag_counts_at(records, now)
    records, names = await bag_names.labelled(records, language)
    visit_clock = None
    day_start = None
    if clock is not None:
        if game_day is not None:
            raise ValueError("Choose a game clock or a confirmed game-day label.")
        visit_clock = VisitClock.from_report(clock, now)
        day_start = visit_clock.day_start
        if day_start is None:
            raise ValueError("Choose the game server or give the next reset time shown in game with its time zone offset.")
    if previous_game_day_start is not None and (day_start is None or offset == 0):
        raise ValueError("Use next_page with a game clock to continue, or start a fresh cooking plan without it.")
    page_restarted = previous_game_day_start is not None and previous_game_day_start != day_start
    page_offset = 0 if page_restarted else offset
    view = report_view(reports, game_day, visit_clock, now=now)
    facts, dishes = view["facts"], view["dishes"]
    level = value(facts, "chef_level")
    reference = await recipes.chef_progress(level, language)
    tiers = reference.get("proficiency", [])
    qualified = [key for key, dish in dishes.items() if (proficiency_level(dish, tiers) or 0) >= 3]
    learned = {key for key, state in states.items() if recipe_book.state_of(state) == "discovered"}
    learned_total = value(facts, "learned_total")
    proficient_total = value(facts, "proficient_total")
    output = {"role": {"uid": uid, "server": server}, "report": view, "mechanics": MECHANICS,
              "reference": reference, "target_level": target_level, "known_learned_ids": sorted(learned),
              "observed_tier_3_or_higher": qualified, "reserved_counts": set_aside or {},
              "bag_status": "dated_counts" if records else "no_saved_counts",
              "repeat_xp_cap_reached": value(facts, "repeat_xp_cap_reached"),
              "milestones": [row for row in reference.get("milestones", []) if row["level"] <= target_level],
              "gate_progress": {"level_7": {"listed_target": 4, "observed_qualifying_dishes": len(qualified),
                                             "reported_qualifying_total": proficient_total,
                                             "remaining_from_report": max(0, 4 - proficient_total) if proficient_total is not None else None,
                                             "possibly_more_unreported": True},
                                "level_8": {"listed_target": 50, "reported_learned": learned_total,
                                             "remaining_from_report": max(0, 50 - learned_total) if learned_total is not None else None},
                                "level_10": {"listed_target": 8, "observed_qualifying_dishes": len(qualified),
                                              "reported_qualifying_total": proficient_total,
                                              "remaining_from_report": max(0, 8 - proficient_total) if proficient_total is not None else None,
                                              "possibly_more_unreported": True}}}
    if checks := reserve_checks(records, set_aside, gift_reports):
        output["reserve_checks"] = checks
    if future_marks := recipe_book.future_recipe_marks(states):
        output["future_recipe_marks"] = future_marks
    if future_counts:
        output["future_counts"] = future_counts
    if names:
        output["bag_names"] = names
    if visit_clock is not None and clock is not None:
        output["cooking_reset"] = visit_clock.reset_evidence(clock)
    if page_restarted:
        output["page_restarted"] = True
        output["page_notice"] = "The game-day window changed. Showing the first group of recipes for the current game day."
    if level is None:
        output["level_check"] = "Report the current Chef Level to confirm which discoveries are accessible."
    elif any(field in facts and datetime.fromisoformat(facts[field]["observed_at"]) < datetime.fromisoformat(facts["chef_level"]["observed_at"])
             for field in ("chef_xp", "chef_xp_target")):
        output["xp_check"] = "XP was observed before the latest level report. Confirm the current bar and target before estimating progress."
    # Cheap Simple dishes and reported near-threshold dishes are useful even before the next gate opens.
    limits = {key: _daily_limit(dish) for key, dish in dishes.items()}
    priority = {key: 2 if key in qualified else 1 if key in limits and limits[key][0] != "today_check"
                else -int(value(dishes.get(key, {}), "proficiency_percent") or 0)
                for key in learned}
    counts = available_counts(records, set_aside)
    # Public backlinks give an inexpensive shortlist from plentiful counted stacks. Exact slots still decide fit.
    pantry_priority = {}
    pantry_reference = []
    plentiful = sorted((key for key, quantity in counts.items()
                        if quantity > 0 and re.fullmatch(r"(?:crop|forage)\.[0-9]{1,24}", key)),
                       key=lambda key: (-counts[key], key))[:3]
    for key in plentiful:
        links = await catalogue.cooking_uses(key, language)
        pantry_reference.append({"item_id": key, "status": links.get("status"), "source": links.get("source")})
        for recipe_id in links.get("recipes", {}):
            pantry_priority[recipe_id] = pantry_priority.get(recipe_id, 0) - 1
    learned_page = await recipes.discoveries(states, level, None, language, 10, page_offset, include_discovered=True,
                                             recipe_ids=learned, recipe_priority=priority, prefer_low_cost=True)
    discovery_page = await recipes.discoveries(states, level, None, language, 10, page_offset,
                                               recipe_priority=pantry_priority, prefer_low_cost=True)
    pages = (learned_page, discovery_page)
    output["candidate_reference"] = [{key: item for key, item in page.items() if key != "dishes"} for page in pages]
    output["pantry_reference"] = pantry_reference
    candidates = []
    # Every stack the player holds is listed in the slots it fits, so the bag decides each dish.
    listed = ingredient_groups.holding({row["item_id"] for row in records} | set(set_aside or ()))
    for candidate in [row for page in pages for row in page.get("dishes", [])]:
        key = candidate["recipe_id"]
        known = key in learned
        dish = dishes.get(key, {})
        when, conflicting_ids = limits.get(key, ("today_check", []))
        unknown_unlock = not known and (candidate.get("chef_level") is None or level is None
                                        or candidate["journal_state"] in {"locked", "conflicting", "pending"})
        detail = await recipes.plan_dish_card(key, candidate.get("slug"), language, listed=listed)
        station = detail.get("station") or candidate.get("cookware")
        cookware = view["cookware"].get(recipes.cookware_key(station))
        blocked = cookware is not None and cookware["value"] != "available"
        requirements = detail.get("requirements", [])
        action = "discover" if not known else "raise_proficiency" if key not in qualified else "cook_for_other_goals"
        if action == "cook_for_other_goals" and not conflicting_ids:
            when = "optional"
        source = detail.get("recipe_source")
        if (blocked or detail.get("status") != "ok" or unknown_unlock
                or (not known and isinstance(source, dict) and source.get("type") not in (None, "chef"))):
            when = "check_unlock"
        candidates.append({**candidate, "when": when, "action": action, "reported_dish": dish,
                           "requirements": requirements, "recipe_source": detail.get("recipe_source"),
                           "reference_details": detail.get("reference_details", []),
                           "detail_status": detail.get("status", "unavailable"),
                           **({"ingredient_tables": detail["ingredient_tables"]} if detail.get("ingredient_tables") else {}),
                           **({"detail_action": detail["action"]} if detail.get("action") else {}),
                           "blocked_cookware": blocked, "cookware_evidence": cookware,
                           "remaining_proficiency_cooks": _remaining_proficiency_cooks(dish) if known and when == "today_check" else None,
                           "daily_cap_unknown": bool(conflicting_ids) or ("daily_cap_reached" not in dish and "remaining_today" not in dish)})
        if conflicting_ids:
            candidates[-1]["daily_limit_check"] = {
                "report_ids": conflicting_ids,
                "action": "Reports disagree about today's limit. Check the dish in game before cooking it.",
            }
    named_items = {row["item_id"]: row["name"] for row in records if row.get("name")}
    named_items.update({item["id"]: item.get("name") for row in candidates for slot in row["requirements"]
                        for item in slot["alternatives"] if item.get("name")})
    recount: dict[str, int] = {}
    if gift_reports:
        if checks := reserve_checks(records, set_aside, gift_reports, named_items):
            output["reserve_checks"] = checks
        for row in records:
            if gift_reports.after_count(row["item_id"], named_items.get(row["item_id"]), row["observed_at"]):
                counts.pop(row["item_id"], None)
                recount[row["item_id"]] = row["quantity"]
    for row in candidates:
        row["stock"] = _allocation(row["requirements"], counts)
    def cost(row):
        return sum(slot["quantity"] or 100 for slot in row["requirements"]) or 100

    def scarcity(row):
        return sum(amount / max(1, counts.get(item, 0)) for slot in row["stock"]["slots"]
                   for item, amount in slot["use"].items())

    def rank(row):
        percent = value(row["reported_dish"], "proficiency_percent") or 0
        return (row["stock"]["status"] != "covered_by_recorded_counts", cost(row), scarcity(row),
                row.get("listed_min_sell_price") or 0, -percent)

    ranked = sorted(candidates, key=rank)
    proficiency_first = sorted(ranked, key=lambda row: row["action"] != "raise_proficiency")
    discovery_first = sorted(ranked, key=lambda row: row["action"] != "discover")
    future = await recipes.discoveries(states, target_level, None, language, 10, 0,
                                       minimum_chef_level=level + 1) if level is not None and level < target_level else {}
    next_offset = next((page["next_offset"] for page in pages if page.get("next_offset") is not None), None)
    next_page: dict[str, int | str] | None = None
    if next_offset is not None:
        next_page = {"offset": next_offset}
        if day_start is not None:
            next_page["previous_game_day_start"] = day_start.isoformat()
    unlocks = _hoisted_cookware_unlock(*ranked, *future.get("dishes", []))
    if future:
        future = {**future, "dishes": [
            {key: ([effect["name"] for effect in value] if key == "meal_effects" else value)
             for key, value in dish.items() if key != "cookware_unlock"} for dish in future.get("dishes", [])]}
    output.update(status="ok" if all(page.get("status") == "ok" for page in pages) else "partial_reference",
                  candidates=[_candidate_view(row, counts, recount, index < DETAILED_DISHES) for index, row in enumerate(ranked)],
                  candidate_detail=f"Ingredient lines cover the first {DETAILED_DISHES} dishes. Check another dish's slots with plan_recipe_from_journal.",
                  rotations={"proficiency_first": _rotation(proficiency_first, counts),
                             "discovery_first": _rotation(discovery_first, counts)},
                  later_reset=[{"recipe_id": row["recipe_id"], "name": row["name"],
                                "wait": "Reported at its daily cap. Cook it after the reset that follows that report."} for row in ranked
                               if row["when"] == "later_reset"],
                  **({"cookware_unlock": unlocks} if unlocks else {}),
                  future_discoveries=future, recount_after_gifts=list(recount),
                  next_offset=next_offset, next_page=next_page,
                  # A stack named by any dish slot carries that name, so the bag reads without an extra lookup.
                  bag_counts=[{**row, "name": named_items[row["item_id"]]} if named_items.get(row["item_id"]) else row
                              for row in records],
                  guidance="Prioritize four qualifying dishes for Lv. 7 while building toward eight for Lv. 10. Discover affordable accessible recipes toward 50 for Banquets, then 65. After a per-dish cap, switch dishes or discover recipes; check XP and the game-day reset. Recount stale stacks and confirm grades. Trial cooks are conditional, not predicted gains.")
    return output


# One visible ingredient, or each one the quest names.
IngredientClue = Name | Annotated[list[Name], Field(min_length=1, max_length=5)]


def _word_coverage(clue: str, name: str) -> float:
    """Share of a dish name's words found in the clue in any order. "fruit milk with wheat" covers Fruity Wheat Milk."""
    clues, words = re.findall(r"\w+", clue), re.findall(r"\w+", name)
    found = sum(len(word) >= 3 and any(word == part or min(len(word), len(part)) >= 4 and
                                       (word.startswith(part) or part.startswith(word)) for part in clues) for word in words)
    return found / len(words) if found >= 2 else 0


def _named_foods(pantry: ingredient_groups.Pantry, dish_clue: str, listed: list[str]) -> tuple[dict[str, set[str]], list[str]]:
    """The foods the player named: each listed clue, then any food words inside the dish clue itself."""
    named = {clue: pantry.labels(clue) for clue in listed}
    unread = [clue for clue, labels in named.items() if not labels]
    words = re.findall(r"\w+", dish_clue)
    known = {catalogue.name_key(form) for clue in listed for form in (clue, *catalogue.singular_forms(clue))}
    while words:
        size = next((size for size in (3, 2, 1) if len(words) >= size and pantry.labels(" ".join(words[:size]))), None)
        if size:
            said = " ".join(words[:size])
            keys = {catalogue.name_key(form) for form in (said, *catalogue.singular_forms(said))}
            if not keys & known:
                named[said], known = pantry.labels(said), known | keys
        words = words[size or 1:]
    return {clue: labels for clue, labels in named.items() if labels}, unread


async def quest_dish(dish_clue: str, memo_query: str | None, uid: str, server: str, states: dict,
                     records: list[dict], language: str, set_aside: dict | None, gift_reports=None,
                     ingredient_clue: IngredientClue | None = None, order_reward_dough: int | None = None, *,
                     cookware: dict | None = None, ingredient_grade: str | None = None,
                     chef_evidence: dict | None = None) -> dict:
    """Resolve public names locally. A near match remains a candidate, even if affordable."""
    records, future_counts = bag_counts_at(records, datetime.now(UTC))
    records, names = await bag_names.labelled(records, language)
    ref = await catalogue.fetch("/search-index", lang=language)
    quest = await memos.plan(memo_query, None, language, 10, 0) if memo_query else None
    if ref.get("status") != "ok" or not isinstance(ref.get("data"), list):
        return {"status": "reference_unavailable", "memo": quest}
    clue = catalogue.name_key(dish_clue)
    foods = [ingredient_clue] if isinstance(ingredient_clue, str) else list(ingredient_clue or ())
    ingredient = catalogue.name_key(foods[0]) if len(foods) == 1 else ""
    # "Something with mushrooms" names no dish, so the ingredient is the only clue to a title.
    def titled(text):
        return any(text in catalogue.name_key(row.get(field)) for row in ref["data"] if row.get("kind") == "recipe"
                   for field in ("name", "alt"))
    if ingredient and ingredient != clue and ingredient in clue and not titled(clue) and titled(ingredient):
        clue = ingredient
    grade = catalogue.name_key(ingredient_grade)
    memo_clues = memos.recipe_clues(quest or {})
    choices = []
    for item in ref["data"]:
        if item.get("kind") != "recipe" or not item.get("slug") or not item.get("name"):
            continue
        aliases = {catalogue.name_key(item.get("name")), catalogue.name_key(item.get("alt"))} - {""}
        exact = clue in aliases
        named_in_memo = any(re.search(r"(?<!\w)" + re.escape(alias) + r"(?!\w)", text)
                            for alias in aliases for text in memo_clues)
        output = item.get("output")
        if not (exact or named_in_memo) and isinstance(output, dict) and output.get("kind") == "furniture":
            continue
        score = max(max(SequenceMatcher(None, clue, alias).ratio(), _word_coverage(clue, alias)) for alias in aliases)
        # "Egg" is not in "Veggie" or "Eggplant", so a very short clue has to be a word of the title.
        part = rf"(?<!\w){re.escape(clue)}s?(?!\w)" if len(clue) < 4 and clue.isascii() else re.escape(clue)
        if exact or named_in_memo or any(re.search(part, alias) for alias in aliases) or score >= 0.55:
            choices.append((exact, named_in_memo, score, item))
    choices.sort(key=lambda hit: hit[:3], reverse=True)
    # A named dish is the answer. Without one, look at what the dishes are made of.
    by_food = {}
    if not any(exact or named for exact, named, *_ in choices):
        pantry = await ingredient_groups.read_pantry(language)
        named_foods, unread = _named_foods(pantry, dish_clue, foods) if pantry else ({}, [])
        if named_foods or unread:
            by_food = ingredient_groups.dishes_with(pantry, named_foods, unread)
            for dish in by_food["dishes"]:
                if dish["recipe_id"] in states:
                    dish["learned_evidence"] = states[dish["recipe_id"]]
            index = {row["id"]: row for row in ref["data"] if row.get("kind") == "recipe" and row.get("slug") and row.get("name")}
            shortlisted = {item["id"] for *_, item in choices}
            choices += [(False, False, 0, index[dish["recipe_id"]]) for dish in by_food["dishes"][:3]
                        if dish["recipe_id"] in index and dish["recipe_id"] not in shortlisted]
        elif foods and not pantry:
            by_food = {"status": "reference_unavailable", "named": foods}
    takes_all = {dish["recipe_id"] for dish in by_food.get("dishes", [])}
    exact_matches = {item["id"]: item["name"] for exact, _, _, item in choices if exact}
    memo_matches = {item["id"]: item["name"] for _, named, _, item in choices if named}
    conflict = {}
    if exact_matches and memo_matches and exact_matches.keys().isdisjoint(memo_matches):
        conflict["clue_conflict"] = {
            "exact_name_matches": [{"recipe_id": ref, "name": name} for ref, name in exact_matches.items()],
            "memo_matches": [{"recipe_id": ref, "name": name} for ref, name in memo_matches.items()],
            "action": "The dish title and matching Memo point to different recipes. Check the current objective and recipe card before cooking.",
        }
    results = []
    listed = ingredient_groups.holding({row["item_id"] for row in records} | set(set_aside or ()))
    # Dishes that take every named food keep their place beside looser title matches.
    choices.sort(key=lambda hit: (hit[0], hit[1], hit[3]["id"] in takes_all), reverse=True)
    for exact, named, _, item in choices[:4 if takes_all else 8]:
        detail = await recipes.plan_dish_card(item["id"], item["slug"], language, listed=listed)
        if detail.get("status") == "ok":
            detail = plan_from_records(detail, uid, server, records, set_aside=set_aside, reports=gift_reports)
            station = detail.get("station")
            cookware_evidence = (cookware or {}).get(recipes.cookware_key(station))
            if cookware_evidence is not None:
                detail["cookware_evidence"] = cookware_evidence
            check = cookware_check(station, cookware_evidence)
            if check:
                detail["cookware_action"] = check + " The pantry and reward figures are estimates for after that check."
            source = detail.get("recipe_source")
            required = source.get("chefLevel") if isinstance(source, dict) and source.get("type") == "chef" else None
            if level_check := recipes.chef_level_check(required if type(required) is int else None, chef_evidence):
                detail["chef_level_check"] = level_check
            stock = detail["stock_comparison"]
            if order_reward_dough is not None:
                prices = {}
                for slot in detail["requirements"]:
                    for option in slot["alternatives"]:
                        if "sell_price" in option:
                            prices.setdefault(option["id"], set()).add(option["sell_price"])
                used = [(item, amount) for slot in stock["slots"] for item, amount in slot["use"].items()]
                conflicting_prices = sorted({item for item, _ in used if len(prices.get(item, ())) > 1})
                cost = sum(next(iter(prices[item])) * amount for item, amount in used) if (
                    used and stock["status"] == "covered_by_recorded_counts" and not stock.get("recount_before_cooking")
                    and all(len(prices.get(item, ())) == 1 for item, _ in used)) else None
                detail["order_reward_comparison"] = {"player_reported_reward_dough": order_reward_dough,
                    "listed_raw_sell_value": cost, "difference_before_other_costs": order_reward_dough - cost if cost is not None else None,
                    **({"conflicting_price_items": conflicting_prices} if conflicting_prices else {}),
                    "coverage": "Compare published raw sell value of the allocated stacks with the reported reward. Availability, replacement cost, actual grade and other rewards remain separate."}
            if ingredient or grade:
                detail["ingredient_clue_matches"] = [
                    slot for slot in detail["requirements"]
                    if (not grade or grade == catalogue.name_key(slot.get("grade")))
                    and (not ingredient or ingredient in catalogue.name_key(slot["label"])
                         or any(ingredient in catalogue.name_key(option.get("name")) for option in slot["alternatives"]))
                ]
        results.append({"name": item["name"], "recipe_id": item["id"], "slug": item["slug"],
                        "exact_name": exact, "named_in_memo": named,
                        **({"takes_named_ingredients": True} if item["id"] in takes_all else {}),
                        "learned_evidence": states.get(item["id"], "unrecorded"),
                        "recipe": detail})
    if ingredient or grade:
        # A slot clue can break a tie in name evidence, but it does not confirm the requested dish.
        results.sort(key=lambda row: (row["exact_name"], row["named_in_memo"],
                                      bool(row["recipe"].get("ingredient_clue_matches"))), reverse=True)
    dishes = [row for row in results if row["recipe"].get("status") == "ok"]
    table = teachers = None
    if dishes:
        table = await catalogue.fetch("/datasets/cooking", langs=language if language == "eng" else f"{language},eng")
        by_id = recipes.secret_recipe_teachers(table.pop("data", {}), language)
        for dish in dishes:
            if listed := by_id.get(dish["recipe_id"]):
                dish["listed_recipe_teachers"] = listed
        # Older profiles may carry a title where the table has no link.
        if any("listed_recipe_teachers" not in row for row in dishes):
            teachers = await recipes._include_recipe_teachers(dishes, language)
    if results:
        for row in results:
            if row["exact_name"] or row["named_in_memo"]:
                await gathering.include_recipe_stops(row["recipe"], language)
    used_names = {used["item_id"]: used["name"] for row in results
                  for used in row["recipe"].get("stock_comparison", {}).get("records_used", []) if used.get("name")}
    checks = reserve_checks(records, set_aside, gift_reports, used_names)
    return {"status": "candidates" if results else "no_matches", **conflict, "memo": quest,
            **({"by_ingredients": by_food} if by_food else {}), "matches": results,
            **({"reserve_checks": checks} if checks else {}),
            **({"chef_level_evidence": chef_evidence} if chef_evidence else {}),
            **({"bag_names": names} if names else {}),
            **({"future_counts": future_counts} if future_counts else {}),
            "teacher_reference": teachers, "cooking_teacher_reference": table,
            "total_candidates": len(choices), "coverage": "Confirm the exact quest objective and recipe card. A name match or guessed ingredient never records a learned recipe. A grade slot still needs in-game confirmation. Compare the order reward separately before spending reserved ingredients."}
