#!/usr/bin/env bats
# #488: SSH agent forwarding is off by default and opt-in per repository. The generator, both supabase templates and the
# base compose carry no agent socket mount, no SSH_AUTH_SOCK and no `chmod a+rw` on the socket; the opt-in lives in
# docker-compose.ssh.yml, which `drone up --ssh` adds with a second -f. `drone doctor` flags composes that still
# forward unconditionally. Repository names are invented. No container is started: docker and tmux are stubs.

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
    # The container is "down" until the first `compose up`. Every compose call is traced with its full argument list.
    cat > "$MOCK_BIN/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "compose" ]]; then echo "DOCKER $*" >> "$TRACE"; fi
if [[ "$1" == "compose" && " $* " == *" up "* ]]; then : > "$UPFLAG"; exit 0; fi
if [[ "$1" == "ps" ]]; then
    [[ -f "$UPFLAG" ]] || exit 0
    [[ "$*" == *Label* ]] && echo "devcontainer" || echo "app-1"
    exit 0
fi
exit 0
MOCK
    chmod +x "$MOCK_BIN/tmux" "$MOCK_BIN/borg" "$MOCK_BIN/docker"

    PROJ="$BATS_TEST_TMPDIR/dev/amber-fox-labs"
    mkdir -p "$PROJ/.devcontainer"
    : > "$PROJ/.devcontainer/docker-compose.yml"
    : > "$PROJ/.devcontainer/docker-compose.ssh.yml"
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


# Every place the generator or a template can forward the agent. Prints offenders; the caller asserts none.
_forwards_agent() {
    grep -rnE '^[^#]*(ssh-auth\.sock|SSH_AUTH_SOCK)' "$@" || true
}

@test "the base compose and both supabase templates forward no agent and open no socket" {
    local f out
    for f in "$ROOT/dotfiles/devcontainer/docker-compose.base.yml" \
             "$ROOT/templates/supabase/docker-compose.yml" \
             "$ROOT/templates/supabase-shared/docker-compose.yml" \
             "$ROOT/templates/supabase/devcontainer.json" \
             "$ROOT/templates/supabase-shared/devcontainer.json"; do
        out=$(_forwards_agent "$f")
        [ -z "$out" ] || { echo "$out" >&2; false; }
    done
}

@test "scaffold output forwards no agent in the compose or devcontainer.json, in every mode" {
    printf '#!/usr/bin/env bash\n[[ "$1" == "init" ]] && { mkdir -p supabase; printf "project_id = \\"x\\"\\n" > supabase/config.toml; }\nexit 0\n' > "$MOCK_BIN/supabase"
    chmod +x "$MOCK_BIN/supabase"
    local mode d out
    for mode in "" "--supabase" "--supabase-shared"; do
        d="$BATS_TEST_TMPDIR/scaf$RANDOM"
        mkdir -p "$d"
        run "$DRONE" scaffold $mode "$d"
        [ "$status" -eq 0 ]
        out=$(_forwards_agent "$d/.devcontainer/docker-compose.yml" "$d/.devcontainer/devcontainer.json" "$d/.devcontainer/Dockerfile")
        [ -z "$out" ] || { echo "$out" >&2; false; }
        run grep -c 'chmod a+rw' "$d/.devcontainer/devcontainer.json"
        [ "$output" = "0" ]
    done
}

@test "scaffold writes the opt-in override with the socket mount and SSH_AUTH_SOCK, for the app service" {
    printf '#!/usr/bin/env bash\n[[ "$1" == "init" ]] && { mkdir -p supabase; printf "project_id = \\"x\\"\\n" > supabase/config.toml; }\nexit 0\n' > "$MOCK_BIN/supabase"
    chmod +x "$MOCK_BIN/supabase"
    local mode d
    for mode in "" "--supabase" "--supabase-shared"; do
        d="$BATS_TEST_TMPDIR/ovr$RANDOM/zed-works"
        mkdir -p "$d"
        run "$DRONE" scaffold $mode "$d"
        [ "$status" -eq 0 ]
        [ -f "$d/.devcontainer/docker-compose.ssh.yml" ]
        grep -qE '^ +- /run/host-services/ssh-auth\.sock:/run/host-services/ssh-auth\.sock$' "$d/.devcontainer/docker-compose.ssh.yml"
        grep -qE '^ +SSH_AUTH_SOCK: /run/host-services/ssh-auth\.sock$' "$d/.devcontainer/docker-compose.ssh.yml"
    done
}

@test "the override names the same service the main compose extends" {
    local d="$BATS_TEST_TMPDIR/svc/zed-works"
    mkdir -p "$d"
    run "$DRONE" scaffold "$d"
    [ "$status" -eq 0 ]
    grep -qE '^  zed-works-app:$' "$d/.devcontainer/docker-compose.yml"
    grep -qE '^  zed-works-app:$' "$d/.devcontainer/docker-compose.ssh.yml"
}

@test "drone up without opt-in starts the container from the main compose only" {
    run "$DRONE" up "$PROJ"
    [ "$status" -eq 0 ]
    local up
    up=$(grep -E '^DOCKER compose .* up ' "$TRACE")
    [[ "$up" == *"-f $PROJ/.devcontainer/docker-compose.yml"* ]] || false
    [[ "$up" != *"docker-compose.ssh.yml"* ]] || false
    run grep -c 'ssh-auth.sock' "$TRACE"
    [ "$output" = "0" ]
}

@test "drone up --ssh records the opt-in, adds the override, and opens the socket as root" {
    run "$DRONE" up "$PROJ" --ssh
    [ "$status" -eq 0 ]
    [ "$(jq -r '.repositories["amber-fox-labs"].ssh_agent' "$BORG_REGISTRY")" = "true" ]
    local up
    up=$(grep -E '^DOCKER compose .* up ' "$TRACE")
    [[ "$up" == *"-f $PROJ/.devcontainer/docker-compose.yml -f $PROJ/.devcontainer/docker-compose.ssh.yml"* ]] || false
    grep -qE '^DOCKER compose .* exec -T -u root devcontainer sh -c chmod a\+rw /run/host-services/ssh-auth\.sock$' "$TRACE"
}

@test "the opt-in survives a later plain drone up, drone restart and drone exec" {
    run "$DRONE" up "$PROJ" --ssh
    [ "$status" -eq 0 ]
    rm -f "$UPFLAG"
    : > "$TRACE"
    run "$DRONE" up "$PROJ"
    [ "$status" -eq 0 ]
    grep -E '^DOCKER compose .* up ' "$TRACE" | grep -q 'docker-compose.ssh.yml'
    rm -f "$UPFLAG"
    : > "$TRACE"
    run "$DRONE" exec "$PROJ" -- true
    grep -E '^DOCKER compose .* up ' "$TRACE" | grep -q 'docker-compose.ssh.yml'
}

@test "drone up --no-ssh clears the opt-in and the next up drops the override" {
    run "$DRONE" up "$PROJ" --ssh
    [ "$status" -eq 0 ]
    run "$DRONE" up "$PROJ" --no-ssh
    [ "$status" -eq 0 ]
    [ "$(jq -r '.repositories["amber-fox-labs"] | has("ssh_agent")' "$BORG_REGISTRY")" = "false" ]
    rm -f "$UPFLAG"
    : > "$TRACE"
    run "$DRONE" up "$PROJ"
    [ "$status" -eq 0 ]
    run grep -c 'docker-compose.ssh.yml' "$TRACE"
    [ "$output" = "0" ]
}

@test "an opted-in repository whose override file is missing warns and starts from the main compose" {
    rm -f "$PROJ/.devcontainer/docker-compose.ssh.yml"
    run "$DRONE" up "$PROJ" --ssh
    [ "$status" -eq 0 ]
    [[ "$output" == *"docker-compose.ssh.yml is missing"* ]] || false
    run grep -c 'docker-compose.ssh.yml' "$TRACE"
    [ "$output" = "0" ]
}

@test "registry ssh-agent reads off for a fresh entry and rejects a bad value" {
    run "$DRONE" up "$PROJ"
    [ "$status" -eq 0 ]
    run env PYTHONPATH="$ROOT" BORG_DIR="$BORG_DIR" BORG_REGISTRY="$BORG_REGISTRY" python3 -m borg_core.registry.cli ssh-agent amber-fox-labs
    [ "$status" -eq 0 ]
    [ "$output" = "off" ]
    run env PYTHONPATH="$ROOT" BORG_DIR="$BORG_DIR" BORG_REGISTRY="$BORG_REGISTRY" python3 -m borg_core.registry.cli ssh-agent amber-fox-labs --set maybe
    [ "$status" -eq 1 ]
    run env PYTHONPATH="$ROOT" BORG_DIR="$BORG_DIR" BORG_REGISTRY="$BORG_REGISTRY" python3 -m borg_core.registry.cli ssh-agent nope --set on
    [ "$status" -eq 1 ]
}

@test "doctor lists an unconditional agent mount and SSH_AUTH_SOCK with line numbers, and exits 0" {
    _register "old-ssh" $'services:\n  app:\n    volumes:\n      - /run/host-services/ssh-auth.sock:/run/host-services/ssh-auth.sock\n    environment:\n      SSH_AUTH_SOCK: /run/host-services/ssh-auth.sock'
    run "$DRONE" doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARN old-ssh: .devcontainer/docker-compose.yml:4 forwards the SSH agent unconditionally"* ]] || false
    [[ "$output" == *"WARN old-ssh: .devcontainer/docker-compose.yml:6"* ]] || false
    [[ "$output" == *"2 unconditional SSH agent line(s)"* ]] || false
}

@test "doctor ignores a compose with no agent forwarding and commented mentions" {
    _register "new-ssh" $'services:\n  app:\n    volumes:\n      # - /run/host-services/ssh-auth.sock:/run/host-services/ssh-auth.sock\n      - ..:/workspace:cached'
    run "$DRONE" doctor
    [ "$status" -eq 0 ]
    [[ "$output" != *"SSH agent"* ]] || false
}
