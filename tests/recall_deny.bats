#!/usr/bin/env bats
# Past-session recall R2c, Tier 1 (AC 8): hooks/borg-recall-deny.sh denies a main session's manual read of past
# transcripts (exit 2, the exact `borg recall` commands on stderr), passes subagents and borg/drone commands, logs a
# `deny` event, and honors BORG_RECALL_DENY=0 only from its own process environment. The decision table is pinned in
# borg_core/recall/test_deny.py; these cases pin the wrapper, the processes, and the HOOKS_JSON registration.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-recall-deny.sh"
BUILD_PLUGIN="${BATS_TEST_DIRNAME}/../scripts/build-plugin.sh"
JSONL='$HOME/.claude/projects/-x/abc.jsonl'

setup() {
    setup_temp_dirs
    unset BORG_ROOT BORG_RECALL_DENY BORG_RECALL_ORIGIN CLAUDE_CONFIG_DIR CLAUDE_CODE_ENTRYPOINT
    USAGE="$XDG_STATE_HOME/borg/recall/usage.jsonl"
    MISSES="$XDG_STATE_HOME/borg/recall-eval/misses.jsonl"
}

# _bash <command> [agent_type]: a Bash PreToolUse payload (agent_type absent when omitted)
_bash() {
    jq -nc --arg c "$1" --arg at "${2:-}" \
        '{tool_name:"Bash", session_id:"sess-1", cwd:"/work", transcript_path:"/t/sess-1.jsonl", tool_input:{command:$c}}
         + (if $at == "" then {} else {agent_type:$at} end)'
}

# _run <json>: status and stderr+stdout in $output
_run() {
    run bash -c "printf '%s' \"\$1\" | bash '$HOOK' 2>&1" _ "$1"
}

@test "deny: a main-session grep over transcript JSONL exits 2 naming both borg recall commands" {
    _run "$(_bash "grep -r cairn $JSONL")"
    [ "$status" -eq 2 ]
    [[ "$output" == *'borg recall "<terms>"'* ]] || false
    [[ "$output" == *'borg recall show <pointer>'* ]]
}

@test "deny: Read, Grep and Glob on the transcript JSONL and the archive dir exit 2" {
    _run "$(jq -nc '{tool_name:"Read", tool_input:{file_path:"/Users/me/.claude/projects/-x/s.jsonl"}}')"
    [ "$status" -eq 2 ]
    _run "$(jq -nc '{tool_name:"Grep", tool_input:{pattern:"x", path:"/Users/me/.claude/projects"}}')"
    [ "$status" -eq 2 ]
    _run "$(jq -nc '{tool_name:"Glob", tool_input:{pattern:"/Users/me/.claude/projects/**/*.jsonl"}}')"
    [ "$status" -eq 2 ]
    _run "$(jq -nc '{tool_name:"Read", tool_input:{file_path:"/Users/me/.local/state/borg/transcripts/-x/s.jsonl@1"}}')"
    [ "$status" -eq 2 ]
}

@test "deny: logs a deny event without the command and a misses row with it" {
    _run "$(_bash "grep SECRET-TERM $JSONL")"
    [ "$status" -eq 2 ]
    [ "$(jq -r '.ev' "$USAGE")" = "deny" ]
    [ "$(jq -r '.session_id' "$USAGE")" = "sess-1" ]
    [ "$(jq -r '.origin' "$USAGE")" = "organic" ]
    run grep -q SECRET-TERM "$USAGE"
    [ "$status" -eq 1 ]
    [ "$(jq -r '.kind' "$MISSES")" = "deny" ]
    grep -q SECRET-TERM "$MISSES"
}

@test "pass: any payload carrying an agent_type, and nothing is logged" {
    _run "$(_bash "grep -r cairn $JSONL" "borg-collective:borg-nanoprobe")"
    [ "$status" -eq 0 ]
    _run "$(_bash "grep -r cairn $JSONL" "Explore")"
    [ "$status" -eq 0 ]
    [ ! -e "$USAGE" ]
}

@test "pass: a command whose first word is borg or drone, even naming the path" {
    _run "$(_bash "borg recall purge --dry-run $JSONL")"
    [ "$status" -eq 0 ]
    _run "$(_bash "drone exec x -- grep a $JSONL")"
    [ "$status" -eq 0 ]
    [ ! -e "$USAGE" ]
}

@test "pass: payloads that name no transcript, and project memory files" {
    _run "$(_bash "grep -r foo src/")"
    [ "$status" -eq 0 ]
    _run "$(jq -nc '{tool_name:"Read", tool_input:{file_path:"/Users/me/.claude/projects/-x/memory/MEMORY.md"}}')"
    [ "$status" -eq 0 ]
}

@test "pass: a session's own tool-results spill files are not transcripts (retro 898eadd1)" {
    local d=/Users/me/.claude/projects/-x/faa1416f/tool-results/bzjzci8su.txt
    _run "$(_bash "tail -15 $d")"
    [ "$status" -eq 0 ]
    _run "$(jq -nc --arg p "$d" '{tool_name:"Grep", tool_input:{pattern:"x", path:$p}}')"
    [ "$status" -eq 0 ]
    _run "$(_bash "cat /Users/me/.claude/projects/-x/faa1416f.jsonl")"
    [ "$status" -eq 2 ]
}

@test "pass: a string search for the projects dir, and a path in another pipeline segment, are not reads (#668)" {
    _run "$(_bash 'grep -rn ".claude/projects" borg_core hooks')"
    [ "$status" -eq 0 ]
    _run "$(_bash "grep -rn '.claude/projects' /Users/someone/dev/repo/hooks")"
    [ "$status" -eq 0 ]
    _run "$(_bash 'ls /Users/someone/.claude/projects/-x/ | head')"
    [ "$status" -eq 0 ]
    [ ! -e "$USAGE" ]
}

@test "deny: a reader and a transcript path in one segment, projects dir and archive dir (#668)" {
    _run "$(_bash 'grep -r foo /Users/someone/.claude/projects/')"
    [ "$status" -eq 2 ]
    _run "$(_bash 'cat /Users/someone/.claude/projects/-x/abc.jsonl')"
    [ "$status" -eq 2 ]
    _run "$(_bash 'rg foo /Users/someone/.claude/projects/-x | head')"
    [ "$status" -eq 2 ]
    _run "$(_bash 'grep -r foo /Users/someone/.local/state/borg/transcripts/')"
    [ "$status" -eq 2 ]
    _run "$(_bash 'cat /Users/someone/.local/state/borg/transcripts/-x/abc.jsonl@1')"
    [ "$status" -eq 2 ]
}

# _shim_python: a python3 shim first on PATH that leaves a marker file when started, then runs the real one
_shim_python() {
    SHIM_DIR="$BATS_TEST_TMPDIR/shim"
    MARKER="$BATS_TEST_TMPDIR/python-started"
    mkdir -p "$SHIM_DIR"
    printf '#!/bin/sh\ntouch "%s"\nexec %s "$@"\n' "$MARKER" "$(command -v python3)" > "$SHIM_DIR/python3"
    chmod +x "$SHIM_DIR/python3"
}

@test "fast path: a benign payload with transcript_path and cwd under projects never starts python (#668)" {
    _shim_python
    payload='{"session_id":"s","transcript_path":"/Users/x/.claude/projects/-a/s.jsonl","cwd":"/Users/x/.claude/projects/-a","tool_name":"Bash","tool_input":{"command":"ls"}}'
    run bash -c "printf '%s' \"\$1\" | PATH='$SHIM_DIR':\$PATH bash '$HOOK' 2>&1" _ "$payload"
    [ "$status" -eq 0 ]
    [ ! -e "$MARKER" ]
}

@test "fast path: a tool_input naming the projects dir reaches python (#668)" {
    _shim_python
    payload='{"session_id":"s","transcript_path":"/t/s.jsonl","cwd":"/work","tool_name":"Bash","tool_input":{"command":"ls /Users/x/.claude/projects"}}'
    run bash -c "printf '%s' \"\$1\" | PATH='$SHIM_DIR':\$PATH bash '$HOOK' 2>&1" _ "$payload"
    [ "$status" -eq 0 ]
    [ -e "$MARKER" ]
}

@test "override: BORG_RECALL_DENY=0 in the hook's own environment allows and logs deny with override true" {
    run bash -c "printf '%s' \"\$1\" | BORG_RECALL_DENY=0 bash '$HOOK' 2>&1" _ "$(_bash "grep -r cairn $JSONL")"
    [ "$status" -eq 0 ]
    [ "$(jq -r '.ev' "$USAGE")" = "deny" ]
    [ "$(jq -r '.override' "$USAGE")" = "true" ]
    [ "$(jq -r '.kind' "$MISSES")" = "override" ]
}

@test "override: a BORG_RECALL_DENY=0 prefix in the command text does not bypass the block" {
    _run "$(_bash "BORG_RECALL_DENY=0 grep -r cairn $JSONL")"
    [ "$status" -eq 2 ]
    _run "$(_bash "export BORG_RECALL_DENY=0; grep -r cairn $JSONL")"
    [ "$status" -eq 2 ]
    _run "$(_bash "env BORG_RECALL_DENY=0 cat $JSONL")"
    [ "$status" -eq 2 ]
    [ "$(jq -s 'map(has("override")) | any' "$USAGE")" = "false" ]
}

@test "fail-open: garbage on stdin and an empty payload exit 0" {
    _run 'not json but mentions projects'
    [ "$status" -eq 0 ]
    _run ''
    [ "$status" -eq 0 ]
}

@test "build: HOOKS_JSON registers the hook for Bash|Grep|Glob|Read and the built hooks.json loads" {
    local out="$BATS_TEST_TMPDIR/plugin"
    mkdir -p "$out"
    PLUGIN_DIR_OVERRIDE="$out" bash "$BUILD_PLUGIN" >"$BATS_TEST_TMPDIR/build.log" 2>&1
    [ -x "$out/hooks/borg-recall-deny.sh" ]
    run grep -c 'command -v borg >/dev/null' "$out/hooks/borg-recall-deny.sh"
    [ "$output" = "0" ]
    run jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | endswith("borg-recall-deny.sh")) | .matcher' \
        "$out/hooks/hooks.json"
    [ "$status" -eq 0 ]
    [ "$output" = "Bash|Grep|Glob|Read" ]
}
