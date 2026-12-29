"""Exclusive local exports for a player's journal and original pictures."""

import os
from pathlib import Path


def write_private(destination: Path, content: bytes) -> None:
    """Keep an existing copy intact and discard any incomplete new file."""
    fd = os.open(destination, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        destination.unlink(missing_ok=True)
        raise


def write_private_many(outputs: list[tuple[Path, bytes]]) -> None:
    """Write several private files. If one can't be written, remove those already made by this call."""
    written: list[Path] = []
    try:
        for destination, content in outputs:
            write_private(destination, content)
            written.append(destination)
    except BaseException:
        for destination in written:
            destination.unlink(missing_ok=True)
        raise
