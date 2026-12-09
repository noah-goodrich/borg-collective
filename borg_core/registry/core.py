"""Pure logic for registry CRUD (ports lib/registry.zsh's `add`/`rm` slice).

This module is UNCONDITIONALLY free of raw I/O: no subprocess, no file open(), no network, no
environment reads. Every function here takes already-gathered data as arguments and returns plain
data structures or strings. All I/O (filesystem reads/writes, subprocess calls, environment
lookups) lives in shell.py, which calls into this module for the actual logic.
"""

from __future__ import annotations

import re

# tr -d '\000-\010\013\014\016-\037' keeps tab (0x09), LF (0x0A), CR (0x0D); strips other C0
# control chars. Mirrors _borg_registry_write's sanitization pass before an atomic write.
_KEPT_CONTROL_CHARS = {0x09, 0x0A, 0x0D}


def strip_control_chars(text: str) -> str:
    """Strip raw C0 control characters that break jq/JSON parsing, keeping tab/LF/CR."""
    return "".join(ch for ch in text if ch >= " " or ord(ch) in _KEPT_CONTROL_CHARS)


def merge_entry(existing: dict | None, data: dict) -> dict:
    """Shallow-merge a new entry's fields into an existing one, new fields winning.

    Mirrors borg_registry_merge's jq: `if .repositories[$p] then .repositories[$p] += $data else
    .repositories[$p] = $data end` -- a top-level shallow merge either way (an absent existing entry
    is equivalent to merging onto `{}`).
    """
    return {**(existing or {}), **data}


# JUSTIFICATION: five flat fields mirror cmd_add's `jq -n` object 1:1; a dataclass here is ceremony.
def build_add_entry(  # pylint: disable=too-many-arguments,too-many-positional-arguments
    path: str,
    source: str,
    tmux_session: str,
    tmux_window: str | None,
    session_id: str | None,
    repo: str | None = None,
) -> dict:
    """Build the registry entry payload for `borg add`, mirroring cmd_add's `jq -n` object.

    NO `last_activity`: last touched is derived from git and checkpoints at read time
    (docs/plans/directives/2026-12-02-derive-dont-store.md, S2), so the add path seeds no copy.

    `repo` IS THE ONE IDENTITY FIELD, and it is additive. Every other key here describes a
    directory; `repo` -- the absolute `--git-common-dir` from `shell.git_common_dir` -- says which
    git clone that directory belongs to. Without it `borg add` recorded no repo, no parent and no
    kind, so a git worktree was not a view of a repository, it WAS one: its own checkpoint store, its
    own plan slot, its own state.json, invisible to its parent and vice versa.

    DEFAULTED, NOT REQUIRED, which is the expand phase of expand -> migrate -> contract. Entries
    written before this field existed keep working unchanged -- `link.core.repo_sources` resolves a
    missing or null `repo` to a group of one, which is exactly the pre-change behaviour -- so no
    existing registry entry is read by a rule it was not written to satisfy. `borg add` populates it
    from here on; `borg_core.registry.cli backfill-repo` is the migrate phase for what is already
    there. No contract phase is scheduled: a registered directory outside any git repository has no
    common dir, so null stays a legal value permanently rather than becoming one to eliminate.
    """
    return {
        "path": path,
        "source": source,
        "tmux_session": tmux_session,
        "tmux_window": tmux_window or None,
        "claude_session_id": session_id or None,
        "summary": None,
        "repo": repo or None,
    }


# ── short tmux window names ────────────────────────────────────────────────────────────────────
#
# The short name lives in the registry's existing `tmux_window` field. Everything here is PURE: the
# tmux session name and the registered repositories are passed in, never read from the environment or
# the registry file, so the CLI boundary owns both lookups and these rules stay table-testable.

_SEPARATORS = "-_"
_SHORT_MAX = 10
_GENERIC_SUFFIXES = frozenset({"site", "data", "api", "app", "docs", "test", "system"})
_PLATFORMS = frozenset({"snowflake", "claude", "github", "aws", "azure", "google", "gcp", "supabase", "vercel"})
_LOW_PRIORITY = _GENERIC_SUFFIXES | _PLATFORMS


def validate_window_name(candidate: str, repository: str, session: str, repositories: dict) -> str | None:
    """Why `candidate` cannot be `repository`'s tmux window name, or None when it is valid.

    Rejected: empty; containing `.` or `:` (tmux target syntax); equal to the tmux session name
    (`session:window` would then be ambiguous); equal to any OTHER registered repository's name or its
    `tmux_window`. `repository` itself is excluded from the collision scan -- a repository may keep its own
    name, and its current `tmux_window` is exactly what a re-set replaces.
    """
    if not candidate:
        return "window name must not be empty"
    if "." in candidate or ":" in candidate:
        return f"window name '{candidate}' must not contain '.' or ':' (tmux target syntax)"
    if candidate == session:
        return f"window name '{candidate}' equals the tmux session name"
    for other, entry in repositories.items():
        if other == repository:
            continue
        if candidate == other:
            return f"window name '{candidate}' is already the name of repository '{other}'"
        if candidate == ((entry or {}).get("tmux_window") or None):
            return f"window name '{candidate}' is already the tmux window of repository '{other}'"
    return None


def _segments(name: str) -> list[str]:
    return [s for s in re.split(f"[{_SEPARATORS}]", name) if s]


def _ranked_segments(repository: str, repositories: dict) -> list[str]:
    """The repository's segments, most distinctive first, each cut to `_SHORT_MAX`.

    Rank key: a generic suffix or common platform word loses, then a segment that another registered repository
    also uses loses (by how many do), then position (earlier wins) -- so the order is a pure function of the name
    and the registry, never of dict or set iteration order.
    """
    shared: dict[str, int] = {}
    for other in repositories:
        if other != repository:
            for seg in set(_segments(other)):
                shared[seg] = shared.get(seg, 0) + 1
    segments = _segments(repository)
    order = sorted(
        range(len(segments)),
        key=lambda i: (segments[i] in _LOW_PRIORITY, shared.get(segments[i], 0), i),
    )
    return [segments[i][:_SHORT_MAX].rstrip(_SEPARATORS) for i in order]


def derive_window_name(repository: str, session: str, repositories: dict) -> str:
    """Deterministic short window name for `repository`, falling back to longer forms on collision.

    Candidates, in order, first valid wins: the name itself when it is <= 10 chars; for 3+ segments ending in a
    generic suffix, the first segment plus the initials of the rest (`product-design-system` -> `product-ds`);
    for 3+ segments, their initials; then the single most distinctive segment (see `_ranked_segments`: generic
    suffixes, platform words and segments other repositories share lose, earlier wins ties). If none is valid,
    prefixes of length 11, 12, ... (trailing separators trimmed) are tried, and finally the full repository name,
    returned even if it is itself invalid -- it is the repository's identity and the last honest answer.
    """
    segments = _segments(repository)
    candidates: list[str] = []
    if len(repository) <= _SHORT_MAX:
        candidates.append(repository)
    elif len(segments) >= 3:
        if segments[-1] in _LOW_PRIORITY:
            candidates.append(f"{segments[0]}-{''.join(s[0] for s in segments[1:])}")
        candidates.append("".join(s[0] for s in segments))
        candidates = [c for c in candidates if len(c) <= _SHORT_MAX]
    candidates += _ranked_segments(repository, repositories)
    candidates += [repository[:n].rstrip(_SEPARATORS) for n in range(_SHORT_MAX + 1, len(repository))]
    for candidate in candidates:
        if candidate and validate_window_name(candidate, repository, session, repositories) is None:
            return candidate
    return repository


def needs_derivation(entry: dict | None, repository: str) -> bool:
    """True when `tmux_window` was never customized: absent, or still equal to the repository name."""
    current = (entry or {}).get("tmux_window")
    return not current or current == repository


def plan_key_migration(doc: object) -> tuple[str, dict | None]:
    """`(verdict, renamed)` for the registry's `projects` -> `repositories` key rename.

    Verdicts: `migrate` (has `projects`, no `repositories`; `renamed` is the document with the key
    renamed IN PLACE so entry order and every other key survive), `both` (conflict, left alone),
    `already` (only `repositories`), `neither` (nothing to rename), `invalid` (not an object).
    Anything but `migrate` returns `renamed=None`: the verb writes nothing.
    """
    if not isinstance(doc, dict):
        return "invalid", None
    has_old, has_new = "projects" in doc, "repositories" in doc
    if has_old and has_new:
        return "both", None
    if has_new:
        return "already", None
    if not has_old:
        return "neither", None
    return "migrate", {("repositories" if key == "projects" else key): value for key, value in doc.items()}
