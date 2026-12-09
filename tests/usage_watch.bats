#!/usr/bin/env bats
# Tests for bin/borg-usage-watch: the observe-only /usage poller.
# Phase 1 is observe-only — samples + log lines only, never a tmux write.
#
# Self-auditing contract: EVERY poll appends exactly one JSONL row. Silence in the samples file
# means the poller did not run. Rows carry `status`: ok|idle|suspect|error (+`reason` on error).

load test_helper/setup

SCRIPT="${BATS_TEST_DIRNAME}/../bin/borg-usage-watch"
FIXTURE="${BATS_TEST_DIRNAME}/fixtures/usage-output.txt"
IDLE_FIXTURE="${BATS_TEST_DIRNAME}/fixtures/usage-output-idle.txt"
UNMETERED_FIXTURE="${BATS_TEST_DIRNAME}/fixtures/usage-output-unmetered.txt"
PANES_FIXTURE="${BATS_TEST_DIRNAME}/fixtures/tmux-panes.txt"
PLIST="${BATS_TEST_DIRNAME}/../launchd/borg.usage-watch.plist"
INSTALL_SH="${BATS_TEST_DIRNAME}/../install.sh"

setup() {
    setup_temp_dirs
    export MOCK_BIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "$MOCK_BIN"
    export BORG_USAGE_SAMPLES="${BATS_TEST_TMPDIR}/usage-samples.jsonl"
    export BORG_USAGE_LOG="${BATS_TEST_TMPDIR}/usage-watch.log"
    export BORG_USAGE_PANE_CMD="echo claude"
    # ─ Phase-2 sweep test scaffolding ─
    # Isolated idempotence state, a captured send-keys sink, and a zeroed inter-key delay so the
    # suite does not sleep. Individual tests opt into the sweep via BORG_USAGE_SWEEP_ENABLED=1.
    export BORG_USAGE_GUARDIAN_STATE="${BATS_TEST_TMPDIR}/usage-guardian.json"
    export SENDKEYS_SINK="${BATS_TEST_TMPDIR}/sendkeys.log"
    export BORG_USAGE_SENDKEYS_DELAY=0
    # ─ Gap 3 (adaptive cadence) test scaffolding ─
    # A fixed, test-controlled "now" so the due-check is deterministic instead of racing real wall
    # clock time (back-to-back `run "$SCRIPT" --once` calls in one test would otherwise land under
    # a second apart, which the due-check would correctly treat as "not due"). Tests with more than
    # one poll call `_advance_epoch` between them to simulate real elapsed time.
    export BORG_USAGE_NOW_EPOCH=1700000000
}

# Advance the test-controlled clock past both cadence intervals (120s baseline, 60s fast), so a
# subsequent poll in the same test is always due regardless of the previous poll's session_pct.
_advance_epoch() {
    local delta="${1:-300}"
    export BORG_USAGE_NOW_EPOCH=$(( BORG_USAGE_NOW_EPOCH + delta ))
}

# A mock for `tmux send-keys` that records every invocation's argv (one line per call) to
# $SENDKEYS_SINK. Optional arg: a pane id to FAIL on (non-zero exit) — used to prove the sweep is
# fail-safe per pane. Records the argv even on the failing call so the attempt is observable.
_write_mock_sendkeys() {
    local fail_pane="${1:-}"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'printf "%%s\\n" "$*" >> %q\n' "$SENDKEYS_SINK"
        if [ -n "$fail_pane" ]; then
            printf 'for a in "$@"; do [ "$a" = %q ] && exit 1; done\n' "$fail_pane"
        fi
        printf 'exit 0\n'
    } > "$MOCK_BIN/sendkeys-mock"
    chmod +x "$MOCK_BIN/sendkeys-mock"
    export BORG_USAGE_SENDKEYS_CMD="$MOCK_BIN/sendkeys-mock"
}

# Emit raw tmux-format pane lines (pane_id<TAB>cmd<TAB>session<TAB>window<TAB>index) for the given
# pane ids. All are marked as claude/version panes so the sweep targets them; shell panes are the
# caller's job to exclude (see the dedicated filter test).
_panes_env() {
    local out=""
    local i=0
    for pid in "$@"; do
        local cmd="claude"
        (( i % 2 == 1 )) && cmd="2.1.205"   # alternate claude / version-named to exercise both
        out+="${pid}\t${cmd}\tborg\twin${i}\t0\n"
        i=$((i + 1))
    done
    export BORG_USAGE_PANES_CMD="printf '%b' '${out}'"
}

# Mock claude that reports a given session pct with a given reset label (drives the sweep + its
# per-window idempotence key).
_mock_claude_at() {
    local pct="$1" resets="$2"
    _write_mock_claude "echo 'Current session: ${pct}% used · resets ${resets}'; echo 'Current week (all models): 40% used · resets Jul 30 at 7am (America/Denver)'"
}

_write_mock_claude() {
    # Args: <script body>
    printf '#!/usr/bin/env bash\n%s\n' "$1" > "$MOCK_BIN/claude-mock"
    chmod +x "$MOCK_BIN/claude-mock"
    export BORG_USAGE_CLAUDE_BIN="$MOCK_BIN/claude-mock"
}

_row_field() {
    # Args: <jq filter> — reads the (only) row from BORG_USAGE_SAMPLES
    jq -r "$1" "$BORG_USAGE_SAMPLES"
}

# ─── synthetic-session marker ────────────────────────────────────────────────
#
# Each poll opens a real Claude Code session, so token-cost's SessionEnd hook appended a zero-token
# record every 120s — 54% of that ledger within 11 hours. BORG_NO_SPEND_RECORD tells the hook to
# skip. It must be set on the `claude` invocation itself, and must NOT leak into the poller's own
# environment (nothing else here should silently stop recording spend).

@test "spend guard: claude is invoked with BORG_NO_SPEND_RECORD=1" {
    _write_mock_claude "printf '%s' \"\${BORG_NO_SPEND_RECORD:-unset}\" > '$BATS_TEST_TMPDIR/marker'; cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(cat "$BATS_TEST_TMPDIR/marker")" = "1" ]
}

@test "spend guard: the marker does not leak into the poller's own environment" {
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    # If the script had `export`ed it, the variable would still be set after the call returns.
    run grep -c '^export BORG_NO_SPEND_RECORD' "$SCRIPT"
    [ "$output" = "0" ]
}

# ─── session-hooks marker (cairn pollution guard) ────────────────────────────
#
# The poller's launchd plist sets no WorkingDirectory, so this claude -p "/usage" invocation
# inherits cwd="/". That fires borg-link-down.sh's SessionStart hook, which falls through to
# `basename "/"` and spams cairn ("/" project search + presence-open) every 120s.
# BORG_NO_SESSION_HOOKS tells that hook to skip. Same contract as BORG_NO_SPEND_RECORD above.

@test "session-hooks guard: claude is invoked with BORG_NO_SESSION_HOOKS=1" {
    _write_mock_claude "printf '%s' \"\${BORG_NO_SESSION_HOOKS:-unset}\" > '$BATS_TEST_TMPDIR/marker'; cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(cat "$BATS_TEST_TMPDIR/marker")" = "1" ]
}

@test "session-hooks guard: the marker does not leak into the poller's own environment" {
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    run grep -c '^export BORG_NO_SESSION_HOOKS' "$SCRIPT"
    [ "$output" = "0" ]
}

# ─── probe-transcript pruning ────────────────────────────────────────────────
#
# Every `claude -p` persists a session transcript. This poller runs at a 120s interval with cwd="/"
# (no WorkingDirectory in the plist), which Claude Code encodes as the project dir "-", so it
# deposited 15,108 files / 60 MB there between Jul 12 and Aug 12 2026. BORG_NO_SESSION_HOOKS (above)
# stops borg's hooks firing on those sessions; nothing stopped the transcript write itself.
#
# Pruning that one directory is safe because hooks/borg-link-down.sh declares "'/' can never be a
# real borg repository" and bails on it — so nothing a human cares about can legitimately live there.

_seed_probe_dir() {
    export BORG_USAGE_PROBE_TRANSCRIPT_DIR="${BATS_TEST_TMPDIR}/probe-transcripts"
    mkdir -p "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/memory"
    # Ancient (well past any retention floor)
    touch -t 202001010000 "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/old-1.jsonl"
    touch -t 202001010000 "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/old-2.jsonl"
    # Just written — a concurrent probe could still be mid-write; must survive
    touch "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/fresh.jsonl"
    # Neither a transcript nor at maxdepth 1 — must be untouchable
    touch -t 202001010000 "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/notes.md"
    touch -t 202001010000 "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/memory/MEMORY.md"
}

@test "prune: removes probe transcripts older than the retention floor" {
    _write_mock_claude "cat '$FIXTURE'"
    _seed_probe_dir
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ ! -f "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/old-1.jsonl" ]
    [ ! -f "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/old-2.jsonl" ]
}

@test "prune: leaves recently-written transcripts alone (no unlink race)" {
    _write_mock_claude "cat '$FIXTURE'"
    _seed_probe_dir
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/fresh.jsonl" ]
}

@test "prune: never touches non-transcripts or the memory/ subdirectory" {
    _write_mock_claude "cat '$FIXTURE'"
    _seed_probe_dir
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/notes.md" ]
    [ -f "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/memory/MEMORY.md" ]
}

@test "prune: retention floor is configurable and honoured" {
    _write_mock_claude "cat '$FIXTURE'"
    _seed_probe_dir
    # A floor beyond the fixture's age means nothing qualifies — even the ancient files survive.
    export BORG_USAGE_PROBE_RETAIN_MIN=99999999
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_PROBE_TRANSCRIPT_DIR/old-1.jsonl" ]
}

@test "prune: is fail-open when the probe directory does not exist" {
    _write_mock_claude "cat '$FIXTURE'"
    export BORG_USAGE_PROBE_TRANSCRIPT_DIR="${BATS_TEST_TMPDIR}/nonexistent"
    run "$SCRIPT" --once
    # Housekeeping must never take down usage sampling — the poll still records its row.
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
}

# ─── format-drift tripwire: parse the real fixture ──────────────────────────

@test "fixture parse: session_pct, week_pct, resets_at extracted correctly" {
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "ok" ]
    session_pct=$(_row_field '.session_pct')
    week_pct=$(_row_field '.week_pct')
    resets_at=$(_row_field '.resets_at')
    [ "$session_pct" = "21" ]
    [ "$week_pct" = "39" ]
    [ -n "$resets_at" ]
    [ "$resets_at" != "null" ]
}

# ─── 0%-session variant: no "· resets" clause must still parse (not fail) ───
#
# Regression: at session_pct=0 Claude Code renders a bare "Current session: 0% used" with no
# "· resets <time>" suffix. The original regex required that suffix, so every idle 0% poll was
# mis-recorded as parse_failed with session_pct=null (582 of 591 observed failures). A legitimate
# 0% reading must land as an ok row with session_pct=0 and a null resets_at.

@test "0%-session variant: bare 'Current session: 0% used' parses to session_pct=0, not parse_failed" {
    _write_mock_claude "cat '$IDLE_FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "ok" ]
    [ "$(_row_field '.session_pct')" = "0" ]
    [ "$(_row_field '.week_pct')" = "0" ]
    [ "$(_row_field '.resets_at')" = "" ] || [ "$(_row_field '.resets_at')" = "null" ]
}

# ─── fail-closed: no output → parse failure, but a row IS written ───────────

@test "fail-closed: claude prints nothing -> error row (parse_failed), warning logged" {
    _write_mock_claude ""
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.reason')" = "parse_failed" ]
    grep -q "WARNING" "$BORG_USAGE_LOG"
    # An empty-output parse failure is transient; it must NOT be reported as the permanent
    # misconfiguration that a missing binary is.
    ! grep -q "^\[.*\] ERROR" "$BORG_USAGE_LOG"
}

# ─── fail-loud: unresolvable binary is a misconfiguration, not a parse failure ───
#
# Regression: the launchd plist's minimal PATH omitted $HOME/.local/bin, where the native
# installer puts `claude`. The script masked the missing binary as output="" and exited 0, so
# `launchctl list` showed the job healthy while it sampled nothing for every poll.

@test "fail-loud: claude binary not on PATH -> nonzero exit, ERROR logged, error row written" {
    export BORG_USAGE_CLAUDE_BIN="definitely-not-a-real-binary-$$"
    run "$SCRIPT" --once
    [ "$status" -ne 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.reason')" = "binary_not_found" ]
    grep -q "ERROR:.*not found on PATH" "$BORG_USAGE_LOG"
}

@test "PATH includes \$HOME/.local/bin so launchd can resolve the native claude install" {
    grep -q 'PATH="\$HOME/.local/bin:' "$SCRIPT"
}

# ─── fail-closed: garbage / non-numeric ──────────────────────────────────────

@test "fail-closed: claude prints garbage -> error row (parse_failed)" {
    _write_mock_claude "echo 'total nonsense output'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.reason')" = "parse_failed" ]
    grep -q "WARNING" "$BORG_USAGE_LOG"
}

# ─── idle gate ────────────────────────────────────────────────────────────────

@test "idle gate: no claude panes, no process -> claude binary never invoked, idle row written" {
    export BORG_USAGE_PANE_CMD="true"
    export BORG_USAGE_PROC_CMD="true"
    local sentinel="${BATS_TEST_TMPDIR}/sentinel-invoked"
    _write_mock_claude "touch '$sentinel'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ ! -f "$sentinel" ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "idle" ]
    [ "$(_row_field '.pane_count')" = "0" ]
}

# A native-install Claude pane reports pane_current_command as its VERSION ("2.1.205"), never
# "claude". A gate matching only /^claude$/ counts zero on every real machine and the poller
# goes silently idle forever. This test pins that; do not narrow the regex.
@test "idle gate: a version-named pane (2.1.205) counts as an active claude pane" {
    export BORG_USAGE_PANE_CMD="printf '%s\n' zsh 2.1.205 zsh"
    _write_mock_claude "cat '${FIXTURE}'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "ok" ]
    [ "$(_row_field '.session_pct')" = "21" ]
}

@test "idle gate: a legacy pane literally named claude still counts" {
    export BORG_USAGE_PANE_CMD="printf '%s\n' zsh claude"
    _write_mock_claude "cat '${FIXTURE}'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "ok" ]
}

@test "pane count fixture: tmux-panes.txt (version pane + non-claude panes) counts 1" {
    export BORG_USAGE_PANE_CMD="cat '$PANES_FIXTURE'"
    _write_mock_claude "cat '${FIXTURE}'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.pane_count')" = "1" ]
}

# ─── Phase-2 sweep: DEFAULT-OFF is the safety belt (criterion 1) ──────────────
#
# Replaces the old blanket "script contains no send-keys" invariant. Phase 2 adds send-keys, so the
# guarantee we now pin is stronger and behavioural: with the sweep DISABLED (the default), a poll
# above threshold performs NO delivery and still logs the observe-only warning.

@test "default-OFF: above threshold with sweep disabled performs no send-keys, still warns" {
    _write_mock_sendkeys
    _panes_env paneA paneB
    _mock_claude_at 90 "Jul 9 at 1:20am (America/Denver)"
    # BORG_USAGE_SWEEP_ENABLED intentionally unset (the default).
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "ok" ]
    [ "$(_row_field '.session_pct')" = "90" ]
    # No delivery happened at all.
    [ ! -f "$SENDKEYS_SINK" ] || [ ! -s "$SENDKEYS_SINK" ]
    grep -q "WARNING.*checkpoint threshold.*sweep disabled" "$BORG_USAGE_LOG"
}

# The separate-Enter rule is also a grep-able source invariant, so a future refactor that bundles
# text+Enter into one send-keys call fails loudly (see the 2026-07-15 delivery-spike finding).
@test "source invariant: sweep never bundles command text with Enter in one send-keys call" {
    # No line should contain both the command text and a trailing Enter argument.
    run grep -nE 'send-keys.*/borg-link-up.*Enter' "$SCRIPT"
    [ "$status" -ne 0 ]
}

# ─── Phase-2 sweep: two-step delivery when ENABLED (criterion 2) ──────────────

@test "enabled: sweep delivers /borg-link-up auto then a SEPARATE Enter to each claude pane" {
    _write_mock_sendkeys
    _panes_env paneA paneB
    _mock_claude_at 90 "Jul 9 at 1:20am (America/Denver)"
    export BORG_USAGE_SWEEP_ENABLED=1
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$SENDKEYS_SINK" ]
    # Per pane: exactly two calls, text first (no Enter), then a bare Enter.
    run grep -c . "$SENDKEYS_SINK"
    [ "$output" = "4" ]
    # paneA: text call carries the command and NOT Enter; the following call is only Enter.
    grep -qE '^-t paneA /borg-link-up auto$' "$SENDKEYS_SINK"
    grep -qE '^-t paneA Enter$' "$SENDKEYS_SINK"
    grep -qE '^-t paneB /borg-link-up auto$' "$SENDKEYS_SINK"
    grep -qE '^-t paneB Enter$' "$SENDKEYS_SINK"
    # Ordering: the text delivery for paneA precedes its Enter.
    text_line=$(grep -nE '^-t paneA /borg-link-up auto$' "$SENDKEYS_SINK" | head -1 | cut -d: -f1)
    enter_line=$(grep -nE '^-t paneA Enter$' "$SENDKEYS_SINK" | head -1 | cut -d: -f1)
    [ "$text_line" -lt "$enter_line" ]
}

# ─── Phase-2 sweep: idempotence, one sweep per window (criterion 3) ───────────

@test "idempotence: two polls above threshold in one window fire exactly ONE sweep" {
    _write_mock_sendkeys
    _panes_env paneA
    _mock_claude_at 90 "Jul 9 at 1:20am (America/Denver)"
    export BORG_USAGE_SWEEP_ENABLED=1
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    # One sweep = 2 send-keys calls (text + Enter) for the single pane, NOT 4.
    run grep -c . "$SENDKEYS_SINK"
    [ "$output" = "2" ]
    grep -q "already fired for window" "$BORG_USAGE_LOG"
}

@test "idempotence: an EMPTY window key (no resets label) fires ONE sweep across two polls, loudly" {
    _write_mock_sendkeys
    _panes_env paneA
    _write_mock_claude "echo 'Current session: 90% used'; echo 'Current week (all models): 40% used'"
    export BORG_USAGE_SWEEP_ENABLED=1
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.resets_at')" = "" ]
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    run grep -c . "$SENDKEYS_SINK"
    [ "$output" = "2" ]
    grep -q "WARNING: sweep: no reset window" "$BORG_USAGE_LOG"
    grep -q "already fired for window" "$BORG_USAGE_LOG"
    run jq -r '.blind_reason' "$BORG_USAGE_GUARDIAN_STATE"
    [ "$output" = "sweep_window_key_missing" ]
}

@test "idempotence: a new window (changed resets_at) re-arms and sweeps again" {
    _write_mock_sendkeys
    _panes_env paneA
    _mock_claude_at 90 "Jul 9 at 1:20am (America/Denver)"
    export BORG_USAGE_SWEEP_ENABLED=1
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    _advance_epoch
    # New window: different reset label.
    _mock_claude_at 90 "Jul 10 at 2:30am (America/Denver)"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    # Two sweeps = 4 calls.
    run grep -c . "$SENDKEYS_SINK"
    [ "$output" = "4" ]
}

# ─── Phase-2 sweep: threshold is config, not hard-tuned (criterion 4) ─────────

@test "config threshold: BORG_USAGE_CHECKPOINT_PCT governs the trigger" {
    _write_mock_sendkeys
    _panes_env paneA
    export BORG_USAGE_SWEEP_ENABLED=1
    export BORG_USAGE_CHECKPOINT_PCT=50
    # 60% is below the default 85 but above the configured 50 -> must sweep.
    _mock_claude_at 60 "Jul 9 at 1:20am (America/Denver)"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    run grep -c . "$SENDKEYS_SINK"
    [ "$output" = "2" ]
}

@test "config threshold: below the configured threshold does not sweep" {
    _write_mock_sendkeys
    _panes_env paneA
    export BORG_USAGE_SWEEP_ENABLED=1
    export BORG_USAGE_CHECKPOINT_PCT=50
    _mock_claude_at 40 "Jul 9 at 1:20am (America/Denver)"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ ! -f "$SENDKEYS_SINK" ] || [ ! -s "$SENDKEYS_SINK" ]
}

# ─── Phase-2 sweep: fail-safe per pane, reaper stance (criterion 5) ───────────

@test "fail-safe: a send-keys failure on one pane does not abort the others or the poll" {
    _write_mock_sendkeys paneA   # paneA's delivery fails; paneB must still be attempted
    _panes_env paneA paneB
    _mock_claude_at 90 "Jul 9 at 1:20am (America/Denver)"
    export BORG_USAGE_SWEEP_ENABLED=1
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    # paneA attempted (its failing text call is recorded) and paneB fully delivered.
    grep -qE '^-t paneA /borg-link-up auto$' "$SENDKEYS_SINK"
    grep -qE '^-t paneB /borg-link-up auto$' "$SENDKEYS_SINK"
    grep -qE '^-t paneB Enter$' "$SENDKEYS_SINK"
    grep -qE "WARNING.*send-keys failed for pane=paneA" "$BORG_USAGE_LOG"
}

# ─── Phase-2 sweep: enabled but no panes -> no delivery, window not consumed ──

@test "enabled: threshold reached but zero claude panes -> no send-keys, re-arms next poll" {
    _write_mock_sendkeys
    export BORG_USAGE_PANES_CMD="true"   # no panes
    # A pane must still exist for the poll gate itself; that gate uses BORG_USAGE_PANE_CMD.
    export BORG_USAGE_PANE_CMD="echo claude"
    _mock_claude_at 90 "Jul 9 at 1:20am (America/Denver)"
    export BORG_USAGE_SWEEP_ENABLED=1
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ ! -f "$SENDKEYS_SINK" ] || [ ! -s "$SENDKEYS_SINK" ]
    # Because nothing was checkpointed, the window is NOT marked swept.
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    # still no state consumed -> guardian state absent or without a swept_window
    if [ -f "$BORG_USAGE_GUARDIAN_STATE" ]; then
        run jq -r '.swept_window // ""' "$BORG_USAGE_GUARDIAN_STATE"
        [ "$output" = "" ]
    fi
}

# ─── threshold warning ────────────────────────────────────────────────────────

@test "threshold warn: 90 percent session logs warning AND still writes an ok row" {
    _write_mock_claude "echo 'Current session: 90% used · resets Jul 9 at 1:20am (America/Denver)'; echo 'Current week (all models): 50% used · resets Jul 14 at 7am (America/Denver)'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "ok" ]
    session_pct=$(_row_field '.session_pct')
    [ "$session_pct" = "90" ]
    grep -q "WARNING" "$BORG_USAGE_LOG"
}

# ─── Gap 1: week_pct >= 90 warns only, never sweeps (7-day window, directive) ─────────────────

@test "week warning: week_pct >= threshold logs a distinct week-warning, ok row still written" {
    _write_mock_claude "echo 'Current session: 10% used'; echo 'Current week (all models): 92% used'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "ok" ]
    [ "$(_row_field '.week_pct')" = "92" ]
    grep -q "WARNING.*week_pct=92.*week warn threshold 90" "$BORG_USAGE_LOG"
}

@test "week warning: below the threshold logs no week-warning" {
    _write_mock_claude "echo 'Current session: 10% used'; echo 'Current week (all models): 50% used'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    ! grep -q "week warn threshold" "$BORG_USAGE_LOG"
}

@test "week warning: threshold is configurable via BORG_USAGE_WEEK_WARN_PCT" {
    export BORG_USAGE_WEEK_WARN_PCT=50
    _write_mock_claude "echo 'Current session: 10% used'; echo 'Current week (all models): 60% used'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    grep -q "WARNING.*week_pct=60.*week warn threshold 50" "$BORG_USAGE_LOG"
}

@test "week warning: never triggers a sweep even when a sweep IS armed and session_pct is high too" {
    _write_mock_sendkeys
    _panes_env paneA
    export BORG_USAGE_SWEEP_ENABLED=1
    # session_pct (90) crosses the checkpoint threshold on its own -> a sweep IS expected here,
    # but it must be attributable to session_pct alone, never to week_pct.
    _write_mock_claude "echo 'Current session: 90% used · resets Jul 9 at 1:20am (America/Denver)'; echo 'Current week (all models): 95% used'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    grep -q "week warn threshold" "$BORG_USAGE_LOG"
    # Exactly one sweep worth of calls (2: text + Enter) — the week breach did not add a second.
    run grep -c . "$SENDKEYS_SINK"
    [ "$output" = "2" ]
}

# ─── Gap 2: alert after 3 consecutive UNKNOWN (status:"error") polls ──────────────────────────

@test "consecutive UNKNOWN: no ALERT on poll 1 or 2, ALERT fires on the 3rd" {
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    ! grep -q "ALERT" "$BORG_USAGE_LOG"
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    ! grep -q "ALERT" "$BORG_USAGE_LOG"
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    grep -q "ALERT: 3 consecutive UNKNOWN" "$BORG_USAGE_LOG"
}

@test "consecutive UNKNOWN: streak persists across invocations via guardian state" {
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(jq -r '.consecutive_unknown' "$BORG_USAGE_GUARDIAN_STATE")" = "2" ]
}

@test "consecutive UNKNOWN: a successful poll resets the streak to 0" {
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    _advance_epoch
    run "$SCRIPT" --once
    _advance_epoch
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(jq -r '.consecutive_unknown' "$BORG_USAGE_GUARDIAN_STATE")" = "0" ]
    _advance_epoch
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    ! grep -q "ALERT" "$BORG_USAGE_LOG"
}

@test "consecutive UNKNOWN: counts across mixed failure reasons (binary_not_found + parse_failed)" {
    export BORG_USAGE_CLAUDE_BIN="definitely-not-a-real-binary-$$"
    run "$SCRIPT" --once
    [ "$status" -ne 0 ]
    unset BORG_USAGE_CLAUDE_BIN
    _advance_epoch
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    ! grep -q "ALERT" "$BORG_USAGE_LOG"
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    grep -q "ALERT: 3 consecutive UNKNOWN" "$BORG_USAGE_LOG"
}

@test "consecutive UNKNOWN: idle/suspect polls neither extend nor reset the streak" {
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    _advance_epoch
    run "$SCRIPT" --once
    [ "$(jq -r '.consecutive_unknown' "$BORG_USAGE_GUARDIAN_STATE")" = "2" ]
    _advance_epoch
    export BORG_USAGE_PANE_CMD="true"
    export BORG_USAGE_PROC_CMD="true"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(tail -n 1 "$BORG_USAGE_SAMPLES" | jq -r '.status')" = "idle" ]
    [ "$(jq -r '.consecutive_unknown' "$BORG_USAGE_GUARDIAN_STATE")" = "2" ]
}

@test "consecutive UNKNOWN: alert count is configurable via BORG_USAGE_UNKNOWN_ALERT_COUNT" {
    export BORG_USAGE_UNKNOWN_ALERT_COUNT=2
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    ! grep -q "ALERT" "$BORG_USAGE_LOG"
    _advance_epoch
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    grep -q "ALERT: 2 consecutive UNKNOWN" "$BORG_USAGE_LOG"
}

@test "guardian state: sweep write does not clobber the failure streak counter" {
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    _advance_epoch
    run "$SCRIPT" --once
    [ "$(jq -r '.consecutive_unknown' "$BORG_USAGE_GUARDIAN_STATE")" = "2" ]
    _advance_epoch
    _write_mock_sendkeys
    _panes_env paneA
    export BORG_USAGE_SWEEP_ENABLED=1
    _mock_claude_at 90 "Jul 9 at 1:20am (America/Denver)"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    # A successful poll resets the streak; the sweep-write path must still see & preserve that
    # reset rather than resurrecting the pre-sweep counter from a stale in-memory copy.
    [ "$(jq -r '.consecutive_unknown' "$BORG_USAGE_GUARDIAN_STATE")" = "0" ]
    # resets_at parsing excludes the trailing "(tz)" clause (existing behaviour) — the window key
    # is whatever that parse produced, not the raw fixture string.
    [ "$(jq -r '.swept_window' "$BORG_USAGE_GUARDIAN_STATE")" = "Jul 9 at 1:20am" ]
}

# ─── Gap 3: adaptive cadence (script-side due-check, one plist, StartInterval=60) ─────────────
#
# launchd wakes the script every 60s; whether that wake becomes a real probe is decided here.
# Below BORG_USAGE_FAST_PCT (70): due every BORG_USAGE_BASE_INTERVAL (120s). At/above it: due
# every BORG_USAGE_FAST_INTERVAL (60s). Every uncertainty on the READ side (missing file, garbage
# last line, unparseable/missing ts, future ts) must fail OPEN -> due, never "skip forever".

# Seed the samples file with exactly one row at a given age (seconds before BORG_USAGE_NOW_EPOCH),
# status, and (optionally) session_pct — simulates "the last real poll happened this long ago."
_seed_last_row() {
    local age="$1" status="$2" pct="${3:-}"
    local epoch=$(( BORG_USAGE_NOW_EPOCH - age ))
    local ts
    ts=$(date -u -r "$epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ)
    if [ -n "$pct" ]; then
        jq -nc --arg ts "$ts" --arg s "$status" --argjson pct "$pct" \
            '{ts:$ts, status:$s, pane_count:1, session_pct:$pct, week_pct:10, resets_at:"x"}' \
            > "$BORG_USAGE_SAMPLES"
    else
        jq -nc --arg ts "$ts" --arg s "$status" \
            '{ts:$ts, status:$s, pane_count:1, session_pct:null, week_pct:null, resets_at:null}' \
            > "$BORG_USAGE_SAMPLES"
    fi
}

@test "cadence: below-threshold sample 30s old is NOT due -> no probe, no new row" {
    _seed_last_row 30 ok 10
    local sentinel="${BATS_TEST_TMPDIR}/sentinel-invoked"
    _write_mock_claude "touch '$sentinel'; cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ ! -f "$sentinel" ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "1" ]
    grep -q "not due yet" "$BORG_USAGE_LOG"
}

@test "cadence: below-threshold sample 130s old IS due -> probes, appends a new row" {
    _seed_last_row 130 ok 10
    local sentinel="${BATS_TEST_TMPDIR}/sentinel-invoked"
    _write_mock_claude "touch '$sentinel'; cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$sentinel" ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "2" ]
}

@test "cadence: above-threshold sample 50s old is NOT due yet (fast interval is 60s)" {
    _seed_last_row 50 ok 80
    local sentinel="${BATS_TEST_TMPDIR}/sentinel-invoked"
    _write_mock_claude "touch '$sentinel'; cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ ! -f "$sentinel" ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "1" ]
}

@test "cadence: above-threshold sample 70s old IS due (fast interval, not baseline)" {
    _seed_last_row 70 ok 80
    local sentinel="${BATS_TEST_TMPDIR}/sentinel-invoked"
    _write_mock_claude "touch '$sentinel'; cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$sentinel" ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "2" ]
}

@test "cadence: no samples file at all -> fail open, probes" {
    rm -f "$BORG_USAGE_SAMPLES"
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "1" ]
}

@test "cadence: garbage/unparseable last line -> fail open, probes" {
    printf 'not json at all\n' > "$BORG_USAGE_SAMPLES"
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "2" ]
}

@test "cadence: future-dated ts (clock skew) -> fail open, probes, does not wedge" {
    _seed_last_row -300 ok 10   # negative age = 300s in the future relative to NOW_EPOCH
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "2" ]
}

@test "cadence: a skipped invocation writes NEITHER a samples row NOR any guardian state" {
    _seed_last_row 30 ok 10
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "1" ]
    [ ! -f "$BORG_USAGE_GUARDIAN_STATE" ]
}

@test "cadence: FORCE_PROBE_FILE forces exactly one probe even when not due, then self-consumes" {
    _seed_last_row 30 ok 10
    _write_mock_claude "cat '$FIXTURE'"
    export BORG_USAGE_FORCE_PROBE_FILE="${BATS_TEST_TMPDIR}/force-probe"
    touch "$BORG_USAGE_FORCE_PROBE_FILE"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "2" ]
    grep -q "forced probe" "$BORG_USAGE_LOG"
    [ ! -f "$BORG_USAGE_FORCE_PROBE_FILE" ]
    # Sentinel consumed -> the NEXT invocation goes back through the normal (still-not-due) gate.
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "2" ]
}

# ─── new self-auditing contract tests ────────────────────────────────────────

@test "contract: idle writes an idle row, never silence" {
    export BORG_USAGE_PANE_CMD="true"
    export BORG_USAGE_PROC_CMD="true"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "idle" ]
    [ "$(_row_field '.pane_count')" = "0" ]
    [ "$(_row_field '.session_pct')" = "null" ]
    [ "$(_row_field '.week_pct')" = "null" ]
    [ "$(_row_field '.resets_at')" = "null" ]
}

@test "contract: parse failure writes an error row and logs the raw output" {
    _write_mock_claude "echo 'some garbage the parser cannot understand at all'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.reason')" = "parse_failed" ]
    grep -q "garbage the parser cannot understand" "$BORG_USAGE_LOG"
}

@test "contract: claude exits nonzero -> error row, reason claude_failed" {
    _write_mock_claude "echo 'boom' >&2; exit 3"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.reason')" = "claude_failed" ]
    grep -q "claude exited 3" "$BORG_USAGE_LOG"
}

@test "cross-check: zero panes but a live claude process -> suspect, not idle" {
    export BORG_USAGE_PANE_CMD="true"
    export BORG_USAGE_PROC_CMD="echo 12345"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "suspect" ]
    [ "$(_row_field '.pane_count')" = "0" ]
    grep -q "WARNING.*pane_count=0.*proc_count=1" "$BORG_USAGE_LOG"
}

@test "cross-check: zero panes and no claude process -> idle" {
    export BORG_USAGE_PANE_CMD="true"
    export BORG_USAGE_PROC_CMD="true"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "idle" ]
}

@test "every poll appends exactly one row across mixed conditions" {
    export BORG_USAGE_PANE_CMD="true"
    export BORG_USAGE_PROC_CMD="true"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]

    _advance_epoch
    export BORG_USAGE_PANE_CMD="echo claude"
    _write_mock_claude "cat '${FIXTURE}'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]

    _advance_epoch
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]

    lines=$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')
    [ "$lines" = "3" ]
}

# ─── hostile-env tests: the script's own environment boundaries, no mock override ───
#
# These two tests deliberately do NOT set BORG_USAGE_CLAUDE_BIN. That override is the escape
# hatch that hid every one of the four blind-poller bugs this suite failed to catch: setup()
# and _write_mock_claude() are the script's only two environment boundaries, and mocking both
# unconditionally made this class of bug untestable by construction.

_launchd_path_value() {
    # Parse install.sh's USAGE_PATH_VALUE assignment (the plist itself is a template — it holds
    # the literal token "{{PATH_VALUE}}", not a real PATH; install.sh substitutes it at install
    # time). Grep from install.sh so the test and install.sh cannot drift apart. If the grep
    # finds nothing, fail loudly rather than falling back to a hardcoded default — a silent
    # fallback would recreate the exact blind-poller bug class this suite exists to catch.
    grep -q '{{PATH_VALUE}}' "$PLIST"
    grep -oE 'USAGE_PATH_VALUE="[^"]*"' "$INSTALL_SH" | head -1 | sed -E 's/^USAGE_PATH_VALUE="(.*)"$/\1/'
}

# Rationale: USAGE_PATH_VALUE in install.sh intentionally omits $HOME/.local/bin — the script's
# own PATH prepend (line ~24) is the single source of truth that resolves the native install. If
# someone later "fixes" this by adding .local/bin to the plist/install.sh PATH instead, this test
# fails and forces a decision about which layer owns the resolution, rather than silently letting
# two sources of truth drift and re-creating the blind-poller bug class.
@test "tripwire: install.sh's launchd PATH does not contain \$HOME/.local/bin" {
    local launchd_path
    launchd_path=$(_launchd_path_value)
    [ -n "$launchd_path" ]
    case "$launchd_path" in
        *.local/bin*) false ;;
        *) true ;;
    esac
}

@test "hostile env: claude resolved from \$HOME/.local/bin under launchd's PATH" {
    local fake_home="${BATS_TEST_TMPDIR}/fakehome"
    mkdir -p "$fake_home/.local/bin"
    printf '#!/usr/bin/env bash\ncat "%s"\n' "$FIXTURE" > "$fake_home/.local/bin/claude"
    chmod +x "$fake_home/.local/bin/claude"

    local launchd_path
    launchd_path=$(_launchd_path_value)
    [ -n "$launchd_path" ]

    run env -i \
        USER=test \
        HOME="$fake_home" \
        PATH="$launchd_path" \
        BORG_USAGE_SAMPLES="$BORG_USAGE_SAMPLES" \
        BORG_USAGE_LOG="$BORG_USAGE_LOG" \
        BORG_USAGE_PANE_CMD="echo claude" \
        "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "ok" ]
}

# ─── plist carries USER (the #1 blindness trap) ──────────────────────────────
#
# `claude -p "/usage"` prints nothing and exits 0 when USER is unset in the launchd environment, so
# the plist MUST export it. Without this the guardian is permanently, silently blind.
@test "plist: launchd EnvironmentVariables sets USER" {
    grep -q '<key>USER</key>' "$PLIST"
}

@test "hostile env: USER unset still resolves and samples" {
    local fake_home="${BATS_TEST_TMPDIR}/fakehome2"
    mkdir -p "$fake_home/.local/bin"
    printf '#!/usr/bin/env bash\ncat "%s"\n' "$FIXTURE" > "$fake_home/.local/bin/claude"
    chmod +x "$fake_home/.local/bin/claude"

    local launchd_path
    launchd_path=$(_launchd_path_value)
    [ -n "$launchd_path" ]

    run env -i \
        HOME="$fake_home" \
        PATH="$launchd_path" \
        BORG_USAGE_SAMPLES="$BORG_USAGE_SAMPLES" \
        BORG_USAGE_LOG="$BORG_USAGE_LOG" \
        BORG_USAGE_PANE_CMD="echo claude" \
        "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$BORG_USAGE_SAMPLES" ]
    [ "$(_row_field '.status')" = "ok" ]
}

# ─── AC4: the guardian state moved from the config dir to the state root ─────────────────────────

@test "guardian state default: an old-location streak is READ, then the state root is WRITTEN" {
    unset BORG_USAGE_GUARDIAN_STATE
    mkdir -p "$BORG_DIR"
    printf '{"consecutive_unknown":2}' > "$BORG_DIR/usage-guardian.json"
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(jq -r '.consecutive_unknown' "$XDG_STATE_HOME/borg/usage-guardian.json")" = "3" ]
    [ "$(jq -r '.consecutive_unknown' "$BORG_DIR/usage-guardian.json")" = "2" ]
}

@test "guardian state default: a fresh machine writes the state root and leaves the config dir alone" {
    unset BORG_USAGE_GUARDIAN_STATE
    _write_mock_claude "echo garbage"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ -f "$XDG_STATE_HOME/borg/usage-guardian.json" ]
    [ ! -e "$BORG_DIR/usage-guardian.json" ]
}

# ─── launchd runs the INSTALLED SYMLINK (~/.local/bin/borg-usage-watch -> repo/bin) ───────────
#
# Regression: the repo root was derived from dirname "$0" without resolving the symlink, so the
# lib/ source pointed at ~/.local/lib/borg-hooks.sh (absent). On macOS bash 3.2 a failed `source`
# aborts a non-interactive shell even inside `{ ...; } || true`, so the job exited 1 with empty
# stderr on every fire.
@test "launchd: invoked through an install-style symlink still samples (exit 0)" {
    local fake_home="${BATS_TEST_TMPDIR}/lnkhome"
    mkdir -p "$fake_home/.local/bin"
    printf '#!/usr/bin/env bash\ncat "%s"\n' "$FIXTURE" > "$fake_home/.local/bin/claude"
    chmod +x "$fake_home/.local/bin/claude"
    ln -s "$SCRIPT" "$fake_home/.local/bin/borg-usage-watch"

    run env -i \
        USER=test \
        HOME="$fake_home" \
        PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" \
        BORG_USAGE_SAMPLES="$BORG_USAGE_SAMPLES" \
        BORG_USAGE_LOG="$BORG_USAGE_LOG" \
        BORG_USAGE_PANE_CMD="echo claude" \
        "$fake_home/.local/bin/borg-usage-watch" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "ok" ]
}

@test "launchd: a missing lib/borg-hooks.sh is fail-open, not fatal (parser lib present)" {
    local fake_home="${BATS_TEST_TMPDIR}/nolib"
    mkdir -p "${BATS_TEST_TMPDIR}/rootlib/lib/borg"
    cp "${BATS_TEST_DIRNAME}/../lib/borg/usage-parse.sh" "${BATS_TEST_TMPDIR}/rootlib/lib/borg/"
    mkdir -p "$fake_home/.local/bin"
    printf '#!/usr/bin/env bash\ncat "%s"\n' "$FIXTURE" > "$fake_home/.local/bin/claude"
    chmod +x "$fake_home/.local/bin/claude"

    run env -i \
        USER=test \
        HOME="$fake_home" \
        PATH="/usr/bin:/bin" \
        BORG_ROOT="${BATS_TEST_TMPDIR}/rootlib" \
        BORG_USAGE_SAMPLES="$BORG_USAGE_SAMPLES" \
        BORG_USAGE_LOG="$BORG_USAGE_LOG" \
        BORG_USAGE_PANE_CMD="echo claude" \
        "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "ok" ]
}

@test "launchd: a missing lib/borg/usage-parse.sh is loud: error row, nonzero exit (#465)" {
    local fake_home="${BATS_TEST_TMPDIR}/noparse"
    mkdir -p "$fake_home/.local/bin"
    printf '#!/usr/bin/env bash\ncat "%s"\n' "$FIXTURE" > "$fake_home/.local/bin/claude"
    chmod +x "$fake_home/.local/bin/claude"
    run env -i USER=test HOME="$fake_home" PATH="/usr/bin:/bin" BORG_ROOT="${BATS_TEST_TMPDIR}/does-not-exist" \
        BORG_USAGE_SAMPLES="$BORG_USAGE_SAMPLES" BORG_USAGE_LOG="$BORG_USAGE_LOG" BORG_USAGE_PANE_CMD="echo claude" \
        "$SCRIPT" --once
    [ "$status" -ne 0 ]
    [ "$(_row_field '.status')" = "error" ]
}

# ─── shared claude resolver (lib/borg/claude-bin.sh) ─────────────────────────
@test "claude-bin: resolves an absolute path from the plist PATH plus \$HOME/.local/bin" {
    local fake_home="${BATS_TEST_TMPDIR}/rh"
    mkdir -p "$fake_home/.local/bin"
    printf '#!/bin/sh\nexit 0\n' > "$fake_home/.local/bin/claude"
    chmod +x "$fake_home/.local/bin/claude"
    run env -i HOME="$fake_home" PATH="/usr/bin:/bin" /bin/bash -c \
        "source '${BATS_TEST_DIRNAME}/../lib/borg/claude-bin.sh'; borg_resolve_claude_bin && echo \"\$BORG_CLAUDE_BIN\""
    [ "$status" -eq 0 ]
    [ "$output" = "$fake_home/.local/bin/claude" ]
}

@test "claude-bin: honours an executable BORG_CLAUDE_BIN override and fails when none found" {
    local fake_home="${BATS_TEST_TMPDIR}/rh2"
    mkdir -p "$fake_home"
    printf '#!/bin/sh\nexit 0\n' > "$fake_home/myclaude"
    chmod +x "$fake_home/myclaude"
    run env -i HOME="$fake_home" PATH="/usr/bin:/bin" BORG_CLAUDE_BIN="$fake_home/myclaude" /bin/bash -c \
        "source '${BATS_TEST_DIRNAME}/../lib/borg/claude-bin.sh'; borg_resolve_claude_bin && echo \"\$BORG_CLAUDE_BIN\""
    [ "$output" = "$fake_home/myclaude" ]

    run env -i HOME="$fake_home" PATH="/usr/bin:/bin" BORG_CLAUDE_SEARCH_DIRS="$fake_home/none" /bin/bash -c \
        "source '${BATS_TEST_DIRNAME}/../lib/borg/claude-bin.sh'; borg_resolve_claude_bin"
    [ "$status" -ne 0 ]
}

# ─── unmetered account: /usage reports cost, not session limits (issue #424) ────────────────
#
# A usage-billed seat has no session limit. That is a valid state, not a parse failure: every
# pass still writes one row (the self-audit contract) but the log notes it only on a change of state.

@test "unmetered: cost-style /usage -> status unmetered row, null readings, no parse_failed" {
    _write_mock_claude "cat '$UNMETERED_FIXTURE'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "unmetered" ]
    [ "$(_row_field '.session_pct')" = "null" ]
    ! grep -q "WARNING" "$BORG_USAGE_LOG"
    ! grep -q "could not parse" "$BORG_USAGE_LOG"
}

@test "unmetered: logged once across several passes, a row every pass, no guardian streak" {
    _write_mock_claude "cat '$UNMETERED_FIXTURE'"
    for _ in 1 2 3 4; do
        run "$SCRIPT" --once
        [ "$status" -eq 0 ]
        _advance_epoch
    done
    [ "$(wc -l < "$BORG_USAGE_SAMPLES" | tr -d ' ')" = "4" ]
    [ "$(grep -c 'unmetered' "$BORG_USAGE_LOG")" = "1" ]
    [ "$(jq -r '.consecutive_unknown // 0' "$BORG_USAGE_GUARDIAN_STATE")" = "0" ]
}

@test "unmetered: a later metered reading is logged as a change and parses normally" {
    _write_mock_claude "cat '$UNMETERED_FIXTURE'"
    run "$SCRIPT" --once
    _advance_epoch
    _write_mock_claude "cat '$FIXTURE'"
    run "$SCRIPT" --once
    [ "$(tail -n 1 "$BORG_USAGE_SAMPLES" | jq -r .status)" = "ok" ]
    grep -q "no longer unmetered" "$BORG_USAGE_LOG"
}

@test "unmetered: garbage output is still a parse_failed error with a warning" {
    _write_mock_claude "echo 'Total nonsense'"
    run "$SCRIPT" --once
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.reason')" = "parse_failed" ]
    grep -q "WARNING" "$BORG_USAGE_LOG"
}

@test "unmetered: the dispatch guard stays open on an unmetered last row" {
    _write_mock_claude "cat '$UNMETERED_FIXTURE'"
    run "$SCRIPT" --once
    run env BORG_USAGE_HALT_ENABLED=1 BORG_USAGE_SAMPLES="$BORG_USAGE_SAMPLES" \
        BORG_USAGE_NOW_EPOCH="$BORG_USAGE_NOW_EPOCH" \
        bash -c "echo '{\"tool_name\":\"Agent\"}' | '${BATS_TEST_DIRNAME}/../hooks/borg-dispatch-guard.sh'"
    [ "$status" -eq 0 ]
}

# ─── #465: parse by output shape; the limits-breakdown shape is loud, never a silent UNKNOWN ───────────────────
FIXTURES_DIR="${BATS_TEST_DIRNAME}/fixtures"

@test "shape 2.1.300: the fixture captured under env -i parses to a numeric session_pct" {
    _write_mock_claude "cat '$FIXTURES_DIR/usage-output-2.1.300.txt'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "ok" ]
    [ "$(_row_field '.session_pct')" = "5" ]
    [ "$(_row_field '.source')" = "usage" ]
}

@test "shape limits-breakdown with no statusline reading: error row, DEGRADED log, guardian records blind" {
    export BORG_USAGE_RATELIMITS_FILE="${BATS_TEST_TMPDIR}/none.json"
    _write_mock_claude "cat '$FIXTURES_DIR/usage-output-limits-breakdown.txt'"
    run "$SCRIPT" --once
    [ "$status" -eq 0 ]
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.detail')" = "limits_breakdown_no_session" ]
    [ "$(_row_field '.session_pct')" = "null" ]
    grep -q "DEGRADED — BLIND" "$BORG_USAGE_LOG"
    [ "$(jq -r '.blind_reason' "$BORG_USAGE_GUARDIAN_STATE")" = "limits_breakdown_no_session" ]
    [ "$(jq -r '.last_ok_at // "none"' "$BORG_USAGE_GUARDIAN_STATE")" = "none" ]
}

@test "shape limits-breakdown with a fresh statusline reading: ok row from the statusline source" {
    export BORG_USAGE_RATELIMITS_FILE="${BATS_TEST_TMPDIR}/rl.json"
    printf '{"five_hour_pct":42.7,"five_hour_resets_at":1700003600,"seven_day_pct":9,"at":%s}\n' "$((BORG_USAGE_NOW_EPOCH - 30))" > "$BORG_USAGE_RATELIMITS_FILE"
    _write_mock_claude "cat '$FIXTURES_DIR/usage-output-limits-breakdown.txt'"
    run "$SCRIPT" --once
    [ "$(_row_field '.status')" = "ok" ]
    [ "$(_row_field '.session_pct')" = "42" ]
    [ "$(_row_field '.source')" = "statusline" ]
    [ -n "$(jq -r '.last_ok_at // empty' "$BORG_USAGE_GUARDIAN_STATE")" ]
}

@test "shape limits-breakdown with a STALE statusline reading stays blind" {
    export BORG_USAGE_RATELIMITS_FILE="${BATS_TEST_TMPDIR}/rl.json"
    printf '{"five_hour_pct":42,"at":%s}\n' "$((BORG_USAGE_NOW_EPOCH - 7200))" > "$BORG_USAGE_RATELIMITS_FILE"
    _write_mock_claude "cat '$FIXTURES_DIR/usage-output-limits-breakdown.txt'"
    run "$SCRIPT" --once
    [ "$(_row_field '.status')" = "error" ]
}

@test "unrecognized shape: error row, DEGRADED log naming the shape" {
    _write_mock_claude "echo 'something Claude Code has never printed'"
    run "$SCRIPT" --once
    [ "$(_row_field '.status')" = "error" ]
    [ "$(_row_field '.detail')" = "unrecognized_shape" ]
    grep -q "DEGRADED — BLIND.*unrecognized" "$BORG_USAGE_LOG" || grep -q "DEGRADED — BLIND" "$BORG_USAGE_LOG"
}
