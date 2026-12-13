#!/usr/bin/env bats
# Tests for borg-nanoprobe-log.sh — evidence gate scoring and agents.jsonl logging.

load test_helper/setup

BORG_NANOPROBE_LOG="${BATS_TEST_DIRNAME}/../hooks/borg-nanoprobe-log.sh"

_probe_input() {
    local msg="${1:-}"
    local agent_id="${2:-agent-abc123}"
    local cwd="${3:-${BATS_TEST_TMPDIR}}"
    printf '{"agent_id":"%s","agent_type":"borg-nanoprobe","agent_transcript_path":"","last_assistant_message":"%s","cwd":"%s"}' \
        "$agent_id" "$msg" "$cwd"
}

setup() {
    setup_temp_dirs
    export LOG_FILE="$XDG_STATE_HOME/borg/agents.jsonl"
}

# ─── basic logging ────────────────────────────────────────────────────────────

@test "nanoprobe log exits 0 on empty input" {
    run bash "$BORG_NANOPROBE_LOG" <<< ""
    [ "$status" -eq 0 ]
}

@test "nanoprobe log exits 0 with valid input" {
    run bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input "Work done.")"
    [ "$status" -eq 0 ]
}

@test "nanoprobe log appends one line to agents.jsonl" {
    bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input "Some work done.")"

    line_count=$(wc -l < "$LOG_FILE" | tr -d ' ')
    [ "$line_count" -eq 1 ]
}

@test "nanoprobe log record contains required fields" {
    bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input "Work done." "probe-xyz")"

    id=$(jq -r '.id' "$LOG_FILE")
    status=$(jq -r '.status' "$LOG_FILE")
    [ "$id" = "probe-xyz" ]
    [ "$status" = "completed" ]
}

# ─── evidence gate: score 0 (no file references) ─────────────────────────────

@test "evidence_found false when last_assistant_message has no file references" {
    bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input "I completed the task successfully.")"

    found=$(jq -r '.evidence_found' "$LOG_FILE")
    score=$(jq -r '.evidence_score' "$LOG_FILE")
    [ "$found" = "false" ]
    [ "$score" -eq 0 ]
}


# ─── evidence gate: score 1 (bare filename) ───────────────────────────────────

@test "evidence_found true when message mentions a filename with extension" {
    bash "$BORG_NANOPROBE_LOG" \
        <<< "$(_probe_input "I modified borg-hooks.sh to add the helper.")"

    found=$(jq -r '.evidence_found' "$LOG_FILE")
    score=$(jq -r '.evidence_score' "$LOG_FILE")
    [ "$found" = "true" ]
    [ "$score" -ge 1 ]
}

# ─── evidence gate: score 2 (path:line citation) ─────────────────────────────

@test "evidence_score 2 when message contains path:line citation" {
    bash "$BORG_NANOPROBE_LOG" \
        <<< "$(_probe_input "Fixed the bug at lib/borg-hooks.sh:42 — changed the condition.")"

    found=$(jq -r '.evidence_found' "$LOG_FILE")
    score=$(jq -r '.evidence_score' "$LOG_FILE")
    [ "$found" = "true" ]
    [ "$score" -ge 2 ]
}

@test "no stderr warning when evidence is found" {
    run bash "$BORG_NANOPROBE_LOG" \
        <<< "$(_probe_input "Updated hooks/borg-link-up.sh:78 to parse transcript_path.")"
    [ "$status" -eq 0 ]
    ! echo "$output" | grep -q "EVIDENCE WARNING"
}

# ─── evidence gate: score 3 (path:line + git diff) ───────────────────────────

@test "evidence_score 3 when path:line citation and git repo has unstaged changes" {
    local proj_dir="${BATS_TEST_TMPDIR}/proj-with-diff"
    mkdir -p "$proj_dir"
    git -C "$proj_dir" init -q
    git -C "$proj_dir" config user.email "test@test.com"
    git -C "$proj_dir" config user.name "Test"
    echo "original" > "$proj_dir/file.sh"
    git -C "$proj_dir" add file.sh
    git -C "$proj_dir" commit -q -m "initial"
    echo "modified" > "$proj_dir/file.sh"

    bash "$BORG_NANOPROBE_LOG" \
        <<< "$(_probe_input "Fixed lib/hooks.sh:10 in the repo." "agent-git" "$proj_dir")"

    score=$(jq -r '.evidence_score' "$LOG_FILE")
    [ "$score" -eq 3 ]
}

# ─── multiple runs accumulate ─────────────────────────────────────────────────

@test "multiple nanoprobe runs append multiple lines" {
    bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input "Run 1." "probe-1")"
    bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input "lib/foo.sh:10" "probe-2")"
    bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input "Run 3." "probe-3")"

    line_count=$(wc -l < "$LOG_FILE" | tr -d ' ')
    [ "$line_count" -eq 3 ]
}

# ─── warnings reach the user: systemMessage JSON on stdout ───────────────────
# A SubagentStop hook that exits 0 has stderr sent to the debug log only (Claude Code hooks
# reference, "Exit code 0"), so these warnings used to be invisible. The channel is ONE JSON object
# on stdout. Directive: docs/plans/assimilated/2026-10-04-stop-hook-warnings-are-invisible.md

# A non-final `[[ ]]` does not fail a test on bash 3.2 (macOS), so assert through functions.
_has() { [[ "$1" == *"$2"* ]] || { echo "missing: $2"; return 1; }; }
_lacks() { [[ "$1" != *"$2"* ]] || { echo "unexpected: $2"; return 1; }; }

_run_split() {
    HOOK_OUT=$(bash "$BORG_NANOPROBE_LOG" <<< "$1" 2>"${BATS_TEST_TMPDIR}/hook.err")
    HOOK_RC=$?
}

# A writer-type payload whose transcript holds one successful Read and no write: the zero-write condition.
_read_only_input() {
    local tx="${BATS_TEST_TMPDIR}/ro.jsonl"
    jq -nc '{type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"tu1",name:"Read",input:{file_path:"a.txt"}}]}}' > "$tx"
    jq -nc --arg m "$1" --arg i "$2" --arg p "$tx" \
        '{agent_id:$i,agent_type:"borg-nanoprobe",agent_transcript_path:$p,last_assistant_message:$m,cwd:"/parent"}'
}

@test "nanoprobe warnings: missing evidence arrives as systemMessage JSON on stdout, stderr empty" {
    _run_split "$(_probe_input "I completed the task successfully." "agent-noev1234")"
    [ "$HOOK_RC" -eq 0 ]
    printf '%s' "$HOOK_OUT" | jq -e . >/dev/null
    [ "$(printf '%s' "$HOOK_OUT" | jq -r 'keys | join(",")')" = "systemMessage" ]
    _has "$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)" "NANOPROBE EVIDENCE WARNING: agent-no"
    [ ! -s "${BATS_TEST_TMPDIR}/hook.err" ]
}

@test "nanoprobe warnings: zero-write arrives as systemMessage, plain text" {
    _run_split "$(_read_only_input "Edited lib/foo.sh:10 nothing landed." "agent-zero1234")"
    [ "$HOOK_RC" -eq 0 ]
    local msg
    msg=$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)
    _has "$msg" "NANOPROBE ZERO-WRITE: agent-ze"
    _lacks "$msg" "EVIDENCE WARNING"
    [ ! -s "${BATS_TEST_TMPDIR}/hook.err" ]
}

@test "nanoprobe warnings: both conditions yield ONE object carrying both, with no ANSI" {
    _run_split "$(_read_only_input "All done." "agent-both1234")"
    [ "$HOOK_RC" -eq 0 ]
    [ "$(printf '%s' "$HOOK_OUT" | jq -s length)" -eq 1 ]
    local msg esc
    msg=$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)
    _has "$msg" "EVIDENCE WARNING"
    _has "$msg" "ZERO-WRITE"
    esc=$'\033'
    _lacks "$HOOK_OUT" "$esc"
    _lacks "$msg" "$esc"
    [ ! -s "${BATS_TEST_TMPDIR}/hook.err" ]
}

@test "nanoprobe warnings: evidence present and no git means empty stdout, exit 0, log still written" {
    _run_split "$(_probe_input "Updated hooks/borg-link-up.sh:78 to parse transcript_path.")"
    [ "$HOOK_RC" -eq 0 ]
    [ -z "$HOOK_OUT" ]
    [ ! -s "${BATS_TEST_TMPDIR}/hook.err" ]
    [ "$(wc -l < "$LOG_FILE" | tr -d ' ')" -eq 1 ]
}

@test "nanoprobe warnings: warning case still writes the JSONL record" {
    _run_split "$(_probe_input "All done." "agent-log12345")"
    [ "$(jq -r .id "$LOG_FILE")" = "agent-log12345" ]
    [ "$(jq -r .evidence_found "$LOG_FILE")" = "false" ]
}

# ─── model + effort recorded at stop time (survives transcript pruning) ──────

_probe_input_tpath() {
    printf '{"agent_id":"agent-me1","agent_type":"borg-nanoprobe","agent_transcript_path":"%s","last_assistant_message":"done","cwd":"%s"}' \
        "$1" "${BATS_TEST_TMPDIR}"
}

@test "nanoprobe log records model and effort from the transcript's first assistant entry" {
    run bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input_tpath "${BATS_TEST_DIRNAME}/fixtures/nanoprobes/with-effort.jsonl")"
    [ "$status" -eq 0 ]
    [ "$(jq -r .model "$LOG_FILE")" = "claude-sonnet-5-5" ]
    [ "$(jq -r .effort "$LOG_FILE")" = "high" ]
}

@test "nanoprobe log with a missing transcript still writes the row, with null model and effort" {
    run bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input_tpath "/nonexistent/x.jsonl")"
    [ "$status" -eq 0 ]
    [ "$(jq -s 'length' "$LOG_FILE")" -eq 1 ]
    [ "$(jq -r 'has("model") and has("effort") and .model == null and .effort == null' "$LOG_FILE")" = "true" ]
}

@test "nanoprobe log records model and effort from a Cortex history beside the snapshot path" {
    # tests/fixtures/cortex/subagent-writer.history.jsonl sits beside the (absent) subagent-writer.json snapshot
    run bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input_tpath "${BATS_TEST_DIRNAME}/fixtures/cortex/subagent-writer.json")"
    [ "$status" -eq 0 ]
    [ "$(jq -r .model "$LOG_FILE")" = "claude-haiku-5-5" ]
    [ "$(jq -r .effort "$LOG_FILE")" = "max" ]
    [ "$(jq -r .zero_commit "$LOG_FILE")" = "false" ]
}

@test "nanoprobe log: a Cortex history whose first assistant line has no model takes the next one" {
    local snap="${BATS_TEST_TMPDIR}/s.json" hist="${BATS_TEST_TMPDIR}/s.history.jsonl"
    printf '%s\n' '{"role":"assistant","content":[{"type":"text","text":"summary"}]}' \
        '{"role":"assistant","model":"claude-sonnet-5-5","thinking_effort":"high","content":[]}' > "$hist"
    run bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input_tpath "$snap")"
    [ "$status" -eq 0 ]
    [ "$(jq -r .model "$LOG_FILE")" = "claude-sonnet-5-5" ]
    [ "$(jq -r .effort "$LOG_FILE")" = "high" ]
}

@test "nanoprobe log: a Cortex snapshot with no history still writes the row, with null model and effort" {
    printf '%s\n' '{"title":"t"}' > "${BATS_TEST_TMPDIR}/n.json"
    run bash "$BORG_NANOPROBE_LOG" <<< "$(_probe_input_tpath "${BATS_TEST_TMPDIR}/n.json")"
    [ "$status" -eq 0 ]
    [ "$(jq -s 'length' "$LOG_FILE")" -eq 1 ]
    [ "$(jq -r '.model == null and .effort == null and .zero_commit == null' "$LOG_FILE")" = "true" ]
}
