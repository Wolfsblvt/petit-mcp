"""Show a first move from the same private play plan an assistant can read."""

import argparse
import asyncio
from datetime import date, datetime, timedelta
import logging
import os
import re
import time
from pathlib import Path
from typing import get_args
from uuid import uuid4

from pydantic import TypeAdapter, ValidationError, validate_call

from . import before_reset, catalogue, daily_tasks, farming, gathering, hunting, neighbors, omnidex_rewards, recipes, seed_shopping, visits
from .collection import Category
from .harvest import ConflictingHarvest, Harvest, HarvestStack
from .ingredients import BagCounts, PlanetRole
from .market import unit_bid
from .planning import is_open_goal
from .progress import ReadingSource
from .server import (GoalId, add_collection_names, edit_goal, find_dishes_from_my_bag, find_goals_by_ingredient,
                     forget_crop_watch, forget_ingredient_count, forget_neighbor_visit,
                     get_crop_price_history, get_market_observation, get_reading_coverage, get_returning_player_brief, get_web_check_in,
                     journal, list_collection_entries, list_crop_field_reports, list_crop_watches, list_goals, dated_ingredient_counts,
                     list_neighbor_reports, list_neighbor_visits, narrow_creature_sighting, plan_before_reset, plan_crafting_session, plan_creature_outing,
                     plan_crop_breeding, plan_dish_discoveries, compare_harvest_sale, plan_neighbor_gift_round, plan_neighbor_round,
                     plan_recipe_from_journal, plan_resident_birthdays, plan_seed_shopping, plan_snowfall_invitation, plan_snowfall_keepsake,
                     record_bag_counts, record_named_bag_counts, record_neighbor_visit,
                     record_collection_entry, record_collection_page, save_goal, set_collection_state,
                     watch_crop_price, what_should_i_do_next)


def plain(value: str) -> str:
    """Keep player and catalogue text on its own printable terminal line."""
    return " ".join("".join(c if c.isprintable() else " " for c in value).split())


def minutes_text(count: int) -> str:
    return f"{count} minute" if count == 1 else f"{count} minutes"


def observation_time(value: str, *, seconds: bool = False) -> str:
    """Display an observation in this computer's timezone when the reading specifies an offset."""
    try:
        stamp = datetime.fromisoformat(value)
    except ValueError:
        return plain(value)
    pattern = "%Y-%m-%d %H:%M:%S %z" if seconds else "%Y-%m-%d %H:%M %z"
    return stamp.astimezone().strftime(pattern) if stamp.utcoffset() is not None else plain(value)


def refresh_messages(report: dict) -> list[str]:
    """Explain why dates in a plan or comparison can lag behind play."""
    lines = []
    labels = {"omnidex": "Omnidex", "neighbors": "Neighbors", "shop": "Shop",
              "crop_list": "Crop board", "seed_list": "Seed board"}
    for section, stamp in (report.get("reading_times") or {}).items():
        if section in labels:
            lines.append(f"{labels[section]} observed {observation_time(stamp)}")
    for source, warning in (report.get("refresh_warnings") or {}).items():
        label = "Market" if source == "market" else "Planet Card"
        saved = " | Saved " + plain(warning["observed_at"]) if warning.get("observed_at") else ""
        lines.append(f"{label} refresh failed{saved}. " + plain(warning["action"]))
    if report.get("market_scope"):
        lines.append(plain(report["market_scope"]))
    return lines


def display_changes(brief: dict, *, interactive: bool = False) -> str:
    """Display each comparison against its own dated source, including gaps in what can be compared."""
    plan = brief["planet_progress"]
    lines = ["Changes in your saved readings", *refresh_messages(brief)]
    if brief["requested_since"]:
        lines.append("Requested since " + observation_time(brief["requested_since"]))
    if role := plan.get("role"):
        lines.append(f"Planet {plain(role['uid'])} | {plain(role['server'])}")
        reports = brief.get("collection_reports")
        if reports and (reports["entries"] or reports["offset"]):
            lines.extend(["", "Your collection reports", reports["coverage"]])
            if not reports["entries"]:
                lines.append("No reports on this page.")
            for number, entry in enumerate(reports["entries"], reports["offset"] + 1):
                lines.append(f"   {entry['state'].capitalize()} · {plain(entry['name'])} · {plain(entry['entry_id'])}"
                             f" · {observation_time(entry['observed_at'])}")
                if interactive and entry.get("has_note"):
                    lines.append(f"      Read my note · type 'changes note {number}'")
            for label, key in [("Previous", "previous_offset"), ("Next", "next_offset")]:
                if reports[key] is not None:
                    if interactive:
                        lines.append(f"{label} reports · type 'changes {label.lower()}'")
                    else:
                        lines.append(f"{label} reports · use the same command with --collection-offset {reports[key]}")
    else:
        roles = plan.get("roles", [])
        if roles:
            lines.append("Choose a saved planet with --uid and --server before changes:")
            lines.extend(f"   {plain(r['uid'])} | {plain(r['server'])}" for r in roles)
        else:
            lines.append("Save a Planet Card to compare this planet on a later visit.")
    sections = ([("Planet progress", plan), ("Resident Neighbors", brief["neighbor_roster"])] if role else [])
    sections.append(("Home crop bids", brief["home_crop_bids"]))
    sections.extend((f"Shop {shelf}", result) for shelf, result in brief["home_shelves"].items())
    gaps = {"needs_baseline": "No saved reading for this section.", "needs_stock_reading": "No saved shelf reading.",
            "needs_shop_reading": "No saved crop bid reading.", "first_observation": "Only one reading saved.",
            "no_baseline_at_requested_time": "No reading at or before the requested time.",
            "needs_earlier_reading": "No earlier reading for this comparison.",
            "no_later_observation": "No newer reading since the requested time.",
            "no_newer_reading": "No newer reading since the requested time."}
    for title, section in sections:
        lines.extend(["", title])
        before = section.get("compared_with") or section.get("since")
        after = section.get("observed_at") or section.get("until") or section.get("last_seen")
        if after:
            interval = (observation_time(before) + " to ") if before else "Last observed "
            lines.append(interval + observation_time(after))
        sources = [section.get(key) for key in ("earlier_source", "latest_source", "source")]
        if section.get("source_filter") and not any(sources):
            sources.append(section["source_filter"])
        if any(sources):
            lines.append(" · ".join(plain(source) for source in dict.fromkeys(sources) if source))
        if section.get("comparison_note"):
            lines.append(plain(section["comparison_note"]))
        if section.get("period_expired"):
            lines.append("The displayed bid period has ended.")
        if section["status"] in gaps:
            lines.append(gaps[section["status"]])
            continue
        details = []
        if "compared_fields" in section and not section["compared_fields"]:
            details.append("No counter appeared in both readings.")
        for change in section.get("changes", []):
            if "field" in change:
                field = " / ".join(part.replace("_", " ").capitalize() for part in plain(change["field"]).split("."))
                details.append(f"{field}: {change['from']} to {change['to']}")
            else:
                details.append(f"{plain(change.get('name') or change['id'])}: {change['before']} to {change['after']} Dough each")
        for change in section.get("favor_level_changes", []):
            details.append(f"{plain(change['name'])} · Reported favor: {change['before']} to {change['after']}")
        for change in section.get("profile_label_changes", []):
            label = "Galaxy name" if change["field"] == "galaxy" else "Planet name"
            details.append(f"{label}: {plain(change['from'])} to {plain(change['to'])}")
        if progress := section.get("record_card_omnidex_progress"):
            before_label = plain(progress["from"]) if progress["from"] is not None else "not reported"
            after_label = plain(progress["to"]) if progress["to"] is not None else "not reported"
            details.append(f"Record card · Omnidex progress: {before_label} to {after_label}")
        for key, label in [("newly_listed", "Newly listed"), ("no_longer_listed", "No longer listed"),
                           ("unconfirmed_additions", "Possibly newly listed"), ("unconfirmed_removals", "Possibly no longer listed"),
                           ("only_in_earlier", "Count only in earlier reading"), ("only_in_latest", "Count only in latest reading"),
                           ("incomparable_ids", "Bids without two comparable prices")]:
            items = section.get(key, [])
            if items:
                names = [plain(str(item.get("name") or item["id"])) if isinstance(item, dict) else plain(item) for item in items]
                details.append(label + ": " + ", ".join(names))
        if section.get("earlier_unnamed_rows") or section.get("latest_unnamed_rows"):
            details.append(f"Unnamed roster entries: {section['earlier_unnamed_rows']} earlier, {section['latest_unnamed_rows']} latest.")
        unidentified = section.get("unidentified_rows")
        if (any(unidentified.values()) if isinstance(unidentified, dict) else unidentified):
            details.append("Some rows had no item ID.")
        lines.extend(details or ["No changes identified between the two readings."])
        if unfinished := section.get("unchanged_unfinished"):
            lines.append("Unfinished collections with the same count")
            for item in unfinished:
                lines.append(f"   {plain(item['category'])} · {item['collected']} of {item['total']}")
            lines.append("Both readings show these counts. They can’t tell what you played in between.")
    lines.extend(["", brief["coverage"]])
    return "\n".join(lines)


def unsold_stacks(target: dict) -> str:
    """Only these offered units have a price and remain after the proposed sale."""
    return ", ".join(f"{r['quantity']} x {plain(r['crop'])}" for r in target["unsold_priced_stacks"])


def target_alternatives(target: dict) -> list[str]:
    """Keep fallback bids separate from the sale of all priced stacks."""
    lines = []
    if backup := target.get("backup_buyer"):
        stacks = " + ".join(f"{r['quantity']} x {plain(r['crop'])} at {plain(r['visit_code'] or 'home')}"
                            for r in backup["lines"])
        lines.append(f"If {plain(target['visit_code'])} is unavailable: {stacks} = {backup['proceeds_dough']} Dough.")
        if gap := backup["short_by_dough"]:
            lines.append(f"Still needed with this buyer: {gap} Dough on confirmed bids.")
    home = target.get("home_alternative")
    if not home:
        return lines
    if not home["lines"]:
        lines.append("Staying home? No confirmed positive home bids for these stacks.")
    else:
        stacks = " + ".join(f"{r['quantity']} x {plain(r['crop'])} at {r['unit_bid']}" for r in home["lines"])
        lines.append(f"Staying home? {stacks} = {home['proceeds_dough']} Dough.")
        if gap := home["short_by_dough"]:
            lines.append(f"Still needed at home: {gap} Dough on confirmed bids.")
    if missing := home["unpriced_crops"]:
        lines.append("Check missing home bids for " + ", ".join(map(plain, missing)) + ".")
    return lines


def harvest_lines(sale: dict) -> list[str]:
    """Show which stacks to carry on the single trip the planner selected."""
    if sale["status"] == "choose_crop_id":
        return ["", "Use the matching crop ID in 'harvest' or --sell:"] + [
            f"   {plain(str(row['id']))} | {plain(row.get('name') or 'Unknown name')}" for row in sale["choices"]]
    if sale["status"] != "compared":
        return []
    trips = sale["complete_trips"] or sale["partial_trips"]
    option = trips[0] if trips else sale["home"]
    lines = ["", "Your harvest"]
    if target := sale.get("target_sale"):
        lines.append(f"   Raise {target['target_dough']} Dough")
        for item in target["lines"]:
            where = plain(item["visit_code"] or "home")
            lines.append(f"   {item['quantity']} x {plain(item['crop'])}: {where} at {item['unit_bid']} = {item['proceeds_dough']} Dough")
        lines.append(f"   From this sale: {target['proceeds_dough']} Dough")
        if left := unsold_stacks(target):
            lines.append("   Left from the priced stacks: " + left)
        if target["short_by_dough"]:
            lines.append(f"   Still needed: {target['short_by_dough']} Dough")
        lines.extend("   " + text for text in target_alternatives(target))
        lines.append("   Alternative: sell all priced stacks instead")
        if option["visit_code"] and option["visit_code"] != target["visit_code"]:
            lines.append(f"   For all priced stacks, check {plain(option['visit_code'])}. Choose one plan for these crops.")
    for row in option["lines"]:
        stack = f"{row['quantity']} x {plain(row.get('display_name') or row['crop'])}"
        if row["proceeds"] is None:
            lines.append(f"   {stack}: no confirmed bid")
        else:
            destination = plain(option["visit_code"]) if row["sell_at"] == "visit" else "home"
            lines.append(f"   {stack}: {destination} at {row['unit_bid']} = {row['proceeds']} Dough")
    if option["total_proceeds"] is not None:
        lines.append(f"   Total: {option['total_proceeds']} Dough")
    elif option["unpriced_stacks"] < len(option["lines"]):
        lines.append(f"   Priced stacks: {option['known_proceeds']} Dough")
    else:
        lines.append("   No stack has a confirmed price.")
    if trips:
        lines.append("   Confirm the visit code and bids before travelling.")
    return lines


def milestone_rewards(mark: dict) -> str:
    return ", ".join(f"{plain(r['name'])} x {r['quantity']}" for r in mark["rewards"]
                     if r.get("quantity") is not None and r.get("name"))


def task_label(task: daily_tasks.VisibleTask) -> str:
    suffix = f" (set {task.set_number})" if task.set_number else ""
    return f"{daily_tasks.BOARD_NAMES[task.board]} | {plain(task.title)}{suffix}"


def task_lines(report: daily_tasks.Checklist, daily: dict) -> list[str]:
    """Keep edit numbers stable when a completion changes the recommended order."""
    lines = ["", "Your task boards for this visit"]
    if report.skip_guide:
        lines.append("Using your entries only. Type 'tasks guide' to match objectives and rewards again.")
    elif daily.get("status") != "ok":
        lines.append("The task guide is unavailable. Your selections are still here. Type 'tasks manual' to skip lookups.")
    for number, task in enumerate(report.tasks, 1):
        completion = report.completion(task)
        state = "unknown" if completion is None else "done" if completion else "open"
        lines.append(f"   {number}. [{state}] {task_label(task)}")
    for activity in daily.get("activities", []):
        numbers = [str(i + 1) for task in activity["tasks"] for i in task["report_indices"]]
        lines.append(f"   {plain(activity['action'])} | check " + ", ".join(numbers))
    for task in daily.get("unresolved", []):
        if task["status"] == "choose_set":
            numbers = ", ".join(str(i + 1) for i in task["report_indices"])
            lines.append(f"   Check the set for {numbers}. Remove a duplicate or use 'tasks add' with the set number.")
        elif task["status"] == "completion_unknown":
            lines.append(f"   Check whether {plain(task['title'])} is complete in game.")
        else:
            lines.append(f"   Check the objective for {plain(task['title'])} in game.")
    if report.bazaar_first_completed is not None:
        detail = f"First Bazaar: {report.bazaar_first_completed} completed"
        if mark := daily.get("one_time_bazaar_milestones", {}).get("next_threshold"):
            detail += f", {mark['remaining']} more to reach {mark['threshold']}"
            if rewards := milestone_rewards(mark):
                detail += " for " + rewards
        lines.append(detail)
    lines.append("Check counters separately in game. Tasks have no time estimate.")
    return lines


def plot_lines(plan: dict) -> list[str]:
    """Keep unknown conditions visible after the first recommended action."""
    plot, target = plan["plot"], plan["target"]
    crop = plan.get("crop") or {}
    name = crop.get("name") or plot.get("crop") or "Any crop"
    grade = target["grade"].replace("_", " ").title()
    lines = ["", f"Plot check | {plain(name)} | {grade} target"]
    if plot.get("watered_this_stage") is True and plot.get("pests_present") is False:
        lines.append("   Reported watered and free of pests this stage.")
    if plan["status"] != "planned":
        lines.append("   Farming guide unavailable. Check this stage in game or try again.")
    for step in plan["care_now"]:
        lines.append("   " + plain(step["action"]))
    if target["required_skill"] is not None:
        requirement = f"   Requires Farming Skill {target['required_skill']}"
        if plot.get("farming_skill"):
            requirement += f" | reported level {plot['farming_skill']}"
        lines.append(requirement)
    if target["growing_conditions"]:
        lines.append("   " + plain(target["growing_conditions"]))
    if crop.get("status") == "listed":
        variants = [plain(row["name"]) for row in crop["listed_target_variants"] if row.get("name")]
        if variants:
            lines.append("   " + ", ".join(variants))
    elif crop.get("choices"):
        lines.append(f"   {plain(name)} is not in the public crop list. Crops: " + ", ".join(plain(c) for c in crop["choices"] if c))
    elif crop:
        lines.append("   Seed details unavailable.")
    if milestone := plan["next_listed_skill_level"]:
        details = [plain(value) for value in (milestone["goal"], milestone["perk"]) if value]
        lines.append("   " + " | ".join([f"Next level {milestone['level']}", *details]))
    lines.append("   Miracle Parade | Your report applies to this stage. Harvest time and grade are uncertain.")
    return lines


def crafting_lines(cooking: dict, *, details: bool = False) -> list[str]:
    """Summarize shared shortages and optionally show how the bag fills each slot."""
    stock = cooking.get("stock_comparison", {})
    lines = [plain(row["action"]) for row in stock.get("recount_before_cooking", [])]
    if future := stock.get("future_counts"):
        lines.insert(0, future_count_warning(future, "cooking"))
    for option in stock.get("smaller_batches", []):
        lines.append("   " + plain(option["action"]))
    records = {row["item_id"]: row for row in stock.get("records_used", [])}
    if cooking.get("failed_recipe"):
        lines.append(f"   Could not read {plain(cooking['failed_recipe'])}: {plain(cooking['status'])}")
    for dish in cooking.get("recipes", []):
        lines.append(f"   {dish['crafts']} x {plain(dish.get('name') or dish['slug'])}")
        if not dish["requirements"]:
            lines.append("      Check the ingredients in game. The catalogue supplied no slots.")
        for slot in dish["requirements"]:
            missing = slot["stock"]["unfilled"]
            label = plain(slot.get("label") or "Ingredient")
            if details and slot["stock"]["needed"] is not None:
                grade = " | " + plain(str(slot["grade"])) if slot.get("grade") else ""
                lines.append(f"      {slot['stock']['needed']} x {label}{grade}")
                for item, amount in slot["stock"]["use"].items():
                    record = records[item]
                    name = plain(record.get("name") or item)
                    lines.append(f"         Use {amount} x {name} | counted {observation_time(record['observed_at'])}")
            if missing is None or not slot.get("alternatives"):
                lines.append(f"      {label}: check the required quantity and options in game.")
            elif missing:
                lines.append(f"      {label}: {missing} still unfilled from recorded counts.")
                if swap := slot["stock"].get("swap_to_check"):
                    lines.append("      " + plain(swap["instruction"]))
    return lines


def future_count_warning(records: list[dict], action: str = "packing") -> str:
    """Explain why a saved observation was left out of this visit's budget."""
    names = ", ".join(plain(row["item_id"]) for row in records)
    return f"Check these counts dated after the plan before {action}: {names}."


def display(plan: dict, *, available_planets: list[dict] | None = None, interactive: bool = False,
            checklist: daily_tasks.Checklist | None = None) -> str:
    """Render the recommended actions with their evidence and any player-estimated budget."""
    lines = ["Your Petit Planet play plan"]
    for section in ("neighbor_round", "birthday_plan", "recorded_harvest"):
        if future := (plan.get(section) or {}).get("future_counts"):
            lines.append(future_count_warning(future))
            break
    if plan.get("home_only"):
        lines.append("Home bids only this visit.")
    elif plan.get("skip_buyer_codes"):
        lines.append("Skipping buyers this visit: " + ", ".join(plain(code) for code in plan["skip_buyer_codes"]))
    if (choice := plan.get("first_choice")) and choice["status"] != "scheduled":
        reason = {"not_open": "is no longer open.", "skipped": "is skipped for this visit.",
                  "needs_estimate": "needs a time estimate.", "outside_budget": "needs more time than this visit allows."}
        lines.append(f"First choice: {plain(choice.get('title', choice['goal_id']))} {reason[choice['status']]}")
        if choice.get("bookmark"):
            lines.append("   " + bookmark_line(choice))
        if choice.get("note"):
            lines.append("   " + plain(choice["note"]))
        if interactive and choice["status"] in {"needs_estimate", "outside_budget"}:
            lines.append("   Type 'resume' to try a time for just this visit.")
    if effect := plan.get("first_choice_effect"):
        lines.append(plain(effect["summary"]))
    budget = plan["session_plan"]
    if budget:
        lines.append(f"Your session: {minutes_text(budget['available_minutes'])}. "
                     f"Recorded goals use {minutes_text(budget['planned_minutes'])}. "
                     f"Unallocated: {minutes_text(budget['remaining_minutes'])}.")
        if option := budget.get("next_first_goal"):
            extra = option["estimated_minutes"] - budget["available_minutes"]
            unit = "minute" if extra == 1 else "minutes"
            lines.append(f"   With {extra} more {unit}, your first scheduled goal would be {plain(option['title'])}.")
        if addition := budget.get("next_added_goal"):
            lines.append(f"   With {minutes_text(addition['visit_minutes'])} in total, keep all scheduled goals "
                         f"and add {plain(addition['title'])}.")
        for goal in budget.get("goals_that_did_not_fit", []):
            trial = " | this visit" if goal["goal_id"] in plan.get("visit_estimates", {}) else ""
            total = budget.get("minutes_to_include", {}).get(goal["goal_id"])
            hint = ""
            if total and (not addition or addition["goal_id"] != goal["goal_id"]):
                hint = f" | {minutes_text(total)} total to include it" + (" and keep scheduled goals" if budget["ordered_goal_ids"] else "")
            lines.append(f"   Outside this budget: {plain(goal['title'])} ({goal['estimated_minutes']} min){trial}{hint}")
        for goal in budget.get("goals_without_estimates", []):
            lines.append(f"   No estimate yet: {plain(goal['title'])}")
        if interactive and (budget.get("goals_that_did_not_fit") or budget.get("goals_without_estimates")):
            lines.append("   Type 'estimate' to try a time for just this visit.")
    for index, goal in enumerate(plan.get("skipped_goals", []), 1):
        command = f" | back {index}" if interactive else ""
        lines.append(f"   Skipped this visit: {plain(goal['title'])}{command}")
    if plan.get("reward_message"):
        lines.append(plain(plan["reward_message"]))
    lines.extend(refresh_messages(plan))
    for index, rec in enumerate(plan["recommendations"], 1):
        lines.extend(["", f"{index}. {plain(rec['action'])}", "   " + plain(rec["reason"])])
        if interactive and plan.get("suggest_task_search"):
            lines.append("   Type 'tasks shared' to compare boards or 'tasks' to search by name.")
        evidence = plain(rec["source"] or "Source unavailable")
        if rec.get("goal_id") and rec.get("estimated_minutes") is not None:
            evidence += " | " + minutes_text(rec["estimated_minutes"])
        observed_at = rec.get("observed_at") or rec.get("roster_observed_at")
        if observed_at:
            evidence += " | observed " + observation_time(observed_at)
        if isinstance(rec.get("expires_unix"), int):
            try:
                end = datetime.fromtimestamp(rec["expires_unix"]).astimezone()
                evidence += " | price period ends " + end.strftime("%Y-%m-%d %H:%M %z")
            except (OSError, OverflowError, ValueError):
                evidence += " | check the price deadline in game"
        lines.append("   " + evidence)
        if interactive and (alternative := rec.get("alternative_focus")):
            option = "explore" if alternative["focus"] == "least_complete" else "finish"
            lines.append(f"   Try 'focus {option}' for {plain(alternative['category'])} this visit.")
        for stack in rec.get("gift_matches", []):
            label = " · ".join(plain(value) for value in (stack["grade"], stack["name"], stack["item_id"]) if value)
            counted = observation_time(stack["counted_at"], seconds=True)
            gifted = (f"on {stack['gifted_on']} ({stack['time_zone']})" if "gifted_on" in stack
                      else observation_time(stack["gifted_at"], seconds=True))
            lines.append(f"   {label} | counted {counted} | gift reported {gifted}")
        if rec.get("visit_code"):
            lines.append("   Visit code: " + plain(rec["visit_code"]))
        if rec.get("watch"):
            lines.extend(watch_alternatives(rec["watch"]))
        if rec.get("creature_outing"):
            trip = plan["outing_plan"]
            report = trip["report"]
            filters = [plain(report[key]) for key in ("season", "weather", "biome") if key in report]
            if "planet_hour" in report:
                filters.append(f"{report['planet_hour']:02}:00")
            lines.append("   Outing: " + (" | ".join(filters) or "any conditions"))
            for key in ("galaxy_basis", "other_galaxy"):
                if trip.get(key):
                    lines.append("   " + plain(trip[key]))
            if report.get("query"):
                lines.append("   Wanted creatures matching: " + plain(report["query"]))
            stop = trip.get("stop") or {}
            if stop.get("unlock"):
                lines.append("   Access: " + plain(stop["unlock"]))
            for note in trip.get("field_notes", []):
                lines.append("   " + plain(note))
            for entry in trip["journal_entries"]:
                if entry["note"]:
                    lines.append(f"   Your note for {plain(entry['name'])}: {plain(entry['note'])}")
            if stop.get("possible"):
                lines.append("   Check conditions: " + ", ".join(map(plain, stop["possible"])))
            if trip["outside"]:
                lines.append("   Outside these conditions: " + ", ".join(map(plain, trip["outside"])))
            if interactive and trip.get("islet_count", 0) > 1:
                lines.append(f"   Type 'outing stops' to compare {trip['islet_count']} islets.")
            if trip["next_offset"] is not None:
                lines.append("   Type 'outing next' to check more wanted creatures.")
        for mark in rec.get("milestones", []):
            rewards = milestone_rewards(mark)
            detail = f"   {plain(mark['track'])}: {mark['count']} recorded, next reward at {mark['threshold']}"
            if rewards:
                detail += f" for {rewards}"
            if mark.get("observed_at"):
                detail += " | observed " + observation_time(mark["observed_at"])
            elif mark.get("count_source"):
                detail += " | " + plain(mark["count_source"])
            lines.append(detail)
        dish = rec.get("dish_to_check") or {}
        if dish.get("status") == "candidate":
            details = [plain(dish["name"] or dish["recipe_id"])]
            if dish.get("chef_level") is not None:
                details.append(f"Chef Level {dish['chef_level']}")
            if dish.get("cookware"):
                details.append(plain(dish["cookware"]))
            lines.extend(["   Check " + " | ".join(details), "   " + dish["check"]])
            names = {row["item_id"]: row.get("name") or row["item_id"] for row in dish.get("counts_used", [])}
            for slot_index, slot in enumerate(dish.get("slots", []), 1):
                if not dish.get("counts_used") and slot.get("needed") is not None:
                    lines.append(f"   Recipe slot {slot_index}: {slot['needed']} x {plain(slot['ingredient'] or 'unspecified ingredient')}")
                    continue
                for item_id, quantity in slot["use"].items():
                    lines.append(f"   {plain(slot['ingredient'] or 'Ingredient')}: {quantity} x {plain(names.get(item_id, item_id))}")
                if slot["unfilled"]:
                    lines.append(f"   {plain(slot['ingredient'] or 'Ingredient slot')}: {slot['unfilled']} still to account for.")
            for grade in dish.get("check_grades_for", []):
                lines.append(f"   Check {plain(grade['ingredient'] or 'ingredient')} grade: {plain(str(grade['grade']))}.")
        if rec.get("bookmark"):
            lines.append("   " + bookmark_line(rec))
        if rec.get("note"):
            lines.append("   " + plain(rec["note"]))
        if interactive and rec.get("source") == "player collection journal" and rec.get("entry_id"):
            lines.append("   Type 'found' to pick a discovery, or 'rewant' to put one back.")
    if offer := plan.get("bookmark_offer"):
        lines.append(f"\nResume {plain(offer['title'])}? " + plain(offer["preview"]))
        if not any(row.get("goal_id") == offer["goal_id"] for row in plan["recommendations"]):
            lines.append("   " + bookmark_line(offer))
            if offer.get("note"):
                lines.append("   " + plain(offer["note"]))
        if interactive:
            lines.append("   Type 'resume' to try this goal first for this visit.")
    if sale := plan.get("harvest_comparison"):
        lines.extend(harvest_lines(sale))
    if bag := plan.get("recorded_harvest"):
        if bag.get("role"):
            lines.append("\nRecorded bag: " + plain(bag["role"]["uid"]) + " | " + plain(bag["role"]["server"]))
        for goal in bag.get("goal_crafts", []):
            decision = "In this visit" if goal["in_visit"] else "Outside this visit"
            if goal["reserve_for_later"]:
                decision += " | Keep even if skipped"
            batches = ", ".join(f"{count} x {plain(slug)}" for slug, count in goal["crafts"].items())
            lines.append(f"{decision} | {plain(goal['title'])} | {batches}")
        if gifts := bag.get("round_reserve") or bag.get("birthday_reserve"):
            lines.append("Packed for the Neighbor round:" if bag.get("round_reserve") else "Packed for birthday visits:")
            for gift in gifts:
                lines.append(f"   {gift['pack_quantity']} x {plain(gift.get('name') or gift['id'])} [{plain(gift['id'])}]")
        if reserve := bag.get("recipe_reserve"):
            for check in reserve.get("recount_before_cooking", []):
                lines.append(plain(check["action"]))
            lines.append("Set aside for cooking:")
            names = {row["item_id"]: row.get("name") for row in reserve["records_used"]}
            for item, amount in reserve["quantities"].items():
                lines.append(f"   {amount} x {plain(names.get(item) or item)} [{plain(item)}]")
        if cooking := bag.get("crafting_plan"):
            lines.extend(crafting_lines(cooking))
        explanations = dict(bag.get("keep_breakdown", {}))
        for row in bag.get("stacks", []):
            balance = "left after packing" if row["status"] == "unpriced" else "available"
            lines.append(f"   {plain(row['item_id'])}: {row['quantity']} recorded, keep {row['keep_quantity']}, "
                         f"{row['available_to_sell']} {balance} | {plain(row['status'])} | {observation_time(row['observed_at'])}")
            if detail := explanations.pop(row["item_id"], None):
                lines.append("      " + plain(detail["summary"]))
        for item, detail in explanations.items():
            lines.append(f"   {plain(item)}: keep {detail['keep_quantity']}, {detail['unallocated']} left after packing"
                         f" | {observation_time(detail['counted_at'])}")
            lines.append("      " + plain(detail["summary"]))
        if bag.get("unmatched_crop_ids"):
            lines.append("   Unmatched crop IDs: " + ", ".join(plain(item) for item in bag["unmatched_crop_ids"]))
        if sale := bag.get("sale"):
            lines.extend(harvest_lines(sale))
    if checklist:
        lines.extend(task_lines(checklist, plan.get("daily_plan") or {}))
    if plot := plan.get("plot_plan"):
        lines.extend(plot_lines(plot))
    if birthdays := plan.get("birthday_plan"):
        if birthdays.get("message"):
            lines.extend(["", plain(birthdays["message"])])
        if birthdays.get("unresolved"):
            names = ", ".join(plain(row["name"]) for row in birthdays["unresolved"])
            lines.append("Check birthdays in game for unmatched or uncertain residents: " + names)
        if unnamed := birthdays.get("unnamed_roster_rows"):
            lines.append(f"Roster rows without a name: {unnamed}. Their birthdays are unknown.")
    if route := plan.get("neighbor_round"):
        remaining, reported = route["remaining"], route["reported"]
        if route.get("roster_status") == "roster_observation_pending":
            lines.append("\nNeighbor round | Check roster time")
        else:
            lines.append(f"\nNeighbor round | {len(remaining)} left | {len(reported)} reported")
        hints = gift_hints(route.get("gift_stops", []))
        if hints or route.get("pending_roster_at"):
            lines.extend(gift_round_warnings(route))
        if hints:
            lines.append("Gifts checked before cooking and selling. Confirm eligibility in game.")
        for name in remaining:
            level = route.get("favor_levels", {}).get(name)
            favor = f" | Favor {level}" if level is not None else " | Favor unknown" if route.get("lowest_favor_first") else ""
            lines.append("   " + plain(name) + (" (birthday)" if name in route["birthdays"] else "") + favor)
            if name in hints:
                lines.append("      " + hints[name])
        if reported:
            lines.append("Recorded this round: " + ", ".join(plain(name) for name in reported))
        if route["unnamed_rows"] and not birthdays:
            lines.append(f"Roster rows without a name: {route['unnamed_rows']}.")
    if available_planets is not None:
        lines.append("\nNo saved planet matches that selection.")
    choices = plan["matching_planets"] if available_planets is None else available_planets
    if len(choices) > 1 or (available_planets is not None and choices):
        lines.append("\nChoose a saved planet using --uid and --server:")
        for role in choices:
            lines.append(f"   UID {plain(role['uid'])} | server {plain(role['server'])}")
    elif not plan["matching_planets"] and plan["market_status"] != "saved_observation":
        if interactive and not plan["open_goals"]:
            lines.append("\nType 'add' to plan a goal without signing in.")
        elif not plan["open_goals"]:
            lines.append('\nTo plan without signing in, use goal set garden "Plan my garden" --estimate 10. Then open the plan again.')
        lines.append("\nConnect your Planet Card or home shop to include its readings in your plan.")
    return "\n".join(lines)


def bookmark_line(goal: dict) -> str:
    """Show when this stopping point was recorded, in the player's local time."""
    date = datetime.fromisoformat(goal["bookmarked_at"]).astimezone().date()
    return f"Where you left it ({date}): " + plain(goal["bookmark"])


def show_goals(records: list[dict], *, numbered: bool = False, visit: dict | None = None) -> None:
    """Keep terminal IDs available to scripts and use list numbers in the shortcut."""
    estimates = (visit or {}).get("visit_estimates", {})
    previews = (visit or {}).get("first_goal_previews") or {}
    skipped = {goal["goal_id"]: i for i, goal in enumerate((visit or {}).get("skipped_goals", []), 1)}
    for index, record in enumerate(records, 1):
        status = "put away" if record.get("paused") else ("done" if record["done"] else "open")
        estimate = minutes_text(record["minutes"]) if record["minutes"] is not None else "time unknown"
        if record["id"] in estimates:
            estimate = minutes_text(estimates[record["id"]]) + " this visit"
        label = index if numbered else plain(record["id"])
        print(f"{label} | {status} | priority {record['priority']} | {estimate} | {plain(record['title'])}")
        if record.get("bookmark"):
            print("   " + bookmark_line(record))
        if record.get("note"):
            print("   " + plain(record["note"]))
        for slug, count in record.get("crafts", {}).items():
            print(f"   Saved recipe: {count} x {plain(slug)}")
        if record["id"] in skipped:
            print(f"   Skipped. Go back and type 'back {skipped[record['id']]}' to bring it back.")
        elif record["id"] in previews:
            print("   " + plain(previews[record["id"]]))
    if not records:
        print("Your journal has no goals yet.")


def show_matches(query: str | None):
    goals = list_goals(query)["goals"]
    if query and not goals:
        print("No matching goals in this journal. Try fewer words.")
    else:
        show_goals(goals)


def run_goal(args, parser):
    """Edit the same private goals the MCP planner reads."""
    if args.goal_action == "list":
        show_matches(args.query)
    elif args.goal_action == "finish":
        if not journal().finish_goal(args.id):
            parser.error("That goal ID is absent. Use goal list to see your saved goals.")
        print(f"Finished goal {plain(args.id)}.")
    else:
        try:
            if args.goal_action == "edit":
                fields = ("title", "priority", "done", "paused", "note", "bookmark")
                changes = {field: getattr(args, field) for field in fields if hasattr(args, field)}
                if hasattr(args, "craft"):
                    changes["crafts"] = asyncio.run(cooking_list(args.craft)) if args.craft else None
                if hasattr(args, "estimate"):
                    changes["minutes"] = args.estimate
                result = validate_call(edit_goal)(id=args.id, changes=changes)
                if result["status"] == "not_found":
                    parser.error("That goal ID is absent. Use goal list to see your saved goals.")
                print(f"Updated goal {args.id}.")
                return
            validate_call(save_goal)(id=args.id, title=args.title, priority=args.priority, minutes=args.estimate,
                                     note=args.note, bookmark=args.bookmark,
                                     crafts=asyncio.run(cooking_list(args.craft)) if args.craft else None)
        except ValidationError as error:
            problem = error.errors(include_input=False)[0]
            parser.error(f"Invalid {problem['loc'][0]}. {problem['msg']}")
        except ValueError as error:
            parser.error(str(error))
        print(f"Saved goal {args.id}.")


def matching_roles(args) -> list[dict]:
    return [role for role in journal().planning_roles() if (not args.uid or role["uid"] == args.uid)
            and (not args.server or role["server"] == args.server)]


def choose_planet_for_session(args) -> None:
    """Offer the matching saved planets for this visit without changing any saved preference."""
    matches = matching_roles(args)
    if len(matches) < 2:
        return
    print("Which planet are you playing on?")
    choices = {str(number): role for number, role in enumerate(matches, 1)}
    for number, role in choices.items():
        print(f"  {number}. UID {plain(role['uid'])} | server {plain(role['server'])}")
    while True:
        try:
            answer = input("Enter a number, or press Enter for the shared plan: ").strip()
        except EOFError:
            return
        if not answer:
            return
        if chosen := choices.get(answer):
            args.uid, args.server = chosen["uid"], chosen["server"]
            print(f"Planning for UID {plain(args.uid)} | server {plain(args.server)}")
            return
        print("Choose one of the numbers shown.")


def selected_role(args, parser) -> dict:
    """Use one unambiguous planet or display the choices before touching its records."""
    if args.uid and args.server:
        return {"uid": args.uid, "server": args.server}
    matches = matching_roles(args)
    if len(matches) != 1:
        choices = ", ".join(f"{plain(r['uid'])} ({plain(r['server'])})" for r in matches)
        parser.error(f"Choose a planet with --uid and --server before {args.command}." + (f" Matches: {choices}." if choices else ""))
    return matches[0]


def show_bag(role: dict) -> None:
    """List saved quantities offline, including known zeroes."""
    rows = validate_call(dated_ingredient_counts)(**role)["counts"]
    for row in rows:
        print(f"{plain(row['item_id'])} | {row['quantity']} | {plain(row['source'])} | {observation_time(row['observed_at'])}")
    if not rows:
        print("No bag counts recorded for this planet.")


def reset_plan_lines(result: dict) -> list[str]:
    """Render the ordered, dated choices for the terminal using the same plan the assistant receives."""
    reset = result["reset"]["next_local"] or "time unknown"
    lines = [f"Before reset | {result['as_of_local']}", f"Game reset | {reset}"]
    if update := result.get("next_listed_price_update_local"):
        lines.append(f"Listed Greenmarket update | {update}")
    if quote := result.get("harvest_bid", {}).get("quote_expires_local"):
        lines.append(f"Saved bid expires | {quote}")
    if rotation := result["featured_crop_rotation"].get("current_rotation"):
        featured = ", ".join(plain(crop) for crop in rotation["featured_crops"])
        lines.append(f"Featured crops | {featured}")
    if saved_board := result.get("saved_board"):
        lines.append(f"Saved Footprints board | saved {saved_board['saved_at']}")
    if recorded := result.get("recorded_harvest"):
        role = recorded["role"]
        lines.append(f"Recorded bag | {role['uid']} · {role['server']}")
        for item, reservation in recorded.get("keep_breakdown", {}).items():
            lines.append(f"Keep {reservation['keep_quantity']} × {plain(item)} | {plain(reservation['summary'])}")
        for row in recorded.get("stacks", []):
            if row["status"] == "priced":
                lines.append(f"Available {row['available_to_sell']} × {plain(row['name'] or row['item_id'])}"
                             f" | counted {row['observed_at']}")
        uncertain = recorded.get("future_counts", []) + [
            row for row in recorded.get("stacks", []) if row["status"] == "recount_needed"]
        for row in uncertain:
            lines.append(f"Recount {plain(row.get('name') or row['item_id'])} | last count {row['observed_at']}")
    lines.append("")
    for action in result["actions"]:
        prefix = action["deadline_local"] or "Check"
        lines.append(f"{prefix} | {plain(action['action'])}")
    return lines


def run_before_reset(args, parser) -> None:
    """Plan a before-reset visit from an exact planet and explicitly reported clock or snow."""
    try:
        role = selected_role(args, parser)
        clock = before_reset.ClockReport(game_server=args.game_server, next_reset_at=args.next_reset_at,
                                         local_timezone=args.local_timezone, game_date=args.game_date)
        facts = {"snow_on_ground": args.snow_on_ground, "building_unlocked": args.snow_unlocked,
                 "built_this_game_day": args.snow_built, "free_placements": args.free_placements,
                 "snowmen_placed": args.snowmen_placed}
        snow = before_reset.SnowReport(**facts) if any(value is not None for value in facts.values()) else None
        reservations = {}
        for key, pairs in (("keep", args.reset_keep), ("gift_reserves", args.reset_gifts)):
            if pairs:
                counts = {item: int(quantity) for item, quantity in pairs}
                if len(counts) != len(pairs):
                    parser.error(f"Supply one quantity per item for {key.replace('_', ' ')}.")
                reservations[key] = TypeAdapter(BagCounts).validate_python(counts)
        result = asyncio.run(validate_call(plan_before_reset)(clock=clock, minutes=args.minutes, snow=snow,
            planet=role, home_only=args.home_only, **reservations))
    except ValueError as error:
        parser.error(str(error))
    print("\n".join(reset_plan_lines(result)))


def show_crop_field(role: dict, report_id: str | None, language: str) -> None:
    """Reopen a Crown bed by ID, or list the saved reports without contacting the catalogue."""
    if report_id is None:
        rows = validate_call(list_crop_field_reports)(**role)["reports"]
        for row in rows:
            stamp = row["field"].get("observed_at") or "observation time unknown"
            print(plain(f"{row['name']} | {row['crop']} | {row['field']['source']} | {stamp} | {row['report_id']}"))
        if not rows:
            print("No saved Crown beds on this planet.")
        return
    result = asyncio.run(validate_call(plan_crop_breeding)(planet=role, saved_report_id=report_id, language=language))
    report = result["saved_report"]
    stamp = report["field"].get("observed_at") or "observation time unknown"
    print(plain(f"{report['name']} | {report['crop']} | {report['field']['source']} | {stamp}"))
    print(result["report_action"])
    print(result["next_step"])
    for grade, positions in result["protect_ripe_parents"].items():
        if positions:
            print(f"Protect {grade} plants at " + ", ".join(f"row {row}, column {column}" for row, column in positions))
    for tile in result["candidate_tiles"]:
        row, column = tile["tile"]
        label = {"sow": "Sow if you have seeds", "keep_growing": "Keep growing", "harvest_then_check": "Harvest and check soil"}[tile["action"]]
        print(f"{label} | row {row}, column {column}")
    for row, column in result["check_tiles"]:
        print(f"Check this tile | row {row}, column {column}")
    for row, column in result["harvestable_without_using_a_parent"]:
        print(f"Ordinary ripe crop | row {row}, column {column}")
    for crown in result["ripe_crown_crops"]:
        row, column = crown["tile"]
        print(f"Ripe {crown['grade'].replace('_', ' ').title()} | row {row}, column {column}")
    budget = result["seed_budget"]
    covered = budget["covered_by_reported_seeds"]
    if move := result["replanting_option"]:
        if move["move_after"] != result["next_step"]:
            print(move["move_after"])
        has_seeds = covered is not None and covered > 0
        move_label = "Move" if has_seeds else "Possible move"
        sow_label = "Sow after checking both parents" if has_seeds else "Possible sowing plot"
        for plant in move["place_whole_plants"]:
            row, column = plant["to"]
            origin = "a dug-up whole plant"
            if plant["from"] == "standing":
                previous_row, previous_column = plant["from_tile"]
                origin = f"the whole plant at row {previous_row}, column {previous_column}"
            print(f"{move_label} {plant['grade']} | {origin} to row {row}, column {column}")
        for row, column in move["candidate_sow_tiles"]:
            print(f"{sow_label} | row {row}, column {column}")
    if covered is not None and budget["candidate_spaces"]:
        print(f"Reported seeds cover {covered} of {budget['candidate_spaces']} empty candidate plots.")
    for step in result["care_reference"]["care_now"]:
        print("From the saved field conditions | " + plain(step["action"]))


def forget_stack(role: dict, item_id: str) -> None:
    """Remove just this planet's dated count."""
    result = validate_call(forget_ingredient_count)(**role, item_id=item_id)
    print("Forgot the count." if result["removed"] else "No count recorded for that item.")


def record_stack(role: dict, item: str, quantity: int, *, by_id: bool, at: datetime | None = None,
                 source: str = "player_report", language: str = "eng") -> None:
    """Match a displayed name locally or use an exact ID offline. Only save a unique reading."""
    if by_id:
        receipt = validate_call(record_bag_counts)(**role, counts={item: quantity}, observed_at=at, source=source)
    else:
        result = asyncio.run(validate_call(record_named_bag_counts)(**role,
            readings=[{"name": item, "quantity": quantity}], observed_at=at, source=source, language=language))
        if result["status"] != "ok":
            raise ValueError(f"Catalogue lookup: {plain(result['status'])}. Try again or use an exact item ID.")
        if result["unresolved"]:
            unresolved = result["unresolved"][0]
            options = ", ".join(plain(row["id"]) for row in unresolved.get("candidates", []))
            raise ValueError("No unique catalogue match. Use an exact item ID." + (f" Matches: {options}." if options else ""))
        receipt = result["journal"]
    if receipt["recorded"]:
        print(f"Recorded {plain(receipt['recorded'][0])} | {quantity} | {observation_time(receipt['observed_at'])}")
    elif receipt.get("same_time_counts_preserved"):
        print("Kept the existing count from the same observation time.")
    else:
        print("Kept the newer count already in your bag.")


def run_bag(args, parser):
    """Use the same dated counts and public-name matching as the MCP tools."""
    role = selected_role(args, parser)
    try:
        if args.bag_action == "list":
            show_bag(role)
        elif args.bag_action == "forget":
            forget_stack(role, args.item_id)
        else:
            record_stack(role, args.item, args.quantity, by_id=args.by_id, at=args.at, source=args.source, language=args.language)
    except ValueError as error:
        if isinstance(error, ValidationError):
            problem = error.errors(include_input=False)[0]
            parser.error(f"Invalid {problem['loc'][0]}. {problem['msg']}")
        parser.error(str(error))


def run_visit(args, parser):
    """Keep terminal and assistant visit reports in the same planet journal."""
    role = selected_role(args, parser)
    try:
        if args.visit_action == "list":
            page = validate_call(list_neighbor_visits)(**role, name=args.name, offset=args.offset)
            for row in page["visits"]:
                parts = [row["visited_at"], plain(row["name"])]
                if row["gift"]:
                    parts.append("Gift: " + plain(row["gift"]))
                if row["note"]:
                    parts.append(plain(row["note"]))
                print(" | ".join(parts))
            if not page["visits"]:
                print("No matching visit reports on this page.")
            if page["next_offset"] is not None:
                print(f"More reports: add --offset {page['next_offset']}.")
        elif args.visit_action == "undo":
            result = validate_call(forget_neighbor_visit)(**role, name=args.name, visited_at=args.at)
            print("Removed the visit report." if result["removed"] else "No visit matched that name and timestamp.")
        elif args.visit_action == "reports":
            rows = validate_call(list_neighbor_reports)(**role, name=args.name, report_type=args.report_type)["reports"]
            for entry in rows:
                report = entry["report"]
                if report["type"] == "chat":
                    when = report.get("chatted_at") or f"{report['chatted_on']} ({report['time_zone']}, time unknown)"
                    detail = f"Chat | {report['name']} | {when}"
                elif report["type"] == "request":
                    detail = f"Request ({report['status']}) | {report['neighbor']} | {report['objective']}"
                    detail += " | " + (report.get("observed_at") or "time unknown")
                else:
                    detail = f"Snowfall | {report['neighbor']} | {report.get('observed_at') or 'time unknown'}"
                print(plain(detail) + f" | {report['source']} | {entry['report_id']}")
            if not rows:
                print("No matching Neighbor reports.")
        else:
            reported = validate_call(record_neighbor_visit)(**role, name=args.name, visited_at=args.at or datetime.now().astimezone(),
                                                            gift=args.gift, note=args.note)
            print(f"Recorded {plain(reported['name'])} | {reported['visited_at']}")
    except ValidationError as error:
        problem = error.errors(include_input=False)[0]
        parser.error(f"Invalid {problem['loc'][0]}. {problem['msg']}")


async def recipe_slugs(names, language):
    """Resolve displayed recipe names against the selected language index."""
    result = await catalogue.match_names(names, language, kind="recipe")
    if result["status"] != "ok":
        raise ValueError(f"Recipe names unavailable: {plain(result['status'])}. Try the catalogue slug.")
    if result["unresolved"]:
        row = result["unresolved"][0]
        choices = ", ".join(plain(option["slug"]) for option in row["candidates"] if option.get("slug"))
        raise ValueError(f"No unique recipe for {plain(row['name'])}. Use its catalogue slug." + (f" Matches: {choices}." if choices else ""))
    slugs = {}
    for name in names:
        slug = result["matched"].get(name, {}).get("slug")
        if not isinstance(slug, str) or not catalogue.SEGMENT.fullmatch(slug):
            raise ValueError(f"No usable catalogue slug for {plain(name)}.")
        slugs[name] = slug
    return slugs


async def cooking_list(entries, language="eng"):
    """Resolve displayed dish names locally. A lowercase catalogue slug can be used directly."""
    portions = {}
    for label, amount in entries:
        try:
            count = int(amount)
        except ValueError:
            count = 0
        if count < 1:
            raise ValueError("Give each dish a positive whole number of crafts.")
        if label in portions:
            raise ValueError("Give each dish once with the total number of crafts.")
        portions[label] = count
    names = [name for name in portions if not catalogue.SEGMENT.fullmatch(name)]
    matched = await recipe_slugs(names, language) if names else {}
    crafts = {}
    for name, count in portions.items():
        slug = matched.get(name, name)
        if slug in crafts:
            raise ValueError("Two entries select the same dish. Give its total craft count once.")
        crafts[slug] = count
    return TypeAdapter(recipes.CraftingList).validate_python(crafts)


def show_shortages(slots: list[dict]) -> None:
    """Combine missing quantities with the same label while keeping the slot count visible."""
    missing = {}
    for slot in slots:
        if slot["unfilled"]:
            label = slot.get("label") or slot.get("ingredient") or "Ingredient"
            missing.setdefault(label, []).append(slot["unfilled"])
    for label, amounts in missing.items():
        suffix = f" across {len(amounts)} slots" if len(amounts) > 1 else ""
        print(f"   {plain(label)}: {sum(amounts)} still unfilled{suffix}")
    for slot in slots:
        if swap := slot.get("swap_to_check"):
            print("   " + plain(swap["instruction"]))


def show_grade_checks(dish: dict) -> None:
    for check in dish.get("check_grades_for", []):
        print(f"     {plain(check['ingredient'] or 'Ingredient')} grade: {plain(str(check['grade']))}")


def show_stops(guide: dict, recipes_by_slug: dict[str, str | None] | None = None) -> None:
    """Show one shared amount for interchangeable ingredients at each potential stop."""
    print("Gathering stops | Miracle Parade")
    print(guide["coverage"])
    if guide["status"] != "planned":
        print("Some locations couldn’t be checked. Try again later.")
    if estimate := guide.get("shopping_estimate"):
        print(f"{plain(estimate['shop'])} | {estimate['subtotal_dough']} Dough estimate")
        for item in estimate["items"]:
            print(f"   {item['quantity']} x {plain(item['name'])} at {item['unit_dough']} Dough each | {item['subtotal_dough']} Dough")
        print(estimate["coverage"])
    other = [slot for slot in guide["without_location"] if not slot.get("in_shopping_estimate")]
    for stop in [*guide["places"], {"name": "Other sources and items to check", "slots": other}]:
        if not stop["slots"]:
            continue
        print(plain(stop.get("name") or stop["id"]))
        for slot in stop["slots"]:
            label = plain(slot["label"] or "Ingredient")
            choices = plain(slot["option_summary"])
            detail = " — " + choices if choices != label else ""
            if "slot_index" in slot:
                label += f" (slot {slot['slot_index'] + 1})"
            recipe = slot["recipe"]
            title = (recipes_by_slug or {}).get(recipe) or recipe or "Recipe"
            print(f"   {plain(title)} | {slot['unfilled']} x {label}{detail}")


async def recipe_from_bag(dish: str, role: dict, language: str = "eng", *, find_stops: bool = False) -> None:
    """Show the largest counted batch and the missing ingredients for one more craft."""
    direct = catalogue.SEGMENT.fullmatch(dish)
    slug = dish if direct else (await recipe_slugs([dish], language))[dish]
    plan = validate_call(plan_recipe_from_journal)
    result = await plan(**role, slug=slug, language=language)
    if direct and result["status"] == "not_found":
        matched = (await recipe_slugs([dish], language))[dish]
        if matched != slug:
            result = await plan(**role, slug=matched, language=language)
    if result["status"] != "ok":
        raise ValueError(f"Recipe lookup: {plain(result['status'])}. Check the name or catalogue slug and try again.")
    print(plain(result.get("name") or dish))
    comparison = result["stock_comparison"]
    if future := comparison.get("future_counts"):
        print(future_count_warning(future, "cooking"))
    for row in comparison.get("recount_before_cooking", []):
        print(plain(row["action"]))
    capacity = comparison["batch_capacity"]
    if capacity is None:
        print("The catalogue has incomplete ingredient requirements. Check the recipe in game.")
        return
    crafts = capacity["crafts_from_counted_stacks"]
    print(f"Your counted stacks cover {crafts} complete " + ("craft." if crafts == 1 else "crafts."))
    names = {item["id"]: item.get("name") or item["id"] for slot in result["requirements"] for item in slot["alternatives"]}
    print(f"For craft {crafts + 1}:")
    shortages = capacity["next_batch_shortages"]
    show_shortages(shortages)
    unchecked = dict.fromkeys(item for slot in shortages for item in slot["unrecorded_options"])
    if unchecked:
        print("Check uncounted stacks: " + ", ".join(plain(names[item]) for item in unchecked))
    if any(slot["options_partial"] for slot in shortages):
        print("The catalogue lists only some substitutions. Check the other options in game.")
    for row in capacity["check_grades_for"]:
        print(f"Check {plain(row['ingredient'] or 'ingredient')} grade: {plain(str(row['grade']))}")
    if result.get("station"):
        print("Cookware: " + plain(result["station"]))
    for row in comparison["records_used"]:
        print(f"   {row['quantity']} x {plain(row.get('name') or row['item_id'])} | counted {observation_time(row['observed_at'])}")
    print("Confirm your recipe unlock and bag in game.")
    if find_stops and shortages:
        # An ingredient label can occur in more than one slot with different eligible items.
        gaps = [(result.get("name") or dish, result["requirements"][row["slot_index"]], row["unfilled"])
                for row in shortages]
        show_stops(await gathering.recipe_stops(gaps, language))


def goal_number(prompt: str, maximum: int) -> int | None:
    while True:
        value = input(prompt).strip()
        if not value:
            return None
        if value.isdecimal() and len(value) <= len(str(maximum)) and 1 <= int(value) <= maximum:
            return int(value)
        print(f"Enter a whole number from 1 to {maximum} or leave it blank.")


def choose_open_goal(action: str, *, visit: dict | None = None) -> dict | None:
    """Choose from open goals by number, keeping the journal ID for the visit."""
    records = [goal for goal in list_goals()["goals"] if is_open_goal(goal)]
    if not records:
        print("No open goals. Type 'add' to plan one.")
        return None
    print("What would change if you started here?" if visit else "Open goals and saved times")
    show_goals(records, numbered=True, visit=visit)
    index = goal_number(f"Goal number to {action} (Enter to go back): ", len(records))
    return records[index - 1] if index is not None else None


def session_pause(args, query: str, *, pause: bool) -> bool:
    """Keep the saved idea but release its visit-only choices when putting it away."""
    matches = list_goals(query)["goals"]
    if pause:
        choices = [goal for goal in matches if is_open_goal(goal)]
    else:
        choices = [goal for goal in matches if goal.get("paused")]
    if not choices:
        print("No matching open goals." if pause else "No matching goals put away.")
        return False
    show_goals(choices, numbered=True)
    if pause:
        print("Leave out of future visits and packing until you unpause. Supplies may become surplus to sell.")
    verb = "put away" if pause else "bring back"
    index = goal_number(f"Goal number to {verb} (Enter to cancel): ", len(choices))
    if index is None:
        return False
    goal = choices[index - 1]
    key = goal["id"]
    try:
        result = edit_goal(key, {"paused": pause})
    except ValueError as error:
        print(plain(str(error)))
        return False
    if result["status"] != "updated":
        print("That goal is no longer in the journal.")
        return False
    if pause:
        args.crafts_by_goal.pop(key, None)
        args.reserve_goal_ids.discard(key)
        args.visit_estimates.pop(key, None)
        args.skip_goal_ids = [item for item in args.skip_goal_ids if item != key]
        if args.first_goal_id == key:
            args.first_goal_id = None
    print(("Put away " if pause else "Brought back ") + plain(goal["title"]) + ".")
    return True


def session_estimate(estimates: dict[str, int], *, reset: bool = False) -> bool:
    """Try or remove a visit-only duration without overwriting the journal's estimate."""
    goal = choose_open_goal("reset" if reset else "estimate")
    if goal is None:
        return False
    if reset:
        if estimates.pop(goal["id"], None) is None:
            print("This goal already uses its saved time.")
            return False
        print(f"Restored the saved estimate for {plain(goal['title'])}.")
        return True
    duration = goal_number(f"Minutes for {plain(goal['title'])} this visit (Enter to cancel): ", 1440)
    if duration is None:
        return False
    estimates[goal["id"]] = duration
    print(f"Trying {minutes_text(duration)} for {plain(goal['title'])}. Saved time unchanged.")
    return True


def session_bookmark() -> bool:
    """Remember an interruption without revisiting the goal's duration, instructions or priority."""
    goal = choose_open_goal("bookmark")
    if not goal:
        return False
    text = input("Where did you leave it? (Enter to cancel): ").strip()
    if not text:
        return False
    try:
        result = validate_call(edit_goal)(id=goal["id"], changes={"bookmark": text})
    except ValidationError as error:
        print("Bookmark not saved. " + error.errors(include_input=False)[0]["msg"])
        return False
    if result["status"] != "updated":
        print("That goal is no longer in the journal.")
        return False
    print("Bookmark saved for " + plain(goal["title"]) + ".")
    return True


def session_goal(*, create: bool, estimates: dict[str, int]) -> None:
    """Save a new shared goal or change only the fields the player fills in."""
    print("Goals in this journal are shared across your planets.")
    if create:
        title = input("New goal (Enter to cancel): ").strip()
        if not title:
            return
    else:
        records = list_goals()["goals"]
        show_goals(records, numbered=True)
        if not records:
            return
        index = goal_number("Goal number to edit (Enter to go back): ", len(records))
        if index is None:
            return
        record = records[index - 1]
        print(f"Editing {plain(record['title'])}. Leave fields blank to keep them.")
        title = input("New title: ").strip()
    estimate = goal_number("Estimated minutes (optional): ", 1440)
    priority = goal_number("Priority 1 to 5 (5 is highest, new goals start at 3): ", 5)
    note = input("Note (optional): ").strip()
    try:
        if create:
            validate_call(save_goal)(id=uuid4().hex, title=title, priority=priority or 3, minutes=estimate, note=note)
            print(f"Saved {plain(title)}.")
        else:
            fields = {"title": title, "minutes": estimate, "priority": priority, "note": note}
            changes = {key: value for key, value in fields.items() if value}
            if record["done"] and input("Type 'reopen' to put this goal back in the plan: ").strip().lower() == "reopen":
                changes["done"] = False
            if not changes:
                return
            result = validate_call(edit_goal)(id=record["id"], changes=changes)
            if result["status"] == "updated":
                if "minutes" in changes:
                    estimates.pop(record["id"], None)
                print(f"Updated {plain(title or record['title'])}.")
            else:
                print("That goal is no longer in the journal.")
    except ValidationError as error:
        problem = error.errors(include_input=False)[0]
        print(f"Goal not saved. Invalid {problem['loc'][-1]}. {problem['msg']}")


def subgroup_counts(pairs: list[list[str]]) -> omnidex_rewards.SubgroupCounts:
    """Validate all counts together so a typo leaves the current comparison intact."""
    if len(dict(pairs)) != len(pairs):
        raise ValueError("Supply one count per subgroup.")
    try:
        values = {track: int(count) for track, count in pairs}
        return TypeAdapter(omnidex_rewards.SubgroupCounts).validate_python(values)
    except ValueError as exc:
        raise ValueError("Use a nonnegative whole count for fish, insects, shore-dwellers, crops or flowers.") from exc


def session_rewards(args: argparse.Namespace, counts: list[str]) -> bool:
    """Replace this visit’s comparison only after a complete choice."""
    if not counts:
        print("Enter all known counts for this visit. A new list replaces the old one.")
        print("Choose from fish, insects, shore-dwellers, crops and flowers. Example: flowers 9 fish 0")
        counts = input("Counts, 'card' for card only, or Enter to cancel: ").lower().split()
        if not counts:
            return False
    if counts in (["card"], ["off"]):
        args.subgroup = None
        args.reward = counts == ["card"]
        return True
    if len(counts) % 2:
        print("Give each track a count, for example 'rewards flowers 9'.")
        return False
    try:
        args.subgroup = subgroup_counts([counts[i:i + 2] for i in range(0, len(counts), 2)])
    except ValueError as error:
        print(error)
        return False
    args.reward = True
    return True


def find_tasks(query: str) -> list[daily_tasks.VisibleTask]:
    """Search the public table locally. Never send player text to the catalogue."""
    command, _, term = query.partition(" ")
    shared = command.casefold() == "shared"
    if shared:
        query = term.strip()
    reference = asyncio.run(daily_tasks.search(query or None, "eng", shared_only=shared))
    if reference["status"] != "ok":
        print("Couldn’t load the task guide. Type 'tasks add' to enter a task by name or 'tasks manual' to skip lookups.")
        return []
    choices = []
    for entry in reference["matches"]:
        for item in entry.get("set_choices", [entry.get("checklist_task")]):
            if not item:
                continue
            task = daily_tasks.VisibleTask.model_validate(item)
            label = task_label(task)
            if entry.get("listed_sets") and task.set_number is None:
                label += f" (set {entry['listed_sets'][0]})"
            if entry["action"] != task.title:
                label += " | " + plain(entry["action"])
            choices.append(task)
            print(f"   {len(choices)}. {label}")
    if not choices:
        print("No matching task. Try a word from its English title, board or objective.")
    return choices


def choose_tasks(query: str) -> list[daily_tasks.VisibleTask]:
    """Collect player reports by name or by selecting rows in the task guide."""
    if query == "add":
        boards = list(daily_tasks.BOARD_NAMES)
        for number, board in enumerate(boards, 1):
            print(f"   {number}. {daily_tasks.BOARD_NAMES[board]}")
        choice = goal_number("Board number (Enter to cancel): ", len(boards))
        if not choice:
            return []
        title = input("Task title in game (Enter to cancel): ").strip()
        if not title:
            return []
        number = input("Set number (optional): ").strip()
        try:
            return [daily_tasks.VisibleTask(board=boards[choice - 1], title=title,
                                            set_number=int(number) if number else None)]
        except ValueError:
            print("Use up to 300 characters for the title and a positive whole number for the set.")
            return []
    choices = find_tasks(query)
    if not choices:
        return []
    selection = input("Numbers of the tasks on your boards, separated by spaces (Enter cancels): ").split()
    if any(not n.isdecimal() or len(n) > 4 or not 1 <= int(n) <= len(choices) for n in selection):
        print("Use only numbers from the search results. No tasks added.")
        return []
    return [choices[int(n) - 1] for n in selection]


def session_tasks(args: argparse.Namespace, query: str) -> bool:
    """Edit a visit-only checklist without inferring credit on another board."""
    report = args.checklist or daily_tasks.Checklist()
    if not query:
        query = input("Find a task by board, title or objective (e.g. wheel), or Enter to cancel: ").strip()
        if not query:
            return False
    action, _, value = query.partition(" ")
    if query in {"manual", "guide"}:
        if args.checklist is not None:
            report.skip_guide = query == "manual"
            return True
        if query == "guide":
            print("Try 'tasks shared' to find an objective on two boards.")
            return False
        report.skip_guide = True
        query = "add"
    if query == "total off":
        report.bazaar_first_completed = None
    elif action == "total":
        try:
            total = int(value)
            if total < 0:
                raise ValueError
        except ValueError:
            print("Enter the completed total shown on the First Bazaar board, for example 'tasks total 2'.")
            return False
        report.bazaar_first_completed = total
    elif action in {"done", "reopen", "remove"}:
        if not value.isdecimal() or len(value) > 3 or not 1 <= int(value) <= len(report.tasks):
            print("Choose a task number from your boards.")
            return False
        index = int(value) - 1
        if action == "remove":
            report.tasks.pop(index)
        else:
            report.tasks[index].done = action == "done"
    else:
        selection = choose_tasks(query)
        if not selection:
            return False
        tasks = report.tasks.copy()
        for task in selection:
            if not any(t.board == task.board and t.title.casefold() == task.title.casefold()
                       and t.set_number == task.set_number for t in tasks):
                tasks.append(task)
        if len(tasks) == len(report.tasks):
            print("Already on your checklist. Check the board and set number.")
            return False
        try:
            report = daily_tasks.Checklist(tasks=tasks, bazaar_first_completed=report.bazaar_first_completed,
                                           skip_guide=report.skip_guide)
        except ValidationError:
            print("A visit holds up to 100 tasks. Remove a task before adding more.")
            return False
    args.checklist = report if report.tasks or report.bazaar_first_completed is not None else None
    return True


def session_plot(args: argparse.Namespace, crop: str) -> bool:
    """Only replace the current report after a complete, unambiguous entry."""
    if crop == "off":
        args.plot = None
        return True
    if crop in {"watered", "cleared"}:
        if args.plot is None:
            print("Choose a plot first, for example 'plot wheat'.")
            return False
        change = {"watered_this_stage": True} if crop == "watered" else {"pests_present": False}
        args.plot = args.plot.model_copy(update=change)
        return True
    if not crop:
        crop = input("Base crop name, or Enter to cancel: ").strip()
        if not crop:
            return False
    print("Report this stage: dry or watered, pests or clear. Omit unknown conditions.")
    print("Optionally add your skill level and grade: regular, plump, strange, dreamcrown, radiant crown or stunted.")
    words = input("Example: dry pests 2 plump. Type '?' if unsure, or Enter to cancel: ").strip().lower()
    if not words:
        return False
    fields = {}
    for word in ([] if words == "?" else words.replace("radiant crown", "radiant_crown").split()):
        if word in {"dry", "watered"}:
            key, value = "watered_this_stage", word == "watered"
        elif word in {"pests", "clear"}:
            key, value = "pests_present", word == "pests"
        elif word.isdecimal():
            try:
                key, value = "farming_skill", int(word)
            except ValueError:
                print("Enter a valid Farming Skill level.")
                return False
        else:
            key, value = "target_grade", word
        if key in fields:
            print("Use just one value per condition, grade or skill level.")
            return False
        fields[key] = value
    try:
        args.plot = farming.Plot(crop=crop, **fields)
    except ValidationError:
        print("Use a base crop, the listed conditions, a whole skill level starting at 1 and a listed grade.")
        return False
    return True


def keepsake_cost(budget: dict) -> str:
    """Distinguish current costs from possible earnings and missing stage information."""
    status = budget["status"]
    if status == "stage_already_reached":
        return "Stage reached. Check the claim in game."
    if status == "stage_cost_unconfirmed":
        return f"Check the cost of stage {budget['stage']} in game."
    if status == "check_next_stage_amount":
        return f"Check the amount left. The full next stage costs {budget['full_next_stage_cost']} Archiboos."
    if status == "progress_unknown":
        return f"{budget['archiboos_from_start']} Archiboos from the start"
    if status == "next_stage_progress_unknown":
        if "additional_archiboos_at_most" not in budget:
            return f"{budget['archiboos_from_stage_boundary']} Archiboos before partial progress"
        low, high = budget["additional_archiboos_at_least"], budget["additional_archiboos_at_most"]
        text = f"{low}–{high} more to earn" if high else "Balance covers this stage"
        if high and (span := budget.get("shortfall_range_if_listed_rewards_collected")):
            text += f" | after open Footprints: {span['minimum']}–{span['maximum']}"
        return text
    gap = budget["additional_archiboos_needed"]
    if gap is None:
        return f"{budget['archiboos_to_reach_stage']} Archiboos before subtracting your balance"
    text = f"{gap} more to earn" if gap else "Balance covers this stage"
    possible = budget.get("shortfall_if_listed_rewards_collected")
    if possible is not None and possible < gap:
        text += f" | after open Footprints: {possible}"
    return text


def session_keepsake(query: str, checklist: daily_tasks.Checklist | None, planet: PlanetRole | None = None) -> None:
    """Compare the current visit's open Footprints without crediting or saving a balance."""
    neighbor, separator, reward = query.partition("/")
    neighbor, reward = neighbor.strip(), reward.strip()
    if separator and not reward:
        print("After / enter the exact reward name or catalogue ID.")
        return
    counts = [None, None, None]
    saved_report_id = None
    if neighbor.startswith("saved "):
        saved_report_id = neighbor.removeprefix("saved ").strip()
        neighbor = ""
    if neighbor:
        print("Last completed stage, amount left on the next stage, Archiboos on hand.")
        values = input("Example: 0 3 2. Use ? for unknown or Enter to browse: ").split()
        if values:
            if len(values) != 3 or any(v != "?" and not v.isdecimal() for v in values):
                print("Use three nonnegative whole numbers or ? in place of an unknown count.")
                return
            if values[0] == "?" and values[1] != "?":
                print("Include the last completed stage. Use 0 before stage one.")
                return
            try:
                counts = [None if v == "?" else int(v) for v in values]
            except ValueError:
                print("Check the size of the counts.")
                return
    try:
        plan = asyncio.run(validate_call(plan_snowfall_keepsake)(
            neighbor=neighbor or None, reward=reward or None,
            completed_stage=counts[0], remaining_for_next_stage=counts[1],
            available_archiboos=counts[2], checklist=checklist, planet=planet, saved_report_id=saved_report_id))
    except ValidationError:
        print("Check the Neighbor, reward name and size of the counts.")
        return
    except ValueError as error:
        print(plain(str(error)))
        return
    if plan["status"] == "choose_neighbor":
        print("Type 'keepsake' followed by a Neighbor: " + ", ".join(plain(p.get("name") or p["ref"]) for p in plan["neighbors"]))
        return
    if plan["status"] == "reward_not_found":
        print("No matching Keepsake. Use the exact reward name or catalogue ID, or omit / to browse.")
        return
    if plan["status"] != "listed":
        print("Couldn’t load the Keepsake table. Try again later.")
        return
    print("\nSnowfall Keepsakes | Miracle Parade | Verify claims and Travel Pass access in game.")
    if saved := plan.get("saved_report"):
        evidence = saved["report"]
        print(f"Saved {evidence['source']} | {evidence.get('observed_at') or 'time unknown'}")
        print(plan["report_action"])
    if plan["pass_period"] != "active":
        print("The redemption period is closed." if plan["pass_period"] == "ended" else "The season hasn’t started.")
    else:
        print("Redeem before " + observation_time(plan["ends_exclusive_utc"]))
    outlook = plan.get("footprints_outlook")
    if outlook and outlook["reference_status"] == "ok":
        potential = outlook["potential_archiboos"]
        unit = "Archiboo" if potential == 1 else "Archiboos"
        print(f"Open Footprints: {potential} possible {unit}, not included in your balance.")
        if outlook["unresolved_tasks"]:
            print("Unmatched tasks are excluded.")
    elif outlook:
        print("Couldn’t check your open Footprints.")
    stages = {}
    for row in plan["matches"]:
        stages.setdefault((row["neighbor"]["ref"], row["stage"]), []).append(row)
    for (ref, stage), tracks in sorted(stages.items()):
        person = plain(tracks[0]["neighbor"].get("name") or ref)
        print(f"   {person} | stage {stage} | {keepsake_cost(tracks[0]['budget'])}")
        for track in tracks:
            rewards = []
            for item in track["rewards"]:
                name = plain(item.get("name") or item.get("ref") or "Reward")
                rewards.append(f"{name} x {item['qty']}" if type(item.get("qty")) is int else name)
            print(f"      {plain(track['track'] or 'Check track')} | {', '.join(rewards) or 'Check reward in game'}")
            if track.get("extra_copy_archiboos") is not None:
                print(f"         Extra copy: {plain(str(track['extra_copy_archiboos']))} Archiboos separately")


def choose_collection_category() -> Category | None:
    categories = get_args(Category)
    for number, category in enumerate(categories, 1):
        print(f"  {number}. {category.capitalize()}")
    index = goal_number("Category number (Enter to cancel): ", len(categories))
    return categories[index - 1] if index is not None else None


def collect_list(role: dict) -> bool:
    """Review a list in one category before saving it without a catalogue lookup."""
    print(f"Planet {plain(role['uid'])} | {plain(role['server'])} | Add several names")
    category = choose_collection_category()
    if category is None:
        return False
    print("Enter one name per line. Leave a blank line to review.")
    names = []
    while name := input("Name: ").strip():
        names.append(name)
    if not names:
        return False
    print(f"Review {category} | Existing reports and clues stay as they are.")
    for name in names:
        print("  " + plain(name))
    choice = goal_number("Save new names as 1. Wanted or 2. Discovered (Enter to cancel): ", 2)
    if choice is None:
        return False
    state = "wanted" if choice == 1 else "discovered"
    try:
        result = add_collection_names(**role, category=category, state=state, names=names)
    except ValidationError:
        print("Nothing saved. Use up to 500 names with 1 to 300 characters each.")
        return False
    for name in result["existing_names_unchanged"]:
        print(f"Kept existing report | {plain(name)}")
    for name in result["added"].values():
        print(f"Added as {state} | {plain(name)}")
    print("Your Omnidex totals are unchanged.")
    return bool(result["added"])


def add_collection_note(role: dict, records: dict) -> bool:
    """Give a player-named target a local identity, independent of catalogue or account counts."""
    print(f"Planet {plain(role['uid'])} | {plain(role['server'])} | Personal collection note")
    name = input("Entry name (Enter to cancel): ").strip()
    if not name:
        return False
    category = choose_collection_category()
    if category is None:
        return False
    for row in records.values():
        if row["category"] == category and catalogue.name_key(row["name"]) == catalogue.name_key(name):
            print(f"Already {row['state']} in {category}. Use 'found' or 'rewant' to change its state.")
            return False
    if category == "creatures":
        print("An outing can check a unique full English name. Use 'want koi' to choose from partial matches.")
    note = input("Your clue (optional): ").strip()
    print(f"{plain(name)} | {category}")
    choice = goal_number("Save as 1. Wanted or 2. Discovered (Enter to cancel): ", 2)
    if choice is None:
        return False
    state = "wanted" if choice == 1 else "discovered"
    try:
        result = validate_call(record_collection_entry)(**role, entry_id=f"local.{uuid4().hex}", name=name,
                                                        state=state, category=category, note=note)
    except ValidationError:
        print("Nothing saved. Use up to 300 characters for the name and 1500 for the clue.")
        return False
    if result["status"] != "recorded":
        print("A newer report was kept. Nothing changed.")
        return False
    print(f"Marked {plain(name)} {state}. Your Omnidex totals are unchanged.")
    return True


def session_collection(args: argparse.Namespace, command: str, query: str) -> bool:
    """Choose one named entry on this planet before recording any change."""
    roles = matching_roles(args)
    if len(roles) != 1:
        print("Open one saved planet to use its collection notes.")
        return False
    role = roles[0]
    if command == "collect" and query == "list":
        return collect_list(role)
    book = journal()
    records = {}
    offset = 0
    creatures_only = command in {"want", "wanted", "caught"}
    current = "discovered" if command == "rewant" else "wanted"
    while offset is not None:
        page = book.collection_entries(**role, state=None if command in {"want", "collect", "collection"} else current,
                                       category=None, limit=200, offset=offset, creatures_only=creatures_only)
        records.update({row["entry_id"]: row for row in page["entries"]})
        offset = page["next_offset"]
    if command == "collect":
        return add_collection_note(role, records)
    term = catalogue.name_key(query)
    if command == "want":
        if not term:
            print("Give part of an English creature name, for example 'want koi'.")
            return False
        response = asyncio.run(catalogue.fetch("/critter", langs="eng"))
        if response["status"] != "ok" or not isinstance(response["data"], list):
            print("Couldn’t open Miracle Parade’s creature list. Try again later.")
            return False
        choices = []
        for row in response["data"]:
            if not isinstance(row, dict) or not hunting.PUBLIC_ID.fullmatch(str(row.get("id"))):
                continue
            name = catalogue.localized(row.get("name"), "eng")
            if isinstance(name, str) and term in catalogue.name_key(name):
                choices.append((row["id"], name))
    else:
        choices = [(key, row["name"]) for key, row in records.items()
                   if term in catalogue.name_key(row["name"]) or
                   (command == "collection" and (term in catalogue.name_key(row["note"]) or term in (row["category"] or "")))]
    if not choices:
        if command == "collection":
            print("No matching collection notes. Type 'collect' to add one.")
            return False
        kind = "creatures" if creatures_only else "entries"
        print("No matching creatures. Try a shorter name." if command == "want" else f"No matching {current} {kind}.")
        return False
    print(f"Planet {plain(role['uid'])} | {plain(role['server'])}")
    for number, (key, name) in enumerate(choices, 1):
        state = records[key]["state"] if key in records else "not recorded"
        category = records.get(key, {}).get("category")
        label = f" | {plain(category)}" if category and not creatures_only else ""
        print(f"  {number}. {plain(name)}{label} | {plain(key)} | {state}")
        if command == "collection":
            row = records[key]
            print(f"     {observation_time(row['observed_at'])} | {plain(row['note']) or 'No clue recorded'}")
    if command in {"wanted", "collection"}:
        return False
    state = "wanted" if command in {"want", "rewant"} else "discovered"
    selected = goal_number(f"Number to mark {state}, or Enter to cancel: ", len(choices))
    if selected is None:
        return False
    key, name = choices[selected - 1]
    if command == "want" and key in records:
        print("Already " + records[key]["state"] + ". Your entry is unchanged.")
        return False
    return report_entry(role, key, name, state, new_category="creatures" if command == "want" else None)


def report_entry(role: dict, key: str, name: str, state: str, *, new_category: Category | None) -> bool:
    """Only supply name and category when adding a new catalogue entry."""
    try:
        if new_category:
            result = validate_call(record_collection_page)(**role, category=new_category, state=state, entries={key: name})
            saved = key in result["recorded"]
        else:
            result = validate_call(set_collection_state)(**role, entry_id=key, state=state)
            saved = result["status"] == "recorded"
    except ValidationError:
        print("Couldn’t record this entry. Check the planet and item.")
        return False
    if not saved:
        print("The entry is missing or has a newer report. Nothing changed.")
        return False
    print(f"Marked {plain(name)} {state}.")
    return True


def print_islets(trip: dict) -> None:
    """Compare one page of catches without changing the visit or recording a sighting."""
    directory = trip["islet_stops"]
    if directory["status"] == "other_biome_selected":
        print("This outing is on the mainland. Use 'outing starsea' for the islets.")
        return
    if directory["status"] not in {"ok", "no_eligible_catalogue_targets"} or (
            not directory["stops"] and trip["catalogue"]["status"] not in {"ok", "no_catalogue_ids"}):
        print("Couldn’t check the islets. Try 'outing stops' again later.")
        return
    if not directory["stops"]:
        print("No islets listed for these wanted creatures and conditions.")
        return
    targets = {row["entry_id"]: plain(row["name"]) for row in trip["targets"]}
    label = "Fits your report" if trip["has_window_filters"] else "Listed here"
    print("Possible islets for this page of wanted creatures. Confirm access and sightings in game.")
    for stop in directory["stops"]:
        print(plain(stop["name"] or stop["id"]))
        fits = stop["matching_conditions"]
        possible = [key for key in stop["targets"] if key not in fits]
        if fits:
            print(f"  {label}: " + ", ".join(targets[key] for key in fits))
        if possible:
            print("  Check conditions: " + ", ".join(targets[key] for key in possible))
        if stop["listed_unlock"]:
            print("  Access: " + plain(stop["listed_unlock"]))


def session_outing(args: argparse.Namespace, query: str) -> bool:
    """Compare one visit's conditions, leaving saved goals and discovery state alone."""
    if query == "off":
        args.creature_outing = None
        return True
    roles = matching_roles(args)
    if len(roles) != 1:
        print("Choose one saved planet before planning an outing.")
        return False
    if query == "stops":
        report = args.creature_outing or hunting.Outing()
        print_islets(asyncio.run(plan_creature_outing(**roles[0], **report.model_dump())))
        return False
    if query == "next":
        if args.creature_outing is None or args.next_outing is None:
            print("No more creatures on this outing. Type 'outing' to start again.")
            return False
        args.creature_outing = args.creature_outing.model_copy(update={"offset": args.next_outing})
        return True
    words = query.split()
    phrase = None
    if "for" in words:
        split = words.index("for")
        phrase = " ".join(words[split + 1:])
        if not phrase or len(phrase) > 300:
            print("Give a name or clue of 1 to 300 characters after 'for', for example 'outing rain 22 for bridge'.")
            return False
        words = words[:split]
    try:
        args.creature_outing = hunting.outing_conditions(words, phrase)
    except ValueError as error:
        print(error)
        return False
    return True


def keep_sighting(query: str) -> bool:
    """Keep the repeatable lookup in a shared goal without guessing a collection identity."""
    bookmark = "hint " + " ".join(query.split())
    print("New goal across your planets. Bookmark: " + plain(bookmark))
    title = input("Give this clue a title to save it (Enter to cancel): ").strip()
    if not title:
        return False
    try:
        validate_call(save_goal)(id=uuid4().hex, title=title, bookmark=bookmark)
    except ValidationError as error:
        print("Goal not saved. " + error.errors(include_input=False)[0]["msg"])
        return False
    print(f"Saved {plain(title)}. Type 'hint saved' to check your clues again.")
    return True


def choose_saved_hint(query: str) -> str | None:
    """Choose a bookmark locally. Only the normal sighting parser reads its conditions."""
    clues = [goal for goal in list_goals(query)["goals"] if goal.get("bookmark", "").lower().startswith("hint ")]
    if not clues:
        print("No matching clues. Try 'hint saved' for all clues or 'hint river' to check a new one.")
        return None
    show_goals(clues, numbered=True)
    index = goal_number("Clue number to check (Enter to go back): ", len(clues))
    if index is None:
        return None
    return clues[index - 1]["bookmark"].lower().removeprefix("hint ")


def session_hint(query: str) -> bool:
    """Check observable clues without a planet. Reveal and saving are independent choices."""
    source, _, search = query.strip().partition(" ")
    saved = source == "saved"
    if saved:
        selection = choose_saved_hint(search.strip())
        if not selection:
            return False
        query = selection
    try:
        lookup = hunting.sighting_filters(query)
    except ValueError as error:
        print(error)
        return False
    hint = asyncio.run(narrow_creature_sighting(**lookup))
    if hint["status"] != "ok":
        print("Couldn’t open Miracle Parade’s creature list. Try again later.")
    elif not hint["matching"] and not hint["unconfirmed"]:
        print("No listed possibilities. Try leaving one condition out.")
    else:
        return show_sighting(None if saved else query, lookup, hint)
    if not saved and input("Type 'keep' to bookmark your clues anyway or Enter to go back: ").strip().lower() == "keep":
        return keep_sighting(query)
    return False


def show_sighting(query: str | None, lookup: dict, hint: dict) -> bool:
    """Present anonymous traits first, then page through names only when requested."""
    print(f"Fits your clues: {hint['matching']} | Unconfirmed: {hint['unconfirmed']}")
    if season := hint.get("season_assumed"):
        print(f"Season: {season}, from the public calendar. Add another season to your clues to change it.")
    labels = {"spawn_conditions": "spawn conditions", "shadow_size": "shadow size"}
    names = {**labels, **hunting.REGION_NAMES}
    for field, title in (("shadow_sizes", "Shadow"), ("catch_difficulties", "Catch difficulty"),
                         ("listed_regions", "Listed in"), ("unconfirmed_clues", "Uncertain")):
        if hint[field]:
            traits = [f"{names.get(key.removeprefix('planetoid.'), key)} ({n})" for key, n in hint[field].items()]
            print(title + ": " + ", ".join(traits))
    print("Catalogue possibilities only. Counts include uncertain entries and can overlap.")
    offset = 0
    while True:
        option = "more" if offset else "names"
        prompt = f"'{option}' for possible matches, " if offset is not None else ""
        if query is not None:
            prompt += "'keep' to bookmark this clue, "
        if not prompt:
            return False
        choice = input("Type " + prompt + "or Enter to go back: ").strip().lower()
        if query is not None and choice == "keep":
            return keep_sighting(query)
        if offset is None or choice != option:
            return False
        page = asyncio.run(narrow_creature_sighting(**lookup, reveal_names=True, offset=offset))
        if not page.get("candidates"):
            print("Couldn’t confirm the names. Try checking your clues again.")
            offset = None
            continue
        for row in page["candidates"]:
            name = plain(next(value for value in (row["name"], row["slug"], row["id"]) if isinstance(value, str) and value))
            missing = ", ".join(labels[key] for key in row["unconfirmed_clues"])
            print(name + (" | Unconfirmed: " + missing if missing else " | Fits your clues"))
        offset = page["next_offset"]


def kitchen_ingredient(value: str) -> str:
    """Resolve a displayed name locally. Only an exact public ingredient ID leaves the journal."""
    if not value:
        raise ValueError("Give an ingredient, for example 'discover with Egg'.")
    if recipes.FOOD_ID.fullmatch(value):
        return value
    result = asyncio.run(recipes.ingredient_named(value, "eng"))
    if result["status"] == "choose_ingredient":
        if options := ", ".join(item["id"] for item in result["candidates"]):
            raise ValueError("Several ingredients match. Try one ID: " + options)
        raise ValueError("No matching ingredient. Use its English name or item ID.")
    if result["status"] != "ok":
        raise ValueError("Couldn’t load ingredient names. Try an item ID or retry later.")
    return result["id"]


def show_dishes(page: dict, *, discoveries: bool = False) -> None:
    """Compare alternatives without implying a shared bag can cover the whole menu."""
    if future := page.get("future_counts"):
        print(future_count_warning(future, "cooking"))
    if page["status"] == "needs_bag_counts":
        print(page["action"])
        return
    if page["status"] != "ok":
        print(f"Cooking guide unavailable: {plain(page['status'])}. Try again later.")
        return
    if ingredient := page.get("ingredient"):
        item = ingredient["item"]
        print(f"Looking for {plain(item['name'] or item['id'])}. Check the exact grade in the recipe.")
        if ingredient.get("recipe_index_status"):
            print("The recipe list is unavailable. Only direct cooking links could be checked.")
        if not page["dishes"]:
            print("No matching dishes listed here. Other uses may exist.")
            return
    if not page["dishes"]:
        if discoveries:
            print("No more matching dishes to check. Try 'discover' without filters.")
        else:
            print("No matching dishes on this page. Try 'dishes' without filters.")
        return
    labels = {"covered_by_recorded_counts": "Counted stacks cover one craft",
              "check_recent_gifts": "Recount after gifting",
              "check_ingredient_grades": "Check grades", "check_unrecorded_counts": "Check uncounted stacks",
              "need_more_ingredients": "Short of ingredients", "incomplete_recipe": "Incomplete recipe",
              "recipe_unavailable": "Recipe unavailable"}
    if discoveries:
        print("Miracle Parade | Not marked discovered in this journal. Check your Omnidex and unlocks in game.")
    else:
        print("Miracle Parade | Each dish uses your saved counts separately. Check unlocks and stock in game.")
    for number, dish in enumerate(page["dishes"], 1):
        name = plain(dish["name"] or dish["recipe_id"])
        level = dish["chef_level"] or "?"
        station = plain(dish["cookware"] or "Cookware unknown")
        details = f"  {number}. {name} | Chef {level} | {station}"
        if match := dish.get("ingredient_match"):
            evidence = {"recipe_link": "Cooking link", "ingredient_label": "Ingredient label only",
                        "listed_alternative": "Listed ingredient option", "unconfirmed": "Ingredient unconfirmed"}
            details += " | " + evidence[match]
        if not discoveries:
            details += " | " + labels[dish["stock_status"]]
        print(details + " | " + dish.get("journal_state", "unrecorded"))
        for check in dish.get("recount_before_cooking", []):
            print("     " + plain(check["action"]))
        show_shortages(dish.get("slots", []))
        show_grade_checks(dish)
    print("Enter a dish number for batch sizes, missing ingredients and count dates.")
    print("Use 'want 1' to save the first dish as wanted or 'found 1' if you discovered it.")
    if page["next_offset"] is not None:
        print("Type 'next' for more dishes.")


def dish_choice(page: dict, number: str) -> dict:
    """Resolve a number against the current menu, even when a recipe has no details page."""
    dishes = page.get("dishes", [])
    if not number.isdecimal() or len(number) > 2 or not 1 <= int(number) <= len(dishes):
        raise ValueError("Choose a number from the current 'dishes' or 'discover' list.")
    return dishes[int(number) - 1]


def report_dish(role: dict, dish: dict, command: str) -> bool:
    """Use the selected catalogue identity. A discovery report never consumes ingredients."""
    key = dish["recipe_id"]
    name = dish["name"] or key
    state = "wanted" if command == "want" else "discovered"
    current = journal().recipe_collection_states(**role).get(key)
    if current == state or current == "discovered":
        print(f"{plain(name)} is already {current}. Your entry is unchanged.")
        return False
    return report_entry(role, key, name, state, new_category=None if current else "dishes")


def menu_dish(page: dict, number: str) -> str:
    """Open the catalogue details for a numbered dish."""
    slug = dish_choice(page, number).get("slug")
    if not slug:
        raise ValueError("This dish has no catalogue details. Check the recipe in game.")
    return slug


def show_packing(args: argparse.Namespace) -> None:
    """Display editable quantities, even if the last recipe lookup failed."""
    if not pricing_bag(args):
        print("Surplus pricing is off.")
        return
    print("This visit | Press Enter to check the whole menu and price any surplus. Your counts stay unchanged.")
    if args.pack_round_gifts:
        print("   Gifts are set aside for the remaining Neighbor round.")
    for slug, crafts in (args.crafts_before_sale or {}).items():
        print(f"   pack {plain(slug)} {crafts}")
    if args.crafts_by_goal:
        goals = {g["id"]: g for g in list_goals()["goals"]}
        for number, (goal_id, batches) in enumerate(args.crafts_by_goal.items(), 1):
            goal = goals.get(goal_id)
            label = plain(goal["title"]) if goal else "Missing goal"
            if goal and goal["done"]:
                label += " (finished)"
            elif goal and goal.get("paused"):
                label += " (put away)"
            mode = " | Keep even if skipped" if goal_id in args.reserve_goal_ids else ""
            print(f"   {number}. {label} [{plain(goal_id)}]{mode}")
            for slug, crafts in batches.items():
                print(f"      link {plain(slug)} {crafts}")
    for item, quantity in (args.keep_in_bag or {}).items():
        print(f"   keep {plain(item)} {quantity}")


def unlink_goal(args: argparse.Namespace, role: dict) -> bool:
    """Release one visit reservation, even when the goal is no longer open."""
    links = list(args.crafts_by_goal)
    if not links:
        print("No recipes linked this visit.")
        return False
    print("Check what’s left before selling. Use 'id ITEM_ID QUANTITY' to correct a stack.")
    show_bag(role)
    show_packing(args)
    number = goal_number("Unlink which goal for this visit? (Enter to go back): ", len(links))
    if number is None:
        return False
    goal_id = links[number - 1]
    del args.crafts_by_goal[goal_id]
    args.reserve_goal_ids.discard(goal_id)
    if not pricing_bag(args):
        args.keep_in_bag = {}
    print(f"Unlinked {plain(goal_id)} for this visit. Saved recipes and counts are unchanged.")
    return True


def edit_packing(args: argparse.Namespace, page: dict, command: str, value: str) -> None:
    """Set visit totals. Validate edits before replacing a working reservation."""
    if args.harvest:
        raise ValueError("Type 'harvest off' at the main prompt before pricing your recorded bag.")
    if command == "link" and value.lower() == "off":
        args.crafts_by_goal.clear()
        args.reserve_goal_ids.clear()
        return
    if command == "link" and value.lower() == "saved":
        goal = choose_open_goal("link")
        if goal is None:
            return
        if not goal.get("crafts"):
            raise ValueError("This goal has no saved recipes. Use 'link DISH CRAFTS' for this visit.")
        args.crafts_by_goal[goal["id"]] = dict(goal["crafts"])
        return
    if command in {"reserve", "release"}:
        if value:
            raise ValueError("Type 'reserve' or 'release' on its own, then choose a linked goal.")
        goal = choose_open_goal(command)
        if goal is None:
            return
        if goal["id"] not in args.crafts_by_goal:
            raise ValueError("Link a recipe to this goal first with 'link DISH CRAFTS'.")
        if command == "reserve":
            args.reserve_goal_ids.add(goal["id"])
        else:
            args.reserve_goal_ids.discard(goal["id"])
        return
    if command == "sell":
        if value.lower() == "off":
            args.keep_in_bag = args.crafts_before_sale = None
            args.pack_round_gifts = False
            args.target_dough = None
            args.crafts_by_goal.clear()
            args.reserve_goal_ids.clear()
        elif not value:
            args.keep_in_bag = args.keep_in_bag or {}
        else:
            raise ValueError("Use 'sell' to price the surplus or 'sell off' to clear the visit's packing list.")
        return
    label, _, amount = value.rpartition(" ")
    label = label.strip()
    if not label or not amount.isdecimal():
        raise ValueError("Use 'pack DISH CRAFTS', 'link DISH CRAFTS' or 'keep ITEM_ID QUANTITY'. Zero removes an entry.")
    quantity = int(amount)
    if command in {"pack", "link"}:
        if label.isdecimal():
            label = menu_dish(page, label)
        elif not catalogue.SEGMENT.fullmatch(label):
            label = asyncio.run(recipe_slugs([label], "eng"))[label]
        goal = None
        if command == "link":
            goal = choose_open_goal("link")
            if goal is None:
                return
            crafts = dict(args.crafts_by_goal.get(goal["id"], {}))
        else:
            crafts = dict(args.crafts_before_sale or {})
        if quantity:
            crafts[label] = quantity
        elif crafts.pop(label, None) is None:
            raise ValueError("That dish is not on your packing list.")
        updated = TypeAdapter(recipes.CraftingList).validate_python(crafts) if crafts else None
        if goal is None:
            args.crafts_before_sale = updated
        elif updated:
            args.crafts_by_goal[goal["id"]] = updated
        else:
            del args.crafts_by_goal[goal["id"]]
            args.reserve_goal_ids.discard(goal["id"])
    else:
        keep = dict(args.keep_in_bag or {})
        if quantity:
            keep[label] = quantity
        elif keep.pop(label, None) is None:
            raise ValueError("That item has no manual minimum.")
        args.keep_in_bag = TypeAdapter(BagCounts).validate_python(keep) if keep else {}


def remember_recipes(args: argparse.Namespace, *, clear: bool) -> bool:
    """Keep a goal’s linked batches for another visit without changing this visit’s packing."""
    goal = choose_open_goal("update")
    if goal is None:
        return False
    batches = None if clear else args.crafts_by_goal.get(goal["id"])
    if not clear and not batches:
        raise ValueError("Link a recipe to this goal first with 'link DISH CRAFTS'.")
    result = validate_call(edit_goal)(id=goal["id"], changes={"crafts": batches})
    if result["status"] != "updated":
        raise ValueError("That goal is no longer in the journal.")
    print(("Cleared saved recipes for " if clear else "Saved recipes for ") + plain(goal["title"]) + ".")
    return True


async def check_saved_recipes(role: dict, *, find_stops: bool, selected: list[dict] | None = None) -> None:
    """Share the full recorded bag between selected goals, independently of visit reservations."""
    if selected is None:
        goal = choose_open_goal("check")
        if goal is None:
            return
        if not goal.get("crafts"):
            print("This goal has no saved recipes. Try 'recipe NAME' to check a single dish.")
            return
        selected = [goal]
    elif not selected:
        raise ValueError("Search with 'uses' first to choose matching goals.")
    else:
        current = {g["id"]: g for g in list_goals()["goals"] if is_open_goal(g)}
        for match in selected:
            goal = current.get(match["id"])
            if not goal or goal.get("crafts") != match["crafts"] or goal["title"] != match["title"]:
                raise ValueError("That goal changed. Search again with 'uses' to check its current recipes.")
    expected = {g["id"]: g["crafts"] for g in selected}
    result = await plan_crafting_session(**role, goal_ids=list(expected), find_stops=find_stops)
    if result["status"] == "ok" and result["crafts_by_goal"] != expected:
        raise ValueError("The saved recipes changed. Try the search again.")
    titles = ", ".join(plain(g["title"]) for g in selected)
    scope = "this goal alone" if len(selected) == 1 else f"these {len(selected)} goals together"
    print(f"{titles} | Full recorded bag for {scope} | Miracle Parade")
    print("\n".join(crafting_lines(result, details=True)))
    if result["status"] != "ok":
        return
    stock = result["stock_comparison"]
    if stock["status"] == "covered_by_recorded_counts" and not stock.get("recount_before_cooking"):
        print("Your counted stacks cover these batches. Check grades and unlocks in game.")
    else:
        print(plain(stock["coverage"]))
    if guide := result.get("gathering"):
        show_stops(guide, {dish["slug"]: dish.get("name") for dish in result["recipes"]})


async def show_saved_uses(ingredient: str) -> list[dict]:
    """Keep the current menu and visit intact while checking the saved recipes."""
    offset = 0
    goals = {}
    while True:
        page = await validate_call(find_goals_by_ingredient)(ingredient=ingredient, offset=offset)
        for match in page["matches"]:
            key = match["goal_id"]
            goal = goals.setdefault(key, {"number": len(goals) + 1, "id": key, "title": match["title"],
                                         "crafts": page["crafts_by_goal"][key], "options": []})
            print(f"{goal['number']}. " + plain(match["summary"]))
            if len(match["items"]) > 1:
                goal["options"].append(match)
        if not page["matches"]:
            print("No matching ingredients on this page of saved recipes.")
        if page["incomplete_recipes"]:
            print("Could not check fully: " + plain(", ".join(page["incomplete_recipes"])))
        offset = page["next_offset"]
        if offset is None or input("Check more saved recipes? [y/N] ").strip().lower() not in {"y", "yes"}:
            break
    if goals:
        print("Each quantity is for one recipe slot. This search does not reserve anything.")
        if any(goal["options"] for goal in goals.values()):
            print("Use 'options NUMBER' to see matching alternatives and their IDs.")
        print("Use 'check 1' or 'stops 1' for all saved recipes on the first matching goal.")
        if len(goals) > 1:
            print("Use 'check matches' or 'stops matches' to share one bag across the goals shown.")
    return list(goals.values())


def said_ingredients(text: str) -> list[dict]:
    """Read 'apple 4, egg 3', '4 apples 3 eggs' or names without an amount."""
    said = []
    for entry in re.split(r",|\band\b", text):
        entry = entry.strip()
        if entry[:1].isdigit():
            pairs = [(name, number) for number, name in re.findall(r"(\d+)\s*x?\s+([^\d]+)", entry)]
        else:
            pairs = re.findall(r"([^\d]+?)(?:\s+(\d+)|$)", entry)
        said += [{"name": name.strip(), "quantity": int(number) if number else None} for name, number in pairs if name.strip()]
    return said


SAID_STOCK = {"covered_by_recorded_counts": "You have enough for one", "check_ingredient_grades": "Enough, if the grade is right",
              "check_recent_gifts": "Recount after your gift",
              "check_spoken_ingredients": "Could work, check amounts or kinds",
              "check_unrecorded_counts": "Depends on how many you have", "need_more_ingredients": "Not everything yet",
              "incomplete_recipe": "Recipe not fully listed", "recipe_unavailable": "Recipe unavailable"}


def show_spoken_checks(slots: list[dict]) -> None:
    """Name each ingredient that only fits if the player's amount or kind is right."""
    for slot in slots:
        for item in slot.get("use_spoken", []):
            if item["check"]:
                print(f"     Needs {item['quantity']} × {plain(slot['ingredient'] or 'ingredient')}. "
                      f"Check the amount and kind of your {plain(item['name'])}.")


def said_kitchen(query: str, role: dict | None = None) -> None:
    """What can I cook with this? The amounts answer this question only and are never saved."""
    offset = 0
    while query:
        said = said_ingredients(query)
        try:
            page = asyncio.run(validate_call(find_dishes_from_my_bag)(
                said_counts=said, only_said_counts=True, offset=offset,
                **({"uid": role["uid"], "server": role["server"]} if role else {})))
        except ValueError:
            page = {"status": "needs_bag_counts"}
        unknown = (page.get("said_counts") or {}).get("unresolved", []) if isinstance(page.get("said_counts"), dict) else []
        for row in unknown:
            if amounts := row.get("quantities"):
                names = [said for said, item in page["said_counts"].get("matched", {}).items() if item["id"] == row.get("item_id")]
                print(f"{plain(', '.join(names) or row.get('name') or 'One item')}: you gave {' and '.join(map(str, amounts))}. Type it once with one amount.")
                continue
            close = [plain(item["name"]) for item in row.get("candidates", []) if item.get("name")]
            print(f"{plain(row['name'])}: not an item in the public list." + (" Did you mean " + ", ".join(close) + "?" if close else ""))
        dishes = page.get("dishes") or []
        if page["status"] not in {"ok", "needs_bag_counts"}:
            print("Couldn’t open Miracle Parade’s recipes. Try again later.")
        elif dishes:
            print("Miracle Parade | Each dish uses what you typed on its own. Check your unlocks in game.")
            if page.get("role") and any(row["quantity"] is None for row in said):
                print("Where you gave no amount, the count saved for your planet is used if there is one.")
        elif not unknown:
            print("No dish found for that. Give ingredients with their amounts.")
        for dish in dishes:
            print(f"  {plain(dish['name'] or dish['recipe_id'])} | Chef {dish['chef_level'] or '?'} | "
                  f"{plain(dish['cookware'] or 'Cookware unknown')} | {SAID_STOCK.get(dish['stock_status'], 'Check your stock')}")
            for check in dish.get("recount_before_cooking", []):
                print("     " + plain(check["action"]))
            show_shortages(dish.get("slots", []))
            show_spoken_checks(dish.get("slots", []))
            show_grade_checks(dish)
        more = page.get("next_offset")
        entered = input("Type " + ("'next' for more dishes, " if more is not None else "") + "a new list of ingredients, or Enter to go back: ").strip()
        if entered.lower() == "next" and more is not None:
            offset = more
        else:
            query, offset = entered, 0


def session_kitchen(args: argparse.Namespace, query: str = "") -> bool:
    """Replan the same visit after a count or packing choice changes."""
    roles = matching_roles(args)
    if query or len(roles) != 1:
        if not query:
            print("Choose one saved planet when you open the plan to keep counts." if roles else
                  "No planet is saved here yet, so nothing you type in this kitchen is kept.")
            query = input("What do you have? Try 'apple 4, egg 3', or press Enter to go back: ").strip()
        # A planet named at the start stays the one in question, even before anything is saved for it.
        chosen = {"uid": args.uid, "server": args.server} if args.uid and args.server else None
        said_kitchen(query, roles[0] if len(roles) == 1 else chosen)
        return False
    role = roles[0]
    print(f"Kitchen | UID {plain(role['uid'])} | server {plain(role['server'])}")
    print("Use 'count Apple 4' or 'id ITEM_ID 4' to save an absolute count. 'bag' lists counts. 'forget ITEM_ID' removes one.")
    print("Try 'dishes', 'dishes 2 Cooking Pot' or 'recipe NAME'. Press Enter to return to your visit.")
    print("Type 'discover' to find dishes not yet marked discovered. No bag counts needed.")
    print("Try 'discover with Egg' or 'dishes with Wheat' to look up an ingredient.")
    print("Try 'uses Pear' or 'uses ITEM_ID' to check open goals’ saved recipes on Miracle Parade.")
    print("Use 'gather NAME' or 'gather 1' to find ingredients for one more craft.")
    print("Use 'check saved' for one goal’s recipes or 'stops saved' for gathering places too. Both use Miracle Parade.")
    if args.harvest:
        print("Pricing a harvest. Use 'harvest off' at the main prompt to switch to your recorded bag.")
    else:
        print("Try 'pack 1 2' for two crafts of dish 1 or use a recipe name. 'keep ITEM_ID MINIMUM' sets a floor.")
        print("Use 'link 1 2' for two batches if a goal fits. 'unlink' removes one goal’s links. 'link off' removes all.")
        print("Use 'link saved' to replace one goal’s visit batches with its saved recipes.")
        print("Type 'remember recipes' to replace a goal’s saved recipes with its links, or 'clear recipes' to forget them.")
        print("Type 'reserve' to keep a linked goal’s ingredients even if skipped. 'release' restores the usual rule.")
        print("Each entry replaces its previous total. Zero removes it.")
        print("Type 'sell' to price surplus, 'sell off' to clear the list. These are estimates for this visit only.")
        show_packing(args)
    page = {}
    filters = {}
    discoveries = False
    matches = []
    changed = False
    while True:
        line = input("Kitchen > ").strip()
        if not line:
            return changed
        command, _, value = line.partition(" ")
        command, value = command.lower(), value.strip()
        try:
            if command == "bag":
                show_bag(role)
            elif command == "uses" and value:
                matches = []
                matches = asyncio.run(show_saved_uses(value))
            elif command in {"check", "stops"} and value.lower() == "matches":
                asyncio.run(check_saved_recipes(role, find_stops=command == "stops", selected=matches))
            elif command in {"check", "stops", "options"} and value.isdecimal():
                number = int(value)
                if not 1 <= number <= len(matches):
                    raise ValueError("Choose a goal number from your last 'uses' search.")
                match = matches[number - 1]
                if command == "options":
                    if not match["options"]:
                        print("No other matching options for this goal.")
                    for slot in match["options"]:
                        print(plain(slot["summary"]))
                        for item in slot["items"]:
                            print("   " + plain(f"{item['name']} [{item['id']}]"))
                    continue
                asyncio.run(check_saved_recipes(role, find_stops=command == "stops", selected=[match]))
            elif command in {"check", "stops"} and value.lower() == "saved":
                asyncio.run(check_saved_recipes(role, find_stops=command == "stops"))
            elif line.lower() in {"remember recipes", "clear recipes"}:
                if remember_recipes(args, clear=command == "clear"):
                    changed = True
            elif command == "unlink" and not value and not args.harvest:
                if unlink_goal(args, role):
                    show_packing(args)
                    changed = True
            elif command in {"pack", "link", "keep", "sell", "reserve", "release"}:
                edit_packing(args, page, command, value)
                show_packing(args)
                changed = True
            elif command in {"count", "id", "forget"}:
                if command == "forget":
                    forget_stack(role, value)
                else:
                    item, _, quantity = value.rpartition(" ")
                    if not item.strip() or not quantity.isdecimal() or len(quantity) > 19:
                        print("Enter a name or ID followed by the number in your bag, including zero.")
                        continue
                    record_stack(role, item.strip(), int(quantity), by_id=command == "id")
                page = {}
                changed = True
            elif command in {"want", "found"}:
                if report_dish(role, dish_choice(page, value), command):
                    # Marking a dish changes the discovery order and subsequent page offsets.
                    page = {}
                    changed = True
                    print("Your bag is unchanged. Type 'discover' or 'dishes' for the updated list.")
            elif command in {"dishes", "discover", "next"}:
                if command != "next":
                    discoveries = command == "discover"
                    page = {}
                    level, _, station = value.partition(" ")
                    if level.lower() == "with":
                        filters = {"ingredient_id": kitchen_ingredient(station.strip())}
                    elif level.isdecimal():
                        filters = {"chef_level": int(level), "cookware": station.strip() or None}
                    else:
                        filters = {"cookware": value or None}
                    offset = 0
                else:
                    offset = page.get("next_offset")
                    if offset is None:
                        print("No next page. Type 'dishes' or 'discover' to start again.")
                        continue
                lookup = plan_dish_discoveries if discoveries else find_dishes_from_my_bag
                page = asyncio.run(validate_call(lookup)(**role, **filters, offset=offset))
                show_dishes(page, discoveries=discoveries)
            elif line.isdecimal():
                asyncio.run(recipe_from_bag(menu_dish(page, line), role))
            elif command in {"recipe", "gather"} and value:
                dish = menu_dish(page, value) if command == "gather" and value.isdecimal() else value
                asyncio.run(recipe_from_bag(dish, role, find_stops=command == "gather"))
            else:
                print("Choose bag, count, id, forget, dishes, discover, next, want, found, recipe, gather, uses, check saved, stops saved, pack, link, unlink, keep or sell. Enter returns to the visit.")
        except ValidationError as error:
            print("Check your kitchen entry. " + plain(error.errors(include_input=False)[0]["msg"]))
        except ValueError as error:
            print(plain(str(error)))


def watch_alternatives(watch: dict) -> list[str]:
    """Keep fallback bids with the watch that reached its target."""
    lines = []
    if backup := watch.get("backup_buyer"):
        lines.append(f"   Backup: {plain(backup['visit_code'])} | {backup['unit_bid']} Dough per unit")
    if "home_unit_bid" in watch:
        home = watch["home_unit_bid"]
        if home is None:
            lines.append("   No confirmed home bid for this grade.")
        else:
            gap = watch["minimum_unit_bid"] - home
            verdict = f"{gap} below target" if gap > 0 else "also meets target"
            lines.append(f"   Home: {home} Dough per unit | {verdict} | {observation_time(watch['home_observed_at'])}")
    return lines


def show_price_watches(*, preview: dict | None = None) -> None:
    """Use the same evidence for one trial or all saved targets, including unmatched ones."""
    statuses = {"target_met": "Target met", "below_target": "Below target",
                "needs_board_read": "Refresh the shop and board together",
                "needs_fresh_prices": "Refresh your shop before checking",
                "no_home_bid": "No matching bid", "needs_bid_confirmation": "Check conflicting or incomplete bids",
                "choose_crop_id": "Several grades match. Use an ID"}
    watches = [preview] if preview else list_crop_watches()["watches"]
    title = "Try" if preview else "target"
    if not watches:
        print("No price targets saved.")
    for row in watches:
        filtered = row.get("board_filtered_to_item_id")
        status = "Home below target" if filtered and row["status"] == "needs_board_read" else statuses[row["status"]]
        parts = [plain(row["crop"]), f"{title} {row['minimum_unit_bid']} Dough per unit", status]
        if "unit_bid" in row:
            parts.append(f"{row['location']} {row['unit_bid']}")
        if row["status"] == "target_met" and row.get("visit_code"):
            parts.append("Visit code: " + plain(row["visit_code"]))
        if choices := row.get("choices"):
            parts.append("IDs: " + ", ".join(plain(str(item["id"])) for item in choices))
        if row.get("observed_at"):
            parts.append("observed " + observation_time(row["observed_at"]))
        print(" | ".join(parts))
        if filtered:
            print("   The saved board filter leaves away bids unchecked for this grade.")
        for line in watch_alternatives(row):
            print(line)


def show_crop_history(crop: str, minimum_unit_bid: int | None = None) -> None:
    """Show dated home bids, keeping unknown observations separate from zero."""
    result = validate_call(get_crop_price_history)(crop, minimum_unit_bid=minimum_unit_bid)
    if minimum_unit_bid is not None:
        print("Trial only. Your price watches are unchanged.")
        trial = list_crop_watches(result.get("item_id", crop), minimum_unit_bid)
        show_price_watches(preview=trial["preview"])
    if result["status"] == "choose_crop_id":
        print("Several grades match. Try history with one ID: " + ", ".join(plain(i) for i in result["matching_ids"]))
        return
    if not result["timeline"]:
        print("No matching crop in the recent home readings.")
        return
    print(f"Home bids for {plain(result['item_id'])} | Dough per unit, oldest first")
    observed = result["observed_range"]
    count = observed["confirmed_readings"]
    print(f"Displays with a confirmed price | {count} of {result['readings_examined']}")
    if count > 1:
        print(f"Observed low {observed['lowest_unit_bid']} | high {observed['highest_unit_bid']}")
    periods = result["price_periods"]
    if target := periods.get("target"):
        if periods["confirmed_periods"]:
            print(f"At least {target['minimum_unit_bid']} Dough per unit | {target['periods_met']} of "
                  f"{periods['confirmed_periods']} confirmed home price periods on this page")
            if target["last_observed_at"]:
                print(f"   Last seen at {target['last_unit_bid']} Dough | {observation_time(target['last_observed_at'])}")
        else:
            print("No confirmed home price periods on this page to check against that target.")
    if previous := periods.get("newest_vs_earlier"):
        total = sum(previous.values())
        print(f"Earlier periods with a better bid | {previous['earlier_higher']} of {total}. Repeat checks count once.")
    elif count > 1:
        print("No clear comparison across price periods on this page.")
    if comparison := observed.get("newest_vs_earlier"):
        print(f"Earlier displays compared with the newest | {comparison['earlier_lower']} lower | "
              f"{comparison['earlier_equal']} equal | {comparison['earlier_higher']} higher")
    for row in result["timeline"]:
        bid = row["unit_bid"]
        price = str(bid) if bid is not None else row["status"].replace("_", " ")
        if "delta" in row:
            price += f" ({row['delta']:+d})"
        print(f"   {observation_time(row['observed_at'])} | {price}")


def crop_quantities(query: str) -> list[tuple[str, int]]:
    """Read comma-separated stacks, leaving spaces in crop names."""
    pairs = []
    for entry in query.split(","):
        name, number = entry.rsplit(maxsplit=1)
        pairs.append((name.strip(), int(number)))
    return pairs


def parse_harvest(stacks: list) -> Harvest:
    """Apply the same harvest limits at launch and during a visit."""
    return TypeAdapter(Harvest).validate_python([{"crop": crop, "quantity": qty} for crop, qty in stacks])


def pricing_bag(args: argparse.Namespace) -> bool:
    """An empty keep list still requests a sale of all recorded surplus."""
    return args.pack_round_gifts or args.keep_in_bag is not None or bool(args.crafts_before_sale or args.crafts_by_goal)


def session_harvest(args: argparse.Namespace, query: str) -> bool:
    """Replace the visit's explicit stacks together, leaving bag reservations untouched."""
    if query == "off":
        if args.harvest:
            args.harvest = args.target_dough = None
        return True
    if pricing_bag(args):
        print("Pricing your recorded bag. Use 'sell off' in the kitchen to clear packing before entering a harvest.")
        return False
    try:
        args.harvest = parse_harvest(crop_quantities(query))
    except ValueError:
        print("Try 'harvest Wheat 2, Potato 8' with positive whole quantities for up to 100 stacks.")
        return False
    return True


def session_seeds(args: argparse.Namespace, query: str, sale: dict | None) -> None:
    """Compare one shopping list with a trip budget or one planet's recorded Dough."""
    funds, slash, order = query.partition("/")
    crops = {}
    try:
        for name, number in crop_quantities(order if slash else query):
            if name in crops:
                print("Combine quantities for " + plain(name) + " into one entry.")
                return
            crops[name] = number
        matches = [] if slash else matching_roles(args)
        planet = PlanetRole(**matches[0]) if len(matches) == 1 else None
        request = validate_call(plan_seed_shopping)
        result = asyncio.run(request(crops, planet=planet, available_dough=int(funds) if slash else None))
    except ValueError:
        print("Try 'seeds wheat 3, rice 2' or 'seeds 20 / wheat 3' with a Dough budget.")
        return
    if result["status"] == "duplicate_crop":
        print("Combine seed and crop names for " + plain(result["request"]) + " into one entry.")
        return

    show_seed_trip(result, planet)
    if seed_shopping.exceeds_limit(result):
        print("Check the listed limits and adjust quantities before planning a sale.")
        return
    short = seed_shopping.funding_gap(result)
    if not short or not sale or sale["status"] != "compared":
        return
    if not sale["period_ends_unix"] or time.time() >= sale["period_ends_unix"]:
        print("Refresh the market and replan. The harvest price window is no longer confirmed.")
        return
    # The displayed full-harvest route can omit the best buyer for just the seed money.
    # Reuse the visit's post-packing quantities and check the same dated market.
    stacks = [HarvestStack(crop=row["crop"], quantity=row["quantity"]) for row in sale["home"]["lines"]]
    comparison = compare_harvest_sale(stacks, limit=1, target_dough=short,
                                   home_only=args.home_only, skip_buyer_codes=args.skip_buyer_codes)
    if comparison["status"] != "compared" or any(
            comparison[key] != sale[key] for key in ("home_observed_at", "board_observed_at", "period_ends_unix")):
        print("Market readings changed. Replan this visit before comparing a sale.")
        return
    target = comparison["target_sale"]
    if not target["lines"]:
        print("Check missing bids before counting on this harvest.")
        return
    print("From this visit's harvest estimate | check quantities and bids before selling.")
    proceeds = target["proceeds_dough"]
    if left := unsold_stacks(target):
        print("Left from the priced stacks: " + left)
    lines = [f"{line['quantity']} x {plain(line['crop'])} at {plain(line['visit_code'] or 'home')}" for line in target["lines"]]
    if gap := target["short_by_dough"]:
        print(" + ".join(lines))
        print(f"Even with {proceeds} Dough from priced stacks, still short by {gap} Dough.")
    else:
        print(f"{' + '.join(lines)} could cover the gap ({proceeds} Dough, {proceeds - short} left after seeds).")
    for text in target_alternatives(target):
        print(text)


def show_seed_trip(result: dict, planet: PlanetRole | None) -> None:
    """Keep dated market sightings separate from reference prices and player funds."""
    unknown = [row["request"] for row in result["seeds"] if row["reference_match"] == "unmatched"
               and row["home"]["status"] not in {"on_home_shelf", "ambiguous_item_ids"}
               and row["board"]["status"] not in {"listed", "unconfirmed_period", "ambiguous_item_ids"}]
    if unknown:
        print("Not in the public crop list: " + ", ".join(map(plain, unknown)) + ". Check the name.")
        if len(unknown) == len(result["seeds"]):
            return
    for message in refresh_messages(result):
        print(message)
    total = result["estimated_total_dough"]
    print(f"Reference total: {total} Dough" if total is not None else
          f"Known subtotal: {result['known_subtotal_dough']} Dough | some prices unknown")
    budget = result["budget"]
    if budget["status"] == "balance_unknown":
        print(budget.get("action") or "No selected balance. Put a Dough budget before '/' to compare.")
    else:
        source = budget["source"]
        if planet:
            source += f" | {planet.uid} {planet.server} | " + observation_time(budget["observed_at"])
        print(f"Budget: {budget['available_dough']} Dough | {source}")
        if short := budget["short_by_at_least_dough"]:
            print("Short by " + ("at least " if total is None else "") + f"{short} Dough.")
        elif budget["estimated_remaining_dough"] is not None:
            print(f"Estimated remainder: {budget['estimated_remaining_dough']} Dough.")

    for row in result["seeds"]:
        if row["request"] in unknown:
            continue
        cost = row["reference_cost_dough"]
        label = plain(row.get("crop") or row["request"])
        line = f"  {row['quantity']} x {label} | " + (f"{cost} Dough" if cost is not None else "price unknown")
        if row.get("listed_purchase_limit") is not None:
            line += " | " + ("exceeds " if row["exceeds_listed_limit"] else "") + f"listed limit {row['listed_purchase_limit']}"
        home = row["home"]
        if row.get("item_identity") or home["status"] == "ambiguous_item_ids":
            line += " | check matching item IDs"
        elif home["status"] == "on_home_shelf":
            line += " | seen at home " + observation_time(home["observed_at"] or "at an unknown time")
        print(line)
    if result.get("single_change_options"):
        print("Change one quantity to fit the budget and listed limits:")
        for option in result["single_change_options"]:
            name = plain(option["request"])
            change = f"{option['quantity']} x {name}" if option["quantity"] else f"Skip {name}"
            print(f"  {change} | {option['estimated_total_dough']} Dough total | {option['estimated_remaining_dough']} left")
    if mixed := result.get("variety_option"):
        print("Keep the most crop types, then add the cheapest extras")
        print("  " + ", ".join(f"{count} x {plain(name)}" for name, count in mixed["crops"].items()))
        if mixed["skipped"]:
            print("  Skip " + ", ".join(map(plain, mixed["skipped"])))
        print(f"  {mixed['estimated_total_dough']} Dough total | {mixed['estimated_remaining_dough']} left")
        print("Route for the original list")
    route = result["suggested_route"]
    for key, title in (("home", "Home seed shelf"), ("board", "Seed board")):
        if result["seeds"][0][key].get("period_expired"):
            print(f"{title} expired. Refresh the market to check again.")
    unchecked = [plain(row["request"]) for row in result["seeds"] if row["board"].get("status") == "unchecked_board_filter"]
    if unchecked:
        print("Check the seed board with its filter cleared for " + ", ".join(unchecked) + ".")
    if route["check_home"]:
        print("Check home first | " + ", ".join(map(plain, route["check_home"])))
    for number, stop in enumerate(route["visits"], 1):
        print(f"Visit {number} | " + plain(stop["visit_code"]) + " | " + ", ".join(map(plain, stop["requests"])))
    if unlocated := [name for name in route["unlocated"] if name not in unknown]:
        print("Still to locate | " + ", ".join(map(plain, unlocated)))
    if result["listed_stops"]:
        stamp = result["seeds"][0]["board"]["observed_at"]
        print("Seed board | All options | " + observation_time(stamp or "unknown time"))
        for stop in result["listed_stops"]:
            print("  " + plain(stop["visit_code"]) + " | " + ", ".join(map(plain, stop["requests"])))
    print("Check current stock, price and purchase allowance in game.")


def session_prices() -> bool:
    """Inspect saved Starmigo prices and edit the same targets used by the assistant."""
    print("Starmigo | Shared across this journal. The shop has no planet ID.")
    shop = get_market_observation()
    if shop.get("crop_period_expired") is False:
        print("Home bids in Dough per unit | observed " + observation_time(shop["observed_at"]))
        for row in shop["facts"].get("crops") or []:
            price = unit_bid(row)
            label = plain(row.get("name") or "Unnamed crop")
            identity = plain(str(row["id"])) if row.get("id") is not None else "ID unknown"
            print(f"   {label} [{identity}] | {price if price is not None else 'unknown'}")
    else:
        print("Refresh the home shop for current bids. You can still check history and set targets.")
    print("Use 'history Wheat' for past bids. 'try Wheat 20' also checks saved buyers without saving a watch.")
    print("Save with 'watch Wheat 20' or remove with 'remove Wheat'. A Starmigo ID works in place of a name.")
    print("Enter returns to your visit. Targets stay saved. Check bids in game before traveling.")
    show_price_watches()
    changed = False
    while True:
        line = input("Prices > ").strip()
        if not line:
            return changed
        command, _, value = line.partition(" ")
        command, value = command.lower(), value.strip()
        try:
            if command == "history":
                show_crop_history(value)
                continue
            if command in {"try", "watch"}:
                crop, _, amount = value.rpartition(" ")
                if not crop.strip() or not amount.isdecimal():
                    print("Enter a crop name or ID followed by a positive target in Dough per unit.")
                    continue
                if command == "try":
                    show_crop_history(crop.strip(), int(amount))
                    continue
                validate_call(watch_crop_price)(crop.strip(), int(amount))
            elif command == "remove" and value:
                if not forget_crop_watch(value)["deleted"]:
                    print("No target saved under that name or ID.")
                    continue
            else:
                print("Choose history, try, watch or remove. Press Enter to return.")
                continue
            changed = True
            show_price_watches()
        except ValidationError as error:
            print("Check your price entry. " + plain(error.errors(include_input=False)[0]["msg"]))
        except ValueError as error:
            print(plain(str(error)))


def session_birthdays(args: argparse.Namespace, value: str) -> bool:
    """Use the player's calendar date, independently of the computer's date or the game's reset."""
    if value == "off":
        args.birthdays_on = None
        return True
    roles = matching_roles(args)
    if len(roles) != 1:
        print("Choose one saved planet to check birthdays.")
        return False
    preview = value.startswith("week ")
    try:
        day = date.fromisoformat(value.removeprefix("week ").strip())
    except ValueError:
        print("Use the date shown in game, for example 'birthdays 2026-12-31'.")
        return False
    if preview:
        week = asyncio.run(plan_resident_birthdays(**roles[0], starting=day))
        show_birthday_week(week)
        return False
    if args.round_day is not None and day != args.round_day:
        args.visits_since = datetime.now().astimezone()
        print("New in-game date. Starting a fresh Neighbor round.")
    args.birthdays_on = args.round_day = day
    return True


def show_birthday_week(week: dict) -> None:
    """Preview seven in-game dates without moving the current round or reserving any gifts."""
    if week.get("status") != "planned":
        print(plain(week.get("action") or "Couldn’t check this week. Check your resident list and try again."))
        if future := week.get("future_counts"):
            print(future_count_warning(future))
        return
    print(f"Seven days from {week['starting']} | Roster observed {observation_time(week['roster_observed_at'])}")
    if pending := week.get("pending_roster_at"):
        print(f"Check the later roster’s observation time: {observation_time(pending)}.")
    if future := week.get("future_counts"):
        print(future_count_warning(future))
    print("Preview only. Uses the bag as of now. Your current round, cooking and sale plans stay the same.")
    hints = gift_hints(week["suggestions"])
    for stop in week["suggestions"]:
        print(f"   {stop['birthday_on']} | {plain(stop['name'])} | {hints[stop['name']]}")
    if not hints:
        print("No confirmed birthdays in this week.")
    if week["unresolved"]:
        print("Unconfirmed birthdays: " + ", ".join(plain(row["name"]) for row in week["unresolved"]))
    if week["unnamed_roster_rows"]:
        print(f"Unnamed residents: {week['unnamed_roster_rows']}")
    print("Check gift availability in game. Use 'birthdays YYYY-MM-DD' to plan one day.")


def gift_round_warnings(plan: dict) -> list[str]:
    """Show the evidence to check before choosing a gift from the dated bag."""
    warnings = []
    if action := plan.get("roster_action"):
        warnings.append(plain(action))
    if plan.get("stock_status") == "needs_bag_counts":
        warnings.append("No saved bag counts. Check your bag before choosing gifts.")
    elif plan.get("stock_status") == "counts_precede_round":
        oldest = observation_time(plan["oldest_counted_at"])
        warnings.append(f"Some bag counts predate this round. Oldest count: {oldest}. Recheck the stacks you plan to use.")
    return warnings


def round_gifts(role: dict, names: list[str], since: datetime) -> dict[str, str]:
    """Preview the displayed order with the same learned recipes and roster as the gift tool."""
    plan = asyncio.run(plan_neighbor_gift_round(**role, candidates=names, since=since, keep_order=True))
    if future := plan.get("future_counts"):
        print(future_count_warning(future))
    for warning in gift_round_warnings(plan):
        print(warning)
    if plan["gift_status"] != "planned":
        print("Couldn’t load the gift guide. You can still record visits.")
        return {}
    print("Gift preview | Favorites and this planet’s full recorded bag.")
    print("Check eligibility in game. This preview does not reserve anything for cooking or sales.")
    print("Type 'round pack' at the main prompt to set aside gifts and price what’s left.")
    return gift_hints(plan["suggestions"])


def gift_hints(stops: list[dict]) -> dict[str, str]:
    """Keep the same count and recount warnings in the preview and the packed plan."""
    hints = {}
    for stop in stops:
        if gift := stop.get("gift"):
            item = plain(gift.get("name") or gift["id"])
            hint = f"1 x {item} ({gift['reaction']}) | {gift['counted_quantity']} counted {observation_time(gift['counted_at'])}"
            if gift.get("recount"):
                hint = plain(gift["recount"]) + " " + hint
        elif dish := stop.get("cooking_gift"):
            item = plain(dish.get("name") or dish["id"])
            hint = f"Cook one {item} ({dish['reaction']})."
            ingredients = [f"{dish['ingredients_used'][row['item_id']]} x {plain(row.get('name') or row['item_id'])}"
                           for row in dish.get("counts_used", [])]
            if ingredients:
                hint += " Set aside " + ", ".join(ingredients) + "."
            station = plain(dish.get("station") or "cookware")
            hint += f" Check the {station} before cooking."
        elif check := stop.get("cookware_check") or stop.get("recipe_card_check"):
            hint = plain(check["dish"]) + " · " + plain(check["action"])
        elif stop["gift_status"] == "recorded_stock_allocated_to_other_visits":
            hint = "The counted favorites are set aside for other stops."
        elif choices := stop.get("check_bag_for"):
            hint = "Check your bag for " + plain(choices[0].get("name") or choices[0]["id"]) + "."
        elif stop["gift_status"] == "recorded_favorites_empty":
            hint = "Your last counts for these favorites were zero."
        else:
            hint = "Check preferences in game. No confirmed favorite."
        if reading := stop.get("reported_bond"):
            if (level := reading["bond_level"]) is not None:
                date = reading.get("bond_observed_at")
                age = f"seen {observation_time(date)}" if date else "observation time unknown"
                hint += f" Bond {level} · {age}."
            else:
                hint += " " + reading["bond_source"]
        bond = stop.get("next_bond", {})
        if bond.get("status") == "listed" and (requirements := bond.get("requirements")):
            memos = " / ".join(plain(memo) for memo in requirements)
            hint += f" Next listed Bond Memo at level {bond['target_bond_level']} · {memos}. Check the current Memo in game."
        hints[stop["name"]] = hint
    return hints


def session_round(args: argparse.Namespace, birthdays: dict | None, *, gifts: bool = False) -> bool:
    """Number a single snapshot so a report can only target a name the player just saw."""
    roles = matching_roles(args)
    if len(roles) != 1:
        print("Choose one saved planet to start a Neighbor round.")
        return False
    role = roles[0]
    since = args.visits_since or datetime.now().astimezone()
    itinerary = plan_neighbor_round(**role, since=since, limit=100, lowest_favor_first=args.lowest_favor_first)
    for message in refresh_messages(itinerary):
        print(message)
    for entry in itinerary.get("reported_open_requests", ()):
        report = entry["report"]
        context = (report.get("title") + ": ") if report.get("title") else ""
        observed = observation_time(report["observed_at"]) if report.get("observed_at") else "time unknown"
        print("   Reported open · " + plain(report["neighbor"]) + " · " + plain(context + report["objective"]) + " · " + observed
              + " · " + report["source"].replace("_", " "))
    if itinerary["status"] == "no_named_candidates":
        print("No names to visit yet. Save a Planet Card with residents or record a visit by name.")
        return False
    print(f"Neighbor round | UID {plain(role['uid'])} | server {plain(role['server'])} | since {observation_time(since.isoformat())}")
    source = itinerary["candidate_source"]
    if stamp := itinerary.get("roster_observed_at"):
        source += " | observed " + observation_time(stamp)
    print("From " + source + ". Check presence in game.")
    for row in itinerary["already_visited_since"]:
        print("   Visited: " + plain(row["name"]) + " | " + observation_time(row["last_reported_visit"]["visited_at"]))
    remaining, special = visits.round_names(itinerary, birthdays)
    hints = round_gifts(role, remaining, since) if gifts and remaining else {}
    options = {str(i): name for i, name in enumerate(remaining, 1)}
    for number, name in options.items():
        print(f"   {number}. {plain(name)}" + (" (birthday)" if name in special else ""))
        if name in hints:
            print("      " + hints[name])
    if not options:
        print("All named stops have visit reports this round.")
        return False
    if itinerary["eligible_count"] > len(options):
        print(f"Showing {len(options)} of {itinerary['eligible_count']} open stops.")
    print("Use 'visited 1' or 'visited 1 Pear' to save your visit now with an optional gift. Bag counts stay unchanged.")
    while True:
        answer = input("Round (Enter returns to the plan): ").strip()
        if not answer:
            return False
        parts = answer.split(maxsplit=2)
        if len(parts) < 2 or parts[0].lower() != "visited" or parts[1] not in options:
            print("Use 'visited' and a number from the open stops.")
            continue
        now = datetime.now().astimezone()
        if now < since:
            print("The round starts in the future. Check the start time before recording visits.")
            return False
        try:
            saved = validate_call(record_neighbor_visit)(**role, name=options[parts[1]], visited_at=now,
                                                          gift=parts[2] if len(parts) == 3 else None)
        except ValidationError:
            print("Check the Neighbor name and gift. Nothing was recorded.")
            continue
        args.visits_since = since
        args.last_visit = saved
        print("Recorded a visit to " + plain(saved["name"]) + ".")
        if saved["gift"]:
            print("Update the stack in 'kitchen' before relying on your remaining counts.")
        return True


def session_check_in(query: str) -> None:
    """Keep the saved web status dated even when the new calendar is available."""
    if query and (not query.isdecimal() or len(query) > 2):
        print("Try 'checkin 3' if you already claimed three rewards this month.")
        return
    result = asyncio.run(get_web_check_in(days_claimed=int(query) if query else None))
    print("HoYoLAB web check-in | " + observation_time(result["observed_at"]))
    if today := result["today"]:
        status = "Checked in" if today["checked_in"] else "Not checked in"
        print(f"{status} today | {today['days_claimed']} claimed this month")
    elif saved := result["last_browser_reading"]:
        status = "checked in" if saved["checked_in"] else "not checked in"
        print(f"Last saved at {observation_time(saved['observed_at'])} | {status} | {saved['days_claimed']} claimed then")
    else:
        print("Today’s check-in status is unknown.")
    if warning := result.get("refresh_warnings", {}).get("web_check_in"):
        print("Web check-in refresh failed. " + plain(warning["action"]))
    step = result["next_reward"]
    if reward := step.get("reward"):
        basis = {"player": "your count", "live_status": "live status", "saved_browser": "the saved count (estimate)"}[step["count_source"]]
        print(f"Next in sequence from {basis} | Claim {reward['claim_number']} | {reward['amount']} x {plain(reward['name'])}")
    elif step["status"] == "sequence_complete":
        print("That count covers the full reward sequence.")
    elif step["status"] == "check_count":
        print("Check the number of rewards claimed this month.")
    elif step["status"] == "needs_count":
        print("Enter 'checkin 3' for the next reward after three claims this month.")
    else:
        print("The monthly calendar is unavailable. Try again later.")
    if not query and result["calendar"]:
        for item in result["calendar"]:
            print(f"Claim {item['claim_number']} | {item['amount']} x {plain(item['name'])}")
    print("Check availability on HoYoLAB. No reward was claimed.")
    print(result["page"])


def show_reading_dates(role: dict) -> None:
    """Look up section dates without changing the open comparison or its paging cursor."""
    report = get_reading_coverage(**role)
    for message in refresh_messages(report):
        print(message)
    if report["status"] == "no_saved_observation":
        print("No saved planet readings here yet. Save a Planet Card to check its dates.")
        return
    labels = {"profile": "Profile", "activity": "Account activity", "record_card": "Record card",
              "omnidex": "Omnidex summary", "categories": "Omnidex categories", "neighbors": "Neighbor list"}
    print(f"Latest saved readings for UID {plain(role['uid'])} | server {plain(role['server'])}")
    missing = []
    for key, label in labels.items():
        row = report["sections"][key]
        if row is None:
            missing.append(label)
            continue
        if row.get("empty"):
            label += " (empty)"
        print(f"  {label} · {observation_time(row['observed_at'])} · {plain(row['source'] or 'Source unknown')}")
    if missing:
        print("No reading saved for " + ", ".join(missing) + ".")
    print("These dates do not confirm a live connection.")


def show_report_note(brief: dict | None, number: str) -> None:
    """Resolve the printed number on this page and check the report again before showing a note."""
    reports = brief and brief.get("collection_reports")
    if not reports:
        print("Open your collection reports first. Try 'changes yesterday' on a saved planet.")
        return
    entry = next((row for index, row in enumerate(reports["entries"], reports["offset"] + 1)
                  if str(index) == number and row.get("has_note")), None)
    if not entry:
        print("Use the number after 'changes note' on the current page of reports.")
        return
    role = brief["planet_progress"]["role"]
    rows = list_collection_entries(role["uid"], role["server"], entry_id=entry["entry_id"])["entries"]
    if len(rows) != 1 or any(rows[0][key] != entry[key] for key in ("name", "state", "category", "observed_at")):
        print("That report has changed. Open your changes again to see the latest notes.")
        return
    print(f"{plain(entry['name'])} · {plain(rows[0]['note']) or 'No clue recorded'}")


def session_changes(args: argparse.Namespace, query: str) -> None:
    """Keep the original cutoff and resolved planet when the player pages through reports."""
    uid, server = args.uid, args.server
    since = None
    offset = 0
    if query == "note" or query.startswith("note "):
        show_report_note(args.last_brief, query.removeprefix("note").strip())
        return
    if query in {"previous", "next"}:
        last = args.last_brief
        reports = last and last.get("collection_reports")
        if not reports or reports[query + "_offset"] is None:
            print(f"No {query} page of reports. Try 'changes yesterday' on a saved planet.")
            return
        role = last["planet_progress"]["role"]
        uid, server = role["uid"], role["server"]
        since = datetime.fromisoformat(last["requested_since"])
        offset = reports[query + "_offset"]
    elif query:
        if query in {"today", "yesterday"}:
            day = date.today() - timedelta(days=1 if query == "yesterday" else 0)
            query = day.isoformat()
        try:
            since = datetime.fromisoformat(query.upper()).astimezone()
        except (ValueError, OverflowError, OSError):
            print("Try 'changes yesterday', 'changes 2026-03-01 09:00' (local time) or 'changes 2026-03-01T08:00Z'.")
            return
    args.last_brief = get_returning_player_brief(since, uid, server, collection_offset=offset)
    print(display_changes(args.last_brief, interactive=True))


SESSION_HELP = (
    "Try 'changes today', 'changes yesterday' or 'changes 2026-03-01 09:00' in local time.",
    "Type 'dates' to see when each section of this planet was last observed.",
    "Type 'checkin' for web rewards or 'checkin 3' for the next one after three claims.",
    "Use 'estimate' for a visit-only time, 'estimate reset' to restore one or 'estimate off' to restore all.",
    "Use 'first' to preview and choose a first goal or 'first off' to use the usual order.",
    "Use 'resume' to try the suggested bookmark first. Enter a visit-only time if asked.",
    "Use 'pause' to put an idea away until 'unpause'. Add words to search, e.g. 'pause corner'.",
    "Use 'focus finish' for the closest category, 'focus explore' for least explored or 'focus off' to reset.",
    "Use 'harvest Wheat 2, Potato 8' to set or replace stacks, 'harvest off' to clear the sale.",
    "Type 'stay home', 'skip buyer CODE' or 'buyers' to compare all buyers again. Only for this visit.",
    "With a harvest or bag sale, use 'raise 50' for the fewest units or 'raise off' for all priced stacks.",
    "Type 'tasks shared' to compare boards, 'tasks shared wheel' to narrow the list or 'tasks wheel' to search all tasks.",
    "Type 'tasks add' to enter a task by name. 'tasks manual' skips guide lookups while planning. 'tasks guide' restores them.",
    "Type 'tasks total 2' to set your First Bazaar count.",
    "Type 'keepsake' for Neighbors, 'keepsake Heyu' for stages or 'keepsake / NAME' to find a reward.",
    "Use 'keepsake saved UUID / NAME' or 'invitation saved UUID' with a report from this planet.",
    "Type 'plot wheat' to check a crop or 'prices' for home bids, history and price targets.",
    "Type 'seeds wheat 3, rice 2' to plan shopping, or 'seeds 20 / wheat 3' to budget 20 Dough.",
    "Type 'kitchen' to count ingredients, plan dishes and price your surplus. Try 'kitchen apple 4, egg 3' to see what you can cook.",
    "Type 'round' for Neighbor visits or 'birthdays YYYY-MM-DD' for the date shown in game.",
    "Try 'birthdays week YYYY-MM-DD' to preview seven days without changing your round.",
    "Use 'round today' to skip visits since local midnight, or 'round now' to start fresh.",
    "Type 'round gifts' to check listed favorites against one bag for the remaining stops.",
    "Use 'round pack' to set aside gifts before cooking and selling, or 'round unpack' to stop.",
    "Use 'want koi', 'wanted' or 'caught' for creatures. Try 'outing rain 22', 'outing for bridge' or 'outing off'.",
    "Try 'hint river small rain 22' for a fish or other creature you can't name. Type 'hint' to list habitats.",
    "Use 'hint saved' to check an earlier clue or 'hint saved bridge' to narrow the list.",
    "Type 'collect' for one entry, 'collect list' for several or 'collection' to read your notes.",
    "Try 'collection pond' to search names, categories and clues.",
    "For any collection, type 'found mint' to mark a discovery or 'rewant mint' to put it back.",
    "Type 'rewards' to compare Omnidex counts or 'rewards off' to skip rewards.",
)
# Words that say nothing about the command someone is looking for.
VAGUE = {"what", "with", "have", "your", "from", "this", "that", "much", "many", "does", "cost", "show", "tell", "about", "type", "want"}


def help_for(text: str) -> list[str]:
    """The command examples that share a word with what someone typed, best match first."""
    words = {word.removesuffix("s") for word in re.findall(r"[a-z]{3,}", text.lower())} - VAGUE
    found = []
    for line in SESSION_HELP:
        known = re.findall(r"[a-z]+", line.lower())
        if score := sum(any(other.startswith(word) for other in known) for word in words):
            found.append((-score, line))
    return [line for _, line in sorted(found, key=lambda row: row[0])]


def session_help(topic: str = "") -> None:
    """Show command examples on demand so the next move stays in view."""
    found = help_for(topic)
    if topic and not found:
        print(f"Nothing here about {plain(topic)}. These are all the commands.")
    for line in found or SESSION_HELP:
        print(line)


def session_choice(args, first, remaining, reopen, plan: dict) -> str:
    """Keep the possible actions visible after comparing readings or correcting input."""
    skipped = plan.get("skipped_goals", [])
    sale = plan.get("harvest_comparison") or plan.get("recorded_harvest", {}).get("sale")
    cooking = plan.get("recorded_harvest", {}).get("crafting_plan")
    changes = plan.get("recorded_harvest", {}).get("batch_changes", [])
    birthdays = plan.get("birthday_plan")
    batches = None
    if first and not args.harvest and len(plan["matching_planets"]) == 1:
        goal_id = first["goal_id"]
        batches = args.crafts_by_goal.get(goal_id) or (plan.get("saved_goal_crafts") or {}).get(goal_id)
    while True:
        print("\nEnter minutes to replan, 'changes' to catch up, or press Enter to close.")
        print("Type 'add' or 'goals' for plans, 'bookmark' to remember a step, 'find' to recall it, or 'help' for more.")
        if args.birthdays_on:
            print(f"Checking birthdays on {args.birthdays_on}. Type 'birthdays off' to stop.")
        if args.pack_round_gifts:
            print("Type 'round unpack' to stop setting aside extra gifts for this round.")
        if args.last_visit:
            print("Type 'undo visit' to remove your last report for " + plain(args.last_visit["name"]) + ".")
        if args.plot:
            print("Use 'plot watered' after watering, 'plot cleared' after removing pests, or 'plot off' to remove the report.")
        if args.checklist and args.checklist.bazaar_first_completed is not None:
            print("Type 'tasks total off' to clear the count.")
        if args.checklist and args.checklist.tasks:
            print("Use your board numbers with 'tasks done 1', 'tasks reopen 1' or 'tasks remove 1'.")
        if args.subgroup:
            print("This visit's discovery counts: " + ", ".join(f"{key} {count}" for key, count in args.subgroup.items()))
        if args.reward:
            print("Type 'rewards off' to stop prioritizing rewards.")
        if cooking and cooking.get("recipes"):
            print("Type 'gather' for possible stops for this visit’s missing ingredients.")
        if changes:
            print("Try one smaller batch and reprice this visit. Saved goals stay the same.")
            for number, option in enumerate(changes, 1):
                print(f"   batch {number} | {plain(option['action'])}")
        if first:
            suffix = f" and allow {minutes_text(remaining)} for the rest" if remaining is not None else ""
            print(f"Type 'finish' to complete {plain(first['action'])}{suffix}, or 'skip' to leave it open for later.")
            if batches:
                amounts = ", ".join(f"{count} x {plain(slug)}" for slug, count in batches.items())
                if goal_id in args.reserve_goal_ids:
                    print(f"Skipping still keeps {amounts} on the packing list for this visit.")
                else:
                    print(f"Type 'skip keep' to skip but keep {amounts} and price only the surplus using public recipes.")
        if skipped:
            print("Type 'back' and the number beside a skipped goal to bring it back.")
        if args.visit_estimates:
            print("Type 'estimate reset' to restore one saved time or 'estimate off' to restore all.")
        if reopen:
            print(f"Type 'undo' to reopen {plain(reopen['action'])}.")
        try:
            entered = input("> ").strip()
            choice = entered.lower()
            command, _, query = choice.partition(" ")
            if command == "batch" and changes:
                option = next((row for n, row in enumerate(changes, 1) if str(n) == query.strip()), None)
                if option is None:
                    print("Use the number shown after 'batch' beside a recipe.")
                    continue
                key = option["goal_id"]
                target = args.crafts_before_sale if key is None else args.crafts_by_goal[key]
                target[option["slug"]] = option["crafts"]
                return "refresh"
            if choice in {"stay home", "buyers"}:
                args.home_only = choice == "stay home"
                if not args.home_only:
                    args.skip_buyer_codes.clear()
                return "refresh"
            if choice == "skip buyer" or choice.startswith("skip buyer "):
                code = entered[len("skip buyer"):].strip()
                if not code:
                    print("Type 'skip buyer CODE' using the exact Star Code.")
                    continue
                args.home_only = False
                if code not in args.skip_buyer_codes:
                    args.skip_buyer_codes.append(code)
                return "refresh"
            if choice in {"?", "help"}:
                session_help()
                continue
            if command == "help":
                session_help(query.strip())
                continue
            if command == "changes":
                session_changes(args, query.strip())
                continue
            if choice == "dates":
                roles = matching_roles(args)
                if len(roles) == 1:
                    show_reading_dates(roles[0])
                elif roles:
                    print("Open one saved planet to check its reading dates.")
                else:
                    print("Save a Planet Card to check its dates.")
                continue
            if command == "checkin":
                session_check_in(query.strip())
                continue
            if command == "birthdays":
                if session_birthdays(args, query.strip()):
                    return "refresh"
                continue
            if choice in {"round today", "round now"}:
                if len(matching_roles(args)) != 1:
                    print("Choose one saved planet to start a Neighbor round.")
                    continue
                start = datetime.now()
                if choice == "round today":
                    # Resolve the offset at midnight, which can differ from the current offset.
                    start = start.replace(hour=0, minute=0, second=0, microsecond=0, fold=0)
                args.visits_since = start.astimezone()
                return "refresh"
            if choice == "round pack":
                if args.harvest:
                    print("Use 'harvest off' before pricing your recorded bag.")
                    continue
                if len(matching_roles(args)) != 1:
                    print("Choose one saved planet to pack gifts.")
                    continue
                args.visits_since = args.visits_since or datetime.now().astimezone()
                args.pack_round_gifts = True
                return "refresh"
            if choice == "round unpack":
                args.pack_round_gifts = False
                if args.target_dough and not args.harvest and not pricing_bag(args):
                    args.keep_in_bag = {}
                return "refresh"
            if choice in {"round", "round gifts"}:
                if session_round(args, birthdays, gifts=choice == "round gifts"):
                    return "refresh"
                continue
            if choice == "undo visit" and args.last_visit:
                report = args.last_visit
                removed = forget_neighbor_visit(report["uid"], report["server"], report["name"],
                                                datetime.fromisoformat(report["visited_at"]))
                print("Removed the visit report." if removed["removed"] else "That report was already removed.")
                args.last_visit = None
                return "refresh"
            if command == "seeds":
                session_seeds(args, query, sale)
                continue
            if choice == "prices":
                if session_prices():
                    return "refresh"
                continue
            if choice == "gather":
                if cooking:
                    if cooking.get("gathering", {}).get("status") != "planned":
                        asyncio.run(gathering.include_recipe_stops(cooking, "eng"))
                    if "gathering" in cooking:
                        titles = {dish["slug"]: dish.get("name") for dish in cooking["recipes"]}
                        show_stops(cooking["gathering"], titles)
                        continue
                print("Check the packing list in 'kitchen'. No ingredient shortages to look up.")
                continue
            if command == "kitchen":
                if session_kitchen(args, query.strip()):
                    return "refresh"
                continue
            if choice in {"collect", "collect list"} or command in {"want", "wanted", "caught", "found", "rewant", "collection"}:
                if session_collection(args, command, query.strip()):
                    if args.creature_outing:
                        args.creature_outing = args.creature_outing.model_copy(update={"offset": 0})
                    return "refresh"
                continue
            if command == "hint":
                if session_hint(query):
                    return "refresh"
                continue
            if command == "outing":
                if session_outing(args, query.strip()):
                    return "refresh"
                continue
            if choice == "keepsake" or choice.startswith("keepsake "):
                planet = PlanetRole(uid=args.uid, server=args.server) if args.uid and args.server else None
                session_keepsake(choice[8:].strip(), args.checklist, planet)
                continue
            if command == "invitation":
                saved, _, report_id = query.strip().partition(" ")
                if saved != "saved" or not report_id:
                    print("Use 'invitation saved UUID' with a report from this planet.")
                    continue
                planet = PlanetRole(uid=args.uid, server=args.server) if args.uid and args.server else None
                try:
                    answer = validate_call(plan_snowfall_invitation)(planet=planet, saved_report_id=report_id.strip())
                except ValidationError:
                    print("Use the exact Snowfall report UUID.")
                    continue
                except ValueError as error:
                    print(plain(str(error)))
                    continue
                evidence = answer["saved_report"]["report"]
                print(f"Saved {evidence['source']} | {evidence.get('observed_at') or 'time unknown'}")
                print(answer["action"])
                continue
            if choice == "plot" or choice.startswith("plot "):
                if session_plot(args, choice[4:].strip()):
                    return "refresh"
                continue
            if choice == "tasks" or choice.startswith("tasks "):
                if session_tasks(args, choice[5:].strip()):
                    return "refresh"
                continue
            if command == "focus":
                options = {"explore": "least_complete", "finish": "nearest_finish", "off": None}
                if query.strip() not in options:
                    print("Try 'focus finish', 'focus explore' or 'focus off'.")
                    continue
                args.collection_focus = options[query.strip()]
                return "refresh"
            if command == "harvest":
                if session_harvest(args, query.strip()):
                    return "refresh"
                continue
            if choice == "raise" or choice.startswith("raise "):
                amount = choice[5:].strip()
                if amount == "off":
                    args.target_dough = None
                elif not (args.harvest or pricing_bag(args)):
                    print("Start a sale with 'harvest Wheat 2, Potato 8' or 'sell' in the kitchen.")
                    continue
                elif amount.isdecimal() and int(amount) > 0:
                    args.target_dough = int(amount)
                else:
                    print("Use 'raise 50' for a positive Dough target or 'raise off' to clear it.")
                    continue
                return "refresh"
            if choice == "resume":
                offer = plan.get("bookmark_offer")
                preferred = plan.get("first_choice")
                if preferred and preferred["status"] in {"needs_estimate", "outside_budget"}:
                    offer = {**preferred, "needs_time": True}
                if not offer:
                    print("No other bookmark suggested. Type 'first' to choose an open goal.")
                    continue
                if offer["needs_time"]:
                    limit = plan["session_plan"]["available_minutes"]
                    duration = goal_number(f"Minutes for {plain(offer['title'])} (1–{limit}, Enter to cancel): ", limit)
                    if duration is None:
                        continue
                    args.visit_estimates[offer["goal_id"]] = duration
                args.first_goal_id = offer["goal_id"]
                return "refresh"
            if choice == "first":
                if goal := choose_open_goal("try first", visit=plan):
                    args.first_goal_id = goal["id"]
                    return "refresh"
                continue
            if choice == "first off":
                args.first_goal_id = None
                return "refresh"
            if choice in {"estimate", "estimate reset"}:
                if session_estimate(args.visit_estimates, reset=choice == "estimate reset"):
                    return "refresh"
                continue
            if choice == "estimate off":
                args.visit_estimates.clear()
                return "refresh"
            if command in {"pause", "unpause"}:
                if session_pause(args, query.strip(), pause=command == "pause"):
                    return "refresh"
                continue
            if command == "find":
                show_matches(query.strip())
                continue
            if choice == "bookmark":
                if session_bookmark():
                    return "refresh"
                continue
            if choice in {"add", "goals"}:
                session_goal(create=choice == "add", estimates=args.visit_estimates)
                return "refresh"
            if choice == "rewards" or choice.startswith("rewards "):
                if session_rewards(args, choice.split()[1:]):
                    return "refresh"
                continue
        except EOFError:
            return ""
        if first and (choice == "skip" or (choice == "skip keep" and batches)):
            if choice == "skip keep":
                args.crafts_by_goal[goal_id] = dict(batches)
                args.reserve_goal_ids.add(goal_id)
            args.skip_goal_ids.append(first["goal_id"])
            return "refresh"
        if command == "back" and skipped:
            goal = next((goal for i, goal in enumerate(skipped, 1) if str(i) == query.strip()), None)
            if goal:
                args.skip_goal_ids.remove(goal["goal_id"])
                return "refresh"
            print("Use the number shown after 'back' beside a skipped goal.")
            continue
        if not choice or (choice == "finish" and first) or (choice == "undo" and reopen):
            return choice
        if choice.isdecimal() and len(choice) <= 4 and 1 <= int(choice) <= 1440:
            return choice
        print("Choose a listed action or enter 1 to 1440 minutes.")
        if found := help_for(choice):
            print("\n".join(["This may be what you're looking for:", *found[:3]]))


def play_session(args, keep, cooking) -> None:
    """Keep the original planet and packing choices while the player adjusts this visit."""
    minutes = args.minutes
    args.keep_in_bag = keep
    args.crafts_before_sale = cooking
    args.crafts_by_goal = {}
    args.reserve_goal_ids = set()
    args.checklist = None
    args.plot = None
    args.creature_outing = None
    args.next_outing = None
    args.round_day = args.birthdays_on
    args.last_brief = None
    args.last_visit = None
    args.visit_estimates = {}
    args.collection_focus = None
    reopen = None
    restore_minutes = None
    while True:
        if args.sample:
            print("\nSample planet | Fictional readings and visit codes. Closing discards your changes.")
        first = None
        remaining = None
        result = {}
        if minutes == 0:
            print("That uses the planned time. Enter more minutes to keep playing.")
        else:
            visit = dict(minutes=minutes, prioritize_reward=args.reward, uid=args.uid, server=args.server,
                         subgroup_counts=args.subgroup, checklist=args.checklist, plot=args.plot,
                         creature_outing=args.creature_outing, harvest=args.harvest, birthdays_on=args.birthdays_on,
                         visits_since=args.visits_since, skip_goal_ids=args.skip_goal_ids, visit_estimates=args.visit_estimates,
                         first_goal_id=args.first_goal_id, collection_focus=args.collection_focus,
                         lowest_favor_first=args.lowest_favor_first,
                         home_only=args.home_only, skip_buyer_codes=args.skip_buyer_codes)
            selling = args.harvest or pricing_bag(args)
            try:
                result = asyncio.run(what_should_i_do_next(**visit, keep_in_bag=args.keep_in_bag,
                                                           pack_round_gifts=args.pack_round_gifts,
                                                           target_dough=args.target_dough if selling else None,
                                                           crafts_before_sale=args.crafts_before_sale,
                                                           crafts_by_goal=args.crafts_by_goal,
                                                           reserve_goal_ids=sorted(args.reserve_goal_ids)))
            except neighbors.GiftGuideUnavailable as error:
                if not args.interactive:
                    raise SystemExit(str(error)) from error
                print("Surplus pricing paused. " + plain(str(error)))
                print("Type 'round pack' to retry. You can still record visits with 'round'.")
                result = asyncio.run(what_should_i_do_next(**visit))
            except ConflictingHarvest as error:
                if not args.interactive or not args.crafts_by_goal:
                    raise
                print("Surplus pricing paused. " + plain(str(error)))
                print("Check your counts in 'kitchen'. Use 'unlink' for one goal, 'link off' for all goal links or 'sell off' for all packing.")
                result = asyncio.run(what_should_i_do_next(**visit))
            args.skip_goal_ids = [goal["goal_id"] for goal in result["skipped_goals"]]
            available = None
            if (args.uid is not None or args.server is not None) and not result["matching_planets"]:
                available = journal().planning_roles()
            print(display(result, available_planets=available, interactive=args.interactive, checklist=args.checklist))
            args.next_outing = (result.get("outing_plan") or {}).get("next_offset")
            if not args.interactive:
                return
            first = next((row for row in result["recommendations"] if row.get("goal_id")), None)
            if first and (budget := result["session_plan"]):
                remaining = budget["available_minutes"] - first["estimated_minutes"]

        choice = session_choice(args, first, remaining, reopen, result)
        if not choice:
            return
        if choice == "refresh":
            if reopen:
                saved = next((g for g in list_goals()["goals"] if g["id"] == reopen["goal_id"] and g["done"]), None)
                reopen = {"goal_id": saved["id"], "action": saved["title"]} if saved else None
            continue
        if choice.isdecimal():
            # A player's explicit correction survives undo, even if it matches the estimate.
            minutes = restore_minutes = int(choice)
            continue
        completing = choice == "finish"
        goal = first if completing else reopen
        changed = edit_goal(goal["goal_id"], {"done": completing})
        if changed["status"] != "updated":
            print("That goal is no longer in the journal. Refreshing the plan.")
            reopen = None
        elif completing:
            print(f"Finished {plain(goal['action'])}.")
            reopen, restore_minutes = goal, minutes
            minutes = remaining
        else:
            print(f"Reopened {plain(goal['action'])}.")
            minutes = restore_minutes
            reopen = None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sample", action="store_true", help="Practice in a temporary journal with a 15-minute plan")
    parser.add_argument("--state-dir", type=Path, help="The same private folder used by petit-connect")
    parser.add_argument("--minutes", type=int, help="Available time for this session, from 1 to 1440 minutes")
    parser.add_argument("--reward", action=argparse.BooleanOptionalAction, default=None, help="Override the saved reward priority for this session")
    parser.add_argument("--subgroup", nargs=2, metavar=("TRACK", "COUNT"), action="append",
                        help="Find rewards from a fish, insects, shore-dwellers, crops or flowers count. Repeat for other tracks.")
    parser.add_argument("--uid", help="Select a saved planet by UID")
    parser.add_argument("--server", help="Select a saved planet's server")
    parser.add_argument("--choose-planet", action="store_true", help="Choose between matching saved planets before opening a plan")
    parser.add_argument("--interactive", action="store_true", help="Keep a plan open to adjust time, compare visits or finish a goal")
    parser.add_argument("--skip-goal", dest="skip_goal_ids", action="append", metavar="ID", default=[],
                        help="Leave an open goal out of this visit only. Repeat for more goals.")
    parser.add_argument("--first-goal", dest="first_goal_id", metavar="ID",
                        help="Try this open goal first without changing its saved priority.")
    parser.add_argument("--birthdays-on", type=date.fromisoformat, metavar="YYYY-MM-DD",
                        help="Check resident birthdays for the date shown in game")
    parser.add_argument("--visits-since", type=datetime.fromisoformat, metavar="TIMESTAMP",
                        help="Skip Neighbors with a visit recorded since this time, including its UTC offset")
    parser.add_argument("--lowest-favor-first", action="store_true",
                        help="After birthdays, visit lower reported Card levels first and unknown levels last.")
    parser.add_argument("--pack-round-gifts", action="store_true",
                        help="Set aside gifts for the remaining visits before cooking and selling. Requires --visits-since.")
    parser.add_argument("--sell", nargs=2, metavar=("CROP", "QUANTITY"), action="append",
                        help="Value a harvest stack using your saved shop and board. Repeat for more crops.")
    parser.add_argument("--sell-from-bag", action="store_true", help="Compare the sale of recorded crops on one planet")
    parser.add_argument("--home-only", action="store_true", help="Only use home bids this visit")
    parser.add_argument("--skip-buyer", action="append", dest="skip_buyer_codes", default=[], metavar="CODE",
                        type=str.strip, help="Omit this exact Star Code for the visit. Repeat to skip another buyer.")
    parser.add_argument("--target-dough", type=int, help="Raise this amount from the fewest priced units")
    parser.add_argument("--cook-before-selling", nargs=2, metavar=("DISH", "CRAFTS"), action="append",
                        help="Set aside ingredients before pricing the surplus. Use an English recipe name or catalogue slug. Repeat for several dishes.")
    parser.add_argument("--keep", nargs=2, metavar=("ITEM_ID", "QUANTITY"), action="append",
                        help="Reserve this many units of a recorded bag item before pricing a sale. Repeat for other items.")
    commands = parser.add_subparsers(dest="command")
    dates = commands.add_parser("dates", help="Show the latest dated source for each section of one saved planet")
    changes = commands.add_parser("changes", help="Compare saved planet progress, Neighbors, crop bids and shop shelves")
    changes.add_argument("--source", choices=get_args(ReadingSource), help="Filter planet counters only")
    changes.add_argument("--collection-offset", type=int, default=0, help="Skip this many collection reports after --since")
    changes.add_argument("--since", type=datetime.fromisoformat, metavar="TIMESTAMP",
                         help="Compare against the last reading at or before this time, including its UTC offset")
    recipe = commands.add_parser("recipe", help="See how many crafts your recorded bag covers and what to gather next")
    recipe.add_argument("dish", help="A recipe name or catalogue slug")
    recipe.add_argument("--language", type=catalogue.language_code, default="eng", help="Recipe language, such as eng or deu")
    recipe.add_argument("--find-stops", action="store_true", help="Look up gathering locations for one more craft")
    bag = commands.add_parser("bag", help="Record, read or forget dated bag counts for one planet")
    bag_actions = bag.add_subparsers(dest="bag_action", required=True)
    bag_actions.add_parser("list", help="Show the catalogue ID, count, source and observation time")
    forget = bag_actions.add_parser("forget", help="Return the count for a catalogue item to unknown")
    forget.add_argument("item_id")
    count = bag_actions.add_parser("record", help="Record one absolute count by display name or exact catalogue ID")
    count.add_argument("item")
    count.add_argument("quantity", type=int)
    count.add_argument("--id", dest="by_id", action="store_true", help="Use an exact catalogue ID offline")
    count.add_argument("--language", type=catalogue.language_code, default="eng", help="Language of the displayed name, such as eng or deu")
    count.add_argument("--source", choices=("player_report", "screenshot"), default="player_report")
    count.add_argument("--at", type=datetime.fromisoformat, help="Count time including its UTC offset. Required for a screenshot.")
    visits = commands.add_parser("visit", help="Record a Neighbor visit, read reports or undo one")
    visit_actions = visits.add_subparsers(dest="visit_action", required=True)
    record = visit_actions.add_parser("record", help="Record a visit now or at a supplied time")
    record.add_argument("name")
    record.add_argument("--at", type=datetime.fromisoformat, help="Visit time including its UTC offset")
    record.add_argument("--gift", help="Gift you gave")
    record.add_argument("--note", default="", help="Your private visit note")
    history = visit_actions.add_parser("list", help="Read the newest 20 matching reports")
    history.add_argument("name", nargs="?", help="Filter by Neighbor name")
    history.add_argument("--offset", type=int, default=0, help="Continue from the offset shown on the previous page")
    reports = visit_actions.add_parser("reports", help="Read confirmed chats, requests and Snowfall progress on this planet")
    reports.add_argument("name", nargs="?", help="Filter by Neighbor name")
    reports.add_argument("--type", dest="report_type", choices=("chat", "request", "snowfall"))
    undo = visit_actions.add_parser("undo", help="Remove one visit report by its name and exact timestamp")
    undo.add_argument("name")
    undo.add_argument("at", type=datetime.fromisoformat)
    fields = commands.add_parser("fields", help="List or reopen confirmed Crown beds")
    fields.add_argument("report_id", nargs="?", help="Exact field report UUID")
    fields.add_argument("--language", type=catalogue.language_code, default="eng", help="Language for the crop-care reference")
    reset = commands.add_parser("before-reset", help="Order this planet’s saved work and market choices by deadline")
    reset.add_argument("--game-server", choices=get_args(before_reset.GameServer))
    reset.add_argument("--next-reset-at", type=datetime.fromisoformat, help="Reported reset time with UTC offset")
    reset.add_argument("--local-timezone", default="UTC", help="IANA zone for displaying deadlines")
    reset.add_argument("--game-date", type=date.fromisoformat, help="Date shown in game when the server is unknown")
    reset.add_argument("--snow-on-ground", action=argparse.BooleanOptionalAction, default=None)
    reset.add_argument("--snow-unlocked", action=argparse.BooleanOptionalAction, default=None)
    reset.add_argument("--snow-built", type=int, help="Snowmen built this game day")
    placement = reset.add_mutually_exclusive_group()
    placement.add_argument("--free-placements", type=int)
    placement.add_argument("--snowmen-placed", type=int)
    reset.add_argument("--keep", dest="reset_keep", nargs=2, action="append", metavar=("ITEM_ID", "QUANTITY"),
                       help="Keep a minimum total from this bag")
    reset.add_argument("--gift-reserve", dest="reset_gifts", nargs=2, action="append", metavar=("ITEM_ID", "QUANTITY"),
                       help="Reserve a confirmed gift in addition to recipe ingredients")
    goals = commands.add_parser("goal", help="Keep goals in the same journal your assistant uses")
    actions = goals.add_subparsers(dest="goal_action", required=True)
    listing = actions.add_parser("list", help="Show saved goals, including finished ones")
    listing.add_argument("query", nargs="?", help="Words in the title, note, bookmark or recipe slug")
    finish = actions.add_parser("finish", help="Mark a goal as complete")
    finish.add_argument("id")
    edit = actions.add_parser("set", help="Save or replace a goal with this ID")
    edit.add_argument("id", help="A short identifier such as garden")
    edit.add_argument("title")
    edit.add_argument("--bookmark", help="Remember where you left off. Supply empty text to clear it.")
    edit.add_argument("--note", help="Instruction to show with this goal. Supply empty text to clear it.")
    edit.add_argument("--estimate", type=int, help="Your estimate in minutes")
    edit.add_argument("--priority", type=int, choices=range(1, 6), default=3, help="Priority from 1 to 5 (highest)")
    change = actions.add_parser("edit", help="Change only the specified fields of an existing goal",
                                argument_default=argparse.SUPPRESS)
    change.add_argument("id")
    change.add_argument("--title")
    change.add_argument("--priority", type=int, choices=range(1, 6))
    duration = change.add_mutually_exclusive_group()
    duration.add_argument("--estimate", type=int, help="New estimate in minutes")
    duration.add_argument("--clear-estimate", dest="estimate", action="store_const", const=None)
    note = change.add_mutually_exclusive_group()
    note.add_argument("--note")
    note.add_argument("--clear-note", dest="note", action="store_const", const=None)
    bookmark = change.add_mutually_exclusive_group()
    bookmark.add_argument("--bookmark")
    bookmark.add_argument("--clear-bookmark", dest="bookmark", action="store_const", const=None)
    batches = change.add_mutually_exclusive_group()
    for action in (edit, batches):
        action.add_argument("--craft", nargs=2, metavar=("DISH", "BATCHES"), action="append",
                            help="Replace the saved recipe list. Repeat to keep several dishes or crafts.")
    batches.add_argument("--clear-crafts", dest="craft", action="store_const", const=None)
    completion = change.add_mutually_exclusive_group()
    completion.add_argument("--done", action="store_true")
    completion.add_argument("--pause", dest="paused", action="store_true",
                            help="Put away until reopened. Releases linked supplies without changing counts.")
    completion.add_argument("--reopen", dest="done", action="store_false")
    args = parser.parse_args(argv)
    if args.sample and args.command:
        parser.error("--sample is for opening a practice plan. Use --interactive to try changes.")
    if args.choose_planet and args.command:
        parser.error("--choose-planet is for opening a session plan.")
    if args.interactive and args.command:
        parser.error("--interactive is for opening a session plan.")
    for option, ids in [("--skip-goal", args.skip_goal_ids), ("--first-goal", [args.first_goal_id] if args.first_goal_id is not None else [])]:
        if ids:
            if args.command:
                parser.error(f"{option} is for opening a session plan.")
            try:
                TypeAdapter(list[GoalId]).validate_python(ids)
            except ValidationError:
                parser.error(f"{option} needs an ID from goal list.")
    if args.subgroup:
        if args.command or args.reward is False:
            parser.error("Use --subgroup when opening a plan with reward advice.")
        try:
            args.subgroup = subgroup_counts(args.subgroup)
        except ValueError as error:
            parser.error(str(error))
    if args.pack_round_gifts and not args.visits_since:
        parser.error("--pack-round-gifts requires --visits-since with a time zone.")
    bag_sale = args.keep or args.sell_from_bag or args.cook_before_selling or args.pack_round_gifts
    if "" in args.skip_buyer_codes:
        parser.error("--skip-buyer needs a Star Code.")
    if args.target_dough is not None and (args.target_dough <= 0 or args.command or not (args.sell or bag_sale)):
        parser.error("--target-dough needs a positive amount and a harvest or recorded bag sale.")
    if bag_sale and (args.sell or args.command):
        parser.error("Use recorded bag sale options when opening a plan without explicit --sell quantities.")
    keep = {} if args.sell_from_bag else None
    if args.keep:
        try:
            if len({key for key, _ in args.keep}) != len(args.keep):
                parser.error("Supply one keep quantity for each item ID.")
            keep = TypeAdapter(BagCounts).validate_python({key: int(count) for key, count in args.keep})
        except ValueError:
            parser.error("--keep expects a catalogue item ID and a nonnegative whole quantity.")
    if args.minutes is not None and not 1 <= args.minutes <= 1440:
        parser.error("--minutes must be between 1 and 1440")
    if args.visits_since is not None and args.visits_since.utcoffset() is None:
        parser.error("--visits-since requires a time zone, for example 2026-03-01T10:00:00+01:00")
    if args.state_dir and not args.sample:
        os.environ["PETIT_STATE_DIR"] = str(args.state_dir.resolve())
    if args.choose_planet and not args.sample:
        choose_planet_for_session(args)
    if args.command == "before-reset":
        if any(value is not None for value in (args.reward, args.sell, args.birthdays_on, args.visits_since)):
            reset.error("Use this command with the selected planet and the before-reset options.")
        run_before_reset(args, reset)
        return
    if args.command in {"bag", "visit", "recipe", "changes", "dates", "fields"}:
        if any(value is not None for value in (args.minutes, args.reward, args.sell, args.birthdays_on, args.visits_since)):
            parser.error("Use session planning options when opening a plan.")
        if args.command == "changes":
            if args.since is not None and args.since.utcoffset() is None:
                changes.error("--since requires a time zone, for example 2026-03-01T10:00:00+01:00")
            if args.collection_offset < 0 or (args.collection_offset and args.since is None):
                changes.error("Use a nonnegative --collection-offset with --since.")
            print(display_changes(get_returning_player_brief(args.since, args.uid, args.server, source=args.source,
                                                             collection_offset=args.collection_offset)))
        elif args.command == "dates":
            show_reading_dates(selected_role(args, dates))
        elif args.command == "recipe":
            role = selected_role(args, recipe)
            try:
                logging.getLogger("httpx").setLevel(logging.WARNING)
                asyncio.run(recipe_from_bag(args.dish, role, args.language, find_stops=args.find_stops))
            except ValueError as error:
                recipe.error(str(error))
        elif args.command == "bag":
            run_bag(args, bag)
        elif args.command == "fields":
            role = selected_role(args, fields)
            try:
                show_crop_field(role, args.report_id, args.language)
            except ValidationError:
                fields.error("Use an exact Crown bed report UUID and a supported reference language.")
            except ValueError as error:
                fields.error(str(error))
        else:
            run_visit(args, visits)
        return
    if args.command == "goal":
        if any(value is not None for value in (args.minutes, args.reward, args.uid, args.server, args.sell, args.birthdays_on, args.visits_since)):
            parser.error("Use session options when opening a plan. Use goal set --estimate for a goal's duration.")
        run_goal(args, goals)
        return
    logging.getLogger("httpx").setLevel(logging.WARNING)
    args.harvest = None
    if args.sell:
        try:
            args.harvest = parse_harvest(args.sell)
        except ValidationError:
            parser.error("--sell expects a crop name or item ID (1–100 characters) and a positive whole quantity, for up to 100 stacks.")
    try:
        cooking = asyncio.run(cooking_list(args.cook_before_selling)) if args.cook_before_selling else None
    except ValidationError:
        parser.error("Choose up to 20 recipes with a positive craft count each.")
    except ValueError as error:
        parser.error(str(error))
    if args.sample:
        from .sample import temporary_planet

        with temporary_planet():
            if args.interactive:
                print("Try 'skip' to bake instead, 'changes' to compare readings, or 'round' to visit a Neighbor.")
            play_session(args, keep, cooking)
    else:
        play_session(args, keep, cooking)


if __name__ == "__main__":
    main()
