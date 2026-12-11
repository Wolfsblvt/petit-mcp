"""Fields a player may share from their local Planet Card or home shop."""

from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, Field, model_validator

from .progress import CATEGORY_NAMES
from .ingredients import PlanetUid, Region

Count = Annotated[int, Field(ge=0)]
ShopLabel = Annotated[str, Field(pattern=r"^[a-z0-9][a-z0-9-]{0,63}$")]
RefreshFailure = Literal["not_connected", "browser_extra_required", "browser_unavailable",
                         "no_complete_observation", "selected_reading_unavailable"]


class Role(BaseModel):
    uid: PlanetUid
    server: Region


class ShopItem(BaseModel):
    id: Count | Annotated[str, Field(max_length=100)] | None = None
    name: str | None = Field(default=None, max_length=200)


class CropBid(ShopItem):
    unit_price: Count | None = None


class ShopFacts(BaseModel):
    crops: list[CropBid] | None = Field(default=None, max_length=1000)
    seeds: list[ShopItem] | None = Field(default=None, max_length=1000)
    goods: list[ShopItem] | None = Field(default=None, max_length=1000)
    crop_refresh_end_unix: Count | None = None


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


class SubmittedCard(BaseModel):
    """Only these game display fields cross from the player's collector to their workspace."""

    role: Role
    source: Literal["HoYoLAB Planet Card", "HoYoLAB Battle Chronicle"]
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
