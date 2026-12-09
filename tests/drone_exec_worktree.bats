#!/usr/bin/env bats
# #520: `drone exec` reaches nanoprobe worktrees, the container sees the host's git hooks, and a lockfile change
# re-syncs dependencies once. The docker stub RUNS `compose exec` commands on the host (in the -w directory) and
# logs every compose call, so a worktree test sees real `git rev-parse HEAD` output from the directory drone chose.
# The stub cannot prove a bind mount works: that is covered by asserting the generated compose, and by the
# visibility probe failing loud when the container cannot see the worktree. Repository names are invented.

load test_helper/setup

DRONE="${BATS_TEST_DIRNAME}/../drone.zsh"

setup() {
    setup_temp_dirs
    setup_mock_bin

    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    unset TMUX TMUX_PANE
    export BORG_TMUX_SESSION="wtest"

    cat > "$MOCK_BIN/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "ps" ]]; then
    [[ "$*" == *Label* ]] && echo "devcontainer" || echo "app-1"
    exit 0
fi
[[ "$1" == "compose" ]] || exit 0
shift
while [[ $# -gt 0 && "$1" != "exec" && "$1" != "up" ]]; do
    case "$1" in -p|-f) shift 2 ;; *) shift ;; esac
done
if [[ "$1" == "up" ]]; then echo "DOCKER up" >> "$TRACE"; exit 0; fi
shift
wd=/
while [[ $# -gt 0 ]]; do
    case "$1" in
        -T) shift ;;
        -u) shift 2 ;;
        -w) wd="$2"; shift 2 ;;
        *) break ;;
    esac
done
shift
echo "EXEC wd=$wd :: $*" >> "$TRACE"
if [[ -n "${HIDE_WORKTREE:-}" && "$1" == "sh" && "$3" == *"test -d"* ]]; then exit 1; fi
cd "$wd" 2>/dev/null || cd /
"$@"
MOCK
    chmod +x "$MOCK_BIN/docker"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/borg"
    chmod +x "$MOCK_BIN/borg"

    PROJ="$BATS_TEST_TMPDIR/dev/amber-fox-labs"
    WTROOT="$XDG_STATE_HOME/borg/worktrees"
    WT="$WTROOT/amber-fox-labs/feature-x"
    mkdir -p "$PROJ/.devcontainer"
    : > "$PROJ/.devcontainer/docker-compose.yml"
    echo '{"workspaceFolder": "/workspaces/amber"}' > "$PROJ/.devcontainer/devcontainer.json"
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
    jq --arg p "$PROJ" '.repositories["amber-fox-labs"] = {path: $p}' "$BORG_REGISTRY" > "$BORG_REGISTRY.n"
    mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
}

# A real git repository at $PROJ with one commit, plus a linked worktree on its own commit under the worktree root.
_make_worktree() {
    git -C "$PROJ" init -q -b main
    git -C "$PROJ" commit -q --allow-empty -m "main commit"
    mkdir -p "${WT%/*}"
    git -C "$PROJ" worktree add -q "$WT" -b feature-x
    git -C "$WT" commit -q --allow-empty -m "worktree commit"
}

_exec_lines() { grep '^EXEC' "$TRACE" || true; }

@test "exec --worktree runs in the worktree: git rev-parse HEAD is the worktree's HEAD, git status works" {
    _make_worktree
    run "$DRONE" exec amber-fox-labs --worktree "$WT" -- git rev-parse HEAD
    [ "$status" -eq 0 ]
    [ "${lines[$((${#lines[@]} - 1))]}" = "$(git -C "$WT" rev-parse HEAD)" ]
    [ "${lines[$((${#lines[@]} - 1))]}" != "$(git -C "$PROJ" rev-parse HEAD)" ]
    run "$DRONE" exec amber-fox-labs --worktree "$WT" -- git status --short
    [ "$status" -eq 0 ]
}

@test "exec from a cwd under the worktree root needs no flag and no repository name" {
    _make_worktree
    cd "$WT"
    run "$DRONE" exec -- git rev-parse HEAD
    [ "$status" -eq 0 ]
    [ "${lines[$((${#lines[@]} - 1))]}" = "$(git -C "$WT" rev-parse HEAD)" ]
    grep -q "EXEC wd=${WT:A} ::" "$TRACE" || grep -q "EXEC wd=$WT ::" "$TRACE" || grep -q "EXEC wd=.*feature-x ::" "$TRACE"
}

@test "exec without a worktree still runs in the workspace folder" {
    run "$DRONE" exec amber-fox-labs -- true
    [ "$status" -eq 0 ]
    grep -q 'EXEC wd=/workspaces/amber :: true' "$TRACE"
}

@test "exec --worktree fails loud when the container cannot see the worktree, and runs nothing" {
    _make_worktree
    HIDE_WORKTREE=1 run "$DRONE" exec amber-fox-labs --worktree "$WT" -- git rev-parse HEAD
    [ "$status" -ne 0 ]
    [[ "$output" == *"not visible in the container"* ]] || false
    [[ "$output" == *"drone down amber-fox-labs"* ]] || false
    ! _exec_lines | grep -q 'git rev-parse'
}

@test "exec --worktree refuses a path outside the worktree root" {
    mkdir -p "$BATS_TEST_TMPDIR/elsewhere/feature-y"
    run "$DRONE" exec amber-fox-labs --worktree "$BATS_TEST_TMPDIR/elsewhere/feature-y" -- true
    [ "$status" -ne 0 ]
    [[ "$output" == *"is not under"* ]] || false
    run "$DRONE" exec amber-fox-labs --worktree "$BATS_TEST_TMPDIR/nope" -- true
    [ "$status" -ne 0 ]
    [[ "$output" == *"no such directory"* ]]
}

@test "scaffold mounts the main checkout and the worktree root at host paths in the borg service only" {
    local d="$HOME/dev/zed-works"
    mkdir -p "$d"
    run "$DRONE" scaffold "$d"
    [ "$status" -eq 0 ]
    local c="$d/.devcontainer/docker-compose.yml"
    local borg_line mount_line
    borg_line=$(grep -n '^  zed-works-borg:' "$c" | cut -d: -f1)
    mount_line=$(grep -n -F -- '- ..:${HOME}/dev/zed-works:cached' "$c" | cut -d: -f1)
    [ -n "$mount_line" ]
    [ "$mount_line" -gt "$borg_line" ]
    local root='${XDG_STATE_HOME:-${HOME}/.local/state}/borg/worktrees/zed-works'
    local wt_line
    wt_line=$(grep -n -F -- "- ${root}:${root}" "$c" | cut -d: -f1)
    [ -n "$wt_line" ]
    [ "$wt_line" -gt "$borg_line" ]
}

@test "scaffold mounts core.hooksPath where the container's git expands it, and only when it exists" {
    local d="$BATS_TEST_TMPDIR/dev/zed-works"
    mkdir -p "$d" "$HOME/.config/dotfiles/git/hooks"
    git config --global core.hooksPath '~/.config/dotfiles/git/hooks'
    run "$DRONE" scaffold "$d"
    [ "$status" -eq 0 ]
    grep -qF -- '- ${HOME}/.config/dotfiles/git/hooks:/home/dev/.config/dotfiles/git/hooks:ro' \
        "$d/.devcontainer/docker-compose.yml"

    local e="$BATS_TEST_TMPDIR/dev/quill-works"
    mkdir -p "$e"
    git config --global core.hooksPath '~/.config/dotfiles/git/missing'
    run "$DRONE" scaffold "$e"
    [ "$status" -eq 0 ]
    ! grep -q 'core.hooksPath' "$e/.devcontainer/docker-compose.yml"
}

@test "the mapped hooks path makes git in the container run the pre-push hook, and a failing hook blocks the push" {
    mkdir -p "$HOME/.config/dotfiles/git/hooks"
    git config --global core.hooksPath '~/.config/dotfiles/git/hooks'
    printf '#!/bin/sh\necho hook-ran >&2\nexit 1\n' > "$HOME/.config/dotfiles/git/hooks/pre-push"
    chmod +x "$HOME/.config/dotfiles/git/hooks/pre-push"
    local d="$BATS_TEST_TMPDIR/dev/zed-works"
    mkdir -p "$d"
    run "$DRONE" scaffold "$d"
    [ "$status" -eq 0 ]
    # Emulate the container: its HOME holds the mounted ~/.gitconfig, and the hooks dir sits at the compose's target.
    local target c="$BATS_TEST_TMPDIR/container"
    target=$(grep -oE ':/home/dev/[^:]*hooks:ro' "$d/.devcontainer/docker-compose.yml" | sed -e 's/^://' -e 's/:ro$//')
    mkdir -p "$c/home/dev" "$c${target%/*}"
    cp "$HOME/.gitconfig" "$c/home/dev/.gitconfig"
    cp -R "$HOME/.config/dotfiles/git/hooks" "$c/home/dev/.config/dotfiles/git/hooks" 2>/dev/null \
        || cp -R "$HOME/.config/dotfiles/git/hooks" "$c$target"
    git init -q --bare "$BATS_TEST_TMPDIR/remote.git"
    git init -q -b main "$BATS_TEST_TMPDIR/work"
    git -C "$BATS_TEST_TMPDIR/work" commit -q --allow-empty -m c1
    HOME="$c/home/dev" XDG_CONFIG_HOME="$c/none" run git -C "$BATS_TEST_TMPDIR/work" push "$BATS_TEST_TMPDIR/remote.git" main
    [ "$status" -ne 0 ]
    [[ "$output" == *"hook-ran"* ]]
}

@test "scaffold for a python repository writes updateContentCommand; a bare one does not" {
    local d="$BATS_TEST_TMPDIR/dev/zed-works" e="$BATS_TEST_TMPDIR/dev/quill-works"
    mkdir -p "$d" "$e"
    run "$DRONE" scaffold "$d" --lang python
    [ "$status" -eq 0 ]
    jq -e '.updateContentCommand | test("pip install")' "$d/.devcontainer/devcontainer.json"
    run "$DRONE" scaffold "$e"
    [ "$status" -eq 0 ]
    run jq -e 'has("updateContentCommand")' "$e/.devcontainer/devcontainer.json"
    [ "$status" -ne 0 ]
}

# Lockfile re-sync. updateContentCommand appends to a file on the host (the stub runs it there).
_lock_setup() {
    export SYNCLOG="$BATS_TEST_TMPDIR/sync.log"
    : > "$SYNCLOG"
    jq --arg c "echo synced >> $SYNCLOG" '. + {updateContentCommand: $c}' "$PROJ/.devcontainer/devcontainer.json" \
        > "$PROJ/.devcontainer/devcontainer.json.n"
    mv "$PROJ/.devcontainer/devcontainer.json.n" "$PROJ/.devcontainer/devcontainer.json"
    echo "pins v1" > "$PROJ/poetry.lock"
}

@test "the first exec records a lockfile baseline and syncs nothing; an unchanged lockfile triggers nothing" {
    _lock_setup
    run "$DRONE" exec amber-fox-labs -- true
    [ "$status" -eq 0 ]
    [ -s "$XDG_STATE_HOME/borg/lockfile-hashes/amber-fox-labs.hash" ]
    run "$DRONE" exec amber-fox-labs -- true
    [ "$status" -eq 0 ]
    [ ! -s "$SYNCLOG" ]
}

@test "after a lockfile changes, the next exec re-syncs once, before the command, and the one after does not" {
    _lock_setup
    run "$DRONE" exec amber-fox-labs -- true
    echo "pins v2" > "$PROJ/poetry.lock"
    run "$DRONE" exec amber-fox-labs -- true
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$SYNCLOG" | tr -d ' ')" = "1" ]
    local sync_at cmd_at
    sync_at=$(grep -n 'synced' "$TRACE" | tail -1 | cut -d: -f1)
    cmd_at=$(grep -n ':: true$' "$TRACE" | tail -1 | cut -d: -f1)
    [ "$sync_at" -lt "$cmd_at" ]
    run "$DRONE" exec amber-fox-labs -- true
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$SYNCLOG" | tr -d ' ')" = "1" ]
}

@test "a failed re-sync stops the exec, runs nothing and is retried by the next exec" {
    _lock_setup
    run "$DRONE" exec amber-fox-labs -- true
    jq '.updateContentCommand = "exit 3"' "$PROJ/.devcontainer/devcontainer.json" > "$PROJ/.devcontainer/devcontainer.json.n"
    mv "$PROJ/.devcontainer/devcontainer.json.n" "$PROJ/.devcontainer/devcontainer.json"
    echo "pins v2" > "$PROJ/poetry.lock"
    run "$DRONE" exec amber-fox-labs -- echo ran-the-command
    [ "$status" -ne 0 ]
    [[ "$output" == *"updateContentCommand failed"* ]] || false
    [[ "$output" != *"ran-the-command"* ]] || false
    jq --arg c "echo synced >> $SYNCLOG" '.updateContentCommand = $c' "$PROJ/.devcontainer/devcontainer.json" \
        > "$PROJ/.devcontainer/devcontainer.json.n"
    mv "$PROJ/.devcontainer/devcontainer.json.n" "$PROJ/.devcontainer/devcontainer.json"
    run "$DRONE" exec amber-fox-labs -- true
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$SYNCLOG" | tr -d ' ')" = "1" ]
}

@test "a lockfile change with no updateContentCommand warns and does not loop" {
    echo "pins v1" > "$PROJ/poetry.lock"
    run "$DRONE" exec amber-fox-labs -- true
    echo "pins v2" > "$PROJ/poetry.lock"
    run "$DRONE" exec amber-fox-labs -- true
    [ "$status" -eq 0 ]
    [[ "$output" == *"no updateContentCommand"* ]] || false
    run "$DRONE" exec amber-fox-labs -- true
    [[ "$output" != *"no updateContentCommand"* ]]
}
