#!/usr/bin/env bats
# bin/borg-canary-proof <candidate> <report> <scratch>: the one proof command the canary fix worker may run.
# It reads the failed canary report and proves, offline and against its OWN repository (never the caller's
# BORG_HOME), what the report says failed: the changelog check, and the failing bats files the report names.
# A probe-* failure is never run live; it is reported as confirmable only by the live canary after merge.
# The "repository" is a fixture built from copies of the real scripts. No network, no real claude.

setup() {
    REAL="${BATS_TEST_DIRNAME}/.."
    FIX="${BATS_TEST_TMPDIR}/fixrepo"
    SC="${BATS_TEST_TMPDIR}/scratch"
    mkdir -p "$FIX/bin" "$FIX/config" "$FIX/tests" "$SC" "${BATS_TEST_TMPDIR}/stubs"
    cp "$REAL/bin/borg-canary" "$REAL/bin/borg-canary-proof" "$FIX/bin/"
    printf 'frobnicate\n' >"$FIX/config/canary-terms.txt"
    printf '# header\n' >"$FIX/config/canary-acks.tsv"
    printf '## 2.1.400\n- Removed frobnicate command\n' >"$SC/CHANGELOG.md"
    export BORG_CANARY_LAUNCHER="${BATS_TEST_TMPDIR}/stubs/launcher"
    printf '#!/bin/sh\necho "2.1.399 (Claude Code)"\n' >"$BORG_CANARY_LAUNCHER"
    chmod +x "$BORG_CANARY_LAUNCHER"
    CAND="${BATS_TEST_TMPDIR}/stubs/cand"
    printf '#!/bin/sh\necho "$@" >>"%s/cand.calls"\necho "2.1.400 (Claude Code)"\n' "${BATS_TEST_TMPDIR}" >"$CAND"
    chmod +x "$CAND"
    # A claude on PATH that records any run: the proof must never start one.
    printf '#!/bin/sh\necho "$@" >>"%s/claude.calls"\necho "2.1.399 (Claude Code)"\n' "${BATS_TEST_TMPDIR}" >"${BATS_TEST_TMPDIR}/stubs/claude"
    chmod +x "${BATS_TEST_TMPDIR}/stubs/claude"
    export PATH="${BATS_TEST_TMPDIR}/stubs:${PATH}"
    REPORT="${BATS_TEST_TMPDIR}/report.log"
    PROOF="$FIX/bin/borg-canary-proof"
}

ack_changelog() {
    local fp
    fp="$(printf '%s' '- Removed frobnicate command' | shasum -a 256 | cut -c1-16)"
    printf '2.1.400\t%s\tnot-affected\tbin/borg-canary has no use of frobnicate\n' "$fp" >>"$FIX/config/canary-acks.tsv"
}

@test "changelog failure still unacknowledged: FAILED, non-zero" {
    printf 'FAIL changelog: 1 unacknowledged line(s)\n    2.1.400: - Removed frobnicate command\n' >"$REPORT"
    run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAILED changelog"* ]] || false
}

@test "changelog failure after the ack row is added: PROVED, exit 0" {
    printf 'FAIL changelog: 1 unacknowledged line(s)\n' >"$REPORT"
    ack_changelog
    run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PROVED changelog"* ]] || false
}

@test "the proof reads the changelog from the scratch copy, not the network" {
    printf 'FAIL changelog: x\n' >"$REPORT"
    run env -u BORG_CANARY_CHANGELOG_URL "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Removed frobnicate command"* ]] || false
}

@test "caller env cannot redirect it: BORG_HOME, ack file, test command and live flag are ignored" {
    printf 'FAIL changelog: x\n' >"$REPORT"
    ack_changelog
    cp "$FIX/config/canary-acks.tsv" "${BATS_TEST_TMPDIR}/other-acks.tsv"
    printf '# header\n' >"$FIX/config/canary-acks.tsv"
    BORG_HOME="$REAL" BORG_CANARY_ACKS_FILE="${BATS_TEST_TMPDIR}/other-acks.tsv" BORG_CANARY_TEST_CMD=true BORG_CANARY_LIVE=1 \
        run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAILED changelog"* ]] || false
    [ ! -f "${BATS_TEST_TMPDIR}/claude.calls" ] || ! grep -q -- '-p' "${BATS_TEST_TMPDIR}/claude.calls"
}

@test "offline-tests: runs only the bats files the report names, with BORG_HOME set to its own repo" {
    cat >"$FIX/tests/named.bats" <<'EOF'
@test "named" {
    printf '%s' "$BORG_HOME" >"$BATS_TEST_DIRNAME/../home.out"
}
EOF
    printf '@test "other" { false; }\n' >"$FIX/tests/other.bats"
    printf 'test-bats:\n\ttouch whole-suite-ran\n' >"$FIX/Makefile"
    printf 'FAIL offline-tests: offline suite exited 1\n    # (in test file tests/named.bats, line 2)\n' >"$REPORT"
    BORG_HOME=/nonexistent run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PROVED offline-tests"* ]] || false
    [ "$(cat "$FIX/home.out")" = "$FIX" ]
    [ ! -f "$FIX/whole-suite-ran" ]
}

@test "offline-tests: a named file that still fails is FAILED" {
    printf '@test "bad" { false; }\n' >"$FIX/tests/bad.bats"
    printf 'FAIL offline-tests: x\n    not ok 1 bad\n    # (in test file tests/bad.bats, line 1)\n' >"$REPORT"
    run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAILED offline-tests"* ]] || false
}

@test "offline-tests naming no bats file: cannot prove, non-zero, says so" {
    printf 'FAIL offline-tests: offline suite exited 2\n    make: *** [test-bats] Error 1\n' >"$REPORT"
    run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -ne 0 ]
    [[ "$output" == *"names no bats file"* ]] || false
}

@test "probe failure: never run live, reported as confirmable only by the live canary after merge" {
    printf 'FAIL probe-sessionstart: SessionStart hook did not fire under -p\n' >"$REPORT"
    BORG_CANARY_LIVE=1 run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -eq 0 ]
    [[ "$output" == *"UNPROVABLE probe-sessionstart"* ]] || false
    [[ "$output" == *"live canary after merge"* ]] || false
    [ ! -f "${BATS_TEST_TMPDIR}/claude.calls" ] || ! grep -q -- '-p' "${BATS_TEST_TMPDIR}/claude.calls"
}

@test "a report with no FAIL line: usage error" {
    printf 'PASS changelog: ok\n' >"$REPORT"
    run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -eq 2 ]
    [[ "$output" == *"no FAIL"* ]] || false
}

@test "offline-tests: runs exactly the files on the report's failing bats files line" {
    printf '@test "a" { true; }\n' >"$FIX/tests/a.bats"
    printf '@test "b" { true; }\n' >"$FIX/tests/b.bats"
    printf '@test "c" { false; }\n' >"$FIX/tests/c.bats"
    printf 'FAIL offline-tests: offline suite exited 1\n    failing test: tests/a.bats: x\n    failing bats files: tests/a.bats tests/b.bats\n    # (in test file tests/c.bats, line 1)\n' >"$REPORT"
    run "$PROOF" "$CAND" "$REPORT" "$SC"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PROVED offline-tests: bats tests/a.bats tests/b.bats passed"* ]] || false
}

@test "offline-tests: a stubbed failing suite's report feeds the proof end to end" {
    printf '@test "bad" { false; }\n' >"$FIX/tests/bad.bats"
    printf '@test "good" { true; }\n' >"$FIX/tests/good.bats"
    printf 'echo "not ok 1 bad"\necho "# (in test file tests/bad.bats, line 1)"\nexit 1\n' >"${BATS_TEST_TMPDIR}/suite.sh"
    BORG_CANARY_LIVE=0 BORG_CANARY_TEST_CMD="bash ${BATS_TEST_TMPDIR}/suite.sh" BORG_CANARY_LOG_DIR="${BATS_TEST_TMPDIR}/logs" \
        BORG_CANARY_CHANGELOG_URL="file://$SC/CHANGELOG.md" BORG_CANARY_ACKS_FILE="$FIX/config/canary-acks.tsv" \
        BORG_CANARY_TERMS_FILE="$FIX/config/canary-terms.txt" "$FIX/bin/borg-canary" --claude "$CAND" >"$REPORT" || true
    grep -q 'failing bats files: tests/bad.bats$' "$REPORT"
    run "$PROOF" "$CAND" "$REPORT" "$SC"
    [[ "$output" == *"FAILED offline-tests: bats tests/bad.bats"* ]] || false
}
