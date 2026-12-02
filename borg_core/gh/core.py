"""Pure logic for the PR verbs: classify a check rollup and decide when a wait is over.

No subprocess, no clock of its own, no environment. `cli.py` supplies the I/O callables.
"""

from __future__ import annotations

import re
from typing import Callable, NamedTuple

GREEN, FAILING, PENDING, NO_RUNNER = "green", "failing", "pending", "cancelled-no-runner"
EXIT = {GREEN: 0, FAILING: 1, PENDING: 2, NO_RUNNER: 3}
_ZERO_TIME = "0001-01-01T00:00:00Z"
_GOOD = {"SUCCESS", "SKIPPED", "NEUTRAL"}
_RUN_ID = re.compile(r"/actions/runs/(\d+)")
EMPTY_ROLLUP_GRACE_POLLS = 3


def _bucket(check: dict) -> str:
    """Return pass | fail | pending | no_runner for one rollup entry (CheckRun or StatusContext)."""
    if "state" in check and "conclusion" not in check:  # StatusContext
        state = (check.get("state") or "").upper()
        return {"SUCCESS": "pass", "PENDING": "pending", "EXPECTED": "pending"}.get(state, "fail")
    if (check.get("status") or "").upper() != "COMPLETED":
        return "pending"
    conclusion = (check.get("conclusion") or "").upper()
    if conclusion in _GOOD:
        return "pass"
    if conclusion == "CANCELLED" and (check.get("startedAt") or _ZERO_TIME) == _ZERO_TIME:
        return "no_runner"
    return "fail"


def _name(check: dict) -> str:
    return check.get("name") or check.get("context") or "?"


def classify(view: dict) -> dict:
    """Summarise a `gh pr view --json statusCheckRollup,...` payload into the gate document."""
    counts = {"pass": 0, "fail": 0, "pending": 0, "cancelled_no_runner": 0}
    failing: list[str] = []
    run_ids: list[str] = []
    for check in view.get("statusCheckRollup") or []:
        bucket = _bucket(check)
        counts["cancelled_no_runner" if bucket == "no_runner" else bucket] += 1
        if bucket == "fail":
            failing.append(_name(check))
        if bucket == "no_runner":
            found = _RUN_ID.search(check.get("detailsUrl") or "")
            # JUSTIFICATION: stdlib stream/regex/method access is a two-step chain by design
            run_id = found.group(1) if found else ""  # pylint: disable=clean-arch-demeter
            if run_id and run_id not in run_ids:
                run_ids.append(run_id)
    if counts["fail"]:
        verdict = FAILING
    elif counts["cancelled_no_runner"]:
        verdict = NO_RUNNER
    elif counts["pending"]:
        verdict = PENDING
    else:
        verdict = GREEN
    return {
        "head": view.get("headRefOid", ""),
        "state": view.get("state", ""),
        "verdict": verdict,
        "checks": counts,
        "failing": failing,
        "rerun_run_ids": run_ids,
        "merge_state": view.get("mergeStateStatus", ""),
        "empty": not view.get("statusCheckRollup"),
    }


# JUSTIFICATION: independent keyword-passed knobs of the poll loop; a config object would just rename them
def wait_for_verdict(  # pylint: disable=too-many-arguments,too-many-positional-arguments
    fetch: Callable[[], dict],
    sleep: Callable[[], None],
    expired: Callable[[], bool],
    on_no_runner: Callable[[dict], bool] | None = None,
    grace_polls: int = 3,
    stale_head: str = "",
    empty_grace: int = 0,
) -> dict:
    """Poll `fetch` until the verdict is terminal or `expired()`; return the last gate document.

    Terminal: green, failing, or no-runner. A no-runner verdict first goes to `on_no_runner(doc)`; if that
    returns True (a rerun was issued) the verdict is treated as pending for `grace_polls` consecutive polls,
    because the rollup can lag the rerun; past that it is terminal. Without a handler it is terminal at once.
    `stale_head` (the head before an update-branch) keeps a green pending until the head differs, so a green on
    the old head never counts. `empty_grace` keeps an empty rollup pending for that many polls (checks may not
    have registered yet); after the grace an empty rollup is green (a repo with no checks).
    The returned doc carries `timed_out` True when `expired()` ended the wait while still pending.
    """
    seen_after_rerun = 0
    rerun_issued = False
    empty_polls = 0
    while True:
        doc = classify(fetch())
        doc["timed_out"] = False
        if doc["verdict"] == GREEN and (
            (stale_head and doc["head"] == stale_head) or (doc["empty"] and empty_polls < empty_grace)
        ):
            doc["verdict"] = PENDING
        empty_polls += doc["empty"]
        verdict = doc["verdict"]
        if verdict == NO_RUNNER:
            if rerun_issued:
                seen_after_rerun += 1
                if seen_after_rerun >= grace_polls:
                    return doc
            elif on_no_runner is not None and on_no_runner(doc):
                rerun_issued = True
            else:
                return doc
        elif verdict != PENDING:
            return doc
        else:
            seen_after_rerun = 0
        if expired():
            doc["timed_out"] = True
            return doc
        sleep()


# The merge methods in the order land tries them: the first one the repository allows wins.
METHOD_ORDER = (("squash", "squashMergeAllowed"), ("merge", "mergeCommitAllowed"), ("rebase", "rebaseMergeAllowed"))
SAME_DIFF, NEW_DIFF, UNREADABLE = "same-diff", "new-diff", "unreadable"


def merge_method(settings: dict) -> str:
    """Return the first method of `METHOD_ORDER` that `gh repo view --json ...Allowed` says is allowed, or ''."""
    for method, key in METHOD_ORDER:
        if settings.get(key) is True:
            return method
    return ""


_BINARY = re.compile(r"^(Binary files .* differ|GIT binary patch)$", re.MULTILINE)
_MODE = re.compile(r"^(?:old mode|new mode|new file mode|deleted file mode) .*$", re.MULTILINE)
_SHA = re.compile(r"[0-9a-f]{40}")


def is_full_sha(text: str) -> bool:
    """True for a full 40-hex lowercase commit SHA, the only form land and tally accept."""
    return bool(_SHA.fullmatch(text))


def compare_diffs(saved_id: str, live_id: str, saved: str = "", live: str = "") -> str:
    """Compare two `git patch-id` values; an empty id on either side is UNREADABLE, never a match.

    `git patch-id` ignores the content of a binary change, so equal ids are SAME_DIFF only when neither diff has one.
    It hashes mode lines only from git 2.39, so the mode lines of the two diffs are compared here on any git.
    """
    if not saved_id or not live_id:
        return UNREADABLE
    if saved_id != live_id or _BINARY.search(saved) or _BINARY.search(live):
        return NEW_DIFF
    if _MODE.findall(saved) != _MODE.findall(live):
        return NEW_DIFF
    return SAME_DIFF


MAX_ROUNDS, MAX_HEAD_MOVES, MAX_FIXES = 3, 2, 2
ROUNDS, HEAD_MOVES, FIXES = "rounds", "head-moves", "fix-attempts"
COUNTER_PREFIX = "borg-verify: counters "
_COUNTER = re.compile(r"^borg-verify: counters rounds (\d+)/\d+, head moves (\d+)/\d+, fix attempts (\d+)/\d+")


class Counts(NamedTuple):
    """The three per-PR ceilings' running totals."""

    rounds: int = 0
    head_moves: int = 0
    fixes: int = 0


def latest_counts(bodies: list[str]) -> Counts:
    """Read the counters from the latest comment that starts `COUNTER_PREFIX`; none yet means all zero.

    Raises ValueError when that comment does not parse: a counter nobody can read must not restart at zero.
    """
    mine = [body.strip() for body in bodies if body.strip().startswith(COUNTER_PREFIX)]
    if not mine:
        return Counts()
    for numbers in _COUNTER.findall(mine[-1]):
        return Counts(*(int(number) for number in numbers))
    raise ValueError(f"unreadable counter comment: {mine[-1][:120]!r}")


def bump(counts: Counts, add: Counts) -> tuple[Counts, str]:
    """Add `add` (0 or 1 per counter) to `counts`. Return (new counts, "") or (unchanged counts, ceiling named).

    A fix needs a re-run and a re-run is a `/code-review` round, so a fix with the rounds spent is a rounds ceiling.
    """
    if add.rounds and counts.rounds + 1 > MAX_ROUNDS:
        return counts, ROUNDS
    if add.head_moves and counts.head_moves + 1 > MAX_HEAD_MOVES:
        return counts, HEAD_MOVES
    if add.fixes and counts.fixes + 1 > MAX_FIXES:
        return counts, FIXES
    if add.fixes and counts.rounds >= MAX_ROUNDS:
        return counts, ROUNDS
    return Counts(counts.rounds + add.rounds, counts.head_moves + add.head_moves, counts.fixes + add.fixes), ""


def counter_comment(counts: Counts, sha: str) -> str:
    """The PR comment body that carries `counts` to a later session."""
    return (
        f"{COUNTER_PREFIX}rounds {counts.rounds}/{MAX_ROUNDS}, head moves {counts.head_moves}/{MAX_HEAD_MOVES}, "
        f"fix attempts {counts.fixes}/{MAX_FIXES} at {sha}"
    )
