"""Which dishes a whole bag can go into, from the public item tables and the recipes' ingredient lines."""

import unittest

from petit_mcp import ingredient_groups


def english(text):
    return {"eng": text}


def food(kind, number, *groups, links=(), **fields):
    return {"id": f"{kind}.{number}", "countsAs": [{"key": name.casefold(), "name": english(name)} for name in groups],
            "cooksInto": [{"id": link} for link in links], **fields}


def recipe(number, line):
    return {"id": f"recipe.{number}", "extra": [{"label": english("Ingredients"), "value": english(line)}]}


ITEMS = {row["id"]: row for row in [
    food("forage", 1, "Vegetables", "Potato", links=["recipe.1"]),
    food("forage", 2, "Milk"),
    food("crop", 3, "Fruit", links=["recipe.3"]),
    food("crop", 4, "Fruit", links=["recipe.3", "recipe.4"], cookingGrade=2),
    food("critter", 5, creatureClass=english("Freshwater Fish")),
]}
RECIPES = [recipe(1, "Vegetables + Vegetables"), recipe(2, "Milk + Rice"), recipe(3, "Milk + Fruit / Flower"),
           recipe(4, "Fruit (Rare)"), recipe(5, "Fish + Potato"), recipe(6, "Vegetable / Meat Dish"), {"id": "recipe.7"}]


class WholeBagMenu(unittest.TestCase):
    def menu(self, **bag):
        bag = {key.replace("_", "."): count for key, count in bag.items()}
        return ingredient_groups.dishes_to_try({key: ITEMS[key] for key in bag}, bag, RECIPES)

    def test_milk_reaches_its_dishes_although_the_item_table_links_none(self):
        self.assertEqual(self.menu(forage_2=1), {"recipe.2": 1, "recipe.3": 1})

    def test_fruit_and_fish_count_beside_vegetables(self):
        menu = self.menu(forage_1=2, forage_2=1, crop_3=1, critter_5=1)
        self.assertEqual(menu, {"recipe.1": 0, "recipe.2": 1, "recipe.3": 0, "recipe.5": 0})

    def test_two_of_an_ingredient_need_two_in_the_bag(self):
        self.assertEqual(self.menu(forage_1=1)["recipe.1"], 1)

    def test_only_a_rare_fruit_fills_a_rare_slot(self):
        self.assertNotIn("recipe.4", self.menu(crop_3=1))
        self.assertEqual(self.menu(crop_4=1)["recipe.4"], 0)

    def test_a_dish_one_short_names_the_part_to_get(self):
        def short(language="eng", **bag):
            bag = {key.replace("_", "."): count for key, count in bag.items()}
            return ingredient_groups.one_short({key: ITEMS[key] for key in bag}, bag, RECIPES, language)

        self.assertEqual(short(forage_1=1), {"recipe.1": "Vegetables", "recipe.4": "Fruit (Rare)", "recipe.5": "Fish",
                                             "recipe.6": "Vegetable / Meat Dish"})
        # One potato fits both parts here, and it can only be cooked once.
        twice = recipe(8, "Potato + Vegetables")
        self.assertEqual(ingredient_groups.one_short({"forage.1": ITEMS["forage.1"]}, {"forage.1": 1}, [twice], "eng"),
                         {"recipe.8": "Vegetables"})
        shown = {"id": "recipe.9", "extra": [{"label": english("Ingredients"),
                                               "value": {"eng": "Milk + Potato", "deu": "Milch + Kartoffel"}}]}
        self.assertEqual(ingredient_groups.one_short({"forage.2": ITEMS["forage.2"]}, {"forage.2": 1}, [shown], "deu"),
                         {"recipe.9": "Kartoffel"})

    def test_a_slot_for_a_finished_dish_takes_no_raw_vegetable(self):
        said = (ingredient_groups.SpokenAmount("vegetables", frozenset({"forage.1"}), None, "Vegetables"),)
        ranked = ingredient_groups.spoken_dish_fit({"forage.1": ITEMS["forage.1"]}, {}, RECIPES, said)
        self.assertEqual(min(ranked, key=ranked.get), "recipe.1")
        self.assertNotIn("recipe.6", ranked)

    def test_without_ingredient_lines_the_linked_dishes_remain(self):
        self.assertEqual(ingredient_groups.dishes_to_try({"forage.1": ITEMS["forage.1"]}, {"forage.1": 1}, []), {"recipe.1": 0})


if __name__ == "__main__":
    unittest.main()
