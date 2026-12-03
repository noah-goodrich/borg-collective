"""Pure derivation of the facts git and tmux own: a row's status word, its last touch and its dirty count.

docs/plans/directives/2026-12-02-derive-dont-store.md, S1 (expand). Borg copied these facts into the registry and
the hook state, refreshed them only at a turn's end, and the page read the copies: every open session read idle, a
null in a legacy state file beat a real date, and a dirty tree read clean. Each fact now has one owner and is read
from it at render time:

| Fact         | Owner            | Read by facts_shell.py           |
|--------------|------------------|-----------------------------------|
| session open | tmux             | one `tmux list-panes -a`          |
| active/wait  | hooks            | the hook state already overlaid   |
| last touched | git, checkpoints | `logs/HEAD`, `.borg/checkpoints/` |
| dirty count  | git              | one `git status`, repository only |

NO I/O OF ANY KIND, the same rule as core.py: facts_shell.py gathers the pane listing, the reflog text, the
checkpoint names and bodies and the porcelain output, and hands them here.
"""

from __future__ import annotations

import re
from datetime import datetime

from borg_core import timefmt

# The one agent-pane predicate. A native Claude Code install reports its version ("2.1.205") as the pane's command,
# never "claude", which is why `_claude_panes` (bin/borg-usage-watch) and `borg_tmux_agent_pane` (lib/tmux.zsh)
# match a semver too.
AGENT_COMMAND = re.compile(r"claude|cortex|[0-9]+\.[0-9]+\.[0-9]+")

# The PreCompact hook stamps its automatic checkpoint with this comment (with fields after it), and S2 makes the
# usage-watch sweep stamp it too. A marked checkpoint carries the previous one forward; it is not a touch.
AUTO_CHECKPOINT_MARKER = "<!-- borg:auto-checkpoint"

# `YYYY-MM-DD-HHMMSS` (borg_core/checkpoint/core.py) and the legacy minute-resolution `YYYY-MM-DD-HHMM`, local time.
_CHECKPOINT_STAMP = re.compile(r"(\d{4})-(\d{2})-(\d{2})-(\d{2})(\d{2})(\d{2})?(?!\d)")

HOOK_WORDS = ("waiting", "active")


def is_agent_command(command: str) -> bool:
    """Whether a pane's foreground command is an agent session: `claude`, `cortex` or Claude's version string."""
    return bool(AGENT_COMMAND.fullmatch(command))


def parse_panes(listing: str) -> list[tuple[str, str]]:
    """`(command, path)` for every `<command>\\t<path>` line of a pane listing; a line without a tab is skipped."""
    panes = []
    for line in listing.splitlines():
        command, tab, path = line.partition("\t")
        if tab and path:
            panes.append((command, path))
    return panes


def _components(path: str) -> list[str]:
    return [part for part in path.split("/") if part]


def owner(path: str, resolved_paths: list[tuple[str, str]]) -> str | None:
    """The registered name whose path is the LONGEST whole-component prefix of `path`, or None.

    Longest, because a repository can sit inside another (a nested checkout, a worktree under its main checkout):
    a pane in `outer/inner/src` is inner's. Whole components, so `/dev/app` never owns `/dev/app-two`.
    """
    parts = _components(path)
    best, best_len = None, -1
    for name, registered in resolved_paths:
        prefix = _components(registered)
        if prefix and len(prefix) > best_len and parts[: len(prefix)] == prefix:
            best, best_len = name, len(prefix)
    return best


def live_repositories(panes: list[tuple[str, str]], resolved_paths: list[tuple[str, str]]) -> set[str]:
    """Names that hold at least one live agent pane. Window names play no part: the path is the identity."""
    live = set()
    for command, path in panes:
        name = owner(path, resolved_paths) if is_agent_command(command) else None
        if name is not None:
            live.add(name)
    return live


def status_word(live: bool, hook_status: object) -> str:
    """The row's status: no live agent pane is idle whatever a hook last wrote; a live one is the hook's waiting or
    active, else open (a session at its prompt)."""
    if not live:
        return "idle"
    return str(hook_status) if hook_status in HOOK_WORDS else "open"


def newest_reflog_epoch(reflog: str) -> int | None:
    """The epoch of the newest (last) entry of a `HEAD` reflog, or None when it has none.

    A reflog line is `<old> <new> <name> <email> <epoch> <tz>\\t<message>`, appended in order, so the last parseable
    line is the newest. `arrival.count_head_moves` reads the same layout.
    """
    for line in reversed(reflog.splitlines()):
        fields = line.partition("\t")[0].rsplit(" ", 2)
        if len(fields) == 3 and fields[1].isdigit():
            return int(fields[1])
    return None


def checkpoint_stamp(filename: str) -> datetime | None:
    """The local wall-clock time a checkpoint's NAME states, or None for a name that states none.

    The name, never the mtime: a pull or a clone rewrites every mtime. Naive, because the name carries no zone;
    facts_shell.py turns it into an epoch with the machine's local zone, which is the zone that wrote it.
    """
    found = _CHECKPOINT_STAMP.match(filename)
    if not found:
        return None
    # JUSTIFICATION: the groups of a match this function just made, not a foreign object graph.
    groups = found.groups()  # pylint: disable=clean-arch-demeter
    year, month, day, hour, minute, second = (int(part or 0) for part in groups)
    try:
        return datetime(year, month, day, hour, minute, second)
    except ValueError:
        return None


def is_auto_checkpoint(text: str) -> bool:
    """Whether a checkpoint body carries the automatic-checkpoint marker."""
    return AUTO_CHECKPOINT_MARKER in text


def last_touched(commit_epoch: int | None, checkpoint_epoch: int | None) -> tuple[int | None, str | None]:
    """The newer of the newest HEAD move and the newest unmarked checkpoint, with its source; a tie is the commit."""
    if commit_epoch is None and checkpoint_epoch is None:
        return None, None
    if checkpoint_epoch is not None and (commit_epoch is None or checkpoint_epoch > commit_epoch):
        return checkpoint_epoch, "checkpoint"
    return commit_epoch, "commit"


def porcelain_count(porcelain: str) -> int:
    """Every non-empty line of `git status --porcelain`, untracked included: the dirty count."""
    return sum(1 for line in porcelain.splitlines() if line.strip())


def derive_entry(entry: dict, live: bool, touched: tuple[int | None, str | None]) -> dict:
    """A registry entry (hook state already overlaid) with `status`, `last_activity` and `last_activity_source`
    REPLACED by the derived values. Never mutates `entry`.

    An archived row keeps `archived`: that is the registry's own fact, not a session's. A `waiting_reason` survives
    only on a row that is waiting, so a dead session's last question is not shown as a live one.
    """
    epoch, source = touched
    derived = {
        **entry,
        "last_activity": timefmt.epoch_to_iso(epoch) if epoch is not None else None,
        "last_activity_source": source,
    }
    if entry.get("status") != "archived":
        derived["status"] = status_word(live, entry.get("status"))
    if derived.get("status") != "waiting":
        derived.pop("waiting_reason", None)
    return derived
