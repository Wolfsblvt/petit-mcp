"""The reviewed deletion of one saved planet in either companion journal."""

from dataclasses import dataclass
from hashlib import sha256
import json
from typing import Annotated

from pydantic import Field

from .ingredients import PlanetRole

Revision = Annotated[str, Field(pattern=r"^[a-f0-9]{64}$")]
PREVIEW_TOOL = (
    "Preview Delete this planet for one exact UID and server. Use this for 'forget my planet'. "
    "Keep journal pages and their pictures unless the player specifically asks to delete them too. "
    "Tell the player the planet, what will go and what will stay, with the counts and any notes about page markers and copies. "
    "Ask for a clear yes only when the status is review_required. If it is write_access_required, explain how to "
    "reconnect before asking for confirmation. A request to forget the planet starts the preview."
)
DELETE_TOOL = (
    "Permanently delete the saved planet only after showing preview_forget_planet and receiving the player's "
    "clear yes to that exact planet and choice of journal pages. Pass the same UID, server, delete_pages "
    "and reviewed_revision, and set confirmed=true only after that yes. There is no undo. "
    "If the data changed, show a fresh preview and ask again. Relay the outcome, any notes about page markers and copies, "
    "and how readings can return."
)
COPIES = ("Files, books and postcards you already saved, backups, the phone journal, and copies already shared "
          "with other services or conversations stay where they are.")
WAITING_COPIES = ("The companion withdraws waiting books, postcards and links that contain a page it deletes, "
                  "including books made from several journals.")
PAGE_MARKERS = "Page take-back markers"
MARKER_NOTE = ("Small markers keep only the page ID and its journal, with no words or pictures. Retrying an old save cannot "
               "bring back a page you took back or kept just for you.")
PRIVATE_READINGS = ("A new refresh from a connected HoYoLAB account or collector, an import, or a backup restore "
                    "can bring readings back. A signed-in game account can still show the live planet. "
                    "Stop its collector and sign out of HoYoLAB to prevent new automatic readings.")
HOSTED_READINGS = ("A new collector upload, import, or backup restore can bring readings back. "
                   "To stop collector uploads, stop the collector or clear its sign-in and sharing permissions "
                   "for this service on the collector device.")

PLANET_RECORDS = {
    "told_planets": "Saved planet names and galaxies",
    "screenshot_stacks": "Screenshot sources for bag counts",
    "ingredient_counts": "Bag counts",
    "dough_history": "Dough history readings",
    "bag_changes": "Bag change receipts and undo copies",
    "omnidex_counts": "Reported Omnidex counts",
    "collection_entries": "Collection entries and clues",
    "deleted_collection_entries": "Collection entry undo copies",
    "recipe_book_entries": "Recipe book marks",
    "cooking_reports": "Cooking level and progress reports",
    "museum_donations": "Omni-Gallery donation marks",
    "neighbor_visits": "Neighbor visits and gifts with a time",
    "neighbor_gift_days": "Neighbor gifts recorded by day",
    "neighbor_reports": "Neighbor chats, requests, bonds and Snowfall reports",
    "crop_field_reports": "Crop and field reports",
}

# Deleting a goal removes these details via the journal's existing triggers.
PRIVATE_GOAL_DETAILS = ("goal_pauses", "goal_notes", "goal_bookmarks", "goal_crafts", "goal_setups",
                        "goal_looks", "goal_finished", "goal_stories")


@dataclass(frozen=True)
class Rows:
    """A fixed SQL selection used for both review and deletion."""

    table: str
    where: str
    args: tuple
    label: str | None
    remove: bool = True
    cascades: bool = False
    columns: str = "*"

    @property
    def select(self) -> str:
        return f"SELECT {self.columns} FROM {self.table} WHERE {self.where}"

    @property
    def delete(self) -> str:
        return f"DELETE FROM {self.table} WHERE {self.where}"


def selections(planet: PlanetRole, delete_pages: bool, owner: tuple[str, str] | None = None) -> list[Rows]:
    """Use the verified workspace on PostgreSQL and the selected local journal on SQLite."""
    hosted = owner is not None
    mark = "%s" if hosted else "?"
    prefix = "petit_" if hosted else ""
    owner_where = "issuer=%s AND player=%s AND " if hosted else ""
    owner_args = owner or ()
    role = f"uid={mark} AND server={mark}"
    role_args = (planet.uid, planet.server)
    scope = f"scope={mark}"
    scope_args = (f"{planet.server}/{planet.uid}",)
    if hosted:
        saved_goal = "setup->'planet'->>'uid'=%s AND setup->'planet'->>'server'=%s"
        undo_goal = "snapshot->'setup'->'planet'->>'uid'=%s AND snapshot->'setup'->'planet'->>'server'=%s"
    else:
        goal = "json_extract(setup,'$.planet.uid')=? AND json_extract(setup,'$.planet.server')=?"
        undo_goal = ("json_extract(snapshot,'$.setup') IS NOT NULL AND "
                     "json_extract(json_extract(snapshot,'$.setup'),'$.planet.uid')=? AND "
                     "json_extract(json_extract(snapshot,'$.setup'),'$.planet.server')=?")
        saved_goal = f"id IN (SELECT id FROM goal_setups WHERE {goal})"

    rows = []

    def add(table, where, args, label, **options):
        rows.append(Rows(prefix + table, owner_where + f"({where})", (*owner_args, *args), label, **options))

    if hosted:
        add("submitted_cards", role, role_args, "Shared Planet Card and Battle Chronicle readings")
        add("neighbor_rosters", role, role_args, "Shared Neighbor rosters")
    else:
        add("observations", role, role_args, "Saved Planet Card and Battle Chronicle readings and rosters")
    for table, label in PLANET_RECORDS.items():
        if table != "screenshot_stacks" or not hosted:
            add(table, role, role_args, label)
    add("saved_task_boards", role if hosted else scope, role_args if hosted else scope_args, "Saved task boards")

    # Read linked details before deletion. Leave links from a general or other planet's goal
    # unless their page is being deleted. In that case the goal itself stays.
    for links, table, condition in (
        ("goal_pages", f"{prefix}goals", saved_goal),
        ("deleted_goal_pages", f"{prefix}deleted_goals", undo_goal),
    ):
        scoped_goal = f"goal_id IN (SELECT id FROM {table} WHERE {owner_where}({condition}))"
        link_where = f"{scoped_goal} OR {scope}" if delete_pages else scoped_goal
        link_args = (*owner_args, *role_args, *scope_args) if delete_pages else (*owner_args, *role_args)
        add(links, link_where, link_args, "Goal links to journal pages", cascades=True)
    if not hosted:
        for table in PRIVATE_GOAL_DETAILS:
            add(table, saved_goal, role_args, None, cascades=True)
    add("goals", saved_goal, role_args, "Goals for this planet")
    add("deleted_goals", undo_goal, role_args, "Goal undo copies")

    visibility = "recall" if hosted else "recall=1"
    image = "entry_id" if hosted else "id"
    # Read the saved picture digests, not the original bytes. The paired digests describe the originals.
    page_columns = f"scope,{image} AS entry_id,request_hash,recorded_at,image_sha256,corrected_at,recall,undo_id"
    add("journal_pages", f"{scope} AND {visibility}", scope_args, "Journal pages you let the assistant recall",
        remove=delete_pages, columns=page_columns)
    add("journal_pages", f"{scope} AND NOT ({visibility})", scope_args, "Journal pages kept just for you",
        remove=delete_pages, columns=page_columns)
    add("journal_pages", f"{scope} AND image IS NOT NULL", scope_args, "Original pictures on journal pages",
        remove=delete_pages, cascades=True, columns=f"{image},image_sha256")
    add("journal_page_pictures", scope, scope_args, "Additional journal pictures",
        remove=delete_pages, cascades=True, columns="entry_id,position,image_sha256")
    add("journal_taken_back", scope, scope_args, None, remove=False, columns=f"{image} AS entry_id")
    return rows


def retained_selections(owner: tuple[str, str] | None = None) -> list[Rows]:
    """Count general records that stay. Leave other planets outside the inspection."""
    market_label = "Shop, price and watch records"
    if owner is not None:
        counts = {"play_preferences": "General play preferences",
                  **dict.fromkeys(("home_shops", "crop_boards", "seed_boards", "crop_watches"), market_label)}
        where = "issuer=%s AND player=%s"
        return [
            *(Rows(f"petit_{table}", where, owner, label, columns="count(*) AS total") for table, label in counts.items()),
            Rows("petit_goals", where + " AND setup IS NULL", owner, "General goals", columns="count(*) AS total"),
            Rows("petit_saved_task_boards", where + " AND uid='' AND server=''", owner, "Personal task boards",
                 columns="count(*) AS total"),
            Rows("petit_journal_pages", where + " AND scope='personal'", owner, "Personal journal pages",
                 columns="count(*) AS total"),
        ]
    counts = {
        "play_preferences": "General play preferences", "web_check_in": "Web check-in status",
        "collector_refresh": "Source-wide refresh receipts", "imported_refresh": "Source-wide refresh receipts",
        **dict.fromkeys(("market_imports", "home_price_history", "home_stock_history", "crop_watches", "watch_deliveries"),
                        market_label),
    }
    return [
        *(Rows(table, "1=1", (), label, columns="count(*) AS total") for table, label in counts.items()),
        Rows("goals", "id NOT IN (SELECT id FROM goal_setups)", (), "General goals", columns="count(*) AS total"),
        Rows("saved_task_boards", "scope='personal'", (), "Personal task boards", columns="count(*) AS total"),
        Rows("journal_pages", "scope='personal'", (), "Personal journal pages", columns="count(*) AS total"),
    ]


class Review:
    """Build the receipt and bind confirmation to the reviewed record contents without returning them."""

    def __init__(self, planet: PlanetRole, delete_pages: bool, workspace: str, *, hosted: bool):
        self.planet = planet
        self.delete_pages = delete_pages
        self.workspace = workspace[:12] if hosted else None
        self.planet_name = None
        self.digest = sha256(json.dumps(["delete-saved-planet", workspace, planet.model_dump(), delete_pages]).encode())
        self.remove = {}
        self.keep = {}
        self.page_markers: set[str] = set()
        self.deleted_pages: list[tuple[str, str]] = []
        self.readings = HOSTED_READINGS if hosted else PRIVATE_READINGS

    def record(self, selection: Rows, rows):
        rows = [dict(row) for row in rows]
        if selection.table in ("told_planets", "petit_told_planets") and rows:
            self.planet_name = rows[0]["name"]
        if selection.table in ("journal_taken_back", "petit_journal_taken_back"):
            self.page_markers.update(row["entry_id"] for row in rows)
        if selection.table in ("journal_pages", "petit_journal_pages") and selection.remove and not selection.cascades:
            self.deleted_pages.extend((row["scope"], row["entry_id"]) for row in rows)
            self.page_markers.update(row["entry_id"] for row in rows if not row["recall"])
        if selection.label:
            counts = self.remove if selection.remove else self.keep
            counts[selection.label] = counts.get(selection.label, 0) + len(rows)
        # Only the affected records and retained pages are part of the confirmation.
        items = [json.dumps(row, sort_keys=True, default=str) for row in rows]
        self.digest.update(json.dumps([selection.table, selection.where, sorted(items)]).encode())

    def retain(self, selection: Rows, count: int):
        self.keep[selection.label] = self.keep.get(selection.label, 0) + count

    def receipt(self, status: str) -> dict:
        pages = self.keep.get("Journal pages you let the assistant recall", 0)
        action = ("Show these counts and ask the player to confirm Delete this planet. There is no undo."
                  if status == "review_required" else
                  "The saved planet is gone from the planet list except through the journal pages you kept."
                  if pages else "The planet is gone from the saved planet list.")
        planet = self.planet.model_dump()
        if self.planet_name:
            planet["name"] = self.planet_name
        context = {"workspace": self.workspace} if self.workspace else {}
        copies = f"{WAITING_COPIES} {COPIES}" if self.delete_pages else COPIES
        return {"status": status, "planet": planet, "delete_pages": self.delete_pages, **context,
                **({"reviewed_revision": self.digest.hexdigest()} if status == "review_required" else {}),
                "will_delete" if status == "review_required" else "deleted": self.remove,
                "stays": {**self.keep, PAGE_MARKERS: len(self.page_markers)},
                **({"page_marker_note": MARKER_NOTE} if self.page_markers else {}),
                "other_saved_data": "Other planets and your personal journal pages stay.",
                "other_copies": copies, "new_readings": self.readings, "message": action}

    def matches(self, revision: str) -> bool:
        return revision == self.digest.hexdigest()


CHANGED = {"status": "planet_data_changed", "message": "Nothing was deleted. Review Delete this planet again before confirming."}
NEEDS_YES = {"status": "confirmation_required", "message": "Nothing was deleted. The player must say yes to the preview first."}
