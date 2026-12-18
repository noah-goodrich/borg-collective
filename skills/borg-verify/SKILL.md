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

| Condition | Action |
|-----------|--------|
| Diff is docs-only (`.md`, `.txt`, `.rst` only) | Skip gate entirely — no verdict needed |
| Single-line change, no logic touched | Skip gate entirely |
| No `PROJECT_PLAN.md` and no inline ACs | Run scope + tests only (advisory, cannot FAIL) |
| Verification command absent / unknown | Report "unverifiable" — do NOT issue FAIL |

If skipping, say so in one line and proceed to merge.

## Step 1: Gather Inputs

Before spawning the reviewer, collect:

1. **Diff** — `gh pr diff <PR-number>` or `git -C <repo> diff main...<branch>`. Full patch text.
2. **Acceptance criteria (ACs)** — from the repository's plan (the "Acceptance criteria"
   section) or passed inline by the orchestrator. Resolve the plan with
   `borg checkpoint-prepare --plan-path --cwd <repo>`, which prints its path or nothing: a verify
   worktree has no `PROJECT_PLAN.md` link of its own, so never open `<repo>/PROJECT_PLAN.md`
   directly. If there is no plan and no inline ACs, note "no ACs — scope+tests only".
3. **Verification command** — from the plan ("verification" line) or from `CLAUDE.md`
   (devcontainer pattern: `drone exec <repository> -- <cmd>`). If absent, note "unverifiable".
   **No `.devcontainer` in the repository** (borg-collective itself is one): the PR's CI is the test
   run. Pass the verification command as `ci: gh pr checks <PR-number> -R <owner/repo>`. Never try
   `drone exec` there and never run the tests on the host (#649).
4. **Repository name** — registry name for `drone exec` calls.
5. **Head SHA** — `gh pr view <PR-number> --json headRefOid -q .headRefOid`. This is the commit the verifier tests; never a branch name or a local ref.

## Step 1b: Create the Verify Worktree (orchestrator, not the verifier)

The verifier cannot create a checkout: `hooks/borg-verifier-guard.sh` allows only `git worktree list` and denies `git fetch`, so `drone exec` is the only way to run checks. So YOU create the checkout, before spawning, with plain commands (no `$( )`):

1. `git -C <repo-path> fetch -q origin pull/<PR-number>/head`
2. `git -C <repo-path> worktree add --detach /Users/noah/.local/state/borg/worktrees/<repo-basename>/verify-<PR-number> <head-sha>`
3. `git -C /Users/noah/.local/state/borg/worktrees/<repo-basename>/verify-<PR-number> rev-parse HEAD` must equal the head SHA from Step 1. If it does not, remove the worktree and stop: do not verify a different commit.

`<repo-basename>` is the last path segment of `<repo-path>`. The path is under the standard worktree root so `borg reap-worktrees` can clean it if you never reach Step 4. Detached-worktree safety (reaping, branch checks) is tracked in #570.

## Step 2: Spawn ONE Independent Reviewer

Spawn a single fresh subagent with `subagent_type: "borg-collective:borg-verifier"` (Sonnet/high, read-only: no Edit/Write). Pass ONLY:

- The full diff text (not the worker's transcript or reasoning).
- The ACs list (or "none").
- The verification command (or "none").
- The repository name (for `drone exec`).
- The verify worktree path and the head SHA from Step 1b.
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
  VERIFY WORKTREE: <absolute path of the detached checkout at HEAD SHA>
  HEAD SHA: <sha>

You only read and run tests inside VERIFY WORKTREE. Never create, fetch, check out, or remove a
worktree or branch; the orchestrator made that checkout for you.

DO the following in order:

1. RE-RUN VERIFICATION (if command is not "none"):
   Run it inside VERIFY WORKTREE through the container: `drone exec <REPOSITORY NAME> --worktree <VERIFY WORKTREE> -- <cmd>`, so it tests HEAD SHA. Run `make lint`, `pytest` and the eval bats this way; never build a `.venv` in the worktree. If `drone exec` cannot reach the worktree, report "could not verify" with its message and do not fall back to the host. Host-only: `tests/cli_contract.bats` (it exercises `borg.zsh` on macOS) runs with `run-in <VERIFY WORKTREE> <cmd>`.
   Execute: <verification command>
   Record: ran=true/false, green=true/false. A non-zero exit = green:false.
   If the command starts with `ci:`, the repository has no `.devcontainer`: do NOT use `drone exec` and
   do NOT run tests on the host. Run `gh pr checks <N> -R <owner/repo>` and take its result as the test
   evidence. If checks are pending, wait for them (re-run the command) or report them as pending; never
   report green on a pending check. A failing required check is green:false, so FAIL. Set ran=true,
   green from the checks, command to the `gh pr checks` call, and say in the summary that the tests ran
   in CI and not in the verifier.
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
- A finding is severity="error" only if it meets all three conditions in
  "The merge bar" (reproduced by running it, wrong behaviour not wording,
  hits a caller or usage that exists today). Anything else is a nit.
- PASS_WITH_NITS if: all ACs met or partial, tests green, no errors, but nit-level findings exist.
- PASS if: all ACs met, tests green, no findings.
- If ACs are "none": FAIL only on test failure or error-severity findings; otherwise PASS or
  PASS_WITH_NITS.
```

## Step 3: Parse Verdict and Gate

Read the reviewer's JSON output. Apply the gate:

**PASS**
- Log: "borg-verify: PASS — <summary>"
- Proceed to `gh pr merge`.

**PASS_WITH_NITS**
- Log nits (advisory only): list each `nit`-severity finding.
- Proceed to `gh pr merge`. Nits are not blockers.

**FAIL**
- Block merge. Do NOT call `gh pr merge`.
- **No automatic fix rounds.** Do not spawn a fixer or re-run /borg-verify on your own. Send the findings to the human as merge / park / close; "another round" is never the default option:
  "borg-verify: FAIL on <branch>. Findings: <findings list>. Branch is NOT merged."
- Never debate the verdict with the reviewer. Never ask for a softer verdict.

## Step 4: Remove the Verify Worktree (always, whatever the verdict)

After the verdict is parsed, including FAIL, run `git -C <repo-path> worktree remove --force /Users/noah/.local/state/borg/worktrees/<repo-basename>/verify-<PR-number>` with the literal absolute path (never `$PWD` or a variable), then `git -C <repo-path> worktree prune`. If the verifier errored or timed out, still remove it. The done state is: no `verify-<PR-number>` entry in `git -C <repo-path> worktree list`.

## The merge bar

- A PR merges when borg-verifier passes (suites green, acceptance criteria met) and the review of the latest delta has no bug that blocks.
- A review finding blocks only if all three hold: it was reproduced by running it, it is wrong behaviour (not wording), and it hits a caller or usage that exists today.
- Latent edges, unverified candidates and cleanups go into ONE follow-up issue per PR, filed at merge. Doc wording is corrected in the same merge with no re-review.
- One verifier run and one review per head. A doc-only or follow-up-only touch-up is not re-reviewed.
- Verify the pushed head (compare `gh pr view --json headRefOid` with the SHA that was verified) and read CI buckets (`gh pr checks --json name,bucket`), never the exit code.

## Output to Orchestrator

After the gate resolves (merge or escalation), report:

```
borg-verify: <PASS|PASS_WITH_NITS|FAIL|ESCALATED>
  PR: #<number> (<branch>)
  Tests: <ran/green or skipped>
  ACs: <N met, M partial, K unmet> (or "no ACs — scope+tests only")
  Findings: <count> (<error/warning/nit breakdown>)
  Action: <merged | blocked — escalated to human: merge / park / close>
```

## Rules

- The reviewer is NEVER the worker. Always a fresh spawn. Single-agent self-critique degenerates.
- The reviewer NEVER edits files. Read-only + run tests only.
- The existing SubagentStop citation hook remains the always-on floor; this gate is additive.
- Bounded termination: one verifier run per head, no automatic fix rounds. No exceptions, no judgment calls.
- Nits are advisory. Do not block on nits. Log them so the next session can clean them up.
