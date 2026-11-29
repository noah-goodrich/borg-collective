"""The ONE shared plan resolver for Python readers (the shell twin is `lib/plan-resolve.sh`; keep them in step).

`PROJECT_PLAN.md` is an untracked link to the in-flight directive (#538), so a worktree made by anything but `borg
start` or `drone` (a nanoprobe, a verify run, a plain `git worktree add`) has no link of its own. This resolves the
plan the way the old tracked file behaved: every worktree had it.

Resolution order:
  (a) `<root>/PROJECT_PLAN.md` when it exists or is a link. A dangling link is returned as is, so a caller's own
      dangling-link handling (`is_file()` on the result, or naming the target) is unchanged.
  (b) In a LINKED worktree (git dir differs from git common dir): the main worktree's `PROJECT_PLAN.md` link target,
      when it is a relative path under `docs/plans/` and the same path exists in THIS worktree. Directives are
      tracked, so the branch has its own copy, as the old tracked file did.
  (c) Otherwise no plan.
In every case a link into `docs/plans/assimilated/` is a finished plan, which is no plan.
"""

from __future__ import annotations

import os
from pathlib import Path

from borg_core import proc

PLAN_NAME = "PROJECT_PLAN.md"
_PLANS_DIR = "docs/plans"
_FINISHED_DIR = "docs/plans/assimilated/"
_GIT_TIMEOUT_SECONDS = 5.0


def _is_finished(target: str) -> bool:
    """True when a link target names a finished plan (anything under `docs/plans/assimilated/`)."""
    return _FINISHED_DIR in target.replace("\\", "/")


def physical_path(path: str | Path) -> str:
    """`path` with its directory resolved physically, so an absolute link, `./docs/...` and `/var` vs `/private/var`
    spellings of one file compare equal. A missing directory leaves the path as given."""
    given = os.fspath(path)
    parent, name = os.path.split(given)
    if parent and os.path.isdir(parent):
        return os.path.join(os.path.realpath(parent), name)
    return given


def _git(root: Path, *args: str) -> str:
    """Stdout of `git -C root <args>` stripped, or "" when git is absent, fails, or is too slow."""
    answer = proc.run_capture(["git", "-C", str(root), *args], timeout=_GIT_TIMEOUT_SECONDS)
    return answer[1].strip("\n") if answer is not None and answer[0] == 0 else ""


def _main_link_target(root: Path) -> str:
    """The main worktree's `PROJECT_PLAN.md` link target when `root` is a linked worktree, else ""."""
    if not (root / ".git").is_file():
        return (
            ""  # a linked worktree's `.git` is a FILE; a main checkout's is a directory. No fork for the common case.
        )
    git_dir, common = _git(root, "rev-parse", "--git-dir"), _git(root, "rev-parse", "--git-common-dir")
    if not git_dir or not common or physical_path(root / git_dir / "x") == physical_path(root / common / "x"):
        return ""
    first = (_git(root, "worktree", "list", "--porcelain").splitlines() or [""])[0]
    if not first.startswith("worktree "):
        return ""
    link = Path(first[len("worktree ") :]) / PLAN_NAME
    return os.readlink(link) if link.is_symlink() else ""


def resolve_plan(root: str | Path) -> Path | None:
    """The plan file for the worktree at `root`, or None when there is no plan. See the module docstring."""
    top = Path(root)
    plan = top / PLAN_NAME
    if plan.is_symlink() or plan.exists():
        if plan.is_symlink() and plan.exists() and _is_finished(os.readlink(plan)):
            return None
        return plan
    target = _main_link_target(top)
    if target.startswith("./"):
        target = target[2:]
    if not target or target.startswith("/") or ".." in target or target.split("/", 2)[:2] != _PLANS_DIR.split("/"):
        return None
    if _is_finished(target) or not (top / target).is_file():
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
