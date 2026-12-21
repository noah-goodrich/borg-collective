#!/usr/bin/env bats
# `drone feature` starts a new branch from origin's freshly fetched default branch, not from the main checkout's HEAD.
# A bare `git worktree add -b` inherits HEAD, so a main checkout parked on another branch seeded the worktree wrongly.
# Repository names below are invented.

load test_helper/setup

DRONE="${BATS_TEST_DIRNAME}/../drone.zsh"

setup() {
    setup_temp_dirs
    setup_mock_bin

    export BORG_TMUX_SESSION="ptest"
    export TMUX="/tmp/tmux-1000/default,1234,0"
    unset TMUX_PANE

    cat > "$MOCK_BIN/tmux" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
    has-session|list-windows) exit 1 ;;
    new-session|new-window|split-window) echo "%1" ;;
    list-panes) printf '%s\n' "0 %1" "50 %2" ;;
    show-option) exit 1 ;;
    display-message) echo "bash" ;;
esac
exit 0
MOCK
    cat > "$MOCK_BIN/borg" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
    chmod +x "$MOCK_BIN/tmux" "$MOCK_BIN/borg"

    ORIGIN="$BATS_TEST_TMPDIR/origin.git"
    SEED="$BATS_TEST_TMPDIR/seed"
    PROJ="$BATS_TEST_TMPDIR/dev/amber-fox-labs"
    WORK="$BATS_TEST_TMPDIR/dev/amber-fox-labs-topic"
    mkdir -p "$BATS_TEST_TMPDIR/dev"
    git init -q --bare -b main "$ORIGIN"
    git clone -q "$ORIGIN" "$SEED" 2>/dev/null
    git -C "$SEED" checkout -q -b main
    git -C "$SEED" commit -q --allow-empty -m one
    git -C "$SEED" push -q origin main
    git clone -q "$ORIGIN" "$PROJ"
    git -C "$PROJ" checkout -q -b docs/side
    git -C "$PROJ" commit -q --allow-empty -m side
    git -C "$SEED" commit -q --allow-empty -m two
    git -C "$SEED" push -q origin main
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
    jq --arg d "$PROJ" '.repositories["amber-fox-labs"] = {path: $d, tmux_window: null}' \
        "$BORG_REGISTRY" > "$BORG_REGISTRY.n" && mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
}

@test "feature branches from fetched origin default, not the main checkout's branch" {
    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ "$(git -C "$WORK" rev-parse HEAD)" = "$(git -C "$ORIGIN" rev-parse main)" ]
    [ "$(git -C "$WORK" rev-parse HEAD)" != "$(git -C "$PROJ" rev-parse HEAD)" ]
    [ "$(git -C "$PROJ" rev-parse --abbrev-ref HEAD)" = "docs/side" ]
    run git -C "$WORK" rev-parse --abbrev-ref topic@{upstream}
    [ "$status" -ne 0 ]
}

@test "feature falls back to origin/main when origin/HEAD points at a missing ref" {
    git -C "$PROJ" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ "$(git -C "$WORK" rev-parse HEAD)" = "$(git -C "$ORIGIN" rev-parse main)" ]
}

@test "feature follows origin/HEAD when the default branch is not main" {
    git -C "$SEED" checkout -q -b trunk
    git -C "$SEED" commit -q --allow-empty -m trunk-tip
    git -C "$SEED" push -q origin trunk
    git -C "$ORIGIN" symbolic-ref HEAD refs/heads/trunk
    git -C "$PROJ" fetch -q origin
    git -C "$PROJ" remote set-head origin trunk

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ "$(git -C "$WORK" rev-parse HEAD)" = "$(git -C "$ORIGIN" rev-parse trunk)" ]
}

@test "feature still works in a repository with no origin" {
    git -C "$PROJ" remote remove origin

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ "$(git -C "$WORK" rev-parse HEAD)" = "$(git -C "$PROJ" rev-parse HEAD)" ]
}

@test "feature on an existing local branch keeps that branch's tip" {
    git -C "$PROJ" branch topic docs/side
    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ "$(git -C "$WORK" rev-parse HEAD)" = "$(git -C "$PROJ" rev-parse docs/side)" ]
}
