"""The I/O half of facts.py: the pane listing, the HEAD reflog, the checkpoint store and `git status`.

docs/plans/directives/2026-12-02-derive-dont-store.md, S1. Its own module because shell.py sits at pylint's 1000-line
ceiling; it imports shell, never the reverse.

FORKS, PINNED (test_grid.py): `registry` runs ONE `tmux list-panes -a` however many repositories there are, and reads
every last touch from files, so the Queen board forks nothing more than it did when the reap overlay ran
`tmux list-windows`. `dirty` runs ONE `git status`, and only the repository page, the arrival brief and
repository-scope `--json` call it (the Queen board carries no dirty column, a Non-Goal of the directive).
`--no-optional-locks` because a plain `git status` can take `index.lock` under a live session's commit.
"""

from __future__ import annotations

import os
from pathlib import Path

from borg_core import proc
from borg_core.link import core, facts, shell

# The tail of a reflog worth reading for its last entry. A line is under 300 bytes unless the message is huge.
_REFLOG_TAIL_BYTES = 8192
PANE_FORMAT = "#{pane_current_command}\t#{pane_current_path}"


def live_panes() -> list[tuple[str, str]]:
    """`(command, physical path)` for every tmux pane on the server, or [] when tmux is absent or not running.

    `-a`: every session, because an agent pane belongs to its path whichever session holds its window.
    """
    captured = proc.run_capture(["tmux", "list-panes", "-a", "-F", PANE_FORMAT])
    if captured is None or captured[0] != 0:
        return []
    return [(command, os.path.realpath(path)) for command, path in facts.parse_panes(captured[1])]


def _reflog_tail(path: Path) -> str:
    try:
        with path.open("rb") as handle:
            size = handle.seek(0, os.SEEK_END)
            handle.seek(max(0, size - _REFLOG_TAIL_BYTES))
            return handle.read().decode("utf-8", errors="replace")
    except OSError:
        return ""


def commit_epoch(directory: str) -> int | None:
    """When HEAD last moved (commit, merge, pull, checkout), from the git dir's `logs/HEAD`; None outside git or with
    no history. Read from the file, never by forking git."""
    git_dir = shell.git_dir_of(directory)
    if git_dir is None:
        return None
    return facts.newest_reflog_epoch(_reflog_tail(git_dir / "logs" / "HEAD"))


def checkpoint_epoch(directory: str) -> int | None:
    """The time the newest UNMARKED checkpoint in the directory's own `.borg/checkpoints/` names, or None.

    Newest by name, as `core.order_checkpoints` orders them; bodies are read newest first only until one lacks the
    automatic-checkpoint marker.
    """
    try:
        names = sorted((entry.name for entry in os.scandir(Path(directory) / ".borg" / "checkpoints")), reverse=True)
    except OSError:
        return None
    for name in names:
        stamp = facts.checkpoint_stamp(name) if name.endswith(".md") else None
        if stamp is None:
            continue
        try:
            text = (Path(directory) / ".borg" / "checkpoints" / name).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if not facts.is_auto_checkpoint(text):
            # A naive datetime's timestamp() reads the machine's zone: the zone the checkpoint's name was written in.
            return int(stamp.timestamp())
    return None


def last_touched(directory: str) -> tuple[int | None, str | None]:
    """`facts.last_touched` over this directory's reflog and checkpoint store; (None, None) for no usable path."""
    if not directory or directory == "null" or not os.path.isdir(directory):
        return None, None
    physical = os.path.realpath(directory)
    return facts.last_touched(commit_epoch(physical), checkpoint_epoch(physical))


def dirty(directory: str | None) -> int | None:
    """Every line of `git status --porcelain` for the directory, or None when it is not a git repo (never 0)."""
    if not directory or directory == "null" or not os.path.isdir(directory):
        return None
    physical = os.path.realpath(directory)
    if shell.git_dir_of(physical) is None:
        return None
    captured = proc.run_capture(["git", "--no-optional-locks", "-C", physical, "status", "--porcelain"])
    if captured is None or captured[0] != 0:
        return None
    return facts.porcelain_count(captured[1])


def derive_registry(overlaid: dict) -> dict:
    """The registry (hook state already overlaid) with every entry's status and last touch derived from the owners."""
    repositories = overlaid.get("repositories") or {}
    live = facts.live_repositories(live_panes(), shell.resolved_repository_paths(overlaid))
    return {
        **overlaid,
        "repositories": {
            name: facts.derive_entry(entry, name in live, last_touched(str(core.jq_default(entry.get("path"), ""))))
            for name, entry in repositories.items()
        },
    }


def registry(now: int | None = None) -> dict:
    """THE read path for every board: the registry, the hook state over it, then the owned facts derived.

    Replaces the reap overlay on the read path: a row with no live agent pane reads idle at render time, so there is
    nothing stale left to downgrade.
    """
    return derive_registry(shell.registry_with_state(apply_reap=False, now=now))
