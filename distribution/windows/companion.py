"""Player entry point inside the portable Windows folder."""

import os
from pathlib import Path
import site
import sys


def load_packages():
    """Run the bundled wheels' .pth setup without loading a user's other Python packages."""
    site.addsitedir(str(Path(sys.executable).parent / "Lib" / "site-packages"))


def main():
    load_packages()
    root = Path(__file__).resolve().parent
    directory = Path(os.environ.get("PETIT_STATE_DIR", root / "Player")).resolve()
    if sys.argv[1:2] == ["export-readings"]:
        from petit_mcp.transfer import main as transfer
        transfer(["export-readings", "--state-dir", str(directory), *sys.argv[2:]])
        return
    if sys.argv[1:2] == ["plan"]:
        from petit_mcp.play import main as plan
        plan(["--state-dir", str(directory), *sys.argv[2:]])
        return
    if sys.argv[1:2] == ["collector"]:
        from petit_mcp.connect import main as collect
        sys.argv = ["petit-connect", "--state-dir", str(directory), *sys.argv[2:]]
        collect()
        return
    if len(sys.argv) != 2 or sys.argv[1] not in {"connect", "refresh", "serve"}:
        raise SystemExit("Choose connect, refresh, serve, plan --help, collector --help or export-readings --help.")
    operation = sys.argv[1]
    os.environ["PETIT_STATE_DIR"] = str(directory)
    if operation == "serve":
        from petit_mcp.server import main as serve
        serve()
        return
    from petit_mcp.connect import main as collect
    print(f"Your private player folder: {directory}", flush=True)
    sys.argv = ["petit-connect", "--all", "--state-dir", str(directory)]
    if operation == "refresh":
        sys.argv.append("--refresh")
    collect()


if __name__ == "__main__":
    main()
