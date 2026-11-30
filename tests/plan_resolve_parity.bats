#!/usr/bin/env bats
# Twin parity: lib/plan-resolve.sh (bash and zsh) and borg_core/plan_resolve.py answer the same question, so one table
# of cases runs through all three and every row must agree. hooks/CLAUDE.md names the precedent: a twin with no parity
# check drifts (the shell `_borg_phys_path` printed `<abs>/name/name` for a bare name while Python returned `name`).
#
# Each row builds a real repository, then asks `resolve` (the plan path, "" for none) and `inflight` (the physical
# directive path, "" for none) of both implementations. The expected value is stated per row, so two implementations
# that agree on a wrong answer still fail.

load test_helper/setup

LIB="${BATS_TEST_DIRNAME}/../lib/plan-resolve.sh"
CORE_ROOT="${BATS_TEST_DIRNAME}/.."
DIRECTIVE="docs/plans/directives/2026-11-01-thing.md"
FINISHED="docs/plans/assimilated/2026-10-01-done.md"

setup() {
    setup_temp_dirs
    MAIN="${BATS_TEST_TMPDIR}/main"
    mkdir -p "$MAIN/docs/plans/directives" "$MAIN/docs/plans/assimilated"
    git -C "$MAIN" init -q -b main
    printf '# plan\n' > "$MAIN/$DIRECTIVE"
    printf '# done\n' > "$MAIN/$FINISHED"
    printf 'hello\n' > "$MAIN/README.md"
    git -C "$MAIN" add -A
    git -C "$MAIN" commit -q -m first
}

_py() {
    PYTHONSAFEPATH=1 PYTHONPATH="$CORE_ROOT" python3 -c '
import sys
from borg_core import plan_resolve
plan = plan_resolve.resolve_plan(sys.argv[1])
print("R:" + (str(plan) if plan is not None else ""))
print("I:" + plan_resolve.inflight_directive(sys.argv[1]))
' "$1"
}

_sh() {
    local shell="$1" root="$2"
    "$shell" -c "source '$LIB'; r=\$(_borg_plan_resolve '$root') || r=''; i=\$(_borg_plan_inflight '$root'); \
        printf 'R:%s\nI:%s\n' \"\$r\" \"\$i\""
}

# Assert bash, zsh and Python agree on `root`, and that the answer is `want_r` (relative to root, "" for none)
# and `want_i` (an absolute physical path, "" for none).
_agree() {
    local root="$1" want_r="$2" want_i="$3" expect py shout
    expect=$(printf 'R:%s\nI:%s' "${want_r:+$root/$want_r}" "$want_i")
    py=$(_py "$root")
    [ "$py" = "$expect" ] || { echo "python: [$py] want [$expect]"; return 1; }
    for sh in bash zsh; do
        shout=$(_sh "$sh" "$root")
        [ "$shout" = "$expect" ] || { echo "$sh: [$shout] want [$expect]"; return 1; }
    done
}

_phys() { (cd -P "$1" && pwd -P); }

@test "parity: a live relative link" {
    ln -s "$DIRECTIVE" "$MAIN/PROJECT_PLAN.md"
    _agree "$MAIN" "PROJECT_PLAN.md" "$(_phys "$MAIN")/$DIRECTIVE"
}

@test "parity: an absolute link" {
    ln -s "$MAIN/$DIRECTIVE" "$MAIN/PROJECT_PLAN.md"
    _agree "$MAIN" "PROJECT_PLAN.md" "$(_phys "$MAIN")/$DIRECTIVE"
}

@test "parity: a dangling link is returned as is and is no in-flight directive" {
    ln -s docs/plans/directives/gone.md "$MAIN/PROJECT_PLAN.md"
    _agree "$MAIN" "PROJECT_PLAN.md" "$(_phys "$MAIN")/docs/plans/directives/gone.md"
}

@test "parity: a link into docs/plans/assimilated/ is no plan (relative, absolute and ./)" {
    ln -s "$FINISHED" "$MAIN/PROJECT_PLAN.md"
    _agree "$MAIN" "" ""
    rm "$MAIN/PROJECT_PLAN.md"
    ln -s "$MAIN/$FINISHED" "$MAIN/PROJECT_PLAN.md"
    _agree "$MAIN" "" ""
    rm "$MAIN/PROJECT_PLAN.md"
    ln -s "./$FINISHED" "$MAIN/PROJECT_PLAN.md"
    _agree "$MAIN" "" ""
}

@test "parity: no plan" {
    _agree "$MAIN" "" ""
}

@test "parity: a plain PROJECT_PLAN.md is its own plan, not an in-flight directive" {
    printf '# plain\n' > "$MAIN/PROJECT_PLAN.md"
    _agree "$MAIN" "PROJECT_PLAN.md" ""
}

@test "parity: a linked worktree falls back to the main checkout's link" {
    git -C "$MAIN" worktree add -q -b with "${BATS_TEST_TMPDIR}/with" main
    ln -s "$DIRECTIVE" "$MAIN/PROJECT_PLAN.md"
    local wt="${BATS_TEST_TMPDIR}/with"
    _agree "$wt" "$DIRECTIVE" "$(_phys "$wt")/$DIRECTIVE"
}

@test "parity: a linked worktree whose branch lacks the directive has no plan" {
    git -C "$MAIN" rm -q "$DIRECTIVE"
    git -C "$MAIN" commit -q -m drop
    git -C "$MAIN" worktree add -q -b bare "${BATS_TEST_TMPDIR}/bare" main
    ln -s "$DIRECTIVE" "$MAIN/PROJECT_PLAN.md"
    _agree "${BATS_TEST_TMPDIR}/bare" "" ""
}

@test "parity: a main link naming .. is rejected in a linked worktree" {
    git -C "$MAIN" worktree add -q -b with "${BATS_TEST_TMPDIR}/with" main
    ln -s "docs/plans/../plans/directives/2026-11-01-thing.md" "$MAIN/PROJECT_PLAN.md"
    _agree "${BATS_TEST_TMPDIR}/with" "" ""
    rm "$MAIN/PROJECT_PLAN.md"
    ln -s "../elsewhere/plan.md" "$MAIN/PROJECT_PLAN.md"
    _agree "${BATS_TEST_TMPDIR}/with" "" ""
}

@test "parity: a linked worktree whose main link is into assimilated/ has no plan" {
    git -C "$MAIN" worktree add -q -b with "${BATS_TEST_TMPDIR}/with" main
    ln -s "$FINISHED" "$MAIN/PROJECT_PLAN.md"
    _agree "${BATS_TEST_TMPDIR}/with" "" ""
}

@test "parity: _borg_phys_path of a bare directory name is the name, as Python's physical_path" {
    mkdir -p "${BATS_TEST_TMPDIR}/cwd/name"
    local py sh_out
    py=$(cd "${BATS_TEST_TMPDIR}/cwd" && PYTHONSAFEPATH=1 PYTHONPATH="$CORE_ROOT" python3 -c '
from borg_core import plan_resolve
print(plan_resolve.physical_path("name"))')
    [ "$py" = "name" ]
    for sh in bash zsh; do
        sh_out=$(cd "${BATS_TEST_TMPDIR}/cwd" && "$sh" -c "source '$LIB'; _borg_phys_path name")
        [ "$sh_out" = "$py" ] || { echo "$sh: [$sh_out]"; return 1; }
    done
}

@test "parity: _borg_phys_path of a rooted name and of a symlinked directory agree with Python" {
    mkdir -p "${BATS_TEST_TMPDIR}/real"
    ln -s real "${BATS_TEST_TMPDIR}/alias"
    local given py sh_out
    for given in "/name" "${BATS_TEST_TMPDIR}/alias/file.md" "${BATS_TEST_TMPDIR}/missing/file.md"; do
        py=$(PYTHONSAFEPATH=1 PYTHONPATH="$CORE_ROOT" python3 -c '
import sys
from borg_core import plan_resolve
print(plan_resolve.physical_path(sys.argv[1]), end="")' "$given")
        for sh in bash zsh; do
            sh_out=$("$sh" -c "source '$LIB'; _borg_phys_path '$given'")
            [ "$sh_out" = "$py" ] || { echo "$sh on $given: [$sh_out] want [$py]"; return 1; }
        done
    done
}

@test "parity: whitespace around the gitdir value in a linked worktree's .git file is ignored by all three" {
    git -C "$MAIN" worktree add -q -b with "${BATS_TEST_TMPDIR}/with" main
    ln -s "$DIRECTIVE" "$MAIN/PROJECT_PLAN.md"
    local wt="${BATS_TEST_TMPDIR}/with" line
    IFS= read -r line < "$wt/.git"
    printf 'gitdir:\t  %s  \n' "${line#gitdir: }" > "$wt/.git"
    _agree "$wt" "$DIRECTIVE" "$(_phys "$wt")/$DIRECTIVE"
}

# The copyable-target rule (what `drone feature` may link into a new worktree, and the resolver's linked-worktree
# fallback) lives in `_borg_plan_copy_target` / `copyable_target`: one row per raw target, all three must agree.
_copy_py() {
    PYTHONSAFEPATH=1 PYTHONPATH="$CORE_ROOT" python3 -c '
import sys
from borg_core import plan_resolve
print(plan_resolve.copyable_target(sys.argv[1]), end="")
' "$1"
}

_copy_sh() {
    "$1" -c "source '$LIB'; if _borg_plan_copy_target \"\$1\"; then printf '%s' \"\$_borg_plan_copied\"; fi" _ "$2"
}

@test "parity: the copyable link target rule agrees in bash, zsh and Python" {
    local raw want sh got
    while IFS='|' read -r raw want; do
        got=$(_copy_py "$raw")
        [ "$got" = "$want" ] || { echo "python: [$raw] -> [$got] want [$want]"; return 1; }
        for sh in bash zsh; do
            got=$(_copy_sh "$sh" "$raw")
            [ "$got" = "$want" ] || { echo "$sh: [$raw] -> [$got] want [$want]"; return 1; }
        done
    done <<'ROWS'
docs/plans/directives/a.md|docs/plans/directives/a.md
./docs/plans/directives/a.md|docs/plans/directives/a.md
docs/plans/assimilated/a.md|
/abs/docs/plans/directives/a.md|
docs/plans/../../etc/x.md|
README.md|
docs/other/a.md|
|
ROWS
}

@test "drone feature's link helper uses the shared rule: a target outside docs/plans/ is not copied" {
    ln -s README.md "$MAIN/PROJECT_PLAN.md"
    run bash -c "source '$LIB'; _borg_plan_link_target '$MAIN'"
    [ -z "$output" ]
    rm "$MAIN/PROJECT_PLAN.md"
    ln -s "$DIRECTIVE" "$MAIN/PROJECT_PLAN.md"
    run bash -c "source '$LIB'; _borg_plan_link_target '$MAIN'"
    [ "$output" = "$DIRECTIVE" ]
}
