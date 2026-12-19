"""Package the approved Sprout artwork for Dear Little Planet and its install page."""

import hashlib
import json
import shutil
import subprocess
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parents[2]
BUNDLE = ROOT / "brand/bundle/planet-journal"
APP_ICON = ROOT / "products/ios/App/Assets.xcassets/AppIcon.appiconset"


def deliver(original: str, path: str) -> dict:
    """Preserve the exact approved rendition across browser and OS updates."""
    target = BUNDLE / path
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(SOURCE / original, target)
    data = target.read_bytes()
    return {"path": path, "byteCount": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def paired_artwork(role: str, height: int, minimum_width: int, evidence: str, *,
                   width: int = 2400, label: str = "Dear Little Planet") -> dict:
    """Deliver approved artwork in both background appearances."""
    directory = role.replace(".", "-")
    variants = []
    for background in ("light", "dark"):
        appearance = f"on-{background}"
        stem = f"{directory}/{appearance}"
        svg = deliver(f"{stem}.svg", f"assets/{stem}.svg")
        raster = f"{stem}-{width}x{height}.png"
        png = deliver(raster, f"assets/{raster}")
        variants.append({
            "appearance": appearance,
            "colorMode": "full-color",
            "minimumWidthPx": minimum_width,
            "qualifiedBackgrounds": [background],
            "qualificationEvidence": {"sourcePath": evidence},
            "representations": [
                {"format": "svg", "motion": "static", "file": svg},
                {"format": "png", "motion": "static", "file": png, "width": width, "height": height, "pixelDensity": 1},
            ],
        })
    return {"role": role, "label": label, "variants": variants}


def site_icon(role: str, sizes: tuple[int, ...], source: str) -> dict:
    """Deliver the unchanged H2 artwork in the site's adopted icon sizes."""
    directory = role.replace(".", "-")
    svg = deliver("sprout.svg", f"assets/{directory}/universal.svg")
    representations = [{"format": "svg", "motion": "static", "file": svg}]
    for size in sizes:
        raster = f"{directory}/universal-{size}x{size}.png"
        representations.append({
            "format": "png", "motion": "static", "file": deliver(raster, f"assets/{raster}"),
            "width": size, "height": size, "pixelDensity": 1,
        })
    return {
        "role": role,
        "label": "Dear Little Planet",
        "variants": [{
            "appearance": "universal",
            "colorMode": "full-color",
            "minimumWidthPx": min(sizes),
            "qualifiedBackgrounds": ["light", "dark"],
            "qualificationEvidence": {"sourcePath": f"{source}/site-icon-qualification.png"},
            "representations": representations,
        }],
    }


def export() -> None:
    """Export from the most recent committed change to the master files."""
    source = SOURCE.relative_to(ROOT).as_posix()
    if subprocess.check_output(["git", "status", "--porcelain", "--", source], cwd=ROOT):
        raise SystemExit("Commit changes to the artwork and exporter before packaging.")
    commit = subprocess.check_output(
        ["git", "log", "-1", "--format=%H", "--", source], cwd=ROOT, text=True
    ).strip()
    svg = deliver("sprout.svg", "assets/icon-application/universal.svg")
    png = deliver("sprout.png", "assets/icon-application/universal-1024x1024.png")
    evidence = deliver("surfaces.png", "qualification/icon-application/universal.png")
    variant = {
        "appearance": "universal",
        "colorMode": "full-color",
        "minimumWidthPx": 29,
        "qualifiedBackgrounds": ["light", "dark"],
        "qualificationEvidence": {"bundleFile": evidence},
        "representations": [
            {"format": "svg", "motion": "static", "file": svg},
            {
                "format": "png", "motion": "static", "file": png,
                "width": 1024, "height": 1024, "pixelDensity": 1,
            },
        ],
    }
    manifest = {
        "schemaVersion": 1,
        "brand": {"id": "planet-journal", "displayName": "Dear Little Planet"},
        "source": {
            "repository": "Wolfsblvt/petit-mcp",
            "commit": commit,
            "exporter": f"{source}/export.py",
        },
        "assets": [
            {"role": "icon.application", "label": "Sprout", "variants": [variant]},
            paired_artwork("mark.primary", 1581, 29, f"{source}/mark-primary/qualification.png", width=2048, label="Sprout"),
            site_icon("icon.favicon", (16, 32, 48), source),
            site_icon("icon.touch", (180,), source),
            paired_artwork("wordmark", 267, 180, f"{source}/wordmark/qualification.png"),
            paired_artwork("lockup.default", 325, 180, f"{source}/lockup-qualification.png"),
            paired_artwork("lockup.compact", 1222, 190, f"{source}/lockup-qualification.png"),
        ],
    }
    # This manifest uses ASCII strings and integers only.
    canonical = json.dumps(manifest, separators=(",", ":"), sort_keys=True)
    manifest["bundleSha256"] = hashlib.sha256(canonical.encode()).hexdigest()
    (BUNDLE / "manifest.json").write_bytes((json.dumps(manifest, indent=2) + "\n").encode())
    APP_ICON.mkdir(parents=True, exist_ok=True)
    shutil.copy(BUNDLE / png["path"], APP_ICON)


if __name__ == "__main__":
    export()
