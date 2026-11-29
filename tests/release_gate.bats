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
    export RELEASE_GATE_ROOT="$R"
    git -C "$R" init -q -b main
    git -C "$R" config user.email t@t
    git -C "$R" config user.name t
    git -C "$R" add -A
    git -C "$R" commit -q -m base
    git -C "$R" tag v0.9.14
    git -C "$R" checkout -q -b pr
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
    run "$GATE" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/borg-nanoprobe-guard.sh"* ]] || false
    [[ "$output" == *"lib/borg-hooks.sh"* ]] || false
    [[ "$output" == *"lib/reaper.sh"* ]] || false
    [[ "$output" == *"skills/*/**"* ]] || false
    [[ "$output" == *"agents/*.md"* ]]
}

@test "paths: pinned against the real hooks directory (drift fails here)" {
    export RELEASE_GATE_ROOT="${BATS_TEST_DIRNAME}/.."
    files="$("$GATE" paths | grep -E '^(hooks|lib)/')"
    [ -n "$files" ]
    for f in $files; do
        [ -f "${BATS_TEST_DIRNAME}/../$f" ]
    done
    run "$GATE" paths
    [[ "$output" != *"borg-cortex-restore.sh"* ]]
}

@test "paths: complete against a real build (every packaged hook's source is listed)" {
    export RELEASE_GATE_ROOT="${BATS_TEST_DIRNAME}/.."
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
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"hooks/bash-guard.sh"* ]] || false
    [[ "$output" == *"head VERSION 0.9.14 is not greater than base VERSION 0.9.14"* ]] || false
    [[ "$output" == *"Bump VERSION"* ]] || false
    [[ "$output" == *"'unreleased'"* ]] || false
    [[ "$output" == *"Main after 0.9.14 (unreleased)"* ]]
}

@test "skills change at the released version fails" {
    commit_file skills/x/SKILL.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
}

@test "the unreleased label lets it through" {
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr "bug,unreleased"
    [ "$status" -eq 0 ]
}

@test "a label that merely contains the word does not count" {
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr "not-unreleased"
    [ "$status" -eq 1 ]
}

@test "a VERSION bump past the tag passes" {
    commit_file hooks/bash-guard.sh b
    commit_file VERSION 0.9.15
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "a hook that build-plugin.sh does not package does not trip the gate" {
    commit_file hooks/borg-cortex-restore.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "docs-only change passes" {
    commit_file docs/note.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "a tag on an unrelated older version does not change the verdict" {
    git -C "$R" tag v0.9.9
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"release-gate FAILED"* ]] || false
    [[ "$output" == *"head VERSION 0.9.14 is not greater than base VERSION 0.9.14"* ]]
    commit_file VERSION 0.9.15
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "head VERSION equal to base and untagged fails (no pass on tag timing)" {
    git -C "$R" tag -d v0.9.14
    git -C "$R" tag v0.9.9
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"head VERSION 0.9.14 is not greater than base VERSION 0.9.14"* ]]
}

@test "a lower head VERSION fails" {
    commit_file VERSION 0.9.13
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"head VERSION 0.9.13 is not greater than base VERSION 0.9.14"* ]]
}

@test "a suffixed typo of the base VERSION (0.9.14-fix) fails" {
    commit_file VERSION 0.9.14-fix
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
}

@test "a greater head VERSION that is untagged passes" {
    git -C "$R" tag v0.9.9
    git -C "$R" tag v1.0.0
    commit_file VERSION 0.9.15
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"not tagged yet"* ]]
}

@test "a greater head VERSION that is already tagged fails" {
    commit_file VERSION 0.9.15
    git -C "$R" tag v0.9.15
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"v0.9.15 is already tagged"* ]] || false
    [[ "$output" == *"base VERSION 0.9.14"* ]]
}

@test "an rc head VERSION that is already tagged fails" {
    commit_file VERSION 0.9.15-rc1
    git -C "$R" tag v0.9.15-rc1
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"v0.9.15-rc1 is already tagged"* ]]
}

@test "an rc lower than its release fails (0.9.14-rc1 under base 0.9.14)" {
    commit_file VERSION 0.9.14-rc1
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"head VERSION 0.9.14-rc1 is not greater than base VERSION 0.9.14"* ]]
}

@test "the release is greater than its rc (base 0.9.15-rc1, head 0.9.15) and passes" {
    set_base 0.9.15-rc1
    commit_file VERSION 0.9.15
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "versions compare numerically per field, not as text (0.9.10 over 0.9.9)" {
    set_base 0.9.9 tag
    commit_file VERSION 0.9.10
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "rc identifiers compare per semver (rc.10 over rc.2, alpha under rc1)" {
    set_base 0.9.15-rc.2
    commit_file VERSION 0.9.15-rc.10
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
    set_base 0.9.15-rc1
    commit_file VERSION 0.9.15-alpha
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
}

@test "the unreleased label passes whatever the versions and tags say" {
    commit_file VERSION 0.9.13
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr "unreleased"
    [ "$status" -eq 0 ]
}

@test "a VERSION that is not semver fails closed, naming it" {
    commit_file VERSION 0.9.x
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"not a semver"* ]]
}

@test "a clone with no tags at all fails closed, naming the step" {
    git -C "$R" tag -d v0.9.14
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"release-gate FAILED: no v* tags in this clone"* ]] || false
    [[ "$output" == *"fetch tags"* ]]
}

@test "an empty VERSION fails closed, naming the step" {
    commit_file hooks/bash-guard.sh b
    commit_file VERSION ""
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"release-gate FAILED: VERSION"* ]] || false
    [[ "$output" == *"is empty"* ]]
}

@test "a missing build-plugin.sh fails closed, naming the step" {
    rm "$R/scripts/build-plugin.sh"
    commit_file skills/x/SKILL.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"derive plugin paths"* ]] || false
    run "$GATE" paths
    [ "$status" -ne 0 ]
}

@test "a build-plugin.sh that yields no hook paths fails closed, naming the step" {
    printf '#!/usr/bin/env bash\necho nothing\n' > "$R/scripts/build-plugin.sh"
    commit_file skills/x/SKILL.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"derive plugin paths"* ]]
}

@test "comment lines in build-plugin.sh add no paths" {
    {
        echo '# old: _build_self_contained_hook "$HOOKS_SRC/old.sh" "$HOOKS_DST/old.sh" 0'
        echo '    # and "$LIB_SRC/gone.sh"'
        echo '_build_self_contained_hook "$HOOKS_SRC/bash-guard.sh" "$HOOKS_DST/bash-guard.sh" 0'
    } > "$R/scripts/build-plugin.sh"
    run "$GATE" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/bash-guard.sh"* ]] || false
    [[ "$output" != *"old.sh"* ]] || false
    [[ "$output" != *"gone.sh"* ]]
}

@test "an unreachable BASE_SHA fails closed, naming the step" {
    commit_file hooks/bash-guard.sh b
    run "$GATE" check deadbeefdeadbeefdeadbeefdeadbeefdeadbeef pr ""
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not diff"* ]]
}

@test "an unreadable VERSION at HEAD fails closed, naming the step" {
    git -C "$R" rm -q VERSION
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not read VERSION"* ]]
}

@test "a VERSION that is not semver does not fail a PR that touches no plugin content" {
    commit_file VERSION 0.9.x
    commit_file docs/note.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"no plugin content changed"* ]]
}

@test "the unreleased label passes without reading VERSION" {
    commit_file VERSION 0.9.x
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr "unreleased"
    [ "$status" -eq 0 ]
}

@test "semver build metadata is accepted and ignored for precedence" {
    set_base 0.10.0+build.1
    commit_file VERSION 0.10.0+build.2
    commit_file hooks/bash-guard.sh b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"not greater than base VERSION 0.10.0+build.1"* ]] || false
    commit_file VERSION 0.10.1+build.1
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "a top-level skills/README.md is not plugin content" {
    commit_file skills/README.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"no plugin content changed"* ]]
}

@test "a skills/<name>/ dir without SKILL.md, or a dotfile inside a skill, is not plugin content" {
    commit_file skills/draft/notes.md b
    commit_file skills/x/.hidden b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
}

@test "a file inside skills/<name>/ and a deeper reference file trip the gate" {
    commit_file skills/x/references/deep.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"skills/x/references/deep.md"* ]]
}

@test "an agents/ file build-plugin.sh does not ship passes; a shipped agents/<x>.md trips" {
    commit_file agents/notes.txt b
    commit_file agents/sub/deep.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 0 ]
    commit_file agents/borg-nanoprobe.md b
    run "$GATE" check main pr ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"agents/borg-nanoprobe.md"* ]]
}

@test "the packaged-source list is read from HEAD, not the working tree" {
    git -C "$R" checkout -q -b head2
    commit_file hooks/bash-guard.sh b
    printf '#!/usr/bin/env bash\n_b "$HOOKS_SRC/other.sh"\n' > "$R/scripts/build-plugin.sh"
    run "$GATE" check main head2 ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"hooks/bash-guard.sh"* ]]
}

@test "braced HOOKS_SRC and LIB_SRC references are listed" {
    {
        echo '_b "${HOOKS_SRC}/bash-guard.sh" "${HOOKS_DST}/bash-guard.sh" 0'
        echo 'x="${LIB_SRC}/newlib.sh"'
        echo 'y="$LIB_SRC/plain.sh"'
    } > "$R/scripts/build-plugin.sh"
    run "$GATE" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"hooks/bash-guard.sh"* ]] || false
    [[ "$output" == *"lib/newlib.sh"* ]] || false
    [[ "$output" == *"lib/plain.sh"* ]]
}

@test "paths: every lib file inlined into a real build is listed" {
    export RELEASE_GATE_ROOT="${BATS_TEST_DIRNAME}/.."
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
    run "$GATE" check main
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]]
}

@test "release-gate.sh and its test keep every line within 120 columns" {
    run awk 'length($0) > 120 { print FILENAME ":" FNR ": " length($0) }' "$GATE" "${BATS_TEST_FILENAME}"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}
