#!/usr/bin/env bats
# `borg plan <verb>`: the plan helpers a skill calls by name, so a skill never sources a repository-relative lib/ (only
# borg-collective has one) and never needs a command substitution to feed one helper into another. Run from a
# repository that has NO lib/ of its own, which is the case the skills used to get wrong.

load test_helper/setup

BORG="${BATS_TEST_DIRNAME}/../borg.zsh"

setup() {
    setup_temp_dirs
    OTHER="${BATS_TEST_TMPDIR}/other-repo"
    mkdir -p "$OTHER/docs/plans/directives" "$OTHER/docs/plans/assimilated"
    git -C "$OTHER" init -q -b main
    printf '# Plan\n\n- Plan-slug: `2026-11-01-thing`\n' > "$OTHER/docs/plans/directives/2026-11-01-thing.md"
    ln -s docs/plans/directives/2026-11-01-thing.md "$OTHER/PROJECT_PLAN.md"
}

@test "borg plan slug prints the declared slug from a repository with no lib/" {
    [ ! -e "$OTHER/lib" ]
    run zsh "$BORG" plan slug "$OTHER/PROJECT_PLAN.md"
    [ "$status" -eq 0 ]
    [ "$output" = "2026-11-01-thing" ]
}

@test "borg plan slug exits 1 and prints nothing when the plan declares none" {
    printf '# Plan\n' > "$OTHER/docs/plans/directives/bare.md"
    run zsh "$BORG" plan slug "$OTHER/docs/plans/directives/bare.md"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "borg plan children lists the still-parented directives and exits 2 on an empty slug" {
    printf '# Kid\n*Parent plan: 2026-11-01-thing*\n' > "$OTHER/docs/plans/directives/kid.md"
    run zsh "$BORG" plan children "$OTHER/docs/plans/directives" 2026-11-01-thing
    [ "$status" -eq 0 ]
    [ "$output" = "$OTHER/docs/plans/directives/kid.md" ]
    run zsh "$BORG" plan children "$OTHER/docs/plans/directives" ""
    [ "$status" -eq 2 ]
}

@test "borg plan directive prints the directive the plan is, in a repository with no lib/" {
    run zsh "$BORG" plan directive "$OTHER"
    [ "$status" -eq 0 ]
    [ "$output" = "$(cd -P "$OTHER" && pwd -P)/docs/plans/directives/2026-11-01-thing.md" ]
}

@test "borg plan next decides over the directives dir and the shipped plan" {
    run zsh "$BORG" plan next "$OTHER/docs/plans/directives"
    [ "$status" -eq 0 ]
    [ "$output" = "NOOP" ]
}

@test "borg plan next survives zsh NOMATCH on an empty directives dir and on one with only README.md" {
    EMPTY="${BATS_TEST_TMPDIR}/empty-repo"
    mkdir -p "$EMPTY/docs/plans/directives"
    run zsh "$BORG" plan next "$EMPTY/docs/plans/directives"
    [ "$status" -eq 0 ]
    [ "$output" = "NOOP" ]
    printf '# Readme\n' > "$EMPTY/docs/plans/directives/README.md"
    run zsh "$BORG" plan next "$EMPTY/docs/plans/directives"
    [ "$status" -eq 0 ]
    [[ "$output" != *"no matches found"* ]]
    [ -n "$output" ]
}

@test "borg plan unlink-shipped removes the shipped plan's link here and keeps another plan's link" {
    run zsh "$BORG" plan unlink-shipped "$OTHER" some-other-slug
    [ -L "$OTHER/PROJECT_PLAN.md" ]
    run zsh "$BORG" plan unlink-shipped "$OTHER" 2026-11-01-thing
    [ "$status" -eq 0 ]
    [[ "$output" == *"removed "* ]]
    [ ! -L "$OTHER/PROJECT_PLAN.md" ]
}

@test "borg plan with no verb or a missing argument fails with a usage line" {
    run zsh "$BORG" plan
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: borg plan"* ]]
    run zsh "$BORG" plan slug
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: borg plan slug"* ]]
}
