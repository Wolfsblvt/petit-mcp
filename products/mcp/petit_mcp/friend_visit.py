"""A visit between two players: what to set out or bring, what the guest can do, and the community's reported limits."""

import re
from collections import Counter
from datetime import UTC, datetime
from typing import Literal

from . import catalogue, catching, dough, galaxy, ingredient_groups, neighbors, spare, starting
from .ingredients import PlanetRole
from .visits import GiftReports

TITLE = "Get ready for a friend's visit"
DESCRIPTION = (
    "My friend is coming over to my planet, can you help me get it ready? I'm visiting a friend, what should I bring? "
    "Can I give my friend this specific item, is the Friendship Surprise Box random, or what if their Gift Table is missing? "
    "Can we visit each other from different servers? Answer from same_server. "
    "Use hosting when they come here and visiting when the player goes there. Call it right away, without asking who the "
    "friend is. Pass language, counts said in chat, and conditions the player knows. planet_hour=now is the current hour on the planet's game server, "
    "or on game_server when no planet is known. Galaxy is where the visit happens, so name the friend's when visiting. "
    "It checks the bag for a gift, spare things and flowers, keeps what plans need, and names one catching stop to share. "
    "For hosting, show has the player's own places and memories. Give a short plan and do not repeat every step. "
    "Limits are community reports, and unknown ones say so. Nothing about the friend is saved or sent."
)
SERVER_GUIDE = "https://miracleparade.com/guides/things-you-cannot-undo"
GUIDES = ["https://miracleparade.com/guides/trading-and-gifting", "https://miracleparade.com/guides/best-friends",
          SERVER_GUIDE,
          "https://gamenavi.net/petit-planet/guides/friendship-surprise-box/",
          "https://petitplanet-guide.com/friend-gifts/", "https://gamewith.jp/petitplanet/588147"]
SAME_SERVER = ("Both players need the same server, such as America or Europe. Player reports say it decides who you can play with, "
               "and it cannot be changed later.")
# A question about playing together from two servers. "Server" is the same word in most of the catalogue's languages.
ACROSS_SERVERS = re.compile(r"\bcross[- ]?(server|region)|\bservers?\b|\bservidor|\bserveur|\bсервер|サーバー|서버|伺服器|服务器")
TOGETHER = re.compile(r"cross|friend|visit|together|multiplayer|co-?op|different|other|transfer|change|switch|freund|besuch|zusammen|wechsel"
                      r"|amig|visita|ami\b|друз|フレンド|친구|好友")
Part = Literal["hosting", "visiting"]
LISTED = 5
SHOW = 3
# The guide gives these amounts for one Friendship Surprise Box, which has no catalogue entry of its own.
BOX = {"forage.50000": ("Wildgrass", 5), "forage.30050": ("Broken Seashell", 2)}

HOSTING = [
    {"do": "Finish building first.", "why": "Opening Planetmaker ends a multiplayer session."},
    {"do": "Share your Star Code, or open your planet for a set time in Multiplayer Settings.",
     "why": "Star Code visits do not count toward the visiting limit."},
    {"do": "Put spare things on a Trading Rack at your own price.",
     "why": "Each visitor gets 3 purchases a day. A slot takes one kind of item a day.", "uses": "offer"},
    {"do": "Leave a gift on the Welcome Gift Stand and check who may claim it in Station Management.",
     "why": "A visitor can claim once a day per planet."},
    {"do": "The Gift Table at your Planet Station is where visitors leave Friendship Surprise Boxes for you.",
     "why": "The box contents are random. The Welcome Gift Stand is where you leave chosen items for guests."},
    {"do": "Let them shop at your Glenn's Goods.",
     "why": "They can buy 5 limited items a day on friends' planets. It takes nothing from your own stock."},
    {"do": "Let your guest water your flowers; this may help new colors grow."},
    {"do": "Agree what they may gather and where before giving permission to use tools."},
]
VISITING = [
    {"do": "Enter their Star Code in Multiplayer Settings.", "why": "Star Code visits do not count toward the visiting limit."},
    {"do": "Put a Friendship Surprise Box on the Gift Table at their Planet Station, or give it in person.",
     "why": "There is a daily limit. The number is not known.", "uses": "gift"},
    {"do": "For a specific gift, a flower is a supported direct gift when you are together. Use another held item only if the game offers that item in the give interaction.",
     "why": "Neighbor gift wrap is for in-game Neighbors, not a way to pack a chosen item into a Friendship Surprise Box. The box has random contents; you cannot choose them or pack your furniture or clothes into it."},
    {"do": "If their Gift Table is missing, ask the host to check Memo. Their Planet Station needs to be built through For a Brand-New Planet Station; the Gift Table appears after the station is rebuilt.",
     "why": "Until the table is available, you can still give a flower in person."},
    {"do": "The Welcome Gift Stand is on your planet for your own guests. It is separate from the Gift Table where a visitor leaves a Friendship Surprise Box for the host."},
    {"do": "Water your host’s flowers; this may help new colors grow."},
    {"do": "Any flower you own can be a gift from your Backpack.", "why": "No limit is known.", "uses": "flowers"},
    {"do": "Look at their Trading Rack.", "why": "3 purchases a day. Several of one item count as one, so buy them together."},
    {"do": "Look at their Glenn's Goods.", "why": "Their picks differ from yours. 5 limited items a day on friends' planets."},
    {"do": "Sell crops at their Greenmarket if they have one.",
     "why": "Prices and demand differ. There is a daily limit. The number is not known.", "uses": "offer"},
    {"do": "Agree what you may gather and where before using tools."},
]

HOSTING_DE = [
    {"do": "Baue zuerst fertig.", "why": "Wenn du den Planetengestalter öffnest, endet die Mehrspieler-Sitzung."},
    {"do": "Teile deinen Sternencode oder öffne deinen Planeten für eine bestimmte Zeit in den Mehrspieler-Einstellungen.",
     "why": "Besuche mit Sternencode zählen nicht zum Besuchslimit."},
    {"do": "Biete übrige Dinge am Handelsregal zu deinem Preis an.",
     "why": "Jeder Besuch kann täglich dreimal kaufen. Ein Fach nimmt pro Tag eine Art von Gegenstand auf.", "uses": "offer"},
    {"do": "Lege ein Geschenk auf den Willkommensgeschenk-Ständer und prüfe in der Stationsverwaltung, wer es nehmen darf.",
     "why": "Pro Planet ist täglich eine Abholung möglich."},
    {"do": "Am Geschenketisch deiner Planetenstation legen Besucher Freundschafts-Überraschungspakete für dich ab.",
     "why": "Der Inhalt ist zufällig. Auf den Willkommensgeschenk-Ständer legst du ausgewählte Dinge für deine Gäste."},
    {"do": "Lass den Besuch in deinem Glenn’s Goods einkaufen.",
     "why": "Auf fremden Planeten sind täglich fünf limitierte Käufe möglich. Dein eigener Vorrat bleibt unberührt."},
    {"do": "Dein Besuch kann deine Blumen gießen; das kann neue Farben begünstigen."},
    {"do": "Vereinbart vor der Werkzeugfreigabe, was und wo gesammelt werden darf."},
]
VISITING_DE = [
    {"do": "Gib den Sternencode in den Mehrspieler-Einstellungen ein.",
     "why": "Besuche mit Sternencode zählen nicht zum Besuchslimit."},
    {"do": "Lege eine Freundschafts-Überraschungsbox auf den Geschenktisch an der Planetenstation oder überreiche sie persönlich.",
     "why": "Es gibt ein Tageslimit, dessen Höhe unbekannt ist.", "uses": "gift"},
    {"do": "Ein bestimmtes Geschenk kannst du direkt überreichen, wenn das Spiel diese Blume oder diesen Gegenstand in der Übergabe-Interaktion anbietet.",
     "why": "Geschenkpapier für Nachbarn im Spiel ist keine Möglichkeit, einen ausgewählten Gegenstand in ein Freundschafts-Überraschungspaket zu packen. Dessen Inhalt ist zufällig; eigene Möbel oder Kleidung kannst du nicht hineinpacken."},
    {"do": "Fehlt der Geschenketisch, bitte den Gastgeber, im Memo nachzusehen. Die Planetenstation muss über „Für eine brandneue Planetenstation“ gebaut werden; der Tisch erscheint nach dem Wiederaufbau.",
     "why": "Bis dahin kannst du eine Blume persönlich überreichen."},
    {"do": "Der Willkommensgeschenk-Ständer steht auf deinem Planeten für deine Gäste. Er ist getrennt vom Geschenketisch, an dem Besucher ein Freundschafts-Überraschungspaket für den Gastgeber ablegen."},
    {"do": "Gieße die Blumen deines Gastgebers; das kann neue Farben begünstigen."},
    {"do": "Jede eigene Blume aus deinem Rucksack kann ein Geschenk sein.", "why": "Das Limit ist unbekannt.", "uses": "flowers"},
    {"do": "Sieh dir das Handelsregal an.",
     "why": "Drei Käufe pro Tag. Mehrere Exemplare derselben Sache zählen als ein Kauf; nimm sie zusammen."},
    {"do": "Sieh dir Glenn’s Goods dort an.",
     "why": "Die Auswahl ist anders. Auf fremden Planeten sind täglich fünf limitierte Käufe möglich."},
    {"do": "Verkaufe Ernte auf dem Obst- und Gemüsemarkt, falls dein Gastgeber einen hat.",
     "why": "Preise und Nachfrage unterscheiden sich. Es gibt ein Tageslimit, dessen Höhe unbekannt ist.", "uses": "offer"},
    {"do": "Vereinbart vor dem Einsatz von Werkzeugen, was und wo gesammelt werden darf."},
]


def server_asked_about(query: str) -> dict:
    """The passage search misses the page that answers this, so a question about two servers also gets the fact."""
    said = query.casefold()
    return {"same_server": {"answer": SAME_SERVER, "url": SERVER_GUIDE}} if ACROSS_SERVERS.search(said) and TOGETHER.search(said) else {}


def gift_box(items: dict, bag: spare.Allocation | None, language: str) -> dict:
    """Count only uncommitted materials. A stack nobody counted is not a missing one."""
    lines, boxes = [], []
    for key, (english, needed) in BOX.items():
        have = bag.spare.get(key) if bag else None
        name = catalogue.localized(items.get(key, {}).get("name"), language) or english
        lines.append({"item_id": key, "name": name, "needed": needed, "spare": have,
                      **({"recount": True} if bag and key in bag.recount else {})})
        boxes.append(None if have is None else have // needed)
    status = ("short" if 0 in boxes else "check_counts" if None in boxes else "materials_ready")
    return {"name": "Friendship Surprise Box", "status": status, "materials": lines,
            **({"boxes": min(boxes)} if status == "materials_ready" else {}),
            "check": "Learn its Inspo Card first, then craft it at the DIY Bench. Whether the player knows it is not recorded."}


def _harvest(item: dict) -> bool:
    """Most harvested crops sit in the forage table, next to things picked up in the wild."""
    return item["kind"] == "crop" or any(ingredient_groups.recipe_fact(item, fact) for fact in ("Crop", "Grown from"))


def stock(records: list, bag: spare.Allocation, items: dict, language: str) -> tuple[list, list]:
    """Everything here is left after open plans and wanted finds. Flowers are gifts, so they stay off the rack list."""
    offer, flowers = [], []
    for row in records:
        key = row["item_id"]
        item = items.get(key)
        if not item or not bag.spare.get(key) or item["kind"] not in ("crop", "forage", "critter"):
            continue
        line = {"item_id": key, "name": catalogue.localized(item.get("name"), language) or key, "spare": bag.spare[key],
                "observed_at": row["observed_at"], "source": row.get("source")}
        if ingredient_groups.recipe_fact(item, "Type") == "Flower":
            flowers.append(line)
        elif key not in BOX:
            offer.append({**line, "kind": "crop" if _harvest(item) else item["kind"],
                          "normal_dough": starting.normal_unit_price(item)})
    offer.sort(key=lambda row: (-(row["normal_dough"] or 0), row["item_id"]))
    flowers.sort(key=lambda row: (-row["spare"], row["item_id"]))
    return offer, flowers


def catch_together(items: dict, asked: dict, language: str, collection: list | None, donations: list | None,
                   home: galaxy.Home) -> dict | None:
    creatures = [item for item in items.values() if item["kind"] == "critter"]
    if not creatures:
        return None
    found = catching.from_table(creatures, {}, asked, language, limit=LISTED, same_spot=True,
                                collection=collection, donations=donations, home=home)
    if not found["spots"]:
        return None
    keep = ("habitat", "regions", "season", "weather", "first_hour", "last_hour", "needed_count", "unknown_count",
            "needed", "unknown", "leaving_when_changed")
    spot = {key: value for key, value in found["spots"][0].items() if key in keep}
    return {**spot, "galaxy_basis": home.note(), "note": "Game clock hours, not odds. The friend's own needs are unknown. Ask for permission to use tools."}


async def plan(part: Part, planet: PlanetRole | None, records: list, goals: list, states: dict, gifts: GiftReports,
               collection: list | None, donations: list | None, show: list, *, language: str, said_counts,
               keep: dict | None, season: str | None, planet_hour: int | None, weather: str | None,
               home: galaxy.Home) -> dict:
    """Read only fixed public tables. The bag, plans, marks and memories stay on this host."""
    now = datetime.now(UTC)
    records, uncertain, said = await spare.chat_counts(records, said_counts, language, now)
    season, basis = await catching.resolve_season(season)
    asked = {"kind": None, "habitat": None, "season": season, "planet_hour": planet_hour, "weather": weather, "region": home.region}
    kinds = ("furniture", "clothing", "recipe", "forage", "item", "crop", "critter") if records else ("critter", "forage")
    items, sources = await neighbors.public_gift_corpus(language, kinds=kinds)
    hosting = part == "hosting"
    steps = HOSTING if hosting else VISITING
    same_server = SAME_SERVER
    if language.startswith("de"):
        steps = HOSTING_DE if hosting else VISITING_DE
        same_server = "Beide brauchen denselben Server, zum Beispiel America oder Europe. Laut Spielerberichten entscheidet er, mit wem du spielen kannst, und lässt sich später nicht ändern."
    answer = {"status": "ok", "part": part, "role": planet.model_dump() if planet else None, "season_basis": basis,
              "same_server": same_server, "steps": steps, "sources": GUIDES,
              "limits": "Reported by Miracle Parade's community guides. Check them in game."}
    if unavailable := [source["kind"] for source in sources if source["status"] != "ok"]:
        answer["incomplete"] = f"These public tables did not load: {', '.join(unavailable)}. Missing is not zero. Try again in a moment."
    if said:
        answer["said_counts"] = {"saved": False, "status": said["status"], "unresolved": said.get("unresolved", [])}
    if hosting:
        answer["show"] = show[:SHOW]
        if not show:
            answer["ask"] = "Which corner of your planet do you like most? Show that one first."
    bag = None
    if records:
        creatures = [item for item in items.values() if item["kind"] == "critter"]
        marks, _ = catching.player_marks(creatures, language, collection or [], donations or [])
        wanted = {key for key, evidence in marks.items() if dough.collection_needs(evidence)}
        reserve = Counter(keep or {})
        reserve.update({row["item_id"]: 1 for row in records if row["item_id"] in wanted})
        bag = spare.allocate(planet, records, goals, states, gifts, language, reserve, items, uncertain, now)
        offer, flowers = stock(records, bag, items, language)

        def name(key: str) -> str:
            return catalogue.localized(items.get(key, {}).get("name"), language) or key

        # A visitor cannot fill the host's rack, but can sell crops at the host's market.
        offer = offer if hosting else [row for row in offer if row["kind"] == "crop"]
        answer.update(offer=offer[:LISTED], flowers=flowers[:LISTED], more_spare=max(0, len(offer) - LISTED),
                      kept_for_plans=[{"item_id": key, "name": name(key), "quantity": sum(reason["quantity"] for reason in reasons)}
                                      for key, reasons in bag.reasons.items() if reasons][:LISTED],
                      check_plans=(bag.unchecked + bag.gaps)[:LISTED], recount=sorted(map(name, bag.recount))[:LISTED],
                      future_counts=[name(row["item_id"]) for row in bag.future][:LISTED])
    else:
        answer["bag"] = "No counts are known. The player can name a few spare stacks or flowers in chat."
    answer["gift"] = gift_box(items, bag, language)
    if spot := catch_together(items, asked, language, collection, donations, home):
        if not hosting and not home.name:
            spot["galaxy_basis"] = "The friend's galaxy is unknown. Ask which one before choosing this stop."
        answer["catch_together"] = spot
    answer["afterwards"] = "On request, keep the visit with remember_journal_page or make a card with make_journal_postcard."
    return answer
