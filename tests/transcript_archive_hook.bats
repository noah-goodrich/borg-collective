#!/usr/bin/env bats
# Past-session recall R1a, Tier 1: hooks/borg-transcript-archive.sh starts the archive sweep detached and returns at
# once, honors BORG_TRANSCRIPT_ARCHIVE=0, and is silent. The sweep itself is tested in borg_core/recall/test_archive.py.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-transcript-archive.sh"

setup() {
    setup_temp_dirs
    unset BORG_TRANSCRIPT_ARCHIVE CLAUDE_CONFIG_DIR
    mkdir -p "$HOME/.claude/projects/-dev-a"
    printf '{}\n' > "$HOME/.claude/projects/-dev-a/s1.jsonl"
    STAMP="$XDG_STATE_HOME/borg/transcripts/.last-sweep.json"
}

_now_ms() { perl -MTime::HiRes=time -e 'printf "%.0f", time*1000'; }

_wait_for_stamp() {
    local i
    for i in $(seq 1 50); do
        [ -f "$STAMP" ] && return 0
        sleep 0.1
    done
    return 1
}

@test "archive hook: returns inside 1.5 s and the detached sweep still lands the link and the stamp" {
    local start end
    start=$(_now_ms)
    run "$HOOK"
    end=$(_now_ms)
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    echo "# hook returned in $((end - start)) ms" >&3
    [ $((end - start)) -lt 1500 ]
    _wait_for_stamp
    run find "$XDG_STATE_HOME/borg/transcripts/-dev-a" -name 's1.jsonl@*'
    [ -n "$output" ]
}

@test "archive hook: BORG_TRANSCRIPT_ARCHIVE=0 does nothing" {
    BORG_TRANSCRIPT_ARCHIVE=0 run "$HOOK"
    [ "$status" -eq 0 ]
    sleep 0.5
    [ ! -e "$XDG_STATE_HOME/borg/transcripts" ]
}

@test "archive hook: a failing sweep (archive path is a file) stays out of the session and lands in the log" {
    mkdir -p "$XDG_STATE_HOME/borg"
    printf 'x' > "$XDG_STATE_HOME/borg/transcripts"
    run "$HOOK"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    local i
    for i in $(seq 1 50); do
        [ -s "$XDG_STATE_HOME/borg/recall-archive.log" ] && break
        sleep 0.1
    done
    [ -s "$XDG_STATE_HOME/borg/recall-archive.log" ]
}

@test "archive hook: the detached sync follows the sweep and builds the catalog from the new link" {
    run "$HOOK"
    [ "$status" -eq 0 ]
    local db="$XDG_CACHE_HOME/borg/recall.db" i
    for i in $(seq 1 50); do
        [ -s "$db" ] && break
        sleep 0.1
    done
    [ -s "$db" ]
    [ -f "$STAMP" ]
}
