---
name: borg-verify
description: "Independent pre-merge evaluator gate. Spawns a fresh reviewer subagent to re-run tests, map acceptance criteria to diff evidence, and issue a structured PASS/FAIL verdict before gh pr merge. Call after a nanoprobe completes and before merging its PR."
user-invocable: true
---

# Borg Verify — Independent Pre-Merge Evaluator Gate

You are the orchestrator running this gate **before** merging a nanoprobe's PR. You are NOT the
worker. Do not reuse the worker's reasoning. Spawn a single, independent reviewer.

## When to call /borg-verify

Call after a nanoprobe signals completion and before `gh pr merge`. The gate is cheap; run it
every time unless the skip conditions below apply.

## Skip / Degrade Rules (check first)

- Docs-only diff (`.md`, `.txt`, `.rst`), no code path: skip Step 2, Step 3 and Step 4 items 1-3.
- Single-line change, no logic, no code path: skip Step 2, Step 3 and Step 4 items 1-3.
- No `PROJECT_PLAN.md` and no inline ACs: run scope + tests only (advisory, cannot FAIL).
- Verification command absent or unknown: report "unverifiable", do NOT issue FAIL.

**Code paths are never docs-only.** Markdown here is code when tests pin it or the runtime loads it: `skills/*/SKILL.md`, `agents/*.md`, anything under `hooks/` or `rules/`, and any `.md` a bats test greps. A diff touching any of them gets the full gate. When unsure, it is code.

**A skip never skips the merge conditions.** Even a real docs-only or one-line PR still runs Step 1 items 1 and 5 (the saved `gh pr diff` and the recorded head SHA, which Step 4 item 4 needs) and Step 4 items 4 and 5: CI buckets read at the head you are merging and `gh pr merge --squash --match-head-commit`. If skipping the reviewer, say so in one line, then go to Step 4 item 4.

## Step 1: Gather Inputs

Before spawning the reviewer, collect:

1. **Diff** — `gh pr diff <PR-number>`, always, never `git diff`: Step 4 item 4 compares it with a later `gh pr diff`, so both must come from the same source. Full patch text. Save it, and record its patch-id: `gh pr diff <PR-number> | git patch-id --stable`.
2. **Acceptance criteria (ACs)** — from `<repo>/PROJECT_PLAN.md` (the "Acceptance criteria"
   section) or passed inline by the orchestrator. If neither exists, note "no ACs — scope+tests
   only".
3. **Verification command** — from `PROJECT_PLAN.md` ("verification" line) or from `CLAUDE.md`
   (devcontainer pattern: `drone exec <repository> -- <cmd>`). If absent, note "unverifiable".
4. **Repository name** — registry name for `drone exec` calls.
5. **Verified head** — run `gh pr view <PR-number> --json headRefOid` and record the SHA as the verified head. Keep the diff from item 1 to compare later. Items 1 and 5 run even when a skip row applies. Record both again after every fix, since a fix moves the head.

## Step 2: Spawn ONE Independent Reviewer

Spawn a single fresh subagent with `subagent_type: "borg-collective:borg-verifier"` (Sonnet/high, read-only: no Edit/Write). Pass ONLY:

- The full diff text (not the worker's transcript or reasoning).
- The ACs list (or "none").
- The verification command (or "none").
- The repository name (for `drone exec`).
- The reviewer prompt below (inline).

**Reviewer prompt (pass verbatim as the subagent's task):**

```
You are an independent code reviewer. You did NOT write this diff. You must NOT edit any files.
Your job: judge whether this diff is safe to merge.

INPUTS supplied by the orchestrator:
  DIFF: <full diff text>
  ACCEPTANCE CRITERIA: <ACs or "none">
  VERIFICATION COMMAND: <cmd or "none">
  REPOSITORY NAME: <name>

DO the following in order:

1. RE-RUN VERIFICATION (if command is not "none"):
   Execute: <verification command>
   Record: ran=true/false, green=true/false. A non-zero exit = green:false.
   Do NOT trust the worker's claim — run it yourself.

2. MAP ACs TO DIFF (skip if ACs are "none"):
   For each acceptance criterion, find evidence in the diff.
   Status: met | partial | unmet
   Evidence: the specific file:line or diff hunk that proves it.

3. SCOPE CHECK:
   Flag any change that touches files the task did NOT require (check for "Do NOT touch" notes
   in CLAUDE.md if accessible). Flag lockfiles, generated artifacts, secrets, debug output left in.

4. REGRESSION SCAN:
   Check for: deleted exports used elsewhere, broken imports, hardcoded secrets, TODO/FIXME/debug
   left in production paths, obvious type errors in changed signatures.

5. RETURN this exact JSON (no extra text before or after):

{
  "verdict": "PASS" | "PASS_WITH_NITS" | "FAIL",
  "ac_results": [
    {"criterion": "<text>", "status": "met|partial|unmet", "evidence": "<file:line or hunk>"}
  ],
  "tests": {"ran": true|false, "green": true|false, "command": "<cmd>"},
  "scope_violations": ["<description>" ...],
  "findings": [
    {"severity": "error|warning|nit", "file_line": "<file:line>", "issue": "<description>"}
  ],
  "summary": "<one sentence>"
}

VERDICT RULES:
- FAIL if: any AC is "unmet", tests.green=false, scope_violations is non-empty, or any
  finding with severity="error" exists.
- PASS_WITH_NITS if: all ACs met or partial, tests green, no errors, but nit-level findings exist.
- PASS if: all ACs met, tests green, no findings.
- If ACs are "none": FAIL only on test failure or error-severity findings; otherwise PASS or
  PASS_WITH_NITS.
```

## Step 3: Parse Verdict and Gate

Read the reviewer's JSON output. Apply the gate:

**PASS**
- Log: "borg-verify: PASS — <summary>"
- Proceed to Step 4. The gate is not open until Step 4 passes.

**PASS_WITH_NITS**
- Log nits (advisory only): list each `nit`-severity finding.
- Proceed to Step 4. Nits are not blockers.

**FAIL**
- Block merge. Do NOT call `gh pr merge`.
- Report to the worker (or spawn a fresh fixer `borg-collective:borg-nanoprobe`) with `findings` as the task brief.
- After the fix, re-run /borg-verify on the updated diff.
- **CEILING: 2 fix attempts maximum, one counter for the whole gate.** Track with a counter starting at 0. Every fix attempt counts, whether it answers a reviewer FAIL here, a confirmed `/code-review` bug or a CI failure in Step 4. Each fix is followed by a full re-run of Steps 1-4 on the new head.
  - 1st blocking verdict → fix attempt 1 → re-run the gate.
  - 2nd blocking verdict → fix attempt 2 → re-run the gate.
  - **3rd blocking verdict: STOP. Do NOT loop further.** Escalate to the human:
    "borg-verify: 3 blocking verdicts (reviewer FAIL, review bugs or CI failure) on <branch>. Human review required.
     Last findings: <findings list>. Branch is NOT merged."
  - A blocking verdict is a reviewer FAIL or a Step 4 verdict of FAIL (blocked by review, or a CI failure). **CEILING: at most 3 `/code-review` rounds per PR, head-move re-runs included** (Noah's standing rule: a blocking gate, 3 rounds, then escalate). Every full run of Steps 1-4 is one round, whatever caused it, so the run bound is 1 first run, plus 2 re-runs, whether they follow a fix or a head move with a changed diff (Step 4 item 4): at most 3 reviewer runs and 3 `/code-review` rounds. A re-run that would be a 4th round escalates instead, and so does a 3rd round that leaves a confirmed bug:
    "borg-verify: 3 /code-review rounds used on <branch>. Bugs left: <list, or none if a head move needs a 4th round>. Human review required. Branch is NOT merged."
  - Never debate the verdict with the reviewer. Never ask for a softer verdict.

## Step 4: Code review and CI gate (BLOCKING)

The reviewer's PASS or PASS_WITH_NITS is necessary, not sufficient. Decided 2026-11-29: `/code-review` is a blocking gate, and bugs are never PR follow-ups. Items 1-3 are skipped only by the docs-only and single-line rows of the skip table. Items 4 and 5 always run.

1. **Run `/code-review`.** On Claude Code, call Skill `code-review` with args `high <PR-number>`. If `/code-review` leaves a local `pr-<number>-review` branch behind, delete it (`git branch -D pr-<number>-review`, after confirming it is not checked out). **On a host with no `/code-review` (Cortex Code), the gate fails closed:** write "code-review: NOT RUN (no /code-review on this host)" in the output, tell the user the review did not run, and do NOT call `gh pr merge` until the user gives an explicit go in this conversation. There is no fallback reviewer; the user's go is the only way past. Never write "skipped" and continue.
2. **Triage every finding against the code.** Open the cited file and line at the PR head and confirm the finding is real. Finding URLs can name the wrong repository owner, so confirm the file and line, not the link.
   - **A bug** (blocks): a correctness error or regression; fail-open or fail-closed behaviour the spec does not intend; code that disagrees with its own docs or PR body; a test that proves nothing.
   - **Not a bug** (does not block): efficiency, style, duplication, readability, or a spec gap or feature outside what the PR claims.
3. **Decide.** Any confirmed bug makes the gate verdict **FAIL (blocked by review)** until it is fixed. Do NOT call `gh pr merge`. Fix it (same path as Step 3 FAIL, and it uses one of the 2 fix attempts), then re-run Steps 1-4 on the new head. Put each non-bug in the PR body's "Known follow-ups", one line with its reason.
4. **CI must be green at the head you merge.** `gh pr checks` reports the PR's current head, not the one you verified, so tie them together.
   - Run `gh pr checks <PR-number> --json name,bucket,link`. Never use the exit code of `gh pr checks`: it is 0 even when checks failed.
   - Buckets: `pass` and `skipping` do not block. `fail` and `cancel` block (FAIL). A CI `fail` is a blocking verdict: fix it the same way as a Step 3 FAIL, and it uses one of the 2 fix attempts, then re-run Steps 1-4 on the new head. A `cancel` (for example a runnerless or stuck job) gets one re-run of that job (`gh run rerun <run-id> --failed`, where the run id is the number after `/runs/` in that check's `link`; `gh pr checks --json` has no run id field); if it does not then pass, it counts as `fail`. When the attempts run out, escalate with the Step 3 message. `pending` means wait: re-read about every minute, for at most 30 minutes, then STOP and escalate to the user with the list of pending checks. An empty list or an unknown bucket is not green and is not a fix attempt: STOP and escalate to the user with "borg-verify: CI state unreadable at <sha> on <branch>: <empty list | unknown bucket '<x>' on <check>>. Human review required. Branch is NOT merged."
   - **`contract-macos` stuck in the queue follows Noah's standing rule (2026-11-04), not the 30-minute wait.** It applies only when `contract-macos` has waited more than 5 minutes for a GitHub runner, or was cancelled at 15 minutes with no steps run (check with `gh run view <run-id> --json jobs`), and it replaces the cancel re-run for that job. (1) Confirm the other 5 required checks (`lint`, `test`, `python`, `eval-changed`, `viz`) are `pass` at the verified head, and re-read the PR comments. (2) Run `bats tests/cli_contract.bats` locally in a scratch worktree at that exact head. (3) Post the result on the PR as a comment with the head SHA. (4) Merge with `gh pr merge <PR-number> --admin --squash --match-head-commit <full-sha>` (`--squash` stays: it is the repository's merge method). A failing local run blocks, and `--admin` never applies to a `contract-macos` that ran and failed: that is a real failure, handled as a `fail` bucket. No other check or situation gets `--admin`.
   - Then read `gh pr view <PR-number> --json headRefOid` and compare it with the verified head from Step 1. If equal, merge with `gh pr merge <PR-number> --squash --match-head-commit <verified-sha>` (squash is this repository's method, and gh refuses to merge non-interactively without one), so a push after your check cannot slip in.
   - If the head moved, main's branch protection requires up-to-date branches, so the usual cause is an update from main. Compare `gh pr diff <PR-number> | git patch-id --stable` now with the patch-id recorded in Step 1, never the raw diff text: its index lines and hunk offsets change when main touches a shared file. Identical patch-id: re-check the buckets at the new head, record it as the verified head, and merge with `--squash --match-head-commit` on it. Different patch-id: the verdict no longer covers this head, so re-run Steps 1-4 (a changed diff you did not write is not a fix attempt, but it is a `/code-review` round). Every head move is bounded: at most 2 head moves per gate, counting every move whether or not the diff changed, then STOP and escalate to the user with the pending diff.
5. **Merge condition.** Only when the reviewer verdict is PASS or PASS_WITH_NITS (or a skip row applied), no confirmed bug remains, every check is `pass` or `skipping` at the verified head, and the code review ran, or a skip row recorded it as skipped, or the user gave an explicit go because it could not, may you call `gh pr merge <PR-number> --squash --match-head-commit <verified-sha>` (the one exception is the `contract-macos` rule in item 4).

## Output to Orchestrator

After the gate resolves (merge or escalation), report:

```
borg-verify: <PASS|PASS_WITH_NITS|FAIL|ESCALATED>
  PR: #<number> (<branch>)
  Tests: <ran/green or skipped>
  ACs: <N met, M partial, K unmet> (or "no ACs — scope+tests only")
  Findings: <count> (<error/warning/nit breakdown>)
  Code review: <N bugs, M non-bugs | NOT RUN | skipped (docs-only)>
  CI: <all pass at <sha> | pending | N failing>
  Iterations: <n of 2 fix attempts used>
  Action: <merged | blocked — fix attempt N |
           blocked by review | escalated to human>
```

`Iterations` is the one shared counter: fix attempts spent on reviewer FAILs, review bugs and CI failures together. A head move does not change it.

## Rules

- The reviewer is NEVER the worker. Always a fresh spawn. Single-agent self-critique degenerates.
- The reviewer NEVER edits files. Read-only + run tests only.
- The existing SubagentStop citation hook remains the always-on floor; this gate is additive.
- Bounded termination: the 2-fix-attempt ceiling (reviewer FAILs, review bugs and CI failures counted together), the 3-round `/code-review` ceiling, the 30-minute CI wait and the 2-head-move limit are hard. No exceptions, no judgment calls.
- A confirmed bug is never filed as a PR follow-up. It is fixed before merge or escalated at the ceiling.
- Nits are advisory. Do not block on nits. Log them so the next session can clean them up.
