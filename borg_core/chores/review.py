"""The branch reviewer `borg chores run` launches: a read-only headless `claude -p` that reads the whole diff.

The nanoprobe that runs the chore sees only the finding lines this module returns, never the diff, so its own context
stays small and the full-diff read happens in a fresh one (#598 item 1). The chores gate already forces one
`borg chores run` before the first push, so the review is forced with it.

WHY THE NESTED SESSION CANNOT LOOP OR TRIP THE LIVE HOOKS. Every line here is deliberate:

- It has no Bash tool (`--tools Read,Grep,Glob`), so the chores gate (a PreToolUse Bash hook) has nothing to match, and
  a model that wanted to run `borg chores run` or `git push` has no way to. The diff is written to a scratch file
  outside the repository and handed over with `--add-dir`, because `git` cannot be restricted to read-only verbs
  (`git diff --output=<file>` writes), so no Bash at all is the only safe reading of "read-only git".
- `BORG_CHORES_REVIEW=0` is exported to it, so even a nested `borg chores run` would not launch a reviewer of its own,
  and `BORG_CHORES_GATE=0` switches the gate off for it. The gate is also scoped to nanoprobe `agent_type`s, which a
  `claude -p` session never carries.
- The decision-gate Stop hook cannot block it: `claude -p` runs with entrypoint `sdk-cli`, which the hook exits on, and
  `BORG_DECISION_GATE=0` plus `BORG_NO_SESSION_HOOKS=1` say it twice. A blocked Stop is the only way a headless run
  loops, so it cannot.
- `--safe-mode` disables hooks, plugins, skills, MCP servers and CLAUDE.md for the run. NOT `--bare`: it also skips the
  keychain read, and the only credential on this machine is a keychain OAuth token (borg.zsh, `_borg_print_briefing`).
- `--no-session-persistence` leaves no transcript behind, `--permission-mode dontAsk` denies anything not allowed
  instead of waiting for a human, and a hard wall-clock cap (`REVIEW_TIMEOUT`) kills the whole process group.

Every failure is a status and one line; nothing here raises. The caller falls back to the checklist alone.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

from borg_core import proc

REVIEW_TIMEOUT = 120.0
MAX_FINDINGS = 20
MAX_FINDING_CHARS = 300
MAX_BUDGET_USD = "1.00"
MODEL = "sonnet"
OFF_VALUE = "0"
STATUS_OK, STATUS_TIMEOUT, STATUS_ERROR, STATUS_MISSING, STATUS_OFF = "ok", "timeout", "error", "missing", "off"
NO_FINDINGS = "NO FINDINGS"
NESTED_ENV = (
    "BORG_CHORES_REVIEW=0",
    "BORG_CHORES_GATE=0",
    "BORG_DECISION_GATE=0",
    "BORG_NO_SESSION_HOOKS=1",
)
_FINDING = re.compile(r"^(?P<path>[^\s:]+):(?P<line>\d+)(?:-\d+)?:?\s+(?P<text>\S.*)$")
_BULLET = re.compile(r"^(?:[-*]\s+|\d+[.)]\s+)")


@dataclass(frozen=True)
class Review:
    """What the reviewer produced: a status, the lines to print, the finding count and the cost when known."""

    status: str
    lines: list[str] = field(default_factory=list)
    findings: int | None = None
    cost_usd: float | None = None


def enabled(environ: dict[str, str] | None = None) -> bool:
    """False only when `BORG_CHORES_REVIEW=0`."""
    return (os.environ if environ is None else environ).get("BORG_CHORES_REVIEW") != OFF_VALUE


def build_prompt(ref: str, merge_base: str, branch: str, diff_path: str) -> str:
    """The reviewer's instructions: where the diff is, what to read, the one-line format, the 20 line cap."""
    return (
        f"You are a read-only code reviewer. Branch {branch or 'HEAD'} is being reviewed against {ref} "
        f"(merge base {merge_base}). The complete branch diff is in the file {diff_path}: Read all of it, top to "
        f"bottom, paging with offset and limit until the end of the file, then Read the touched files in the working "
        f"directory as needed to judge the changes in context. "
        f"You cannot run commands and must not try; do not edit anything.\n\n"
        f"Report real problems only: bugs, missed edge cases, duplication the branch added, dead code it left, "
        f"comments or docs that no longer match the code, a test that proves nothing. No praise, no style nits.\n\n"
        f"Output format, strictly: at most {MAX_FINDINGS} lines, one finding per line, each exactly\n"
        f"path:line: the finding in one sentence\n"
        f"where path is relative to the working directory and line is the line in the new file. Print nothing else: "
        f"no preamble, no headings, no code fences. If there is nothing worth reporting print exactly {NO_FINDINGS}."
    )


def build_argv(prompt: str, scratch: str) -> list[str]:
    """The nested `claude -p` command, behind an `env` that sets the isolation variables for it alone."""
    return [
        "env",
        *NESTED_ENV,
        "claude",
        "-p",
        prompt,
        "--model",
        MODEL,
        "--safe-mode",
        "--no-session-persistence",
        "--output-format",
        "json",
        "--tools",
        "Read,Grep,Glob",
        "--permission-mode",
        "dontAsk",
        "--add-dir",
        scratch,
        "--max-budget-usd",
        MAX_BUDGET_USD,
    ]


def parse_result(stdout: str) -> tuple[str, float | None] | None:
    """`(result text, total_cost_usd)` from `--output-format json`, or None when it is not a usable result."""
    try:
        data = json.loads(stdout)
    except ValueError:
        return None
    if not isinstance(data, dict) or data.get("is_error") or not isinstance(data.get("result"), str):
        return None
    cost = data.get("total_cost_usd")
    return data["result"], float(cost) if isinstance(cost, (int, float)) and not isinstance(cost, bool) else None


def parse_findings(text: str) -> list[str] | None:
    """The `path:line  finding` lines in the model's text, or None when there are none and it did not say so."""
    found: list[str] = []
    said_none = False
    for raw in text.splitlines():
        line = _BULLET.sub("", raw.strip().strip("`"))
        if line.upper().rstrip(".") == NO_FINDINGS:
            said_none = True
            continue
        m = _FINDING.match(line)
        if m:
            found.append(f"{m['path']}:{m['line']}  {m['text'][:MAX_FINDING_CHARS]}")
    if found:
        return found
    return [] if said_none else None


def _failed(status: str, why: str) -> Review:
    return Review(status, [f"chores review: {why}; using the checklist alone"])


def _summarize(stdout: str) -> Review:
    parsed = parse_result(stdout)
    if parsed is None:
        return _failed(STATUS_ERROR, "the reviewer's output was not a usable result")
    text, cost = parsed
    found = parse_findings(text)
    if found is None:
        return Review(
            STATUS_ERROR,
            ["chores review: the reviewer's output had no finding lines; using the checklist alone"],
            None,
            cost,
        )
    shown = found[:MAX_FINDINGS]
    if not found:
        header = "reviewer findings (0): nothing to report"
    else:
        more = f", showing {len(shown)}" if len(found) > len(shown) else ""
        header = f"reviewer findings ({len(found)}{more}): read the whole branch diff, one finding per line"
    return Review(STATUS_OK, [header, *(f"  {s}" for s in shown)], len(found), cost)


def review(root: str, ref: str, merge_base: str, branch: str, diff_text: str) -> Review:
    """Run the reviewer over `diff_text` in `root`. Never raises; any failure is a status and one line."""
    if shutil.which("claude") is None:
        return _failed(STATUS_MISSING, "claude was not found on PATH")
    try:
        with tempfile.TemporaryDirectory(prefix="borg-chores-review-") as scratch:
            diff_path = Path(scratch) / "branch.diff"
            diff_path.write_bytes(diff_text.encode("utf-8", errors="replace"))
            handle = proc.run_background(
                build_argv(build_prompt(ref, merge_base, branch, str(diff_path)), scratch), cwd=root
            )
            if handle is None:
                return _failed(STATUS_ERROR, "the reviewer could not be started")
            result = proc.collect(handle, REVIEW_TIMEOUT)
    except OSError as exc:
        return _failed(STATUS_ERROR, f"could not stage or run the reviewer ({type(exc).__name__})")
    if result is None:
        return _failed(STATUS_TIMEOUT, f"the reviewer timed out after {REVIEW_TIMEOUT:g}s")
    code, stdout = result
    if code != 0:
        return _failed(STATUS_ERROR, f"the reviewer exited {code}")
    return _summarize(stdout)
