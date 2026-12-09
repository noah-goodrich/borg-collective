#!/usr/bin/env bats
# bin/borg-linkup-all: the broadcast tells each drone to write its link-up checkpoint and then STOP, and drives tmux
# the safe way (explicit -t target, text and Enter as separate send-keys calls). tmux is a fake on PATH that logs every
# call; HOME is a scratch dir. No real tmux, no claude.

setup() {
    BIN="${BATS_TEST_DIRNAME}/../bin/borg-linkup-all"
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "$HOME" "${BATS_TEST_TMPDIR}/fakebin"
    export TMUX_LOG="${BATS_TEST_TMPDIR}/tmux.log"
    : >"$TMUX_LOG"
    export BORG_LINKUP_PAUSE=0
    cat >"${BATS_TEST_TMPDIR}/fakebin/tmux" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$TMUX_LOG"
case "$1" in
    has-session) exit 0 ;;
    list-windows) printf '1 orchestrator\n2 repo-a\n3 ducky\n4 repo-b\n5 shellonly\n' ;;
    list-panes)
        case "$3" in
            borg:2) printf '0 zsh\n1 claude\n' ;;
            borg:4) printf '0 claude\n' ;;
            *) printf '0 zsh\n' ;;
        esac ;;
esac
exit 0
EOF
    chmod +x "${BATS_TEST_TMPDIR}/fakebin/tmux"
    export PATH="${BATS_TEST_TMPDIR}/fakebin:$PATH"
}

@test "message tells each session to write the checkpoint and then stop" {
    run "$BIN" borg
    [ "$status" -eq 0 ]
    run grep -c 'send-keys -t borg:2.1 \[Orchestrator broadcast — collective link-up\] Run /borg-link-up NOW to flush your current session state to a checkpoint. Write the checkpoint, then STOP: do not continue the task you were on and do not start new work until the orchestrator tells you to.$' "$TMUX_LOG"
    [ "$output" = "1" ]
}

@test "message no longer says to continue after the checkpoint" {
    run "$BIN" borg
    [ "$status" -eq 0 ]
    run grep -c 'then continue' "$TMUX_LOG"
    [ "$output" = "0" ]
}

@test "text and Enter are separate send-keys calls, every one with an explicit -t target" {
    run "$BIN" borg
    [ "$status" -eq 0 ]
    run grep -c '^send-keys' "$TMUX_LOG"
    [ "$output" = "6" ]
    run grep -c '^send-keys -t borg:[0-9]*\.[0-9]* Enter$' "$TMUX_LOG"
    [ "$output" = "4" ]
    run grep -c '^send-keys -t ' "$TMUX_LOG"
    [ "$output" = "6" ]
    run grep -E '^send-keys .*/borg-link-up.* Enter' "$TMUX_LOG"
    [ "$status" -ne 0 ]
}

@test "targets only the claude pane of drone windows; non-drones and shell-only windows are skipped" {
    run "$BIN" borg
    [ "$status" -eq 0 ]
    [[ "$output" == *"pinged repo-a (borg:2.1)"* ]] || false
    [[ "$output" == *"pinged repo-b (borg:4.0)"* ]] || false
    [[ "$output" == *"skip   orchestrator (non-drone)"* ]] || false
    [[ "$output" == *"skip   ducky (non-drone)"* ]] || false
    [[ "$output" == *"skip   shellonly (no claude pane)"* ]] || false
    [[ "$output" == *"pinged 2 drone(s), skipped 3 window(s)"* ]] || false
    run grep -c 'send-keys -t borg:[135]' "$TMUX_LOG"
    [ "$output" = "0" ]
}

@test "missing tmux session exits 1 without sending keys" {
    cat >"${BATS_TEST_TMPDIR}/fakebin/tmux" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$TMUX_LOG"
[ "$1" = has-session ] && exit 1
exit 0
EOF
    run "$BIN" nosuch
    [ "$status" -eq 1 ]
    [[ "$output" == *"no tmux session 'nosuch'"* ]] || false
    run grep -c '^send-keys' "$TMUX_LOG"
    [ "$output" = "0" ]
}
