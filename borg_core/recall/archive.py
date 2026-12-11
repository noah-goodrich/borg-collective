"""Transcript archive sweep: keep every Claude Code session transcript as a hard link that borg owns.

Claude Code deletes ``~/.claude/projects/**/*.jsonl`` after ``cleanupPeriodDays`` (and anthropics/claude-code#41458
reports deletions with the setting high). A hard link keeps the bytes when the original name is deleted, and because
Claude Code appends in place the inode stays the same, so the link grows with the file at no extra disk cost.

Entry points: ``python3 -m borg_core.recall.archive`` and ``borg recall archive``; the hooks call the first, detached.
``BORG_TRANSCRIPT_ARCHIVE=0`` turns the sweep (and the hooks) into a no-op. The source root is
``$CLAUDE_CONFIG_DIR/projects`` when set, else ``~/.claude/projects``.

ARCHIVE LAYOUT (read by R1b's canary, purge and by R2's catalog):

    <state root>/transcripts/                      state root = ${XDG_STATE_HOME:-$HOME/.local/state}/borg
        <relative path under projects/>@<inode>    one hard link per (relative path, inode) pair
        .last-sweep.json                           the stamp, see below
        .purged.json                               tombstones written by ``borg recall purge``, see below

The directory tree under ``transcripts/`` mirrors ``projects/`` (including ``subagents/``), and every archive name is
the source's relative path plus ``@<inode>``, for example ``-Users-me-dev-x/<session>.jsonl@8123456`` and
``-Users-me-dev-x/<session>/subagents/agent-1.jsonl@8123470``. ``*.jsonl.superseded-*`` files are archived the same
way. An archived inode is NEVER dropped: when a source path shows up with a new inode, a second name is added and the
first is kept. The archive sits outside any ``projects/`` directory, so Claude Code's cleanup never reaches it.

STAMP ``.last-sweep.json`` (written atomically, only after a sweep that raised no error): a JSON object with
``ts`` (epoch seconds, float), ``iso`` (UTC, ``YYYY-MM-DDTHH:MM:SSZ``), ``source`` (the projects root swept),
``seen`` (source files found), ``linked`` (new archive names this sweep) and ``version`` (1). Its mtime is also the
sweep time. A failed sweep (EXDEV, unreadable root) leaves the previous stamp untouched, so its age keeps growing.

TOMBSTONES ``.purged.json``: ``{"version": 1, "sessions": {<id>: <iso>}, "projects": {<dir>: <iso>}}``. ``borg recall
purge --session`` and ``--project`` record what they removed, and ``sweep`` skips any source whose session id or
project directory is listed, so a purge sticks while Claude Code's own copy is still on disk. ``purge --all`` deletes
the file together with the archive. A session id is the source file name up to ``.jsonl`` (or, for a subagent file,
the directory name under the project).

RACE SAFETY: each link is made under a temp name in the destination directory (``.tmp-<pid>-<n>``) and renamed onto
the final name, so a concurrent sweep either sees the finished link or none, and two sweeps linking the same pair end
with one name. A source that vanishes mid-sweep is skipped. EXDEV (the archive is on another volume than the source)
raises ``CrossVolumeError``; the CLI exits 1 with a message naming EXDEV and both paths, never skipping silently.
"""

from __future__ import annotations

import contextlib
import errno
import itertools
import json
import os
import sys
import time
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

from borg_core import paths

ENV_SWITCH = "BORG_TRANSCRIPT_ARCHIVE"
ARCHIVE_DIRNAME = "transcripts"
STAMP_NAME = ".last-sweep.json"
STAMP_VERSION = 1
TOMBSTONE_NAME = ".purged.json"
_TMP_PREFIX = ".tmp-"
_counter = itertools.count()


class CrossVolumeError(OSError):
    """The archive and the source are on different volumes, so a hard link is impossible (EXDEV)."""


@dataclass(frozen=True)
class SweepResult:
    """Counts from one sweep: transcripts seen under the source root, new archive names made."""

    seen: int
    linked: int


def enabled() -> bool:
    """False when BORG_TRANSCRIPT_ARCHIVE=0."""
    return os.environ.get(ENV_SWITCH, "1") != "0"


def archive_dir() -> Path:
    """<state root>/transcripts."""
    return paths.state_root() / ARCHIVE_DIRNAME


def source_root() -> Path:
    """Claude Code's projects directory."""
    config = os.environ.get("CLAUDE_CONFIG_DIR")
    base = Path(config) if config else Path.home() / ".claude"
    return base / "projects"


def is_transcript(name: str) -> bool:
    """A live transcript (``*.jsonl``) or a superseded copy (``*.jsonl.superseded-*``)."""
    return name.endswith(".jsonl") or ".jsonl.superseded-" in name


def archive_name(rel: Path, inode: int) -> Path:
    """The archive-relative name for a source file at ``rel`` (relative to projects/) with ``inode``."""
    return rel.with_name(f"{rel.name}@{inode}")


def iter_sources(root: Path) -> Iterator[tuple[Path, Path]]:
    """Yield (relative path, absolute path) for every transcript under ``root``. Symlinks are not followed."""
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames.sort()
        for filename in sorted(filenames):
            if is_transcript(filename) and not filename.startswith(_TMP_PREFIX):
                full = Path(dirpath) / filename
                yield full.relative_to(root), full


@dataclass(frozen=True)
class Tombstones:
    """Purged session ids and project directory names (each maps to the ISO time of the purge)."""

    sessions: dict[str, str]
    projects: dict[str, str]


def session_of(rel: Path) -> str | None:
    """The session id of a path relative to projects/ (or to the archive), None for a file outside a project."""
    parts = rel.parts
    if len(parts) == 2:
        return parts[1].split(".jsonl", 1)[0]
    if len(parts) > 2:
        return parts[1]
    return None


def read_tombstones(directory: Path) -> Tombstones:
    """Read ``.purged.json`` from ``directory``; an absent or unreadable file is no tombstones."""
    try:
        body = json.loads((directory / TOMBSTONE_NAME).read_text(encoding="utf-8"))
        sessions, projects = body.get("sessions", {}), body.get("projects", {})
    except (OSError, ValueError, AttributeError):
        return Tombstones({}, {})
    return Tombstones(sessions if isinstance(sessions, dict) else {}, projects if isinstance(projects, dict) else {})


def is_purged(rel: Path, tombstones: Tombstones) -> bool:
    """True when ``rel`` (relative to projects/ or the archive) belongs to a tombstoned project or session."""
    if not rel.parts:
        return False
    return rel.parts[0] in tombstones.projects or session_of(rel) in tombstones.sessions


def write_tombstones(directory: Path, tombstones: Tombstones) -> None:
    """Write ``.purged.json`` atomically."""
    body = {"version": STAMP_VERSION, "sessions": tombstones.sessions, "projects": tombstones.projects}
    directory.mkdir(parents=True, exist_ok=True)
    tmp = directory / f"{_TMP_PREFIX}purged-{os.getpid()}-{next(_counter)}"
    tmp.write_text(json.dumps(body, sort_keys=True) + "\n", encoding="utf-8")
    os.rename(tmp, directory / TOMBSTONE_NAME)


def _link_one(src: Path, dest: Path) -> bool:
    """Hard-link ``src`` to ``dest`` through a temp name plus rename. True when ``dest`` was created by this call."""
    if dest.exists():
        return False
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f"{_TMP_PREFIX}{os.getpid()}-{next(_counter)}")
    try:
        os.link(src, tmp)
    except FileNotFoundError:
        return False
    except OSError as exc:
        if exc.errno == errno.EXDEV:
            raise CrossVolumeError(
                errno.EXDEV,
                f"EXDEV: cannot hard-link {src} -> {dest}: the archive is on a different volume than the source",
            ) from exc
        raise
    try:
        os.rename(tmp, dest)
    finally:
        # rename(2) is a no-op that leaves the temp name behind when dest already links the same inode, which is what
        # a concurrent sweep leaves; so the temp name is dropped on every path.
        with contextlib.suppress(OSError):
            os.unlink(tmp)
    return True


def _write_stamp(directory: Path, result: SweepResult, root: Path) -> None:
    now = time.time()
    body = {
        "version": STAMP_VERSION,
        "ts": now,
        "iso": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now)),
        "source": str(root),
        "seen": result.seen,
        "linked": result.linked,
    }
    tmp = directory / f"{_TMP_PREFIX}stamp-{os.getpid()}-{next(_counter)}"
    tmp.write_text(json.dumps(body) + "\n", encoding="utf-8")
    os.rename(tmp, directory / STAMP_NAME)


def sweep(root: Path | None = None, archive: Path | None = None) -> SweepResult:
    """Link every transcript under ``root`` into ``archive``, then write the stamp. Raises CrossVolumeError on EXDEV."""
    root = root if root is not None else source_root()
    archive = archive if archive is not None else archive_dir()
    archive.mkdir(parents=True, exist_ok=True)
    seen = linked = 0
    tombstones = read_tombstones(archive)
    for rel, full in iter_sources(root):
        if is_purged(rel, tombstones):
            continue
        try:
            inode = full.lstat().st_ino
        except OSError:
            continue
        seen += 1
        if _link_one(full, archive / archive_name(rel, inode)):
            linked += 1
    result = SweepResult(seen=seen, linked=linked)
    _write_stamp(archive, result, root)
    return result


def main(argv: list[str] | None = None) -> int:
    """CLI. Exit 0 on success or when disabled, 1 on EXDEV or any other OSError (message on stderr).

    --quiet drops the success line, so a hook log only ever holds errors.
    """
    args = list(sys.argv[1:] if argv is None else argv)
    quiet = "--quiet" in args
    if [a for a in args if a != "--quiet"]:
        print("usage: borg recall archive [--quiet]", file=sys.stderr)
        return 2
    if not enabled():
        return 0
    try:
        result = sweep()
    except CrossVolumeError as exc:
        print(f"borg recall archive: {exc.strerror}", file=sys.stderr)
        return 1
    except OSError as exc:
        print(f"borg recall archive: {exc}", file=sys.stderr)
        return 1
    if not quiet:
        print(f"archived {result.linked} new of {result.seen} transcripts")
    return 0


if __name__ == "__main__":
    sys.exit(main())
