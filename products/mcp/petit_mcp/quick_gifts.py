"""Curated, offline first-pick gift advice for a typical Neighbor visit."""

from . import catalogue

GUIDE_SOURCE = "https://www.reddit.com/r/PetitPlanet/comments/1yw91oq/loweffort_gifts_for_each_neighbor/"
CATALOGUE_SOURCE = "https://api.miracleparade.com/v1/neighbor?langs=eng"

_GUIDE = {
    "yunguo": {
        "names": {"eng": "Yunguo", "deu": "Yunguo"},
        "aliases": ["Yunuo"],
        "first": {
            "item": {"eng": "Apple", "deu": "Apfel"}, "reaction": "loved",
            "how": {"eng": "Shake a nearby tree.", "deu": "Schüttle einen Baum in der Nähe."},
            "why": {"eng": "If a tree is handy, this exact favorite costs 2 Dough and leaves your 5-Dough bamboo for crafting.",
                    "deu": "Wenn ein Baum in der Nähe ist, kostet dieses bestätigte Lieblingsgeschenk 2 Moneten. Dein Bambus für 5 Moneten bleibt zum Bauen übrig."},
            "sale_value": 2,
        },
        "alternatives": [
            {"item": {"eng": "Bamboo Log", "deu": "Bambusstamm"}, "reaction": "loved",
             "how": {"eng": "Use one you already have.", "deu": "Nimm einen, den du schon hast."},
             "why": {"eng": "It is also an exact favorite, but its 5-Dough sale value may be more useful for crafting.",
                     "deu": "Auch ein bestätigtes Lieblingsgeschenk; sein Verkaufswert von 5 Moneten kann beim Bauen nützlicher sein."}, "sale_value": 5},
            {"item": {"eng": "Red Flower", "deu": "Rote Blume"}, "reaction": "liked",
             "how": {"eng": "Pick one if it is already growing nearby.", "deu": "Pflück eine, wenn sie schon in der Nähe wächst."},
             "why": {"eng": "The guide and catalogue support the color preference; an individual flower reaction is not listed."}},
        ],
    },
    "isaki": {
        "names": {"eng": "Isaki", "deu": "Isaki"}, "aliases": [],
        "first": {"item": {"eng": "Yellow Flower", "deu": "Gelbe Blume"}, "reaction": "liked",
                   "how": {"eng": "Pick one already growing in your patch.", "deu": "Pflück eine, die schon in deinem Beet wächst."},
                   "why": {"eng": "No hunting trip is needed if you have one ready.", "deu": "Wenn schon eine wächst, musst du nicht erst auf die Suche gehen."}},
        "alternatives": [
            {"item": {"eng": "Kabuto Beetle", "deu": "Kabuto-Käfer"}, "reaction": "loved",
             "how": {"eng": "Look on tree trunks; check the Gallery first if it is your first one.", "deu": "Such an Baumstämmen; schau zuerst im Museum nach, wenn es dein erster ist."},
             "why": {"eng": "A confirmed favorite, but searching takes time and it sells for 36 Dough.", "deu": "Ein bestätigtes Lieblingsgeschenk, aber die Suche kostet Zeit und der Käfer ist 36 Moneten wert."}, "sale_value": 36},
            {"item": {"eng": "Another Beetle", "deu": "Ein anderer Käfer"}, "reaction": "liked",
             "how": {"eng": "Use one already caught.", "deu": "Nimm einen, den du schon gefangen hast."},
             "why": {"eng": "The catalogue lists beetles as a liked category.", "deu": "Der Katalog führt Käfer als beliebte Kategorie."}},
        ],
    },
    "manna": {
        "names": {"eng": "Manna", "deu": "Manna"}, "aliases": ["Mann"],
        "first": {"item": {"eng": "White Flower", "deu": "Weiße Blume"}, "reaction": "liked",
                   "how": {"eng": "Pick one already growing nearby.", "deu": "Pflück eine, die schon in der Nähe wächst."},
                   "why": {"eng": "A quick choice when your patch has one; the category is supported, not an individual flower listing.",
                           "deu": "Eine schnelle Wahl, wenn eine in deinem Beet wächst; belegt ist die Kategorie, nicht diese einzelne Blume."}},
        "alternatives": [
            {"item": {"eng": "Aromatic Fruit Tea", "deu": "Aromatischer Früchtetee"}, "reaction": "liked",
             "how": {"eng": "Cook 2 fruit in a pot (Chef Level 1).", "deu": "Koche 2 Früchte im Topf (Kochlevel 1)."},
             "why": {"eng": "It uses fruit and a pot; its normal sale value is 10 Dough.", "deu": "Du brauchst Früchte und einen Topf; der normale Verkaufswert beträgt 10 Moneten."}, "sale_value": 10,
             "sources": ["https://askpetitplanet.com/wiki/cooking/fruit-tea"]},
            {"item": {"eng": "Sizzling Mixed Fruit Skewers", "deu": "Saftige Fruchtspieße"}, "reaction": "liked",
             "how": {"eng": "Cook 2 fruit in an oven (Chef Level 4).", "deu": "Koche 2 Früchte im Ofen (Kochlevel 4)."},
             "why": {"eng": "A shared community favorite, but the oven unlock and fruit make it less immediate.",
                     "deu": "Ein bei mehreren Nachbarn beliebtes Gericht; Ofenfreischaltung und Früchte machen es weniger sofort verfügbar."},
             "sources": ["https://petitplanet.tools/recipes/sizzling-mixed-fruit-skewers"]},
        ],
    },
    "dorjelang": {
        "names": {"eng": "Dorjelang", "deu": "Dorjelang"}, "aliases": [],
        "first": {"item": {"eng": "Red or Orange Flower", "deu": "Rote oder orangefarbene Blume"}, "reaction": "liked",
                   "how": {"eng": "Pick one already growing nearby.", "deu": "Pflück eine, die schon in der Nähe wächst."},
                   "why": {"eng": "Quick if your patch has one; the guide and catalogue support the colors.", "deu": "Schnell, wenn eine in deinem Beet wächst; Guide und Katalog stützen die Farben."}},
        "alternatives": [
            {"item": {"eng": "Sizzling Mixed Fruit Skewers", "deu": "Saftige Fruchtspieße"}, "reaction": "liked",
             "how": {"eng": "Cook 2 fruit in an oven (Chef Level 4).", "deu": "Koche 2 Früchte im Ofen (Kochlevel 4)."},
             "why": {"eng": "A shared community favorite; check the oven unlock and fruit first.", "deu": "Ein bei mehreren Nachbarn beliebtes Gericht; prüfe zuerst Ofenfreischaltung und Früchte."},
             "sources": ["https://petitplanet.tools/recipes/sizzling-mixed-fruit-skewers"]},
        ],
    },
    "harpeno": {
        "names": {"eng": "Harpeno", "deu": "Harpeno"}, "aliases": [],
        "first": {"item": {"eng": "Rustic Wooden Fence", "deu": "Rustikaler Holzzaun"}, "reaction": "liked",
                   "how": {"eng": "Craft it from 3 Broken Wood after learning its recipe.", "deu": "Stelle ihn aus 3 Treibholz her, sobald du das Rezept gelernt hast."},
                   "why": {"eng": "The wood preference is listed. Three Broken Wood are worth 6 Dough; a spare fence sells for 4, while buying one costs 20.",
                           "deu": "Holz ist als beliebte Kategorie gelistet. Drei Treibholz sind 6 Moneten wert; ein Zaun bringt beim Verkauf 4, im Laden kostet er 20."},
                   "sale_value": 4, "sources": ["https://miracleparade.com/furniture/rustic-wooden-fence"]},
        "alternatives": [
            {"item": {"eng": "Glowspire Round Side Table", "deu": "Runder Glühspitz-Beistelltisch"}, "reaction": "liked",
             "how": {"eng": "Craft with 5 Broken Wood if you have the materials.", "deu": "Stelle ihn aus 5 Treibholz her, wenn du das Material hast."},
             "why": {"eng": "Its wood material fits Harpeno's listed preference; the exact item is not listed as a favorite.",
                     "deu": "Das Holz passt zu Harpenos gelisteter Vorliebe; der konkrete Gegenstand ist nicht als Favorit aufgeführt."},
             "sources": ["https://miracleparade.com/furniture/glowspire-round-side-table"]},
        ],
    },
    "msafiri": {
        "names": {"eng": "Msafiri", "deu": "Msafiri"}, "aliases": [],
        "first": {"item": {"eng": "Sizzling Mixed Fruit Skewers", "deu": "Saftige Fruchtspieße"}, "reaction": "liked",
                   "how": {"eng": "Cook 2 fruit in an oven (Chef Level 4).", "deu": "Koche 2 Früchte im Ofen (Kochlevel 4)."},
                   "why": {"eng": "A shared community favorite. The oven must be unlocked; unlike fruit tea, this avoids a drink Msafiri dislikes.",
                           "deu": "Ein bei mehreren Nachbarn beliebtes Gericht. Der Ofen muss freigeschaltet sein; anders als Früchtetee ist es kein Getränk, das Msafiri nicht mag."},
                   "sources": ["https://petitplanet.tools/recipes/sizzling-mixed-fruit-skewers"]},
        "alternatives": [],
    },
    "tika": {
        "names": {"eng": "Tika", "deu": "Tika"}, "aliases": [],
        "first": {"item": {"eng": "Avocado", "deu": "Avocado"}, "reaction": "loved",
                   "how": {"eng": "Pick one if you have an avocado tree.", "deu": "Pflück eine, wenn du einen Avocadobaum hast."},
                   "why": {"eng": "A confirmed favorite when it is already growing; otherwise use a fruit dish or wooden gift.",
                           "deu": "Ein bestätigtes Lieblingsgeschenk, wenn es schon wächst; sonst nimm ein Fruchtgericht oder Holzgeschenk."}},
        "alternatives": [
            {"item": {"eng": "Aromatic Fruit Tea", "deu": "Aromatischer Früchtetee"}, "reaction": "liked",
             "how": {"eng": "Cook 2 fruit in a pot (Chef Level 1).", "deu": "Koche 2 Früchte im Topf (Kochlevel 1)."},
             "why": {"eng": "Fruit dishes are listed as liked; check the fruit and pot.", "deu": "Fruchtgerichte sind als beliebt gelistet; prüfe Früchte und Topf."}, "sale_value": 10,
             "sources": ["https://askpetitplanet.com/wiki/cooking/fruit-tea"]},
            {"item": {"eng": "Sizzling Mixed Fruit Skewers", "deu": "Saftige Fruchtspieße"}, "reaction": "liked",
             "how": {"eng": "Cook 2 fruit in an oven (Chef Level 4).", "deu": "Koche 2 Früchte im Ofen (Kochlevel 4)."},
             "why": {"eng": "Fruit dishes are listed as liked; the oven needs to be unlocked.", "deu": "Fruchtgerichte sind als beliebt gelistet; der Ofen muss freigeschaltet sein."},
             "sources": ["https://petitplanet.tools/recipes/sizzling-mixed-fruit-skewers"]},
        ],
    },
    "heyu": {
        "names": {"eng": "Heyu", "deu": "Heyu"}, "aliases": [],
        "first": {"item": {"eng": "White Flower", "deu": "Weiße Blume"}, "reaction": "liked",
                   "how": {"eng": "Pick one already growing nearby.", "deu": "Pflück eine, die schon in der Nähe wächst."},
                   "why": {"eng": "A quick choice if your patch has one; the color category is listed.", "deu": "Eine schnelle Wahl, wenn eine in deinem Beet wächst; die Farbkategorie ist gelistet."}},
        "alternatives": [
            {"item": {"eng": "Wheat Cake", "deu": "Weizenkuchen"}, "reaction": "liked",
             "how": {"eng": "Cook grain and egg in an oven (Chef Level 4).", "deu": "Koche Getreide und Ei im Ofen (Kochlevel 4)."},
             "why": {"eng": "Desserts are listed as liked; the oven and ingredients make this less immediate.",
                     "deu": "Desserts sind als beliebt gelistet; Ofen und Zutaten machen das weniger sofort verfügbar."}},
        ],
    },
    "medowlyn": {
        "names": {"eng": "Medowlyn", "deu": "Medowlyn"}, "aliases": [],
        "first": {"item": {"eng": "Wildgrass", "deu": "Wildgras"}, "reaction": "loved",
                   "how": {"eng": "Pick one while tidying the grass.", "deu": "Pflück eins beim Aufräumen des Grases."},
                   "why": {"eng": "A confirmed favorite worth 1 Dough, gathered as you tidy.", "deu": "Ein bestätigtes Lieblingsgeschenk im Wert von 1 Monete, das du beim Aufräumen sammelst."}, "sale_value": 1},
        "alternatives": [
            {"item": {"eng": "Any Flower", "deu": "Beliebige Blume"}, "reaction": "liked",
             "how": {"eng": "Pick one already growing nearby.", "deu": "Pflück eine, die schon in der Nähe wächst."},
             "why": {"eng": "Flowers are a listed category; Wildgrass is disliked by Tika.", "deu": "Blumen sind eine gelistete Kategorie; Tika mag Wildgras nicht."}},
        ],
    },
    "rebella": {
        "names": {"eng": "Rebella", "deu": "Rebella"}, "aliases": [],
        "first": {"item": {"eng": "Teal Bellflower", "deu": "Türkise Glockenblume"}, "reaction": "liked",
                   "how": {"eng": "Pick one if it is already growing in your patch.", "deu": "Pflück eine, wenn sie schon in deinem Beet wächst."},
                   "why": {"eng": "A quick option only when already growing; the guide's color/category advice is not an exact gift listing.",
                           "deu": "Nur schnell, wenn sie schon wächst; die Farb-/Kategorietipps des Guides sind kein exakter Geschenklisteneintrag."},
                   "sale_value": 2},
        "alternatives": [
            {"item": {"eng": "Goldflux Ore", "deu": "Goldflusserz"}, "reaction": "loved",
             "how": {"eng": "Use one already mined.", "deu": "Nimm eins, das du schon abgebaut hast."},
             "why": {"eng": "A confirmed favorite, but its normal sale value is 150 Dough.", "deu": "Ein bestätigtes Lieblingsgeschenk, aber sein normaler Verkaufswert beträgt 150 Moneten."},
             "sale_value": 150, "sources": ["https://miracleparade.com/gallery/goldflux-ore"]},
            {"item": {"eng": "Catch of the Day Soup", "deu": "Fang-des-Tages-Suppe"}, "reaction": "guide_only",
             "how": {"eng": "Cook 2 spare fish in a pot (Chef Level 1).", "deu": "Koche 2 übrige Fische im Topf (Kochlevel 1)."},
             "why": {"eng": "A community guide suggests it. The catalogue does not confirm this exact dish's reaction, so treat it as a lead to check.",
                     "deu": "Ein Community-Guide empfiehlt es. Der Katalog bestätigt die Reaktion auf genau dieses Gericht nicht; prüfe es erst."},
             "sources": ["https://gamewith.ai/petitplanet/en/articles/gift-guide"]},
        ],
    },
}


def lookup(name: str, language: str = "eng") -> dict:
    """Return a direct match or an explicit unknown/ambiguous name result."""
    normalized = catalogue.name_key(name)
    matches = []
    for slug, row in _GUIDE.items():
        labels = {row["names"].get("eng", ""), row["names"].get("deu", ""), *row["aliases"]}
        if normalized and any(catalogue.name_key(label) == normalized for label in labels):
            matches.append((slug, row))

    if len(matches) != 1:
        names = [row["names"].get(language, row["names"]["eng"]) for row in _GUIDE.values()]
        return {"status": "not_found" if not matches else "ambiguous", "matches": names if matches else [],
                "known_neighbors": names}

    slug, row = matches[0]
    def localize(choice: dict) -> dict:
        result = {key: value for key, value in choice.items() if key not in {"item", "how", "why"}}
        for field in ("item", "how", "why"):
            result[field] = choice[field].get(language, choice[field]["eng"])
        return result

    return {
        "status": "ok", "neighbor": row["names"].get(language, row["names"]["eng"]), "slug": slug,
        "first_pick": localize(row["first"]), "alternatives": [localize(item) for item in row["alternatives"]],
        "other_neighbors": [
            {"neighbor": other["names"].get(language, other["names"]["eng"]),
             "first_pick": other["first"]["item"].get(language, other["first"]["item"]["eng"])}
            for other_slug, other in _GUIDE.items() if other_slug != slug
        ],
        "sources": [GUIDE_SOURCE, CATALOGUE_SOURCE],
        "note": ({
            "eng": ("Typical-visit guidance only. It does not check your bag, today's Neighbor availability, or gift eligibility. "
                    "Check ingredients, unlocks, actual availability and what you want to keep in game."),
            "deu": ("Eine Empfehlung für einen üblichen Besuch. Sie prüft weder deine Tasche noch die heutige Verfügbarkeit "
                    "des Nachbarn oder die Geschenkberechtigung. Prüfe Zutaten, Freischaltungen, Verfügbarkeit und was du "
                    "behalten möchtest im Spiel."),
        }.get(language, "Typical-visit guidance only. Check availability, unlocks and gift eligibility in game.")),
    }
