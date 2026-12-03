"""The ONE shared plan resolver for Python readers (the shell twin is `lib/plan-resolve.sh`; keep them in step).

`PROJECT_PLAN.md` is an untracked link to the in-flight directive (#538), so a worktree made by anything but `borg
start` or `drone` (a nanoprobe, a verify run, a plain `git worktree add`) has no link of its own. This resolves the
plan the way the old tracked file behaved: every worktree had it.

Resolution order:
  (a) `<root>/PROJECT_PLAN.md` when it exists or is a link. A dangling link is returned as is, so a caller's own
      dangling-link handling (`is_file()` on the result, or naming the target) is unchanged.
  (b) In a LINKED worktree (its `.git` is a file; read from `.git` and `commondir`, never by forking git): the
      main worktree's `PROJECT_PLAN.md` link target,
      when it is a relative path under `docs/plans/` and the same path exists in THIS worktree. Directives are
      tracked, so the branch has its own copy, as the old tracked file did.
  (c) Otherwise no plan.
In every case a link into `docs/plans/assimilated/` is a finished plan, which is no plan.
"""

from __future__ import annotations

import os
from pathlib import Path

PLAN_NAME = "PROJECT_PLAN.md"
_PLANS_DIR = "docs/plans"
_FINISHED_DIR = "docs/plans/assimilated/"


def _is_finished(target: str) -> bool:
    """True when a link target names a finished plan (anything under `docs/plans/assimilated/`)."""
    return _FINISHED_DIR in target.replace("\\", "/")


def copyable_target(raw: str) -> str:
    """`raw`, a link target read from some checkout's `PROJECT_PLAN.md`, as the relative path another worktree of the
    same repository can use, or "". Only a relative path under `docs/plans/` that does not climb out with `..` and is
    not a finished plan qualifies; a leading `./` is dropped. The shell twin is `_borg_plan_copy_target`."""
    target = raw[2:] if raw.startswith("./") else raw
    if not target or target.startswith("/") or ".." in target or target.split("/", 2)[:2] != _PLANS_DIR.split("/"):
        return ""
    return "" if _is_finished(target) else target


def physical_path(path: str | Path) -> str:
    """`path` with its directory resolved physically, so an absolute link, `./docs/...` and `/var` vs `/private/var`
    spellings of one file compare equal. A missing directory leaves the path as given."""
    given = os.fspath(path)
    parent, name = os.path.split(given)
    if parent and os.path.isdir(parent):
        return os.path.join(os.path.realpath(parent), name)
    return given


def _first_line(path: Path) -> str:
    """The first line of a small text file, or "" when it cannot be read."""
    try:
        return path.read_text(encoding="utf-8", errors="replace").split("\n", 1)[0].strip()
    except OSError:
        return ""


def _main_link_target(root: Path) -> str:
    """The main worktree's `PROJECT_PLAN.md` link target when `root` is a linked worktree, else "".

    READ FROM THE FILES, NEVER BY FORKING GIT (`borg link --local` pins its fork count; see `link/shell.py`
    `read_git_identity`): a linked worktree's `.git` is a FILE reading `gitdir: <git dir>`, that git dir holds a
    `commondir` file naming the shared `.git`, and the main worktree is that `.git`'s parent. A main checkout's `.git`
    is a directory, so the common case stops at one stat. The shell twin does the same, line for line."""
    first = _first_line(root / ".git") if (root / ".git").is_file() else ""
    if not first.startswith("gitdir:"):
        return ""
    git_dir = root / first[len("gitdir:") :].strip()
    shared = _first_line(git_dir / "commondir")
    if not shared:
        return ""
    common = os.path.realpath(git_dir / shared)
    if os.path.basename(common) != ".git":
        return ""
    link = Path(os.path.dirname(common)) / PLAN_NAME
    return os.readlink(link) if link.is_symlink() else ""


def resolve_plan(root: str | Path) -> Path | None:
    """The plan file for the worktree at `root`, or None when there is no plan. See the module docstring."""
    top = Path(root)
    plan = top / PLAN_NAME
    if plan.is_symlink() or plan.exists():
        if plan.is_symlink() and plan.exists() and _is_finished(os.readlink(plan)):
            return None
        return plan
    target = copyable_target(_main_link_target(top))
    if not target or not (top / target).is_file():
        return None
    return top / target


def inflight_directive(root: str | Path) -> str:
    """The physical path of the directive the plan IS, or "" (no plan, or a plain file that is its own plan).

    The in-flight directive is the plan, not a pending directive, so every pending listing leaves it out."""
    top = Path(root)
    plan = resolve_plan(top)
    if plan is None:
        return ""
    if os.path.islink(plan):
        target = os.readlink(plan)
        return physical_path(target if os.path.isabs(target) else top / target)
    return "" if plan == top / PLAN_NAME else physical_path(plan)
