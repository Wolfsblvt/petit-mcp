"""Use public farming tables to plan care for conditions the player reports."""

from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, StrictBool

from . import catalogue

Grade = Literal["stunted", "regular", "strange", "plump", "dreamcrown", "radiant_crown"]
SkillLevel = Annotated[int, Field(ge=1)]


class Plot(BaseModel):
    """A single growth stage the player wants to check during this visit."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    crop: Annotated[str, Field(min_length=1, max_length=100)] | None = None
    target_grade: Grade = "regular"
    farming_skill: Annotated[SkillLevel, Field(strict=True)] | None = None
    watered_this_stage: StrictBool | None = None
    pests_present: StrictBool | None = None


async def include(suggestions: list[dict], plot: Plot, language: str) -> dict:
    """Prioritize a reported problem. Keep unconfirmed checks behind the player's planned work."""
    result = await plan(plot.crop, plot.target_grade, plot.farming_skill, plot.watered_this_stage, plot.pests_present, language)
    result["plot"] = plot.model_dump(exclude_none=True)
    steps = result["care_now"]
    confirmed = [step for step in steps if step["basis"] == "player_report"]
    if not steps:
        return result
    first = (confirmed or steps)[0]
    crop = result.get("crop", {}).get("name")
    move = {"action": f"{crop} · {first['action']}" if crop else first["action"],
            "plot_condition": first["condition"],
            "reason": first["reference"] or "Check this growth stage in game.",
            "source": "player report and Miracle Parade" if confirmed else "Miracle Parade · condition unknown"}
    if confirmed:
        suggestions.insert(0, move)
    else:
        suggestions.append(move)
    return result


def rows(table: dict, section_id: str) -> list[dict]:
    sections = table.get("sections") if isinstance(table, dict) else None
    if not isinstance(sections, list):
        return []
    for section in sections:
        if isinstance(section, dict) and section.get("id") == section_id and isinstance(section.get("rows"), list):
            return [row for row in section["rows"] if isinstance(row, dict)]
    return []


def named(value, language: str) -> list[dict]:
    if not isinstance(value, list):
        return []
    return [{"name": catalogue.localized(row.get("name"), language),
             **{k: row[k] for k in ("ref", "qty", "itemId") if k in row}}
            for row in value if isinstance(row, dict)]


def plot_checks(care: list[dict], watered: bool | None, pests: bool | None, language: str) -> list[dict]:
    checks = []
    for field, reported, needs_care, label, action, confirm in (
        ("watered_this_stage", watered, False, "The plot is watered", "Water this plot.", "Check whether the plot is watered for this stage."),
        ("pests_present", pests, True, "Pests are on the plant", "Remove the pests.", "Check the plant for pests."),
    ):
        row = next((r for r in care if catalogue.localized(r.get("check"), "eng") == label), None)
        if row and (reported is None or reported == needs_care):
            checks.append({"condition": field, "action": confirm if reported is None else action,
                           "basis": "condition_unknown" if reported is None else "player_report",
                           "reference": catalogue.localized(row.get("effect"), language)})
    return checks


def crop_care_reference(table: dict, name: str, language: str) -> dict:
    """Keep the guide's comparison rows for this crop without estimating the player's plot."""
    def for_crop(section: str):
        for row in rows(table, section):
            crops = catalogue.localized(row.get("crops"), "eng")
            if isinstance(crops, str) and name in (crop.strip() for crop in crops.split(",")):
                yield row

    yield_steps = [{"yield_points": row["points"], "effect": catalogue.localized(row.get("effect"), language)}
                   for row in for_crop("yield") if type(row.get("points")) is int]
    pest_steps = [{"pest_points": row["points"], "chance_percent": row["chance"]}
                  for row in for_crop("pests") if type(row.get("points")) is int and
                  type(row.get("chance")) in (int, float)]
    return {key: value for key, value in (("yield_steps", yield_steps), ("pest_risk_steps", pest_steps)) if value}


def crop_details(table: dict, crop: str, grade: str, language: str, *, care_table: dict,
                 variant_ids: set[str] | None = None) -> dict:
    key = crop.strip().casefold()
    options = rows(table, "crops")
    matches = [r for r in options if key in {str(catalogue.localized(r.get("crop"), lang) or "").casefold()
                                             for lang in (language, "eng")}]
    if len(matches) != 1:
        return {"status": "choose_crop" if options else "reference_unavailable",
                "choices": [catalogue.localized(r.get("crop"), language) for r in options]}
    row, = matches
    name = catalogue.localized(row.get("crop"), "eng")
    section = next((s for s in table["sections"] if isinstance(s, dict) and name and
                    catalogue.localized(s.get("title"), "eng") == name and s.get("id") != "crops"), {})
    variants = []
    harvest_rows = []
    for variant in rows(table, section.get("id", "")):
        if str(catalogue.localized(variant.get("grade"), "eng") or "").casefold() != grade:
            continue
        for item in named(variant.get("item"), language):
            variants.append(item)
            if not variant_ids or item.get("ref") in variant_ids:
                harvest_rows.append({"item": item, "base_sell_dough": variant.get("sell"),
                                 "greenmarket_low_dough": variant.get("market_low"),
                                 "greenmarket_high_dough": variant.get("market_high"),
                                 "mature_plants": named(variant.get("plant"), language)})
    return {"status": "listed", "name": catalogue.localized(row.get("crop"), language), "canonical_name": name,
            "seeds": named(row.get("seed"), language),
            "seed_price_dough": row.get("seed_price"), "listed_seed_purchase_limit": row.get("limit"),
            "growth_stages": row.get("stages"), **harvest_facts(row),
            "listed_target_variants": variants, "harvest_reference": harvest_rows,
            **(crop_care_reference(care_table, name, language) if name else {})}


def harvest_facts(row: dict) -> dict[str, int | None]:
    """Keep unknown harvest timing distinct from a listed zero in both crop guides."""
    def count(value: object) -> int | None:
        return value if type(value) is int and value >= 0 else None

    return {"days_to_first_harvest": count(row.get("days_to_harvest")),
            "listed_harvests": count(row.get("harvests"))}


def radiant_choices(table: dict, query: str, language: str) -> tuple[str, list[dict]]:
    """Resolve a crop or an exact Radiant Crown variant using the farming table."""
    key = catalogue.name_key(query)
    colors = rows(table, "radiant-colors")
    matches = [row for row in colors if key in catalogue.title_keys(row.get("crop"), language)]
    if not matches:
        matches = [row for row in colors if any(
            key == item.get("ref") or key in catalogue.title_keys(item["name"], language)
            for lang in {language, "eng"} for item in named(row.get("variant"), lang))]
    crop_names = {catalogue.localized(row.get("crop"), "eng") for row in matches}
    if len(crop_names) != 1:
        return query, []
    crop, = crop_names
    if not isinstance(crop, str) or not crop:
        return query, []
    choices = [{"variants": named(row.get("variant"), language),
                "nearby_plant_color": catalogue.localized(row.get("color"), language),
                "base_weight": row.get("base"), "weight_with_color": row.get("boosted")}
               for row in matches]
    return crop, choices


def compost_materials(table: dict, fertilizer: dict, language: str) -> list[dict]:
    """Show materials whose published composter contribution favors this fertilizer."""
    names = {item["name"] for item in named(fertilizer.get("fertilizer"), "eng") if item["name"]}
    return [{"material": catalogue.localized(row.get("material"), language),
             "contribution": catalogue.localized(row.get("adds"), language)}
            for row in rows(table, "composter-materials") if
            names.intersection(item["name"] for item in named(row.get("favors"), "eng"))]


async def plan(crop: str | None, grade: Grade, skill_level: int | None, watered: bool | None,
               pests: bool | None, language: str) -> dict:
    """Keep the player's crop, skill and plot conditions local when consulting the reference."""
    langs = "eng" if language == "eng" else f"{language},eng"
    guide = await catalogue.fetch("/datasets/farming", langs=langs)
    table = guide.pop("data", {})
    grade_key = grade.replace("_", " ")
    target = next((r for r in rows(table, "grades") if
                   str(catalogue.localized(r.get("grade"), "eng") or "").casefold() == grade_key), {})
    required = target.get("level")
    status = "unknown"
    if type(required) is int and skill_level is not None:
        status = "level_met" if skill_level >= required else "higher_level_needed"
    milestones = [r for r in rows(table, "levels") if skill_level is not None and type(r.get("level")) is int
                  and r["level"] > skill_level]
    next_level = min(milestones, key=lambda r: r["level"]) if milestones else None
    answer = {"status": "planned" if target else ("source_schema_changed" if guide["status"] == "ok" else guide["status"]),
              "guide": guide, "player_report": {"farming_skill": skill_level, "watered_this_stage": watered, "pests_present": pests},
              "care_now": [] if grade == "stunted" else plot_checks(rows(table, "care"), watered, pests, language),
              "target": {"grade": grade, "required_skill": required, "skill_status": status,
                         "growing_conditions": catalogue.localized(target.get("how"), language)},
              "next_listed_skill_level": None,
              "coverage": catalogue.localized({
                  "eng": "Skill and plot conditions are supplied by the player. Growth stages are watering steps, not a harvest time. Meeting growing conditions does not guarantee a particular harvest.",
                  "deu": "Fähigkeitsstufe und Beetbedingungen stammen aus den Angaben des Spielers. Wachstumsphasen beschreiben das Gießen, nicht die Erntezeit. Gute Wachstumsbedingungen garantieren keine bestimmte Ernte.",
              }, language)}
    if next_level:
        answer["next_listed_skill_level"] = {"level": next_level["level"], "goal": catalogue.localized(next_level.get("goal"), language),
            "perk": catalogue.localized(next_level.get("perk"), language), "rewards": named(next_level.get("reward"), language),
            "unlocked_items": named(next_level.get("unlockedItems"), language)}
    fertilizers = rows(table, "fertilizers")
    if skill_level is not None and fertilizers:
        answer["fertilizers_at_reported_skill"] = [
            {"items": named(row.get("fertilizer"), language), "required_skill": row["level"],
             "effect": catalogue.localized(row.get("effect"), language), "limits": catalogue.localized(row.get("limits"), language),
             "materials": catalogue.localized(row.get("mix"), language),
             "composter_materials": compost_materials(table, row, language)}
            for row in fertilizers if type(row.get("level")) is int and row["level"] <= skill_level
        ]
    if crop is not None:
        variant_ids = None
        if grade == "radiant_crown":
            crop, variants = radiant_choices(table, crop, language)
            if variants:
                variant_ids = {item["ref"] for row in variants for item in row["variants"]
                               if isinstance(item.get("ref"), str)}
                answer["radiant_variants"] = variants
                answer["coverage"] += catalogue.localized({
                    "eng": " Radiant Crown color weights compare variants. They are relative weights, not harvest percentages.",
                    "deu": " Farbgewichte der Schillernden Königsfrucht vergleichen Varianten. Es sind relative Gewichte, keine Erntewahrscheinlichkeiten.",
                }, language)
        crops = await catalogue.fetch("/datasets/crop-grades", langs=langs)
        crop_table = crops.pop("data", {})
        answer["crop_reference"] = crops
        answer["crop"] = (crop_details(crop_table, crop, grade_key, language, care_table=table, variant_ids=variant_ids)
                          if crops["status"] == "ok" else {"status": crops["status"]})
        if crops["status"] == "ok":
            answer["coverage"] += catalogue.localized({
                "eng": " The catalogue's days to first harvest are separate from seedling stages and the live plot timer. Listed harvests give neither an amount per picking nor guaranteed proceeds.",
                "deu": " Die Katalogangabe zu Tagen bis zur ersten Ernte ist getrennt von Setzlingsphasen und dem aktuellen Beet-Timer. Die angegebene Zahl der Ernten nennt weder die Menge pro Ernte noch einen garantierten Erlös.",
            }, language)
        answer["coverage"] += catalogue.localized({
            "eng": " Seed limits and harvest values are catalogue reference, not current shop stock or market bids.",
            "deu": " Saatlimits und Erntewerte sind Katalogangaben, keine aktuelle Warenverfügbarkeit oder Marktgebote.",
        }, language)
        if "yield_steps" in answer["crop"] or "pest_risk_steps" in answer["crop"]:
            answer["coverage"] += catalogue.localized({
                "eng": " Yield and pest steps compare the guide's point thresholds. Check your plot for its actual conditions.",
                "deu": " Ertrags- und Schädlingsstufen zeigen die Punktschwellen des Ratgebers. Prüfe die tatsächlichen Bedingungen an deinem Beet.",
            }, language)
    return answer
