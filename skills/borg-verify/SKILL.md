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

**A skip never skips the merge conditions.** Even a real docs-only or one-line PR still runs Step 1 items 1 and 5 (the saved `gh pr diff` and the recorded head SHA, which Step 4 item 5 needs) and Step 4 items 4 and 5: CI read at the head you are merging, then `borg pr land`. If skipping the reviewer, say so in one line, then go to Step 4 (item 1 for a single-line change, item 4 for a docs-only diff).

## Step 1: Gather Inputs

Before spawning the reviewer, collect:

1. **Diff and head, read together** — read `gh pr view <PR-number> --json headRefOid`, then take the diff with `gh pr diff <PR-number> > <diff-file>` (always `gh pr diff`, never `git diff`: `borg pr land` compares it with a later `gh pr diff`, so both must come from the same source), then read `headRefOid` again. The two reads must match; if they differ, a push landed in between, so retake the diff and both reads, at most 3 attempts in all, then STOP and escalate with "borg-verify: head moved while the diff was read on <branch>. Human review required. Branch is NOT merged." **An empty `<diff-file>` or a failed `gh pr diff` (GitHub refuses a too-large diff, or the network drops) is never a diff:** STOP and escalate with "borg-verify: diff unreadable at <sha> on <branch>. Human review required. Branch is NOT merged." Never hand the reviewer an empty DIFF.
2. **Acceptance criteria (ACs)** — from `<repo>/PROJECT_PLAN.md` (the "Acceptance criteria"
   section) or passed inline by the orchestrator. If neither exists, note "no ACs — scope+tests
   only".
3. **Verification command** — from `PROJECT_PLAN.md` ("verification" line) or from `CLAUDE.md`
   (devcontainer pattern: `drone exec <repository> -- <cmd>`). If absent, note "unverifiable".
4. **Repository name** — registry name for `drone exec` calls.
5. **Verified head** — the SHA both `headRefOid` reads in item 1 agreed on, recorded as the verified head (`<sha>` below, always the full 40-hex value: `borg pr land` and `borg pr tally` refuse a shorter one). Items 1 and 5 run even when a skip applies. Record it and the diff again after every fix, since a fix moves the head (that restart records a new verified head; it is not a head move under Step 4 item 5).

The three counters (review rounds, head moves, fix attempts) are per PR and live in a PR comment that `borg pr tally` reads and posts, so a re-run of Steps 1-4 and a later session continue them and no ceiling restarts.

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
- After the fix, re-run Steps 1-4 on the updated diff.
- **CEILING: 2 fix attempts maximum, one counter per PR.** Record each with
  `borg pr tally <PR-number> --repo <owner/repo> --fix --sha <sha>` before the fix starts.
  Every fix attempt counts, whether it answers a reviewer FAIL here, a
  confirmed `/code-review` bug or a CI failure in Step 4. Each fix is followed by a full
  re-run of Steps 1-4 on the new head. A blocking verdict is a reviewer FAIL or a Step 4
  verdict of FAIL (blocked by review, or a CI failure). The tally exit code is the action:
  - 0 recorded (1st or 2nd blocking verdict): do the fix, then re-run the gate.
  - 4, **the 3rd blocking verdict: STOP. Do NOT loop further.** Escalate to the human:
    "borg-verify: 3 blocking verdicts (reviewer FAIL, review bugs or CI failure) on <branch>. Human review required.
     Last findings: <findings list>. Branch is NOT merged."
  - 2, the 3 rounds are spent, so a fix could not be re-run: escalate with the rounds message below.
  - 6 (`gh` failed or the counter comment is unreadable): escalate with the gh message.
- **CEILING: at most 3 `/code-review` rounds per PR, head-move re-runs included** (Noah's standing rule: a blocking gate, 3 rounds, then escalate). A round is a run in which `/code-review` actually ran, recorded by `borg pr tally <PR-number> --repo <owner/repo> --round --sha <sha>` (Step 4 item 1). A run that stopped at a Step 3 reviewer FAIL is not a round, and neither is a Cortex run where it did not run; reviewer runs are bounded by the 3 blocking verdicts instead. A re-run that would be a 4th round (tally exit 2) escalates instead, and so does a 3rd round that leaves a confirmed bug (the fix tally exits 2):
  "borg-verify: 3 /code-review rounds used on <branch>. Bugs left: <list, or none if a head move needs a 4th round>. Human review required. Branch is NOT merged."
- Never debate the verdict with the reviewer. Never ask for a softer verdict.

## Step 4: Code review and CI gate (BLOCKING)

The reviewer's PASS or PASS_WITH_NITS is necessary, not sufficient. Decided 2026-11-29: `/code-review` is a blocking gate, and bugs are never PR follow-ups. Items 1-3 are skipped only by the docs-only skip. Items 4 and 5 always run. The merge decisions live in `borg pr` code (`docs/pr-verbs.md` lists every exit code); this step runs the verbs and does the one action each exit code names. `<owner/repo>` is the PR's repository, `<sha>` the verified head and `<diff-file>` the diff saved in Step 1.

1. **Run `/code-review`.** On Claude Code, first record the round with `borg pr tally <PR-number> --repo <owner/repo> --round --sha <sha>` (exit 0 go on; exit 2 this would be a 4th round, so do not run it and escalate with the rounds message in Step 3; exit 6 escalate with the gh message), then call Skill `code-review` with args `high <PR-number>`. If `/code-review` leaves a local `pr-<number>-review` branch behind, delete it (`git branch -D pr-<number>-review`, after confirming it is not checked out). **On a host with no `/code-review` (Cortex Code), the gate fails closed:** record no round, write "code-review: NOT RUN (no /code-review on this host)" in the output, tell the user the review did not run, and do NOT merge until the user gives an explicit go in this conversation. There is no fallback reviewer; the user's go is the only way past. Never write "skipped" and continue.
2. **Triage every finding against the code.** Open the cited file and line at the PR head and confirm the finding is real. Finding URLs can name the wrong repository owner, so confirm the file and line, not the link.
   - **A bug** (blocks): a correctness error or regression; fail-open or fail-closed behaviour the spec does not intend; code that disagrees with its own docs or PR body; a test that proves nothing.
   - **Not a bug** (does not block): efficiency, style, duplication, readability, or a spec gap or feature outside what the PR claims.
3. **Decide.** Any confirmed bug makes the gate verdict **FAIL (blocked by review)** until it is fixed. Do NOT merge. Fix it (same path as Step 3 FAIL: record the fix attempt with `borg pr tally ... --fix` first), then re-run Steps 1-4 on the new head. Put each non-bug in the PR body's "Known follow-ups", one line with its reason.
4. **CI must be green at the head you merge.** Read CI with `borg pr gate <PR-number> --repo <owner/repo> --wait --timeout 540`, never with the exit code of `gh pr checks` (it is 0 even when checks failed) and never with a hand-rolled poll. Every check counts: a failing optional check is a failure. Run it in the foreground and set the Bash tool timeout to 600000 ms, because the default of 120000 ms kills a 540 second wait. Its JSON `head` names the head it read; when that is not `<sha>`, go to item 5, which reports the move. Do not use `borg pr merge-train`: it rebases, which moves the head off the verified one. Act on the exit code:
   - 0 green (`pass` and `skipping` do not block): go to item 5.
   - 1 failing: a blocking verdict. Record the fix attempt (Step 3), fix, then re-run Steps 1-4 on the new head. When the attempts run out, escalate with the Step 3 message.
   - 2 pending: gate again, at most 3 calls in all for one verified head (about 30 minutes). After the 3rd call apply the stuck-queue rule below, then escalate with "borg-verify: CI still pending at <sha> on <branch>: <pending checks, from gh pr checks <PR-number> --json name,bucket,link>. Human review required. Branch is NOT merged."
   - 3 cancelled without ever getting a runner: infrastructure, never a fix attempt. The first time for this verified head, run `gh run rerun <run-id> --failed` for each id in the JSON `rerun_run_ids`, then gate again. The second time, apply the stuck-queue rule below, then escalate with "borg-verify: CI cancelled without a runner twice at <sha> on <branch>. Human review required. Branch is NOT merged."
   - 6, or any other code: escalate with "borg-verify: CI state unreadable at <sha> on <branch>: <gh error>. Human review required. Branch is NOT merged."
   - **Stuck `contract-macos` is a rule of noah-goodrich/borg-collective only** (Noah's standing rule, 2026-11-04); no other repository has it. It is checked first among the escalations above, and only after the final gate call (the 3rd call that exited 2, or the 2nd exit 3), never earlier. It applies when `contract-macos` is the only check still pending (waited more than 5 minutes for a runner) or the one cancelled without a runner (cancelled at 15 minutes with no steps run; check with `gh run view <run-id> --json jobs`), and only when every other check in the rollup is `pass`. Read the rollup with `gh pr checks <PR-number> --json name,bucket,link`, with no required-only filter: an optional check, or one made required later such as `release-gate`, counts like any other, and any other check that is not `pass` means no stuck-queue rule. (1) Read `gh pr view <PR-number> --json headRefOid` and confirm it is still `<sha>` (if it moved, go to item 5, which reports the move), confirm from that same rollup that every check other than `contract-macos` is `pass`, and re-read the PR comments. (2) Run `bats tests/cli_contract.bats` locally in a scratch worktree at `<sha>`. (3) Post the result on the PR as a comment with `<sha>`. (4) Merge with `gh pr merge <PR-number> --admin --squash --match-head-commit <sha>`; every merge condition in item 5 still applies except the gate exit 0, which the green other checks, the local contract run and the PR comment replace; `--admin` stands in only for the `contract-macos` result. A failing local run blocks, and a `contract-macos` that ran and failed is an exit 1, never this rule. A refused merge here escalates with gh's message and is not retried. This is the only `--admin` in this skill.
5. **Land the merge.** Only when all of these hold: the reviewer verdict is PASS or PASS_WITH_NITS (a degrade case included), or the docs-only skip or the single-line skip applied; no confirmed bug remains; the code review ran, or the docs-only skip applied, or the user gave an explicit go because the host has no `/code-review`; and `borg pr gate` exited 0 for `<sha>`. A degrade case (no `PROJECT_PLAN.md`, verification command absent) is not a skip: the reviewer and the code review still run. Run `borg pr land <PR-number> --repo <owner/repo> --sha <sha> --diff <diff-file>`. It merges by the method the repository allows (squash, else merge, else rebase), pinned with `--match-head-commit`, and never uses `--admin`. Act on the exit code:
   - 0 merged: report it.
   - 1 head moved (by someone else) and the diff changed: the verdict no longer covers the new head. Record `borg pr tally <PR-number> --repo <owner/repo> --head-move --sha <sha>` (exit 3 is the 3rd head move: escalate with "borg-verify: head moved more than 2 times on <branch>. Pending diff: <diff>. Human review required. Branch is NOT merged."; exit 6 escalate with the gh message), then re-run Steps 1-4 on the new head. That is not a fix attempt, and it is a round only if `/code-review` runs.
   - 2 head moved (by someone else) and the diff is the same (someone else updated the branch from the base): record the head move as for exit 1, take the JSON `head` as the new verified head, gate CI again at it (item 4), then land again with it.
   - 3 a diff is empty or unreadable: never a match. Escalate with "borg-verify: diff unreadable at <sha> on <branch>. Human review required. Branch is NOT merged."
   - 4 gh declined the merge for another reason: escalate to the user with gh's message. Never retry with `--admin`.
   - 5 land merged the base into the branch and the diff is the same (a busy base, not the author's move; no tally, no head move): take the JSON `head` as the new verified head, gate CI again at it (item 4), then land again with it.
   - 7 land merged the base into the branch and the diff changed (not the author's move either; no tally, no head move): the verdict no longer covers the new head, so take the JSON `head` and re-run Steps 1-4 on it. That is not a fix attempt, and it is a round only if `/code-review` runs.
   - **Base-merge budget: at most 3 exits of 5 or 7 together in all for one PR**, counted in this session like the 3 gate calls in item 4 (no tally counter, and the count does not reset when Steps 1-4 re-run). The 4th escalates with "borg-verify: the base kept moving under <branch>, land merged it in 3 times. Human review required. Branch is NOT merged."
   - 6, or any other code: escalate with the gh error.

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

`Iterations` is the one shared fix counter, per PR, read from the `borg pr tally` JSON: fix attempts spent on reviewer FAILs, review bugs and CI failures together. A head move does not change it.

## Rules

- The reviewer is NEVER the worker. Always a fresh spawn. Single-agent self-critique degenerates.
- The reviewer NEVER edits files. Read-only + run tests only.
- The existing SubagentStop citation hook remains the always-on floor; this gate is additive.
- Bounded termination: the 2-fix-attempt ceiling (reviewer FAILs, review bugs and CI failures counted together), the 3-round `/code-review` ceiling, the CI wait (3 gate calls per verified head, about 30 minutes), the base-merge budget (3 land exits of 5 or 7 per PR) and the 2-head-move limit are hard, each counted per PR by `borg pr tally` where it is a counter. No exceptions, no judgment calls.
- A confirmed bug is never filed as a PR follow-up. It is fixed before merge or escalated at the ceiling.
- Nits are advisory. Do not block on nits. Log them so the next session can clean them up.
