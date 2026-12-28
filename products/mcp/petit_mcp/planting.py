"""Compare what every crop costs, sells for and asks for, before the player picks one to plant."""

from . import catalogue, farming, market_weeks

COVERAGE = ("Published prices for one harvested crop, highest regular price first, then the soonest featured week. A crop without a seed "
            "price has none listed. Every seedling stage needs its own watering, or the crop comes out Stunted, so fewer stages mean fewer "
            "visits that matter. A ripe crop stays in the field until it is harvested, so being away costs nothing after the last "
            "watering. No source gives the hours a crop takes to grow, so there is no profit per day here. Have the player "
            "check the time a planted plot shows in game before counting on a featured week.")


async def compare(language: str, region: str | None = None) -> dict:
    """Put every crop's published prices, seedling stages and next Greenmarket week side by side."""
    guide = await catalogue.fetch("/datasets/crop-grades", langs="eng" if language == "eng" else f"{language},eng")
    table = guide.pop("data", {})
    if guide["status"] != "ok":
        return guide
    choices = []
    for row in farming.rows(table, "crops"):
        crop = catalogue.localized(row.get("crop"), "eng")
        if not isinstance(crop, str) or not crop:
            continue
        section = next((s for s in table["sections"] if isinstance(s, dict) and s.get("id") != "crops" and
                        catalogue.localized(s.get("title"), "eng") == crop), {})
        grades = {str(catalogue.localized(entry.get("grade"), "eng") or "").casefold(): entry
                  for entry in farming.rows(table, section.get("id", ""))}
        regular = grades.get("regular", {})
        facts = {"seed_price_dough": row.get("seed_price"), "listed_seed_purchase_limit": row.get("limit"),
                 "seedling_stages": row.get("stages"), "regular_sell_dough": regular.get("sell"),
                 "greenmarket_low_dough": regular.get("market_low"), "greenmarket_high_dough": regular.get("market_high"),
                 "dreamcrown_sell_dough": grades.get("dreamcrown", {}).get("sell")}
        choices.append({"crop": catalogue.localized(row.get("crop"), language), "canonical_name": crop,
                        **{key: value for key, value in facts.items() if type(value) is int}})
    if not choices:
        return {"status": "source_schema_changed", "source": catalogue.SOURCE}
    calendar = (await market_weeks.featured({choice["canonical_name"]: [choice["canonical_name"]] for choice in choices},
                                            region)).get("greenmarket_weeks")
    if calendar:
        weeks = {row.pop("crop"): row for row in calendar.pop("crops")}
        for choice in choices:
            choice.update(weeks.get(choice["canonical_name"], {}))
    choices.sort(key=lambda choice: (-choice.get("regular_sell_dough", 0),
                                     choice.get("next_featured", {}).get("days_away", float("inf")), choice["crop"]))
    return {**guide, "crops": choices, **({"greenmarket": calendar} if calendar else {"greenmarket_status": "calendar_unavailable"}),
            "coverage": COVERAGE}
