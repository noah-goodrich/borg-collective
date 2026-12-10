"""`python3 -m borg_core.chores.cli run [--base <ref>] [-C <path>]`: the mechanical half of the chores before a push.

Prints stale mentions of what the branch removed or renamed, the findings of a separate read-only reviewer (see
review.py; BORG_CHORES_REVIEW=0 skips it), a five-line tidy checklist, and appends one row to the ledger. ALWAYS exits
0: a hook reads the ledger to learn the chore ran, and a failing chore must never hold a push. When a step fails it
prints one line saying which and carries on; the ledger row is written last and on every path.
"""

from __future__ import annotations

import json
import sys
from collections.abc import Callable
from pathlib import Path

from borg_core import paths, proc, retention, timefmt
from borg_core.chores import review, scan

LEDGER_NAME = "chores-ledger.jsonl"
MAX_MENTION_LINES = 20
GIT_TIMEOUT = 15.0
CHECKLIST = (
    "Re-read the whole branch diff, top to bottom, as a reviewer would.",
    "Remove duplication the branch added.",
    "Prefer the simpler form where two work.",
    "Delete dead code the change left behind.",
    "Fix comments and docs that no longer match the code.",
)


def ledger_path() -> Path:
    """The append-only ledger of `borg chores run` calls, under the state root."""
    return paths.state_root() / LEDGER_NAME


def _git(cwd: str, *args: str) -> str | None:
    """Stdout of a git command run in `cwd`, stripped, or None when it failed."""
    result = proc.run_capture(["git", "-C", cwd, *args], timeout=GIT_TIMEOUT)
    if result is None or result[0] != 0:
        return None
    return result[1].strip()


def append_ledger(repository: str, branch: str, head: str, result: review.Review | None = None) -> bool:
    """Append one row; True when written. Rotates first. Never raises.

    The row also carries the reviewer's status, finding count and cost. `findings` is null unless it answered with
    finding lines; `cost_usd` is null unless claude reported one.
    """
    result = result or review.Review(review.STATUS_OFF)
    row = {
        "ts": timefmt.now_iso(),
        "repository": repository,
        "branch": branch,
        "head": head,
        "review": result.status,
        "findings": result.findings,
        "cost_usd": result.cost_usd,
    }
    path = ledger_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        retention.rotate_log(path)
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row) + "\n")
        return True
    except OSError:
        return False


def resolve_base(root: str, requested: str | None, git: Callable[..., str | None] = _git) -> str | None:
    """The ref to compare against: `--base`, else origin's default branch, else the first of main and master.

    `git` runs one git command in `root` and returns its stripped stdout or None; the one-time stop injects its own.
    """
    if requested:
        return requested
    head = git(root, "symbolic-ref", "--short", "refs/remotes/origin/HEAD")
    for ref in (head, "origin/main", "origin/master", "main", "master"):
        if ref and git(root, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}") is not None:
            return ref
    return None


def report_mentions(found: list[scan.Mention]) -> list[str]:
    """Report lines for the mentions, at most MAX_MENTION_LINES of them, then a count of the rest."""
    if not found:
        return ["stale mentions: none found"]
    lines = [f"stale mentions ({len(found)}): still named, but the branch removed or renamed it"]
    for m in found[:MAX_MENTION_LINES]:
        lines.append(f"  {m.path}:{m.line}  {m.pattern}  ({m.kind})")
    if len(found) > MAX_MENTION_LINES:
        lines.append(f"  ... and {len(found) - MAX_MENTION_LINES} more not shown")
    return lines


def run(base: str | None, cwd: str) -> list[str]:
    """Do the chore in `cwd`: return the lines to print. Writes the ledger row last, on every path."""
    out: list[str] = []
    root = _git(cwd, "rev-parse", "--show-toplevel")
    branch = head = ""
    result = review.Review(review.STATUS_OFF)
    try:
        if root is None:
            out.append("chores: not a git repository, nothing to check")
            root = cwd
        else:
            branch = _git(root, "rev-parse", "--abbrev-ref", "HEAD") or ""
            head = _git(root, "rev-parse", "HEAD") or ""
            lines, target = _scan_lines(root, base, branch)
            out.extend(lines)
            if review.enabled():
                result = _review(root, branch, target)
                out.extend(result.lines)
    # JUSTIFICATION: always exit 0; say what failed and move on
    except Exception as exc:  # pylint: disable=broad-exception-caught  # noqa: BLE001
        out.append(f"chores: the stale-mention scan failed ({type(exc).__name__}: {exc}); continuing")
    out.append("tidy checklist:")
    out.extend(f"  {i}. {item}" for i, item in enumerate(CHECKLIST, 1))
    if not append_ledger(root or cwd, branch, head, result):
        out.append("chores: could not write the ledger row")
    return out


def _scan_lines(root: str, base: str | None, branch: str) -> tuple[list[str], tuple[str, str] | None]:
    """The scan's lines and, when a base and merge base were found, `(ref, merge_base)` for the reviewer."""
    ref = resolve_base(root, base)
    if ref is None:
        return ["chores: no base branch found (try --base <ref>); stale-mention scan skipped"], None
    merge_base = _git(root, "merge-base", ref, "HEAD")
    if merge_base is None:
        return [f"chores: no merge base with {ref}; stale-mention scan skipped"], None
    text = _git(root, "diff", "-U0", "-M", "--no-color", "--no-ext-diff", merge_base)
    if text is None:
        return ["chores: git diff failed; stale-mention scan skipped"], (ref, merge_base)
    header = f"borg chores: {branch or 'HEAD'} against {ref} (merge base {merge_base[:9]})"
    return [header, *report_mentions(scan.mentions(root, scan.candidates(scan.parse_diff(text))))], (ref, merge_base)


def _review(root: str, branch: str, target: tuple[str, str] | None) -> review.Review:
    """Launch the read-only reviewer over the branch diff; a status and one line when there is nothing to review."""
    if target is None:
        return review.Review(review.STATUS_ERROR, ["chores review: no base to diff against; using the checklist alone"])
    ref, merge_base = target
    text = _git(root, "diff", "-M", "--no-color", "--no-ext-diff", merge_base)
    if not text:
        return review.Review(review.STATUS_ERROR, ["chores review: the branch diff is empty or unreadable; skipped"])
    return review.review(root, ref, merge_base, branch, text)


def parse_args(args: list[str]) -> tuple[str | None, str | None, list[str]]:
    """`(base, directory, notes)` from `run`'s options: `--base <ref>` and `-C <path>`.

    An option it does not know, or one missing its value, becomes a note line: the chore still runs and exits 0.
    """
    base: str | None = None
    directory: str | None = None
    notes: list[str] = []
    rest = args[1:] if args[:1] == ["run"] else args
    i = 0
    while i < len(rest):
        arg = rest[i]
        if arg in ("--base", "-C"):
            if i + 1 >= len(rest):
                notes.append(f"chores: {arg} needs a value; ignored")
                break
            if arg == "--base":
                base = rest[i + 1]
            else:
                directory = rest[i + 1]
            i += 2
            continue
        notes.append(f"chores: unknown option {arg}; ignored (known: --base <ref>, -C <path>)")
        i += 1
    return base, directory, notes


def main(argv: list[str] | None = None) -> None:
    """Parse `run [--base <ref>] [-C <path>]`, run it, print. Exits 0 whatever happens, a usage slip included."""
    base, directory, notes = parse_args(list(sys.argv[1:] if argv is None else argv))
    try:
        lines = [*notes, *run(base, str(Path(directory).resolve()) if directory else str(Path.cwd()))]
    # JUSTIFICATION: last resort; nothing here may fail a caller
    except Exception as exc:  # pylint: disable=broad-exception-caught  # noqa: BLE001
        lines = [*notes, f"chores: failed ({type(exc).__name__}: {exc}); continuing"]
    print("\n".join(lines))


if __name__ == "__main__":
    main()
