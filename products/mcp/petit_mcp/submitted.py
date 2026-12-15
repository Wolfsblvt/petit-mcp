"""Fields a player may share from their local Planet Card or home shop."""

from datetime import UTC, datetime
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, Field, PastDatetime, StrictBool, model_validator

from .progress import CATEGORY_NAMES, ReadingSource
from .collection import Name
from .ingredients import PlanetRole as Role
from .market import SaleTravel, crop_quotes, watch_result

Count = Annotated[int, Field(ge=0)]
ShopLabel = Annotated[str, Field(pattern=r"^[a-z0-9][a-z0-9-]{0,63}$")]
RefreshFailure = Literal["not_connected", "browser_extra_required", "browser_unavailable", "profile_in_use",
                         "no_complete_observation", "selected_reading_unavailable", "sign_in_required"]


class ShopItem(BaseModel):
    id: Count | Annotated[str, Field(max_length=100)] | None = None
    name: str | None = Field(default=None, max_length=200)


class CropBid(ShopItem):
    unit_price: Count | None = None


class BoardBid(CropBid):
    visit_code: str | None = Field(default=None, max_length=100)
    stale_period: StrictBool | None = None


class SeedListing(ShopItem):
    visit_code: str | None = Field(default=None, max_length=100)
    stale_period: StrictBool | None = None


class BoardDisplay(BaseModel):
    """Timing and numeric filter metadata for this displayed result set."""

    board_refresh_end_unix: Count | None = None
    filter_item_id: Annotated[str, Field(pattern=r"^[0-9]+$")] | None = None
    reported_page_size: Count | None = None

    def display_facts(self) -> dict:
        return self.model_dump(include=set(BoardDisplay.model_fields), exclude_none=True)


class SubmittedSeedBoard(BoardDisplay):
    """Only the seed listings the player selected, including codes displayed on those listings."""

    label: ShopLabel
    board_observed_at: AwareDatetime
    listings: list[SeedListing] = Field(max_length=1000)

    def shopping_input(self) -> dict:
        return {"observed_at": self.board_observed_at.isoformat(),
                "facts": {**self.display_facts(), "entries": [row.model_dump(exclude_none=True) for row in self.listings]}}


class SubmittedBoard(BoardDisplay):
    """A player's paired home bids and displayed Greenmarket Board, under a private shop label."""

    label: ShopLabel
    home_observed_at: AwareDatetime
    board_observed_at: AwareDatetime
    crop_refresh_end_unix: Count | None = None
    home_bids: list[CropBid] | None = Field(default=None, max_length=1000)
    listings: list[BoardBid] = Field(max_length=1000)

    def sale_inputs(self) -> tuple[dict, dict]:
        """Reconstruct the two views from this single, explicitly paired submission."""
        now = datetime.now(UTC)
        current = (self.home_observed_at <= now and self.board_observed_at <= now and
                   self.crop_refresh_end_unix is not None and now.timestamp() < self.crop_refresh_end_unix)
        shop = {"visit": self.label, "observed_at": self.home_observed_at.isoformat(),
                "crop_period_expired": not current, "facts": {"crop_refresh_end_unix": self.crop_refresh_end_unix,
                "crops": [row.model_dump() for row in self.home_bids] if self.home_bids is not None else None}}
        board = {"visit": self.label, "observed_at": self.board_observed_at.isoformat(),
                 "facts": {**self.display_facts(), "entries": [row.model_dump() for row in self.listings]}}
        return shop, board


class ShopFacts(BaseModel):
    seed_refresh_end_unix: Count | None = None
    goods_refresh_end_unix: Count | None = None
    crops: list[CropBid] | None = Field(default=None, max_length=1000)
    seeds: list[ShopItem] | None = Field(default=None, max_length=1000)
    goods: list[ShopItem] | None = Field(default=None, max_length=1000)
    crop_refresh_end_unix: Count | None = None


def workspace_market_inputs(home_at: datetime | None, home_facts: dict | None, pair: SubmittedBoard | None) -> tuple[dict, dict]:
    """Choose current price evidence without attaching an old visit to a newer standalone shop."""
    now = datetime.now(UTC)
    shop, board = pair.sale_inputs() if pair else ({}, {})
    if home_at is None or (pair and home_at <= pair.home_observed_at):
        return shop, board
    deadline = home_facts.get("crop_refresh_end_unix")
    home = {"observed_at": home_at.isoformat(), "facts": home_facts,
            "crop_period_expired": not (home_at <= now and deadline and now.timestamp() < deadline)}
    return home, {}


def workspace_watch_results(label: str, targets: list[dict], home_at: datetime | None, home_facts: dict | None,
                            pair: SubmittedBoard | None, travel: SaleTravel = SaleTravel()) -> list[dict]:
    """Use the newest home observation. Only its explicitly paired board can supply visiting bids."""
    shop, board = workspace_market_inputs(home_at, home_facts, pair)
    same_visit_time = bool(pair and home_at == pair.home_observed_at)
    results = []
    for target in targets:
        evidence = {"label": label, "source": "player-shared Starmigo market", "observed_at": shop.get("observed_at")}
        if same_visit_time:
            # Separate approvals can carry different data at the same instant. Never splice contradictory prices together.
            alone = crop_quotes({"facts": home_facts}, {}, target["crop"])
            paired = crop_quotes(shop, {}, target["crop"])
            if (home_facts.get("crop_refresh_end_unix") != pair.crop_refresh_end_unix
                    or (alone.get("item_id"), alone.get("home_unit_bid"), alone.get("choices"))
                    != (paired.get("item_id"), paired.get("home_unit_bid"), paired.get("choices"))):
                results.append({**evidence, **target, "status": "needs_bid_confirmation",
                                "reason": "The shared home and paired readings disagree at the same time."})
                continue
        results.append({**evidence, **watch_result(target, shop, board, travel)})
    return results


class SubmittedShop(BaseModel):
    """The player labels this display. Starmigo supplies no associated planet UID."""

    label: ShopLabel
    source: Literal["Starmigo"]
    kind: Literal["shop"]
    observed_at: AwareDatetime
    facts: ShopFacts

    @model_validator(mode="after")
    def require_stock_section(self):
        if self.facts.crops is None and self.facts.seeds is None and self.facts.goods is None:
            raise ValueError("A home shop needs a crop, seed or goods section.")
        return self


class Profile(BaseModel):
    planet: str | None = Field(default=None, max_length=200)
    galaxy: str | None = Field(default=None, max_length=200)
    level: Count | None = None
    tree_level: Count | None = None
    active_days: Count | None = None


class Category(BaseModel):
    type_id: Count | None = None
    type: str | None = Field(default=None, max_length=80)
    collected: Count | None = None
    total: Count | None = None


class Omnidex(BaseModel):
    collected: Count | None = None
    total: Count | None = None
    score: Count | None = None
    categories: list[Category] | None = Field(default=None, max_length=100)


class Facts(BaseModel):
    profile: Profile | None = None
    omnidex: Omnidex | None = None


class SubmittedRoster(BaseModel):
    """Displayed Neighbor names and, when selected, unambiguous Planet Card favor levels."""

    role: Role
    observed_at: Annotated[AwareDatetime, PastDatetime]
    names: list[Name] = Field(max_length=1000)
    unnamed_rows: int = Field(default=0, ge=0, le=2147483647)
    favor_levels: dict[str, Annotated[int, Field(strict=True, ge=0)]] | None = None

    @model_validator(mode="after")
    def match_levels(self):
        if self.favor_levels:
            from collections import Counter
            counts = Counter(name.casefold() for name in self.names)
            for name in self.favor_levels:
                if name not in self.names or counts[name.casefold()] != 1:
                    raise ValueError("Each favor level needs one matching displayed name.")
        return self


class SubmittedCard(BaseModel):
    """Only these game display fields cross from the player's collector to their workspace."""

    role: Role
    source: ReadingSource
    observed_at: AwareDatetime
    facts: Facts

    @model_validator(mode="after")
    def require_facts(self):
        sections = self.facts.model_dump(exclude_none=True)
        if not any(bool(section) for section in sections.values()):
            raise ValueError("An observation needs profile or Omnidex fields.")
        return self

    def projected_facts(self) -> dict:
        facts = self.facts.model_dump(exclude_none=True)
        for row in facts.get("omnidex", {}).get("categories", []):
            if row.get("type_id") in CATEGORY_NAMES:
                row["type"] = CATEGORY_NAMES[row["type_id"]]
        return facts
