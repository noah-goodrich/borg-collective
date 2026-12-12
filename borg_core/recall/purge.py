"""``borg recall purge``: remove archive names, never Claude Code's own transcripts.

    borg recall purge --session <id> [--dry-run]    every archive name of one session, across all projects
    borg recall purge --project <dir> [--dry-run]   every archive name under <archive>/<dir>/
    borg recall purge --all --yes [--dry-run]       every archive name, the stamp and the tombstones

It only unlinks names under ``archive.archive_dir()``; the live files under ``archive.source_root()`` are never opened
for writing or removed. ``--session`` and ``--project`` record a tombstone in ``.purged.json`` (layout in the archive
module docstring) so the next sweep does not re-link a purged session whose live transcript still exists.
"""

from __future__ import annotations

import argparse
import contextlib
import os
import sys
import time
from pathlib import Path

from borg_core.recall import archive, usage

_USAGE = "usage: borg recall purge (--session <id> | --project <dir> | --all --yes) [--dry-run]"


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _names(directory: Path) -> list[Path]:
    """Every archive name (relative path) under ``directory``, skipping dotfiles (the stamp, tombstones, temp links)."""
    found: list[Path] = []
    for dirpath, dirnames, filenames in os.walk(directory, followlinks=False):
        dirnames.sort()
        for filename in sorted(filenames):
            if filename.startswith("."):
                continue
            rel = (Path(dirpath) / filename).relative_to(directory)
            if len(rel.parts) > 1:
                found.append(rel)
    return found


def _prune_empty_dirs(directory: Path) -> None:
    for dirpath, _dirnames, _filenames in os.walk(directory, topdown=False):
        if Path(dirpath) != directory:
            with contextlib.suppress(OSError):
                os.rmdir(dirpath)


def _live_session_exists(session: str) -> bool:
    return any(archive.session_of(rel) == session for rel, _full in archive.iter_sources(archive.source_root()))


def _safe_component(value: str) -> bool:
    return bool(value) and value not in {".", ".."} and "/" not in value and "\\" not in value


def purge(
    *,
    session: str | None = None,
    project: str | None = None,
    everything: bool = False,
    dry_run: bool = False,
    directory: Path | None = None,
) -> list[Path]:
    """Remove (or with ``dry_run`` only list) the matching archive names; returns their archive-relative paths."""
    directory = directory if directory is not None else archive.archive_dir()
    names = _names(directory) if directory.is_dir() else []
    if session is not None:
        matched = [rel for rel in names if archive.session_of(rel) == session]
    elif project is not None:
        matched = [rel for rel in names if rel.parts[0] == project]
    else:
        matched = names
    if dry_run:
        return matched
    for rel in matched:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(directory / rel)
    if directory.is_dir():
        _prune_empty_dirs(directory)
    if everything:
        for leftover in (archive.STAMP_NAME, archive.TOMBSTONE_NAME):
            with contextlib.suppress(FileNotFoundError):
                os.unlink(directory / leftover)
    else:
        tombstones = archive.read_tombstones(directory)
        sessions, projects = dict(tombstones.sessions), dict(tombstones.projects)
        if session is not None:
            sessions[session] = _now_iso()
        if project is not None:
            projects[project] = _now_iso()
        archive.write_tombstones(directory, archive.Tombstones(sessions, projects))
    return matched


def _parse(argv: list[str]) -> argparse.Namespace | None:
    """The parsed flags, or None after printing why they are unusable (the caller exits 2)."""
    parser = argparse.ArgumentParser(prog="borg recall purge", add_help=False)
    parser.add_argument("--session")
    parser.add_argument("--project")
    parser.add_argument("--all", action="store_true", dest="everything")
    parser.add_argument("--yes", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    # Project directory names begin with "-" (``-Users-me-dev-x``), which argparse would read as a flag, so a value
    # that follows --session or --project is glued on as ``--flag=value``.
    glued: list[str] = []
    for index, token in enumerate(argv):
        if index > 0 and argv[index - 1] in {"--session", "--project"}:
            glued[-1] = f"{argv[index - 1]}={token}"
        else:
            glued.append(token)
    try:
        args = parser.parse_args(glued)
    except SystemExit:
        print(_USAGE, file=sys.stderr)
        return None
    modes = [args.session is not None, args.project is not None, args.everything]
    if sum(modes) != 1 or (args.yes and not args.everything):
        print(_USAGE, file=sys.stderr)
        return None
    for value in (args.session, args.project):
        if value is not None and not _safe_component(value):
            print(f"borg recall purge: invalid name {value!r}", file=sys.stderr)
            return None
    if args.everything and not args.yes and not args.dry_run:
        print("borg recall purge: --all removes the whole archive; re-run with --yes to confirm", file=sys.stderr)
        return None
    return args


def _closing_note(args: argparse.Namespace) -> str:
    """The one line that says what a purge left alone, or an empty string."""
    if args.everything:
        return "the next sweep re-archives live transcripts unless BORG_TRANSCRIPT_ARCHIVE=0"
    if args.session is not None and _live_session_exists(args.session):
        return "Claude Code's own copy of this session is untouched and still on disk"
    return ""


def main(argv: list[str] | None = None) -> int:
    """CLI. Exit 0 on success (including nothing matched), 2 on bad usage or ``--all`` without ``--yes``."""
    args = _parse(sys.argv[1:] if argv is None else argv)
    if args is None:
        return 2
    try:
        removed = purge(
            session=args.session,
            project=args.project,
            everything=args.everything,
            dry_run=args.dry_run,
        )
    except OSError as exc:
        print(f"borg recall purge: {exc}", file=sys.stderr)
        return 1
    logs = [p for p in (usage.usage_path(), usage.misses_path()) if p.exists()] if args.everything else []
    if args.everything and not args.dry_run:
        logs = usage.purge_logs()
    verb = "would remove" if args.dry_run else "removed"
    for rel in removed if args.dry_run else []:
        print(archive.archive_dir() / rel)
    for log in logs if args.dry_run else []:
        print(log)
    print(f"{verb} {len(removed)} archive names")
    if logs:
        print(f"{verb} {len(logs)} recall usage logs ({', '.join(p.name for p in logs)})")
    note = None if args.dry_run else _closing_note(args)
    if note:
        print(note)
    return 0


if __name__ == "__main__":
    sys.exit(main())
