#!/usr/bin/env bats
# #576: under macOS bash 3.2 a failing non-final `[[ ]]` does not fail a bats test, so a false assertion goes
# green locally. Two guards, both Tier 1: scripts/lint-bats.sh flags the shape, and `make test-bats` prefers a
# bash >= 5 when one is installed. The selection tests use a fake `bats` and fake bash binaries on PATH, so they
# need no real bash 5 and give the same verdict on every machine.

ROOT="${BATS_TEST_DIRNAME}/.."
LINT="$ROOT/scripts/lint-bats.sh"

# One bats file holding the given body inside a single @test.
planted() {
    printf '#!/usr/bin/env bats\n@test "planted" {\n%s\n}\n' "$1" | sed 's/@@/[[/' > "$BATS_TEST_TMPDIR/planted.bats"
}

# A scratch dir with the real Makefile, a one-file tests/ dir and a fake `bats` that reports which bash it would
# have run under (the `bash` first on PATH) plus its stdin, so selection is observable without running a suite.
scratch() {
    SCRATCH="$BATS_TEST_TMPDIR/mk"
    mkdir -p "$SCRATCH/bin" "$SCRATCH/tests"
    cp "$ROOT/Makefile" "$SCRATCH/Makefile"
    touch "$SCRATCH/tests/a.bats"
    printf '#!/bin/sh\necho "bats-bash: $(command -v bash)"\necho "bats-first-bash-says: $(bash -c "echo fake")"\n' \
        > "$SCRATCH/bin/bats"
    chmod +x "$SCRATCH/bin/bats"
}

# A fake bash that claims major version $2, at $1.
fake_bash() {
    printf '#!/bin/sh\necho "%s"\n' "$2" > "$1"
    chmod +x "$1"
}

@test "lint-bats: a planted non-final bare [[ ]] is flagged with file:line and the lint exits 1" {
    planted '    run true
    @@ "$output" == *"x"* ]]
    [ "$status" -eq 0 ]'
    run sh "$LINT" "$BATS_TEST_TMPDIR/planted.bats"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q 'planted.bats:4: bare \[\[ \]\]'
    echo "$output" | grep -q '1 hit'
}

@test "lint-bats: a bare [[ ]] that is the last command of its test is allowed" {
    planted '    run true
    @@ "$output" == "" ]]'
    run sh "$LINT" "$BATS_TEST_TMPDIR/planted.bats"
    [ "$status" -eq 0 ]
}

@test "lint-bats: [[ ]] with || false, [ ], grep -q and an if condition are all allowed mid-test" {
    planted '    run true
    @@ "$output" == "" ]] || false
    [ -z "$output" ]
    if @@ "$status" -eq 0 ]]; then
        true
    fi
    echo x | grep -q x
    [ "$status" -eq 0 ]'
    run sh "$LINT" "$BATS_TEST_TMPDIR/planted.bats"
    [ "$status" -eq 0 ]
}

@test "lint-bats: only the non-final one of two consecutive bare [[ ]] lines is flagged" {
    planted '    @@ 1 == 1 ]]
    @@ 2 == 2 ]]'
    run sh "$LINT" "$BATS_TEST_TMPDIR/planted.bats"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q 'planted.bats:3:'
    ! echo "$output" | grep -q 'planted.bats:4:'
}

@test "lint-bats: a [[ ]] in a helper function outside any @test is not this lint's concern" {
    printf '#!/usr/bin/env bats\nhelper() {\n    [[ 1 == 2 ]]\n    true\n}\n' > "$BATS_TEST_TMPDIR/h.bats"
    run sh "$LINT" "$BATS_TEST_TMPDIR/h.bats"
    [ "$status" -eq 0 ]
}

@test "lint-bats: the whole tests/ tree is clean, and make lint-bats runs the same check" {
    run make -C "$ROOT" --no-print-directory lint-bats
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "lint-bats: make lint runs lint-bats, and CI's lint job runs make lint-bats" {
    run awk '/^lint:/ {p=1; next} /^[A-Za-z0-9_.-]+:/ {p=0} p' "$ROOT/Makefile"
    echo "$output" | grep -q 'lint-bats || rc=1'
    grep -q 'run: make lint-bats$' "$ROOT/.github/workflows/test.yml"
}

@test "test-bats: a bash 5 candidate is put first on PATH for bats" {
    scratch
    fake_bash "$SCRATCH/bin/bash5" 5
    run env PATH="$SCRATCH/bin:$PATH" make -C "$SCRATCH" --no-print-directory test-bats BATS_BASH_CANDIDATES="$SCRATCH/bin/bash5"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q 'bats-bash: .*/bash$'
    echo "$output" | grep -q 'bats-first-bash-says: 5'
    ! echo "$output" | grep -q 'no bash 5 found'
}

@test "test-bats: a candidate older than 5 is skipped, the next one that is 5 or newer wins" {
    scratch
    fake_bash "$SCRATCH/bin/bash3" 3
    fake_bash "$SCRATCH/bin/bash7" 7
    run env PATH="$SCRATCH/bin:$PATH" make -C "$SCRATCH" --no-print-directory test-bats \
        BATS_BASH_CANDIDATES="$SCRATCH/bin/bash3 $SCRATCH/bin/missing $SCRATCH/bin/bash7"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q 'bats-first-bash-says: 7'
}

@test "test-bats: with no bash 5 it still runs bats and prints one notice line on stderr" {
    scratch
    fake_bash "$SCRATCH/bin/bash3" 3
    run env PATH="$SCRATCH/bin:$PATH" make -C "$SCRATCH" --no-print-directory test-bats BATS_BASH_CANDIDATES="$SCRATCH/bin/bash3"
    [ "$status" -eq 0 ]
    [ "$(echo "$output" | grep -c 'no bash 5 found')" -eq 1 ]
    echo "$output" | grep -q 'bats-bash: '
}

@test "test-bats: bats still gets stdin closed" {
    scratch
    printf '#!/bin/sh\nif read -r line; then echo "stdin-open"; else echo "stdin-closed"; fi\n' > "$SCRATCH/bin/bats"
    run env PATH="$SCRATCH/bin:$PATH" make -C "$SCRATCH" --no-print-directory test-bats BATS_BASH_CANDIDATES=/nonexistent
    echo "$output" | grep -q 'stdin-closed'
}
