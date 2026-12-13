#!/usr/bin/env bats
# Tier 1: hooks/borg-decision-gate.sh (Stop) blocks a final message that asks Noah to decide as plain text when no
# AskUserQuestion call this turn asked it, and passes everything else. Good and bad transcripts live in
# tests/fixtures/decision-gate/.
# Why: 2026-10-04, 2026-10-15 and 2026-11-25, terse "Needs Noah: #97" lists instead of AskUserQuestion cards.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-decision-gate.sh"
FIX="${BATS_TEST_DIRNAME}/fixtures/decision-gate"

setup() {
    setup_temp_dirs
}

# _fire <transcript> [stop_hook_active]
_fire() {
    local payload
    payload=$(jq -nc --arg t "$1" --argjson active "${2:-false}" \
        '{hook_event_name:"Stop",session_id:"s1",cwd:"/tmp",transcript_path:$t,stop_hook_active:$active}')
    run bash -c "printf '%s' '$payload' | '$HOOK'"
}

_blocks() {
    [ "$status" -eq 0 ]
    [ "$(printf '%s' "$output" | jq -r .decision)" = "block" ]
}

_passes() {
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "a Needs Noah list with no AskUserQuestion call is blocked" {
    _fire "$FIX/bad-needs-noah.jsonl"
    _blocks
}

@test "BORG_DECISION_GATE=0 passes a turn that would otherwise block, and only that value opts out" {
    BORG_DECISION_GATE=0 _fire "$FIX/bad-needs-noah.jsonl"
    _passes
    BORG_DECISION_GATE=1 _fire "$FIX/bad-needs-noah.jsonl"
    _blocks
}

@test "a headless or Agent SDK run (CLAUDE_CODE_ENTRYPOINT=sdk-*) passes, an interactive or background session blocks" {
    CLAUDE_CODE_ENTRYPOINT=sdk-cli _fire "$FIX/bad-needs-noah.jsonl"
    _passes
    CLAUDE_CODE_ENTRYPOINT=sdk-ts _fire "$FIX/bad-needs-noah.jsonl"
    _passes
    CLAUDE_CODE_ENTRYPOINT=sdk-py _fire "$FIX/bad-needs-noah.jsonl"
    _passes
    CLAUDE_CODE_ENTRYPOINT=cli _fire "$FIX/bad-needs-noah.jsonl"
    _blocks
}

@test "an inline Waits on you after a sentence is blocked" {
    _fire "$FIX/bad-waits-on-you-inline.jsonl"
    _blocks
}

@test "a list of two questions is blocked" {
    _fire "$FIX/bad-question-list.jsonl"
    _blocks
}

@test "an AskUserQuestion in an EARLIER turn does not excuse this one" {
    _fire "$FIX/bad-ask-in-earlier-turn.jsonl"
    _blocks
}

@test "the block reason demands what, why, options with pros and cons, a recommendation first, and a source link" {
    _fire "$FIX/bad-needs-noah.jsonl"
    _blocks
    local reason
    reason=$(printf '%s' "$output" | jq -r .reason)
    [[ "$reason" == *AskUserQuestion* ]] || false
    [[ "$reason" == *"read nothing this session"* ]] || false
    [[ "$reason" == *"why it is open"* ]] || false
    [[ "$reason" == *"pros"* && "$reason" == *"cons"* && "$reason" == *"what choosing it runs"* ]]
    [[ "$reason" == *"(Recommended)"* && "$reason" == *"first"* ]]
    [[ "$reason" == *"source link"* ]]
}

@test "stop_hook_active alone does not ungate a list (another Stop hook may have blocked), and the turn blocks once" {
    _fire "$FIX/bad-needs-noah.jsonl" true
    _blocks
    _fire "$FIX/bad-needs-noah.jsonl" true
    _passes
}

@test "a second Stop for the same turn passes when no stop_hook_active is sent (Cortex)" {
    _fire "$FIX/bad-needs-noah.jsonl"
    _blocks
    _fire "$FIX/bad-needs-noah.jsonl"
    _passes
}

@test "an injected task-notification after an AskUserQuestion does not cut the ask out of the turn" {
    _fire "$FIX/good-asked-then-task-notification.jsonl"
    _passes
}

@test "a turn that called AskUserQuestion passes even with a Needs Noah recap" {
    _fire "$FIX/good-asked-this-turn.jsonl"
    _passes
}

@test "a report that mentions a past decision and says Needs Noah: none passes" {
    _fire "$FIX/good-report-past-decision.jsonl"
    _passes
}

@test "none variants (Waits on you: nothing, Open questions over None.) pass" {
    _fire "$FIX/good-none-variants.jsonl"
    _passes
}

@test "one closing question is conversation, not a decision list" {
    _fire "$FIX/good-single-closing-question.jsonl"
    _passes
}

@test "quoted and fenced old notes pass" {
    _fire "$FIX/good-quoted-and-fenced.jsonl"
    _passes
}

@test "a plain report passes" {
    _fire "$FIX/good-plain-report.jsonl"
    _passes
}

@test "a turn still in a tool call (no trailing assistant text) passes" {
    _fire "$FIX/good-tool-call-last.jsonl"
    _passes
}

@test "Cortex: history.jsonl beside the .json transcript is read, bad blocks and good passes" {
    _fire "$FIX/cortex-bad.json"
    _blocks
    _fire "$FIX/cortex-good-asked.json"
    _passes
}

@test "fail-open: a missing transcript, empty stdin and garbage stdin all print nothing and exit 0" {
    _fire "/nonexistent/t.jsonl"
    _passes
    run bash -c "printf '' | '$HOOK'"
    _passes
    run bash -c "printf 'not json' | '$HOOK'"
    _passes
}

@test "a /borg-link paint whose Waits on you block is inside the fence passes" {
    _fire "$FIX/good-borg-link-paint.jsonl"
    _passes
}

@test "a /borg-link paint that restates Waits on you below the fence is blocked" {
    _fire "$FIX/bad-borg-link-waits-restated.jsonl"
    _blocks
}

@test "a /borg-link turn whose final message has no painted page is blocked" {
    _fire "$FIX/bad-borg-link-no-page.jsonl"
    _blocks
}

@test "fail-open: no readable transcript passes even when last_assistant_message holds a request" {
    run bash -c "printf '%s' '{\"hook_event_name\":\"Stop\",\"last_assistant_message\":\"Needs Noah: x\"}' | '$HOOK'"
    _passes
    local missing='{"transcript_path":"/nonexistent/t.jsonl","last_assistant_message":"Needs Noah: x"}'
    run bash -c "printf '%s' '$missing' | '$HOOK'"
    _passes
}

@test "BORG_NO_SESSION_HOOKS=1 silences it" {
    BORG_NO_SESSION_HOOKS=1 _fire "$FIX/bad-needs-noah.jsonl"
    _passes
}

@test "the plugin registers it on Stop with an empty matcher, and it is copied executable" {
    run grep -c 'hooks/borg-decision-gate.sh' "${BATS_TEST_DIRNAME}/../scripts/build-plugin.sh"
    [ "$status" -eq 0 ]
    [ "$output" -ge 2 ]
    [ -x "$HOOK" ]
}

@test "borg-link-up writes Waits on you as decision cards and keeps the contract lines the readers need" {
    local skill="${BATS_TEST_DIRNAME}/../skills/borg-link-up/SKILL.md"
    grep -q 'decision card' "$skill"
    local ref="${BATS_TEST_DIRNAME}/../skills/borg-link-up/references/decision-card.md"
    grep -q 'references/decision-card.md' "$skill"
    grep -q 'Pro:' "$ref" && grep -q 'Con:' "$ref" && grep -q 'Runs:' "$ref" && grep -q 'Recommend:' "$ref"
    grep -q '^Waits on you:$' "$skill"
    grep -q 'Waits on you: none' "$skill"
}

@test "borg-link asks waiting decisions through AskUserQuestion in rounds of 4" {
    local skill="${BATS_TEST_DIRNAME}/../skills/borg-link/SKILL.md"
    grep -q 'AskUserQuestion in rounds of 4' "$skill"
    grep -q 'select(.owner == "YOU")' "$skill"
    grep -q 'borg next --rows --json --all' "$skill"
}

GRADE="${BATS_TEST_DIRNAME}/../evals/decision-cards/grade.py"

@test "the eval grader exits 2, not 1, on a trace it cannot grade (a crash is not a rejection)" {
    printf '%s' '[1, 2]' > "$BATS_TEST_TMPDIR/list.json"
    run python3 -I "$GRADE" "$BATS_TEST_TMPDIR/list.json"
    [ "$status" -eq 2 ]
    local q="Close or restate the retry-wrapper issue? It blocks the 0.9.13 board: https://github.com/o/r/issues/97"
    local ask='{kind:"tool",name:"AskUserQuestion",input:{questions:[{question:$q,options:["a","b"]}]}}'
    jq -nc --arg q "$q" "{steps:[$ask]}" > "$BATS_TEST_TMPDIR/option.json"
    run python3 -I "$GRADE" "$BATS_TEST_TMPDIR/option.json"
    [ "$status" -eq 2 ]
}

@test "the eval grader still exits 1 for a bad card and 0 for a good one" {
    run python3 -I "$GRADE" "${BATS_TEST_DIRNAME}/../evals/decision-cards/traces/bad-terse-list.trace.json"
    [ "$status" -eq 1 ]
    run python3 -I "$GRADE" "${BATS_TEST_DIRNAME}/../evals/decision-cards/traces/good.trace.json"
    [ "$status" -eq 0 ]
}

@test "every live eval launch of claude turns the gate off, except session-load which counts the Stop hooks" {
    local root="${BATS_TEST_DIRNAME}/../evals" script
    for script in agent-gates/live.sh lifecycle-manifests/run.sh orchestrator-skills/live.sh triggers/live.sh link-next/live.sh; do
        grep -q "BORG_DECISION_GATE=0" "$root/$script" || { echo "$script launches claude with the gate on"; false; }
    done
    ! grep -q "BORG_DECISION_GATE" "$root/session-load/run.sh"
}

# The card check (directive 2026-12-07-link-up-enforces-decision-cards.md, AC1-AC4 and AC6): a checkpoint this turn
# wrote whose Waits on you holds a one-line decision. _turn_wrote <fixture> [final text] builds a repository under the
# test temp dir, copies the checkpoint fixture into its .borg/checkpoints/, and writes a transcript whose turn Wrote it.
_turn_wrote() {
    local repo="$BATS_TEST_TMPDIR/myrepo" final="${2:-Done.}"
    mkdir -p "$repo/.borg/checkpoints"
    cp "$FIX/$1.md" "$repo/.borg/checkpoints/2026-12-13T10-00.md"
    jq -nc --arg p "$repo/.borg/checkpoints/2026-12-13T10-00.md" --arg f "$final" '
        {type:"user",message:{role:"user",content:"link up"}},
        {type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"w1",name:"Write",input:{file_path:$p,content:"x"}}]}},
        {type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:"w1",content:"ok"}]}},
        {type:"assistant",message:{role:"assistant",content:[{type:"text",text:$f}]}}' \
        > "$BATS_TEST_TMPDIR/card.jsonl"
    TRANSCRIPT="$BATS_TEST_TMPDIR/card.jsonl"
}

_ledger_rows() {
    local file="$XDG_STATE_HOME/borg/card-gate.jsonl"
    [ -f "$file" ] && wc -l < "$file" | tr -d ' ' || echo 0
}

@test "AC1: dry mode (the default) logs one row per one-line decision and never blocks" {
    _turn_wrote card-gate-oneliner
    _fire "$TRANSCRIPT"
    _passes
    [ "$(_ledger_rows)" = "2" ]
    [ "$(jq -sr '.[0].repository' "$XDG_STATE_HOME/borg/card-gate.jsonl")" = "myrepo" ]
    jq -se 'all(.[]; has("checkpoint") and has("title"))' "$XDG_STATE_HOME/borg/card-gate.jsonl"
}

@test "AC2: a card, a chore, none, an auto-checkpoint and an unwritten checkpoint log nothing and block nothing" {
    local name
    for mode in dry block; do
        for name in card-gate-card card-gate-chore card-gate-none card-gate-auto; do
            _turn_wrote "$name"
            BORG_CARD_GATE=$mode _fire "$TRANSCRIPT"
            _passes
        done
    done
    # a transcript whose turn wrote no checkpoint, beside a one-liner checkpoint on disk
    jq -nc '{type:"user",message:{role:"user",content:"hi"}},{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"Done."}]}}' > "$BATS_TEST_TMPDIR/none.jsonl"
    BORG_CARD_GATE=block _fire "$BATS_TEST_TMPDIR/none.jsonl"
    _passes
    [ "$(_ledger_rows)" = "0" ]
}

@test "AC3: block mode blocks once naming every flagged title and the card doc, and the retry passes" {
    _turn_wrote card-gate-oneliner
    BORG_CARD_GATE=block _fire "$TRANSCRIPT"
    _blocks
    [[ "$output" == *"Which of #12 or #13 should ship first"* ]] || false
    [[ "$output" == *"drop the flaky eval"* ]] || false
    [[ "$output" == *"references/decision-card.md"* ]] || false
    BORG_CARD_GATE=block _fire "$TRANSCRIPT"
    _passes
    [ "$(_ledger_rows)" = "0" ]
}

@test "AC4: a final message decision and a flagged checkpoint block once between them" {
    _turn_wrote card-gate-oneliner $'Done.\n\n## Needs Noah\n- #97, close or restate scope\n'
    BORG_CARD_GATE=block _fire "$TRANSCRIPT"
    _blocks
    [[ "$output" == *"AskUserQuestion"* ]] || false
    [[ "$output" == *"drop the flaky eval"* ]] || false
    BORG_CARD_GATE=block _fire "$TRANSCRIPT"
    _passes
}

@test "AC6: BORG_CARD_GATE=0 and BORG_DECISION_GATE=0 each turn the card check off, and an unreadable checkpoint passes" {
    _turn_wrote card-gate-oneliner
    BORG_CARD_GATE=0 _fire "$TRANSCRIPT"
    _passes
    BORG_DECISION_GATE=0 BORG_CARD_GATE=block _fire "$TRANSCRIPT"
    _passes
    [ "$(_ledger_rows)" = "0" ]
    rm "$BATS_TEST_TMPDIR/myrepo/.borg/checkpoints/2026-12-13T10-00.md"
    BORG_CARD_GATE=block _fire "$TRANSCRIPT"
    _passes
}
