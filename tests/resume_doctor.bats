#!/usr/bin/env bats
# lib/resume-doctor.sh unit cases: the helpers and each row-producing function, driven directly (the file is
# sourced, exactly as borg.zsh sources it). tests/doctor.bats covers the same rows end to end through
# `borg doctor`; this file adds what that route cannot reach: the clock override, the hook-registration routes,
# the lib-list derivation, unreadable or garbled inputs, boundaries, and the probe's launchd-like environment.
# HOME, state, config and cache all live under the test's temp dir; launchctl, stat and the borg-resume binary
# are stubs. Nothing reads the real ~/.claude or launchd.

bats_require_minimum_version 1.5.0
load test_helper/setup

setup() {
    setup_temp_dirs
    setup_mock_bin
    unset BORG_RESUME_DIR BORG_RESUME_NOW_EPOCH BORG_RESUME_WATCH BORG_RESUME_DISABLE BORG_RESUME_DOCTOR_TEST
    unset BORG_RESUME_USAGE_CMD BORG_USAGE_GUARDIAN_STATE BORG_USAGE_RATELIMITS_FILE
    mkdir -p "$HOME/.claude" "$XDG_STATE_HOME/borg" "$XDG_CACHE_HOME"
    # shellcheck source=../lib/resume-doctor.sh
    source "${BATS_TEST_DIRNAME}/../lib/resume-doctor.sh"
    # 2000-01-02T00:00:00Z, so ages in these cases are exact.
    T0=946771200
    export BORG_RESUME_NOW_EPOCH=$((T0 + 1000))
}

# _row STATUS NAME DETAIL [HINT]: the TAB-separated record a row function prints, without its newline.
_row() { printf '%s\t%s\t%s\t%s' "$1" "$2" "$3" "${4:-}"; }

# _touch_at <file> <seconds after T0>
_touch_at() { TZ=UTC touch -t "$(TZ=UTC date -r $((T0 + $2)) +%Y%m%d%H%M.%S 2> /dev/null || date -u -d "@$((T0 + $2))" +%Y%m%d%H%M.%S)" "$1"; }

_install_bin() {
    mkdir -p "$HOME/.claude/bin" "$HOME/.claude/lib/borg"
    printf '%s\n' "$1" > "$HOME/.claude/bin/borg-resume"
    chmod +x "$HOME/.claude/bin/borg-resume"
    : > "$HOME/.claude/lib/borg/resume-probe.sh"
}

# ── clock, paths, timestamps ─────────────────────────────────────────────────────────────────────────────────────

@test "now: a numeric BORG_RESUME_NOW_EPOCH is used verbatim" {
    run _rd_now
    [ "$output" = "$BORG_RESUME_NOW_EPOCH" ]
}

@test "now: an empty or non-numeric override falls back to the real clock" {
    local lo hi
    lo="$(date +%s)"
    BORG_RESUME_NOW_EPOCH="" run _rd_now
    hi="$(date +%s)"
    [ "$output" -ge "$lo" ]
    [ "$output" -le "$hi" ]
    BORG_RESUME_NOW_EPOCH="12ab" run _rd_now
    [ "$output" -ge "$lo" ]
    [ "$output" -ne 12 ]
}

@test "dir: BORG_RESUME_DIR wins" {
    BORG_RESUME_DIR="$BATS_TEST_TMPDIR/custom" run _rd_dir
    [ "$output" = "$BATS_TEST_TMPDIR/custom" ]
}

@test "dir: otherwise the state root's borg/resume, then HOME's .local/state" {
    run _rd_dir
    [ "$output" = "$XDG_STATE_HOME/borg/resume" ]
    unset XDG_STATE_HOME
    run _rd_dir
    [ "$output" = "$HOME/.local/state/borg/resume" ]
}

@test "mtime: reads a file's modification epoch, and prints nothing for a missing file" {
    : > "$BATS_TEST_TMPDIR/f"
    _touch_at "$BATS_TEST_TMPDIR/f" 0
    run _rd_mtime "$BATS_TEST_TMPDIR/f"
    [ "$output" = "$T0" ]
    run _rd_mtime "$BATS_TEST_TMPDIR/absent"
    [ -z "$output" ]
}

@test "iso epoch: converts a UTC timestamp and rejects garbage" {
    run _rd_iso_epoch "2000-01-02T00:00:00Z"
    [ "$output" = "$T0" ]
    run _rd_iso_epoch "not a time"
    [ -z "$output" ]
}

# ── _rd_hook_registered ──────────────────────────────────────────────────────────────────────────────────────────

@test "hook: nothing present means not registered" {
    run _rd_hook_registered
    [ "$status" -eq 1 ]
}

@test "hook: the hook script in the hooks dir counts" {
    mkdir -p "$HOME/.claude/hooks"
    : > "$HOME/.claude/hooks/borg-resume-hook.sh"
    run _rd_hook_registered
    [ "$status" -eq 0 ]
}

@test "hook: a settings.json that names the hook counts, one that does not does not" {
    echo '{"hooks":{"Stop":[{"command":"/x/borg-resume-hook.sh"}]}}' > "$HOME/.claude/settings.json"
    run _rd_hook_registered
    [ "$status" -eq 0 ]
    echo '{"hooks":{"Stop":[{"command":"/x/other-hook.sh"}]}}' > "$HOME/.claude/settings.json"
    run _rd_hook_registered
    [ "$status" -eq 1 ]
}

@test "hook: a settings.json reached through a symlink counts" {
    mkdir -p "$BATS_TEST_TMPDIR/dotfiles"
    echo '{"x":"borg-resume-hook"}' > "$BATS_TEST_TMPDIR/dotfiles/settings.json"
    ln -s "$BATS_TEST_TMPDIR/dotfiles/settings.json" "$HOME/.claude/settings.json"
    run _rd_hook_registered
    [ "$status" -eq 0 ]
}

@test "hook: a plugin's hooks.json counts, a same-named mention in another file does not" {
    mkdir -p "$HOME/.claude/plugins/cache/p/1/hooks"
    echo 'borg-resume-hook' > "$HOME/.claude/plugins/cache/p/1/README.md"
    run _rd_hook_registered
    [ "$status" -eq 1 ]
    echo '{"hooks":"borg-resume-hook"}' > "$HOME/.claude/plugins/cache/p/1/hooks/hooks.json"
    run _rd_hook_registered
    [ "$status" -eq 0 ]
}

@test "hook: a plugins dir with no mention is not registered" {
    mkdir -p "$HOME/.claude/plugins/cache/p/1/hooks"
    echo '{"hooks":"something-else"}' > "$HOME/.claude/plugins/cache/p/1/hooks/hooks.json"
    run _rd_hook_registered
    [ "$status" -eq 1 ]
}

# ── _rd_required_libs ────────────────────────────────────────────────────────────────────────────────────────────

_fake_repo() {
    BORG_HOME="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$BORG_HOME/bin" "$BORG_HOME/lib/borg"
}

@test "required libs: names the bin references, plus what those libs reference, only if shipped" {
    _fake_repo
    echo 'source resume-a.sh; source not-shipped.sh' > "$BORG_HOME/bin/borg-resume"
    echo 'source resume-b.sh' > "$BORG_HOME/lib/borg/resume-a.sh"
    echo '# nothing' > "$BORG_HOME/lib/borg/resume-b.sh"
    echo 'source resume-orphan.sh' > "$BORG_HOME/lib/borg/resume-unreferenced.sh"
    : > "$BORG_HOME/lib/borg/resume-orphan.sh"
    run _rd_required_libs
    [ "$status" -eq 0 ]
    [ "$output" = $'resume-a.sh\nresume-b.sh' ]
}

@test "required libs: follows a chain three levels past the bin and no further" {
    _fake_repo
    echo 'a.sh' > "$BORG_HOME/bin/borg-resume"
    echo 'b.sh' > "$BORG_HOME/lib/borg/a.sh"
    echo 'c.sh' > "$BORG_HOME/lib/borg/b.sh"
    echo 'd.sh' > "$BORG_HOME/lib/borg/c.sh"
    echo 'e.sh' > "$BORG_HOME/lib/borg/d.sh"
    : > "$BORG_HOME/lib/borg/e.sh"
    run _rd_required_libs
    [ "$output" = $'a.sh\nb.sh\nc.sh\nd.sh' ]
}

@test "required libs: a cycle between two libs terminates" {
    _fake_repo
    echo 'a.sh' > "$BORG_HOME/bin/borg-resume"
    echo 'b.sh' > "$BORG_HOME/lib/borg/a.sh"
    echo 'a.sh' > "$BORG_HOME/lib/borg/b.sh"
    run _rd_required_libs
    [ "$output" = $'a.sh\nb.sh' ]
}

@test "required libs: falls back to the installed copy when the repo has no bin" {
    BORG_HOME="$BATS_TEST_TMPDIR/empty-repo"
    mkdir -p "$BORG_HOME" "$HOME/.claude/bin" "$HOME/.claude/lib/borg"
    echo 'inst.sh' > "$HOME/.claude/bin/borg-resume"
    : > "$HOME/.claude/lib/borg/inst.sh"
    run _rd_required_libs
    [ "$output" = "inst.sh" ]
}

@test "required libs: falls back to the installed copy when the repo has a bin but no lib dir" {
    BORG_HOME="$BATS_TEST_TMPDIR/half-repo"
    mkdir -p "$BORG_HOME/bin" "$HOME/.claude/bin" "$HOME/.claude/lib/borg"
    echo 'repo-only.sh' > "$BORG_HOME/bin/borg-resume"
    echo 'inst.sh' > "$HOME/.claude/bin/borg-resume"
    : > "$HOME/.claude/lib/borg/inst.sh"
    run _rd_required_libs
    [ "$output" = "inst.sh" ]
}

@test "required libs: no bin anywhere fails with no output" {
    BORG_HOME="$BATS_TEST_TMPDIR/empty-repo"
    mkdir -p "$BORG_HOME"
    run _rd_required_libs
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

# ── _rd_watcher ──────────────────────────────────────────────────────────────────────────────────────────────────

_launchctl() {
    # _launchctl <rc> <stdout>
    cat > "$MOCK_BIN/launchctl" <<EOF
#!/usr/bin/env bash
printf '%s' '$2'
exit $1
EOF
    chmod +x "$MOCK_BIN/launchctl"
}

@test "watcher: running" {
    _launchctl 0 $'\tstate = running\n\tlast exit code = (never exited)\n'
    run _rd_watcher lbl 0
    [ "$output" = "$(_row OK resume-watch 'running (lbl)')" ]
}

@test "watcher: loaded, not running, exit 0 / never exited / blank is idle" {
    local out
    for out in $'\tstate = not running\n\tlast exit code = 0\n' $'\tstate = not running\n\tlast exit code = (never exited)\n' $'\tstate = not running\n'; do
        _launchctl 0 "$out"
        run _rd_watcher lbl 0
        [ "$output" = "$(_row OK resume-watch 'loaded, idle between passes (lbl)')" ]
    done
}

@test "watcher: loaded, not running, nonzero exit is a FAIL carrying the code" {
    _launchctl 0 $'\tstate = not running\n\tlast exit code = 78\n'
    run _rd_watcher lbl 0
    [ "$output" = "$(_row FAIL resume-watch 'loaded but not running, last exit 78 (lbl)' 'see the resume-watch.stderr.log under the borg data dir, then re-run ./install.sh')" ]
}

@test "watcher: not loaded is FAIL, or OFF when the install opted out" {
    _launchctl 113 'Could not find service'
    run _rd_watcher lbl 0
    [ "$output" = "$(_row FAIL resume-watch 'watcher job not loaded (lbl)' 'nothing will resume sessions: run ./install.sh to install the watcher')" ]
    run _rd_watcher lbl 1
    [ "$output" = "$(_row OFF resume-watch 'opted out (BORG_RESUME_WATCH=0 at install)' 'unset it and run: borg setup')" ]
}

@test "watcher: asks launchd about the gui domain of this user and the given label" {
    cat > "$MOCK_BIN/launchctl" <<EOF
#!/usr/bin/env bash
echo "\$*" > "$BATS_TEST_TMPDIR/launchctl.args"
printf '\tstate = running\n'
EOF
    chmod +x "$MOCK_BIN/launchctl"
    run _rd_watcher the.label 0
    [ "$(cat "$BATS_TEST_TMPDIR/launchctl.args")" = "print gui/$(id -u)/the.label" ]
}

# ── _rd_watchlog ─────────────────────────────────────────────────────────────────────────────────────────────────

@test "watchlog: opted out is OFF without looking at the heartbeat" {
    run _rd_watchlog 1
    [ "$output" = "$(_row OFF resume-log 'opted out (BORG_RESUME_WATCH=0 at install)')" ]
}

@test "watchlog: no heartbeat file is a WARN with the wait hint" {
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/rd"
    run _rd_watchlog 0
    [ "$output" = "$(_row WARN resume-log 'no watcher pass recorded yet' 'expected within a minute of install; re-run doctor')" ]
}

@test "watchlog: a heartbeat at exactly the limit is OK, one second past is FAIL" {
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/rd"
    mkdir -p "$BORG_RESUME_DIR"
    : > "$BORG_RESUME_DIR/watch.heartbeat"
    _touch_at "$BORG_RESUME_DIR/watch.heartbeat" 0
    BORG_RESUME_NOW_EPOCH=$((T0 + 120)) run _rd_watchlog 0
    [ "$output" = "$(_row OK resume-log 'last pass 120s ago')" ]
    BORG_RESUME_NOW_EPOCH=$((T0 + 121)) run _rd_watchlog 0
    [ "$output" = "$(_row FAIL resume-log 'last pass 121s ago (limit 120s)' 'the watcher is not completing passes')" ]
}

@test "watchlog: the limit is configurable" {
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/rd"
    mkdir -p "$BORG_RESUME_DIR"
    : > "$BORG_RESUME_DIR/watch.heartbeat"
    _touch_at "$BORG_RESUME_DIR/watch.heartbeat" 0
    BORG_RESUME_DOCTOR_LOG_MAX_AGE=10
    BORG_RESUME_NOW_EPOCH=$((T0 + 11)) run _rd_watchlog 0
    [ "$output" = "$(_row FAIL resume-log 'last pass 11s ago (limit 10s)' 'the watcher is not completing passes')" ]
}

@test "watchlog: a modification time that cannot be read is a WARN, not a crash" {
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/rd"
    mkdir -p "$BORG_RESUME_DIR"
    : > "$BORG_RESUME_DIR/watch.heartbeat"
    printf '#!/bin/sh\necho unknown\n' > "$MOCK_BIN/stat"
    chmod +x "$MOCK_BIN/stat"
    run _rd_watchlog 0
    [ "$status" -eq 0 ]
    [ "$output" = "$(_row WARN resume-log 'cannot read the last pass time')" ]
}

# ── _rd_plist_string ─────────────────────────────────────────────────────────────────────────────────────────────

_plist() {
    cat > "$1" <<'PL'
<dict>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/x/bin:/usr/bin</string>
    <key>BORG_CLAUDE_BIN</key>
    <string>/opt/claude/bin/claude</string>
  </dict>
  <key>Label</key>
  <string>lbl</string>
</dict>
PL
}

@test "plist string: returns the first string after the named key" {
    _plist "$BATS_TEST_TMPDIR/p.plist"
    run _rd_plist_string "$BATS_TEST_TMPDIR/p.plist" PATH
    [ "$output" = "/opt/x/bin:/usr/bin" ]
    run _rd_plist_string "$BATS_TEST_TMPDIR/p.plist" BORG_CLAUDE_BIN
    [ "$output" = "/opt/claude/bin/claude" ]
}

@test "plist string: a key that is absent yields nothing" {
    _plist "$BATS_TEST_TMPDIR/p.plist"
    run _rd_plist_string "$BATS_TEST_TMPDIR/p.plist" NOPE
    [ -z "$output" ]
}

# ── _rd_probe ────────────────────────────────────────────────────────────────────────────────────────────────────

# A stub borg-resume whose `probe` prints a line built from the environment it was handed, so the test can see
# exactly what the launchd-like environment contained.
# `env -i` strips the test's variables, so what the stub prints and its exit code come from files.
_probe_bin() { # _probe_bin <stdout text> <exit code>
    printf '%s' "${1:-}" > "$BATS_TEST_TMPDIR/probe.say"
    printf '%s' "${2:-0}" > "$BATS_TEST_TMPDIR/probe.rc"
    _install_bin '#!/bin/sh
cat "'"$BATS_TEST_TMPDIR"'/probe.say"
exit "$(cat "'"$BATS_TEST_TMPDIR"'/probe.rc")"'
}

_probe_env_bin() {
    _install_bin '#!/bin/sh
echo "$PATH|$BORG_CLAUDE_BIN|$BORG_RESUME_PROBE_TTL|$BORG_RESUME_PROBE_TIMEOUT|$BORG_RESUME_USAGE_CMD|$1" > "'"$BATS_TEST_TMPDIR"'/probe.env"
echo "$BORG_RESUME_DIR" > "'"$BATS_TEST_TMPDIR"'/probe.dir"
echo 41'
}

@test "probe: opted out is OFF" {
    run _rd_probe 1 lbl
    [ "$output" = "$(_row OFF resume-probe 'opted out (BORG_RESUME_WATCH=0 at install)')" ]
}

@test "probe: no installed bin is a skip WARN pointing at resume-lib" {
    run _rd_probe 0 lbl
    [ "$output" = "$(_row WARN resume-probe 'skipped: borg-resume or its lib is not installed' 'see resume-lib')" ]
}

@test "probe: a bin without the probe lib is a skip WARN too" {
    _probe_bin "" 0
    rm "$HOME/.claude/lib/borg/resume-probe.sh"
    run _rd_probe 0 lbl
    [[ "$output" == "WARN"$'\t'"resume-probe"$'\t'"skipped: borg-resume or its lib is not installed"* ]] || false
}

@test "probe: a bin that is not executable is a skip WARN" {
    _probe_bin "" 0
    chmod -x "$HOME/.claude/bin/borg-resume"
    run _rd_probe 0 lbl
    [[ "$output" == "WARN"$'\t'"resume-probe"$'\t'"skipped"* ]] || false
}

@test "probe: success reports the percentage the probe printed" {
    _probe_env_bin
    run _rd_probe 0 lbl
    [ "$output" = "$(_row OK resume-probe 'usage probe works under the launchd environment (41% used)')" ]
}

@test "probe: runs as 'probe' with no cache, a 20s limit, a scratch dir that is removed afterwards" {
    _probe_env_bin
    run _rd_probe 0 lbl
    local env scratch
    env="$(cat "$BATS_TEST_TMPDIR/probe.env")"
    [[ "$env" == *"||0|20||probe" ]] || [[ "$env" == *"|0|20||probe" ]] || false
    scratch="$(cat "$BATS_TEST_TMPDIR/probe.dir")"
    [ -n "$scratch" ]
    [ "$scratch" != "$HOME/.local/state/borg/resume" ]
    [ ! -e "$scratch" ]
}

@test "probe: with no plist the environment carries the default PATH and no claude override" {
    _probe_env_bin
    run _rd_probe 0 lbl
    [ "$(cut -d'|' -f1 "$BATS_TEST_TMPDIR/probe.env")" = "/usr/bin:/bin:$HOME/.claude/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin" ]
    [ -z "$(cut -d'|' -f2 "$BATS_TEST_TMPDIR/probe.env")" ]
}

@test "probe: with a plist the environment is the plist's PATH and BORG_CLAUDE_BIN" {
    _probe_env_bin
    mkdir -p "$HOME/Library/LaunchAgents"
    _plist "$HOME/Library/LaunchAgents/lbl.plist"
    run _rd_probe 0 lbl
    [ "$(cut -d'|' -f1,2 "$BATS_TEST_TMPDIR/probe.env")" = "/opt/x/bin:/usr/bin|/opt/claude/bin/claude" ]
}

@test "probe: a plist with no PATH still gets a usable fallback PATH, and keeps its BORG_CLAUDE_BIN" {
    _probe_env_bin
    mkdir -p "$HOME/Library/LaunchAgents"
    printf '<dict>\n<key>BORG_CLAUDE_BIN</key>\n<string>/c/claude</string>\n</dict>\n' > "$HOME/Library/LaunchAgents/lbl.plist"
    run _rd_probe 0 lbl
    [[ "$(cut -d'|' -f1 "$BATS_TEST_TMPDIR/probe.env")" == "/usr/bin:/bin:$HOME/.claude/bin:"* ]] || false
    [ "$(cut -d'|' -f2 "$BATS_TEST_TMPDIR/probe.env")" = "/c/claude" ]
}

@test "probe: the usage command override passes through only when the doctor test flag is 1" {
    _probe_env_bin
    export BORG_RESUME_USAGE_CMD="echo 'Current session: 9% used'"
    run _rd_probe 0 lbl
    [ -z "$(cut -d'|' -f5 "$BATS_TEST_TMPDIR/probe.env")" ]
    BORG_RESUME_DOCTOR_TEST=1 run _rd_probe 0 lbl
    [ "$(cut -d'|' -f5 "$BATS_TEST_TMPDIR/probe.env")" = "echo 'Current session: 9% used'" ]
}

@test "probe: the real state dir is not handed to the probe" {
    _probe_env_bin
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/real-ledger"
    mkdir -p "$BORG_RESUME_DIR"
    run _rd_probe 0 lbl
    [ "$(cat "$BATS_TEST_TMPDIR/probe.dir")" != "$BORG_RESUME_DIR" ]
    [ -z "$(ls -A "$BORG_RESUME_DIR")" ]
}

@test "probe: an unmetered account is INFO" {
    _probe_bin unmetered 0
    run _rd_probe 0 lbl
    [ "$output" = "$(_row INFO resume-probe 'usage-billed account: /usage reports cost, no session limit' "limit-class resumes and the guardian's limit thresholds do not apply on this account")" ]
}

@test "probe: 'unmetered' with a nonzero exit is a failure, not INFO" {
    _probe_bin unmetered 1
    run _rd_probe 0 lbl
    [[ "$output" == "FAIL"$'\t'"resume-probe"$'\t'* ]] || false
}

@test "probe: a failure with output carries that output, a silent failure carries the exit code" {
    _probe_bin "boom text" 2
    run _rd_probe 0 lbl
    [ "$output" = "$(_row FAIL resume-probe 'usage probe failed under the launchd environment: boom text' 'limit-class resumes fail closed until this works; check BORG_CLAUDE_BIN in the watcher plist')" ]
    _probe_bin "" 3
    run _rd_probe 0 lbl
    [[ "$output" == *"launchd environment: exit 3"$'\t'* ]] || false
}

@test "probe: an unusable scratch location is a skip WARN" {
    _probe_bin "" 0
    TMPDIR="$BATS_TEST_TMPDIR/does/not/exist" run --separate-stderr _rd_probe 0 lbl
    [ "$output" = "$(_row WARN resume-probe 'skipped: no scratch directory')" ]
}

# ── _rd_statusline_state / _rd_probe_failed ──────────────────────────────────────────────────────────────────────

_statusline() { # _statusline <settings json>
    mkdir -p "$HOME/.claude"
    : > "$HOME/.claude/borg-statusline.sh"
    printf '%s\n' "$1" > "$HOME/.claude/settings.json"
}

_ctx_record() { # _ctx_record <seconds after T0>
    mkdir -p "$XDG_CACHE_HOME/borg/context"
    : > "$XDG_CACHE_HOME/borg/context/sess.json"
    _touch_at "$XDG_CACHE_HOME/borg/context/sess.json" "$1"
}

@test "statusline state: no settings file means no status line" {
    run _rd_statusline_state
    [ "$output" = "no-statusline" ]
}

@test "statusline state: a different command or a missing script means no status line" {
    echo '{"statusLine":{"type":"command","command":"/usr/bin/other"}}' > "$HOME/.claude/settings.json"
    run _rd_statusline_state
    [ "$output" = "no-statusline" ]
    echo '{"statusLine":{"type":"command","command":"'"$HOME"'/.claude/borg-statusline.sh"}}' > "$HOME/.claude/settings.json"
    run _rd_statusline_state
    [ "$output" = "no-statusline" ]
}

@test "statusline state: unparseable settings mean no status line" {
    echo 'not json' > "$HOME/.claude/settings.json"
    run _rd_statusline_state
    [ "$output" = "no-statusline" ]
}

@test "statusline state: the string form of statusLine is understood" {
    _statusline '{"statusLine":"'"$HOME"'/.claude/borg-statusline.sh"}'
    BORG_USAGE_RATELIMITS_FILE="$BATS_TEST_TMPDIR/rl.json"
    : > "$BORG_USAGE_RATELIMITS_FILE"
    run _rd_statusline_state
    [ "$output" = "no-reading" ]
}

@test "statusline state: a rate-limits file present means a reading is merely missing or stale" {
    _statusline '{"statusLine":{"command":"'"$HOME"'/.claude/borg-statusline.sh"}}'
    mkdir -p "$XDG_STATE_HOME/borg"
    : > "$XDG_STATE_HOME/borg/rate-limits.json"
    _ctx_record 990
    run _rd_statusline_state
    [ "$output" = "no-reading" ]
}

@test "statusline state: no rate-limits file and a fresh context record means the account sends none" {
    _statusline '{"statusLine":{"command":"'"$HOME"'/.claude/borg-statusline.sh"}}'
    _ctx_record 1000
    run _rd_statusline_state
    [ "$output" = "no-rate-limits" ]
}

@test "statusline state: a context record exactly at the age limit is fresh, one second older is not" {
    _statusline '{"statusLine":{"command":"'"$HOME"'/.claude/borg-statusline.sh"}}'
    BORG_RESUME_DOCTOR_STATUSLINE_MAX_AGE=100
    _ctx_record 900
    run _rd_statusline_state
    [ "$output" = "no-rate-limits" ]
    _ctx_record 899
    run _rd_statusline_state
    [ "$output" = "no-reading" ]
}

@test "statusline state: no context records at all means no reading" {
    _statusline '{"statusLine":{"command":"'"$HOME"'/.claude/borg-statusline.sh"}}'
    run _rd_statusline_state
    [ "$output" = "no-reading" ]
}

@test "statusline state: non-json files in the context dir are ignored" {
    _statusline '{"statusLine":{"command":"'"$HOME"'/.claude/borg-statusline.sh"}}'
    mkdir -p "$XDG_CACHE_HOME/borg/context"
    : > "$XDG_CACHE_HOME/borg/context/notes.txt"
    _touch_at "$XDG_CACHE_HOME/borg/context/notes.txt" 1000
    run _rd_statusline_state
    [ "$output" = "no-reading" ]
}

@test "probe failure: a non-limits-breakdown failure never consults the status line" {
    run _rd_probe_failed "some other error" 4
    [ "$output" = "$(_row FAIL resume-probe 'usage probe failed under the launchd environment: some other error' 'limit-class resumes fail closed until this works; check BORG_CLAUDE_BIN in the watcher plist')" ]
}

@test "probe failure: limits-breakdown with no status line names borg setup --statusline" {
    run _rd_probe_failed "limits-breakdown shape" 4
    [[ "$output" == "FAIL"$'\t'"resume-probe"$'\t'*"limits-breakdown shape"$'\t'*"borg setup --statusline"* ]] || false
}

@test "probe failure: limits-breakdown with a status line that never sent rate_limits is UNSUPPORTED" {
    _statusline '{"statusLine":{"command":"'"$HOME"'/.claude/borg-statusline.sh"}}'
    _ctx_record 1000
    run _rd_probe_failed "limits-breakdown shape" 4
    [[ "$output" == "UNSUPPORTED"$'\t'"resume-probe"$'\t'"the usage guardian cannot work on this account"* ]] || false
}

@test "probe failure: limits-breakdown with a status line and a stale reading is a FAIL asking for a session" {
    _statusline '{"statusLine":{"command":"'"$HOME"'/.claude/borg-statusline.sh"}}'
    run _rd_probe_failed "limits-breakdown shape" 4
    [[ "$output" == "FAIL"$'\t'"resume-probe"$'\t'*$'\t'*"keep a Claude Code session open" ]] || false
}

# ── _rd_guardian ─────────────────────────────────────────────────────────────────────────────────────────────────

_guardian() { # _guardian <json>
    BORG_USAGE_GUARDIAN_STATE="$BATS_TEST_TMPDIR/usage-guardian.json"
    printf '%s\n' "$1" > "$BORG_USAGE_GUARDIAN_STATE"
}

@test "guardian: no state file is a WARN that calls itself informational" {
    BORG_USAGE_GUARDIAN_STATE="$BATS_TEST_TMPDIR/absent.json" run _rd_guardian
    [ "$output" = "$(_row WARN resume-guardian 'no usage-guardian.json' 'resume runs its own probe, so this is informational')" ]
}

@test "guardian: the default state file is read from the state root" {
    mkdir -p "$XDG_STATE_HOME/borg"
    printf '{"last_ok_at":"2000-01-02T00:16:40Z"}\n' > "$XDG_STATE_HOME/borg/usage-guardian.json"
    run _rd_guardian
    [ "$output" = "$(_row OK resume-guardian 'usage guardian active 0m ago')" ]
}

@test "guardian: never parsed a sample is a WARN with the recorded reason, or a default reason" {
    _guardian '{"blind_reason":"no session line"}'
    run _rd_guardian
    [[ "$output" == "WARN"$'\t'"resume-guardian"$'\t'"usage guardian has never parsed a sample (no session line): the 85% sweep is blind"$'\t'* ]] || false
    _guardian '{}'
    run _rd_guardian
    [[ "$output" == *"never parsed a sample (no reading yet)"* ]] || false
}

@test "guardian: three consecutive unparseable polls is blind, two is not" {
    _guardian '{"last_ok_at":"2000-01-02T00:16:40Z","consecutive_unknown":3,"blind_reason":"odd page"}'
    run _rd_guardian
    [[ "$output" == "WARN"$'\t'"resume-guardian"$'\t'"usage guardian blind: 3 consecutive unparseable polls (odd page)"$'\t'* ]] || false
    _guardian '{"last_ok_at":"2000-01-02T00:16:40Z","consecutive_unknown":2}'
    run _rd_guardian
    [[ "$output" == "OK"$'\t'* ]] || false
}

@test "guardian: a missing blind reason reads as unknown" {
    _guardian '{"last_ok_at":"2000-01-02T00:16:40Z","consecutive_unknown":5}'
    run _rd_guardian
    [[ "$output" == *"5 consecutive unparseable polls (unknown)"* ]] || false
}

@test "guardian: a non-numeric unknown count is treated as zero" {
    _guardian '{"last_ok_at":"2000-01-02T00:16:40Z","consecutive_unknown":"lots"}'
    run _rd_guardian
    [[ "$output" == "OK"$'\t'* ]] || false
}

@test "guardian: activity exactly at the limit is OK, one second past is a dead-guardian WARN with whole hours" {
    BORG_RESUME_DOCTOR_GUARDIAN_MAX_AGE=3600
    _guardian '{"last_ok_at":"2000-01-02T00:00:00Z"}'
    BORG_RESUME_NOW_EPOCH=$((T0 + 3600)) run _rd_guardian
    [ "$output" = "$(_row OK resume-guardian 'usage guardian active 60m ago')" ]
    BORG_RESUME_NOW_EPOCH=$((T0 + 3601)) run _rd_guardian
    [ "$output" = "$(_row WARN resume-guardian 'usage guardian last active 1h ago' 'the guardian looks dead; resume runs its own probe, so this is a warning only')" ]
}

@test "guardian: the newest of the three stamps decides" {
    BORG_RESUME_DOCTOR_GUARDIAN_MAX_AGE=3600
    _guardian '{"last_ok_at":"2000-01-01T00:00:00Z","last_swept_at":"2000-01-02T00:10:00Z","last_unknown_at":"2000-01-01T12:00:00Z"}'
    BORG_RESUME_NOW_EPOCH=$((T0 + 1200)) run _rd_guardian
    [ "$output" = "$(_row OK resume-guardian 'usage guardian active 10m ago')" ]
    _guardian '{"last_ok_at":"2000-01-01T00:00:00Z","last_swept_at":"2000-01-01T00:10:00Z","last_unknown_at":"2000-01-02T00:05:00Z"}'
    run _rd_guardian
    [ "$output" = "$(_row OK resume-guardian 'usage guardian active 11m ago')" ]
}

@test "guardian: unparseable stamps fall back to the state file's own modification time" {
    BORG_RESUME_DOCTOR_GUARDIAN_MAX_AGE=3600
    _guardian '{"last_ok_at":"yesterday-ish"}'
    _touch_at "$BORG_USAGE_GUARDIAN_STATE" 400
    BORG_RESUME_NOW_EPOCH=$((T0 + 1000)) run _rd_guardian
    [ "$output" = "$(_row OK resume-guardian 'usage guardian active 10m ago')" ]
}

# ── _rd_allowlist ────────────────────────────────────────────────────────────────────────────────────────────────

_allow() { # _allow <entry>...
    local json
    json="$(printf '%s\n' "$@" | jq -R . | jq -s '{permissions:{allow:.}}')"
    printf '%s\n' "$json" > "$HOME/.claude/settings.json"
}

@test "allowlist: unreadable settings is a FAIL naming the path, or OFF when opted out" {
    run _rd_allowlist 0
    [ "$output" = "$(_row FAIL resume-allow "global settings.json not readable ($HOME/.claude/settings.json)" 'run: borg setup')" ]
    run _rd_allowlist 1
    [ "$output" = "$(_row OFF resume-allow 'opted out (BORG_RESUME_WATCH=0 at install)')" ]
}

@test "allowlist: all three entries present is OK" {
    _allow 'Bash(~/.claude/bin/borg-resume:*)' 'Bash(borg-resume:*)' 'Read(~/.local/state/borg/resume/**)'
    run _rd_allowlist 0
    [ "$output" = "$(_row OK resume-allow 'the three borg-resume allowlist entries are present')" ]
}

@test "allowlist: the absolute spelling of the Read entry is accepted" {
    _allow 'Bash(~/.claude/bin/borg-resume:*)' 'Bash(borg-resume:*)' 'Read(/abs/state/borg/resume/**)'
    run _rd_allowlist 0
    [[ "$output" == "OK"$'\t'* ]] || false
}

@test "allowlist: each missing entry is named, and only the missing ones" {
    _allow 'Bash(borg-resume:*)'
    run _rd_allowlist 0
    [ "$output" = "$(_row FAIL resume-allow 'missing from settings.json allow: Bash(~/.claude/bin/borg-resume:*) Read(~/.local/state/borg/resume/**)' 'without them resume prompts for permission and stalls: run: borg setup')" ]
    _allow 'Bash(~/.claude/bin/borg-resume:*)' 'Read(~/.local/state/borg/resume/**)'
    run _rd_allowlist 0
    [[ "$output" == *"missing from settings.json allow: Bash(borg-resume:*)"$'\t'* ]] || false
}

@test "allowlist: a near-miss entry does not count" {
    _allow 'Bash(~/.claude/bin/borg-resume:*)' 'Bash(borg-resume:* )' 'Read(~/.local/state/borg/other/**)'
    run _rd_allowlist 0
    [[ "$output" == *"missing from settings.json allow: Bash(borg-resume:*) Read(~/.local/state/borg/resume/**)"$'\t'* ]] || false
}

@test "allowlist: settings that are not JSON read as an empty list and name all three" {
    echo 'not json' > "$HOME/.claude/settings.json"
    run _rd_allowlist 0
    [[ "$output" == *"missing from settings.json allow: Bash(~/.claude/bin/borg-resume:*) Bash(borg-resume:*) Read(~/.local/state/borg/resume/**)"$'\t'* ]] || false
}

@test "allowlist: missing entries are OFF, not FAIL, for an opted-out install" {
    _allow 'Bash(borg-resume:*)'
    run _rd_allowlist 1
    [ "$output" = "$(_row OFF resume-allow 'opted out (BORG_RESUME_WATCH=0 at install)')" ]
}

@test "allowlist: present entries are OK even for an opted-out install" {
    _allow 'Bash(~/.claude/bin/borg-resume:*)' 'Bash(borg-resume:*)' 'Read(~/.local/state/borg/resume/**)'
    run _rd_allowlist 1
    [[ "$output" == "OK"$'\t'* ]] || false
}

# ── _rd_lib ──────────────────────────────────────────────────────────────────────────────────────────────────────

_lib_repo() {
    BORG_HOME="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$BORG_HOME/bin" "$BORG_HOME/lib/borg"
    echo 'a.sh b.sh' > "$BORG_HOME/bin/borg-resume"
    : > "$BORG_HOME/lib/borg/a.sh"
    : > "$BORG_HOME/lib/borg/b.sh"
}

@test "lib: an underivable list is a WARN" {
    BORG_HOME="$BATS_TEST_TMPDIR/none"
    mkdir -p "$BORG_HOME"
    run _rd_lib 0 0
    [ "$output" = "$(_row WARN resume-lib 'cannot derive the required lib list from bin/borg-resume')" ]
}

@test "lib: every required file installed is OK with the count and the directory" {
    _lib_repo
    mkdir -p "$HOME/.claude/lib/borg"
    : > "$HOME/.claude/lib/borg/a.sh"
    : > "$HOME/.claude/lib/borg/b.sh"
    run _rd_lib 1 1
    [ "$output" = "$(_row OK resume-lib "all 2 lib files present in $HOME/.claude/lib/borg")" ]
}

@test "lib: a missing install directory is one FAIL, plus the hook row when bin and hook are both there" {
    _lib_repo
    run _rd_lib 1 1
    [ "${lines[0]}" = "$(_row FAIL resume-lib "$HOME/.claude/lib/borg is missing" 'run: borg setup')" ]
    [ "${lines[1]}" = "$(_row FAIL resume-hook 'the borg-resume hook is installed but its lib is missing, so every event is dropped' 'run: borg setup')" ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "lib: partial install names the count and the missing files" {
    _lib_repo
    mkdir -p "$HOME/.claude/lib/borg"
    : > "$HOME/.claude/lib/borg/a.sh"
    run _rd_lib 0 0
    [ "$output" = "$(_row FAIL resume-lib '1 of 2 lib files missing: b.sh' 'run: borg setup')" ]
}

@test "lib: the hook row needs both the bin and the hook" {
    _lib_repo
    run _rd_lib 1 0
    [ "${#lines[@]}" -eq 1 ]
    run _rd_lib 0 1
    [ "${#lines[@]}" -eq 1 ]
}

# ── _rd_switch ───────────────────────────────────────────────────────────────────────────────────────────────────

@test "switch: off, paused by sentinel, stopped by env, with the env winning over the sentinel" {
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/rd"
    mkdir -p "$BORG_RESUME_DIR"
    run _rd_switch
    [ "$output" = "$(_row INFO resume-switch 'off (injection allowed)')" ]
    : > "$BORG_RESUME_DIR/DISABLED"
    run _rd_switch
    [ "$output" = "$(_row INFO resume-switch 'paused (DISABLED sentinel present): recording continues, nothing is injected' 'resume with: borg resume unpause')" ]
    BORG_RESUME_DISABLE=1 run _rd_switch
    [ "$output" = "$(_row INFO resume-switch 'BORG_RESUME_DISABLE=1 in this shell: recording and injection are stopped')" ]
}

@test "switch: BORG_RESUME_DISABLE with any other value does not stop anything" {
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/rd"
    BORG_RESUME_DISABLE=0 run _rd_switch
    [ "$output" = "$(_row INFO resume-switch 'off (injection allowed)')" ]
}

# ── borg_resume_doctor_rows ──────────────────────────────────────────────────────────────────────────────────────

@test "rows: nothing installed is one INFO row and nothing else" {
    run borg_resume_doctor_rows lbl
    [ "$status" -eq 0 ]
    [ "$output" = "$(_row INFO borg-resume 'not installed (run: borg setup to enable automatic resume)')" ]
}

@test "rows: any single installed piece replaces the not-installed row with the full check list" {
    local piece
    for piece in bin hook plist lib; do
        rm -rf "$HOME/.claude" "$HOME/Library"
        mkdir -p "$HOME/.claude"
        case "$piece" in
            bin) mkdir -p "$HOME/.claude/bin"; printf '#!/bin/sh\n' > "$HOME/.claude/bin/borg-resume"; chmod +x "$HOME/.claude/bin/borg-resume" ;;
            hook) mkdir -p "$HOME/.claude/hooks"; : > "$HOME/.claude/hooks/borg-resume-hook.sh" ;;
            plist) mkdir -p "$HOME/Library/LaunchAgents"; : > "$HOME/Library/LaunchAgents/lbl.plist" ;;
            lib) mkdir -p "$HOME/.claude/lib/borg" ;;
        esac
        _launchctl 113 'gone'
        run borg_resume_doctor_rows lbl
        [ "$status" -eq 0 ]
        [[ "$output" != *"enable automatic resume"* ]] || false
        [ "$(printf '%s\n' "$output" | cut -f2 | tr '\n' ' ')" = "resume-watch resume-log resume-probe resume-guardian resume-allow resume-lib resume-switch " ]
    done
}

@test "rows: the opt-out sentinel file and BORG_RESUME_WATCH=0 both switch the watcher rows to OFF" {
    mkdir -p "$HOME/.claude/lib/borg"
    export BORG_RESUME_DIR="$BATS_TEST_TMPDIR/rd"
    mkdir -p "$BORG_RESUME_DIR"
    _launchctl 113 'gone'
    : > "$BORG_RESUME_DIR/WATCH_OPTOUT"
    run borg_resume_doctor_rows lbl
    [ "$(printf '%s\n' "$output" | grep -c '^OFF')" -eq 4 ]
    rm "$BORG_RESUME_DIR/WATCH_OPTOUT"
    BORG_RESUME_WATCH=0 run borg_resume_doctor_rows lbl
    [ "$(printf '%s\n' "$output" | grep -c '^OFF')" -eq 4 ]
    BORG_RESUME_WATCH=1 run borg_resume_doctor_rows lbl
    [ "$(printf '%s\n' "$output" | grep -c '^OFF')" -eq 0 ]
}

@test "rows: always returns 0 even when every check fails" {
    mkdir -p "$HOME/.claude/lib/borg"
    _launchctl 113 'gone'
    run borg_resume_doctor_rows lbl
    [ "$status" -eq 0 ]
    [[ "$output" == *"FAIL"* ]] || false
}

@test "rows: never calls a mutating launchctl verb" {
    mkdir -p "$HOME/.claude/lib/borg"
    cat > "$MOCK_BIN/launchctl" <<EOF
#!/usr/bin/env bash
echo "\$1" >> "$BATS_TEST_TMPDIR/verbs"
exit 113
EOF
    chmod +x "$MOCK_BIN/launchctl"
    run borg_resume_doctor_rows lbl
    [ "$(sort -u "$BATS_TEST_TMPDIR/verbs")" = "print" ]
}
