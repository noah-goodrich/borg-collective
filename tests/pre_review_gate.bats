#!/usr/bin/env bats
# Tests for hooks/pre-commit-remind.sh — reminds at `git commit`, blocks at the review request until a
# pre-review marker (empty file named by the commit's TREE sha in <git-common-dir>/pre-review/) exists.
#
# Isolation: a temp git repo with its own identity (env, set by setup_temp_dirs), a fake `gh` on PATH that
# answers `pr view <arg> --json headRefOid -q .headRefOid` from $FAKE_GH_OID.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/pre-commit-remind.sh"

setup() {
    setup_temp_dirs
    unset BORG_PRE_REVIEW_GATE
    REPO="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "$REPO" "${BATS_TEST_TMPDIR}/fakebin"
    git -C "$REPO" init -q
    echo one > "$REPO/f.txt"
    git -C "$REPO" add f.txt
    git -C "$REPO" commit -q -m one
    cat > "${BATS_TEST_TMPDIR}/fakebin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1 $2" == "pr view" && -n "${FAKE_GH_OID:-}" ]]; then
    printf '%s\n' "$FAKE_GH_OID"
    exit 0
fi
exit 1
GH
    chmod +x "${BATS_TEST_TMPDIR}/fakebin/gh"
    export PATH="${BATS_TEST_TMPDIR}/fakebin:$PATH"
    unset FAKE_GH_OID
}

_payload() {   # command [cwd]
    jq -nc --arg c "$1" --arg d "${2:-$REPO}" '{tool_name:"Bash", cwd:$d, tool_input:{command:$c}}'
}

_run() { run bash -c 'printf "%s" "$1" | "$2"' _ "$(_payload "$@")" "$HOOK"; }

_mark() {   # rev
    local d
    d=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)/pre-review
    mkdir -p "$d"
    touch "$d/$(git -C "$REPO" rev-parse "$1^{tree}")"
}

_content_commit() { echo "$1" >> "$REPO/f.txt"; git -C "$REPO" commit -q -am "change $1"; }

@test "gh pr ready denies without a marker, naming tree, pre-review steps, record command and kill switch" {
    _run "gh pr ready"
    [ "$status" -eq 2 ]
    [[ "$output" == *"no recorded pre-review pass"* ]]
    [[ "$output" == *"base...HEAD"* ]]
    [[ "$output" == *"touch"* ]]
    [[ "$output" == *"BORG_PRE_REVIEW_GATE=0"* ]]
}

@test "gh pr edit --add-reviewer denies without a marker" {
    _run "gh pr edit 3 --add-reviewer bob"
    [ "$status" -eq 2 ]
}

@test "gh pr create (non-draft) denies without a marker" {
    _run "gh pr create --title t --body b"
    [ "$status" -eq 2 ]
}

@test "each trigger allows with a marker for HEAD's tree" {
    _mark HEAD
    export FAKE_GH_OID
    FAKE_GH_OID=$(git -C "$REPO" rev-parse HEAD)
    for c in "gh pr ready" "gh pr edit --add-reviewer bob" "gh pr create --title t" "gh pr ready 12"; do
        _run "$c"
        [ "$status" -eq 0 ] || { echo "$c: $output"; false; }
    done
}

@test "marker for an older tree denies after a content commit" {
    _mark HEAD
    _content_commit two
    _run "gh pr ready"
    [ "$status" -eq 2 ]
}

@test "marker still allows after a message-only amend" {
    _mark HEAD
    git -C "$REPO" commit -q --amend -m "reworded"
    _run "gh pr ready"
    [ "$status" -eq 0 ]
}

@test "marker is shared by a linked worktree" {
    _mark HEAD
    git -C "$REPO" worktree add -q "${BATS_TEST_TMPDIR}/wt" -b other
    run bash -c 'printf "%s" "$1" | "$2"' _ "$(_payload "gh pr ready" "${BATS_TEST_TMPDIR}/wt")" "$HOOK"
    [ "$status" -eq 0 ]
}

@test "gh pr create --draft allows" {
    _run "gh pr create --draft --title t"
    [ "$status" -eq 0 ]
    _run "gh pr create -d --title t"
    [ "$status" -eq 0 ]
}

@test "gh pr create --draft --reviewer denies" {
    _run "gh pr create --draft --reviewer x"
    [ "$status" -eq 2 ]
    _run "gh pr create -d -r x"
    [ "$status" -eq 2 ]
}

@test "gh pr ready --undo allows" {
    _run "gh pr ready --undo"
    [ "$status" -eq 0 ]
}

@test "gh pr edit without --add-reviewer allows" {
    _run "gh pr edit 3 --title new"
    [ "$status" -eq 0 ]
}

@test "a quoted body containing --draft does not make a non-draft create pass" {
    _run "gh pr create --title t --body 'run it with --draft later'"
    [ "$status" -eq 2 ]
}

@test "a quoted body containing --reviewer does not turn a draft create into a block" {
    _run "gh pr create --draft --title t --body 'ask --reviewer bob'"
    [ "$status" -eq 0 ]
}

@test "a heredoc body with an apostrophe still parses and a non-draft create denies" {
    _run $'gh pr create --title t --body-file - <<\'EOF\'\ndon\'t break\nEOF'
    [ "$status" -eq 2 ]
}

@test "a request after && or ; or | is still seen" {
    _run "echo hi && gh pr ready"
    [ "$status" -eq 2 ]
    _run "git push; gh pr create --title t"
    [ "$status" -eq 2 ]
}

@test "bash -c wrapping is seen" {
    _run "bash -c 'gh pr ready'"
    [ "$status" -eq 2 ]
}

@test "cd <repo> && gh pr ready 12 resolves the PR head via the fake gh" {
    export FAKE_GH_OID
    FAKE_GH_OID=$(git -C "$REPO" rev-parse HEAD)
    _mark HEAD
    _run "cd $REPO && gh pr ready 12" "$BATS_TEST_TMPDIR"
    [ "$status" -eq 0 ]
    _content_commit two
    _run "cd $REPO && gh pr ready 12" "$BATS_TEST_TMPDIR"
    [ "$status" -eq 0 ]    # PR head is still the marked commit, not the new HEAD
    FAKE_GH_OID=$(git -C "$REPO" rev-parse HEAD)
    _run "cd $REPO && gh pr ready 12" "$BATS_TEST_TMPDIR"
    [ "$status" -eq 2 ]
}

@test "unresolvable PR head denies and says how to fix it" {
    _run "gh pr ready 12"
    [ "$status" -eq 2 ]
    [[ "$output" == *"git fetch"* ]]
}

@test "PR head commit absent from the local repo denies" {
    export FAKE_GH_OID=0123456789abcdef0123456789abcdef01234567
    _run "gh pr ready 12"
    [ "$status" -eq 2 ]
    [[ "$output" == *"not in the local repo"* ]]
}

@test "not a git repo exits 0" {
    mkdir -p "${BATS_TEST_TMPDIR}/plain"
    _run "gh pr ready" "${BATS_TEST_TMPDIR}/plain"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "empty stdin and malformed JSON exit 0" {
    run bash -c "printf '' | '$HOOK'"
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' 'gh pr {not json' | '$HOOK'"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "kill switch exits 0" {
    BORG_PRE_REVIEW_GATE=0 run bash -c 'printf "%s" "$1" | "$2"' _ "$(_payload "gh pr ready")" "$HOOK"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "git commit still emits the reminder JSON" {
    _run "git commit -m x"
    [ "$status" -eq 0 ]
    [[ "$(jq -r '.hookSpecificOutput.additionalContext' <<<"$output")" == *"WORKFLOW REMINDER"* ]]
}

@test "git commit --dry-run emits nothing" {
    _run "git commit --dry-run"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "an unrelated command exits 0 with no output" {
    _run "ls -la"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    _run "gh pr view 3"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "the hook parses under /bin/bash 3.2" {
    [ -x /bin/bash ] || skip "/bin/bash not present"
    /bin/bash -n "$HOOK"
}
