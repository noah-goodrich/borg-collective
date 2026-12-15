"""Recall health lines for the briefing (R2d of the past-session recall directive): two checks, silent when fine.

``catalog_lines`` is the freshness check ("it cannot go stale or die silently"). It fires on:

- COUNT GAP: more than ``MAX_FILE_GAP`` archive files missing from the catalog, or any missing file older than
  ``MAX_FILE_AGE`` (a missing catalog over a non-empty archive is the same gap).
- STALE SYNC: ``meta.last_sync_ok`` older than ``MAX_SYNC_AGE`` (or never written).
- ZERO YIELD: ``meta.zero_yield`` is ``1`` (the last sync that read bytes extracted no rows: format drift).

An empty or absent archive is healthy and silent, so a machine that never used recall sees nothing. Every line names
``borg recall rebuild``. The check reads the archive tree (one ``scandir`` walk) and one read-only catalog connection.

``review_lines`` is the day-7 data review reminder: it appears ``REVIEW_AFTER`` after the first organic call in
``usage.jsonl`` and stays until ``borg recall reviewed`` writes the marker. The marker records WHICH first call it
covers, so a ``purge --all`` that starts a new log makes the review due again after 7 more days.

Entry point: ``python3 -m borg_core.recall.health`` prints the lines, nothing when healthy, and always exits 0 (the
briefing must never fail on it); ``reviewed`` writes the marker and exits 1 if it cannot.
"""

from __future__ import annotations

import contextlib
import json
import os
import sqlite3
import sys
import time
from pathlib import Path

from borg_core import paths
from borg_core.recall import archive, catalog, sync, usage

MAX_FILE_GAP = 20
MAX_FILE_AGE = 24 * 3600
MAX_SYNC_AGE = 24 * 3600
REVIEW_AFTER = 7 * 86400
REPAIR = "run borg recall rebuild"


def marker_path() -> Path:
    """``<state>/recall/review-done.json``."""
    return paths.state_root() / "recall" / "review-done.json"


def _archive_files(root: Path) -> dict[str, float]:
    """Every archive link under ``root`` as {path relative to root: mtime}; a vanished entry is skipped."""
    found: dict[str, float] = {}
    todo = [""]
    while todo:
        rel = todo.pop()
        try:
            with os.scandir(root / rel if rel else root) as entries:
                for entry in entries:
                    child = f"{rel}/{entry.name}" if rel else entry.name
                    if entry.is_dir(follow_symlinks=False):
                        todo.append(child)
                    elif sync.is_archive_name(entry.name):
                        found[child] = entry.stat().st_mtime
        except OSError:
            continue
    return found


def _ago(seconds: float) -> str:
    if seconds >= 2 * 86400:
        return f"{int(seconds // 86400)}d"
    if seconds >= 3600:
        return f"{int(seconds // 3600)}h"
    return f"{max(0, int(seconds // 60))}m"


def _read_catalog(db: Path) -> tuple[set[str], dict[str, str]] | None:
    """(indexed paths, the meta keys the check reads), or None when the catalog is missing or unreadable."""
    if not db.exists():
        return None
    try:
        with contextlib.closing(sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=0.1)) as conn:
            indexed = {row[0] for row in conn.execute("SELECT path FROM files")}
            meta = dict(conn.execute("SELECT key, value FROM meta WHERE key IN ('last_sync_ok_epoch', 'zero_yield')"))
    except sqlite3.Error:
        return None
    return indexed, meta


def catalog_lines(*, archive_root: Path | None = None, db: Path | None = None, now: float | None = None) -> list[str]:
    """The failing catalog checks, one line each; empty when healthy or when the archive is empty."""
    now = time.time() if now is None else now
    root = archive_root if archive_root is not None else archive.archive_dir()
    files = _archive_files(root)
    if not files:
        return []
    state = _read_catalog(db if db is not None else catalog.db_path())
    if state is None:
        return [f"recall catalog: missing or unreadable, {len(files)} archive files not searchable, {REPAIR}"]
    indexed, meta = state
    lines: list[str] = []
    missing = [mtime for rel, mtime in files.items() if rel not in indexed]
    oldest = max((now - m for m in missing), default=0.0)
    if len(missing) > MAX_FILE_GAP or (missing and oldest > MAX_FILE_AGE):
        lines.append(
            f"recall catalog: {len(missing)} of {len(files)} archive files not indexed "
            f"(oldest {_ago(oldest)}), {REPAIR}"
        )
    try:
        age = now - float(meta.get("last_sync_ok_epoch", ""))
    except ValueError:
        lines.append(f"recall catalog: no successful sync on record, {REPAIR}")
    else:
        if age > MAX_SYNC_AGE:
            lines.append(f"recall catalog: last successful sync {_ago(age)} ago, {REPAIR}")
    if meta.get("zero_yield") == "1":
        lines.append(f"recall catalog: the last sync read new bytes and extracted zero rows (format drift?), {REPAIR}")
    return lines


def first_organic(events: list[dict]) -> float | None:
    """Epoch of the first organic event in the log (``origin`` absent counts as organic, as in stats)."""
    times = [
        t for e in events if e.get("origin", "organic") == "organic" and (t := usage.epoch(e.get("ts"))) is not None
    ]
    return min(times) if times else None


def _marked_first(path: Path) -> float | None:
    try:
        value = json.loads(path.read_text(encoding="utf-8")).get("first_organic")
    except (OSError, ValueError, AttributeError):
        return None
    return float(value) if isinstance(value, (int, float)) else None


def review_lines(
    *, events: list[dict] | None = None, marker: Path | None = None, now: float | None = None
) -> list[str]:
    """The day-7 review reminder, or an empty list before day 7 or after the review is marked done."""
    now = time.time() if now is None else now
    first = first_organic(usage.read_events() if events is None else events)
    if first is None or now - first < REVIEW_AFTER:
        return []
    if _marked_first(marker if marker is not None else marker_path()) == first:
        return []
    days = int((now - first) // 86400)
    return [f"recall data review due: {days} days of organic calls, run borg recall stats, then borg recall reviewed"]


def mark_reviewed(*, events: list[dict] | None = None, marker: Path | None = None, now: float | None = None) -> str:
    """Write the marker for the current first organic call and return what to print."""
    now = time.time() if now is None else now
    first = first_organic(usage.read_events() if events is None else events)
    if first is None:
        return "borg recall reviewed: no organic calls logged yet, nothing to mark"
    path = marker if marker is not None else marker_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + f".tmp.{os.getpid()}")
    tmp.write_text(json.dumps({"first_organic": first, "reviewed_at": usage.now_iso()}) + "\n", encoding="utf-8")
    os.replace(tmp, path)
    return "recall data review marked done; the briefing line is cleared"


def main(argv: list[str] | None = None) -> int:
    """Print the briefing lines (default) or mark the review done (``reviewed``). Never fails the briefing."""
    args = sys.argv[1:] if argv is None else argv
    if args[:1] == ["reviewed"]:
        try:
            print(mark_reviewed())
        except OSError as exc:
            print(f"borg recall reviewed: could not write the marker: {exc}", file=sys.stderr)
            return 1
        return 0
    try:
        lines = [*catalog_lines(), *review_lines()]
    # JUSTIFICATION: a health line must never break the briefing
    except Exception:  # pylint: disable=broad-exception-caught
        return 0
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
