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

- **Docs-only skip.** Docs-only diff (`.md`, `.txt`, `.rst`), no code path: skip Step 2, Step 3 and Step 4 items 1-3.
- **Single-line skip.** Single-line change, no logic: skip Step 2 and Step 3 only. Step 4 items 1-3 still run, because `/code-review` is a blocking gate for code.
- **Degrade case.** No `PROJECT_PLAN.md` and no inline ACs: run scope + tests only. The reviewer verdict still gates: a FAIL blocks like any other.
- **Degrade case.** Verification command absent or unknown: report "unverifiable"; the missing command alone is not a FAIL.

The two skips above are the only skips. A degrade case runs the reviewer and all of Step 4, its reviewer FAIL blocks (bugs block merge), and it never stands in for the code review.

**Code paths are never docs-only.** Markdown here is code when tests pin it or the runtime loads it: `skills/*/SKILL.md`, `agents/*.md`, anything under `hooks/` or `rules/`, and any `.md` a bats test greps. A diff touching any of them gets the full gate, and the single-line skip never skips `/code-review` for a code path. When unsure, it is code.

**A skip never skips the merge conditions.** Even a real docs-only or one-line PR still runs Step 1 items 1 and 5 (the saved `gh pr diff` and the recorded head SHA, which Step 4 item 4 needs) and Step 4 items 4 and 5: CI read at the head you are merging and `gh pr merge --squash --match-head-commit`. If skipping the reviewer, say so in one line, then go to Step 4 (item 1 for a single-line change, item 4 for a docs-only diff).

## Step 1: Gather Inputs

Before spawning the reviewer, collect:

1. **Diff and head, read together** — read `gh pr view <PR-number> --json headRefOid`, then take the diff with `gh pr diff <PR-number> > <diff-file>` (always `gh pr diff`, never `git diff`: Step 4 item 4 compares it with a later `gh pr diff`, so both must come from the same source), then read `headRefOid` again. The two reads must match; if they differ, a push landed in between, so retake the diff and both reads, at most 3 attempts in all, then STOP and escalate with "borg-verify: head moved while the diff was read on <branch>. Human review required. Branch is NOT merged." Record the matching SHA (item 5) and the patch-id: `git patch-id --verbatim < <diff-file>`. `--verbatim` keeps whitespace, which a bare `--stable` strips, so an indentation-only push to Python, YAML or a Makefile still changes the id. **An empty `<diff-file>`, a failed `gh pr diff` (GitHub refuses a too-large diff, or the network drops) or an empty patch-id is never a match and never a diff:** STOP and escalate with "borg-verify: diff unreadable at <sha> on <branch>. Human review required. Branch is NOT merged." Never hand the reviewer an empty DIFF.
2. **Acceptance criteria (ACs)** — from `<repo>/PROJECT_PLAN.md` (the "Acceptance criteria"
   section) or passed inline by the orchestrator. If neither exists, note "no ACs — scope+tests
   only".
3. **Verification command** — from `PROJECT_PLAN.md` ("verification" line) or from `CLAUDE.md`
   (devcontainer pattern: `drone exec <repository> -- <cmd>`). If absent, note "unverifiable".
4. **Repository name** — registry name for `drone exec` calls.
5. **Verified head** — the SHA both `headRefOid` reads in item 1 agreed on, recorded as the verified head with the patch-id. Items 1 and 5 run even when a skip applies. Record both again after every fix, since a fix moves the head (that restart records a new verified head; it is not a head move under Step 4 item 4).
6. **Carried counters** — read `gh pr view <PR-number> --json comments` and take the latest comment that starts `borg-verify: /code-review round`. Its two numbers are the rounds used and the head moves used so far, from earlier sessions; start from them, or from 0 and 0 when there is none. Every gate in a later session carries them, so neither ceiling restarts.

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
- After the fix, re-run Steps 1-4 inside this gate on the updated diff, with the counters carried over. Never invoke /borg-verify again: a new invocation starts every counter at 0, so no ceiling would ever trip.
- **CEILING: 2 fix attempts maximum, one counter for the whole gate.** Track with a counter
  starting at 0. Every fix attempt counts, whether it answers a reviewer FAIL here, a
  confirmed `/code-review` bug or a CI failure in Step 4. Each fix is followed by a full
  re-run of Steps 1-4 on the new head.
  - 1st blocking verdict → fix attempt 1 → re-run the gate.
  - 2nd blocking verdict → fix attempt 2 → re-run the gate.
  - **3rd blocking verdict: STOP. Do NOT loop further.** Escalate to the human:
    "borg-verify: 3 blocking verdicts (reviewer FAIL, review bugs or CI failure) on <branch>. Human review required.
     Last findings: <findings list>. Branch is NOT merged."
  - A blocking verdict is a reviewer FAIL or a Step 4 verdict of FAIL (blocked by review, or a CI failure). **CEILING: at most 3 `/code-review` rounds per PR, head-move re-runs included** (Noah's standing rule: a blocking gate, 3 rounds, then escalate). A round is a run in which `/code-review` actually ran. A run that stopped at a Step 3 reviewer FAIL is not a round, and neither is a Cortex run where it did not run; reviewer runs are bounded by the 3 blocking verdicts instead. A re-run that would be a 4th round escalates instead, and so does a 3rd round that leaves a confirmed bug:
    "borg-verify: 3 /code-review rounds used on <branch>. Bugs left: <list, or none if a head move needs a 4th round>. Human review required. Branch is NOT merged."
  - After each `/code-review` round, post `gh pr comment <PR-number> --body "borg-verify: /code-review round <N>/3, head moves <M>/2 at <sha>"`, so a later session carries the counters (Step 1 item 6).
  - Never debate the verdict with the reviewer. Never ask for a softer verdict.

## Step 4: Code review and CI gate (BLOCKING)

The reviewer's PASS or PASS_WITH_NITS is necessary, not sufficient. Decided 2026-11-29: `/code-review` is a blocking gate, and bugs are never PR follow-ups. Items 1-3 are skipped only by the docs-only skip. Items 4 and 5 always run.

1. **Run `/code-review`.** On Claude Code, call Skill `code-review` with args `high <PR-number>`. If `/code-review` leaves a local `pr-<number>-review` branch behind, delete it (`git branch -D pr-<number>-review`, after confirming it is not checked out). **On a host with no `/code-review` (Cortex Code), the gate fails closed:** write "code-review: NOT RUN (no /code-review on this host)" in the output, tell the user the review did not run, and do NOT call `gh pr merge` until the user gives an explicit go in this conversation. There is no fallback reviewer; the user's go is the only way past. Never write "skipped" and continue.
2. **Triage every finding against the code.** Open the cited file and line at the PR head and confirm the finding is real. Finding URLs can name the wrong repository owner, so confirm the file and line, not the link.
   - **A bug** (blocks): a correctness error or regression; fail-open or fail-closed behaviour the spec does not intend; code that disagrees with its own docs or PR body; a test that proves nothing.
   - **Not a bug** (does not block): efficiency, style, duplication, readability, or a spec gap or feature outside what the PR claims.
3. **Decide.** Any confirmed bug makes the gate verdict **FAIL (blocked by review)** until it is fixed. Do NOT call `gh pr merge`. Fix it (same path as Step 3 FAIL, and it uses one of the 2 fix attempts), then re-run Steps 1-4 on the new head. Put each non-bug in the PR body's "Known follow-ups", one line with its reason.
4. **CI must be green at the head you merge.** `gh pr checks` reports the PR's current head, not the one you verified, so tie them together.
   - Read CI with `borg pr gate <PR-number> --repo <owner/repo> --wait --timeout 540`, never with the exit code of `gh pr checks` (it is 0 even when checks failed) and never with a hand-rolled poll. The gate handles check registration lag and does the waiting. Run it in the foreground, at most 3 calls (about 30 minutes) while it exits 2. Exit codes: 0 green (`pass` and `skipping` do not block); 1 failing; 2 still pending; 3 cancelled without ever getting a runner; 6 `gh` error. Do not use `borg pr merge-train`: its update-branch rebase moves the head off the verified one.
   - Exit 1 is a CI `fail`, a blocking verdict: fix it the same way as a Step 3 FAIL, and it uses one of the 2 fix attempts, then re-run Steps 1-4 on the new head. When the attempts run out, escalate with the Step 3 message.
   - Exit 3 gets one re-run of that job (`gh run rerun <run-id> --failed`, where the run id is the number after `/runs/` in that check's `link` from `gh pr checks <PR-number> --json name,bucket,link`), then gate again; a second exit 3 counts as exit 1.
   - Exit 2 after the 3 calls, or exit 6, or any other code: STOP and escalate to the user with "borg-verify: CI state unreadable or still pending at <sha> on <branch>: <pending checks | gh error>. Human review required. Branch is NOT merged." The one exception is the stuck-queue rule below.
   - Then read `gh pr view <PR-number> --json headRefOid` and compare it with the verified head from Step 1. If equal, go to item 5 (it merges with `--match-head-commit`, so a push after your check cannot slip in).
   - If the head moved, a branch protection that requires up-to-date branches is the usual cause (an update from the base branch). Retake the diff (`gh pr diff <PR-number> > <diff-file>`) and compare `git patch-id --verbatim < <diff-file>` with the patch-id recorded in Step 1, never the raw diff text: its index lines and hunk offsets change when the base branch touches a shared file. Read `headRefOid` again after taking the diff: a different SHA is another head move. An empty diff or an empty patch-id, at record time or now, is never identical: escalate with the "diff unreadable" message from Step 1. Identical patch-id: gate again at the new head, record it as the verified head, and go to item 5 with it. Different patch-id: the verdict no longer covers this head, so re-run Steps 1-4 (a changed diff you did not write is not a fix attempt, but it is a `/code-review` round if `/code-review` runs). Every head move is bounded: at most 2 head moves per gate, counted after the verified head is recorded and counting every move whether or not the diff changed (a fix push restarts Steps 1-4 with a new verified head and is not a head move), then STOP and escalate to the user with the pending diff. After each head move, post `gh pr comment <PR-number> --body "borg-verify: /code-review round <N>/3, head moves <M>/2 at <sha>"` with the new counts.
   - **Stuck `contract-macos` is a rule of noah-goodrich/borg-collective only** (Noah's standing rule, 2026-11-04); no other repository has it. It runs only after the head check above has passed for the current head, so the head here is `<verified-sha>`. It applies when `borg pr gate` exits 2 and `gh pr checks <PR-number> --json name,bucket,link` shows `contract-macos` is the only pending check, after it waited more than 5 minutes for a runner, or exits 3 a second time on `contract-macos` alone (cancelled at 15 minutes with no steps run; check with `gh run view <run-id> --json jobs`). (1) Confirm the other 5 required checks (`lint`, `test`, `python`, `eval-changed`, `viz`) are `pass` at `<verified-sha>`, and re-read the PR comments. (2) Run `bats tests/cli_contract.bats` locally in a scratch worktree at that exact head. (3) Post the result on the PR as a comment with the head SHA. (4) Go to item 5 and merge with `gh pr merge <PR-number> --admin --squash --match-head-commit <verified-sha>`. Every other merge condition in item 5 still applies (reviewer PASS, the code review, the other 5 checks pass); `--admin` stands in only for the `contract-macos` result. A failing local run blocks, and `--admin` never applies to a `contract-macos` that ran and failed: that is a real failure, handled as exit 1. No other check or situation gets `--admin`.
5. **Merge condition.** Only when all of these hold may you call `gh pr merge <PR-number> --squash --match-head-commit <verified-sha>` (gh refuses to merge non-interactively without a method flag; use `--squash` when `gh repo view <owner/repo> --json squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed` allows it, else the one method it allows; the one other variant is the `--admin` form in the `contract-macos` rule in item 4): the reviewer verdict is PASS or PASS_WITH_NITS (a degrade case included), or the docs-only skip or the single-line skip applied; no confirmed bug remains; every required check passes at the verified head (`borg pr gate` exit 0); and the code review ran, or the docs-only skip applied, or the user gave an explicit go because the host has no `/code-review`. The single-line skip satisfies the review requirement only for a `.md`, `.txt` or `.rst` file that is not a code path. A degrade case (no `PROJECT_PLAN.md`, verification command absent) is not a skip: the reviewer and the code review still run, and it never satisfies either requirement.
   - **A refused merge** (the head moved past `--match-head-commit`, or the PR is behind a required up-to-date branch): re-read `gh pr view <PR-number> --json headRefOid,mergeStateStatus`. If `mergeStateStatus` is BEHIND, run `gh pr update-branch <PR-number>` (a merge, not a rebase), which is a head move: handle it with the patch-id rule in item 4 and count it toward the 2-head-move limit. Any other refusal escalates to the user with gh's message. Never retry with `--admin` for this.

## Output to Orchestrator

After the gate resolves (merge or escalation), report:

```
borg-verify: <PASS|PASS_WITH_NITS|FAIL|ESCALATED>
  PR: #<number> (<branch>)
  Tests: <ran/green or skipped>
  ACs: <N met, M partial, K unmet> (or "no ACs — scope+tests only")
  Findings: <count> (<error/warning/nit breakdown>)
  Code review: <N bugs, M non-bugs | skipped (docs-only) |
                NOT RUN, awaiting the user's go>
  CI: <all pass at <sha> | pending | N failing>
  Iterations: <n of 2 fix attempts used>
  Rounds: <N of 3 /code-review rounds>, head moves: <M of 2>
  Skip: <none | docs-only | single-line>
  Action: <merged | blocked — fix attempt N |
           blocked by review | escalated to human>
```

`Iterations` is the one shared counter: fix attempts spent on reviewer FAILs, review bugs and CI failures together. A head move does not change it.

## Rules

- The reviewer is NEVER the worker. Always a fresh spawn. Single-agent self-critique degenerates.
- The reviewer NEVER edits files. Read-only + run tests only.
- The existing SubagentStop citation hook remains the always-on floor; this gate is additive.
- Bounded termination: the 2-fix-attempt ceiling (reviewer FAILs, review bugs and CI failures counted together), the 3-round `/code-review` ceiling, the CI wait (3 gate calls, about 30 minutes) and the 2-head-move limit are hard. No exceptions, no judgment calls.
- A confirmed bug is never filed as a PR follow-up. It is fixed before merge or escalated at the ceiling.
- Nits are advisory. Do not block on nits. Log them so the next session can clean them up.
