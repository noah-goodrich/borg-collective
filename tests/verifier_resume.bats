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

@test "borg-verify: CI is read by borg pr gate, bounded, with every exit code decided" {
    grep -q 'borg pr gate <PR-number> --repo <owner/repo> --wait' "$VERIFY"
    grep -q 'Exit codes: 0 green' "$VERIFY"
    grep -q '`pass` and `skipping` do not block' "$VERIFY"
    grep -q 'at most 3 calls (about 30 minutes)' "$VERIFY"
    grep -q 'Exit 1 is a CI `fail`' "$VERIFY"
    grep -q 'Exit 2 after the 3 calls, or exit 6' "$VERIFY"
    grep -q 'Do not use `borg pr merge-train`' "$VERIFY"
}

@test "borg-verify: CI reading is not re-implemented in prose" {
    [ -z "$(grep -i 're-read about every minute' "$VERIFY")" ]
    [ -z "$(grep 'An empty list or an unknown bucket' "$VERIFY")" ]
    [ -z "$(grep 'at most 30 minutes, then STOP' "$VERIFY")" ]
}

@test "borg-verify: the merge is pinned to the verified head" {
    grep -q 'gh pr view <PR-number> --json headRefOid' "$VERIFY"
    grep -q -- '--match-head-commit <verified-sha>' "$VERIFY"
    grep -q 'Identical patch-id: gate again at the new head' "$VERIFY"
    grep -q 'If equal, go to item 5' "$VERIFY"
}

@test "borg-verify: one fix counter covers reviewer FAILs and review bugs" {
    grep -q 'one counter for the whole gate' "$VERIFY"
    grep -q 'Iterations: <n of 2 fix attempts used>' "$VERIFY"
    grep -q 'CEILING: 2 fix attempts maximum' "$VERIFY"
    grep -q '3rd blocking verdict: STOP' "$VERIFY"
    [ -z "$(grep 'Iterations: <n of 2>' "$VERIFY")" ]
}

@test "borg-verify: a round counts only when /code-review ran; a changed-diff head move is no fix attempt" {
    [ -z "$(grep 'Every full run of Steps 1-4 is one round' "$VERIFY")" ]
    grep -q 'A run that stopped at a Step 3 reviewer FAIL is not a round' "$VERIFY"
    grep -q 'A round is a run in which `/code-review` actually ran' "$VERIFY"
    grep -q 'a changed diff you did not write is not a fix attempt' "$VERIFY"
}

@test "borg-verify: the merge command names the squash method, everywhere it is spelled out" {
    grep -q 'gh pr merge <PR-number> --squash --match-head-commit <verified-sha>' "$VERIFY"
    [ -z "$(grep -o 'gh pr merge [<-][^ ]*[^`]*' "$VERIFY" | grep -v -e '--squash')" ]
}

@test "borg-verify: a skip still saves the gh pr diff and records the head SHA" {
    grep -q 'skip Step 2, Step 3 and Step 4 items 1-3' "$VERIFY"
    grep -q 'still runs Step 1 items 1 and 5' "$VERIFY"
    grep -q 'Items 1 and 5 run even when a skip applies' "$VERIFY"
}

@test "borg-verify: the saved diff always comes from gh pr diff, the same source as the head-moved check" {
    grep -q 'always `gh pr diff`, never `git diff`' "$VERIFY"
    [ -z "$(grep 'git -C <repo> diff main' "$VERIFY")" ]
}

@test "borg-verify: a CI fail or cancel has a path: it spends a fix attempt, cancel gets one re-run, then escalation" {
    grep -q 'Exit 1 is a CI .fail., a blocking verdict' "$VERIFY"
    grep -q 'uses one of the 2 fix attempts' "$VERIFY"
    grep -q 'gets one re-run of that job' "$VERIFY"
    grep -q 'a second exit 3 counts as exit 1' "$VERIFY"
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

@test "borg-verify: the merge condition names the skips that satisfy review; a degrade case never does" {
    local item5
    item5="$(grep '^5\. \*\*Merge condition' "$VERIFY")"
    [ -n "$item5" ]
    echo "$item5" | grep -q 'the code review ran, or the docs-only skip applied, or the user gave an explicit go'
    echo "$item5" | grep -q 'A degrade case (no `PROJECT_PLAN.md`, verification command absent) is not a skip'
    echo "$item5" | grep -q 'satisfies the review requirement only for a `.md`, `.txt` or `.rst` file'
    echo "$item5" | grep -q 'file that is not a code path'
    [ -z "$(grep -i 'skip row' "$VERIFY")" ]
    [ -z "$(grep -i 'skip table' "$VERIFY")" ]
}

@test "borg-verify: three /code-review rounds per PR, head-move re-runs included, then escalate" {
    grep -q 'at most 3 `/code-review` rounds per PR, head-move re-runs included' "$VERIFY"
    grep -q 'borg-verify: 3 /code-review rounds used on <branch>' "$VERIFY"
}

@test "borg-verify: every head move is bounded, and a fix push is not a head move" {
    grep -q 'at most 2 head moves per gate, counted after the verified head is recorded' "$VERIFY"
    grep -q 'counting every move whether or not the diff changed' "$VERIFY"
    grep -q 'a fix push restarts Steps 1-4 with a new verified head and is not a head move' "$VERIFY"
}

@test "borg-verify: the diff comparison is by whitespace-preserving git patch-id --verbatim, not raw gh pr diff" {
    grep -q 'git patch-id --verbatim < <diff-file>' "$VERIFY"
    grep -q 'Identical patch-id' "$VERIFY"
    [ -z "$(grep 'git patch-id --stable' "$VERIFY")" ]
}

@test "borg-verify: an indentation-only change differs under --verbatim and matches under --stable alone" {
    local d="$BATS_TEST_TMPDIR/pid"
    mkdir -p "$d"
    git -C "$d" init -q
    printf 'if x:\n    a\n' > "$d/f.py"
    git -C "$d" add f.py
    git -C "$d" -c user.name=t -c user.email=t@t commit -qm a
    printf 'if x:\n\ta\n' > "$d/f.py"
    local tab_v tab_s
    tab_v="$(git -C "$d" diff | git patch-id --verbatim | cut -d' ' -f1)"
    tab_s="$(git -C "$d" diff | git patch-id --stable | cut -d' ' -f1)"
    printf 'if x:\n  a\n' > "$d/f.py"
    local sp_v sp_s
    sp_v="$(git -C "$d" diff | git patch-id --verbatim | cut -d' ' -f1)"
    sp_s="$(git -C "$d" diff | git patch-id --stable | cut -d' ' -f1)"
    [ -n "$tab_v" ]
    [ "$tab_v" != "$sp_v" ]
    [ "$tab_s" = "$sp_s" ]
}

@test "borg-verify: an unreadable or empty diff is a named escalation, never a match" {
    grep -q 'An empty `<diff-file>`, a failed `gh pr diff`' "$VERIFY"
    grep -q 'or an empty patch-id is never a match' "$VERIFY"
    grep -q 'borg-verify: diff unreadable at <sha> on <branch>' "$VERIFY"
    grep -q 'Never hand the reviewer an empty DIFF' "$VERIFY"
    grep -q 'An empty diff or an empty patch-id, at record time or now, is never identical' "$VERIFY"
}

@test "borg-verify: the head is read before and after the diff and the two reads must match" {
    grep -q 'then read `headRefOid` again. The two reads must match' "$VERIFY"
    grep -q 'at most 3 attempts in all' "$VERIFY"
    grep -q 'borg-verify: head moved while the diff was read on <branch>' "$VERIFY"
    grep -q 'the SHA both `headRefOid` reads in item 1 agreed on' "$VERIFY"
    [ -z "$(grep 'Keep the diff from item 1 to compare later' "$VERIFY")" ]
}

@test "borg-verify: a fix re-runs Steps 1-4 inside the gate, counters carried, never re-invoking" {
    grep -q 're-run Steps 1-4 inside this gate on the updated diff, with the counters carried over' "$VERIFY"
    grep -q 'Never invoke /borg-verify again' "$VERIFY"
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

@test "borg-verify: a stuck contract-macos is a borg-collective-only --admin rule after the head check" {
    grep -q 'contract-macos' "$VERIFY"
    grep -q 'rule of noah-goodrich/borg-collective only' "$VERIFY"
    grep -q 'gate. exits 2 and .gh pr checks <PR-number> --json name,bucket,link. shows .contract-macos' "$VERIFY"
    grep -q 'more than 5 minutes' "$VERIFY"
    grep -q 'cancelled at 15 minutes with no steps run' "$VERIFY"
    grep -q '`lint`, `test`, `python`, `eval-changed`, `viz`' "$VERIFY"
    grep -q 'bats tests/cli_contract.bats' "$VERIFY"
    grep -q 'scratch worktree at that exact head' "$VERIFY"
    grep -q '`--admin` never applies to a `contract-macos` that ran and failed' "$VERIFY"
    [ "$(grep -o -e '--admin' "$VERIFY" | wc -l)" -ge 2 ]
    [ -z "$(grep -F -e '<full-sha>' "$VERIFY")" ]
    grep -q 'It runs only after the head check above has passed for the current head' "$VERIFY"
    grep -q 'Every other merge condition in item 5 still applies' "$VERIFY"
    grep -q '`--admin` stands in only for the `contract-macos` result' "$VERIFY"
    local head_line admin_line
    head_line="$(grep -n 'If the head moved, a branch' "$VERIFY" | head -1 | cut -d: -f1)"
    admin_line="$(grep -n 'contract-macos. is a rule of noah' "$VERIFY" | head -1 | cut -d: -f1)"
    [ "$head_line" -lt "$admin_line" ]
}

@test "borg-verify: every --admin merge line carries both --squash and --match-head-commit <verified-sha>" {
    local lines
    lines="$(grep -o 'gh pr merge [^`]*--admin[^`]*' "$VERIFY")"
    [ -n "$lines" ]
    while IFS= read -r l; do
        echo "$l" | grep -q -e '--squash'
        echo "$l" | grep -q -e '--match-head-commit <verified-sha>'
    done <<< "$lines"
}

@test "borg-verify: an unreadable CI state escalates by name and exit 3 re-runs once by link run id" {
    grep -q 'gh pr checks <PR-number> --json name,bucket,link' "$VERIFY"
    grep -q 'Exit 3 gets one re-run of that job' "$VERIFY"
    grep -q 'a second exit 3 counts as exit 1' "$VERIFY"
    grep -q 'borg-verify: CI state unreadable or still pending at <sha> on <branch>' "$VERIFY"
}

@test "borg-verify: the skill hard-codes no borg-collective setting outside its named rule" {
    local generic
    generic="$(grep -v 'noah-goodrich/borg-collective only' "$VERIFY" | grep -v 'contract-macos')"
    [ -z "$(echo "$generic" | grep 'main requires up-to-date')" ]
    [ -z "$(echo "$generic" | grep "this repository's method")" ]
    grep -q 'squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed' "$VERIFY"
    grep -q 'every required check passes' "$VERIFY"
}

@test "borg-verify: a degrade-case reviewer FAIL blocks, and no text calls the degrade advisory" {
    [ -z "$(grep 'advisory, cannot FAIL' "$VERIFY")" ]
    grep -q 'The reviewer verdict still gates: a FAIL blocks like any other' "$VERIFY"
    grep -q 'its reviewer FAIL blocks (bugs block merge)' "$VERIFY"
    grep -q 'PASS_WITH_NITS (a degrade case included)' "$VERIFY"
}

@test "borg-verify: a refused merge re-reads the head, updates a BEHIND branch by merge, never uses --admin" {
    grep -q '\*\*A refused merge\*\*' "$VERIFY"
    grep -q 'headRefOid,mergeStateStatus' "$VERIFY"
    grep -q 'gh pr update-branch <PR-number>. (a merge, not a rebase)' "$VERIFY"
    grep -q 'count it toward the 2-head-move limit' "$VERIFY"
    grep -q 'Any other refusal escalates to the user with gh.s message' "$VERIFY"
    grep -q 'Never retry with `--admin` for this' "$VERIFY"
}

@test "borg-verify: the counters live in PR comments so a later session carries them" {
    grep -q 'borg-verify: /code-review round <N>/3, head moves <M>/2 at <sha>' "$VERIFY"
    grep -q '\*\*Carried counters\*\*' "$VERIFY"
    grep -q 'gh pr view <PR-number> --json comments' "$VERIFY"
    grep -q 'Rounds: <N of 3 /code-review rounds>, head moves: <M of 2>' "$VERIFY"
    grep -q 'Skip: <none | docs-only | single-line>' "$VERIFY"
    grep -q "NOT RUN, awaiting the user's go" "$VERIFY"
    [ "$(grep -c 'post `gh pr comment <PR-number> --body "borg-verify: /code-review round' "$VERIFY")" -ge 1 ]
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
