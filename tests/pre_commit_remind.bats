#!/usr/bin/env bats
# Tests for hooks/pre-commit-remind.sh — PreToolUse (Bash): a non-blocking reminder before a real commit or push,
# worded by caller (a nanoprobe is told nothing about skills) and silent on every internal error.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/pre-commit-remind.sh"

setup() {
    setup_temp_dirs
    unset BORG_ROOT
}

# _call <command> [agent_type]  (no agent_type = a main session)
_call() {
    local json
    json=$(jq -nc --arg c "$1" --arg at "${2:-}" --arg cwd "$BATS_TEST_TMPDIR" \
        '{tool_name:"Bash", cwd:$cwd, tool_input:{command:$c}} + (if $at == "" then {} else {agent_type:$at} end)')
    run bash -c "printf '%s' \"\$1\" | bash '$HOOK'" _ "$json"
}

_text() { printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext'; }

_silent() {
    [ "$status" -eq 0 ] || { echo "expected rc 0, got $status: $output"; false; }
    [ -z "$output" ] || { echo "expected no output, got: $output"; false; }
}

_nano_text() {
    [ "$status" -eq 0 ]
    [[ "$(_text)" == *"borg chores run"* ]] || { echo "$output"; false; }
    [[ "$(_text)" != */simplify* && "$(_text)" != */borg-assimilate* ]] || { echo "$output"; false; }
}

_main_text() {
    [ "$status" -eq 0 ]
    [[ "$(_text)" == *"/simplify"* ]] || { echo "$output"; false; }
    [[ "$(_text)" != *"borg chores run"* ]] || false
}

@test "a plain git commit reminds a main session with /simplify" {
    _call 'git commit -m "x"'
    _main_text
    [[ "$(_text)" == *"About to commit"* ]]
}

@test "git -C <path> commit reaches the hook (the form the old glob missed)" {
    _call 'git -C /some/where commit -m "x"'
    _main_text
}

@test "a commit after cd and && is found" {
    _call 'cd /some/where && git add -A && git commit -m "x"'
    _main_text
}

@test "a commit inside bash -c is found" {
    _call "bash -c 'git commit -m x'"
    _main_text
}

@test "a push by a main session says only the /simplify part" {
    _call 'git push -u origin feat/x'
    _main_text
    [[ "$(_text)" == *"About to push"* ]] || false
    [[ "$(_text)" != *"/borg-assimilate"* ]]
}

@test "git -C <path> push reaches the hook" {
    _call 'git -C /some/where push origin main'
    _main_text
}

@test "a main-session commit with a plan also asks for /borg-assimilate" {
    : > "$BATS_TEST_TMPDIR/PROJECT_PLAN.md"
    _call 'git commit -m "x"'
    _main_text
    [[ "$(_text)" == *"/borg-assimilate"* ]]
}

@test "a nanoprobe commit gets the chores text and names no skill" {
    _call 'git -C /some/where commit -m "x"' borg-collective:borg-nanoprobe
    _nano_text
}

@test "the bare nanoprobe agent_type gets the chores text" {
    _call 'git commit -m "x"' borg-nanoprobe
    _nano_text
}

@test "a nanoprobe push gets the chores text and names no skill" {
    _call 'git push -u origin feat/x' borg-collective:borg-nanoprobe
    _nano_text
}

@test "a nanoprobe with a plan still names no skill" {
    : > "$BATS_TEST_TMPDIR/PROJECT_PLAN.md"
    _call 'git commit -m "x"' borg-nanoprobe
    _nano_text
}

@test "the nanoprobe text is three lines or fewer" {
    _call 'git commit -m "x"' borg-nanoprobe
    [ "$(_text | wc -l)" -le 3 ]
}

@test "another agent type is treated as a main session" {
    _call 'git commit -m "x"' borg-collective:borg-scout
    _main_text
}

@test "a command that only mentions the words is silent" {
    _call 'grep "git commit" docs/notes.md'
    _silent
    _call 'gh pr comment 5 --body "run git push later"'
    _silent
    _call 'git log --grep commit'
    _silent
    _call 'echo git push'
    _silent
}

@test "a dry-run commit and a dry-run push are silent" {
    _call 'git commit --dry-run'
    _silent
    _call 'git push -n origin main'
    _silent
}

@test "other git commands are silent" {
    _call 'git status --short'
    _silent
    _call 'git -C /some/where diff --stat'
    _silent
}

@test "a command with no git in the payload never starts python" {
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    printf '#!/bin/sh\ntouch "%s/python-ran"\nexit 0\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/python3"
    chmod +x "$BATS_TEST_TMPDIR/bin/python3"
    local json='{"tool_name":"Bash","tool_input":{"command":"ls -la"}}'
    run bash -c "printf '%s' \"\$1\" | PATH='$BATS_TEST_TMPDIR/bin:$PATH' bash '$HOOK'" _ "$json"
    _silent
    [ ! -e "$BATS_TEST_TMPDIR/python-ran" ]
}

# --- fail-open table: each of these exits 0 and prints nothing ---

@test "empty stdin is silent" {
    run bash -c "bash '$HOOK' < /dev/null"
    _silent
}

@test "unparseable JSON is silent" {
    run bash -c "printf '%s' 'git commit {not json' | bash '$HOOK'"
    _silent
}

@test "an unknown payload shape is silent" {
    run bash -c "printf '%s' '{\"git\":1}' | bash '$HOOK'"
    _silent
    run bash -c "printf '%s' '{\"tool_input\":{\"command\":[\"git\",\"commit\"]}}' | bash '$HOOK'"
    _silent
    run bash -c "printf '%s' '{\"tool_input\":\"git commit\"}' | bash '$HOOK'"
    _silent
}

@test "python3 missing is silent" {
    mkdir -p "$BATS_TEST_TMPDIR/empty"
    local json='{"tool_name":"Bash","tool_input":{"command":"git commit -m x"}}'
    run bash -c "printf '%s' \"\$1\" | PATH='$BATS_TEST_TMPDIR/empty' /bin/bash '$HOOK'" _ "$json"
    _silent
}

@test "jq missing is silent" {
    mkdir -p "$BATS_TEST_TMPDIR/nojq"
    ln -s "$(command -v python3)" "$BATS_TEST_TMPDIR/nojq/python3"
    local json='{"tool_name":"Bash","tool_input":{"command":"git commit -m x"}}'
    run bash -c "printf '%s' \"\$1\" | PATH='$BATS_TEST_TMPDIR/nojq:/usr/bin:/bin' /bin/bash '$HOOK'" _ "$json"
    if command -v jq >/dev/null 2>&1 && [ -x /usr/bin/jq ]; then skip "jq is on the system path"; fi
    _silent
}

@test "a failing core import is silent" {
    mkdir -p "$BATS_TEST_TMPDIR/hooks"
    cp "$HOOK" "$BATS_TEST_TMPDIR/hooks/pre-commit-remind.sh"
    local json='{"tool_name":"Bash","tool_input":{"command":"git commit -m x"}}'
    run bash -c "printf '%s' \"\$1\" | env -u BORG_ROOT PATH=/usr/bin:/bin:$(dirname "$(command -v python3)"):$(dirname "$(command -v jq)") bash '$BATS_TEST_TMPDIR/hooks/pre-commit-remind.sh'" _ "$json"
    _silent
}

@test "a broken core module is silent" {
    mkdir -p "$BATS_TEST_TMPDIR/root/borg_core/chores" "$BATS_TEST_TMPDIR/root/hooks"
    : > "$BATS_TEST_TMPDIR/root/borg_core/__init__.py"
    : > "$BATS_TEST_TMPDIR/root/borg_core/chores/__init__.py"
    printf 'raise RuntimeError("boom")\n' > "$BATS_TEST_TMPDIR/root/borg_core/chores/core.py"
    cp "$HOOK" "$BATS_TEST_TMPDIR/root/hooks/pre-commit-remind.sh"
    local json='{"tool_name":"Bash","tool_input":{"command":"git commit -m x"}}'
    run bash -c "printf '%s' \"\$1\" | bash '$BATS_TEST_TMPDIR/root/hooks/pre-commit-remind.sh'" _ "$json"
    _silent
}

# The positive layouts: where borg_core is found, the reminder is NOT silent (#598 item 9). Only the failure paths
# were pinned before, so a layout that silently went quiet would have passed every test.
_nano_commit_json='{"tool_name":"Bash","agent_type":"borg-collective:borg-nanoprobe","cwd":"/tmp","tool_input":{"command":"git commit -m x"}}'

@test "plugin layout: borg_core beside the hooks directory gives the reminder" {
    mkdir -p "$BATS_TEST_TMPDIR/plugin/hooks"
    cp "$HOOK" "$BATS_TEST_TMPDIR/plugin/hooks/pre-commit-remind.sh"
    cp -R "${BATS_TEST_DIRNAME}/../borg_core" "$BATS_TEST_TMPDIR/plugin/borg_core"
    run bash -c "printf '%s' \"\$1\" | env -u BORG_ROOT bash '$BATS_TEST_TMPDIR/plugin/hooks/pre-commit-remind.sh'" _ "$_nano_commit_json"
    _nano_text
}

@test "BORG_ROOT finds borg_core when none sits beside the hook" {
    mkdir -p "$BATS_TEST_TMPDIR/lone"
    cp "$HOOK" "$BATS_TEST_TMPDIR/lone/pre-commit-remind.sh"
    run bash -c "printf '%s' \"\$1\" | BORG_ROOT='${BATS_TEST_DIRNAME}/..' bash '$BATS_TEST_TMPDIR/lone/pre-commit-remind.sh'" _ "$_nano_commit_json"
    _nano_text
}

@test "borg on PATH finds borg_core when neither the hook nor BORG_ROOT does" {
    mkdir -p "$BATS_TEST_TMPDIR/lone" "$BATS_TEST_TMPDIR/bin"
    cp "$HOOK" "$BATS_TEST_TMPDIR/lone/pre-commit-remind.sh"
    ln -s "${BATS_TEST_DIRNAME}/../borg.zsh" "$BATS_TEST_TMPDIR/bin/borg"
    run bash -c "printf '%s' \"\$1\" | env -u BORG_ROOT PATH='$BATS_TEST_TMPDIR/bin:$PATH' bash '$BATS_TEST_TMPDIR/lone/pre-commit-remind.sh'" _ "$_nano_commit_json"
    _nano_text
}
