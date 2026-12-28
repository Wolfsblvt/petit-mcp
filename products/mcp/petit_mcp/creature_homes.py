"""Join public creature homes to catch clues, Vignettes and local bag evidence."""

import asyncio

from . import catalogue, catching, crafting, decorating, vignettes
from .reference_tables import read_shops, shop_offers
from .visits import GiftReports

TITLE = "Homes for creatures"
DESCRIPTION = (
    "Can I keep a fish, have a pet, or find a home for my beetle? Use this for aquariums, terrariums, "
    "tidepool aquariums, the Eco-Tank, dogs or cats as pets, and Vignettes that attract creatures. "
    "Give kind for fish, bug or shore, or creature for an exact game name, ID, or a pet such as dog. "
    "Pass the player's game language. Compare a recipe with dated counts from the selected planet when available. "
    "Give a friendly next step and preserve unknown species compatibility, capacity and removal."
)
PET_NOTE = ("The public guides I’m using don’t list dogs, cats or other pets that follow you. "
            "You can look for homes made for fish, insects or shore creatures, or build a Vignette that attracts a visitor.")
LIMITS = ("The dimensions are furniture tiles. The catalogue doesn’t say exactly which species fit, "
          "how many fit, or whether you can take a creature out again. Check in game before placing a favorite.")

# The shared leaf type identifies a home. These published rows describe a narrower intended group.
SPECIALTIES = {
    "furniture.1816": "fish", "furniture.1817": "fish", "furniture.1818": "fish",
    "furniture.1819": "bug", "furniture.1820": "bug", "furniture.1821": "bug",
    "furniture.1822": "shore", "furniture.1823": "shore",
}


async def guide(kind: catching.Kind | None, creature: str | None, language: str, *,
                records: list[dict], reports: GiftReports | None, collection: list[dict]) -> dict:
    """Resolve names and compare saved counts here. Upstream receives whole-table requests only."""
    langs = "eng" if language == "eng" else f"{language},eng"
    furniture, creatures, shops = await asyncio.gather(
        catalogue.fetch("/furniture", langs=langs), catalogue.fetch("/critter", langs=langs), read_shops(language))
    data = creatures.get("data")
    rows = []
    if isinstance(data, list):
        rows = [row for row in data if isinstance(row, dict) and isinstance(row.get("id"), str)
                and row.get("category") in catching.CATEGORY_KIND]
    answer = {"source": catalogue.SOURCE, "reference_url": catalogue.SOURCE + "/furniture",
              "observed_at": furniture.get("observed_at"), "kind": kind, "creature": creature,
              "limits": LIMITS}
    if "retrieval" in furniture:
        answer["retrieval"] = furniture["retrieval"]
    if not creature and not kind:
        answer["pet_note"] = PET_NOTE
    if creature:
        query = catalogue.name_key(creature)
        matches = [row for row in rows if query in {row["id"], row.get("slug"),
                   *catalogue.title_keys(row.get("name"), language)}]
        if len(matches) == 1:
            row = matches[0]
            kind = catching.CATEGORY_KIND[row["category"]]
            marks, _ = catching.player_marks(rows, language, collection, [])
            answer["kind"] = kind
            answer["catch"] = catching._row(row, language, None, row.get("spawn") or [], {}, marks)
            answer["catch_note"] = "A saved discovery records a past catch or finding. Present bag ownership stays unknown."
        elif len(matches) > 1:
            answer["choose_creature"] = [catalogue.item_summary(row, language) for row in matches]
        elif rows:
            answer["creature_note"] = "I couldn’t match that name in the public catch list."
            answer["pet_note"] = PET_NOTE
        else:
            answer["creature_status"] = creatures["status"] if creatures["status"] != "ok" else "source_schema_changed"

    targets = None
    if "catch" in answer:
        targets = {answer["catch"]["id"]}
    elif kind and rows:
        targets = {row["id"] for row in rows if catching.CATEGORY_KIND[row["category"]] == kind}
    if furniture["status"] != "ok" or not isinstance(furniture.get("data"), list) or not furniture["data"]:
        answer["status"] = furniture["status"] if furniture["status"] != "ok" else "source_schema_changed"
        selected = []
    else:
        answer["status"] = "ok"
        selected = [row for row in furniture["data"] if isinstance(row, dict) and isinstance(row.get("id"), str)
                    and catalogue.field_value(row, "leafType") == "furniture:eco-tank"
                    and (not kind or SPECIALTIES.get(row["id"]) in (None, kind))]
    shops_source, listings = shops
    answer["shop_status"] = shops_source["status"]
    offers = shop_offers(listings)
    homes = []
    for row in selected:
        item = decorating.piece(row, language, offers, {})
        homes.append({key: item[key] for key in ("id", "name", "size", "how_to_get", "prices", "craftable")} | {
            "made_for": SPECIALTIES.get(item["id"]), "description": catalogue.localized(row.get("description"), language)})
    if answer["status"] == "ok":
        answer["homes"] = homes
        if not homes:
            answer["home_note"] = "The furniture table returned no matching homes of its published Eco-Tank type."
    craft_ids = {row["id"] for row in homes if row["craftable"]}
    attraction = vignettes.attractions(targets, language, include_details=True)
    if craft_ids:
        attraction, bag = await asyncio.gather(attraction, crafting.find(
            records=records, reports=reports, said_counts=None, item=None, place=None, crafts=1,
            language=language, limit=len(craft_ids), offset=0, item_ids=craft_ids))
        if bag["status"] == "ok":
            designs = {design["item_id"]: design for design in bag["covered"] + bag["to_check"]}
            for home in homes:
                if home["craftable"]:
                    home["recipe"] = designs.get(home["id"], {"status": "no_listed_recipe"})
            answer["bag_note"] = ("Each recipe uses the same dated bag separately. Check whether you have the Inspo Card "
                                  "in game. An unknown count leaves the shortfall open.")
        else:
            answer["crafting_status"] = bag["status"]
    else:
        attraction = await attraction
    answer["vignettes"] = attraction
    return answer
