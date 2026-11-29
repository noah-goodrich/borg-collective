#!/usr/bin/env bats
# `make lint` must include the shellcheck step CI's lint job runs, with ONE definition of the command.
# PR 551 was red in CI for 9 heads while every local `make lint` said clean, because `make lint` never
# ran shellcheck. Tier 1: a static pin on the wiring (the command itself runs in CI and in `make lint`).
# Each test names one drift and fails on it; they were mutation-checked against a deliberately broken copy.

ROOT="${BATS_TEST_DIRNAME}/.."
MAKEFILE="$ROOT/Makefile"
WORKFLOW="$ROOT/.github/workflows/test.yml"

# The body of one top-level job, comments and all. An empty body is a failure, so a renamed job cannot pass.
job() {
    local body
    body="$(awk -v j="$1" '$0 == "  " j ":" {p=1; next} /^  [A-Za-z0-9_-]+:/ {p=0} p' "$WORKFLOW")"
    [ -n "$body" ] || { echo "job '$1' not found in $WORKFLOW" >&2; return 1; }
    printf '%s\n' "$body"
}

job_names() {
    awk '/^jobs:/ {p=1; next} p && /^  [A-Za-z0-9_-]+:/ {sub(/:.*/, ""); gsub(/ /, ""); print}' "$WORKFLOW"
}

# A job's non-comment lines that mention shellcheck, minus the install step. One-line `run:` and any line of a
# multi-line `run: |` block both show up here.
shellcheck_uses() {
    job "$1" | grep -v '^[[:space:]]*#' | grep 'shellcheck' \
        | grep -v 'name: Install shellcheck' | grep -v 'run: sudo apt-get install -y shellcheck' || true
}

@test "lint-sh: the Makefile defines the shellcheck command over hooks, lib and evals" {
    grep -q '^	shellcheck hooks/\*\.sh lib/\*\.sh evals/\*/run\.sh$' "$MAKEFILE"
}

@test "lint-sh: make lint is lint-sh then lint-py, in that order" {
    grep -q '^lint: lint-sh lint-py$' "$MAKEFILE"
}

@test "lint-sh: lint-py is a real target that runs ruff, mypy and pylint, and no shellcheck" {
    run awk '/^lint-py:/ {p=1; next} /^[A-Za-z0-9_.-]+:/ {p=0} p' "$MAKEFILE"
    [ -n "$output" ]
    echo "$output" | grep -q 'ruff check'
    echo "$output" | grep -q 'mypy'
    echo "$output" | grep -q 'pylint'
    ! echo "$output" | grep -q 'shellcheck'
}

@test "lint-sh: lint-sh and lint-py are both declared .PHONY" {
    run awk '/^\.PHONY:/ {p=1} p {print} p && !/\\$/ {exit}' "$MAKEFILE"
    [ -n "$output" ]
    echo "$output" | grep -qw 'lint-sh'
    echo "$output" | grep -qw 'lint-py'
}

@test "lint-sh: CI's lint job runs make lint-sh and carries no other shellcheck run, one-line or multi-line" {
    job lint | grep -q 'run: make lint-sh$'
    [ -z "$(shellcheck_uses lint | grep -v 'make lint-sh')" ]
}

@test "lint-sh: no other CI job runs shellcheck" {
    local j n=0
    for j in $(job_names); do
        [ "$j" = lint ] && continue
        n=$((n + 1))
        [ -z "$(shellcheck_uses "$j")" ]
    done
    [ "$n" -ge 3 ]
}

@test "lint-sh: the lint job installs shellcheck BEFORE it runs make lint-sh" {
    local body install run
    body="$(job lint)"
    install="$(printf '%s\n' "$body" | grep -n 'apt-get install -y shellcheck' | head -1 | cut -d: -f1)"
    run="$(printf '%s\n' "$body" | grep -n 'run: make lint-sh$' | head -1 | cut -d: -f1)"
    [ -n "$install" ]
    [ -n "$run" ]
    [ "$install" -lt "$run" ]
}

@test "lint-sh: the python job runs make lint-py, never make lint, so shellcheck cannot hide ruff/mypy/pylint" {
    job python | grep -q 'run: make lint-py$'
    ! job python | grep -q 'run: make lint$'
}
