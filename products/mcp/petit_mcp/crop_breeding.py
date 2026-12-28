"""Use the player's field report to plan a Dreamcrown or Radiant Crown bed."""

from datetime import UTC, datetime
from itertools import product
from typing import Annotated, Literal
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, StrictInt, StringConstraints, model_validator

from . import catalogue, farming
from .ingredients import BagSource, ItemCount, ObservationTime, PlanetRole, check_observation_time

CropName = Annotated[str, StringConstraints(min_length=1, max_length=100, strip_whitespace=True)]
CrownGrade = Literal["dreamcrown", "radiant_crown"]
Tile = tuple[int, int]
PARENTS = ("plump", "strange")
TUTORIAL = "https://tooltip.gg/petit-planet/tutorials/farming/"
LAYOUT_GUIDE = "https://miracleparade.com/guides/how-to-grow-dreamcrown-crops"


class FieldTile(BaseModel):
    """A plot in the reported field, using one consistent row and column grid."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    row: StrictInt
    column: StrictInt
    state: Literal["empty", "growing", "ripe", "untilled", "unknown"]
    crop: CropName | None = None
    grade: farming.Grade | None = None

    @model_validator(mode="after")
    def plant_matches_state(self):
        if self.state in {"empty", "untilled"} and (self.crop is not None or self.grade is not None):
            raise ValueError("An empty or untilled square cannot also report a plant.")
        return self

    @property
    def position(self) -> Tile:
        return self.row, self.column


class PairStock(BaseModel):
    """Counts for the target crop. An omitted count is still unknown."""

    model_config = ConfigDict(extra="forbid")
    plump: ItemCount | None = None
    strange: ItemCount | None = None


class FieldFacts(BaseModel):
    """One typed or transcribed view of the field and the player's reported stock."""

    model_config = ConfigDict(extra="forbid")
    tiles: Annotated[list[FieldTile], Field(min_length=1)]
    source: BagSource = "player_report"
    farming_skill: Annotated[farming.SkillLevel, Field(strict=True)] | None = None
    watered_this_stage: StrictBool | None = None
    pests_present: StrictBool | None = None
    seeds_on_hand: ItemCount | None = None
    dug_up_plants: PairStock = Field(default_factory=PairStock)
    harvested_produce: PairStock = Field(default_factory=PairStock)

    @model_validator(mode="after")
    def validate_report(self):
        if len({tile.position for tile in self.tiles}) != len(self.tiles):
            raise ValueError("Report a tile only once. Resolve conflicting reports about it first.")
        return self


class FieldReport(FieldFacts):
    observed_at: AwareDatetime | None = None

    @model_validator(mode="after")
    def check_time(self):
        if self.observed_at is not None:
            check_observation_time(self.observed_at)
        return self


class SavedField(FieldFacts):
    source: BagSource
    observed_at: ObservationTime | None = None
    farming_skill: Annotated[farming.SkillLevel, Field(strict=True, le=2**63 - 1)] | None = None

    @model_validator(mode="after")
    def confirm_tiles(self):
        if all(tile.state == "unknown" for tile in self.tiles):
            raise ValueError("Include at least one confirmed tile.")
        if any(not -(2**63) < coordinate < 2**63 - 1 for tile in self.tiles for coordinate in tile.position):
            raise ValueError("Use row and column coordinates the native planner can reopen.")
        return self


class SavedReport(BaseModel):
    """One named layout, with its confirmation and capture time as originally entered."""

    model_config = ConfigDict(extra="forbid")
    report_id: UUID
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1)]
    crop: CropName
    target_grade: CrownGrade
    field: SavedField

    def for_planet(self, planet: PlanetRole) -> "Entry":
        return Entry(uid=planet.uid, server=planet.server, **self.model_dump(exclude_none=True, exclude_unset=True))


class Entry(SavedReport, PlanetRole):
    """The planet-bound representation shared by the journals and player files."""

    def key(self) -> tuple[str, str, str]:
        return self.uid, self.server, str(self.report_id)

    def values(self) -> tuple[str, str, str, str]:
        return (*self.key(), self.model_dump_json(exclude_none=True, exclude_unset=True))

    def replacing(self, previous: SavedReport) -> str:
        if previous.report_id != self.report_id:
            raise ValueError("Keep the field report ID when making a correction.")
        return previous.for_planet(self).values()[-1]


def validate_entries(entries: list[Entry]) -> None:
    if len({entry.key() for entry in entries}) != len(entries):
        raise ValueError("The import contains repeated field report IDs for the same planet.")


def report_list(planet: PlanetRole, rows: list[dict]) -> dict:
    """Keep the planet and exact reusable report objects separate in the tool's answer."""
    return {"planet": planet.model_dump(), "reports": [
        {key: value for key, value in row.items() if key not in {"uid", "server"}} for row in rows
    ]}


def saved_scope(planet: PlanetRole | None, crop: str | None, field: FieldReport | None) -> PlanetRole:
    if planet is None or crop is not None or field is not None:
        raise ValueError("Choose the planet and one saved report ID, or provide a new field and crop.")
    return planet


async def plan_saved(rows: list[dict], target_grade: CrownGrade | None, language: str) -> dict:
    if not rows:
        raise ValueError("No matching Crown bed on this planet. Check the report ID.")
    record = Entry.model_validate(rows[0])
    result = await plan(record.crop, record.field, target_grade or record.target_grade, language)
    action = result["next_step"] if result.get("status") == "check_observation_time" else (
        "Check the current field, stock and crop care in game before acting.")
    return {**result, "saved_report": rows[0], "report_action": action}


async def plan_current(crop: str | None, field: FieldReport | None, target_grade: CrownGrade | None, language: str) -> dict:
    if field is None:
        return await first_steps(crop, target_grade or "dreamcrown", language)
    if crop is None:
        raise ValueError("Name the base crop in this field, or choose an exact saved report ID.")
    return await plan(crop, field, target_grade or "dreamcrown", language)


async def first_steps(crop: str | None, target_grade: CrownGrade, language: str) -> dict:
    """Explain the whole route to a Crown crop before the player has described any plots."""
    care = await farming.plan(crop, target_grade, None, None, None, language)
    parents = [(await farming.plan(None, grade, None, None, None, language))["target"] for grade in PARENTS]
    return {
        "status": "no_field_report", "crop": crop, "target_grade": target_grade,
        "grow_both_parents_first": [{key: parent[key] for key in ("grade", "growing_conditions", "required_skill")}
                                    for parent in parents],
        "then_sow_beside_them": {"example_2x2_bed": [["ripe plump plant", "sow here"], ["sow here", "ripe strange plant"]],
                                 "rule": "Use the same crop for both parents and the seeds. Any arrangement of the pair "
                                         "in one 2×2 square works."},
        "what_to_harvest": "Harvest Regular and Stunted crops when they are ripe. Leave one ripe Plump and one ripe Strange "
                           "plant standing. Picked produce cannot be a parent, but a whole plant can be dug up and moved.",
        "next_step": "Look for ripe Plump and Strange plants of one crop. For exact tiles, describe the plots around them "
                     "or share a field picture, then plan again with field.",
        "care_reference": care,
        "layout_sources": {"in_game_tutorial_transcription": TUTORIAL, "community_layouts": LAYOUT_GUIDE},
        "coverage": "General growing advice. Nothing is known about this field, its ripe plants or its seeds. "
                    "Actual mutation odds and time to harvest are unknown. Check in GreenNote that the grade is unlocked.",
    }


async def plan(crop: str, report: FieldReport | SavedField, target_grade: CrownGrade, language: str) -> dict:
    """Check actual and possible layouts, then bring in the published crop-care reference."""
    observed = report.observed_at
    if isinstance(observed, str):
        observed = datetime.fromisoformat(observed)
    if observed is not None and observed > datetime.now(UTC):
        return {"status": "check_observation_time", "crop": crop, "target_grade": target_grade,
                "observation": {"source": report.source, "observed_at": report.observed_at},
                "next_step": "Check the capture time. This field report is dated after the plan. "
                             "Use a current observation before moving a plant, sowing or harvesting."}
    guide = await farming.plan(crop, target_grade, report.farming_skill, report.watered_this_stage,
                               report.pests_present, language)
    listed_crop = guide.get("crop", {})
    names = {catalogue.name_key(name) for name in (crop, listed_crop.get("name"), listed_crop.get("canonical_name")) if name}
    field = {tile.position: tile for tile in report.tiles}
    target_plants = {tile.position: tile for tile in report.tiles if catalogue.name_key(tile.crop) in names}
    ripe = {position: tile.grade for position, tile in target_plants.items() if tile.state == "ripe"}
    parents = {grade: sorted(position for position, known_grade in ripe.items() if known_grade == grade)
               for grade in PARENTS}
    squares, visible = _squares(field)

    opportunities, check_tiles = _opportunities(field, target_plants, parents, squares, visible)
    planting_tiles = sorted(position for position, opportunity in opportunities.items() if opportunity["action"] == "sow")
    replanting = None if opportunities or check_tiles else _replanting(field, parents, visible, report.dug_up_plants)
    harvests = sorted(position for position, grade in ripe.items() if grade in {"regular", "stunted"})
    crowns = [{"tile": position, "grade": grade} for position, grade in sorted(ripe.items())
              if grade in {"dreamcrown", "radiant_crown"}]
    stock = report.seeds_on_hand
    step = _next_step(opportunities, replanting, check_tiles, parents, report, guide["target"]["skill_status"])
    if replanting is not None:
        replanting["move_after"] = step
    suggested_sow_tiles = planting_tiles if replanting is None else replanting["candidate_sow_tiles"]
    return {
        "crop": crop,
        "target_grade": target_grade,
        "coordinate_order": ["row", "column"],
        "observation": {"source": report.source, "observed_at": report.observed_at,
                        "farming_skill": report.farming_skill, "seeds_on_hand": stock,
                        "dug_up_plants": report.dug_up_plants.model_dump(),
                        "harvested_produce": report.harvested_produce.model_dump()},
        "protect_ripe_parents": parents,
        "candidate_tiles": [{"tile": position, **opportunity} for position, opportunity in sorted(opportunities.items())],
        "check_tiles": check_tiles,
        "seed_budget": {"candidate_spaces": len(suggested_sow_tiles),
                        "covered_by_reported_seeds": min(stock, len(suggested_sow_tiles)) if stock is not None else None},
        "replanting_option": replanting,
        "harvestable_without_using_a_parent": harvests,
        "ripe_crown_crops": crowns,
        "next_step": step,
        "care_reference": guide,
        "layout_sources": {"in_game_tutorial_transcription": TUTORIAL, "community_layouts": LAYOUT_GUIDE},
        "coverage": (
            "The field is the player's report at the stated time. Unreported positions and stages need checking. "
            "The conservative recipe uses one crop type for both ripe parents and the seedling. A shared 2×2 square "
            "shows a possible layout. Actual mutation odds and time to harvest are unknown. "
            "Digging moves a whole plant. Harvested produce goes in the bag and cannot take a parent's place. "
            "Check GreenNote that the grade is unlocked and check the soil after harvesting before sowing. "
            "For a Radiant Crown, use the same bed and check the max skill and nearby plant colors in the care reference."
        ),
    }


def _squares(field: dict[Tile, FieldTile]) -> tuple[list[tuple[Tile, ...]], set[tuple[Tile, ...]]]:
    corners = {(row + dr, column + dc) for row, column in field for dr, dc in product((0, -1), repeat=2)}
    squares = [tuple((row + dr, column + dc) for dr, dc in product((0, 1), repeat=2))
               for row, column in sorted(corners)]
    non_plots = {"unknown", "untilled"}
    visible = {square for square in squares if all(position in field and field[position].state not in non_plots
                                                   for position in square)}
    return squares, visible


def _opportunities(field, target_plants, parents, squares, visible) -> tuple[dict, list[Tile]]:
    plump, strange = map(set, (parents["plump"], parents["strange"]))
    opportunities = {}
    check_tiles = set()
    for square in squares:
        plump_here, strange_here = plump.intersection(square), strange.intersection(square)
        if not plump_here or not strange_here:
            continue
        if square not in visible:
            if not any(position in field and field[position].state == "untilled" for position in square):
                check_tiles.update(position for position in square if position not in field or field[position].state == "unknown")
            continue
        pair = {"plump": min(plump_here), "strange": min(strange_here)}
        for position in square:
            tile = field[position]
            if tile.state == "empty":
                action = "sow"
            elif position not in target_plants:
                continue
            elif tile.state == "growing":
                action = "keep_growing"
            elif tile.state == "ripe" and tile.grade in {"regular", "stunted"}:
                action = "harvest_then_check"
            else:
                continue
            opportunities.setdefault(position, {"action": action, "parents": pair, "square": square})
    return opportunities, sorted(check_tiles)


def _replanting(field, parents, visible, stock: PairStock) -> dict | None:
    """Pick a feasible pair, favoring fewer moves and room to sow around both parents."""
    best = None
    best_key = None
    squares_by_position = {}
    for square in visible:
        for position in square:
            squares_by_position.setdefault(position, []).append(square)
    for square in sorted(visible):
        empty = [position for position in square if field[position].state == "empty"]
        if not empty:
            continue
        placements = {}
        for grade in PARENTS:
            in_square = [(position, None) for position in parents[grade] if position in square]
            if getattr(stock, grade):
                moves = [(position, {"grade": grade, "from": "dug_up", "to": position}) for position in empty]
            else:
                # Leave existing parents in place where possible. If one must move, move the whole plant.
                away = next((position for position in parents[grade] if position not in square), None)
                moves = ([(position, {"grade": grade, "from": "standing", "from_tile": away, "to": position})
                          for position in empty] if away is not None else [])
            placements[grade] = in_square + moves
        for (plump, plump_move), (strange, strange_move) in product(placements["plump"], placements["strange"]):
            moves = [move for move in (plump_move, strange_move) if move is not None]
            if plump == strange or not moves:
                continue
            shared = sorted(bed for bed in squares_by_position[plump] if strange in bed)
            planting = sorted({position for bed in shared for position in bed
                               if position not in (plump, strange) and field[position].state == "empty"})
            if not planting:
                continue
            key = (len(moves), sum(move["from"] == "standing" for move in moves), -len(planting))
            if best_key is None or key < best_key:
                best_key = key
                best = {"square": square, "shared_squares": shared,
                        "place_whole_plants": moves, "candidate_sow_tiles": planting,
                        "sow_after": "Once the grade is unlocked and both parents stand ripe, sow in the confirmed spaces your seeds cover."}
    return best


def _next_step(opportunities, replanting, check_tiles, parents, report, skill_status) -> str:
    if skill_status == "higher_level_needed":
        return "Keep the parent plants and check the required Farming Skill in GreenNote before aiming for this grade."
    if skill_status == "unknown":
        return "Check the Farming Skill and that this grade is unlocked in GreenNote. Keep the ripe parents standing."
    if opportunities:
        actions = {row["action"] for row in opportunities.values()}
        if actions == {"keep_growing"}:
            return "Leave the two ripe parents in place and care for the growing candidates."
        if "sow" not in actions:
            return "Harvest an ordinary crop if you want its produce. Check whether it leaves an empty tilled plot before sowing."
        if report.seeds_on_hand == 0:
            return "Keep the parents standing and get more of this crop's seeds before sowing."
        if report.seeds_on_hand is None:
            return "Check how many seeds you have, then use the reported empty candidate tiles. Leave the parents standing."
        return "Sow the empty candidate tiles up to your seed count. Keep the ripe parents and the growing candidates."
    if check_tiles:
        return "Check the marked tiles near the existing pair before moving either parent."
    if replanting:
        if report.seeds_on_hand is None:
            return "Check how many seeds you have before moving either parent."
        if report.seeds_on_hand == 0:
            return "Get more seeds for this crop before moving either parent."
        return "Prepare the suggested bed with whole plants. Check that both are ripe before sowing."
    missing = [grade for grade in PARENTS if not parents[grade] and not getattr(report.dug_up_plants, grade)]
    if missing:
        return "Check for whole " + " and ".join(missing) + " plants. Grow Plump crops beside the same crop and Strange crops among different crops."
    return "Find an open 2×2 bed with room for both ripe parents and at least one seedling. Keep or move whole plants."
