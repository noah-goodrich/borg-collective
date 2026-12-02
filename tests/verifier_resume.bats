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

PRVERBS="$ROOT/docs/pr-verbs.md"

# Lines of $VERIFY from the line matching $1 up to (not including) the next line matching $2.
region() { awk -v s="$1" -v e="$2" '$0 ~ s {on=1; print; next} on && $0 ~ e {exit} on' "$VERIFY"; }

# The non-usage exit codes docs/pr-verbs.md lists under the heading containing $1.
documented_codes() {
    awk -v h="$1" '/^## /{on=(index($0, h) > 0)} on && /^- [0-9]+ /{print $2}' "$PRVERBS" | grep -vx 64
}

# Every code in $2... has exactly one bullet "   - <code> " in the region text $1.
one_action_per_code() {
    local text="$1" code
    shift
    for code in "$@"; do
        [ "$(echo "$text" | grep -c -E "^ *- ${code}[ ,]")" -eq 1 ]
    done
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

@test "borg-verify: item 4 calls borg pr gate --wait and names one action for every documented exit code" {
    local item codes
    item="$(region '^4[.] [*][*]CI must be green' '^5[.] ')"
    echo "$item" | grep -q 'borg pr gate <PR-number> --repo <owner/repo> --wait --timeout 540'
    codes="$(documented_codes 'borg pr gate')"
    [ "$(echo "$codes" | tr '\n' ' ')" = "0 1 2 3 6 " ]
    one_action_per_code "$item" $codes
    echo "$item" | grep -q 'rerun_run_ids'
    echo "$item" | grep -q 'Do not use `borg pr merge-train`'
}

@test "borg-verify: a long borg pr gate --wait call says to set the Bash tool timeout to 600000 ms" {
    region '^4[.] [*][*]CI must be green' '^5[.] ' | grep -q 'set the Bash tool timeout to 600000 ms'
}

@test "borg-verify: item 5 calls borg pr land with --sha and --diff, one action per documented exit code" {
    local item codes
    item="$(region '^5[.] [*][*]Land the merge' '^## ')"
    echo "$item" | grep -q 'borg pr land <PR-number> --repo <owner/repo> --sha <sha> --diff <diff-file>'
    codes="$(documented_codes 'borg pr land')"
    [ "$(echo "$codes" | tr '\n' ' ')" = "0 1 2 3 4 5 6 7 " ]
    one_action_per_code "$item" $codes
}

@test "borg-verify: the skill never spells the merge method, a patch-id or a repo-settings read; land does" {
    [ -z "$(grep -F -e 'patch-id' -e 'squashMergeAllowed' -e 'update-branch' -e 'mergeStateStatus' "$VERIFY")" ]
}

@test "borg-verify: every counter is per PR and goes through borg pr tally with its own flag" {
    grep -q 'borg pr tally <PR-number> --repo <owner/repo> --round --sha <sha>' "$VERIFY"
    grep -q 'borg pr tally <PR-number> --repo <owner/repo> --head-move --sha <sha>' "$VERIFY"
    grep -q 'borg pr tally <PR-number> --repo <owner/repo> --fix --sha <sha>' "$VERIFY"
    grep -q 'one counter per PR' "$VERIFY"
    [ -z "$(grep 'head moves per gate' "$VERIFY")" ]
    [ -z "$(grep 'one counter for the whole gate' "$VERIFY")" ]
    [ -z "$(grep 'gh pr comment <PR-number> --body "borg-verify: /code-review round' "$VERIFY")" ]
}

@test "borg-verify: the fix ceiling names an action for every documented tally exit code" {
    local item
    item="$(region '^- [*][*]CEILING: 2 fix attempts maximum' '^- [*][*]CEILING: at most 3')"
    one_action_per_code "$item" 0 2 4 6
    [ "$(documented_codes 'borg pr tally' | tr '\n' ' ')" = "0 2 3 4 6 " ]
    region '^5[.] [*][*]Land the merge' '^## ' | grep -q 'exit 3 is the 3rd head move'
    region '^1[.] [*][*]Run `/code-review`' '^2[.] ' | grep -q 'exit 2 this would be a 4th round'
}

@test "borg-verify: a round counts only when /code-review ran; a changed-diff head move is no fix attempt" {
    [ -z "$(grep 'Every full run of Steps 1-4 is one round' "$VERIFY")" ]
    grep -q 'A run that stopped at a Step 3 reviewer FAIL is not a round' "$VERIFY"
    grep -q 'A round is a run in which `/code-review` actually ran' "$VERIFY"
    grep -q 'That is not a fix attempt, and it is a round only if `/code-review` runs' "$VERIFY"
}

@test "borg-verify: a skip still saves the gh pr diff and records the head SHA" {
    grep -q 'skip Step 2, Step 3 and Step 4 items 1-3' "$VERIFY"
    grep -q 'still runs Step 1 items 1 and 5' "$VERIFY"
    grep -q 'Items 1 and 5 run even when a skip applies' "$VERIFY"
}

@test "borg-verify: the saved diff always comes from gh pr diff, the same source land compares with" {
    grep -q 'always `gh pr diff`, never `git diff`' "$VERIFY"
    [ -z "$(grep 'git -C <repo> diff main' "$VERIFY")" ]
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

@test "borg-verify: the merge condition names the skips that satisfy review; a degrade case never does" {
    local item
    item="$(region '^5[.] [*][*]Land the merge' '^## ')"
    echo "$item" | grep -q 'the code review ran, or the docs-only skip applied, or the user gave an explicit go'
    echo "$item" | grep -q 'A degrade case (no `PROJECT_PLAN.md`, verification command absent) is not a skip'
    [ -z "$(grep 'satisfies the review requirement only for' "$VERIFY")" ]
    [ -z "$(grep -i 'skip row' "$VERIFY")" ]
    [ -z "$(grep -i 'skip table' "$VERIFY")" ]
}

@test "borg-verify: the head is read before and after the diff and the two reads must match" {
    grep -q 'then read `headRefOid` again. The two reads must match' "$VERIFY"
    grep -q 'at most 3 attempts in all' "$VERIFY"
    grep -q 'borg-verify: head moved while the diff was read on <branch>' "$VERIFY"
    grep -q 'the SHA both `headRefOid` reads in item 1 agreed on' "$VERIFY"
    [ -z "$(grep 'Keep the diff from item 1 to compare later' "$VERIFY")" ]
}

@test "borg-verify: a fix re-runs Steps 1-4 on the updated diff and the counters carry on the PR" {
    grep -q 'After the fix, re-run Steps 1-4 on the updated diff' "$VERIFY"
    grep -q 'so a re-run of Steps 1-4 and a later session continue them' "$VERIFY"
    [ -z "$(grep 're-run /borg-verify on the updated diff' "$VERIFY")" ]
}

@test "borg-verify: a single-line change skips the reviewer but never /code-review for a code path" {
    grep -q '\*\*Single-line skip\.\*\* Single-line change, no logic: skip Step 2 and Step 3 only' "$VERIFY"
    grep -q 'the single-line skip never skips `/code-review` for a code path' "$VERIFY"
    [ -z "$(grep 'If the changed file is not `.md`' "$VERIFY")" ]
    grep -q 'Step 4 items 1-3 still run, because `/code-review` is a blocking gate for code' "$VERIFY"
    grep -q 'Items 1-3 are skipped only by the docs-only skip' "$VERIFY"
}

@test "borg-verify: the CEILING bullet keeps its wrapped shape" {
    local line
    line="$(grep -n 'CEILING: 2 fix attempts maximum' "$VERIFY" | cut -d: -f1)"
    [ -n "$line" ]
    [ "$(sed -n "${line}p" "$VERIFY" | awk '{print length($0)}')" -le 100 ]
}

@test "borg-verify: the only --admin merge is borg-collective's contract-macos rule, after the final gate call" {
    local merges rule
    merges="$(grep -n 'gh pr merge .*--admin' "$VERIFY")"
    [ "$(echo "$merges" | wc -l)" -eq 1 ]
    rule="$(echo "$merges" | cut -d: -f2-)"
    echo "$rule" | grep -q 'rule of noah-goodrich/borg-collective only'
    echo "$rule" | grep -q 'only after the final gate call'
    echo "$rule" | grep -q 'checked first among the escalations'
    echo "$rule" | grep -q 'only when every other check in the rollup is `pass`'
    echo "$rule" | grep -q 'gh pr checks <PR-number> --json name,bucket,link'
    [ -z "$(grep -e '--required' "$VERIFY")" ]
    echo "$rule" | grep -q 'bats tests/cli_contract.bats'
    echo "$rule" | grep -q 'This is the only `--admin` in this skill'
    echo "$rule" | grep -q -e '--admin --squash --match-head-commit <sha>'
    [ -z "$(grep -- '--admin' "$VERIFY" | grep -v 'contract-macos' | grep -v -i -e 'never' -e 'no ')" ]
}

@test "borg-verify: land exits 5 and 7 are not head moves and share a budget of 3" {
    local item
    item="$(region '^5[.] [*][*]Land the merge' '^[#]')"
    echo "$item" | grep -q '7 land merged the base into the branch and the diff changed'
    echo "$item" | grep -q 'no tally, no head move'
    echo "$item" | grep -q 'at most 3 exits of 5 or 7 together in all for one PR'
}

@test "borg-verify: a second runner-less cancel escalates as infrastructure and never spends a fix attempt" {
    local item
    item="$(region '^4[.] [*][*]CI must be green' '^5[.] ')"
    echo "$item" | grep -q 'infrastructure, never a fix attempt'
    echo "$item" | grep -q 'The second time, apply the stuck-queue rule below, then escalate'
    [ -z "$(grep 'a second exit 3 counts as exit 1' "$VERIFY")" ]
}

@test "borg-verify: the skill hard-codes no merge method or borg-collective setting outside its named rule" {
    local generic
    generic="$(grep -v 'noah-goodrich/borg-collective only' "$VERIFY" | grep -v 'contract-macos')"
    [ -z "$(echo "$generic" | grep -e '--squash' -e '--rebase' -e '--merge ')" ]
    [ -z "$(echo "$generic" | grep "this repository's method")" ]
    grep -q 'squash, else merge, else rebase' "$VERIFY"
}

@test "borg-verify: a degrade-case reviewer FAIL blocks, and no text calls the degrade advisory" {
    [ -z "$(grep 'advisory, cannot FAIL' "$VERIFY")" ]
    grep -q 'The reviewer verdict still gates: a FAIL blocks like any other' "$VERIFY"
    grep -q 'its reviewer FAIL blocks (bugs block merge)' "$VERIFY"
    grep -q 'PASS_WITH_NITS (a degrade case included)' "$VERIFY"
}

@test "borg-verify: the Output block reports both ceilings, the skip and the Cortex wait" {
    grep -q 'Rounds: <N of 3 /code-review rounds>, head moves: <M of 2>' "$VERIFY"
    grep -q 'Skip: <none | docs-only | single-line>' "$VERIFY"
    grep -q "NOT RUN, awaiting the user's go" "$VERIFY"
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
