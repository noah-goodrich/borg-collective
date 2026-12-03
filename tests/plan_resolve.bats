#!/usr/bin/env bats
# lib/plan-resolve.sh: the ONE shared plan resolver for shell readers (the Python twin is borg_core/plan_resolve.py).
#
# PROJECT_PLAN.md is an untracked link to the in-flight directive (#538), so a worktree made by a nanoprobe, a verify
# run or a plain `git worktree add` has no link of its own. A linked worktree whose branch carries the directive still
# has the plan; one whose branch lacks it has none; a link into docs/plans/assimilated/ is a finished plan, which is
# no plan. Real git worktrees: the resolver's input is what git says about the worktree.

load test_helper/setup

LIB="${BATS_TEST_DIRNAME}/../lib/plan-resolve.sh"
REMIND="${BATS_TEST_DIRNAME}/../hooks/pre-commit-remind.sh"
DIRECTIVE="docs/plans/directives/2026-11-01-thing.md"

setup() {
    setup_temp_dirs
    MAIN="${BATS_TEST_TMPDIR}/main"
    mkdir -p "$MAIN"
    git -C "$MAIN" init -q -b main
    printf 'hello\n' > "$MAIN/README.md"
    git -C "$MAIN" add -A
    git -C "$MAIN" commit -q -m first
    mkdir -p "$MAIN/docs/plans/directives"
    printf '# plan\n' > "$MAIN/$DIRECTIVE"
    git -C "$MAIN" add -A
    git -C "$MAIN" commit -q -m directive
    ln -s "$DIRECTIVE" "$MAIN/PROJECT_PLAN.md"
    git -C "$MAIN" worktree add -q -b with "${BATS_TEST_TMPDIR}/with" main
    git -C "$MAIN" worktree add -q -b without "${BATS_TEST_TMPDIR}/without" main~1
}

# Run one expression with the lib sourced, under bash and under zsh (borg.zsh sources it).
_resolve_in() {
    local shell="$1" expr="$2"
    "$shell" -c "source '$LIB'; $expr"
}

@test "plan-resolve: a linked worktree whose branch has the directive finds the plan" {
    for sh in bash zsh; do
        run _resolve_in "$sh" "_borg_plan_resolve '${BATS_TEST_TMPDIR}/with'"
        [ "$status" -eq 0 ]
        [ "$output" = "${BATS_TEST_TMPDIR}/with/$DIRECTIVE" ]
    done
}

@test "plan-resolve: a linked worktree whose branch lacks the directive finds none" {
    for sh in bash zsh; do
        run _resolve_in "$sh" "_borg_plan_resolve '${BATS_TEST_TMPDIR}/without'"
        [ "$status" -eq 1 ]
        [ -z "$output" ]
    done
}

@test "plan-resolve: the main checkout returns its own link" {
    run _resolve_in bash "_borg_plan_resolve '$MAIN'"
    [ "$status" -eq 0 ]
    [ "$output" = "$MAIN/PROJECT_PLAN.md" ]
}

@test "plan-resolve: a link into docs/plans/assimilated/ is no plan, in the main checkout and in a worktree" {
    mkdir -p "$MAIN/docs/plans/assimilated"
    git -C "$MAIN" mv "$DIRECTIVE" docs/plans/assimilated/2026-11-01-thing.md
    git -C "$MAIN" commit -q -m archive
    rm "$MAIN/PROJECT_PLAN.md"
    ln -s docs/plans/assimilated/2026-11-01-thing.md "$MAIN/PROJECT_PLAN.md"
    git -C "$MAIN" worktree add -q -b finished "${BATS_TEST_TMPDIR}/finished" main
    for sh in bash zsh; do
        run _resolve_in "$sh" "_borg_plan_resolve '$MAIN'"
        [ "$status" -eq 1 ]
        run _resolve_in "$sh" "_borg_plan_resolve '${BATS_TEST_TMPDIR}/finished'"
        [ "$status" -eq 1 ]
        [ -z "$output" ]
    done
}

@test "plan-resolve: a dangling link is returned as is, so a caller's -e still reads it as no plan" {
    rm "$MAIN/PROJECT_PLAN.md"
    ln -s docs/plans/directives/gone.md "$MAIN/PROJECT_PLAN.md"
    run _resolve_in bash "_borg_plan_resolve '$MAIN'"
    [ "$status" -eq 0 ]
    [ "$output" = "$MAIN/PROJECT_PLAN.md" ]
    [ ! -e "$output" ]
}

@test "plan-resolve: a worktree's own PROJECT_PLAN.md wins over the main checkout's link" {
    printf 'own\n' > "${BATS_TEST_TMPDIR}/without/PROJECT_PLAN.md"
    run _resolve_in bash "_borg_plan_resolve '${BATS_TEST_TMPDIR}/without'"
    [ "$status" -eq 0 ]
    [ "$output" = "${BATS_TEST_TMPDIR}/without/PROJECT_PLAN.md" ]
}

@test "plan-resolve: the in-flight directive of a worktree is its own copy, of a plain file none" {
    for sh in bash zsh; do
        run _resolve_in "$sh" "_borg_plan_inflight '${BATS_TEST_TMPDIR}/with'"
        [ "$status" -eq 0 ]
        [ "$output" = "$(cd -P "${BATS_TEST_TMPDIR}/with" && pwd -P)/$DIRECTIVE" ]
    done
    run _resolve_in bash "_borg_plan_inflight '${BATS_TEST_TMPDIR}/without'"
    [ -z "$output" ]
    printf 'own\n' > "${BATS_TEST_TMPDIR}/without/PROJECT_PLAN.md"
    run _resolve_in bash "_borg_plan_inflight '${BATS_TEST_TMPDIR}/without'"
    [ -z "$output" ]
}

@test "pre-commit-remind: a worktree whose branch has the directive gets the assimilate reminder" {
    run bash -c "jq -nc --arg cwd '${BATS_TEST_TMPDIR}/with' \
        '{tool_input: {command: \"git commit -m x\"}, cwd: \$cwd}' | bash '$REMIND'"
    [ "$status" -eq 0 ]
    printf '%s' "$output" | grep -q 'borg-assimilate'
    run bash -c "jq -nc --arg cwd '${BATS_TEST_TMPDIR}/without' \
        '{tool_input: {command: \"git commit -m x\"}, cwd: \$cwd}' | bash '$REMIND'"
    [ "$status" -eq 0 ]
    printf '%s' "$output" | grep -q 'simplify'
    if printf '%s' "$output" | grep -q 'borg-assimilate'; then false; fi
}
