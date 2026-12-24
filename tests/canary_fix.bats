#!/usr/bin/env bats
# `borg canary fix --claude <candidate> --report <report>` (bin/borg-canary-fix): launch ONE unattended worker per
# candidate version, then record its outcome in <state root>/canary/fix-<version>.json.
# Everything is synthetic: `claude`, `gh` and `osascript` are stubs on PATH, the "repository" is a throwaway git repo
# with a local bare origin, and XDG_STATE_HOME points into the test tmp dir. No network, no real claude, no real PR.

setup() {
    BIN="${BATS_TEST_DIRNAME}/../bin/borg-canary-fix"
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
    export GIT_CONFIG_NOSYSTEM=1
    export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state"
    STATE="${XDG_STATE_HOME}/borg/canary"
    STUBS="${BATS_TEST_TMPDIR}/stubs"
    mkdir -p "$STUBS" "$XDG_STATE_HOME"
    export STUBS
    # A repository with a bare origin, so `git worktree add ... origin/main` works offline.
    git init -q --bare "${BATS_TEST_TMPDIR}/origin.git"
    git init -q -b main "${BATS_TEST_TMPDIR}/repo"
    git -C "${BATS_TEST_TMPDIR}/repo" commit -q --allow-empty -m init
    git -C "${BATS_TEST_TMPDIR}/repo" remote add origin "${BATS_TEST_TMPDIR}/origin.git"
    git -C "${BATS_TEST_TMPDIR}/repo" push -q origin main
    export BORG_CANARY_FIX_REPO="${BATS_TEST_TMPDIR}/repo"
    # Stubs. claude records argv and cwd, optionally sleeps, optionally "opens a PR" (gh then reports one).
    mkdir -p "${STUBS}/c"
    cat >"${STUBS}/c/claude" <<'EOF'
#!/bin/sh
echo "$PWD" >"$STUBS/claude.cwd"
echo x >>"$STUBS/claude.count"
echo "$@" >>"$STUBS/claude.argv"
[ -n "$CLAUDE_STUB_SLEEP" ] && sleep "$CLAUDE_STUB_SLEEP"
[ -n "$CLAUDE_STUB_OPENS_PR" ] && echo "https://example.test/pr/9" >"$STUBS/pr_url"
[ -n "$CLAUDE_STUB_FAIL" ] && exit 1
exit 0
EOF
    cat >"${STUBS}/gh" <<'EOF'
#!/bin/sh
echo "$@" >>"$STUBS/gh.argv"
case "$*" in
    *"pr list"*) [ -f "$STUBS/pr_url" ] && cat "$STUBS/pr_url"; exit 0 ;;
esac
exit 0
EOF
    cat >"${STUBS}/osascript" <<'EOF'
#!/bin/sh
echo "$@" >>"$STUBS/osascript.argv"
EOF
    chmod +x "${STUBS}/c/claude" "${STUBS}/gh" "${STUBS}/osascript"
    export PATH="${STUBS}:${STUBS}/c:${PATH}"
    printf '#!/bin/sh\necho "2.1.400 (Claude Code)"\n' >"${BATS_TEST_TMPDIR}/cand"
    chmod +x "${BATS_TEST_TMPDIR}/cand"
    CAND="${BATS_TEST_TMPDIR}/cand"
    REPORT="${BATS_TEST_TMPDIR}/report.log"
    echo "FAIL changelog: x" >"$REPORT"
}

# Poll the state file until its status is $1 (max ~10 s).
wait_status() {
    local i
    for i in $(seq 1 100); do
        [ "$(jq -r .status "${STATE}/fix-2.1.400.json" 2>/dev/null)" = "$1" ] && return 0
        sleep 0.1
    done
    return 1
}

run_fix() {
    run "$BIN" --claude "$CAND" --report "$REPORT"
}

@test "launch: exit 0, state is running, worker runs in a canary-fix worktree" {
    CLAUDE_STUB_SLEEP=2 run_fix
    [ "$status" -eq 0 ]
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = running ]
    [ "$(jq -r .version "${STATE}/fix-2.1.400.json")" = 2.1.400 ]
    [ "$(jq -r .log "${STATE}/fix-2.1.400.json")" = "${STATE}/fix-2.1.400.log" ]
    [ "$(jq -r .pr_url "${STATE}/fix-2.1.400.json")" = "" ]
    [[ "$(jq -r .updated_at "${STATE}/fix-2.1.400.json")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] || false
    wait_status no_pr
    [[ "$(cat "${STUBS}/claude.cwd")" == *"/worktrees/repo/canary-fix-2.1.400" ]] || false
    [ "$(git -C "${BATS_TEST_TMPDIR}/repo" branch --list canary-fix/2.1.400 | wc -l)" -eq 1 ]
}

@test "flags: --model sonnet, --max-budget-usd 3, never a skip-permissions flag" {
    run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    argv="$(cat "${STUBS}/claude.argv")"
    [[ "$argv" == *"--model sonnet"* ]] || false
    [[ "$argv" == *"--max-budget-usd 3"* ]] || false
    [[ "$argv" == *"--permission-mode acceptEdits"* ]] || false
    [[ "$argv" == *"--allowedTools"* ]] || false
    [[ "$argv" != *"dangerously-skip-permissions"* ]] || false
    [[ "$argv" != *"bypassPermissions"* ]]
}

@test "the worker is not allowed to merge" {
    run_fix
    wait_status no_pr
    argv="$(cat "${STUBS}/claude.argv")"
    [[ "$argv" != *"Bash(gh:*)"* ]] || false
    [[ "$argv" == *"--disallowedTools"*"gh pr merge"* ]] || false
    [ ! -f "${STUBS}/gh.argv" ] || ! grep -q "pr merge" "${STUBS}/gh.argv"
}

@test "exactly one launch per version: a second call while the worker runs does not relaunch" {
    CLAUDE_STUB_SLEEP=2 run_fix
    [ "$status" -eq 0 ]
    run "$BIN" --claude "$CAND" --report "$REPORT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already running"* ]] || false
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 1 ]
}

@test "open PR for the candidate version: print URL, exit 0, state pr_open, no launch" {
    echo "https://example.test/pr/7" >"${STUBS}/pr_url"
    run_fix
    [ "$status" -eq 0 ]
    [[ "$output" == *"https://example.test/pr/7"* ]] || false
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = pr_open ]
    [ "$(jq -r .pr_url "${STATE}/fix-2.1.400.json")" = "https://example.test/pr/7" ]
    [ ! -f "${STUBS}/claude.argv" ]
    grep -q -- "--head canary-fix/2.1.400" "${STUBS}/gh.argv"
    grep -q -- "--state open" "${STUBS}/gh.argv"
}

@test "a stale pid file is not running: the worker is relaunched" {
    mkdir -p "$STATE"
    echo 999999 >"${STATE}/fix-2.1.400.pid"
    run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 1 ]
}

@test "state goes running then pr_open with the URL, and a notification is raised" {
    CLAUDE_STUB_SLEEP=1 CLAUDE_STUB_OPENS_PR=1 run_fix
    [ "$status" -eq 0 ]
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = running ]
    wait_status pr_open
    [ "$(jq -r .pr_url "${STATE}/fix-2.1.400.json")" = "https://example.test/pr/9" ]
    grep -q "https://example.test/pr/9" "${STUBS}/osascript.argv"
}

@test "worker exits without a PR: state no_pr and the notification names the log" {
    run_fix
    wait_status no_pr
    [ "$(jq -r .pr_url "${STATE}/fix-2.1.400.json")" = "" ]
    grep -q "no PR opened" "${STUBS}/osascript.argv"
    grep -q "fix-2.1.400.log" "${STUBS}/osascript.argv"
}

@test "launch error: non-zero exit with a reason, state launch_failed" {
    git -C "${BATS_TEST_TMPDIR}/repo" remote remove origin
    run_fix
    [ "$status" -ne 0 ]
    [[ "$output" == *"worktree"* ]] || false
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = launch_failed ]
    [ ! -f "${STUBS}/claude.argv" ]
}

@test "missing claude on PATH: launch_failed" {
    mkdir -p "${BATS_TEST_TMPDIR}/clean"
    local t
    for t in git jq grep head cat dirname sh bash env mv date mkdir rm; do
        ln -sf "$(command -v "$t")" "${BATS_TEST_TMPDIR}/clean/$t"
    done
    run env PATH="${BATS_TEST_TMPDIR}/clean:${STUBS}" BORG_CLAUDE_SEARCH_DIRS="${BATS_TEST_TMPDIR}/none" HOME="${BATS_TEST_TMPDIR}/nohome" "$BIN" --claude "$CAND" --report "$REPORT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"claude"* ]] || false
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = launch_failed ]
}

@test "missing --claude or --report: non-zero with a reason" {
    run "$BIN" --report "$REPORT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--claude"* ]] || false
    run "$BIN" --claude "$CAND"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--report"* ]] || false
}

@test "relative --claude or --report path: non-zero with a reason" {
    run "$BIN" --claude "cand" --report "$REPORT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"absolute"* ]] || false
    run "$BIN" --claude "$CAND" --report "report.log"
    [ "$status" -ne 0 ]
    [[ "$output" == *"absolute"* ]] || false
}

@test "borg canary fix routes to bin/borg-canary-fix" {
    export BORG_CANARY_FIX_BIN="${STUBS}/fixstub"
    printf '#!/bin/sh\necho "routed: $*"\n' >"$BORG_CANARY_FIX_BIN"
    chmod +x "$BORG_CANARY_FIX_BIN"
    run zsh "${BATS_TEST_DIRNAME}/../borg.zsh" canary fix --claude /x --report /y
    [ "$status" -eq 0 ]
    [[ "$output" == *"routed: --claude /x --report /y"* ]] || false
}
