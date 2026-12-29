"""Public reference files the phone app and this package both use. Each has one copy, kept with the app's sources."""

import json
from pathlib import Path
from typing import Any

APP_SOURCES = "ios/Sources/PlanetCore"


def read(name: str) -> Any:
    """Packages carry the file beside this module. Editable installs read the app's own copy."""
    packaged = Path(__file__).with_name(name)
    path = packaged if packaged.is_file() else packaged.parents[2] / APP_SOURCES / name
    return json.loads(path.read_text(encoding="utf-8"))
