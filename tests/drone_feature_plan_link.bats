#!/usr/bin/env bats
# `drone feature` gives a new worktree the PROJECT_PLAN.md link the main checkout has (#538), since the link is
# untracked and a fresh worktree would otherwise report no plan. Repository names below are invented.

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

    PROJ="$BATS_TEST_TMPDIR/dev/amber-fox-labs"
    mkdir -p "$PROJ/docs/plans/directives"
    git -C "$PROJ" init -q -b main
    git -C "$PROJ" config user.email t@example.com
    git -C "$PROJ" config user.name t
    printf '# Flying\n' > "$PROJ/docs/plans/directives/2026-01-01-flying.md"
    git -C "$PROJ" add -A
    git -C "$PROJ" commit -q -m init
    printf 'PROJECT_PLAN.md\n' >> "$PROJ/.git/info/exclude"
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
    jq --arg d "$PROJ" '.repositories["amber-fox-labs"] = {path: $d, tmux_window: null}' \
        "$BORG_REGISTRY" > "$BORG_REGISTRY.n" && mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
    WORK="$BATS_TEST_TMPDIR/dev/amber-fox-labs-topic"
}

@test "feature links PROJECT_PLAN.md in the new worktree and names the link" {
    ln -s docs/plans/directives/2026-01-01-flying.md "$PROJ/PROJECT_PLAN.md"

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ -L "$WORK/PROJECT_PLAN.md" ]
    [ "$(readlink "$WORK/PROJECT_PLAN.md")" = "docs/plans/directives/2026-01-01-flying.md" ]
    [ -e "$WORK/PROJECT_PLAN.md" ]
    [[ "$output" == *"Plan linked: PROJECT_PLAN.md -> docs/plans/directives/2026-01-01-flying.md"* ]] || false
    [ -z "$(git -C "$WORK" status --porcelain)" ]
}

@test "feature leaves a worktree alone when the main checkout has no plan link" {
    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ ! -e "$WORK/PROJECT_PLAN.md" ]
    [ ! -L "$WORK/PROJECT_PLAN.md" ]
    [[ "$output" != *"Plan linked"* ]]
}

@test "feature skips the link when the target is missing on the new branch" {
    ln -s docs/plans/directives/2026-01-01-uncommitted.md "$PROJ/PROJECT_PLAN.md"
    printf '# Uncommitted\n' > "$PROJ/docs/plans/directives/2026-01-01-uncommitted.md"

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ ! -L "$WORK/PROJECT_PLAN.md" ]
    [[ "$output" != *"Plan linked"* ]]
}

@test "info/exclude is shared, so a linked worktree already ignores the link" {
    ln -s docs/plans/directives/2026-01-01-flying.md "$PROJ/PROJECT_PLAN.md"
    git -C "$PROJ" worktree add -q "$WORK" -b topic
    [ "$(git -C "$WORK" rev-parse --git-path info/exclude)" != "" ]
    [ "$(cd "$WORK" && realpath "$(git rev-parse --git-path info/exclude)")" = "$(realpath "$PROJ/.git/info/exclude")" ]
}

@test "feature does not copy a link into docs/plans/assimilated/ (a finished plan)" {
    mkdir -p "$PROJ/docs/plans/assimilated"
    printf '# Done\n' > "$PROJ/docs/plans/assimilated/2026-01-01-done.md"
    git -C "$PROJ" add -A
    git -C "$PROJ" commit -q -m done
    ln -s docs/plans/assimilated/2026-01-01-done.md "$PROJ/PROJECT_PLAN.md"

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ ! -L "$WORK/PROJECT_PLAN.md" ]
    [[ "$output" != *"Plan linked"* ]]
}

@test "feature does not copy a link whose target climbs out with .." {
    printf '# Out\n' > "$BATS_TEST_TMPDIR/dev/outside.md"
    ln -s docs/plans/directives/../../../../outside.md "$PROJ/PROJECT_PLAN.md"

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ ! -L "$WORK/PROJECT_PLAN.md" ]
    [[ "$output" != *"Plan linked"* ]]
}

@test "feature does not copy a link whose target is outside docs/plans/" {
    printf '# readme\n' > "$PROJ/README.md"
    git -C "$PROJ" add README.md
    git -C "$PROJ" commit -q -m readme
    ln -s README.md "$PROJ/PROJECT_PLAN.md"

    run "$DRONE" feature amber-fox-labs topic
    [ "$status" -eq 0 ]
    [ ! -L "$WORK/PROJECT_PLAN.md" ]
    [[ "$output" != *"Plan linked"* ]]
}
