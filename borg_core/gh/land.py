"""`borg pr land` and `borg pr tally`: the merge step and the counter comment of the borg-verify gate.

Each function returns (exit code, JSON document, stderr message); `cli.py` does the printing. gh calls go
through `shell`, every decision through `core`.
"""

from __future__ import annotations

import re
import time
from pathlib import Path
from typing import NamedTuple

from borg_core.gh import core, shell

LAND_MERGED, LAND_NEW_DIFF, LAND_SAME_DIFF, LAND_UNREADABLE, LAND_REFUSED, LAND_BASE_MERGED = 0, 1, 2, 3, 4, 5
LAND_BASE_NEW_DIFF = 7
TALLY_OK, TALLY_ROUNDS, TALLY_HEAD_MOVES, TALLY_FIXES = 0, 2, 3, 4
GH_ERROR = 6
READ_ATTEMPTS = 3
UPDATE_WAIT_S, UPDATE_POLL_S = 30.0, 2.0
# gh prints "... is not mergeable: the head branch is not up to date with the base branch." for a BEHIND branch
# (cli/cli pkg/cmd/pr/merge/merge.go, blockedReason); "out of date" is kept as a looser match for other gh wordings.
_OUT_OF_DATE = re.compile(r"out of date|not up to date", re.IGNORECASE)
_CEILING_CODE = {core.ROUNDS: TALLY_ROUNDS, core.HEAD_MOVES: TALLY_HEAD_MOVES, core.FIXES: TALLY_FIXES}

Outcome = tuple[int, dict, str]


class Saved(NamedTuple):
    """The diff saved at the verified head and its patch-id, computed once."""

    text: str
    patch_id: str


def _out(code: int, n: int, result: str, sha: str, message: str, **extra) -> Outcome:
    return code, {"n": n, "result": result, "verified": sha, **extra}, message


def _moved(n: int, repo: str, sha: str, saved: Saved) -> Outcome:
    """The live head is not `sha`: say whether the diff changed. Reads head, diff, head until two reads agree."""
    head = ""
    for _ in range(READ_ATTEMPTS):
        head = shell.view(n, repo).get("headRefOid", "")
        text = shell.diff(n, repo)
        if shell.view(n, repo).get("headRefOid", "") == head:
            break
    else:
        return _out(LAND_UNREADABLE, n, core.UNREADABLE, sha, f"#{n} head kept moving while its diff was read")
    if head == sha:  # update-branch succeeded but the rollup has not caught up: nothing moved yet
        return _out(LAND_REFUSED, n, "head-unchanged", sha, f"#{n} update-branch did not move the head from {sha}")
    verdict = core.compare_diffs(saved.patch_id, shell.patch_id(text), saved.text, text)
    if verdict == core.UNREADABLE:
        return _out(LAND_UNREADABLE, n, verdict, sha, f"#{n} diff unreadable at {head} (empty diff or patch-id)")
    code = LAND_SAME_DIFF if verdict == core.SAME_DIFF else LAND_NEW_DIFF
    return _out(code, n, verdict, sha, f"#{n} head moved {sha} -> {head}: {verdict}", head=head)


def _update_branch(n: int, repo: str, sha: str, saved: Saved) -> Outcome:
    """Merge the base into the branch, wait for the head to change, then apply the diff rule to the new head.

    Nothing that follows this call's own update-branch is a head move by someone else: same diff is 5, a changed diff
    is 7, and neither spends the head-move budget.
    """
    urc, umsg = shell.update_branch(n, repo, rebase=False)
    if urc != 0:
        return _out(LAND_REFUSED, n, "update-branch-failed", sha, f"#{n} update-branch failed: {umsg}")
    deadline = time.monotonic() + UPDATE_WAIT_S
    while shell.view(n, repo).get("headRefOid", "") == sha and time.monotonic() < deadline:
        time.sleep(UPDATE_POLL_S)
    code, doc, message = _moved(n, repo, sha, saved)
    merged = f"#{n} base merged into the branch: {message}"
    if code == LAND_SAME_DIFF:  # the base merge landed and the PR's own diff is unchanged: re-gate, no head move
        return LAND_BASE_MERGED, {**doc, "result": "base-merged"}, merged
    if code == LAND_NEW_DIFF:  # the base merge changed the diff: re-verify the new head, still no head move
        return LAND_BASE_NEW_DIFF, {**doc, "result": "base-merged-new-diff"}, merged
    if code == LAND_REFUSED:
        return code, doc, f"#{n} update-branch did not move the head from {sha}: {umsg}"
    return code, doc, message


def _refused(n: int, repo: str, sha: str, saved: Saved, msg: str) -> Outcome:
    """gh refused the merge: a moved head takes the diff rule, an out-of-date branch is updated by merge, else 4."""
    now = shell.view(n, repo)
    if now.get("headRefOid", "") != sha:
        return _moved(n, repo, sha, saved)
    if now.get("mergeStateStatus") != "BEHIND" or not _OUT_OF_DATE.search(msg):
        return _out(LAND_REFUSED, n, "refused", sha, f"#{n} merge refused ({now.get('mergeStateStatus')}): {msg}")
    return _update_branch(n, repo, sha, saved)


def land(n: int, repo: str, sha: str, diff_file: str) -> Outcome:
    """Merge PR `n` at the verified `sha`, or say why not.

    0 merged; 1 head moved and the diff changed; 2 head moved and the diff is the same; 3 a diff or patch-id is
    empty or unreadable; 4 refused for another reason (gh's message); 5 the base was merged into the branch by
    this call and the PR's own diff is unchanged (re-gate the new head); 6 gh failed; 7 the base was merged in by this
    call and the diff changed (re-verify the new head). Exits 5 and 7 are not head moves by the author. Never `--admin`.
    """
    try:
        saved = Path(diff_file).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        saved = ""
    saved_diff = Saved(saved, shell.patch_id(saved))
    if not saved_diff.patch_id:
        return _out(LAND_UNREADABLE, n, core.UNREADABLE, sha, f"#{n} saved diff {diff_file} is empty or unreadable")
    method = core.merge_method(shell.repo_settings(repo))
    if not method:
        raise shell.GhError("the repository allows no merge method (squash, merge, rebase)")
    if shell.view(n, repo).get("headRefOid", "") != sha:
        return _moved(n, repo, sha, saved_diff)
    rc, msg = shell.merge(n, sha, method, repo, delete_branch=False)
    if rc == 0:
        return _out(LAND_MERGED, n, "merged", sha, f"#{n} merged at {sha} ({method})", method=method)
    return _refused(n, repo, sha, saved_diff, msg)


def tally(n: int, repo: str, sha: str, add: core.Counts) -> Outcome:
    """Read the latest counter comment on PR `n`, add one to each requested counter, and post the new comment.

    0 recorded; 2 the rounds ceiling (3), 3 the head-move ceiling (2), 4 the fix-attempt ceiling (2): nothing is
    posted and the counters are unchanged; 6 gh failed or the latest counter comment cannot be read.
    """
    try:
        before = core.latest_counts(shell.comment_bodies(n, repo))
    except ValueError as exc:
        raise shell.GhError(str(exc)) from exc
    after, exceeded = core.bump(before, add)
    doc: dict = {"n": n, "rounds": after.rounds, "head_moves": after.head_moves, "fix_attempts": after.fixes}
    if exceeded:
        doc["exceeded"] = exceeded
        return _CEILING_CODE[exceeded], doc, f"#{n} {exceeded} ceiling reached: {core.counter_comment(before, sha)}"
    if after != before:
        shell.post_comment(n, core.counter_comment(after, sha), repo)
    return TALLY_OK, doc, f"#{n} {core.counter_comment(after, sha)}"
