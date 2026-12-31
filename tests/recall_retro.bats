#!/usr/bin/env bats
# Past-session recall R2d, Tier 1 (AC 12): hooks/borg-recall-retro.sh, the Stop hook that tells the session, without
# blocking, about its own unreviewed recall misses. The decision table (dedupe by signature and class, the ledger) is
# pinned in borg_core/recall/test_retro.py; these cases pin the wrapper, the processes and the HOOKS_JSON
# registration. `borg link` showing the misses is pinned in borg_core/link/test_render.py.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-recall-retro.sh"
BUILD_PLUGIN="${BATS_TEST_DIRNAME}/../scripts/build-plugin.sh"

# _checkout <dir>: a stand-in checkout with the hook copied in and borg_core linked, so the hook runs "from" <dir>
_checkout() {
    mkdir -p "$1/hooks"
    cp "${BATS_TEST_DIRNAME}/../hooks/borg-recall-retro.sh" "$1/hooks/"
    ln -sfn "${BATS_TEST_DIRNAME}/../borg_core" "$1/borg_core"
    printf '%s' "$1/hooks/borg-recall-retro.sh"
}

setup() {
    setup_temp_dirs
    unset BORG_ROOT BORG_RECALL_RETRO BORG_NO_SESSION_HOOKS BORG_RECALL_ORIGIN CLAUDE_CONFIG_DIR CLAUDE_CODE_ENTRYPOINT
    # The hook runs from a copy inside a directory that is no git repository (borg_core linked in), so the freshness
    # check, which reads the checkout the hook runs from, adds no "behind origin/main" line whatever state this clone
    # is in.
    HOOK="$(_checkout "$XDG_STATE_HOME/no-checkout")"
    MISSES="$XDG_STATE_HOME/borg/recall-eval/misses.jsonl"
    LEDGER="$XDG_STATE_HOME/borg/recall-eval/retros.jsonl"
    mkdir -p "$(dirname "$MISSES")"
}

# _miss <session> <signature> [origin] [ts]: one misses.jsonl row
_miss() {
    jq -nc --arg s "$1" --arg g "$2" --arg o "${3:-organic}" --arg t "${4:-2026-12-15T10:00:00Z}" \
        '{ts:$t, kind:"zero_hit", session_id:$s, transcript_path:"/t/x.jsonl", cwd:"/work",
          terms:("terms " + $g), origin:$o, signature:$g}' >>"$MISSES"
}

_run() {
    run bash -c "printf '%s' \"\$1\" | bash '$HOOK' 2>&1" _ "$1"
}

@test "an unreviewed miss from this session prints one non-blocking note and never demands a spawn" {
    _miss s1 aaaa
    _run '{"session_id":"s1","hook_event_name":"Stop"}'
    [ "$status" -eq 0 ]
    [ "$(printf '%s' "$output" | jq -r '.decision // "none"')" = "none" ]
    [ "$(printf '%s' "$output" | jq -r '.continue // true')" = "true" ]
    msg="$(printf '%s' "$output" | jq -r .systemMessage)"
    [[ "$msg" == *"1 past-session recall miss pending review"* ]] || false
    [[ "$msg" == *"borg recall retro pending"* ]] || false
    for word in spawn verbatim nanoprobe "Before you stop" "Do not do"; do
        [[ "$msg" != *"$word"* ]] || false
    done
    [ "$(wc -l <"$LEDGER" | tr -d ' ')" = "1" ]
    _run '{"session_id":"s1","hook_event_name":"Stop"}'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "no misses file, another session's miss or an eval-origin miss prints nothing" {
    _run '{"session_id":"s1"}'
    [ -z "$output" ]
    _miss s2 bbbb
    _miss s1 cccc eval
    _run '{"session_id":"s1"}'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "three misses in one session are one note that counts them" {
    _miss s1 a1 organic 2026-12-15T10:00:00Z
    _miss s1 a2 organic 2026-12-15T11:00:00Z
    _miss s1 a3 organic 2026-12-15T12:00:00Z
    _run '{"session_id":"s1"}'
    [[ "$(printf '%s' "$output" | jq -r .systemMessage)" == "3 past-session recall misses pending review"* ]] || false
    _run '{"session_id":"s1"}'
    [ -z "$output" ]
}

@test "BORG_RECALL_RETRO=0, BORG_NO_SESSION_HOOKS=1 and an sdk entrypoint exit 0 silently" {
    _miss s1 aaaa
    BORG_RECALL_RETRO=0 _run '{"session_id":"s1"}'
    [ -z "$output" ]
    BORG_NO_SESSION_HOOKS=1 _run '{"session_id":"s1"}'
    [ -z "$output" ]
    CLAUDE_CODE_ENTRYPOINT=sdk-cli _run '{"session_id":"s1"}'
    [ -z "$output" ]
    [ ! -e "$LEDGER" ]
}

@test "garbled stdin exits 0 with no output" {
    _miss s1 aaaa
    _run 'not json'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "build: HOOKS_JSON registers the Stop hook and the built hooks.json loads" {
    local out="$BATS_TEST_TMPDIR/plugin"
    mkdir -p "$out"
    PLUGIN_DIR_OVERRIDE="$out" bash "$BUILD_PLUGIN" >"$BATS_TEST_TMPDIR/build.log" 2>&1
    [ -x "$out/hooks/borg-recall-retro.sh" ]
    run grep -c 'command -v borg >/dev/null' "$out/hooks/borg-recall-retro.sh"
    [ "$output" = "0" ]
    run jq -r '.hooks.Stop[] | select(.hooks[0].command | endswith("borg-recall-retro.sh")) | .hooks[0].command' \
        "$out/hooks/hooks.json"
    [ "$status" -eq 0 ]
    [[ "$output" == *'/hooks/borg-recall-retro.sh' ]]
}

@test "a session with no miss in the file exits before python starts" {
    _miss s2 bbbb
    local fake="$BATS_TEST_TMPDIR/fakebin"
    mkdir -p "$fake"
    printf '#!/bin/sh\ntouch "%s/python-ran"\nexit 0\n' "$BATS_TEST_TMPDIR" >"$fake/python3"
    chmod +x "$fake/python3"
    run bash -c "printf '%s' '{\"session_id\":\"s1\"}' | PATH='$fake:$PATH' bash '$HOOK' 2>&1"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -e "$BATS_TEST_TMPDIR/python-ran" ]
    run bash -c "printf '%s' '{\"session_id\":\"s2\"}' | PATH='$fake:$PATH' bash '$HOOK' 2>&1"
    [ "$status" -eq 0 ]
    [ -e "$BATS_TEST_TMPDIR/python-ran" ]
}

@test "the retro brief and the worker agent definitions forbid git stash" {
    _miss s1 aaaa
    run env PYTHONPATH="${BATS_TEST_DIRNAME}/.." python3 -m borg_core.recall.retro pending --briefs
    [ "$status" -eq 0 ]
    [[ "$output" == *"Never use \`git stash\`"* ]] || false
    grep -q "Never use \`git stash\`" "${BATS_TEST_DIRNAME}/../agents/borg-nanoprobe.md"
    grep -q "Never use \`git stash\`" "${BATS_TEST_DIRNAME}/../agents/borg-grunt.md"
}

@test "a checkout behind origin/main leads the note with one behind line, from local refs" {
    repo="$XDG_STATE_HOME/stale-checkout"
    git init -q "$repo"
    git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m one
    git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m two
    git -C "$repo" update-ref refs/remotes/origin/main HEAD
    git -C "$repo" reset -q --hard HEAD~1
    HOOK="$(_checkout "$repo")"
    _miss s1 aaaa
    _run '{"session_id":"s1","hook_event_name":"Stop"}'
    [ "$status" -eq 0 ]
    msg="$(printf '%s' "$output" | jq -r .systemMessage)"
    [ "$(printf '%s\n' "$msg" | head -n1)" = "1 commit behind origin/main, pull before reviewing misses." ]
    [[ "$msg" == *"1 past-session recall miss pending review"* ]] || false
}

@test "a hook that runs from no git checkout leaves the note without a behind line" {
    _miss s1 aaaa
    _run '{"session_id":"s1","hook_event_name":"Stop"}'
    [ "$status" -eq 0 ]
    [[ "$(printf '%s' "$output" | jq -r .systemMessage)" != *"behind"* ]] || false
}
