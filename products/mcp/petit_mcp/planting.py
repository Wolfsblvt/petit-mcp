"""Compare what every crop costs, sells for and asks for, before the player picks one to plant."""

from . import catalogue, farming, market_weeks

COVERAGE = {
    "eng": ("Published prices are per harvested crop, highest regular price first, then the soonest featured week. A crop without a seed price has none listed. "
            "Water every seedling stage or the crop comes out Stunted; fewer stages mean fewer waterings. Catalogue days to first harvest and listed harvest count are separate facts, "
            "not the live plot timer or exact growing hours. The harvest count gives neither an amount per picking nor guaranteed proceeds. A ripe crop stays in the field until harvested, "
            "so being away costs nothing after the last watering. Exact hours are not listed, so profit per day cannot be calculated. Check the planted plot in game before counting on a featured week."),
    "deu": ("Die veröffentlichten Preise gelten pro geernteter Pflanze. Zuerst stehen die höchsten Normalpreise, danach die nächste Aktionswoche. Für Pflanzen ohne Saatpreis ist keiner aufgeführt. "
            "Gieße in jeder Setzlingsphase, sonst verkümmert die Pflanze; weniger Phasen bedeuten weniger Gießen. Die Katalogangaben zu Tagen bis zur ersten Ernte und zur Zahl der Ernten sind getrennte Fakten, "
            "kein aktueller Beet-Timer und keine genauen Wachstumsstunden. Die Zahl der Ernten nennt weder die Menge pro Ernte noch einen garantierten Erlös. Reife Pflanzen bleiben bis zur Ernte im Beet; "
            "nach dem letzten Gießen kostet Abwesenheit daher nichts. Genaue Stunden sind nicht angegeben, deshalb lässt sich kein Tagesgewinn berechnen. Prüfe das bepflanzte Beet im Spiel, bevor du mit einer Aktionswoche rechnest."),
}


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
        days = row.get("days_to_harvest")
        harvests = row.get("harvests")
        facts = {"seed_price_dough": row.get("seed_price"), "listed_seed_purchase_limit": row.get("limit"),
                 "seedling_stages": row.get("stages"),
                 "days_to_first_harvest": days if type(days) is int and days >= 0 else None,
                 "listed_harvests": harvests if type(harvests) is int and harvests >= 0 else None,
                 "regular_sell_dough": regular.get("sell"),
                 "greenmarket_low_dough": regular.get("market_low"), "greenmarket_high_dough": regular.get("market_high"),
                 "dreamcrown_sell_dough": grades.get("dreamcrown", {}).get("sell")}
        choices.append({"crop": catalogue.localized(row.get("crop"), language), "canonical_name": crop,
                        **{key: value for key, value in facts.items()
                           if type(value) is int or key in {"days_to_first_harvest", "listed_harvests"}}})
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
            "coverage": COVERAGE.get(language, COVERAGE["eng"])}
