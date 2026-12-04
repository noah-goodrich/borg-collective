#!/usr/bin/env bats
# The eval run history's shell edges: the report CLI as `make`/launchd will call it, and the cortex live harness's
# preflight abort leaving a record. The logic (Wilson, trends, parsing) is pytest's: borg_core/evals/test_history.py.
# Nothing here reaches a model or the real history file: BORG_EVAL_HISTORY always names a file under the test tmp.

load test_helper/setup

setup() {
    setup_temp_dirs
    export BORG_EVAL_HISTORY="$BATS_TEST_TMPDIR/history.jsonl"
}

@test "history --report: a missing file prints nothing and exits 0" {
    run env PYTHONPATH="$BORG_HOME" python3 -m borg_core.evals.history --report
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "history --report: prints an interval per case and the per-SHA trend" {
    for v in pass pass fail; do
        PYTHONPATH="$BORG_HOME" python3 -m borg_core.evals.history --record --harness h --case P1 --verdict "$v" --sha abcdef0123
    done
    run env PYTHONPATH="$BORG_HOME" python3 -m borg_core.evals.history --report
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == "h/P1  n=3 pass=2 skip=0 error=0  wilson95=[0.208, 0.939]" ]] || false
    [ "${lines[1]}" = "trend h/P1  abcdef0:2/3" ]
}

@test "history: the default store is under the state root, not the config dir" {
    unset BORG_EVAL_HISTORY
    PYTHONPATH="$BORG_HOME" python3 -m borg_core.evals.history --record --harness h --case P1 --verdict skip --reason r
    [ -f "$XDG_STATE_HOME/borg/evals/history.jsonl" ]
}

@test "cortex live.sh: a missing tool aborts with one error record naming it" {
    local real
    real="$(command -v python3)"
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    ln -sf "$real" "$BATS_TEST_TMPDIR/bin/python3"
    run env PATH="$BATS_TEST_TMPDIR/bin" BORG_EVAL_HISTORY="$BORG_EVAL_HISTORY" "$(command -v bash)" "$BORG_HOME/evals/cortex-agents/live.sh"
    [ "$status" -eq 2 ]
    [ "$(wc -l < "$BORG_EVAL_HISTORY")" -eq 1 ]
    run jq -r '"\(.harness)/\(.case) \(.verdict) \(.reason)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "cortex-agents/preflight error cortex not found on PATH; the live run cannot start" ]
}

@test "link-next live.sh: a missing claude aborts with one error record naming it" {
    local real
    real="$(command -v python3)"
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    ln -sf "$real" "$BATS_TEST_TMPDIR/bin/python3"
    run env PATH="$BATS_TEST_TMPDIR/bin" BORG_EVAL_HISTORY="$BORG_EVAL_HISTORY" "$(command -v bash)" "$BORG_HOME/evals/link-next/live.sh"
    [ "$status" -eq 2 ]
    run jq -r '"\(.harness)/\(.case) \(.verdict) \(.reason) \(.cli_version)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "link-next/preflight error claude CLI not found on PATH null" ]
}

_stub_claude_bin() {
    local dir="$1" version="$2" plugin_rc="${3:-0}" partial="${4:-}" body=""
    mkdir -p "$dir"
    if [ -n "$partial" ]; then
        body='while [ $# -gt 0 ]; do [ "$1" = --output-dir ] && out="$2"; shift; done; mkdir -p "$out"; '
        body="$body"'echo "{\"partialReason\":\"cost_ceiling\"}" > "$out/aggregate-result.json"; '
    fi
    printf '#!/bin/sh\ncase "$1" in\n    --version) echo "%s (Claude Code)" ;;\n    plugin) %sexit %s ;;\nesac\n' \
        "$version" "$body" "$plugin_rc" > "$dir/claude"
    chmod +x "$dir/claude"
}

@test "link-next live.sh: an error after the launch keeps the version of the claude that ran, never BORG_CLAUDE_BIN's" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/ran" 6.6.6 130
    _stub_claude_bin "$BATS_TEST_TMPDIR/other" 9.9.9
    run env PATH="$BATS_TEST_TMPDIR/ran:$PATH" BORG_CLAUDE_BIN="$BATS_TEST_TMPDIR/other/claude" \
        BORG_EVAL_HISTORY="$BORG_EVAL_HISTORY" bash "$BORG_HOME/evals/link-next/live.sh" --case next-rows-chooser
    [ "$status" -eq 1 ]
    run jq -r '"\(.verdict):\(.reason):\(.cli_version)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "error:runner interrupted (exit 130):6.6.6" ]
}

@test "link-next live.sh: a fail and a skip after the launch each name the binary that ran" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/ran" 6.6.6 1
    run env PATH="$BATS_TEST_TMPDIR/ran:$PATH" BORG_EVAL_HISTORY="$BORG_EVAL_HISTORY" \
        bash "$BORG_HOME/evals/link-next/live.sh" --case next-rows-chooser
    run jq -r '"\(.verdict):\(.cli_version)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "fail:6.6.6" ]
    rm "$BORG_EVAL_HISTORY"
    _stub_claude_bin "$BATS_TEST_TMPDIR/ran" 6.6.6 2 ceiling
    run env PATH="$BATS_TEST_TMPDIR/ran:$PATH" BORG_EVAL_HISTORY="$BORG_EVAL_HISTORY" \
        bash "$BORG_HOME/evals/link-next/live.sh" --case next-rows-chooser
    run jq -r '"\(.verdict):\(.cli_version)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "skip:6.6.6" ]
}

@test "link-next live.sh: a relative PATH entry still records the version of the claude that ran" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/rel/bin" 6.6.6 130
    cd "$BATS_TEST_TMPDIR/rel"
    run env PATH="bin:$PATH" BORG_EVAL_HISTORY="$BORG_EVAL_HISTORY" \
        bash "$BORG_HOME/evals/link-next/live.sh" --case next-rows-chooser
    [ "$status" -eq 1 ]
    run jq -r '"\(.verdict):\(.cli_version)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "error:6.6.6" ]
}

# A copy of the checkout for a harness that rm -rf's its own evals/*/out, and a stub claude that answers the probe, a
# plain `-p` (one result object) and --version. The version is 6.6.6 unless a `version` file beside the stub says
# otherwise, and a `bump` file beside it makes a plain `-p` run rewrite that file to 7.7.7: an auto-update in mid-run.
# __pycache__ is excluded because a .pyc that vanishes mid-copy makes rsync exit 24.
_checkout_copy() {
    SANDBOX="$BATS_TEST_TMPDIR/checkout"
    mkdir -p "$SANDBOX" "$BATS_TEST_TMPDIR/stubbin"
    rsync -a --exclude=.git --exclude=.venv --exclude=node_modules --exclude=__pycache__ --exclude='evals/*/out' \
        "$BORG_HOME/" "$SANDBOX/"
    cat > "$BATS_TEST_TMPDIR/stubbin/claude" <<'STUB'
#!/bin/sh
case "$*" in
  --version*) echo "$(cat "${0%/*}/version" 2>/dev/null || echo 6.6.6) (Claude Code)"; exit 0 ;;
  *"reply with the single word READY"*) echo READY; exit 0 ;;
esac
[ -e "${0%/*}/bump" ] && echo 7.7.7 > "${0%/*}/version"
printf '{"type":"result","subtype":"success","total_cost_usd":0.1,"num_turns":1,"usage":{},"modelUsage":{}}\n'
STUB
    chmod +x "$BATS_TEST_TMPDIR/stubbin/claude"
}

@test "lifecycle-manifests run.sh: a launched case names the claude that ran, a refused launch names none" {
    _checkout_copy
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" EVAL_CASES=P1 BORG_EVAL_REPO="$SANDBOX" \
        bash "$SANDBOX/evals/lifecycle-manifests/run.sh"
    run jq -r 'select(.case == "P1") | .cli_version' "$BORG_EVAL_HISTORY"
    [ "$output" = "6.6.6" ]
    rm "$BORG_EVAL_HISTORY"
    sed -i.bak 's/Objective: %s/Objective: manifest %s/' "$SANDBOX/evals/lifecycle-manifests/fixtures.sh"
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" EVAL_CASES=P1 BORG_EVAL_REPO="$SANDBOX" \
        bash "$SANDBOX/evals/lifecycle-manifests/run.sh"
    run jq -r 'select(.case == "P1") | .cli_version' "$BORG_EVAL_HISTORY"
    [ "$output" = "null" ]
}

@test "agent-gates live.sh: a retry whose setup fails keeps the version of the claude attempt 1 ran" {
    _checkout_copy
    local real
    real="$(command -v python3)"
    {
        printf '#!/bin/sh\nif [ "$2" = setup ]; then\n    n=$(cat "%s/n" 2>/dev/null || echo 0)\n' "$BATS_TEST_TMPDIR"
        printf '    echo $((n + 1)) > "%s/n"\n' "$BATS_TEST_TMPDIR"
        printf '    [ "$n" -ge 1 ] && { echo "setup failed" >&2; exit 1; }\n'
        printf 'fi\nexec "%s" "$@"\n' "$real"
    } > "$BATS_TEST_TMPDIR/py"
    chmod +x "$BATS_TEST_TMPDIR/py"
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" BORG_EVAL_REPO="$SANDBOX" BORG_EVAL_PYTHON="$BATS_TEST_TMPDIR/py" \
        bash "$SANDBOX/evals/agent-gates/live.sh" --case NP3
    [ "$(cat "$BATS_TEST_TMPDIR/n")" -ge 2 ]
    run jq -r 'select(.case == "NP3") | "\(.verdict):\(.cli_version)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "error:6.6.6" ]
}

@test "session-load run.sh: a relative BORG_EVAL_CLAUDE launches and records the version of the claude that ran" {
    _checkout_copy
    mkdir -p "$BATS_TEST_TMPDIR/rel"
    cp "$BATS_TEST_TMPDIR/stubbin/claude" "$BATS_TEST_TMPDIR/rel/claude"
    cd "$BATS_TEST_TMPDIR"
    run env BORG_EVAL_CLAUDE=rel/claude BORG_EVAL_REPO="$SANDBOX" bash "$SANDBOX/evals/session-load/run.sh"
    run jq -r '.cli_version' "$BORG_EVAL_HISTORY"
    [ "${lines[0]}" = "6.6.6" ]
}

@test "link-next live.sh: an update during the run records the version read at the launch, not the one on disk now" {
    mkdir -p "$BATS_TEST_TMPDIR/ran"
    echo 6.6.6 > "$BATS_TEST_TMPDIR/ran/version"
    cat > "$BATS_TEST_TMPDIR/ran/claude" <<'STUB'
#!/bin/sh
case "$1" in
    --version) echo "$(cat "${0%/*}/version") (Claude Code)" ;;
    plugin) echo 7.7.7 > "${0%/*}/version"; exit 1 ;;
esac
STUB
    chmod +x "$BATS_TEST_TMPDIR/ran/claude"
    run env PATH="$BATS_TEST_TMPDIR/ran:$PATH" BORG_EVAL_HISTORY="$BORG_EVAL_HISTORY" \
        bash "$BORG_HOME/evals/link-next/live.sh" --case next-rows-chooser
    [ "$(cat "$BATS_TEST_TMPDIR/ran/version")" = 7.7.7 ]
    run jq -r '"\(.verdict):\(.cli_version)"' "$BORG_EVAL_HISTORY"
    [ "$output" = "fail:6.6.6" ]
}

@test "agent-gates live.sh: an update during the run records the version read at the last launch, not the one now" {
    _checkout_copy
    touch "$BATS_TEST_TMPDIR/stubbin/bump"
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" BORG_EVAL_REPO="$SANDBOX" \
        bash "$SANDBOX/evals/agent-gates/live.sh" --case NP1
    [ "$(cat "$BATS_TEST_TMPDIR/stubbin/version")" = 7.7.7 ]
    run jq -r 'select(.case == "NP1") | .cli_version' "$BORG_EVAL_HISTORY"
    [ "$output" = "6.6.6" ]
}

# The triggers worker with only the environment its header documents: a hand run. A stub that answers --version and
# nothing else, and a stored stream that answered under the stub's version.
_triggers_worker_env() {
    _checkout_copy
    TRG_OUT="$BATS_TEST_TMPDIR/trg"
    mkdir -p "$TRG_OUT/streams" "$BATS_TEST_TMPDIR/sbx"
    printf 'borg-collective\n' > "$TRG_OUT/expected-plugins.txt"
    TRG_SKILL="$(ls "$SANDBOX/evals/triggers"/*.json | head -n 1)"
    TRG_ID="$(jq -r '.[0].id' "$TRG_SKILL")"
    TRG_SKILL="$(basename "$TRG_SKILL" .json)"
}

@test "triggers live.sh --worker: a RERECORD of a stored stream keeps the version that stream observed" {
    _triggers_worker_env
    printf '{"type":"system","subtype":"init","claude_code_version":"6.6.6","model":"m","plugins":[]}\n' \
        > "$TRG_OUT/streams/isolated-$TRG_ID.jsonl"
    printf '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.01,"num_turns":1}\n' \
        >> "$TRG_OUT/streams/isolated-$TRG_ID.jsonl"
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" BORG_EVAL_REPO="$SANDBOX" PLUGIN="$TRG_OUT/plugin" OUT="$TRG_OUT" \
        EXPECT="$TRG_OUT/expected-plugins.txt" MODEL=sonnet BUDGET=1 RECORD=1 SBX_ROOT="$BATS_TEST_TMPDIR/sbx" \
        RERECORD=1 \
        CLAUDE_BIN="$BATS_TEST_TMPDIR/stubbin/claude" CLIVER=6.6.6 \
        bash "$SANDBOX/evals/triggers/live.sh" --worker isolated "$TRG_SKILL" "$TRG_ID"
    [ "$status" -eq 0 ]
    run jq -r '.cli_version' "$BORG_EVAL_HISTORY"
    [ "$output" = "6.6.6" ]
}

@test "triggers live.sh --worker: a hand run without CLAUDE_BIN or CLIVER resolves both instead of aborting" {
    _triggers_worker_env
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" BORG_EVAL_REPO="$SANDBOX" PLUGIN="$TRG_OUT/plugin" OUT="$TRG_OUT" \
        EXPECT="$TRG_OUT/expected-plugins.txt" MODEL=sonnet BUDGET=1 RECORD=1 SBX_ROOT="$BATS_TEST_TMPDIR/sbx" \
        bash "$SANDBOX/evals/triggers/live.sh" --worker isolated "$TRG_SKILL" "$TRG_ID"
    [ "$status" -eq 0 ]
    [[ "$output" != *"unbound variable"* ]] || false
    run jq -r '.cli_version' "$BORG_EVAL_HISTORY"
    [ "$output" = "6.6.6" ]
}

# borg_claude_launch's own contract, driven through a bash -c so the state it sets in the calling shell is visible.
@test "borg_claude_launch: a --cwd it cannot enter starts no claude and records no version" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/ran" 6.6.6
    run env PATH="$BATS_TEST_TMPDIR/ran:$PATH" CLAUDE_BIN="" bash -c '
        . "$1/lib/borg/claude-bin.sh"
        borg_claude_launch --cwd "$2/missing" -p hi
        echo "rc=$? ran=[$CLAUDE_RAN] version=[$CLAUDE_RAN_VERSION]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [[ "$output" == *"rc=126 ran=[] version=[]" ]] || false
    run env PATH="$BATS_TEST_TMPDIR/ran:$PATH" CLAUDE_BIN="" bash -c '
        . "$1/lib/borg/claude-bin.sh"
        borg_claude_launch --cwd "$2" -p hi
        echo "rc=$? ran=[${CLAUDE_RAN##*/}] version=[$CLAUDE_RAN_VERSION]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [[ "$output" == *"rc=0 ran=[claude] version=[6.6.6]" ]] || false
}

@test "borg_claude_version: a --version that never returns is bounded and reads as no version" {
    mkdir -p "$BATS_TEST_TMPDIR/slow"
    printf '#!/bin/sh\n/bin/sleep 30\n' > "$BATS_TEST_TMPDIR/slow/claude"
    chmod +x "$BATS_TEST_TMPDIR/slow/claude"
    local start=$SECONDS
    run env BORG_CLAUDE_VERSION_TIMEOUT=1 bash -c '
        . "$1/lib/borg/claude-bin.sh"
        echo "version=[$(borg_claude_version "$2/slow/claude")]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[]" ]
    [ $((SECONDS - start)) -lt 15 ]
}

@test "borg_claude_version: a leading-zero or zero timeout is read as base 10 and never drops a fast version" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/fast" 6.6.6
    local t
    for t in 09 08 0 00 x ''; do
        run env BORG_CLAUDE_VERSION_TIMEOUT="$t" bash -c '
            . "$1/lib/borg/claude-bin.sh"
            echo "version=[$(borg_claude_version "$2/fast/claude" 2>&1)]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
        [ "$output" = "version=[6.6.6]" ]
    done
}

@test "borg_claude_version: a set -euo pipefail caller gets the version fast, the watchdog's kills do not abort it" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/fast" 1.2.3
    local start=$SECONDS
    run env BORG_CLAUDE_VERSION_TIMEOUT=3 /bin/bash -c '
        set -euo pipefail
        . "$1/lib/borg/claude-bin.sh"
        _borg_claude_version_run "$2/fast/claude"
        echo "version=[$_BORG_CLAUDE_VERSION]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[1.2.3]" ]
    [ $((SECONDS - start)) -lt 4 ]
}

@test "borg_claude_version: a set -E caller's ERR trap is not inherited by the watchdog, which logs to a file" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/fast" 1.2.3
    run env BORG_CLAUDE_VERSION_TIMEOUT=3 /bin/bash -c '
        set -E
        trap "echo ERRTRAP >> \"$3\"" ERR
        . "$1/lib/borg/claude-bin.sh"
        _borg_claude_version_run "$2/fast/claude"
        echo "version=[$_BORG_CLAUDE_VERSION]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR/err.log"
    [ "$output" = "version=[1.2.3]" ]
    [ ! -s "$BATS_TEST_TMPDIR/err.log" ]
}

@test "borg_claude_version: a descendant that holds the output open is bounded, killed, and no timer is left" {
    mkdir -p "$BATS_TEST_TMPDIR/holder"
    printf '#!/bin/sh\n/bin/sleep 30 &\necho $! > "%s/holder.pid"\nexit 0\n' "$BATS_TEST_TMPDIR" \
        > "$BATS_TEST_TMPDIR/holder/claude"
    chmod +x "$BATS_TEST_TMPDIR/holder/claude"
    local start=$SECONDS
    run env BORG_CLAUDE_VERSION_TIMEOUT=47 bash -c '
        . "$1/lib/borg/claude-bin.sh"
        echo "version=[$(borg_claude_version "$2/holder/claude")]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[]" ]
    [ $((SECONDS - start)) -lt 10 ]
    local pid i gone=0
    pid="$(cat "$BATS_TEST_TMPDIR/holder.pid")"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        kill -0 "$pid" 2>/dev/null || { gone=1; break; }
        sleep 0.1
    done
    [ "$gone" = 1 ]
    ! pgrep -f 'sleep 47' >/dev/null
}

@test "borg_claude_version: a fast probe returns at once and leaves no timer process behind" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/fast" 6.6.6
    local start=$SECONDS
    run env BORG_CLAUDE_VERSION_TIMEOUT=46 bash -c '
        . "$1/lib/borg/claude-bin.sh"
        echo "version=[$(borg_claude_version "$2/fast/claude")]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[6.6.6]" ]
    [ $((SECONDS - start)) -lt 3 ]
    ! pgrep -f 'sleep 46' >/dev/null
}

@test "borg_claude_version: a probe that leaves its group and hangs is bounded, killed, and reads as no version" {
    mkdir -p "$BATS_TEST_TMPDIR/escape"
    printf '#!/bin/sh\nexec perl -e "setpgrp(0, getpgrp(getppid())); sleep 33"\n' > "$BATS_TEST_TMPDIR/escape/claude"
    chmod +x "$BATS_TEST_TMPDIR/escape/claude"
    local start=$SECONDS
    run env BORG_CLAUDE_VERSION_TIMEOUT=1 bash -c '
        . "$1/lib/borg/claude-bin.sh"
        echo "version=[$(borg_claude_version "$2/escape/claude")]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[]" ]
    [ $((SECONDS - start)) -lt 10 ]
    ! pgrep -f 'sleep 33' >/dev/null
}

@test "borg_claude_version: a probe that prints a version and is then SIGKILLed still records the version" {
    mkdir -p "$BATS_TEST_TMPDIR/killed"
    printf '#!/bin/sh\necho "1.2.3 (Claude Code)"\nkill -9 $$\n' > "$BATS_TEST_TMPDIR/killed/claude"
    chmod +x "$BATS_TEST_TMPDIR/killed/claude"
    run env bash -c '
        . "$1/lib/borg/claude-bin.sh"
        echo "version=[$(borg_claude_version "$2/killed/claude")]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[1.2.3]" ]
}

@test "borg_claude_version: a TERM to the caller mid-probe leaves no temp file or probe, and its own trap runs" {
    mkdir -p "$BATS_TEST_TMPDIR/slowp" "$BATS_TEST_TMPDIR/tmpd"
    printf "#!/bin/sh\necho \$\$ > %s/started\nexec /bin/sleep 44\n" "$BATS_TEST_TMPDIR" \
        > "$BATS_TEST_TMPDIR/slowp/claude"
    chmod +x "$BATS_TEST_TMPDIR/slowp/claude"
    TMPDIR="$BATS_TEST_TMPDIR/tmpd" BORG_CLAUDE_VERSION_TIMEOUT=40 bash -c '
        . "$1/lib/borg/claude-bin.sh"
        trap "echo caller-term > \"$2/trapped\"; exit 3" TERM
        borg_claude_version "$2/slowp/claude" > "$2/out"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR" &
    local caller=$! i
    for i in $(seq 1 50); do
        [ -s "$BATS_TEST_TMPDIR/started" ] && break
        sleep 0.1
    done
    [ -s "$BATS_TEST_TMPDIR/started" ]
    local start=$SECONDS
    kill -TERM "$caller"
    wait "$caller" || true
    [ $((SECONDS - start)) -lt 10 ]
    [ "$(cat "$BATS_TEST_TMPDIR/trapped")" = caller-term ]
    for i in $(seq 1 30); do
        [ -z "$(ls -A "$BATS_TEST_TMPDIR/tmpd")" ] && break
        sleep 0.1
    done
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/tmpd")" ]
    for i in $(seq 1 30); do
        pgrep -f 'sleep 44' >/dev/null || break
        sleep 0.1
    done
    ! pgrep -f 'sleep 44' >/dev/null
}

@test "borg_claude_version: an INT to the caller mid-probe leaves no temp file or probe, and its own trap runs" {
    mkdir -p "$BATS_TEST_TMPDIR/slowi" "$BATS_TEST_TMPDIR/tmpd"
    printf "#!/bin/sh\necho \$\$ > %s/started\nexec /bin/sleep 45\n" "$BATS_TEST_TMPDIR" \
        > "$BATS_TEST_TMPDIR/slowi/claude"
    chmod +x "$BATS_TEST_TMPDIR/slowi/claude"
    TMPDIR="$BATS_TEST_TMPDIR/tmpd" BORG_CLAUDE_VERSION_TIMEOUT=40 perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' \
        /bin/bash -c '
        . "$1/lib/borg/claude-bin.sh"
        trap "echo caller-int > \"$2/trapped-int\"; exit 3" INT
        borg_claude_version "$2/slowi/claude" > "$2/out"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR" &
    local caller=$! i
    for i in $(seq 1 50); do
        [ -s "$BATS_TEST_TMPDIR/started" ] && break
        sleep 0.1
    done
    [ -s "$BATS_TEST_TMPDIR/started" ]
    local start=$SECONDS
    kill -INT "$caller"
    wait "$caller" || true
    [ $((SECONDS - start)) -lt 10 ]
    [ "$(cat "$BATS_TEST_TMPDIR/trapped-int")" = caller-int ]
    for i in $(seq 1 30); do
        [ -z "$(ls -A "$BATS_TEST_TMPDIR/tmpd")" ] && break
        sleep 0.1
    done
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/tmpd")" ]
    for i in $(seq 1 30); do
        pgrep -f 'sleep 45' >/dev/null || break
        sleep 0.1
    done
    ! pgrep -f 'sleep 45' >/dev/null
}

@test "borg_claude_version: the caller's INT and TERM traps and job-control setting are the same afterwards" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/fast" 6.6.6
    run bash -c '
        . "$1/lib/borg/claude-bin.sh"
        trap "echo mine" INT
        before="$(trap -p INT TERM)"
        borg_claude_version "$2/fast/claude" > /dev/null
        after="$(trap -p INT TERM)"
        case $- in *m*) echo job-control-left-on ;; esac
        [ "$before" = "$after" ] && echo same' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = same ]
}

@test "borg_claude_version: a timeout prints nothing on the caller's stderr (no 'Killed: 9' job notice)" {
    mkdir -p "$BATS_TEST_TMPDIR/slow"
    printf '#!/bin/sh\nexec /bin/sleep 43\n' > "$BATS_TEST_TMPDIR/slow/claude"
    chmod +x "$BATS_TEST_TMPDIR/slow/claude"
    BORG_CLAUDE_VERSION_TIMEOUT=1 /bin/bash -c '
        . "$1/lib/borg/claude-bin.sh"
        v="$(borg_claude_version "$2/slow/claude")"
        borg_claude_version "$2/slow/claude" > /dev/null
        echo "version=[$v]" > "$2/out"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR" 2> "$BATS_TEST_TMPDIR/err"
    [ "$(cat "$BATS_TEST_TMPDIR/out")" = "version=[]" ]
    [ ! -s "$BATS_TEST_TMPDIR/err" ]
}

@test "borg_claude_version: the caller's \$! and its own background job are untouched, also from a background caller" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/fast" 6.6.6
    run env CLAUDE_BIN="$BATS_TEST_TMPDIR/fast/claude" /bin/bash -c '
        . "$1/lib/borg/claude-bin.sh"
        sleep 2 &
        bg=$!
        v="$(borg_claude_version "$2/fast/claude")"
        borg_claude_launch -p hi > /dev/null 2>&1 || true
        [ "$!" = "$bg" ] && echo bang-same
        wait "$bg"; echo "wait=$? v=$v"
        t="$2"; f() { echo "bg-version=$(borg_claude_version "$t/fast/claude")"; }
        f > "$2/bgout" & wait $!
        cat "$2/bgout"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "${lines[0]}" = bang-same ]
    [ "${lines[1]}" = "wait=0 v=6.6.6" ]
    [ "${lines[2]}" = "bg-version=6.6.6" ]
}

@test "borg_claude_version: under zsh the caller keeps running and its traps are unchanged (the probe does not run)" {
    command -v zsh >/dev/null || skip "zsh not installed"
    run zsh -c '
        . "$1/lib/borg/claude-bin.sh"
        trap "echo mine" INT
        before="$(trap)"
        _borg_claude_version_run fast
        echo "after [$_BORG_CLAUDE_VERSION]"
        [ "$before" = "$(trap)" ] && echo same' _ "$BORG_HOME"
    [ "${lines[0]}" = "after []" ]
    [ "${lines[1]}" = same ]
}

@test "borg_claude_version: the deadline is wall-clock, a hang is bounded, a failing tick sleep cannot cut it short" {
    mkdir -p "$BATS_TEST_TMPDIR/slow" "$BATS_TEST_TMPDIR/late"
    printf '#!/bin/sh\nexec /bin/sleep 42\n' > "$BATS_TEST_TMPDIR/slow/claude"
    printf '#!/bin/sh\n/bin/sleep 1\necho "4.5.6 (Claude Code)"\n' > "$BATS_TEST_TMPDIR/late/claude"
    chmod +x "$BATS_TEST_TMPDIR/slow/claude" "$BATS_TEST_TMPDIR/late/claude"
    local start=$SECONDS
    run env BORG_CLAUDE_VERSION_TIMEOUT=2 /bin/bash -c '
        . "$1/lib/borg/claude-bin.sh"
        echo "version=[$(borg_claude_version "$2/slow/claude")]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[]" ]
    [ $((SECONDS - start)) -le 4 ]
    run env BORG_CLAUDE_VERSION_TICK=not-a-number BORG_CLAUDE_VERSION_TIMEOUT=3 /bin/bash -c '
        . "$1/lib/borg/claude-bin.sh"
        echo "version=[$(borg_claude_version "$2/late/claude")]"' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$output" = "version=[4.5.6]" ]
}

@test "borg_claude_launch: CDPATH is ignored by the cwd check, so a directory only CDPATH finds is refused silently" {
    _stub_claude_bin "$BATS_TEST_TMPDIR/ran" 6.6.6
    mkdir -p "$BATS_TEST_TMPDIR/cd/work" "$BATS_TEST_TMPDIR/empty"
    run env PATH="$BATS_TEST_TMPDIR/ran:$PATH" CLAUDE_BIN="" CDPATH="$BATS_TEST_TMPDIR/cd" bash -c '
        cd "$2/empty" && . "$1/lib/borg/claude-bin.sh"
        borg_claude_launch --cwd work -p hi' _ "$BORG_HOME" "$BATS_TEST_TMPDIR"
    [ "$status" -eq 126 ]
    [[ "$output" != *"$BATS_TEST_TMPDIR/cd/work"* ]] || false
}

@test "lifecycle-manifests run.sh: the cases launch the claude on the allowlist PATH, not the host path" {
    _checkout_copy
    cp "$BATS_TEST_TMPDIR/stubbin/claude" "$BATS_TEST_TMPDIR/stubbin/claude.real"
    {
        printf '#!/bin/sh\n'
        printf 'case "$*" in --version*) ;; *"single word READY"*) echo "$0" >> "%s/probed"\n' "$BATS_TEST_TMPDIR"
        printf '  echo "$PATH" >> "%s/probed.path" ;;\n' "$BATS_TEST_TMPDIR"
        printf '  *) echo "$0" >> "%s/launched"; echo "$PATH" >> "%s/launched.path" ;; esac\n' \
            "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR"
        printf 'exec "%s/stubbin/claude.real" "$@"\n' "$BATS_TEST_TMPDIR"
    } > "$BATS_TEST_TMPDIR/stubbin/claude"
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" EVAL_CASES=P1 BORG_EVAL_REPO="$SANDBOX" \
        bash "$SANDBOX/evals/lifecycle-manifests/run.sh"
    [ -s "$BATS_TEST_TMPDIR/launched" ]
    [ -s "$BATS_TEST_TMPDIR/probed" ]
    [ "$(head -n 1 "$BATS_TEST_TMPDIR/probed")" = "$(head -n 1 "$BATS_TEST_TMPDIR/launched")" ]
    [[ "$(head -n 1 "$BATS_TEST_TMPDIR/launched")" == */lifecycle-manifests/out/bin/claude ]] || false
    [ "$(head -n 1 "$BATS_TEST_TMPDIR/probed.path")" = "$(head -n 1 "$BATS_TEST_TMPDIR/launched.path")" ]
}

@test "lifecycle-manifests run.sh: an allowlist missing a tool claude needs fails the readiness probe, not every case" {
    _checkout_copy
    sed -i.bak 's/ date / /' "$SANDBOX/evals/lifecycle-manifests/fixtures.sh"
    cp "$BATS_TEST_TMPDIR/stubbin/claude" "$BATS_TEST_TMPDIR/stubbin/claude.real"
    {
        printf '#!/bin/sh\n'
        printf 'case "$*" in *"single word READY"*) command -v date >/dev/null || { echo "Not logged in"; exit 1; };;\n'
        printf '  --version*) ;; *) echo "$0" >> "%s/launched" ;; esac\n' "$BATS_TEST_TMPDIR"
        printf 'exec "%s/stubbin/claude.real" "$@"\n' "$BATS_TEST_TMPDIR"
    } > "$BATS_TEST_TMPDIR/stubbin/claude"
    run env PATH="$BATS_TEST_TMPDIR/stubbin:$PATH" EVAL_CASES=P1 BORG_EVAL_REPO="$SANDBOX" \
        bash "$SANDBOX/evals/lifecycle-manifests/run.sh"
    [[ "$output" == *"claude is present but not usable: Not logged in"* ]] || false
    [ ! -e "$BATS_TEST_TMPDIR/launched" ]
}
