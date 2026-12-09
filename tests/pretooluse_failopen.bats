#!/usr/bin/env bats
# Fail-open pins for the PreToolUse guards whose own header promises it (#586, "Time the guards").
#
# An error INSIDE a guard (garbage or empty stdin, a missing jq or python3, a missing state file, an unreadable
# directory) must allow the call: exit 0. A policy denial (the model and routing guards deny some calls by design,
# exit 2) is a different thing and is not covered here. Timing lives in docs/evidence/2026-12-03-pretooluse-guard-
# timings.md, not in CI; the only bound below is a generous 10 s so a hang cannot pass as an allow.
#
# That bound needs GNU coreutils: stock macOS ships no `timeout`. _run_guard uses `timeout`, else `gtimeout` (Homebrew
# coreutils without the gnubin path), else runs with no time limit, so the file passes on a bare Mac and only the hang
# bound is lost there. See "Test dependencies" in docs/agents/testing-tiers.md.

load test_helper/setup

HOOKS="${BATS_TEST_DIRNAME}/../hooks"

setup_file() {
    # A PATH holding every command the host has EXCEPT jq / python3, to simulate the dependency being absent.
    export NOJQ_BIN="${BATS_FILE_TMPDIR}/nojq"
    export NOPY_BIN="${BATS_FILE_TMPDIR}/nopy"
    export NOTMO_BIN="${BATS_FILE_TMPDIR}/notmo"
    mkdir -p "$NOJQ_BIN" "$NOPY_BIN" "$NOTMO_BIN"
    local d f b
    local IFS=:
    for d in $PATH; do
        [[ -d "$d" ]] || continue
        for f in "$d"/*; do
            [[ -x "$f" && ! -d "$f" ]] || continue
            b="${f##*/}"
            [[ "$b" == jq ]] || ln -sf "$f" "$NOJQ_BIN/$b" 2>/dev/null || true
            [[ "$b" == python3* || "$b" == python ]] || ln -sf "$f" "$NOPY_BIN/$b" 2>/dev/null || true
            [[ "$b" == timeout || "$b" == gtimeout ]] || ln -sf "$f" "$NOTMO_BIN/$b" 2>/dev/null || true
        done
    done
}

setup() {
    setup_temp_dirs
    export SANDBOX="${BATS_TEST_TMPDIR}/sandbox"
    mkdir -p "$SANDBOX"
}

# _run_guard <script> <stdin> [VAR=val ...]: run a hook in a scrubbed environment with the sandbox as HOME.
_run_guard() {
    local script="$1" payload="$2"
    shift 2
    local -a tmo=()
    if command -v timeout >/dev/null 2>&1; then
        tmo=(timeout 10)
    elif command -v gtimeout >/dev/null 2>&1; then
        tmo=(gtimeout 10)
    fi
    run ${tmo[@]+"${tmo[@]}"} bash -c 'printf %s "$1" | env -i HOME="$2" XDG_CONFIG_HOME="$2/c" XDG_STATE_HOME="$2/s" PATH="$PATH" "${@:4}" /bin/bash "$3" PreToolUse' \
        _ "$payload" "$SANDBOX" "${HOOKS}/${script}" "$@"
}

@test "no timeout or gtimeout on PATH: the guard still runs and allows (#601)" {
    PATH="$NOTMO_BIN"
    run command -v timeout
    [ "$status" -ne 0 ]
    run command -v gtimeout
    [ "$status" -ne 0 ]
    _run_guard borg-supabase-guard.sh '{not json'
    [ "$status" -eq 0 ]
}

BASH_PAYLOAD='{"tool_name":"Bash","tool_input":{"command":"ls"},"cwd":"/tmp"}'
AGENT_PAYLOAD='{"tool_name":"Agent","tool_input":{"subagent_type":"borg-collective:borg-scout"},"cwd":"/tmp"}'
EDIT_PAYLOAD='{"tool_name":"Edit","tool_input":{"file_path":"/tmp/x"},"cwd":"/tmp"}'

# ── Garbage and empty stdin ──────────────────────────────────────────────────

@test "supabase guard: garbage stdin allows (header: fail-open on garbage)" {
    _run_guard borg-supabase-guard.sh '{not json'
    [ "$status" -eq 0 ]
}

@test "supabase guard: non-object JSON allows" {
    _run_guard borg-supabase-guard.sh '[]'
    [ "$status" -eq 0 ]
    _run_guard borg-supabase-guard.sh '"str"'
    [ "$status" -eq 0 ]
}

@test "supabase guard: empty stdin allows" {
    _run_guard borg-supabase-guard.sh ''
    [ "$status" -eq 0 ]
}

@test "dispatch guard (armed): garbage and empty stdin allow" {
    _run_guard borg-dispatch-guard.sh '{not json' BORG_USAGE_HALT_ENABLED=1
    [ "$status" -eq 0 ]
    _run_guard borg-dispatch-guard.sh '' BORG_USAGE_HALT_ENABLED=1
    [ "$status" -eq 0 ]
}

@test "pre-commit-remind: garbage and empty stdin allow" {
    _run_guard pre-commit-remind.sh '{not json'
    [ "$status" -eq 0 ]
    _run_guard pre-commit-remind.sh ''
    [ "$status" -eq 0 ]
}

@test "plan-promote: garbage and empty stdin allow" {
    _run_guard borg-plan-promote.sh '{not json'
    [ "$status" -eq 0 ]
    _run_guard borg-plan-promote.sh ''
    [ "$status" -eq 0 ]
}

@test "agent model guard: garbage and empty stdin allow (header: fail-open on malformed stdin)" {
    _run_guard borg-agent-model-guard.sh '{not json'
    [ "$status" -eq 0 ]
    _run_guard borg-agent-model-guard.sh ''
    [ "$status" -eq 0 ]
}

@test "workflow model guard: garbage and empty stdin allow (header: fail-open on malformed stdin)" {
    _run_guard borg-workflow-model-guard.sh '{not json'
    [ "$status" -eq 0 ]
    _run_guard borg-workflow-model-guard.sh ''
    [ "$status" -eq 0 ]
}

@test "resume hook: garbage and empty stdin exit 0" {
    _run_guard borg-resume-hook.sh '{not json'
    [ "$status" -eq 0 ]
    _run_guard borg-resume-hook.sh ''
    [ "$status" -eq 0 ]
}

# ── Missing dependencies ─────────────────────────────────────────────────────

@test "missing jq: every jq-reading guard allows" {
    local g
    for g in borg-supabase-guard.sh pre-commit-remind.sh borg-plan-promote.sh borg-resume-hook.sh; do
        _run_guard "$g" "$BASH_PAYLOAD" PATH="$NOJQ_BIN"
        [ "$status" -eq 0 ] || { echo "$g exited $status: $output"; return 1; }
    done
    _run_guard borg-dispatch-guard.sh "$AGENT_PAYLOAD" PATH="$NOJQ_BIN" BORG_USAGE_HALT_ENABLED=1
    [ "$status" -eq 0 ]
}

@test "missing python3: the model guards allow" {
    _run_guard borg-agent-model-guard.sh '{"tool_name":"Agent","tool_input":{}}' PATH="$NOPY_BIN"
    [ "$status" -eq 0 ]
    _run_guard borg-workflow-model-guard.sh '{"tool_name":"Workflow","tool_input":{}}' PATH="$NOPY_BIN"
    [ "$status" -eq 0 ]
}

# ── Missing state and unreadable directories ─────────────────────────────────

@test "dispatch guard (armed): missing samples file and unreadable samples path allow" {
    _run_guard borg-dispatch-guard.sh "$AGENT_PAYLOAD" BORG_USAGE_HALT_ENABLED=1 BORG_USAGE_SAMPLES="$SANDBOX/none.jsonl"
    [ "$status" -eq 0 ]
    mkdir -p "$SANDBOX/dir-as-file"
    _run_guard borg-dispatch-guard.sh "$AGENT_PAYLOAD" BORG_USAGE_HALT_ENABLED=1 BORG_USAGE_SAMPLES="$SANDBOX/dir-as-file"
    [ "$status" -eq 0 ]
}

@test "bare HOME and missing state root: hooks allow" {
    local g
    for g in borg-supabase-guard.sh pre-commit-remind.sh borg-plan-promote.sh borg-resume-hook.sh; do
        _run_guard "$g" "$BASH_PAYLOAD" HOME="$SANDBOX/no/such/home"
        [ "$status" -eq 0 ] || { echo "$g exited $status: $output"; return 1; }
    done
}

@test "unreadable cwd: hooks allow" {
    [ "$(id -u)" -ne 0 ] || skip "root ignores directory permissions"
    local dir="$SANDBOX/locked"
    mkdir -p "$dir"
    chmod 000 "$dir"
    local g payload
    payload="{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$dir/x\",\"command\":\"ls\"},\"cwd\":\"$dir\"}"
    for g in borg-supabase-guard.sh pre-commit-remind.sh borg-plan-promote.sh borg-resume-hook.sh; do
        _run_guard "$g" "$payload"
        [ "$status" -eq 0 ] || { chmod 755 "$dir"; echo "$g exited $status: $output"; return 1; }
    done
    chmod 755 "$dir"
}

# ── borg-nanoprobe-guard: header says errors in the hook fail OPEN ───────────

@test "nanoprobe guard: garbage and empty stdin allow" {
    _run_guard borg-nanoprobe-guard.sh '{not json'
    [ "$status" -eq 0 ]
    _run_guard borg-nanoprobe-guard.sh ''
    [ "$status" -eq 0 ]
}

@test "nanoprobe guard: a nanoprobe payload with a missing jq or python3 does not fail closed on the error" {
    local payload='{"agent_type":"borg-collective:borg-nanoprobe","tool_name":"Bash","tool_input":{"command":"ls"}}'
    _run_guard borg-nanoprobe-guard.sh "$payload" PATH="$NOJQ_BIN"
    [ "$status" -eq 0 ]
    _run_guard borg-nanoprobe-guard.sh "$payload" PATH="$NOPY_BIN"
    [ "$status" -eq 0 ]
}
