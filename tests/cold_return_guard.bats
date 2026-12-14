#!/usr/bin/env bats
# Tier 1: hooks/borg-cold-return-guard.sh (UserPromptSubmit) holds the first prompt of a cold, large session.
# Directive: docs/plans/directives/2026-12-11-session-spend-cold-return-guard.md, AC4 to AC7 and the hook side of AC8.
#
# Idle time and context size are NEVER injected: every case writes a transcript whose assistant line carries a timestamp
# (generated relative to the real clock) and a usage block, and the hook derives both from it (testing-tiers rule 5).

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-cold-return-guard.sh"
LINK_DOWN="${BATS_TEST_DIRNAME}/../hooks/borg-link-down.sh"

setup() {
    setup_temp_dirs
    TRANSCRIPT="${BATS_TEST_TMPDIR}/t.jsonl"
    REPO="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "$REPO/.borg/checkpoints" "$XDG_STATE_HOME"
    STATE="${XDG_STATE_HOME}/borg"
}

# <minutes ago> -> an ISO-8601 UTC timestamp that long before the real clock
_ago() {
    python3 -c 'import sys; from datetime import datetime, timedelta, timezone
print((datetime.now(timezone.utc) - timedelta(minutes=float(sys.argv[1]))).strftime("%Y-%m-%dT%H:%M:%S.000Z"))' "$1"
}

# <minutes ago> [cache_read] [model] -> writes TRANSCRIPT: a user line, then an assistant line with usage
_transcript() {
    local ts; ts=$(_ago "$1")
    local read="${2:-130000}" model="${3:-claude-opus-5-5}"
    {
        printf '%s\n' '{"type":"user","message":{"role":"user","content":"earlier ask"}}'
        printf '{"type":"assistant","timestamp":"%s","message":{"id":"m1","model":"%s","role":"assistant","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":10,"cache_read_input_tokens":%s,"cache_creation_input_tokens":0,"output_tokens":5}}}\n' "$ts" "$model" "$read"
    } > "$TRANSCRIPT"
}

# [prompt] [session] [extra jq object] -> a UserPromptSubmit payload
_payload() {
    local extra='{}'
    [ -n "${3:-}" ] && extra="$3"
    jq -nc --arg p "${1:-continue the work}" --arg s "${2:-sess-1}" --arg t "$TRANSCRIPT" --arg c "$REPO" \
        --argjson extra "$extra" \
        '{hook_event_name:"UserPromptSubmit",session_id:$s,transcript_path:$t,cwd:$c,permission_mode:"default",prompt:$p} + $extra'
}

_fire() { run bash -c "printf '%s' \"\$1\" | '$HOOK' 2>&1" _ "$1"; }

_checkpoint_hours_ago() {
    local name; name=$(python3 -c 'import sys; from datetime import datetime, timedelta
print((datetime.now() - timedelta(hours=float(sys.argv[1]))).strftime("%Y-%m-%d-%H%M%S"))' "$1")
    printf '## 1. Goal\nShip.\n' > "$REPO/.borg/checkpoints/${name}-abc123.md"
}

# ─── AC4: holds a cold, large session ────────────────────────────────────────

@test "guard: a session idle 61 minutes with 130K context is held, and the message names everything" {
    _transcript 61 130000
    _checkpoint_hours_ago 2
    _fire "$(_payload)"
    [ "$status" -eq 2 ]
    [[ "$output" == *"idle 61 min"* ]] || false
    [[ "$output" == *"130K tokens"* ]] || false
    [[ "$output" == *'$1.04 at list price'* ]] || false
    [[ "$output" == *"/clear restores the checkpoint just written,"* ]] || false
    [[ "$output" != *"(2 h old)"* ]] || false
    [[ "$output" == *"/borg-link"* ]] || false
    [[ "$output" == *"within 10 minutes"* ]] || false
    [ "$(find "$REPO/.borg/checkpoints" -name '*.md' | wc -l | tr -d ' ')" -eq 2 ]
}

@test "guard: with no earlier checkpoint, the hold writes one and names it" {
    _transcript 90 200000
    _fire "$(_payload)"
    [ "$status" -eq 2 ]
    [[ "$output" == *"/clear restores the checkpoint just written,"* ]] || false
    [ "$(find "$REPO/.borg/checkpoints" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
}

# ─── AC5: stays quiet when it should ─────────────────────────────────────────

@test "guard: idle 59 minutes passes" {
    _transcript 59 130000
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "guard: context under 120K passes" {
    _transcript 90 100000
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
}

@test "guard: BORG_COLD_GUARD=0 disables it" {
    _transcript 90 130000
    BORG_COLD_GUARD=0 _fire "$(_payload)"
    [ "$status" -eq 0 ]
    [ ! -e "$STATE/cold-guard.jsonl" ]
}

@test "guard: a subagent payload (agent_id) is never held" {
    _transcript 90 130000
    _fire "$(_payload 'continue' sess-1 '{"agent_id":"a1","agent_type":"borg-scout"}')"
    [ "$status" -eq 0 ]
}

@test "guard: a slash or bang prompt is never held, /clear included, even with leading space" {
    _transcript 90 130000
    local p
    for p in "/clear" "  /borg-link" "!ls"; do
        _fire "$(_payload "$p")"
        [ "$status" -eq 0 ]
    done
}

@test "guard: the last call counts, not an earlier cold one" {
    _transcript 90 130000
    local ts; ts=$(_ago 5)
    printf '{"type":"assistant","timestamp":"%s","message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":1,"cache_read_input_tokens":130000,"cache_creation_input_tokens":0}}}\n' "$ts" >> "$TRANSCRIPT"
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
}

@test "link-down pin: SessionStart with source=clear still injects the newest checkpoint" {
    mkdir -p "$BORG_DIR"
    printf '{"repositories":{"repo":{"path":"%s","status":"idle","source":"cli"}}}' "$REPO" > "$BORG_REGISTRY"
    printf '## 1. Goal\nOLD_SENTINEL\n\n## 5. Next Session\nOLD_NEXT\n' > "$REPO/.borg/checkpoints/2026-11-01-100000-aaaaaa.md"
    printf '## 1. Goal\nNEW_SENTINEL\n\n## 5. Next Session\nNEW_NEXT\n' > "$REPO/.borg/checkpoints/2026-12-01-100000-bbbbbb.md"
    run bash -c "printf '%s' '{\"session_id\":\"s1\",\"cwd\":\"$REPO\",\"source\":\"clear\",\"hook_event_name\":\"SessionStart\"}' | '$LINK_DOWN'"
    [ "$status" -eq 0 ]
    local ctx; ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"NEW_NEXT"* ]] || false
    [[ "$ctx" != *"OLD_NEXT"* ]] || false
}

# ─── AC6: a resend passes ────────────────────────────────────────────────────

@test "guard: after a hold, ANY prompt of that session within 10 minutes passes, then it is cleared" {
    _transcript 90 130000
    _fire "$(_payload 'first wording')"
    [ "$status" -eq 2 ]
    [ -f "$STATE/cold-guard/sess-1.json" ]
    _fire "$(_payload 'a completely reworded prompt')"
    [ "$status" -eq 0 ]
    [ ! -e "$STATE/cold-guard/sess-1.json" ]
}

@test "guard: the resend window is per session" {
    _transcript 90 130000
    _fire "$(_payload 'hello' sess-1)"
    [ "$status" -eq 2 ]
    _fire "$(_payload 'hello' sess-2)"
    [ "$status" -eq 2 ]
}

@test "guard: a resend after 10 minutes is held again" {
    _transcript 90 130000
    _fire "$(_payload)"
    [ "$status" -eq 2 ]
    python3 -c 'import json,sys,time
p=sys.argv[1]; d=json.load(open(p)); d["held_at"]=time.time()-11*60; json.dump(d,open(p,"w"))' "$STATE/cold-guard/sess-1.json"
    _fire "$(_payload)"
    [ "$status" -eq 2 ]
}

# ─── AC7: fails open ─────────────────────────────────────────────────────────

@test "fail-open: a missing transcript file exits 0" {
    rm -f "$TRANSCRIPT"
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
}

@test "fail-open: no transcript_path in the payload exits 0" {
    _fire '{"hook_event_name":"UserPromptSubmit","session_id":"s","prompt":"hi"}'
    [ "$status" -eq 0 ]
}

@test "fail-open: a garbled transcript exits 0" {
    printf 'not json at all\n{"half":\n\xff\xfe\n' > "$TRANSCRIPT"
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
}

@test "fail-open: an empty transcript tail exits 0" {
    : > "$TRANSCRIPT"
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
}

@test "fail-open: a garbled payload exits 0" {
    _fire 'this is not json'
    [ "$status" -eq 0 ]
}

@test "fail-open: an unpriced model exits 0 and writes nothing" {
    _transcript 90 130000 mystery-model-9
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
    [ ! -e "$STATE/cold-guard.jsonl" ]
}

@test "fail-open: an unwritable state directory exits 0 and does not hold" {
    _transcript 90 130000
    rm -rf "$XDG_STATE_HOME"
    printf 'a file, not a directory' > "$XDG_STATE_HOME"
    _fire "$(_payload)"
    [ "$status" -eq 0 ]
}

# ─── AC8 (hook side): each hold and pass appends one JSONL row ───────────────

@test "log: a hold and then a pass each append one row, derived from the transcript" {
    _transcript 90 130000
    _fire "$(_payload)"
    _fire "$(_payload 'reworded')"
    run jq -c '[.event, .session_id, .context, .model] ' "$STATE/cold-guard.jsonl"
    [ "${lines[0]}" = '["hold","sess-1",130010,"claude-opus-5-5"]' ]
    [ "${lines[1]}" = '["pass","sess-1",130010,"claude-opus-5-5"]' ]
    [ "${#lines[@]}" -eq 2 ]
    run jq -r '.idle_s' "$STATE/cold-guard.jsonl"
    [ "${lines[0]}" -ge 5400 ]
}

@test "log: rotates at the cap like the other state-root logs" {
    _transcript 90 130000
    mkdir -p "$STATE"
    head -c 2000 /dev/zero | tr '\0' 'x' > "$STATE/cold-guard.jsonl"
    BORG_LOG_CAP_BYTES=1000 _fire "$(_payload)"
    [ "$status" -eq 2 ]
    [ -s "$STATE/cold-guard.jsonl.1" ]
    [ "$(wc -l < "$STATE/cold-guard.jsonl")" -eq 1 ]
}
