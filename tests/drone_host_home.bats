#!/usr/bin/env bats
# #487: no compose mounts the whole host home dir at /host-home. `drone up` stages only ~/.claude.json into a
# per-repository dir BEFORE `docker compose up`, and `drone doctor` flags the composes that have not migrated.
# Repository names are invented. No container is started: docker and tmux are stubs.

load test_helper/setup

DRONE="${BATS_TEST_DIRNAME}/../drone.zsh"
ROOT="${BATS_TEST_DIRNAME}/.."

setup() {
    setup_temp_dirs
    setup_mock_bin

    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    export WINDOWS="${BATS_TEST_TMPDIR}/windows"
    export UPFLAG="${BATS_TEST_TMPDIR}/up.flag"
    : > "$TRACE"
    : > "$WINDOWS"
    export BORG_TMUX_SESSION="htest"
    export TMUX="/tmp/tmux-1000/default,1234,0"
    unset TMUX_PANE
    export BORG_RESUME_DIR="${BATS_TEST_TMPDIR}/ledger/resume"

    cat > "$MOCK_BIN/tmux" <<'MOCK'
#!/usr/bin/env bash
name_of() { while [[ $# -gt 0 ]]; do [[ "$1" == "-n" ]] && { echo "$2"; return; }; shift; done; }
case "$1" in
    has-session) [[ -s "$WINDOWS" ]] ;;
    list-windows) cat "$WINDOWS" ;;
    new-session|new-window) name_of "$@" >> "$WINDOWS"; echo "%1" ;;
    split-window) echo "%2" ;;
    list-panes) printf '%s\n' "0 %1" "50 %2" ;;
    show-option) exit 1 ;;
    display-message) echo "bash" ;;
esac
exit 0
MOCK
    cat > "$MOCK_BIN/borg" <<'MOCK'
#!/usr/bin/env bash
[[ "$1" == "add" ]] || exit 0
name="${2##*/}"
jq --arg n "$name" --arg p "$2" \
    '.repositories[$n] = ((.repositories[$n] // {}) + {path: $p, tmux_window: null})' \
    "$BORG_REGISTRY" > "$BORG_REGISTRY.n" && mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
MOCK
    # The container is "down" until the first `compose up`; the up line records what the stage dir held at that
    # moment, which is what "staging precedes compose up" means.
    cat > "$MOCK_BIN/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "compose" && " $* " == *" up "* ]]; then
    f="${BORG_STAGE_DIR:-unset}/.claude.json"
    if [[ -f "$f" ]]; then echo "UP staged=yes dir=$BORG_STAGE_DIR content=$(cat "$f")" >> "$TRACE"
    else echo "UP staged=no dir=${BORG_STAGE_DIR:-unset}" >> "$TRACE"; fi
    : > "$UPFLAG"
    exit 0
fi
if [[ "$1" == "ps" ]]; then [[ -f "$UPFLAG" ]] && echo "app-1"; exit 0; fi
exit 0
MOCK
    chmod +x "$MOCK_BIN/tmux" "$MOCK_BIN/borg" "$MOCK_BIN/docker"

    PROJ="$BATS_TEST_TMPDIR/dev/amber-fox-labs"
    mkdir -p "$PROJ/.devcontainer"
    : > "$PROJ/.devcontainer/docker-compose.yml"
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
}

# A registered repository whose compose has the given body. Prints nothing; the path is $BATS_TEST_TMPDIR/dev/<n>.
_register() {
    local name="$1" body="$2" dir="$BATS_TEST_TMPDIR/dev/$1"
    mkdir -p "$dir/.devcontainer"
    printf '%s\n' "$body" > "$dir/.devcontainer/docker-compose.yml"
    jq --arg n "$name" --arg p "$dir" '.repositories[$n] = {path: $p}' "$BORG_REGISTRY" > "$BORG_REGISTRY.n"
    mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
}

@test "no template or base compose mounts the host home dir" {
    local f
    for f in "$ROOT/dotfiles/devcontainer/docker-compose.base.yml" \
             "$ROOT/templates/supabase/docker-compose.yml" \
             "$ROOT/templates/supabase-shared/docker-compose.yml"; do
        run grep -nE '^[^#]*host-home' "$f"
        [ "$status" -eq 1 ]
    done
}

@test "the base compose mounts the staging dir read-only" {
    grep -qE '^ +- \$\{BORG_STAGE_DIR:-.*\}:/run/borg-stage:ro$' "$ROOT/dotfiles/devcontainer/docker-compose.base.yml"
}

@test "scaffold output never mounts the host home dir" {
    printf '#!/usr/bin/env bash\n[[ "$1" == "init" ]] && { mkdir -p supabase; printf "project_id = \\"x\\"\\n" > supabase/config.toml; }\nexit 0\n' > "$MOCK_BIN/supabase"
    chmod +x "$MOCK_BIN/supabase"
    local mode
    for mode in "" "--supabase" "--supabase-shared"; do
        local d="$BATS_TEST_TMPDIR/scaf$RANDOM"
        mkdir -p "$d"
        run "$DRONE" scaffold $mode "$d"
        [ "$status" -eq 0 ]
        run grep -rnE 'host-home' "$d/.devcontainer"
        [ "$status" -eq 1 ]
    done
}

@test "drone up stages ~/.claude.json before docker compose up" {
    printf '{"theme":"dark"}' > "$HOME/.claude.json"
    run "$DRONE" up "$PROJ"
    [ "$status" -eq 0 ]
    local up
    up=$(grep '^UP ' "$TRACE")
    [[ "$up" == *"staged=yes"* ]] || false
    [[ "$up" == *"dir=$XDG_STATE_HOME/borg/stage/amber-fox-labs"* ]] || false
    [[ "$up" == *'content={"theme":"dark"}'* ]] || false
    ls -l "$XDG_STATE_HOME/borg/stage/amber-fox-labs/.claude.json" | grep -qE "^-rw-------[ @.+]"
}

@test "staging holds only .claude.json, never other files from the home dir" {
    printf '{}' > "$HOME/.claude.json"
    printf 'secret' > "$HOME/.netrc"
    run "$DRONE" up "$PROJ"
    [ "$status" -eq 0 ]
    [ -f "$XDG_STATE_HOME/borg/stage/amber-fox-labs/.claude.json" ]
    [ ! -e "$XDG_STATE_HOME/borg/stage/amber-fox-labs/.netrc" ]
    [ "$(ls -A "$XDG_STATE_HOME/borg/stage/amber-fox-labs" | wc -l)" -eq 1 ]
}

@test "a missing host file still creates the staging dir and drops a stale copy" {
    mkdir -p "$XDG_STATE_HOME/borg/stage/amber-fox-labs"
    printf 'stale' > "$XDG_STATE_HOME/borg/stage/amber-fox-labs/.claude.json"
    run "$DRONE" up "$PROJ"
    [ "$status" -eq 0 ]
    [ -d "$XDG_STATE_HOME/borg/stage/amber-fox-labs" ]
    [ ! -e "$XDG_STATE_HOME/borg/stage/amber-fox-labs/.claude.json" ]
    grep -q '^UP staged=no dir=.*/stage/amber-fox-labs' "$TRACE"
}

@test "doctor flags a host-home mount and a gh-config mount, and exits 1" {
    _register "old-mount" $'services:\n  app:\n    volumes:\n      - ~/:/host-home:ro\n      - ~/.config/gh:/home/dev/.config/gh:ro'
    run "$DRONE" doctor
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL old-mount: .devcontainer/docker-compose.yml:4"* ]] || false
    [[ "$output" == *"WARN old-mount: .devcontainer/docker-compose.yml:5"* ]] || false
}

@test "doctor passes a migrated compose and ignores commented mentions" {
    _register "new-mount" $'services:\n  app:\n    volumes:\n      # was ~/:/host-home:ro\n      - ${BORG_STAGE_DIR}:/run/borg-stage:ro'
    run "$DRONE" doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"no host-home, gh-config or read-write config mounts"* ]] || false
}

@test "doctor with only a gh-config mount warns but exits 0" {
    _register "gh-only" $'services:\n  app:\n    volumes:\n      - ~/.config/gh:/home/dev/.config/gh:ro'
    run "$DRONE" doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARN gh-only"* ]] || false
}
