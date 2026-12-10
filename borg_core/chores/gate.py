"""The one-time stop: a nanoprobe's first `git push` or `gh pr create` is denied ONCE unless `borg chores run` ran.

`hooks/borg-chores-gate.sh` feeds the PreToolUse payload to `main`. The design rules, all pinned by test_gate.py:

- Ask only whether the chore RAN, never whether it came back clean.
- Stop once per agent: the "already stopped" marker is created with O_EXCL, so concurrent hooks produce one deny, and
  nothing re-arms it (a commit, rebase, amend, force-push or second `gh pr create` all pass).
- A backstop caps the stops per (repository, branch) at MAX_STOPS across all agents, so a bug in the agent key
  cannot loop.
- Every error allows. The gate never blocks on something it could not check.
- A total deadline (TOTAL_DEADLINE, below the 5 s the hook is registered with) bounds the whole decision: when slow git
  runs past it the push is allowed and one row logs `deadline-allowed`, instead of the hook being killed mid-decision.

State lives under `<state root>/chores-gate/`: `ran/<key>` (chores ran), `stopped/<key>` (already stopped; the content
is `pending` until the deny text was written, then `delivered`) and `slots/<branch>/<n>` (one file per stop). Every
outcome appends one row to `chores-gate.jsonl` in the state root.
"""

from __future__ import annotations

import hashlib
import json
import os
import sys
import time
from pathlib import Path
from typing import NamedTuple

from borg_core import paths, proc, retention, timefmt
from borg_core.chores import cli as chores_cli
from borg_core.chores import core

NANOPROBE_TYPES = ("borg-collective:borg-nanoprobe", "borg-nanoprobe")
GIT_TIMEOUT = 3.0
TOTAL_DEADLINE = 4.0
MAX_STOPS = 2
LOG_NAME = "chores-gate.jsonl"
GATE_DIR = "chores-gate"

IGNORED = ""
SATISFIED = "satisfied"
EXEMPT_DOCS_ONLY = "exempt-docs-only"
WOULD_BLOCK = "would-block"
BLOCKED = "blocked"
ALLOWED_AFTER_BLOCK = "allowed-after-block"
BLOCKED_UNDELIVERED = "blocked-undelivered"
BACKSTOP_ALLOWED = "backstop-allowed"
ERROR_ALLOWED = "error-allowed"
DEADLINE_ALLOWED = "deadline-allowed"

DENY_TEXT = (
    "borg chores gate: this push is stopped once.\n"
    "Run `borg chores run`, tidy what your whole branch diff shows, and fix the stale mentions it lists.\n"
    "Then push again: your next push goes through whether or not you did.\n"
)


class Decision(NamedTuple):
    """`outcome` is one of the constants above (IGNORED writes no log row); a non-empty `deny` denies."""

    outcome: str
    deny: str = ""
    marker: Path | None = None


class Repo(NamedTuple):
    """The repository a command targets: its toplevel, current branch and whether borg lives there."""

    toplevel: str
    branch: str
    managed: bool


class GateError(Exception):
    """A step the gate could not complete (git timed out, state unwritable): the caller allows."""


class DeadlineError(GateError):
    """The total deadline passed before the gate could decide: the caller allows and logs it."""


_clock = {"deadline": float("inf")}


def _start_deadline() -> None:
    _clock["deadline"] = time.monotonic() + TOTAL_DEADLINE


def gate_root() -> Path:
    """Where the gate keeps its markers."""
    return paths.state_root() / GATE_DIR


def log_path() -> Path:
    """The rotated jsonl log of every outcome."""
    return paths.state_root() / LOG_NAME


def run_git(cwd: str, *args: str) -> tuple[int, str] | None:
    """`(returncode, stdout)` of a git command in `cwd`, or None when git is missing or took over GIT_TIMEOUT.

    Raises DeadlineError when the total deadline has passed or passes while git runs: each call gets at most the time
    left, so a slow git cannot carry the whole decision past the hook's own timeout.
    """
    remaining = _clock["deadline"] - time.monotonic()
    if remaining <= 0:
        raise DeadlineError("total deadline passed")
    result = proc.run_capture(["git", "-C", cwd, *args], timeout=min(GIT_TIMEOUT, remaining))
    if result is None and time.monotonic() >= _clock["deadline"]:
        raise DeadlineError("total deadline passed while git ran")
    return result


def _git_text(cwd: str, *args: str) -> str | None:
    """Stripped stdout of a git command that succeeded, else None."""
    result = run_git(cwd, *args)
    if result is None or result[0] != 0:
        return None
    return result[1].strip()


def _digest(*parts: str) -> str:
    return hashlib.sha256("\0".join(parts).encode("utf-8", errors="replace")).hexdigest()[:32]


def locate(directory: str) -> Repo | None:
    """The repository holding `directory`, or None when it is in none (or is a repository with no commit yet).

    Borg lives in a repository when the toplevel, or the main checkout a linked worktree belongs to, has a `.borg`
    directory or a `.borg-project` marker (the test `borg_core.checkpoint.precompact_hook` uses).
    """
    result = run_git(
        directory, "rev-parse", "--show-toplevel", "--path-format=absolute", "--git-common-dir", "--abbrev-ref", "HEAD"
    )
    if result is None:
        raise GateError("git did not answer")
    lines = result[1].splitlines()
    if result[0] != 0 or len(lines) != 3:
        return None
    toplevel, common, branch = lines
    roots = (toplevel, os.path.dirname(common.rstrip("/")))
    managed = any(
        os.path.isdir(os.path.join(root, ".borg")) or os.path.isfile(os.path.join(root, ".borg-project"))
        for root in roots
    )
    return Repo(toplevel, branch, managed)


def docs_only(repo: Repo) -> bool:
    """True when every path the branch changed against its merge base is Markdown or under `docs/`."""
    base = chores_cli.resolve_base(repo.toplevel, None, git=_git_text)
    if base is None:
        raise GateError("no default branch to compare against")
    result = run_git(repo.toplevel, "diff", "--name-only", f"{base}...HEAD")
    if result is None or result[0] != 0:
        raise GateError("git diff failed")
    names = [n for n in result[1].splitlines() if n]
    return all(n.lower().endswith(".md") or n.startswith("docs/") for n in names)


def ledger_has(repo: Repo) -> bool:
    """True when `borg chores run` wrote a ledger row for this repository and branch."""
    for line in retention.read_generations(chores_cli.ledger_path()):
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict) and row.get("repository") == repo.toplevel and row.get("branch") == repo.branch:
            return True
    return False


def _claim(path: Path, text: str) -> str:
    """Create `path` exclusively: "created", "exists" or "error"."""
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
    except OSError:
        return "error"
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except FileExistsError:
        return "exists"
    except OSError:
        return "error"
    try:
        os.write(fd, text.encode("utf-8"))
    except OSError:
        pass
    finally:
        os.close(fd)
    return "created"


def _record_ran(key: str) -> None:
    marker = gate_root() / "ran" / key
    try:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.write_text("ran\n", encoding="utf-8")
    except OSError as exc:
        raise GateError("cannot record that chores ran") from exc


def _ran(key: str) -> bool:
    return (gate_root() / "ran" / key).is_file()


def _claim_slot(repo: Repo) -> bool:
    """Take one of the MAX_STOPS stop slots for this (repository, branch); False when they are all taken."""
    base = gate_root() / "slots" / _digest(repo.toplevel, repo.branch)
    for number in range(1, MAX_STOPS + 1):
        verdict = _claim(base / str(number), "stop\n")
        if verdict == "created":
            return True
        if verdict == "error":
            raise GateError("cannot record the stop")
    return False


def log(outcome: str, mode: str, payload: dict, repo: Repo | None, kind: str) -> None:
    """Append one outcome row, rotating first. Never raises."""
    row = {
        "ts": timefmt.now_iso(),
        "outcome": outcome,
        "mode": mode,
        "kind": kind,
        "agent": str(payload.get("agent_id") or ""),
        "repository": repo.toplevel if repo else "",
        "branch": repo.branch if repo else "",
    }
    path = log_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        retention.rotate_log(path)
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row) + "\n")
    except OSError:
        pass


def _target(relevant: list[core.Invocation], cwd: str) -> str:
    """The directory the command acts in: the first `-C`/`run-in` target the parser found, else the payload cwd."""
    for inv in relevant:
        if inv.directory:
            return os.path.join(cwd, inv.directory)
    return cwd


def _stop(repo: Repo, key: str, mode: str) -> Decision:
    """The push has no proof the chore ran: stop it once, or say why not."""
    if mode == "dry":
        return Decision(WOULD_BLOCK)
    marker = gate_root() / "stopped" / key
    verdict = _claim(marker, "pending\n")
    if verdict == "error":
        return Decision(ERROR_ALLOWED)
    if verdict == "exists":
        try:
            state = marker.read_text(encoding="utf-8").strip()
        except OSError:
            state = "delivered"
        return Decision(BLOCKED_UNDELIVERED if state == "pending" else ALLOWED_AFTER_BLOCK)
    if not _claim_slot(repo):
        # Nothing was denied, so nothing is undelivered: without this the agent's next push would log as
        # blocked-undelivered.
        _mark_delivered(marker)
        return Decision(BACKSTOP_ALLOWED)
    return Decision(BLOCKED, DENY_TEXT, marker)


def _scope(payload: dict) -> list[core.Invocation]:
    """The chores-run, push and pr-create invocations of a nanoprobe's Bash call; empty when the gate is not for it."""
    tool_input = payload.get("tool_input")
    command = tool_input.get("command") if isinstance(tool_input, dict) else None
    if payload.get("tool_name") != "Bash" or not isinstance(command, str):
        return []
    if payload.get("agent_type") not in NANOPROBE_TYPES:
        return []
    return [i for i in core.parse_commands(command) if i.kind in (core.CHORES_RUN, core.PUSH, core.PR_CREATE)]


def _evaluate(payload: dict, mode: str) -> tuple[Decision, Repo | None, str]:
    """The decision table, steps 2 to 6. Raises GateError or anything else when it cannot judge."""
    relevant = _scope(payload)
    cwd = payload.get("cwd")
    repo = locate(_target(relevant, cwd if isinstance(cwd, str) and cwd else os.getcwd())) if relevant else None
    if repo is None or not repo.managed:
        return Decision(IGNORED), None, ""
    agent = payload.get("agent_id")
    key = _digest(agent) if isinstance(agent, str) and agent else _digest(repo.toplevel, repo.branch)
    kinds = {i.kind for i in relevant}
    kind = core.PUSH if core.PUSH in kinds else core.PR_CREATE if core.PR_CREATE in kinds else core.CHORES_RUN
    # `borg chores run` counts for a push only when it comes first: `git push; borg chores run` ran the chore too late.
    order = [i.kind for i in relevant]
    ran_first = core.CHORES_RUN in kinds and order.index(core.CHORES_RUN) < min(
        (order.index(k) for k in (core.PUSH, core.PR_CREATE) if k in kinds), default=len(order)
    )
    if ran_first or kinds == {core.CHORES_RUN}:
        _record_ran(key)
        return Decision(SATISFIED), repo, kind
    decision = _judge(repo, key, mode)
    if core.CHORES_RUN in kinds and not decision.deny:
        _record_ran(key)
    return decision, repo, kind


def _judge(repo: Repo, key: str, mode: str) -> Decision:
    """A push or `gh pr create` with no chore ahead of it in the call: satisfied, exempt, or stopped once."""
    if _ran(key) or ledger_has(repo):
        return Decision(SATISFIED)
    if docs_only(repo):
        return Decision(EXEMPT_DOCS_ONLY)
    return _stop(repo, key, mode)


def decide(payload: object, mode: str) -> Decision:
    """The whole decision. `mode` is "off", "dry" or "enforce". Logs every outcome but IGNORED; every error allows."""
    if mode == "off" or not isinstance(payload, dict):
        return Decision(IGNORED)
    repo: Repo | None = None
    kind = ""
    _start_deadline()
    try:
        decision, repo, kind = _evaluate(payload, mode)
    except DeadlineError:
        decision = Decision(DEADLINE_ALLOWED)
    # JUSTIFICATION: the gate fails open on every internal error; a hook that blocks on its own bug is worse.
    except Exception:  # pylint: disable=broad-exception-caught  # noqa: BLE001
        decision = Decision(ERROR_ALLOWED)
    if decision.outcome != IGNORED:
        log(decision.outcome, mode, payload, repo, kind)
    return decision


def confirm_delivery(decision: Decision) -> None:
    """Mark the stop as delivered once the deny text is out. Until then the next push logs blocked-undelivered."""
    if decision.marker is not None:
        _mark_delivered(decision.marker)


def _mark_delivered(marker: Path) -> None:
    try:
        marker.write_text("delivered\n", encoding="utf-8")
    except OSError:
        pass


def mode_from(value: str | None) -> str:
    """`BORG_CHORES_GATE`: "0" is off, "dry" logs without denying, anything else (and unset) enforces."""
    if value == "0":
        return "off"
    return "dry" if value == "dry" else "enforce"


def _stdin() -> str:
    # JUSTIFICATION: sys.stdin.read is the standard library's own stream, not a stranger's object graph.
    return sys.stdin.read()  # pylint: disable=clean-arch-demeter


def _deliver(text: str) -> bool:
    """Write the deny text to stderr and flush it; False when stderr is gone."""
    stream = sys.stderr
    try:
        stream.write(text)
        stream.flush()
    except OSError:
        return False
    return True


def main() -> int:
    """Read the payload on stdin; exit 2 with the reason on stderr to deny, else 0."""
    try:
        payload = json.loads(_stdin())
    except ValueError:
        return 0
    decision = decide(payload, mode_from(os.environ.get("BORG_CHORES_GATE")))
    if not decision.deny:
        return 0
    if not _deliver(decision.deny):
        return 0
    confirm_delivery(decision)
    return 2


if __name__ == "__main__":
    sys.exit(main())
