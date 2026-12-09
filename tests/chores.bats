#!/usr/bin/env bats
# `borg chores run`: the verb wiring. The scan, cap and ledger are pinned in borg_core/chores/test_cli.py.

load test_helper/setup

BORG_CMD="${BATS_TEST_DIRNAME}/../borg.zsh"

setup() {
    setup_temp_dirs
    export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state"
    mkdir -p "${BATS_TEST_TMPDIR}/plain"
}

@test "chores run outside a repository exits 0, prints the checklist and writes the ledger row" {
    cd "${BATS_TEST_TMPDIR}/plain"
    GIT_CEILING_DIRECTORIES="${BATS_TEST_TMPDIR}" run "$BORG_CMD" chores run
    [ "$status" -eq 0 ]
    [[ "$output" == *"tidy checklist"* ]] || false
    [ "$(wc -l <"${XDG_STATE_HOME}/borg/chores-ledger.jsonl" | tr -d ' ')" = "1" ]
}

@test "chores run with a missing --base value still exits 0" {
    cd "${BATS_TEST_TMPDIR}/plain"
    GIT_CEILING_DIRECTORIES="${BATS_TEST_TMPDIR}" run "$BORG_CMD" chores run --base
    [ "$status" -eq 0 ]
}

@test "chores without the run verb is a usage error" {
    run "$BORG_CMD" chores
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: borg chores run"* ]]
}
