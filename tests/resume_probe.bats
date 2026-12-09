#!/usr/bin/env bats
# borg-resume probe (slice S0c): sample `claude -p /usage` through the absolute claude binary, parse the session
# percentage, cache it. The command is stubbed (BORG_RESUME_USAGE_CMD or a stub claude); no real quota is spent.

load test_helper/setup

setup() {
    setup_temp_dirs
    export BORG_RESUME_DIR="${BATS_TEST_TMPDIR}/resume"
    export BORG_RESUME_LIBDIR="${BATS_TEST_DIRNAME}/../lib/borg"
    BR="${BATS_TEST_DIRNAME}/../bin/borg-resume"
    STUBDIR="${BATS_TEST_TMPDIR}/stub"
    mkdir -p "$STUBDIR"
    cat >"$STUBDIR/claude" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG"
printf 'ENV USER=%s NSH=%s NSR=%s\n' "$USER" "$BORG_NO_SESSION_HOOKS" "$BORG_NO_SPEND_RECORD" >> "$STUB_LOG"
[ -n "$USER" ] || exit 0
printf 'Current session: 37%% used · resets 4pm (America/Denver)\nCurrent week (all models): 12%% used\n'
STUB
    chmod +x "$STUBDIR/claude"
    export STUB_LOG="${BATS_TEST_TMPDIR}/stub.log"
    unset BORG_RESUME_USAGE_CMD BORG_CLAUDE_BIN
}

@test "probe prints the session percent from a stub claude and exits 0" {
    BORG_CLAUDE_BIN="$STUBDIR/claude" run "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "37" ]
    grep -q -- "-p /usage" "$STUB_LOG"
}

@test "probe works under env -i with a minimal PATH and no TMUX" {
    run env -i PATH=/usr/bin:/bin HOME="$BATS_TEST_TMPDIR" BORG_RESUME_DIR="$BORG_RESUME_DIR" \
        BORG_RESUME_LIBDIR="$BORG_RESUME_LIBDIR" BORG_CLAUDE_BIN="$STUBDIR/claude" STUB_LOG="$STUB_LOG" "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "37" ]
    grep -Eq '^ENV USER=[^ ]+ NSH=1 NSR=1$' "$STUB_LOG"
}

@test "an unset USER is self-healed and the no-hooks/no-spend flags reach the child" {
    run env -u USER BORG_CLAUDE_BIN="$STUBDIR/claude" "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "37" ]
    grep -Eq '^ENV USER=[^ ]+ NSH=1 NSR=1$' "$STUB_LOG"
}

@test "a hung claude is killed at the timeout and the probe fails closed" {
    printf '#!/bin/sh\nexec sleep 30\n' >"$STUBDIR/hang"
    chmod +x "$STUBDIR/hang"
    BORG_RESUME_PROBE_TIMEOUT=1 BORG_CLAUDE_BIN="$STUBDIR/hang" run "$BR" probe
    [ "$status" -ne 0 ]
    [[ "$output" == *"timed out"* ]] || false
    [ ! -f "$BORG_RESUME_DIR/usage-probe.json" ]
}

@test "BORG_RESUME_USAGE_CMD is ignored without BORG_RESUME_DIR" {
    run env -u BORG_RESUME_DIR HOME="$BATS_TEST_TMPDIR/h" BORG_CLAUDE_BIN="$STUBDIR/claude" \
        BORG_RESUME_USAGE_CMD='printf "Current session: 99%% used\n"' "$BR" probe
    [ "$output" != "99" ]
}

@test "BORG_RESUME_USAGE_CMD stubs the sampler" {
    BORG_RESUME_USAGE_CMD='printf "Current session: 0%% used\n"' run "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "0" ]
}

@test "a second probe inside 120s reads the cache and does not call claude again" {
    BORG_CLAUDE_BIN="$STUBDIR/claude" run "$BR" probe
    BORG_CLAUDE_BIN="$STUBDIR/claude" run "$BR" probe
    [ "$output" = "37" ]
    [ "$(grep -c -- "-p /usage" "$STUB_LOG")" = "1" ]
    [ -f "$BORG_RESUME_DIR/usage-probe.json" ]
    run jq -e '.session_pct == 37 and (.at | type == "number")' "$BORG_RESUME_DIR/usage-probe.json"
    [ "$status" -eq 0 ]
}

@test "a stale cache is refreshed" {
    BORG_CLAUDE_BIN="$STUBDIR/claude" "$BR" probe
    jq '.at = 1' "$BORG_RESUME_DIR/usage-probe.json" >"$BATS_TEST_TMPDIR/c.json"
    mv "$BATS_TEST_TMPDIR/c.json" "$BORG_RESUME_DIR/usage-probe.json"
    BORG_CLAUDE_BIN="$STUBDIR/claude" run "$BR" probe
    [ "$output" = "37" ]
    [ "$(grep -c -- "-p /usage" "$STUB_LOG")" = "2" ]
}

@test "missing claude binary fails non-zero with a clear message" {
    run env -i PATH=/usr/bin:/bin HOME="$BATS_TEST_TMPDIR" BORG_CLAUDE_SEARCH_DIRS="$BATS_TEST_TMPDIR/none" \
        BORG_RESUME_DIR="$BORG_RESUME_DIR" BORG_RESUME_LIBDIR="$BORG_RESUME_LIBDIR" "$BR" probe
    [ "$status" -ne 0 ]
    [[ "$output" == *"claude binary not found"* ]]
}

@test "unparseable output fails non-zero and is not cached" {
    BORG_RESUME_USAGE_CMD="echo nothing useful" run "$BR" probe
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not parse"* ]] || false
    [ ! -f "$BORG_RESUME_DIR/usage-probe.json" ]
}

@test "claude exiting non-zero fails with a clear message" {
    BORG_RESUME_USAGE_CMD="exit 3" run "$BR" probe
    [ "$status" -ne 0 ]
    [[ "$output" == *"exited"* ]]
}

@test "a subscription fixture still parses the session percent" {
    BORG_RESUME_USAGE_CMD="cat ${BATS_TEST_DIRNAME}/fixtures/usage-output.txt" run "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "21" ]
}

@test "a cost-style /usage (no session line) is the unmetered state, exit 0" {
    BORG_RESUME_USAGE_CMD="cat ${BATS_TEST_DIRNAME}/fixtures/usage-output-unmetered.txt" run "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "unmetered" ]
}

@test "unmetered is cached for the TTL so the claude call is not repeated" {
    printf '#!/bin/sh\nprintf x >> "$STUB_LOG"\ncat "%s"\n' "${BATS_TEST_DIRNAME}/fixtures/usage-output-unmetered.txt" >"$STUBDIR/claude"
    BORG_CLAUDE_BIN="$STUBDIR/claude" run "$BR" probe
    BORG_CLAUDE_BIN="$STUBDIR/claude" run "$BR" probe
    [ "$output" = "unmetered" ]
    [ "$(cat "$STUB_LOG")" = "x" ]
}

@test "a cost summary that also has a session line is a normal reading" {
    BORG_RESUME_USAGE_CMD="printf 'Total cost: \$1\nCurrent session: 9%% used\n'" run "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "9" ]
}

@test "neither shape (garbage, empty) still fails" {
    BORG_RESUME_USAGE_CMD="echo Total duration of nothing" run "$BR" probe
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not parse"* ]] || false
    BORG_RESUME_USAGE_CMD="true" run "$BR" probe
    [ "$status" -ne 0 ]
}

# ─── #465: shape-driven parse, one fixture per shape seen in the wild ───────────────────────────────────────────
@test "probe parses the 2.1.300 fixture and the legacy fixture by shape" {
    F="${BATS_TEST_DIRNAME}/fixtures"
    BORG_RESUME_USAGE_CMD="cat '$F/usage-output-2.1.300.txt'" run "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "5" ]
    rm -f "$BORG_RESUME_DIR/usage-probe.json"
    BORG_RESUME_USAGE_CMD="cat '$F/usage-output.txt'" run "$BR" probe
    [ "$output" = "21" ]
}

@test "probe on the limits-breakdown shape with no statusline reading fails loudly (blind), not UNKNOWN" {
    F="${BATS_TEST_DIRNAME}/fixtures"
    BORG_USAGE_RATELIMITS_FILE="${BATS_TEST_TMPDIR}/none.json" BORG_RESUME_USAGE_CMD="cat '$F/usage-output-limits-breakdown.txt'" run "$BR" probe
    [ "$status" -ne 0 ]
    [[ "$output" == *"limits-breakdown"*"blind"* ]]
}

@test "probe on the limits-breakdown shape uses a fresh statusline reading" {
    F="${BATS_TEST_DIRNAME}/fixtures"
    printf '{"five_hour_pct":61,"at":%s}\n' "$(date +%s)" > "${BATS_TEST_TMPDIR}/rl.json"
    BORG_USAGE_RATELIMITS_FILE="${BATS_TEST_TMPDIR}/rl.json" BORG_RESUME_USAGE_CMD="cat '$F/usage-output-limits-breakdown.txt'" run "$BR" probe
    [ "$status" -eq 0 ]
    [ "$output" = "61" ]
}

@test "probe on an unrecognized shape fails naming the shape problem" {
    BORG_RESUME_USAGE_CMD="echo hello" run "$BR" probe
    [ "$status" -ne 0 ]
    [[ "$output" == *"unrecognized /usage output shape"* ]]
}
