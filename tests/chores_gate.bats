#!/usr/bin/env bats
# Tests for hooks/borg-chores-gate.sh — PreToolUse (Bash): a nanoprobe's first push or `gh pr create` in a borg
# repository is denied once (exit 2, reason on stderr), the retry always passes, and every internal error allows.
# The decision table itself is pinned in borg_core/chores/test_gate.py; these cases pin the wrapper and the processes.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-chores-gate.sh"
NANO="borg-collective:borg-nanoprobe"

setup() {
    setup_temp_dirs
    unset BORG_ROOT BORG_CHORES_GATE
    REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$REPO/.borg"
    git -C "$REPO" init -q -b main
    echo base >"$REPO/README.md"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm base
    git -C "$REPO" checkout -q -b feat/x
    echo 'X = 1' >"$REPO/tool.py"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm code
}

# _payload <command> [agent_id] [agent_type] [cwd]  (agent_type "-" = none)
_payload() {
    jq -nc --arg c "$1" --arg id "${2:-agent-1}" --arg at "${3:-$NANO}" --arg cwd "${4:-$REPO}" \
        '{tool_name:"Bash", cwd:$cwd, tool_input:{command:$c}, agent_id:$id}
         + (if $at == "-" then {} else {agent_type:$at} end)'
}

# _call <command> [agent_id] [agent_type] [cwd]: runs the hook, status and stderr+stdout in $output
_call() {
    local json
    json=$(_payload "$@")
    run bash -c "printf '%s' \"\$1\" | bash '$HOOK' 2>&1" _ "$json"
}

_silent() {
    [ "$status" -eq 0 ] || { echo "expected rc 0, got $status: $output"; false; }
    [ -z "$output" ] || { echo "expected no output, got: $output"; false; }
}

_log_outcomes() {
    jq -r '.outcome' "$XDG_STATE_HOME/borg/chores-gate.jsonl" 2>/dev/null | paste -sd, -
}

@test "the first push is denied with exit 2 and names borg chores run" {
    _call 'git push -u origin feat/x'
    [ "$status" -eq 2 ]
    [[ "$output" == *"borg chores run"* ]] || false
    [ "$(printf '%s\n' "$output" | wc -l)" -le 4 ]
    ! printf '%s' "$output" | grep -Eq '(^|[[:space:]])/[a-z]'
}

@test "the retry of the same push is allowed" {
    _call 'git push -u origin feat/x'
    [ "$status" -eq 2 ]
    _call 'git push -u origin feat/x'
    _silent
    [ "$(_log_outcomes)" = "blocked,allowed-after-block" ]
}

@test "git -C <path> push is stopped from another directory" {
    _call "git -C $REPO push" agent-1 "$NANO" "$BATS_TEST_TMPDIR"
    [ "$status" -eq 2 ]
}

@test "gh pr create is stopped too" {
    _call 'gh pr create --title t --body b'
    [ "$status" -eq 2 ]
}

@test "no re-arm: commit, rebase, amend, force-push and a second gh pr create all pass after a stop" {
    _call 'git push'
    [ "$status" -eq 2 ]
    local c
    for c in 'git commit -m again' 'git rebase main' 'git commit --amend --no-edit' \
        'git push --force-with-lease origin feat/x' 'gh pr create --title t --body b'; do
        _call "$c"
        _silent
    done
}

@test "borg chores run in the same chain, or before it, lets the push through" {
    _call 'borg chores run && git push'
    _silent
    _call 'git push' agent-2
    [ "$status" -eq 2 ]
    _call 'borg chores run' agent-2
    _silent
    _call 'git push' agent-2
    _silent
}

@test "a denied chain leaves the repository untouched and its retry is allowed" {
    local before
    before=$(git -C "$REPO" rev-parse HEAD)
    _call 'git add . && git commit -m x && git push'
    [ "$status" -eq 2 ]
    [ "$(git -C "$REPO" rev-parse HEAD)" = "$before" ]
    _call 'git add . && git commit -m x && git push'
    _silent
}

@test "a docs-only branch is never stopped, a branch with one code file is" {
    git -C "$REPO" checkout -q -b docs-only main
    mkdir -p "$REPO/docs"
    echo x >"$REPO/docs/a.md"
    echo y >"$REPO/NOTES.md"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm docs
    _call 'git push'
    _silent
    [ "$(_log_outcomes)" = "exempt-docs-only" ]
    git -C "$REPO" checkout -q feat/x
    _call 'git push' agent-2
    [ "$status" -eq 2 ]
}

@test "a main session and another agent type are never stopped" {
    _call 'git push' agent-1 "-"
    _silent
    _call 'git push' agent-1 "borg-verifier"
    _silent
    [ ! -e "$XDG_STATE_HOME/borg/chores-gate.jsonl" ]
}

@test "a repository without borg is not stopped" {
    rmdir "$REPO/.borg"
    _call 'git push'
    _silent
}

@test "BORG_CHORES_GATE=0 allows everything and logs nothing" {
    BORG_CHORES_GATE=0 _call 'git push'
    _silent
    [ ! -e "$XDG_STATE_HOME/borg/chores-gate.jsonl" ]
}

@test "BORG_CHORES_GATE=dry logs would-block and never denies" {
    export BORG_CHORES_GATE=dry
    _call 'git push'
    _silent
    _call 'git push'
    _silent
    [ "$(_log_outcomes)" = "would-block,would-block" ]
}

@test "the cheap path starts no python for a payload without push, pr or chores" {
    mkdir -p "$BATS_TEST_TMPDIR/fake"
    printf '#!/bin/sh\ntouch "%s/py-called"\n' "$BATS_TEST_TMPDIR" >"$BATS_TEST_TMPDIR/fake/python3"
    chmod +x "$BATS_TEST_TMPDIR/fake/python3"
    PATH="$BATS_TEST_TMPDIR/fake:$PATH" _call 'ls -la'
    _silent
    [ ! -e "$BATS_TEST_TMPDIR/py-called" ]
    PATH="$BATS_TEST_TMPDIR/fake:$PATH" _call 'git push' agent-1 "-"
    _silent
    [ ! -e "$BATS_TEST_TMPDIR/py-called" ]
    PATH="$BATS_TEST_TMPDIR/fake:$PATH" _call 'git push'
    _silent
    [ -e "$BATS_TEST_TMPDIR/py-called" ]
}

@test "fail-open: empty stdin, bad JSON and a payload with no command all allow" {
    run bash -c "printf '' | bash '$HOOK' 2>&1"
    _silent
    run bash -c "printf 'borg-nanoprobe push {' | bash '$HOOK' 2>&1"
    _silent
    run bash -c "printf '%s' '{\"agent_type\":\"borg-nanoprobe\",\"x\":\"push\"}' | bash '$HOOK' 2>&1"
    _silent
}

@test "fail-open: python3 missing allows" {
    mkdir -p "$BATS_TEST_TMPDIR/empty"
    local json
    json=$(_payload 'git push')
    run env PATH="$BATS_TEST_TMPDIR/empty" /bin/bash -c "printf '%s' \"\$1\" | /bin/bash '$HOOK' 2>&1" _ "$json"
    _silent
}

@test "fail-open: git missing allows" {
    mkdir -p "$BATS_TEST_TMPDIR/nogit"
    ln -s "$(command -v python3)" "$BATS_TEST_TMPDIR/nogit/python3"
    ln -s "$(command -v dirname)" "$BATS_TEST_TMPDIR/nogit/dirname"
    local json
    json=$(_payload 'git push')
    run env PATH="$BATS_TEST_TMPDIR/nogit" /bin/bash -c "printf '%s' \"\$1\" | /bin/bash '$HOOK' 2>&1" _ "$json"
    _silent
}

@test "fail-open: an unwritable state directory allows" {
    mkdir -p "$XDG_STATE_HOME"
    printf 'a file where the state root should be' >"$XDG_STATE_HOME/borg"
    _call 'git push'
    _silent
}

@test "the marker is delivered: the stop is recorded as delivered after the deny text" {
    _call 'git push'
    [ "$status" -eq 2 ]
    run cat "$XDG_STATE_HOME"/borg/chores-gate/stopped/*
    [ "$output" = "delivered" ]
}

# _burst <n> <id-or-prefix> <same|wt>: "same" reuses the id in the repo, "wt" numbers ids and worktrees; n hook processes at once; prints the count of exit-2 results
_burst() {
    local n="$1" i out="$BATS_TEST_TMPDIR/burst"
    rm -rf "$out"
    mkdir -p "$out"
    for i in $(seq 1 "$n"); do
        local id="${2}${i}" cwd="$REPO"
        [[ "$3" == same ]] && id="$2"
        [[ "$3" == wt ]] && cwd="$BATS_TEST_TMPDIR/wt$i"
        (
            payload=$(_payload 'git push' "$id" "$NANO" "$cwd")
            printf '%s' "$payload" | bash "$HOOK" >/dev/null 2>&1
            echo $? >"$out/rc.$i"
        ) 3>&- &
    done
    wait
    cat "$out"/rc.* | grep -c '^2$' || true
}

@test "49 hooks at once with the SAME agent id produce exactly one deny" {
    [ "$(_burst 49 same-agent same)" = "1" ]
}

@test "49 hooks at once with different agent ids on different branches produce one deny each" {
    local i
    for i in $(seq 1 49); do
        git -C "$REPO" worktree add -q -b "b$i" "$BATS_TEST_TMPDIR/wt$i" feat/x
    done
    [ "$(_burst 49 agent- wt)" = "49" ]
    [ "$(_burst 49 agent- wt)" = "0" ]
}

# The positive layouts: where borg_core is found, the push IS stopped (#598 item 9). Only the failure paths were
# pinned before, so a layout that silently went quiet would have passed every test.
@test "plugin layout: borg_core beside the hooks directory stops the push" {
    mkdir -p "$BATS_TEST_TMPDIR/plugin/hooks"
    cp "$HOOK" "$BATS_TEST_TMPDIR/plugin/hooks/borg-chores-gate.sh"
    cp -R "${BATS_TEST_DIRNAME}/../borg_core" "$BATS_TEST_TMPDIR/plugin/borg_core"
    run bash -c "printf '%s' \"\$1\" | bash '$BATS_TEST_TMPDIR/plugin/hooks/borg-chores-gate.sh' 2>&1" _ "$(_payload 'git push')"
    [ "$status" -eq 2 ]
    [[ "$output" == *"borg chores run"* ]]
}

@test "BORG_ROOT finds borg_core when none sits beside the hook" {
    mkdir -p "$BATS_TEST_TMPDIR/lone"
    cp "$HOOK" "$BATS_TEST_TMPDIR/lone/borg-chores-gate.sh"
    run bash -c "printf '%s' \"\$1\" | BORG_ROOT='${BATS_TEST_DIRNAME}/..' bash '$BATS_TEST_TMPDIR/lone/borg-chores-gate.sh' 2>&1" _ "$(_payload 'git push')"
    [ "$status" -eq 2 ]
}

@test "borg on PATH finds borg_core when neither the hook nor BORG_ROOT does" {
    mkdir -p "$BATS_TEST_TMPDIR/lone" "$BATS_TEST_TMPDIR/bin"
    cp "$HOOK" "$BATS_TEST_TMPDIR/lone/borg-chores-gate.sh"
    ln -s "${BATS_TEST_DIRNAME}/../borg.zsh" "$BATS_TEST_TMPDIR/bin/borg"
    run bash -c "printf '%s' \"\$1\" | PATH='$BATS_TEST_TMPDIR/bin:$PATH' bash '$BATS_TEST_TMPDIR/lone/borg-chores-gate.sh' 2>&1" _ "$(_payload 'git push')"
    [ "$status" -eq 2 ]
}

@test "a push before borg chores run in one call is stopped (the chore ran too late)" {
    _call 'git push -u origin feat/x; borg chores run'
    [ "$status" -eq 2 ]
}
