# borg pr: gate, land, tally and merge-train

Named verbs replace the recurring ad-hoc `gh pr checks | ...` and merge pipelines. All shell out to `gh` with argv lists, print one human summary line to stderr, print JSON to stdout when `--json` is given or stdout is not a TTY, and carry the verdict in the exit code. Code: `borg_core/gh/`.

## borg pr gate <n> [--repo R] [--wait] [--timeout S] [--json]

Reads the check rollup and reports `{n, head, state, verdict, checks:{pass, fail, pending, cancelled_no_runner}, failing, rerun_run_ids}`.

- 0 green (all checks succeeded, skipped or neutral)
- 1 failing (including a job cancelled after it started)
- 2 pending, or `--wait` reached its ceiling (default 1800 seconds)
- 3 cancelled without ever getting a runner (needs a rerun, not a fix)
- 6 `gh` could not be run, timed out (120 seconds per call), or failed
- 64 usage error (bad flag, non-integer PR, unknown verb)

`--wait` keeps an empty check list pending for 3 polls (checks may not have registered yet), as merge-train does, so a PR whose CI has not started is never green on the first poll; after the grace an empty list is green (a repository with no checks). Without `--wait` an empty list is green at once.

Every check in the rollup counts: a failing optional check is a failure like any other.

## borg pr land <n> --sha SHA --diff FILE [--repo R] [--json]

The merge step of the borg-verify gate. `SHA` is the full 40-hex verified head (anything shorter is a usage error) and `FILE` is the `gh pr diff` saved at that head. It reads the merge method the repository allows (squash, else merge, else rebase), compares the live head with `SHA`, and merges with `--match-head-commit SHA`. When the head moved it compares `git patch-id --verbatim` of the live diff with the saved one, and the new head is in the JSON `head`. A refused merge re-reads the head and `mergeStateStatus`: a moved head takes the patch-id rule whatever the status; when the state is BEHIND and gh's refusal says the branch is out of date, it runs `gh pr update-branch` (a merge, never a rebase), waits up to 30 seconds for the head to change, and takes the patch-id rule, but a change after its own update-branch exits 5 or 7, never 1 or 2; any other refusal exits 4 with gh's message. A diff with a binary change is never the same diff (patch-id cannot see binary content). It never uses `--admin` and never deletes the branch.

- 0 merged at `SHA`
- 1 head moved (someone else moved it) and the diff changed: the verdict no longer covers this head, re-run the gate on it
- 2 head moved (someone else moved it) and the diff is the same: gate CI again at the new head, then land with the new head as `SHA`
- 3 the saved or live diff is empty or unreadable, the patch-id is empty, or the head kept moving while the diff was read: never a match
- 4 gh declined the merge for another reason, or update-branch failed or left the head unchanged; the message is on stderr
- 5 land itself merged the base into the branch (`update-branch`) and the PR's own diff is unchanged: the JSON `head` is the new head, re-gate CI at it and land again; this is not a head move by the author
- 6 `gh` could not be run or failed, or the repository allows no merge method
- 7 land itself merged the base into the branch and the diff changed: the JSON `head` is the new head, re-verify it (Steps 1-4); not a head move by the author, so no tally
- 64 usage error (`--sha` or `--diff` missing, or `--sha` is not 40 hex)

Exits 1 and 2 are head moves by someone else, exits 5 and 7 are the move land made (the skill allows 3 of them per PR, then escalates), and exit 3 is a diff nobody could read: the exits name what happened, and the borg-verify skill maps each to one action.

## borg pr tally <n> [--round] [--head-move] [--fix] [--sha SHA] [--repo R] [--json]

The counters of the borg-verify gate, one scope per PR. It reads the latest comment on the PR that starts `borg-verify: counters`, adds one to each counter named (`--sha` is the full 40-hex head), and posts the updated comment `borg-verify: counters rounds N/3, head moves M/2, fix attempts F/2 at SHA`, so a later session carries the counts. With no flag it only reads. A round is counted only when `/code-review` ran. A fix attempt also needs a round to re-run it, so `--fix` with the 3 rounds spent exits as the rounds ceiling. When a ceiling would be exceeded nothing is posted and the counters stay as they were. Other `borg-verify:` comments (a contract-macos result, for example) are ignored.

- 0 recorded (the JSON has the new counts)
- 2 rounds spent (3 `/code-review` rounds per PR)
- 3 head moves spent (2 per PR)
- 4 fix attempts spent (2 per PR)
- 6 `gh` failed, or the latest counter comment cannot be parsed (it never restarts at zero)
- 64 usage error (`--sha` missing when a counter is named, or not 40 hex)

## borg pr merge-train <n...> [--repo R] [--method squash] [--dry-run] [--yes]

Per PR, in the order given: update-branch (rebase) if behind, then wait until the head differs from the pre-update head and the checks for it are green (an empty check rollup counts as pending for a few polls, since checks may not have registered yet), rerun a runner-less cancellation at most once (a rerun refused because the run is still in progress is retried, not fatal), then `gh pr merge --squash --delete-branch --match-head-commit <head>`. It stops at the first problem and later PRs are not touched. The stdout report is a list of `{n, action, result, head}` entries (merge entries also carry `merge_sha`), where `action` is one of `update-branch`, `wait`, `rerun`, `merge`.

- 0 every PR merged
- 1 a check is failing
- 2 checks still pending at the timeout (`--timeout` is one deadline for the whole train, not per PR)
- 3 cancelled without a runner a second time
- 4 merge conflict, found before update-branch, by update-branch, or at merge time (the PR is named on stderr)
- 5 the head moved between the gate and the merge (`--match-head-commit` refused), or no head commit was known to pin to; re-gate
- 6 `gh` failed, or the merge was refused for another reason (for example a required check missing); the message is on stderr
- 7 the PR is closed without being merged
- 64 usage error, or stdin is not a TTY and `--yes` was not given

`--dry-run` prints the plan and issues no mutating `gh` call.

## Who may run merge-train

`merge-train` merges. Only a human or the orchestrator main loop may run it. Workflow agents and nanoprobes must never call it, because the authority to merge is not theirs. This is a rule, not a gate: nothing in the code refuses an agent. There is no `BORG_AGENT_CONTEXT` variable in this repo, agents run without a TTY, and `--yes` is a documented flag, so the non-TTY `--yes` requirement is a speed bump against accidents, not a barrier. The prohibition has to live in the agent-facing rules and skills. `gate` is read-only and safe for any caller.
