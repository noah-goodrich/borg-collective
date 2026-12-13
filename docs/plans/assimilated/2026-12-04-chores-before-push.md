# Directive: Tidy before push, reminded at every commit and stopped once at push

*Filed: 2026-12-04 · Status: Accepted 2026-12-04 (decided by Noah, see below)*
*Shipped: 2026-12-06 — PR #597 merged to main, hardened by #628, #642 and #643; released as v0.9.15 (#597) and v0.9.18 (#628, #642, #643)*

- Status: Assimilated (Noah approved 2026-12-13, directive audit)

**tl;dr** — Nanoprobes ran tests in 109 of 116 commits and tidied or reviewed their own work in 0, because the commit reminder fires only on the literal text `git commit` and asks for skills a nanoprobe cannot run. Make the reminder reach every form of commit and push, put the same "Tidy before push" step in the nanoprobe definition, add `borg chores run` for the mechanical part, and stop each nanoprobe once at its first push if it never ran that command.

> **Decided by Noah 2026-12-04:** fix the note and add a one-time stop.

## Problem

Measured on this machine over 30 days:

- **124 transcripts committed, 116 of them (94%) nanoprobe subagents.** They ran tests in 109 of 116 and lint in 106 of 116, and tidied or reviewed their own work in 0 of 116.
- **The reminder misses the way agents commit.** `hooks/pre-commit-remind.sh` fires only on the literal text `git commit` (a `case` glob). Agents here commit as `git -C <path> commit`: 180 subagent transcripts used that form, and the reminder text appears in only 55.
- **It fires falsely.** Any command that merely mentions the words trips it.
- **It asks for what a nanoprobe cannot do.** Its text names `/simplify` and `/borg-assimilate`, and `hooks/borg-nanoprobe-guard.sh` denies ungranted Skill calls.

## Solution

Two halves on one branch and one pull request.

**Half 1: a reminder that reaches and can be obeyed.**

- **Reach.** A shlex-based parser (`borg_core/chores/core.py`) recognises commit, push, `gh pr create` and `borg chores run` in every form: `git -C <path>`, `cd <path> &&`, `run-in`, `bash -c` (three levels deep). It rejects commands that only mention the words, and push or PR dry runs.
- **Wording by caller.** A nanoprobe gets one sentence: tidy the branch diff and run `borg chores run`, with no skill named. The main session keeps `/simplify`, plus `/borg-assimilate` on a commit with a plan.
- **The checklist step.** `agents/borg-nanoprobe.md` gains "Tidy before push": re-read the whole branch diff, tidy it, run `borg chores run`, correct the stale mentions. Skipped for a docs-only change or a "fix findings only" brief.
- **`borg chores run`.** A deterministic scan of the branch diff for removed names (functions, flags, verbs, old paths) still mentioned in docs, skills, agents, READMEs, CLAUDE.md files and comments. It prints at most 20 mentions plus a count and a five-line checklist, appends a row to `chores-ledger.jsonl` in the state root, and always exits 0.

**Half 2: a one-time stop.**

- **Who and where.** Nanoprobes only, in borg repositories only.
- **When.** At the first `git push` or `gh pr create`, only if `borg chores run` was never invoked by that agent.
- **What.** The push is denied once. The gate writes its "already stopped" marker before it denies, and the deny names the single command to run.
- **The retry always passes.** A fix, rebase, amend or force-push never re-arms it.
- **Switches.** `BORG_CHORES_GATE=0` turns it off. `BORG_CHORES_GATE=dry` logs what it would deny and never denies.
- **Fail-open.** Every internal error lets the push through.

Rules the whole design obeys: ask only whether a chore RAN, never whether it came back clean; never demand anything the agent cannot do; never re-arm after a fix, rebase or amend; every internal error lets the command through.

## Non-Goals

- The independent second opinion stays with the existing verifier, one run per head.
- Nothing ever checks that a chore came back clean.
- Main-session commits get only the reminder, never a stop.
- The hand-made tree-keyed marker of the work-laptop branch `wip/pre-review-gate` is not adopted.

## Alternatives Considered

- **A checker-side close-out gate at merge.** The chores would run after the push, when the cheap moment to fix has passed.
- **Note-only, then wait two weeks.** Relies on text alone, and text alone is what produced 0 of 116.
- **The work-laptop marker gate.** A hand-made marker proves nothing, and it gates only the review request.

## Acceptance criteria

- [x] **AC1:** the parser recognises every commit and push form and rejects mentions. (#597)
- [x] **AC2:** the reminder fires on those forms, names no skill to a nanoprobe, and fails open. (#597)
- [x] **AC3:** the nanoprobe definition carries the tidy step. (#597)
- [x] **AC4:** `borg chores run` lists stale mentions, records a ledger row and always exits 0. (#597)
- [x] **AC5:** at most one deny per agent id under 49 concurrent hook processes. (#597)
- [x] **AC6:** no re-arm after fix, rebase, amend or force-push, and a docs-only branch is never stopped. (#597)
- [x] **AC7:** dry mode logs and never denies, and every failure path allows. (#597)
- [x] **AC8:** the gate is registered in `HOOKS_JSON` and classified for Cortex. (#597)

## Evidence

- Replay of the last 30 days of nanoprobe transcripts through the gate: 138 transcripts had push or pr create text, 115 had a command the parser recognises, 370 commands fed, 156 recognised.
- Literal enforce replay: 2 denies (2 agents). 142 of the 156 recognised commands name a worktree directory that no longer exists, so the gate ignores them.
- Remapped enforce replay (one scratch repository per agent): 115 agents denied exactly once, 41 retries allowed, 0 errors. The largest number of denies for any one agent is 1.
- Dry replay: 156 would-block rows remapped, 14 literal, every run exit 0 with empty stderr.
- Hook timings, per call: reminder 6 ms on a payload without `git`, 43 ms when it mentions git but is no commit or push, 47 ms on a real commit (main: 14.5 ms). Gate 3 ms with no push, 135 ms on a push with the full decision.
- Not exercised: the docs-only exemption on a real diff, and any live model run.

## How we will know

In two weeks, from the ledger: the share of committing nanoprobes with a ledger row, against a baseline of 0 of 116. The largest number of denies for any one agent must be 1.

The two-week read moved to issue #598 when this directive was assimilated 2026-12-13 (a checkbox dated around 2026-12-21).
