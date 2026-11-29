#!/usr/bin/env bats
# `make lint` must include the shellcheck step CI's lint job runs, with ONE definition of the command.
# PR 551 was red in CI for 9 heads while every local `make lint` said clean, because `make lint` never
# ran shellcheck. Tier 2: a static pin on the wiring (the command itself runs in CI and in `make lint`).

ROOT="${BATS_TEST_DIRNAME}/.."
MAKEFILE="$ROOT/Makefile"
WORKFLOW="$ROOT/.github/workflows/test.yml"

@test "lint-sh: the Makefile defines the shellcheck command over hooks, lib and evals" {
    grep -q '^	shellcheck hooks/\*\.sh lib/\*\.sh evals/\*/run\.sh$' "$MAKEFILE"
}

@test "lint-sh: make lint depends on lint-sh" {
    grep -q '^lint: lint-sh$' "$MAKEFILE"
}

@test "lint-sh: CI's lint job runs make lint-sh, not a second copy of the command" {
    grep -q 'run: make lint-sh' "$WORKFLOW"
    ! grep -q 'run: shellcheck' "$WORKFLOW"
}

@test "lint-sh: the CI job that runs make lint installs shellcheck" {
    run awk '/^  python:/{p=1; next} /^  [a-z-]+:/{p=0} p' "$WORKFLOW"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q 'apt-get install -y shellcheck'
    echo "$output" | grep -q 'run: make lint$'
}
