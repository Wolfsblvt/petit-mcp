"""Home preference, independent of the game server and of access to an islet."""

from dataclasses import dataclass
import re
from typing import Literal

from . import catalogue

Galaxy = Literal["Hexia", "Taffeh"]
REGIONS = {"Hexia": "hexia", "Taffeh": "tafa"}
# Miracle Parade /datasets/galaxy-comparison, planet-choice column labels.
# Keep the published spellings locally so even an offline reading needs no lookup.
NAMES = {
    "Hexia": ("Hexia", "Хэся", "เหอเซี่ย", "ヘシャ", "헤샤", "禾夏"),
    "Taffeh": ("Taffeh", "Тафис", "ทัฟเฟ่", "タファ", "타파", "塔法"),
}
UNKNOWN = "Tell me your galaxy to narrow this to your planet."
TRAVEL = "Visit friends’ planets or look in the Starsea."


@dataclass(frozen=True)
class Home:
    name: str | None = None
    source: str | None = None

    @property
    def region(self) -> str | None:
        return REGIONS.get(self.name)

    @property
    def other(self) -> str | None:
        return next((name for name in REGIONS if self.name and name != self.name), None)

    def note(self) -> str:
        return f"{self.name} · {self.source}" if self.name else UNKNOWN

    def elsewhere(self, names: list[str]) -> str:
        sample = ", ".join(sorted(names)[:5])
        extra = f" and {len(names) - 5} more" if len(names) > 5 else ""
        return f"Only in {self.other} among the two galaxies: {sample}{extra}. {TRAVEL}"


def resolve(asked: str | None, saved: str | None = None, reading: dict | None = None) -> Home:
    """Only the newest reading counts, even when it omits the name."""
    if asked:
        return Home(asked, "this question")
    if saved in REGIONS:
        return Home(saved, "saved from you")
    profile = ((reading or {}).get("facts") or {}).get("profile") or {}
    if not isinstance(profile, dict):
        return Home()
    label = profile.get("galaxy")
    for name, spellings in NAMES.items():
        if label in spellings:
            return Home(name, "latest reading · " + reading["observed_at"])
    return Home()


def for_region(region: str | None, home: Home) -> Home:
    """An explicit region also overrides a saved preference. Islets have their own lists."""
    if region:
        return Home(next((name for name, key in REGIONS.items() if key == region), None), "this question")
    return home


def tree_names(clue: str) -> list[str]:
    return [catalogue.name_key(re.sub(r"\s*[\d.]+%$", "", part.strip())) for part in clue.split(",")]


def locations(row: dict) -> set[str]:
    listed = row.get("locations")
    if not isinstance(listed, list):
        return set()
    return {place["id"] for place in listed if isinstance(place, dict)
            and place.get("id") in {"planetoid.hexia", "planetoid.tafa", "planetoid.starsea"}}


def tree_locations(trees: dict, sources: list[str]) -> set[str]:
    """A missing tree or a tree without a region leaves exclusivity unknown."""
    places = [locations(trees.get(name, {})) for name in sources]
    return set.union(*places) if places and all(places) else set()
