"""Archive coverage canary (R1b of the past-session recall directive): did the last sweep actually archive everything?

Two failures it names, both from the sweep's own artifacts and nothing else:

- UNARCHIVED: a transcript (``*.jsonl`` or a superseded copy) whose mtime is older than the stamp's ``ts`` minus
  ``SWEEP_GRACE`` and whose link count is still 1. The sweep stamps when it ENDS, so a file written while it ran can
  sit just below ``ts`` unlinked; the grace keeps that window from firing. Anything newer is the next sweep's.
- STALE STAMP: ``transcripts/.last-sweep.json`` is missing, unreadable, or more than ``MAX_STAMP_AGE`` old.

Cost is one ``lstat`` per transcript (about 1,650 on the author's machine), so the briefing can afford it.
``BORG_TRANSCRIPT_ARCHIVE=0`` makes the check healthy and silent. Entry point: ``python3 -m borg_core.recall.canary``,
which ``borg recall archive --check`` runs (borg.zsh routes it; archive.py does not import this module, which would be
a cycle). It prints the headline plus up to 3 example paths and exits 1 when something fires; it prints nothing and
exits 0 when healthy.
"""

from __future__ import annotations

import json
import time
from dataclasses import dataclass, field
from pathlib import Path

from borg_core.recall import archive

MAX_STAMP_AGE = 24 * 3600
MAX_EXAMPLES = 3
SWEEP_GRACE = 300


@dataclass(frozen=True)
class CanaryResult:
    """What the check found. ``healthy`` is true only when no stamp problem and no unarchived transcript exists."""

    stamp_age: float | None = None
    stamp_missing: bool = False
    stamp_stale: bool = False
    unarchived: int = 0
    examples: list[str] = field(default_factory=list)

    @property
    def healthy(self) -> bool:
        """True when nothing fired."""
        return not (self.stamp_missing or self.stamp_stale or self.unarchived)


def read_stamp_ts(directory: Path) -> float | None:
    """The stamp's ``ts``, or None when the stamp is absent, unreadable or malformed."""
    try:
        body = json.loads((directory / archive.STAMP_NAME).read_text(encoding="utf-8"))
        return float(body["ts"])
    except (OSError, ValueError, KeyError, TypeError):
        return None


def check(root: Path | None = None, directory: Path | None = None, now: float | None = None) -> CanaryResult:
    """Run the canary. Healthy (an empty result) when the archive is switched off."""
    if not archive.enabled():
        return CanaryResult()
    root = root if root is not None else archive.source_root()
    directory = directory if directory is not None else archive.archive_dir()
    now = now if now is not None else time.time()
    ts = read_stamp_ts(directory)
    if ts is None:
        return CanaryResult(stamp_missing=True)
    count = 0
    examples: list[str] = []
    tombstones = archive.read_tombstones(directory)
    for rel, full in archive.iter_sources(root):
        if archive.is_purged(rel, tombstones):
            continue
        try:
            st = full.lstat()
        except OSError:
            continue
        if st.st_mtime < ts - SWEEP_GRACE and st.st_nlink == 1:
            count += 1
            if len(examples) < MAX_EXAMPLES:
                examples.append(str(full))
    age = max(0.0, now - ts)
    return CanaryResult(stamp_age=age, stamp_stale=age > MAX_STAMP_AGE, unarchived=count, examples=examples)


def _ago(seconds: float) -> str:
    if seconds >= 2 * 86400:
        return f"{int(seconds // 86400)}d"
    if seconds >= 3600:
        return f"{int(seconds // 3600)}h"
    return f"{int(seconds // 60)}m"


def message(result: CanaryResult) -> str:
    """The one headline line for a firing canary, or ``""`` when healthy."""
    if result.healthy:
        return ""
    if result.stamp_missing:
        return "transcript archive: no sweep on record, run borg recall archive"
    parts = []
    if result.unarchived:
        parts.append(f"{result.unarchived} transcripts not archived")
    if result.stamp_stale and result.stamp_age is not None:
        parts.append(f"last sweep {_ago(result.stamp_age)} ago")
    return f"transcript archive: {', '.join(parts)}, run borg recall archive"


def main() -> int:
    """Print the headline, then up to 3 example paths indented, and return 1 when the canary fires; else print nothing.

    The briefing keeps only the first line.
    """
    result = check()
    if result.healthy:
        return 0
    print(message(result))
    for example in result.examples:
        print(f"  {example}")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
