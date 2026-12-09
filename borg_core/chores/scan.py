"""Stale-mention scan: places that still name something a branch removed or renamed. Deterministic, no model.

`candidates` reads a `git diff -U0` and returns what the diff took away: defined names, `--flags`, `borg <verb>` command
names, and the old path of every deleted or renamed file. `mentions` then looks for those in documentation and in code
comments with one `git grep`. A name that still appears in live code (not a comment, not prose of any kind) is not
gone, so it is dropped. Pure functions over text, except `mentions`, which only reads.
"""

from __future__ import annotations

import re
import subprocess
from pathlib import PurePosixPath
from typing import NamedTuple

MAX_CANDIDATES = 60
MIN_LEN = 5

_DEF = re.compile(r"^\s*(?:async\s+def|def|class|function|fn|func)\s+([A-Za-z_][\w-]*)")
_SHELL_FN = re.compile(r"^\s*(?:function\s+)?([A-Za-z_][\w-]*)\s*\(\)\s*\{?")
_CONST = re.compile(r"^\s*(?:export\s+|readonly\s+)?([A-Z][A-Z0-9_]{4,})=")
_PY_CONST = re.compile(r"^([A-Z][A-Z0-9_]{4,})\s*(?::[^=]+)?=")
_FLAG = re.compile(r"(?<![\w-])(--[a-z][a-z0-9]*(?:-[a-z0-9]+)*)")
_CASE_LABEL = re.compile(r"^\s*([a-z][a-z0-9-]*(?:\|[a-z][a-z0-9-]*)*)\)")
_LIVE_PREFIX = {"borg.zsh": "borg", "drone.zsh": "drone"}

_DOC_DIRS = ("docs/", "skills/", "agents/")
_NOT_DOCS = ("docs/plans/assimilated/", "docs/plans/severed/", ".borg/", "docs/agents/learned.md")
_PROSE_EXT = {".md", ".markdown", ".txt", ".rst"}
_COMMENT_EXT = {
    ".py": ("#",),
    ".sh": ("#",),
    ".zsh": ("#",),
    ".bash": ("#",),
    ".bats": ("#",),
    ".js": ("//",),
    ".ts": ("//",),
    ".tsx": ("//",),
    ".go": ("//",),
    ".rs": ("//",),
    ".lua": ("--",),
}


class Candidate(NamedTuple):
    """Something the diff took away. `kind` is name, flag, command or path; `pattern` is what to look for."""

    pattern: str
    kind: str


class Mention(NamedTuple):
    """One documentation or comment line that still names a removed `pattern`."""

    path: str
    line: int
    pattern: str
    kind: str


class Diff(NamedTuple):
    """A unified diff split into removed lines (file, text), all added text, and deleted or renamed paths."""

    removed: list[tuple[str, str]]
    added: str
    gone_paths: list[str]


def parse_diff(text: str) -> Diff:
    """Split a unified diff into removed lines, all added text, and deleted or renamed paths."""
    removed: list[tuple[str, str]] = []
    added: list[str] = []
    gone: list[str] = []
    old = ""
    for raw in text.splitlines():
        if raw.startswith("diff --git "):
            m = re.match(r"diff --git a/(.+) b/(.+)$", raw)
            old = m[1] if m else ""
        elif raw.startswith("rename from "):
            gone.append(raw[len("rename from ") :])
        elif raw.startswith("deleted file mode"):
            gone.append(old)
        elif raw.startswith("---") or raw.startswith("+++"):
            continue
        # JUSTIFICATION: flat ladder over the diff line markers; a table would hide the order that matters
        elif raw.startswith("-"):  # pylint: disable=clean-arch-delegation
            removed.append((old, raw[1:]))
        elif raw.startswith("+"):
            added.append(raw[1:])
    return Diff(removed, "\n".join(added), [p for p in gone if p])


def _distinctive(name: str) -> bool:
    """A bare word is only worth chasing when it is unlikely to be ordinary prose."""
    if len(name) < MIN_LEN or name.startswith("__") or name.startswith("test_"):
        return False
    return "_" in name or "-" in name or len(name) >= 9 or (name != name.lower() and name != name.upper())


def candidates(diff: Diff) -> list[Candidate]:
    """Names, flags, commands and paths the diff removed and did not add back. At most MAX_CANDIDATES, paths first."""
    out: dict[str, str] = {}
    for path in diff.gone_paths:
        out.setdefault(path, "path")
    for path, line in diff.removed:
        names = [m.group(1) for r in (_DEF, _SHELL_FN, _CONST, _PY_CONST) if (m := r.match(line))]
        for name in names:
            if _distinctive(name):
                out.setdefault(name, "name")
        for flag in _FLAG.findall(line):
            if len(flag) >= MIN_LEN + 1:
                out.setdefault(flag, "flag")
        prefix = _LIVE_PREFIX.get(PurePosixPath(path).name)
        if prefix and (m := _CASE_LABEL.match(line)):
            for verb in m.group(1).split("|"):
                if len(verb) >= 3:
                    out.setdefault(f"{prefix} {verb}", "command")
    return [Candidate(p, k) for p, k in out.items() if not _present(p, diff.added)][:MAX_CANDIDATES]


def _present(pattern: str, text: str) -> bool:
    return re.search(_boundary(pattern), text) is not None


def _boundary(pattern: str) -> str:
    return r"(?<![\w./-])" + re.escape(pattern) + r"(?![\w-])"


def in_scope(path: str) -> bool:
    """Whether `path` is somewhere a mention counts as documentation."""
    if path.startswith(_NOT_DOCS):
        return False
    name = PurePosixPath(path).name
    return path.startswith(_DOC_DIRS) or name.upper().startswith("README") or name == "CLAUDE.md"


def _is_prose(path: str) -> bool:
    """Prose is never live code: a mention in a CHANGELOG or a nested notes file proves nothing about the code."""
    return PurePosixPath(path).suffix.lower() in _PROSE_EXT


def _is_comment(path: str, line: str) -> bool:
    """Whether the pattern in `line` sits in a comment: the line starts with one, or one opens before it."""
    markers = _COMMENT_EXT.get(PurePosixPath(path).suffix)
    if not markers:
        return False
    stripped = line.lstrip()
    return any(stripped.startswith(m) or f" {m} " in line for m in markers)


def _grep_lines(root: str, cands: list[Candidate], timeout: float) -> list[str]:
    """`path:line:text` for every tracked line naming any candidate (substring match; `mentions` tightens it)."""
    argv = ["git", "-C", root, "grep", "-I", "-n", "-F"]
    for c in cands:
        argv += ["-e", c.pattern]
    done = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, check=False)
    if done.returncode not in (0, 1):
        tail = done.stderr.strip().split("\n")[-1]
        raise RuntimeError(tail or f"git grep rc={done.returncode}")
    return done.stdout.split("\n")


def mentions(root: str, cands: list[Candidate], cap_timeout: float = 20.0) -> list[Mention]:
    """Find documentation and comment lines that still name a candidate; live code naming it clears the candidate."""
    if not cands:
        return []
    compiled = [(c, re.compile(_boundary(c.pattern))) for c in cands]
    live: set[str] = set()
    found: list[Mention] = []
    for raw in _grep_lines(root, cands, cap_timeout):
        path, _, rest = raw.partition(":")
        num, _, line = rest.partition(":")
        if not num.isdigit():
            continue
        for c, rx in compiled:
            if rx.search(line) is None:
                continue
            # JUSTIFICATION: one decision per hit, doc or comment counts, live code clears; flat reads best
            if in_scope(path) or _is_comment(path, line):  # pylint: disable=clean-arch-delegation
                found.append(Mention(path, int(num), c.pattern, c.kind))
            elif c.kind != "path" and not _is_prose(path):
                live.add(c.pattern)
    return [m for m in found if m.pattern not in live]
