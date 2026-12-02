"""Bounded, private local JSON storage shared by the cost-policy commands."""

from __future__ import annotations

import contextlib
import fcntl
import json
import os
import tempfile
from pathlib import Path
from typing import Iterator

MAX_JSON_BYTES = 2_000_000


def read_json(path: Path, *, missing: dict | None = None) -> dict:
    """Read a bounded object without echoing private contents in errors."""
    if not path.exists() and missing is not None:
        return missing.copy()
    with path.open("rb") as stream:
        raw = stream.read(MAX_JSON_BYTES + 1)
    if len(raw) > MAX_JSON_BYTES:
        raise ValueError(f"JSON file exceeds {MAX_JSON_BYTES} bytes: {path.name}")
    try:
        document = json.loads(raw)
    except (ValueError, UnicodeError) as exc:
        raise ValueError(f"invalid JSON in {path.name}; file left unchanged") from exc
    if not isinstance(document, dict):
        raise ValueError(f"{path.name} must contain a JSON object")
    return document


def atomic_json(path: Path, document: dict) -> None:
    """Write privately on the same filesystem and atomically replace the target."""
    content = json.dumps(document, indent=2, sort_keys=True, allow_nan=False) + "\n"
    if len(content.encode()) > MAX_JSON_BYTES:
        raise ValueError("refusing an oversized JSON write")
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor, name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


@contextlib.contextmanager
def locked(path: Path) -> Iterator[None]:
    """Serialize writers without launching helpers or waiting indefinitely."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
    with os.fdopen(descriptor, "w") as stream:
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise ValueError("another cost-policy operation is running; retry after it finishes") from exc
        try:
            yield
        finally:
            fcntl.flock(stream, fcntl.LOCK_UN)


def locations() -> dict[str, Path]:
    """Derive portable locations; importing this module writes nothing."""
    home = Path.home()
    config = Path(os.environ.get("XDG_CONFIG_HOME") or home / ".config")
    state = Path(os.environ.get("XDG_STATE_HOME") or home / ".local/state") / "borg/cortex-cost"
    snowflake = Path(os.environ.get("SNOWFLAKE_HOME") or home / ".snowflake") / "cortex"
    return {
        "policy": config / "dotfiles/cortex/cost-policy.json",
        "settings": snowflake / "settings.json",
        "state": state,
        "receipt": state / "installation.json",
        "billing_config": config / "borg/cortex-cost.local.json",
    }
