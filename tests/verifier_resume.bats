#!/usr/bin/env bats
# Contracts for agents/borg-verifier.md, skills/borg-verify, skills/borg-resume.

ROOT="${BATS_TEST_DIRNAME}/.."
VERIFIER="$ROOT/agents/borg-verifier.md"
VERIFY="$ROOT/skills/borg-verify/SKILL.md"
RESUME="$ROOT/skills/borg-resume/SKILL.md"

fm() { awk '/^---$/{n++; next} n==1' "$1"; }

@test "verifier: frontmatter pins sonnet/high with read-only tools" {
    [ -f "$VERIFIER" ]
    run fm "$VERIFIER"
    echo "$output" | grep -qx 'name: borg-verifier'
    echo "$output" | grep -qx 'model: claude-sonnet-5-5'
    echo "$output" | grep -qx 'effort: high'
    echo "$output" | grep -qx 'tools: Bash, Read, Grep, Glob'
    ! echo "$output" | grep -Eq '^tools:.*(Edit|Write)'
}

@test "verifier: description names the evaluator role" {
    run fm "$VERIFIER"
    echo "$output" | grep -qi 'independent pre-merge evaluator'
    echo "$output" | grep -q 'PASS/FAIL'
}

@test "borg-verify: spawns borg-collective:borg-verifier" {
    grep -q 'borg-collective:borg-verifier' "$VERIFY"
}

@test "borg-verify: no bare borg-nanoprobe reference remains" {
    run bash -c "grep -n 'borg-nanoprobe' '$VERIFY' | grep -v 'borg-collective:borg-nanoprobe'"
    [ "$status" -ne 0 ]
}

@test "borg-verify: /code-review is a blocking gate and a bug is never a follow-up" {
    grep -q 'Skill `code-review`' "$VERIFY"
    grep -q 'high <PR-number>' "$VERIFY"
    grep -q 'blocked by review' "$VERIFY"
    grep -q 'pr-<number>-review' "$VERIFY"
    grep -qi 'never filed as a PR follow-up' "$VERIFY"
}

@test "borg-verify: PASS no longer opens the gate before Step 4" {
    [ -z "$(grep 'Proceed to `gh pr merge`' "$VERIFY")" ]
    grep -q 'Proceed to Step 4' "$VERIFY"
}

@test "borg-verify: skip rules never skip Step 4 and never treat skill, agent, hook or rule markdown as docs" {
    grep -q 'Code paths are never docs-only' "$VERIFY"
    grep -q 'skills/\*/SKILL.md' "$VERIFY"
    grep -q 'agents/\*.md' "$VERIFY"
    grep -q 'A skip never skips the merge conditions' "$VERIFY"
    [ -z "$(grep -i 'skip gate entirely' "$VERIFY")" ]
    [ -z "$(grep -i 'proceed to merge' "$VERIFY")" ]
}

@test "borg-verify: CI buckets are read, bounded, and pass/skipping/fail/cancel are all decided" {
    grep -q 'gh pr checks <PR-number> --json name,bucket' "$VERIFY"
    grep -qi 'Never use the exit code' "$VERIFY"
    grep -q '`pass` and `skipping` do not block' "$VERIFY"
    grep -q '`fail` and `cancel` block' "$VERIFY"
    grep -q 'at most 30 minutes' "$VERIFY"
    grep -q 'escalate to the user' "$VERIFY"
}

@test "borg-verify: the merge is pinned to the verified head" {
    grep -q 'gh pr view <PR-number> --json headRefOid' "$VERIFY"
    grep -q -- '--match-head-commit <verified-sha>' "$VERIFY"
    grep -q 'Identical patch-id: re-check the buckets at the new head' "$VERIFY"
}

@test "borg-verify: one fix counter covers reviewer FAILs and review bugs" {
    grep -q 'one counter for the whole gate' "$VERIFY"
    grep -q 'Iterations: <n of 2 fix attempts used>' "$VERIFY"
    grep -q 'CEILING: 2 fix attempts maximum' "$VERIFY"
    grep -q '3rd blocking verdict: STOP' "$VERIFY"
    [ -z "$(grep 'Iterations: <n of 2>' "$VERIFY")" ]
}

@test "borg-verify: the run-count bound is the true one, and a changed-diff head move is not a fix attempt" {
    grep -q 'at most 3 reviewer runs and 3 `/code-review` rounds' "$VERIFY"
    grep -q 'a changed diff you did not write is not a fix attempt' "$VERIFY"
    [ -z "$(grep 'at most 5 reviewer runs' "$VERIFY")" ]
}

@test "borg-verify: the merge command names the squash method, everywhere it is spelled out" {
    grep -q 'gh pr merge <PR-number> --squash --match-head-commit <verified-sha>' "$VERIFY"
    [ -z "$(grep -o 'gh pr merge [<-][^ ]*[^`]*' "$VERIFY" | grep -v -e '--squash')" ]
}

@test "borg-verify: a skip row still saves the gh pr diff and records the head SHA" {
    grep -q 'skip Step 2, Step 3 and Step 4 items 1-3' "$VERIFY"
    grep -q 'still runs Step 1 items 1 and 5' "$VERIFY"
    grep -q 'Items 1 and 5 run even when a skip row applies' "$VERIFY"
    [ -z "$(grep -i 'Skip Steps 1-3' "$VERIFY")" ]
}

@test "borg-verify: the saved diff always comes from gh pr diff, the same source as the head-moved check" {
    grep -q '`gh pr diff <PR-number>`, always, never `git diff`' "$VERIFY"
    [ -z "$(grep 'git -C <repo> diff main' "$VERIFY")" ]
}

@test "borg-verify: a CI fail or cancel has a path: it spends a fix attempt, cancel gets one re-run, then escalation" {
    grep -q 'A CI `fail` is a blocking verdict' "$VERIFY"
    grep -q 'uses one of the 2 fix attempts' "$VERIFY"
    grep -q 'gets one re-run of that job' "$VERIFY"
    grep -q 'if it does not then pass, it counts as `fail`' "$VERIFY"
    grep -q '3 blocking verdicts (reviewer FAIL, review bugs or CI failure)' "$VERIFY"
}

@test "borg-verify: the skill has no table, so no row can exceed 72 columns" {
    [ -z "$(grep '^|' "$VERIFY")" ]
}

@test "borg-verify: a host without /code-review fails closed, not skipped" {
    grep -q 'the gate fails closed' "$VERIFY"
    grep -q 'code-review: NOT RUN' "$VERIFY"
    grep -q 'explicit go' "$VERIFY"
    grep -q 'Never write "skipped" and continue' "$VERIFY"
}

@test "borg-verify: bug 1, a recorded skip meets the merge condition's review requirement" {
    local item5
    item5="$(grep '^5\. \*\*Merge condition' "$VERIFY")"
    [ -n "$item5" ]
    echo "$item5" | grep -q 'the code review ran, or a skip row recorded it as skipped, or the user gave an explicit go'
}

@test "borg-verify: bug 2, three /code-review rounds per PR, head-move re-runs included, then escalate" {
    grep -q 'at most 3 `/code-review` rounds per PR, head-move re-runs included' "$VERIFY"
    grep -q 'borg-verify: 3 /code-review rounds used on <branch>' "$VERIFY"
    [ -z "$(grep 'no separate review ceiling' "$VERIFY")" ]
    [ -z "$(grep '5 `/code-review` runs' "$VERIFY")" ]
}

@test "borg-verify: bug 3, every head move is bounded, whether or not the diff changed" {
    grep -q 'at most 2 head moves per gate, counting every move whether or not the diff changed' "$VERIFY"
    [ -z "$(grep 'at most 2 head moves per gate, then escalate to the user with the pending diff' "$VERIFY")" ]
}

@test "borg-verify: bug 4, the diff comparison is by git patch-id --stable, not raw gh pr diff" {
    grep -q 'git patch-id --stable' "$VERIFY"
    grep -q 'Identical patch-id' "$VERIFY"
    [ -z "$(grep 'Compare `gh pr diff <PR-number>` now' "$VERIFY")" ]
}

@test "borg-verify: bug 5, a stuck contract-macos follows the standing --admin rule and nothing else gets --admin" {
    grep -q 'contract-macos' "$VERIFY"
    grep -q 'more than 5 minutes' "$VERIFY"
    grep -q 'cancelled at 15 minutes with no steps run' "$VERIFY"
    grep -q '`lint`, `test`, `python`, `eval-changed`, `viz`' "$VERIFY"
    grep -q 'bats tests/cli_contract.bats' "$VERIFY"
    grep -q 'scratch worktree at that exact head' "$VERIFY"
    grep -q 'gh pr merge <PR-number> --admin --squash --match-head-commit <full-sha>' "$VERIFY"
    grep -q '`--admin` never applies to a `contract-macos` that ran and failed' "$VERIFY"
    [ "$(grep -o -e '--admin' "$VERIFY" | wc -l)" -ge 2 ]
    [ -z "$(grep -o 'gh pr merge [^`]*--admin[^`]*' "$VERIFY" | grep -v -e '--squash' -e '--match-head-commit')" ]
}

@test "borg-verify: bug 6, an unreadable CI state escalates with a named message and cancel re-runs by link run id" {
    grep -q 'gh pr checks <PR-number> --json name,bucket,link' "$VERIFY"
    grep -q 'run id' "$VERIFY"
    grep -q 'borg-verify: CI state unreadable at <sha> on <branch>' "$VERIFY"
    [ -z "$(grep 'treat it as blocking' "$VERIFY")" ]
}

@test "borg-resume: status --json runs first, before any CronCreate" {
    grep -q 'borg-resume status --all --json' "$RESUME"
    local s c
    s="$(grep -n 'borg-resume status --all --json' "$RESUME" | head -1 | cut -d: -f1)"
    c="$(grep -n 'CronCreate' "$RESUME" | head -1 | cut -d: -f1)"
    [ "$s" -lt "$c" ]
}

@test "borg-resume: CronCreate is only the fallback, recurring:false, no-double-run prompt" {
    grep -q 'CronCreate' "$RESUME"
    grep -qi 'fallback' "$RESUME"
    grep -q 'recurring: false' "$RESUME"
    grep -qi 'already finished or was resumed, do nothing' "$RESUME"
}

@test "borg-resume: records are matched by scope or sid, terminal records block the fallback" {
    grep -q 'scope == "workflow:<runId>"' "$RESUME"
    grep -q 'CLAUDE_CODE_SESSION_ID' "$RESUME"
    grep -q 'do NOT `CronCreate`' "$RESUME"
}

@test "borg-resume: fallback is refused when paused, disabled, or status errors" {
    grep -q 'Do not use the fallback while `paused` or `disabled_env` is true' "$RESUME"
    grep -q 'exits non-zero' "$RESUME"
    grep -q 'launchctl list | grep borg.resume-watch' "$RESUME"
}

@test "borg-resume: no create_trigger" {
    run grep -q 'create_trigger' "$RESUME"
    [ "$status" -ne 0 ]
}

@test "borg-resume: no send_later" {
    run grep -q 'send_later' "$RESUME"
    [ "$status" -ne 0 ]
}

@test "borg-resume: no unpredictable-limit framing" {
    run grep -qi 'unpredictable' "$RESUME"
    [ "$status" -ne 0 ]
}

@test "borg-resume: names resumeFromRunId and SendMessage; workflow agents never SendMessaged" {
    grep -q 'resumeFromRunId' "$RESUME"
    grep -q 'SendMessage' "$RESUME"
    grep -qi 'workflow agents are never SendMessaged' "$RESUME"
}

@test "borg-resume: documents only CLI verbs that exist; kill switch named" {
    local v
    for v in status cancel pause unpause run ack defer; do grep -q "borg-resume $v" "$RESUME"; done
    run grep -Eq 'run --now|run --print|borg-resume log' "$RESUME"
    [ "$status" -ne 0 ]
    grep -q 'DISABLED' "$RESUME"
    grep -q 'BORG_RESUME_DISABLE=1' "$RESUME"
}

@test "borg-resume: keeps the honest caveats" {
    grep -qi 'lost if the session exits' "$RESUME"
    grep -qi 'session model' "$RESUME"
    grep -q 'RemoteTrigger' "$RESUME"
    grep -qi 'fresh cloud session' "$RESUME"
}
