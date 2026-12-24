#!/usr/bin/env bats
# `borg canary --claude <binary>` (bin/borg-canary): the gate on Claude Code CLI upgrades.
# Everything is synthetic. The candidate and launcher binaries are stubs that print a version, the changelog is a
# file:// fixture, the offline suite is a stub command, and live probes are skipped (CI=1). No network, no claude.

setup() {
    BIN="${BATS_TEST_DIRNAME}/../bin/borg-canary"
    FX="${BATS_TEST_DIRNAME}/fixtures/canary"
    export BORG_CANARY_LOG_DIR="${BATS_TEST_TMPDIR}/canary"
    export BORG_CANARY_TERMS_FILE="${FX}/terms.txt"
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-clean.md"
    export BORG_CANARY_TEST_CMD="true"
    export BORG_CANARY_ACKS_FILE="${BATS_TEST_TMPDIR}/acks.tsv"
    printf '# empty ledger\n' >"$BORG_CANARY_ACKS_FILE"
    export CI=1
    unset BORG_CANARY_LIVE
    mkdir -p "${BATS_TEST_TMPDIR}/bin"
    make_claude "${BATS_TEST_TMPDIR}/bin/cand" "2.1.330"
    make_claude "${BATS_TEST_TMPDIR}/bin/launcher" "2.1.326"
    export BORG_CANARY_LAUNCHER="${BATS_TEST_TMPDIR}/bin/launcher"
}

# Ledger fingerprint of a changelog line: first 16 hex of the sha256 of the line text, as the changelog prints it.
fp() {
    printf '%s' "$1" | shasum -a 256 | cut -c1-16
}

# Usage: ack <version> <line text> <resolution> <reason>   (appends a ledger row)
ack() {
    printf '%s\t%s\t%s\t%s\n' "$1" "$(fp "$2")" "$3" "$4" >>"$BORG_CANARY_ACKS_FILE"
}

BARE_LINE="- Removed the \`--bare\` flag from print mode"
SEND_LINE="- Deprecated \`SendMessage\` in favor of a new tool"

make_claude() {
    printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$2" >"$1"
    chmod +x "$1"
}

@test "clean changelog in range: exit 0, PASS line for the changelog" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS changelog"* ]] || false
    [[ "$output" != *"FAIL"* ]]
}

@test "hit on a canary term in range: exit non-zero, FAIL prints the matching lines" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]] || false
    [[ "$output" == *"Removed the \`--bare\` flag"* ]] || false
    [[ "$output" == *"Deprecated \`SendMessage\`"* ]]
}

@test "a hit at or below the current version is out of range" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [[ "$output" != *"CronCreate"* ]]
}

@test "a canary term on a line with no removal keyword is not flagged" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [[ "$output" != *"Mentioned"* ]]
}

@test "unreachable changelog: FAIL, exit non-zero" {
    export BORG_CANARY_CHANGELOG_URL="file://${BATS_TEST_TMPDIR}/nope.md"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]] || false
    [[ "$output" == *"unreachable"* ]]
}

@test "launcher version cannot be read: FAIL, never a silent pass" {
    export BORG_CANARY_LAUNCHER="${BATS_TEST_TMPDIR}/bin/missing"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]]
}

@test "failing offline suite: FAIL line, exit non-zero" {
    export BORG_CANARY_TEST_CMD="false"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL offline-tests"* ]]
}

@test "passing offline suite: PASS line" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [[ "$output" == *"PASS offline-tests"* ]]
}

@test "live probes print SKIP in CI and do not fail the run" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP probe-sessionstart"* ]] || false
    [[ "$output" == *"SKIP probe-handback"* ]] || false
    [[ "$output" == *"SKIP probe-statusline"* ]]
}

@test "BORG_CANARY_LIVE=0 skips live probes outside CI too" {
    unset CI
    export BORG_CANARY_LIVE=0
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP probe-sessionstart"* ]]
}

@test "one line per check, each starting PASS, FAIL or SKIP" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "${#lines[@]}" -eq 5 ]
    for l in "${lines[@]}"; do
        [[ "$l" =~ ^(PASS|FAIL|SKIP)\  ]]
    done
}

@test "the report is also written to <log dir>/<version>.log" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ -f "${BORG_CANARY_LOG_DIR}/2.1.330.log" ]
    [ "$(cat "${BORG_CANARY_LOG_DIR}/2.1.330.log")" = "$output" ]
}

@test "a failing run still writes its log" {
    export BORG_CANARY_TEST_CMD="false"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    grep -q "FAIL offline-tests" "${BORG_CANARY_LOG_DIR}/2.1.330.log"
}

@test "missing --claude: usage error, non-zero" {
    run "$BIN"
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage"* ]]
}

@test "candidate that is not executable: non-zero" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/nonexistent"
    [ "$status" -ne 0 ]
}

@test "the seeded canary list names every term from the recommendation" {
    export BORG_CANARY_TERMS_FILE="${BATS_TEST_DIRNAME}/../config/canary-terms.txt"
    for t in CronCreate SendMessage ListAgents SubagentHandback last_assistant_message PreCompact PreToolUse rate_limits \
        --bare --max-budget-usd --resume "claude plugin eval" "Workflow tool" /simplify /code-review; do
        grep -qxF -- "$t" "$BORG_CANARY_TERMS_FILE"
    done
}

@test "borg canary routes to the bin, with BORG_CANARY_BIN as the override" {
    command -v zsh >/dev/null || skip "zsh not installed"
    export BORG_CANARY_BIN="$BIN"
    run zsh "${BATS_TEST_DIRNAME}/../borg.zsh" canary --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS changelog"* ]]
}

@test "statusline probe never answers the trust prompt: no keys sent, FAIL names the folder" {
    unset CI
    export BORG_CANARY_LIVE=1
    export BORG_CANARY_PROBE_TIMEOUT=4
    export TMUX_CALLS="${BATS_TEST_TMPDIR}/tmux-calls"
    : >"$TMUX_CALLS"
    cat >"${BATS_TEST_TMPDIR}/bin/tmux" <<'STUB'
#!/bin/sh
echo "$*" >>"$TMUX_CALLS"
case "$1" in
    capture-pane) echo "Do you trust this folder?"; echo "1. Yes, proceed" ;;
esac
exit 0
STUB
    chmod +x "${BATS_TEST_TMPDIR}/bin/tmux"
    PATH="${BATS_TEST_TMPDIR}/bin:$PATH" run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    report="$output"
    run grep "send-keys" "$TMUX_CALLS"
    [ "$status" -ne 0 ]
    grep -q "kill-session" "$TMUX_CALLS"
    [[ "$report" == *"FAIL probe-statusline"*"${BORG_CANARY_LOG_DIR}/probe-cwd"* ]] || false
    [[ "$report" == *"trust"* ]]
}

# ---- acknowledgement ledger -------------------------------------------------------------------------------------

@test "ledger: every flagged line acked: PASS, exit 0, lines reported as acknowledged with the reason" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    ack 2.1.330 "$BARE_LINE" fixed "borg-canary no longer passes --bare"
    ack 2.1.327 "$SEND_LINE" not-affected "borg never calls SendMessage"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS changelog"* ]] || false
    [[ "$output" == *"acknowledged"* ]] || false
    [[ "$output" == *"borg never calls SendMessage"* ]] || false
    [[ "$output" != *"FAIL"* ]]
}

@test "ledger: one line unacked: FAIL lists only the unacked line" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    ack 2.1.330 "$BARE_LINE" fixed "borg-canary no longer passes --bare"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]] || false
    [[ "$output" == *"Deprecated \`SendMessage\`"* ]] || false
    [[ "$output" == *"1 unacknowledged"* ]] || false
    [[ "$output" != *"Removed the"* ]]
}

@test "ledger: a line whose text changed no longer matches its ack and FAILs" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    ack 2.1.330 "$BARE_LINE" fixed "r"
    ack 2.1.327 "- Deprecated \`SendMessage\` in favour of an old tool" not-affected "r"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]] || false
    [[ "$output" == *"Deprecated \`SendMessage\`"* ]]
}

@test "ledger: an ack is keyed by version too: the right text under another version does not match" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    ack 2.1.330 "$BARE_LINE" fixed "r"
    ack 2.1.329 "$SEND_LINE" not-affected "r"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]]
}

@test "ledger: comments and blank lines are ignored" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    printf '\n# note\n\n' >>"$BORG_CANARY_ACKS_FILE"
    ack 2.1.330 "$BARE_LINE" fixed "r"
    ack 2.1.327 "$SEND_LINE" not-affected "r"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -eq 0 ]
}

@test "ledger: an unknown resolution fails loudly, naming the row" {
    export BORG_CANARY_CHANGELOG_URL="file://${FX}/changelog-hit.md"
    ack 2.1.330 "$BARE_LINE" ignored "r"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]] || false
    [[ "$output" == *"malformed"* ]] || false
    [[ "$output" == *"line 2"* ]]
}

@test "ledger: a row with no reason fails loudly" {
    printf '2.1.330\t%s\tfixed\t\n' "$(fp "$BARE_LINE")" >>"$BORG_CANARY_ACKS_FILE"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"malformed"* ]]
}

@test "ledger: a row with too few columns fails loudly even when the changelog is clean" {
    printf '2.1.330\tdeadbeefdeadbeef\tfixed\n' >>"$BORG_CANARY_ACKS_FILE"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]] || false
    [[ "$output" == *"malformed"* ]]
}

@test "ledger: a bad fingerprint or version fails loudly" {
    printf '2.1.330\tnothex\tfixed\tr\n' >>"$BORG_CANARY_ACKS_FILE"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"malformed"* ]]
}

@test "ledger: a missing ledger file is a FAIL, never a silent empty ledger" {
    export BORG_CANARY_ACKS_FILE="${BATS_TEST_TMPDIR}/nope.tsv"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL changelog"* ]] || false
    [[ "$output" == *"ledger"* ]]
}

@test "the committed ledger passes the canary's own row validation" {
    export BORG_CANARY_ACKS_FILE="${BATS_TEST_DIRNAME}/../config/canary-acks.tsv"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [[ "$output" != *"malformed"* ]] || false
    [[ "$output" != *"ledger not found"* ]] || false
    [ "$status" -eq 0 ]
}

# ---- --gate-hash: a digest of the verdict inputs other than the candidate -------------------------------------------

# A throwaway git repo as BORG_HOME, so HEAD can move without touching the real checkout.
make_home() {
    export BORG_HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "$BORG_HOME"
    git -C "$BORG_HOME" init -q
    git -C "$BORG_HOME" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m one
}

gate_hash() {
    "$BIN" --gate-hash 2>"${BATS_TEST_TMPDIR}/gate.err"
}

@test "gate-hash: one line of 64 lowercase hex, exit 0, no candidate needed" {
    make_home
    run gate_hash
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "$output" =~ ^[0-9a-f]{64}$ ]] || false
    [ ! -s "${BATS_TEST_TMPDIR}/gate.err" ]
}

@test "gate-hash: stable when nothing changes" {
    make_home
    a="$(gate_hash)"
    b="$(gate_hash)"
    [ "$a" = "$b" ]
}

@test "gate-hash: changes when the ledger changes" {
    make_home
    a="$(gate_hash)"
    ack 2.1.330 "$BARE_LINE" fixed "changed"
    b="$(gate_hash)"
    [ "$a" != "$b" ]
}

@test "gate-hash: changes when the terms file changes" {
    make_home
    cp "$BORG_CANARY_TERMS_FILE" "${BATS_TEST_TMPDIR}/terms.txt"
    export BORG_CANARY_TERMS_FILE="${BATS_TEST_TMPDIR}/terms.txt"
    a="$(gate_hash)"
    printf 'newterm\n' >>"$BORG_CANARY_TERMS_FILE"
    b="$(gate_hash)"
    [ "$a" != "$b" ]
}

@test "gate-hash: changes when HEAD of BORG_HOME moves" {
    make_home
    a="$(gate_hash)"
    git -C "$BORG_HOME" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m two
    b="$(gate_hash)"
    [ "$a" != "$b" ]
}

@test "gate-hash: a missing input still prints a hash, with a warning on stderr" {
    make_home
    export BORG_CANARY_ACKS_FILE="${BATS_TEST_TMPDIR}/nope.tsv"
    run gate_hash
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^[0-9a-f]{64}$ ]] || false
    grep -q "nope.tsv" "${BATS_TEST_TMPDIR}/gate.err"
}

@test "gate-hash: a missing file hashes like an empty one" {
    make_home
    : >"${BATS_TEST_TMPDIR}/empty.tsv"
    export BORG_CANARY_ACKS_FILE="${BATS_TEST_TMPDIR}/empty.tsv"
    a="$(gate_hash)"
    export BORG_CANARY_ACKS_FILE="${BATS_TEST_TMPDIR}/nope.tsv"
    b="$(gate_hash)"
    [ "$a" = "$b" ]
}

@test "gate-hash: a BORG_HOME with no HEAD still prints a hash and warns" {
    export BORG_HOME="${BATS_TEST_TMPDIR}/nogit"
    mkdir -p "$BORG_HOME"
    run gate_hash
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^[0-9a-f]{64}$ ]] || false
    grep -qi "HEAD" "${BATS_TEST_TMPDIR}/gate.err"
}

# A stub suite that prints bats TAP output for two failing files and exits 1.
tap_stub() {
    cat >"${BATS_TEST_TMPDIR}/suite.sh" <<'STUB'
echo "1..4"
echo "ok 1 fine"
echo "not ok 2 first broken"
echo "# (in test file tests/alpha.bats, line 7)"
echo "#   \`false' failed"
echo "not ok 3 second broken"
echo "# (in test file tests/alpha.bats, line 12)"
echo "not ok 4 third broken"
echo "# (in test file tests/beta.bats, line 3)"
exit 1
STUB
    export BORG_CANARY_TEST_CMD="bash ${BATS_TEST_TMPDIR}/suite.sh"
}

@test "failing offline suite: the report lists every failing test with its bats file" {
    tap_stub
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$status" -ne 0 ]
    [[ "$output" == *"failing test: tests/alpha.bats: first broken"* ]] || false
    [[ "$output" == *"failing test: tests/alpha.bats: second broken"* ]] || false
    [[ "$output" == *"failing test: tests/beta.bats: third broken"* ]] || false
    [[ "$output" == *"failing bats files: tests/alpha.bats tests/beta.bats"* ]] || false
}

@test "failing offline suite: the existing 5-line tail is kept" {
    tap_stub
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [[ "$output" == *"(in test file tests/beta.bats, line 3)"* ]] || false
}

@test "failing offline suite: more than 20 failing tests print 20 and a +N more line" {
    cat >"${BATS_TEST_TMPDIR}/suite.sh" <<'STUB'
for i in $(seq 1 25); do
    echo "not ok $i broken $i"
    echo "# (in test file tests/f$i.bats, line 1)"
done
exit 1
STUB
    export BORG_CANARY_TEST_CMD="bash ${BATS_TEST_TMPDIR}/suite.sh"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [ "$(printf '%s\n' "$output" | grep -c 'failing test: ')" -eq 20 ]
    [[ "$output" == *"+5 more failing test(s)"* ]] || false
}

@test "failing offline suite with no TAP failures: no failing-test lines" {
    export BORG_CANARY_TEST_CMD="echo make exploded; exit 2"
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [[ "$output" == *"FAIL offline-tests: offline suite exited 2"* ]] || false
    [[ "$output" != *"failing test:"* ]] || false
    [[ "$output" != *"failing bats files"* ]] || false
}

@test "passing offline suite: the report line is exactly the old one" {
    run "$BIN" --claude "${BATS_TEST_TMPDIR}/bin/cand"
    [[ "$output" == *"PASS offline-tests: offline suite passed"* ]] || false
    [[ "$output" != *"failing"* ]] || false
}
