#!/usr/bin/env bats
# `borg canary fix --claude <candidate> --report <report>` (bin/borg-canary-fix): launch ONE unattended worker per
# candidate version. The worker only edits and commits in its worktree; the deterministic wrapper then pushes
# canary-fix/<version> and opens the PR, then records the outcome in <state root>/canary/fix-<version>.json.
# Everything is synthetic: `claude`, `gh` and `osascript` are stubs on PATH, the "repository" is a throwaway git repo
# with a local bare origin, and XDG_STATE_HOME points into the test tmp dir. No network, no real claude, no real PR.

setup() {
    BIN="${BATS_TEST_DIRNAME}/../bin/borg-canary-fix"
    PROMPT="${BATS_TEST_DIRNAME}/../config/canary-fix-prompt.md"
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
    export GIT_CONFIG_NOSYSTEM=1
    export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state"
    STATE="${XDG_STATE_HOME}/borg/canary"
    SCRATCH="${STATE}/fix-2.1.400-scratch"
    WT="${XDG_STATE_HOME}/borg/worktrees/repo/canary-fix-2.1.400"
    STUBS="${BATS_TEST_TMPDIR}/stubs"
    mkdir -p "$STUBS" "$XDG_STATE_HOME"
    export STUBS STATE SCRATCH
    # A changelog the launcher copies into the scratch dir and the proof reads offline.
    printf '## 2.1.400\n- nothing\n' >"${BATS_TEST_TMPDIR}/CHANGELOG.md"
    export BORG_CANARY_CHANGELOG_URL="file://${BATS_TEST_TMPDIR}/CHANGELOG.md"
    git init -q --bare "${BATS_TEST_TMPDIR}/origin.git"
    git init -q -b main "${BATS_TEST_TMPDIR}/repo"
    git -C "${BATS_TEST_TMPDIR}/repo" commit -q --allow-empty -m init
    git -C "${BATS_TEST_TMPDIR}/repo" remote add origin "${BATS_TEST_TMPDIR}/origin.git"
    git -C "${BATS_TEST_TMPDIR}/repo" push -q origin main
    export BORG_CANARY_FIX_REPO="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${STUBS}/c"
    cat >"${STUBS}/c/claude" <<'EOF'
#!/bin/sh
[ "$1" = --version ] && { echo "2.1.399 (Claude Code)"; exit 0; }
echo "$PWD" >"$STUBS/claude.cwd"
echo x >>"$STUBS/claude.count"
echo "$@" >>"$STUBS/claude.argv"
printf '%s\n' "$@" >"$STUBS/claude.lines"
echo "$BORG_HOME" >"$STUBS/claude.borghome"
echo "$BORG_NO_SESSION_HOOKS" >"$STUBS/claude.nohooks"
ps -o pgid= -p $$ | tr -d ' ' >"$STUBS/claude.pgid"
[ -n "$CLAUDE_STUB_SLEEP" ] && sleep "$CLAUDE_STUB_SLEEP"
if [ -n "$CLAUDE_STUB_COMMIT" ]; then
    git commit -q --allow-empty -m "fix(canary): stub fix"
    if [ -z "$CLAUDE_STUB_NOFILES" ]; then
        echo "fix(canary): resolve Claude Code 2.1.400 canary failures" >"$SCRATCH/pr-title.txt"
        echo "tl;dr stub body" >"$SCRATCH/pr-body.md"
        if [ -n "$CLAUDE_STUB_LINK" ]; then
            echo secret >"$STUBS/secret"
            rm -f "$SCRATCH/pr-body.md"
            ln -s "$STUBS/secret" "$SCRATCH/pr-body.md"
        fi
    fi
fi
[ -n "$CLAUDE_STUB_FAIL" ] && exit 1
exit 0
EOF
    cat >"${STUBS}/gh" <<'EOF'
#!/bin/sh
echo "$@" >>"$STUBS/gh.argv"
case "$*" in
    *"pr list"*)
        [ -n "$GH_STUB_LIST_FAIL" ] && { echo "gh: auth error" >&2; exit 1; }
        [ -n "$GH_STUB_LIST_WARN" ] && echo "gh: a new version is available" >&2
        if [ -f "$STUBS/pr_list.json" ]; then cat "$STUBS/pr_list.json"; else echo '[]'; fi
        exit 0 ;;
    *"pr create"*)
        [ -n "$GH_STUB_CREATE_FAIL" ] && { echo "gh: create failed" >&2; exit 1; }
        echo "https://example.test/pr/9"
        exit 0 ;;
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
    run "$BIN" --claude "$CAND" --report "$REPORT" "$@"
}

# The value that follows a flag in the recorded argv (one argument per line).
argv_after() {
    awk -v f="$1" '$0 == f { getline; print; exit }' "${STUBS}/claude.lines"
}

write_state() {
    mkdir -p "$STATE"
    printf '{"version":"2.1.400","status":"%s","pr_url":"","log":"x","updated_at":"2026-01-01T00:00:00Z"}\n' "$1" >"${STATE}/fix-2.1.400.json"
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

@test "flags: exact worker flags, never a skip-permissions flag" {
    run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    argv="$(cat "${STUBS}/claude.argv")"
    [[ "$argv" == *"--model sonnet"* ]] || false
    [[ "$argv" == *"--max-budget-usd 3"* ]] || false
    [[ "$argv" == *"--permission-mode acceptEdits"* ]] || false
    [[ "$argv" != *"dangerously-skip-permissions"* ]] || false
    [[ "$argv" != *"bypassPermissions"* ]] || false
    [ "$(argv_after --allowedTools)" = 'Read Edit Write Bash(git add:*) Bash(git commit:*) Bash(git status:*) Bash(git diff:*) Bash(git log:*) Bash(git show:*) Bash(bats:*) Bash(rg:*) Bash(grep:*) Bash(shasum:*) Bash(printf:*) Bash(cut:*) Bash(ls:*) Bash(head:*) Bash(tail:*) Bash(jq:*) Bash(bin/borg-canary-proof:*)' ]
    [ "$(argv_after --disallowedTools)" = 'Bash(gh:*) Bash(git push:*) Bash(claude:*) Bash(claude-tcc-heal:*) Bash(curl:*)' ]
}

@test "allow list: no env prefix, no bare git or gh, no gh, push, make, sed or cat" {
    run_fix
    wait_status no_pr
    allow="$(argv_after --allowedTools)"
    [[ "$allow" != *"Bash(env"* ]] || false
    [[ "$allow" != *"Bash(git:*)"* ]] || false
    [[ "$allow" != *"Bash(gh"* ]] || false
    [[ "$allow" != *"git push"* ]] || false
    [[ "$allow" != *"Bash(make"* ]] || false
    [[ "$allow" != *"Bash(sed"* ]] || false
    [[ "$allow" != *"Bash(cat"* ]] || false
    [[ "$allow" != *"Bash(mkdir"* ]] || false
}

@test "sandbox settings: enabled, fail closed, no network, writes only worktree and scratch and the git dirs" {
    run_fix
    wait_status no_pr
    s="$(argv_after --settings)"
    [ "$(printf '%s' "$s" | jq -r .sandbox.enabled)" = true ]
    [ "$(printf '%s' "$s" | jq -r .sandbox.allowUnsandboxedCommands)" = false ]
    [ "$(printf '%s' "$s" | jq -r .sandbox.failIfUnavailable)" = true ]
    [ "$(printf '%s' "$s" | jq -c .sandbox.network.allowedDomains)" = '[]' ]
    printf '%s' "$s" | jq -e --arg wt "$WT" --arg sc "$SCRATCH" '.sandbox.filesystem.allowWrite | (index($wt) != null) and (index($sc) != null)'
    gitdir="$(git -C "$WT" rev-parse --absolute-git-dir)"
    printf '%s' "$s" | jq -e --arg gd "$gitdir" --arg ob "$(git -C "${BATS_TEST_TMPDIR}/repo" rev-parse --absolute-git-dir)/objects" '.sandbox.filesystem.allowWrite | (index($gd) != null) and (index($ob) != null)'
    run bash -c 'printf "%s" "$1" | jq -r ".sandbox.filesystem.allowWrite[]" | grep -qx "$2"' _ "$s" "$STATE"
    [ "$status" -ne 0 ]
}

@test "worker environment: BORG_HOME is the worktree and session hooks are off" {
    BORG_HOME="${BATS_TEST_DIRNAME}/.." run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    [ "$(cat "${STUBS}/claude.borghome")" = "$WT" ]
    [ "$(cat "${STUBS}/claude.nohooks")" = 1 ]
}

@test "add-dir: only the scratch dir, holding a copy of the report, not the state dir" {
    run_fix
    wait_status no_pr
    [ "$(grep -c '^--add-dir$' "${STUBS}/claude.lines")" -eq 1 ]
    [ "$(argv_after --add-dir)" = "$SCRATCH" ]
    [ "$(cat "$SCRATCH/report.log")" = "FAIL changelog: x" ]
    [ -f "$SCRATCH/CHANGELOG.md" ]
}

@test "the worker runs in its own process group, not the caller's" {
    CLAUDE_STUB_SLEEP=1 run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    mine="$(ps -o pgid= -p $$ | tr -d ' ')"
    theirs="$(cat "${STUBS}/claude.pgid")"
    [ -n "$theirs" ]
    [ "$mine" != "$theirs" ]
}

@test "the wrapper writes its own live pid file before the worker starts" {
    CLAUDE_STUB_SLEEP=2 run_fix
    [ "$status" -eq 0 ]
    [ -f "${STATE}/fix-2.1.400.pid" ]
    kill -0 "$(cat "${STATE}/fix-2.1.400.pid")"
    wait_status no_pr
    for i in $(seq 1 50); do [ -f "${STATE}/fix-2.1.400.pid" ] || break; sleep 0.1; done
    [ ! -f "${STATE}/fix-2.1.400.pid" ]
}

@test "two simultaneous launches start exactly one worker" {
    export CLAUDE_STUB_SLEEP=2
    "$BIN" --claude "$CAND" --report "$REPORT" >"${BATS_TEST_TMPDIR}/o1" 2>&1 &
    p1=$!
    "$BIN" --claude "$CAND" --report "$REPORT" >"${BATS_TEST_TMPDIR}/o2" 2>&1 &
    p2=$!
    wait "$p1"
    wait "$p2"
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 1 ]
}

@test "a worker that commits: the wrapper pushes only canary-fix/<v> and opens the PR from the scratch files" {
    CLAUDE_STUB_COMMIT=1 run_fix
    [ "$status" -eq 0 ]
    wait_status pr_open
    [ "$(jq -r .pr_url "${STATE}/fix-2.1.400.json")" = "https://example.test/pr/9" ]
    [ "$(git -C "${BATS_TEST_TMPDIR}/origin.git" branch --list | tr -d ' *' | sort | tr '\n' ,)" = "canary-fix/2.1.400,main," ]
    [ "$(git -C "${BATS_TEST_TMPDIR}/origin.git" rev-parse main)" = "$(git -C "${BATS_TEST_TMPDIR}/repo" rev-parse main)" ]
    create="$(grep 'pr create' "${STUBS}/gh.argv")"
    [[ "$create" == *"--head canary-fix/2.1.400"* ]] || false
    [[ "$create" == *"--base main"* ]] || false
    [[ "$create" == *"--title fix(canary): resolve Claude Code 2.1.400 canary failures"* ]] || false
    [[ "$create" == *"--body-file ${SCRATCH}/pr-body.md"* ]] || false
    run grep -q 'pr merge' "${STUBS}/gh.argv"
    [ "$status" -eq 1 ]
    grep -q "https://example.test/pr/9" "${STUBS}/osascript.argv"
}

@test "a worker that symlinks the PR body to another file: the wrapper does not publish it" {
    CLAUDE_STUB_COMMIT=1 CLAUDE_STUB_LINK=1 run_fix
    wait_status pr_open
    create="$(grep 'pr create' "${STUBS}/gh.argv")"
    [[ "$create" != *"--body-file ${SCRATCH}/pr-body.md"* ]] || false
    [[ "$create" == *"pr-body.default.md"* ]] || false
}

@test "a worker that commits but wrote no title or body: the wrapper still opens a generic PR" {
    CLAUDE_STUB_COMMIT=1 CLAUDE_STUB_NOFILES=1 run_fix
    wait_status pr_open
    grep -q -- '--title fix(canary): resolve Claude Code 2.1.400 canary failures' "${STUBS}/gh.argv"
}

@test "source: never merges, and its one git push names the explicit canary-fix refspec with no force" {
    code="$(grep -v '^ *#' "$BIN")"
    [[ "$code" != *"pr merge"* ]] || false
    [[ "$code" != *"--force"* ]] || false
    [ "$(printf '%s\n' "$code" | grep -v 'DISALLOWED_TOOLS=' | grep -c 'push')" -eq 1 ]
    printf '%s\n' "$code" | grep 'push' | grep -q 'refs/heads/\$BRANCH:refs/heads/\$BRANCH'
}

@test "worker made no commit: state no_pr, nothing pushed, no PR create" {
    run_fix
    wait_status no_pr
    [ "$(git -C "${BATS_TEST_TMPDIR}/origin.git" branch --list | wc -l)" -eq 1 ]
    run grep -q 'pr create' "${STUBS}/gh.argv"
    [ "$status" -eq 1 ]
    grep -q "no PR opened" "${STUBS}/osascript.argv"
    grep -q "fix-2.1.400.log" "${STUBS}/osascript.argv"
}

@test "push rejected: state no_pr and a notification, no PR create" {
    git -C "${BATS_TEST_TMPDIR}/repo" config remote.origin.pushurl "${BATS_TEST_TMPDIR}/nowhere.git"
    CLAUDE_STUB_COMMIT=1 run_fix
    wait_status no_pr
    run grep -q 'pr create' "${STUBS}/gh.argv"
    [ "$status" -eq 1 ]
    grep -q "push" "${STUBS}/osascript.argv"
}

@test "gh pr create fails: state no_pr and a notification" {
    GH_STUB_CREATE_FAIL=1 CLAUDE_STUB_COMMIT=1 run_fix
    wait_status no_pr
    grep -q "no PR opened" "${STUBS}/osascript.argv"
}

@test "dedupe: a second call while the worker runs does not relaunch" {
    CLAUDE_STUB_SLEEP=2 run_fix
    [ "$status" -eq 0 ]
    run "$BIN" --claude "$CAND" --report "$REPORT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already running"* ]] || false
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 1 ]
}

@test "dedupe: an open PR prints the URL, exits 0, records pr_open, launches nothing" {
    echo '[{"url":"https://example.test/pr/7","state":"OPEN"}]' >"${STUBS}/pr_list.json"
    run_fix
    [ "$status" -eq 0 ]
    [[ "$output" == *"https://example.test/pr/7"* ]] || false
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = pr_open ]
    [ "$(jq -r .pr_url "${STATE}/fix-2.1.400.json")" = "https://example.test/pr/7" ]
    [ ! -f "${STUBS}/claude.argv" ]
    grep -q -- "--head canary-fix/2.1.400" "${STUBS}/gh.argv"
    grep -q -- "--state all" "${STUBS}/gh.argv"
}

@test "dedupe: a closed PR for the branch still means no relaunch, exit 0, with the reason" {
    echo '[{"url":"https://example.test/pr/5","state":"CLOSED"}]' >"${STUBS}/pr_list.json"
    run_fix
    [ "$status" -eq 0 ]
    [[ "$output" == *"already"* ]] || false
    [[ "$output" == *"https://example.test/pr/5"* ]] || false
    [ ! -f "${STUBS}/claude.argv" ]
}

@test "dedupe: state no_pr or pr_open from an earlier attempt means no relaunch" {
    write_state no_pr
    run_fix
    [ "$status" -eq 0 ]
    [[ "$output" == *"no_pr"* ]] || false
    [ ! -f "${STUBS}/claude.argv" ]
    write_state pr_open
    run_fix
    [ "$status" -eq 0 ]
    [ ! -f "${STUBS}/claude.argv" ]
}

@test "dedupe: gh pr list failing is fail closed, non-zero, nothing launched" {
    GH_STUB_LIST_FAIL=1 run_fix
    [ "$status" -ne 0 ]
    [[ "$output" == *"gh"* ]] || false
    [ ! -f "${STUBS}/claude.argv" ]
}

@test "dedupe: a warning on gh's stderr does not hide an existing PR" {
    echo '[{"url":"https://example.test/pr/7","state":"CLOSED"}]' >"${STUBS}/pr_list.json"
    GH_STUB_LIST_WARN=1 run_fix
    [ "$status" -eq 0 ]
    [ ! -f "${STUBS}/claude.argv" ]
}

@test "--retry with the branch still on origin fails closed and keeps a pr_open state" {
    printf '{"version":"2.1.400","status":"pr_open","pr_url":"https://example.test/pr/7","log":"x","updated_at":"2026-01-01T00:00:00Z"}\n' >"${STATE}/fix-2.1.400.json" 2>/dev/null || { mkdir -p "$STATE"; printf '{"version":"2.1.400","status":"pr_open","pr_url":"https://example.test/pr/7","log":"x","updated_at":"2026-01-01T00:00:00Z"}\n' >"${STATE}/fix-2.1.400.json"; }
    git -C "${BATS_TEST_TMPDIR}/repo" push -q origin main:refs/heads/canary-fix/2.1.400
    run_fix --retry
    [ "$status" -ne 0 ]
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = pr_open ]
}

@test "launch_failed may relaunch: nothing was spent" {
    write_state launch_failed
    run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 1 ]
}

@test "--retry overrides an earlier no_pr attempt" {
    write_state no_pr
    run_fix --retry
    [ "$status" -eq 0 ]
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 1 ]
}

@test "a stale pid file is not running: the worker is launched" {
    mkdir -p "$STATE"
    echo 999999 >"${STATE}/fix-2.1.400.pid"
    run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 1 ]
}

@test "worktree: a stale local branch and a stale origin/main are replaced by fresh origin/main" {
    git -C "${BATS_TEST_TMPDIR}/repo" branch canary-fix/2.1.400
    git clone -q -b main "${BATS_TEST_TMPDIR}/origin.git" "${BATS_TEST_TMPDIR}/other"
    git -C "${BATS_TEST_TMPDIR}/other" commit -q --allow-empty -m newer
    git -C "${BATS_TEST_TMPDIR}/other" push -q origin main
    run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    [ "$(git -C "$WT" rev-parse HEAD)" = "$(git -C "${BATS_TEST_TMPDIR}/other" rev-parse HEAD)" ]
}

@test "worktree: a registered worktree whose directory was deleted does not break the launch" {
    run_fix
    wait_status no_pr
    rm -rf "$WT"
    write_state launch_failed
    run_fix
    [ "$status" -eq 0 ]
    wait_status no_pr
    [ "$(wc -l <"${STUBS}/claude.count")" -eq 2 ]
}

@test "a remote-only canary-fix branch: launch_failed with the reason, nothing launched" {
    git -C "${BATS_TEST_TMPDIR}/repo" push -q origin main:refs/heads/canary-fix/2.1.400
    run_fix
    [ "$status" -ne 0 ]
    [[ "$output" == *"already exists on origin"* ]] || false
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = launch_failed ]
    [ ! -f "${STUBS}/claude.argv" ]
}

@test "a failed git fetch is launch_failed, notifies, launches nothing" {
    git -C "${BATS_TEST_TMPDIR}/repo" remote set-url origin "${BATS_TEST_TMPDIR}/gone.git"
    run_fix
    [ "$status" -ne 0 ]
    [[ "$output" == *"fetch"* ]] || false
    [ "$(jq -r .status "${STATE}/fix-2.1.400.json")" = launch_failed ]
    [ ! -f "${STUBS}/claude.argv" ]
    grep -q "launch" "${STUBS}/osascript.argv"
}

@test "missing claude on PATH: launch_failed" {
    mkdir -p "${BATS_TEST_TMPDIR}/clean"
    local t
    for t in git jq grep head cat dirname sh bash env mv date mkdir rm cp perl ps tr awk sleep curl; do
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

@test "prompt: every command it tells the worker to run is on the allow list" {
    run_fix
    wait_status no_pr
    allow="$(argv_after --allowedTools)"
    local span seg word sub
    while IFS= read -r span; do
        span="${span#\`}"
        span="${span%\`}"
        while IFS= read -r seg; do
            seg="${seg# }"
            word="${seg%% *}"
            case "$word" in
                git | bats | make | rg | grep | shasum | printf | cut | ls | head | tail | jq | cat | sed | gh | env | mkdir | curl | claude | bin/borg-canary-proof) ;;
                *) continue ;;
            esac
            if [ "$word" = git ]; then
                sub="${seg#git }"
                sub="${sub%% *}"
                [[ "$allow" == *"Bash(git ${sub}:*)"* ]] || { echo "not allowed: $seg"; false; }
            else
                [[ "$allow" == *"Bash(${word}:*)"* ]] || { echo "not allowed: $seg"; false; }
            fi
        done < <(printf '%s\n' "$span" | tr '|' '\n')
    done < <(grep -o '`[^`]*`' "$PROMPT")
}
