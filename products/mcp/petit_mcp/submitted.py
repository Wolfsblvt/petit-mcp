"""Fields a player may share from their companion's local Planet Card observation."""

from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, Field, model_validator

from .progress import CATEGORY_NAMES

Count = Annotated[int, Field(ge=0)]
RoleId = Annotated[str, Field(pattern=r"^[0-9]{1,24}$")]
Region = Annotated[str, Field(pattern=r"^[A-Za-z0-9_-]{1,80}$")]


class Role(BaseModel):
    uid: RoleId
    server: Region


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
