"""Estimate a successful cook from its allocated ingredients and reported proficiency."""

from . import catalogue, farming, ingredient_groups


class SaleReference:
    """Public cooking prices and bonus steps, read from the same table as the menu."""

    def __init__(self, table: dict | None):
        self.tiers = []
        self.bonuses = {}
        self.fixed = {}
        for row in farming.rows(table, "proficiency"):
            level, start = row.get("level"), row.get("from")
            if type(level) is int and 1 <= level <= 4 and type(start) is int and 0 <= start <= 100:
                self.tiers.append({"level": level, "from_percent": start})
                bonus = ingredient_groups.listed_price(row.get("price"))
                if bonus is not None and bonus <= 100:
                    self.bonuses[level] = bonus
        if {row["level"] for row in self.tiers} != {1, 2, 3, 4}:
            self.tiers = []
        for row in farming.rows(table, "miracle-feasts"):
            price = ingredient_groups.listed_price(row.get("price"))
            if price is not None:
                for dish in farming.named(row.get("feast"), "eng"):
                    if "ref" in dish:
                        self.fixed[dish["ref"]] = price

    def terms(self, key: str, row: dict, report: dict) -> dict:
        """Keep the catalogue range separate from the terms used to price this cook."""
        from .cooking_progress import proficiency_level

        low = ingredient_groups.listed_price(row.get("priceLow"))
        high = ingredient_groups.listed_price(row.get("priceHigh"))
        fixed = self.fixed.get(key)
        if fixed is None and catalogue.localized(row.get("category"), "eng") == "Miracle Feast" and low == high:
            fixed = low
        if fixed is not None:
            return {"fixed_dough": fixed}
        bonus = self.bonuses.get(proficiency_level(report, self.tiers))
        if bonus is not None:
            return {"bonus_percent": bonus}
        if self.bonuses.keys() == {1, 2, 3, 4}:
            return {"bonus_percent_range": [min(self.bonuses.values()), max(self.bonuses.values())]}
        return {}


def estimate(terms: dict, normal_raw: float | None) -> tuple[float, float] | None:
    """Return a known price or the range of possible prices for a successful cook."""
    if "fixed_dough" in terms:
        return terms["fixed_dough"], terms["fixed_dough"]
    if normal_raw is None:
        return None
    bonus = terms.get("bonus_percent")
    bounds = (bonus, bonus) if bonus is not None else terms.get("bonus_percent_range")
    if bounds is None:
        return None
    low, high = bounds
    return round(normal_raw * (1 + low / 100), 2), round(normal_raw * (1 + high / 100), 2)


def comparison(terms: dict, normal_raw: float | None, sell_raw: float | None) -> dict:
    """Use normal value to price the dish and the available raw sale for the comparison."""
    result = {**terms, "normal_ingredients_dough": normal_raw}
    if (bounds := estimate(terms, normal_raw)) is not None:
        low, high = bounds
        result["dish_dough"] = list(bounds)
        if sell_raw is not None:
            result["difference_dough"] = [round(low - sell_raw, 2), round(high - sell_raw, 2)]
    return result
