#!/usr/bin/env bats
# scripts/release-gate.sh (#536): plugin content may not change under an already-released VERSION unless the PR
# carries the `unreleased` label. Each case builds a throwaway git repo with a copy of build-plugin.sh.

load test_helper/setup

GATE="${BATS_TEST_DIRNAME}/../scripts/release-gate.sh"
BUILD="${BATS_TEST_DIRNAME}/../scripts/build-plugin.sh"

setup() {
    setup_temp_dirs
    R="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "$R/scripts" "$R/hooks" "$R/skills/x" "$R/docs"
    cp "$BUILD" "$R/scripts/build-plugin.sh"
    echo 0.9.14 > "$R/VERSION"
    echo a > "$R/hooks/bash-guard.sh"
    echo a > "$R/hooks/borg-cortex-restore.sh"
    echo a > "$R/skills/x/SKILL.md"
    echo a > "$R/docs/note.md"
    git -C "$R" init -q -b main
    git -C "$R" config user.email t@t
    git -C "$R" config user.name t
    git -C "$R" add -A
    git -C "$R" commit -q -m base
    git -C "$R" tag v0.9.14
    git -C "$R" checkout -q -b pr
}

# The wrapper always judges its own repository, so the cases that judge the throwaway repo $R call the module
# the wrapper runs, from the real checkout, with RELEASE_GATE_ROOT pointing at $R.
gate() {
    (cd "${BATS_TEST_DIRNAME}/.." && RELEASE_GATE_ROOT="$R" python3 -m borg_core.release_gate.cli "$@")
}

commit_file() { # <path> <content>
    mkdir -p "$(dirname "$R/$1")"
    echo "$2" > "$R/$1"
    git -C "$R" add -A
    git -C "$R" commit -q -m change
}

# Moves main to VERSION $1 (tagged v$1 when $2 is "tag") and restarts the pr branch from it.
set_base() { # <version> [tag]
    git -C "$R" checkout -q main
    echo "$1" > "$R/VERSION"
    git -C "$R" commit -q -am "base $1"
    [[ "${2:-}" == tag ]] && git -C "$R" tag "v$1"
    git -C "$R" checkout -q -B pr main
}

@test "paths: every hook and lib file build-plugin.sh names is listed, and the skills and agents globs" {
    run gate paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/borg-nanoprobe-guard.sh"* ]] || false
    [[ "$output" == *"lib/borg-hooks.sh"* ]] || false
    [[ "$output" == *"lib/reaper.sh"* ]] || false
    [[ "$output" == *"skills/*/**"* ]] || false
    [[ "$output" == *"agents/*.md"* ]]
}

@test "paths: pinned against the real hooks directory (drift fails here)" {
    files="$("$GATE" paths | grep -E '^(hooks|lib)/')"
    [ -n "$files" ]
    for f in $files; do
        [ -f "${BATS_TEST_DIRNAME}/../$f" ]
    done
    run "$GATE" paths
    [[ "$output" != *"borg-cortex-restore.sh"* ]]
}

@test "paths: complete against a real build (every packaged hook's source is listed)" {
    out="${BATS_TEST_TMPDIR}/built"
    PLUGIN_DIR_OVERRIDE="$out" run "$BUILD"
    [ "$status" -eq 0 ]
    run "$GATE" paths
    listed="$output"
    n=0
    for f in "$out"/hooks/*.sh; do
        [[ "$listed" == *"hooks/${f##*/}"* ]] || false
        n=$((n + 1))
    done
    [ "$n" -gt 10 ]
    for lib in borg-hooks.sh reaper.sh; do
        [[ "$listed" == *"lib/$lib"* ]] || false
    done
}

@test "plugin hook change at the released version fails with the two remedies" {
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"hooks/bash-guard.sh"* ]] || false
    [[ "$output" == *"head VERSION 0.9.14 is not greater than base VERSION 0.9.14"* ]] || false
    [[ "$output" == *"Bump VERSION"* ]] || false
    [[ "$output" == *"'unreleased'"* ]] || false
    [[ "$output" == *"Main after 0.9.14 (unreleased)"* ]]
}

@test "skills change at the released version fails" {
    commit_file skills/x/SKILL.md b
    run gate check main pr ""
    [ "$status" -eq 1 ]
}

@test "the unreleased label lets it through" {
    commit_file hooks/bash-guard.sh b
    run gate check main pr "bug,unreleased"
    [ "$status" -eq 0 ]
}

@test "a VERSION bump past the tag passes" {
    commit_file hooks/bash-guard.sh b
    commit_file VERSION 0.9.15
    run gate check main pr ""
    [ "$status" -eq 0 ]
}

@test "a hook that build-plugin.sh does not package does not trip the gate" {
    commit_file hooks/borg-cortex-restore.sh b
    run gate check main pr ""
    [ "$status" -eq 0 ]
}

@test "docs-only change passes" {
    commit_file docs/note.md b
    run gate check main pr ""
    [ "$status" -eq 0 ]
}

@test "a tag on an unrelated older version does not change the verdict" {
    git -C "$R" tag v0.9.9
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"release-gate FAILED"* ]] || false
    [[ "$output" == *"head VERSION 0.9.14 is not greater than base VERSION 0.9.14"* ]] || false
    commit_file VERSION 0.9.15
    run gate check main pr ""
    [ "$status" -eq 0 ]
}

@test "head VERSION equal to base and untagged fails (no pass on tag timing)" {
    git -C "$R" tag -d v0.9.14
    git -C "$R" tag v0.9.9
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"head VERSION 0.9.14 is not greater than base VERSION 0.9.14"* ]]
}

@test "a lower head VERSION fails" {
    commit_file VERSION 0.9.13
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"head VERSION 0.9.13 is not greater than base VERSION 0.9.14"* ]]
}

@test "a suffixed typo of the base VERSION (0.9.14-fix) fails" {
    commit_file VERSION 0.9.14-fix
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
}

@test "a greater head VERSION that is untagged passes" {
    git -C "$R" tag v0.9.9
    git -C "$R" tag v1.0.0
    commit_file VERSION 0.9.15
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"not tagged yet"* ]]
}

@test "a greater head VERSION that is already tagged fails" {
    commit_file VERSION 0.9.15
    git -C "$R" tag v0.9.15
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"v0.9.15 is already tagged"* ]] || false
    [[ "$output" == *"base VERSION 0.9.14"* ]]
}

@test "an rc head VERSION that is already tagged fails" {
    commit_file VERSION 0.9.15-rc1
    git -C "$R" tag v0.9.15-rc1
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"v0.9.15-rc1 is already tagged"* ]]
}

@test "the unreleased label passes whatever the versions and tags say" {
    commit_file VERSION 0.9.13
    commit_file hooks/bash-guard.sh b
    run gate check main pr "unreleased"
    [ "$status" -eq 0 ]
}

@test "a VERSION that is not semver fails closed, naming it" {
    commit_file VERSION 0.9.x
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"not a semver"* ]]
}

@test "a clone with no tags at all fails closed, naming the step" {
    git -C "$R" tag -d v0.9.14
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"release-gate FAILED: no v* tags in this clone"* ]] || false
    [[ "$output" == *"fetch tags"* ]]
}

@test "an empty VERSION fails closed, naming the step" {
    commit_file hooks/bash-guard.sh b
    commit_file VERSION ""
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"release-gate FAILED: VERSION"* ]] || false
    [[ "$output" == *"is empty"* ]]
}

@test "a missing build-plugin.sh fails closed, naming the step" {
    rm "$R/scripts/build-plugin.sh"
    commit_file skills/x/SKILL.md b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"derive plugin paths"* ]] || false
    run gate paths
    [ "$status" -ne 0 ]
}

@test "a build-plugin.sh that yields no hook paths fails closed, naming the step" {
    printf '#!/usr/bin/env bash\necho nothing\n' > "$R/scripts/build-plugin.sh"
    commit_file skills/x/SKILL.md b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"derive plugin paths"* ]]
}

@test "an unreachable BASE_SHA fails closed, naming the step" {
    commit_file hooks/bash-guard.sh b
    run gate check deadbeefdeadbeefdeadbeefdeadbeefdeadbeef pr ""
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not diff"* ]]
}

@test "an unreadable VERSION at HEAD fails closed, naming the step" {
    git -C "$R" rm -q VERSION
    commit_file hooks/bash-guard.sh b
    run gate check main pr ""
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not read VERSION"* ]]
}

@test "a VERSION that is not semver does not fail a PR that touches no plugin content" {
    commit_file VERSION 0.9.x
    commit_file docs/note.md b
    run gate check main pr ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"no plugin content changed"* ]]
}

@test "the unreleased label passes without reading VERSION" {
    commit_file VERSION 0.9.x
    commit_file hooks/bash-guard.sh b
    run gate check main pr "unreleased"
    [ "$status" -eq 0 ]
}

@test "a top-level skills/README.md is not plugin content" {
    commit_file skills/README.md b
    run gate check main pr ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"no plugin content changed"* ]]
}

@test "a skills/<name>/ dir without SKILL.md, or a dotfile inside a skill, is not plugin content" {
    commit_file skills/draft/notes.md b
    commit_file skills/x/.hidden b
    run gate check main pr ""
    [ "$status" -eq 0 ]
}

@test "a file inside skills/<name>/ and a deeper reference file trip the gate" {
    commit_file skills/x/references/deep.md b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"skills/x/references/deep.md"* ]]
}

@test "an agents/ file build-plugin.sh does not ship passes; a shipped agents/<x>.md trips" {
    commit_file agents/notes.txt b
    commit_file agents/sub/deep.md b
    run gate check main pr ""
    [ "$status" -eq 0 ]
    commit_file agents/borg-nanoprobe.md b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"agents/borg-nanoprobe.md"* ]]
}

@test "the packaged-source list is read from HEAD, not the working tree" {
    git -C "$R" checkout -q -b head2
    commit_file hooks/bash-guard.sh b
    printf '#!/usr/bin/env bash\n_b "$HOOKS_SRC/other.sh"\n' > "$R/scripts/build-plugin.sh"
    run gate check main head2 ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"hooks/bash-guard.sh"* ]]
}

@test "paths: every lib file inlined into a real build is listed" {
    out="${BATS_TEST_TMPDIR}/built-lib"
    PLUGIN_DIR_OVERRIDE="$out" run "$BUILD"
    [ "$status" -eq 0 ]
    run "$GATE" paths
    listed="$output"
    n=0
    for src in "${BATS_TEST_DIRNAME}"/../lib/*.sh; do
        fn="$(grep -m1 -E "^[a-z_]+\(\) \{" "$src" || true)"
        [ -n "$fn" ] || continue
        if grep -qF -- "$fn" "$out"/hooks/*.sh; then
            [[ "$listed" == *"lib/${src##*/}"* ]] || false
            n=$((n + 1))
        fi
    done
    [ "$n" -ge 2 ]
}

@test "check with missing arguments prints usage and exits 2" {
    run "$GATE" check
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]] || false
    run gate check main
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]]
}

@test "the workflow runs only on PRs into main (a stacked PR is not judged against its parent's VERSION)" {
    wf="${BATS_TEST_DIRNAME}/../.github/workflows/release-gate.yml"
    run grep -E '^  pull_request:$' -A3 "$wf"
    [ "$status" -eq 0 ]
    [[ "$output" == *"    branches: [main]"* ]]
}

@test "release-gate.sh and its test keep every line within 120 columns" {
    run awk 'length($0) > 120 { print FILENAME ":" FNR ": " length($0) }' "$GATE" "${BATS_TEST_FILENAME}"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "a file moved out of a skill (rename) still trips the gate, through the source path" {
    git -C "$R" checkout -q main
    commit_file skills/x/references/a.md "$(printf "same text %s\n" 1 2 3 4 5 6 7 8)"
    git -C "$R" checkout -q -B pr main
    mkdir -p "$R/skills/archive"
    git -C "$R" mv skills/x/references/a.md skills/archive/a.md
    git -C "$R" commit -q -m archive
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"skills/x/references/a.md"* ]]
}

@test "retiring a whole skill by rename trips the gate" {
    git -C "$R" mv skills/x skills/_retired_x
    git -C "$R" commit -q -m retire
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"skills/x/SKILL.md"* ]]
}

@test "run from inside another repository it still judges its own repository" {
    other="${BATS_TEST_TMPDIR}/other"
    mkdir -p "$other"
    git -C "$other" init -q -b main
    cd "$other"
    run "$GATE" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/borg-nanoprobe-guard.sh"* ]]
}

@test "bash release-gate.sh from inside scripts/ finds the repository (no slash in the script path)" {
    cd "${BATS_TEST_DIRNAME}/../scripts"
    run bash release-gate.sh paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/borg-nanoprobe-guard.sh"* ]]
}

@test "the workflow also runs when a PR is retargeted (edited), so a base change gets a run" {
    wf="${BATS_TEST_DIRNAME}/../.github/workflows/release-gate.yml"
    run grep -E "^    types: " "$wf"
    [ "$status" -eq 0 ]
    [[ "$output" == *"edited"* ]]
}

@test "check with an empty BASE or HEAD prints usage and exits 2 (an empty ref must never mean the working tree)" {
    commit_file hooks/bash-guard.sh b
    run gate check "" pr ""
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]] || false
    run gate check main "" ""
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]]
}

@test "a build-plugin.sh that yields no lib paths fails closed, naming the step" {
    printf '#!/usr/bin/env bash\n_b "$HOOKS_SRC/bash-guard.sh"\n' > "$R/scripts/build-plugin.sh"
    commit_file skills/x/SKILL.md b
    run gate check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"no \$LIB_SRC/<file> found"* ]]
}

@test "a CDPATH naming a directory with its own scripts/ never redirects the wrapper" {
    mkdir -p "${BATS_TEST_TMPDIR}/cdp/scripts"
    cd "${BATS_TEST_DIRNAME}/.."
    CDPATH="${BATS_TEST_TMPDIR}/cdp" run scripts/release-gate.sh paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/borg-nanoprobe-guard.sh"* ]] || false
    [[ "$output" != *"cdp"* ]]
}

@test "a BASE or HEAD starting with a dash, or an extra argument, is usage exit 2" {
    run gate check "--output=${BATS_TEST_TMPDIR}/pwned" pr ""
    [ "$status" -eq 2 ]
    [ ! -e "${BATS_TEST_TMPDIR}/pwned" ]
    run gate check main -h ""
    [ "$status" -eq 2 ]
    run gate paths extra
    [ "$status" -eq 2 ]
    run gate check main pr "" extra
    [ "$status" -eq 2 ]
}

@test "an agents/ dotfile is not plugin content (build-plugin.sh's bash glob skips it)" {
    commit_file agents/.draft.md b
    run gate check main pr ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"no plugin content changed"* ]]
}

@test "a skills lookup that git cannot answer fails closed instead of dropping the skill" {
    commit_file skills/x/SKILL.md b
    run gate check main nope-ref ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"release-gate FAILED"* ]]
}

@test "run from a directory holding another borg_core, the wrapper still runs its own gate" {
    decoy="${BATS_TEST_TMPDIR}/decoy"
    mkdir -p "$decoy/borg_core/release_gate"
    touch "$decoy/borg_core/__init__.py" "$decoy/borg_core/release_gate/__init__.py"
    printf 'print("DECOY RAN")\n' > "$decoy/borg_core/release_gate/cli.py"
    cd "$decoy"
    run "$GATE" paths
    [ "$status" -eq 0 ]
    [[ "$output" != *"DECOY"* ]] || false
    [[ "$output" == *"hooks/borg-nanoprobe-guard.sh"* ]]
}

@test "an inherited RELEASE_GATE_ROOT never redirects the wrapper to another repository" {
    printf '#!/usr/bin/env bash\n_b "$HOOKS_SRC/only-in-r.sh"\n' > "$R/scripts/build-plugin.sh"
    RELEASE_GATE_ROOT="$R" run "$GATE" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/borg-nanoprobe-guard.sh"* ]] || false
    [[ "$output" != *"only-in-r.sh"* ]]
}

@test "the workflow runs the gate code from the BASE commit and judges the PR head, never pull_request_target" {
    wf="${BATS_TEST_DIRNAME}/../.github/workflows/release-gate.yml"
    run grep -c 'uses: actions/checkout' "$wf"
    [ "$output" = "1" ]
    run grep -F 'ref: ${{ github.event.pull_request.base.sha }}' "$wf"
    [ "$status" -eq 0 ]
    run grep -F 'refs/pull/${PR_NUMBER}/head' "$wf"
    [ "$status" -eq 0 ]
    run grep -E '^\s*[^#]*pull_request_target' "$wf"
    [ "$status" -ne 0 ]
}

@test "the workflow says in the job log when the base has no gate yet and the PR's own copy runs" {
    wf="${BATS_TEST_DIRNAME}/../.github/workflows/release-gate.yml"
    run grep -F 'BOOTSTRAP: neither base' "$wf"
    [ "$status" -eq 0 ]
    run grep -F 'git checkout -q --detach "$HEAD_SHA"' "$wf"
    [ "$status" -eq 0 ]
}

# --- #578: which gate code the workflow runs when the event base predates the gate -------------------------------

# Runs the real `run:` block of the workflow's gate step (extracted, not copied) in a clone whose checkout is the event
# base. Layout: origin main = base commit B plus (when $1 is "main-has-gate") a gate commit; the PR head H branches
# from B and carries a gate only when $2 is "head-has-gate"; $3 is "base-has-gate" to give B itself a gate.
run_gate_step() { # <main-has-gate|no-main-gate> <head-has-gate|no-head-gate> [base-has-gate]
    local wf="${BATS_TEST_DIRNAME}/../.github/workflows/release-gate.yml" o="${BATS_TEST_TMPDIR}/origin"
    local w="${BATS_TEST_TMPDIR}/work" step="${BATS_TEST_TMPDIR}/gate-step.sh"
    awk '/- name: Plugin content needs/ {f=1} f && /run: \|/ {r=1; next} r {sub(/^ {10}/, ""); print}' \
        "$wf" > "$step"
    mkdir -p "$o"
    git -C "$o" init -q -b main
    git -C "$o" config user.email t@t
    git -C "$o" config user.name t
    echo x > "$o/README"
    if [[ "${3:-}" == base-has-gate ]]; then add_stub_gate "$o"; fi
    git -C "$o" add -A
    git -C "$o" commit -q -m base
    BASE="$(git -C "$o" rev-parse HEAD)"
    git -C "$o" checkout -q -b pr
    if [[ "$2" == head-has-gate ]]; then add_stub_gate "$o"; else echo h > "$o/h"; fi
    git -C "$o" add -A
    git -C "$o" commit -q --allow-empty -m head
    HEAD_SHA="$(git -C "$o" rev-parse HEAD)"
    git -C "$o" checkout -q main
    if [[ "$1" == main-has-gate ]]; then
        add_stub_gate "$o"
        git -C "$o" add -A
        git -C "$o" commit -q --allow-empty -m gate
    fi
    git clone -q "$o" "$w"
    git -C "$w" checkout -q --detach "$BASE"
    run bash -c 'cd "$1" && BASE_SHA="$2" HEAD_SHA="$3" LABELS="" bash "$4"' _ "$w" "$BASE" "$HEAD_SHA" "$step"
}

add_stub_gate() { # <repo>
    mkdir -p "$1/scripts" "$1/borg_core/release_gate"
    printf '#!/usr/bin/env bash\necho "stub gate from $(git rev-parse HEAD) args: $*"\n' > "$1/scripts/release-gate.sh"
    chmod +x "$1/scripts/release-gate.sh"
    echo "" > "$1/borg_core/release_gate/cli.py"
}

@test "workflow step: a base without the gate runs current origin/main's gate, not the PR's missing copy (#578)" {
    run_gate_step main-has-gate no-head-gate
    [ "$status" -eq 0 ]
    [[ "$output" == *"current origin/main"* ]] || false
    [[ "$output" == *"stub gate from "* ]] || false
    [[ "$output" != *"BOOTSTRAP"* ]]
}

@test "workflow step: main's gate wins over the PR's own copy when the base predates the gate (#578)" {
    run_gate_step main-has-gate head-has-gate
    [ "$status" -eq 0 ]
    [[ "$output" == *"current origin/main"* ]]
}

@test "workflow step: only when main has no gate either does the PR's own copy run, with the BOOTSTRAP line (#578)" {
    run_gate_step no-main-gate head-has-gate
    [ "$status" -eq 0 ]
    [[ "$output" == *"BOOTSTRAP"* ]] || false
    [[ "$output" == *"stub gate from ${HEAD_SHA}"* ]]
}

@test "workflow step: no gate anywhere fails with a message, not exit 127 (#578)" {
    run_gate_step no-main-gate no-head-gate
    [ "$status" -eq 1 ]
    [[ "$output" == *"no release gate to run"* ]]
}

@test "workflow step: a base that has the gate runs the base's own gate (#578)" {
    run_gate_step main-has-gate head-has-gate base-has-gate
    [ "$status" -eq 0 ]
    [[ "$output" == *"from the base commit"* ]] || false
    [[ "$output" == *"stub gate from ${BASE}"* ]]
}
