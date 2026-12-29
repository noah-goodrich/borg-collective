#!/usr/bin/env bats
# lib/drone-ssh.zsh unit cases: the opt-in read and write, the compose argument list, the socket grant's
# three outcomes and `docker compose up`'s exit-code contract. drone_ssh_agent.bats covers the same feature
# end to end through `drone up`; this file drives the functions directly under zsh. `docker` is a stub that
# records every call, so no container exists and the real ssh agent is never touched.

load test_helper/setup

LIB="${BATS_TEST_DIRNAME}/../lib"
ROOT="${BATS_TEST_DIRNAME}/.."

setup() {
    setup_temp_dirs
    setup_mock_bin
    mkdir -p "$HOME" "$BORG_DIR"
    export TRACE="$BATS_TEST_TMPDIR/trace.log"
    export PSLOG="$BATS_TEST_TMPDIR/ps.log"
    : > "$TRACE"
    : > "$PSLOG"
    export SERVICE="app"
    export UP_RC=0
    export EXEC_RC=0
    cat > "$MOCK_BIN/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "ps" ]]; then echo "ps" >> "$PSLOG"; echo "$SERVICE"; exit 0; fi
printf 'DOCKER %s\n' "$*" >> "$TRACE"
[[ " $* " == *" up "* ]] && exit "$UP_RC"
[[ " $* " == *" exec "* ]] && exit "$EXEC_RC"
exit 0
MOCK
    chmod +x "$MOCK_BIN/docker"

    REPO_DIR="$BATS_TEST_TMPDIR/dev/amber"
    mkdir -p "$REPO_DIR/.devcontainer"
    : > "$REPO_DIR/.devcontainer/docker-compose.yml"
    echo '{"repositories":{"amber":{"path":"'"$REPO_DIR"'"}}}' > "$BORG_REGISTRY"

    HARNESS="$BATS_TEST_TMPDIR/harness.zsh"
    cat > "$HARNESS" <<EOF
info() { print -r -- "INFO \$*"; }
warn() { print -r -- "WARN \$*"; }
die()  { print -r -- "DIE \$*" >&2; exit 1; }
COMPOSE_FILE=".devcontainer/docker-compose.yml"
get_service_name() { docker ps --format '{{.Label "service"}}' | head -1; }
_drone_ensure_worktree_dir() { print -r -- "ENSURE \$1"; }
_drone_registry_py() { PYTHONSAFEPATH=1 PYTHONPATH="$ROOT" python3 -m borg_core.registry.cli "\$@"; }
source "$LIB/drone-ssh.zsh"
EOF
}

_z() { run zsh -f -c "source '$HARNESS'; $1" 2>&1; }

_opt_in() { jq '.repositories.amber.ssh_agent = true' "$BORG_REGISTRY" > "$BORG_REGISTRY.n" && mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"; }
_override() { : > "$REPO_DIR/.devcontainer/docker-compose.ssh.yml"; }

# ── _drone_ssh_enabled / _drone_ssh_set ──────────────────────────────────────────────────────────────────────────

@test "enabled: false for a repository that never opted in" {
    _z '_drone_ssh_enabled amber'
    [ "$status" -eq 1 ]
}

@test "enabled: true once the registry says ssh_agent true" {
    _opt_in
    _z '_drone_ssh_enabled amber'
    [ "$status" -eq 0 ]
}

@test "enabled: only the boolean true counts, not the string or false" {
    jq '.repositories.amber.ssh_agent = "true"' "$BORG_REGISTRY" > "$BORG_REGISTRY.n" && mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
    _z '_drone_ssh_enabled amber'
    [ "$status" -eq 1 ]
    jq '.repositories.amber.ssh_agent = false' "$BORG_REGISTRY" > "$BORG_REGISTRY.n" && mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
    _z '_drone_ssh_enabled amber'
    [ "$status" -eq 1 ]
}

@test "enabled: false for a repository the registry does not know" {
    _opt_in
    _z '_drone_ssh_enabled other'
    [ "$status" -eq 1 ]
}

@test "enabled: false, not an error, when there is no registry file" {
    rm "$BORG_REGISTRY"
    _z '_drone_ssh_enabled amber'
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "enabled: BORG_REGISTRY wins over the config dir default" {
    _opt_in
    cp "$BORG_REGISTRY" "$BATS_TEST_TMPDIR/other.json"
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
    BORG_REGISTRY="$BATS_TEST_TMPDIR/other.json" _z '_drone_ssh_enabled amber'
    [ "$status" -eq 0 ]
}

@test "set on then off round-trips through the registry and prints nothing" {
    _z '_drone_ssh_set amber on; echo "rc=$?"; _drone_ssh_enabled amber; echo "enabled=$?"'
    [ "$output" = $'rc=0\nenabled=0' ]
    _z '_drone_ssh_set amber off; echo "rc=$?"; _drone_ssh_enabled amber; echo "enabled=$?"'
    [ "$output" = $'rc=0\nenabled=1' ]
}

@test "set fails for a repository the registry does not know" {
    _z '_drone_ssh_set ghost on'
    [ "$status" -ne 0 ]
    [[ "$output" == *"ghost"* ]] || false
    [ "$(jq -r '.repositories | keys | join(",")' "$BORG_REGISTRY")" = "amber" ]
}

@test "set fails for a value other than on or off and leaves the registry alone" {
    local before
    before="$(cat "$BORG_REGISTRY")"
    _z '_drone_ssh_set amber maybe'
    [ "$status" -ne 0 ]
    [ "$(cat "$BORG_REGISTRY")" = "$before" ]
}

# ── _drone_compose_files ─────────────────────────────────────────────────────────────────────────────────────────

@test "compose files: a repository that did not opt in gets the main compose only" {
    _override
    _z "_drone_compose_files amber '$REPO_DIR'; print -rl -- \"\${_DRONE_COMPOSE_FILES[@]}\""
    [ "$status" -eq 0 ]
    [ "$output" = $'-f\n'"$REPO_DIR/.devcontainer/docker-compose.yml" ]
}

@test "compose files: an opted-in repository with the override gets both, main first" {
    _opt_in
    _override
    _z "_drone_compose_files amber '$REPO_DIR'; print -rl -- \"\${_DRONE_COMPOSE_FILES[@]}\""
    [ "$status" -eq 0 ]
    [ "$output" = "-f
$REPO_DIR/.devcontainer/docker-compose.yml
-f
$REPO_DIR/.devcontainer/docker-compose.ssh.yml" ]
}

@test "compose files: opted in with no override file warns once and uses the main compose only" {
    _opt_in
    _z "_drone_compose_files amber '$REPO_DIR'; echo \"rc=\$?\"; print -rl -- \"\${_DRONE_COMPOSE_FILES[@]}\""
    [ "$status" -eq 0 ]
    [ "$output" = "WARN amber: ssh_agent is on but $REPO_DIR/.devcontainer/docker-compose.ssh.yml is missing; add it (see docs/agents/commands.md, drone up --ssh)
rc=0
-f
$REPO_DIR/.devcontainer/docker-compose.yml" ]
}

@test "compose files: a second call replaces the array rather than appending" {
    _opt_in
    _override
    _z "_drone_compose_files amber '$REPO_DIR'; _drone_compose_files amber '$REPO_DIR'; echo \"\${#_DRONE_COMPOSE_FILES[@]}\""
    [ "$output" = "4" ]
}

# ── _drone_ssh_grant ─────────────────────────────────────────────────────────────────────────────────────────────

@test "grant: no opt-in means no docker call at all" {
    _z "_drone_ssh_grant amber '$REPO_DIR'; echo \"rc=\$?\""
    [ "$output" = "rc=0" ]
    [ ! -s "$TRACE" ]
    [ ! -s "$PSLOG" ]
}

@test "grant: opted in with no running app service warns and skips the exec" {
    _opt_in
    export SERVICE=""
    _z "_drone_ssh_grant amber '$REPO_DIR'; echo \"rc=\$?\""
    [ "$output" = "WARN amber: ssh_agent is on but no app service is running; skipped the socket grant
rc=0" ]
    [ ! -s "$TRACE" ]
}

@test "grant: opted in opens the socket as root in the app service, with the override file" {
    _opt_in
    _override
    _z "_drone_ssh_grant amber '$REPO_DIR'; echo \"rc=\$?\""
    [ "$output" = "rc=0" ]
    [ "$(cat "$TRACE")" = "DOCKER compose -p amber -f $REPO_DIR/.devcontainer/docker-compose.yml -f $REPO_DIR/.devcontainer/docker-compose.ssh.yml exec -T -u root app sh -c chmod a+rw /run/host-services/ssh-auth.sock" ]
}

@test "grant: a failed exec warns that git over ssh may fail and still returns 0" {
    _opt_in
    _override
    export EXEC_RC=1
    _z "_drone_ssh_grant amber '$REPO_DIR'; echo \"rc=\$?\""
    [ "$output" = "WARN amber: could not open the SSH agent socket; git over ssh may fail inside the drone
rc=0" ]
}

# ── _drone_compose_up ────────────────────────────────────────────────────────────────────────────────────────────

@test "up without opt-in: ensures the worktree dir, runs compose up with the extra flags, no grant" {
    _z "_drone_compose_up amber '$REPO_DIR' --build --force-recreate; echo \"rc=\$?\""
    [ "$output" = "ENSURE $REPO_DIR
rc=0" ]
    [ "$(cat "$TRACE")" = "DOCKER compose -p amber -f $REPO_DIR/.devcontainer/docker-compose.yml up -d --build --force-recreate" ]
}

@test "up with opt-in: adds the override, then grants the socket after the up" {
    _opt_in
    _override
    _z "_drone_compose_up amber '$REPO_DIR'; echo \"rc=\$?\""
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$TRACE")" = "DOCKER compose -p amber -f $REPO_DIR/.devcontainer/docker-compose.yml -f $REPO_DIR/.devcontainer/docker-compose.ssh.yml up -d" ]
    [[ "$(sed -n 2p "$TRACE")" == *" exec -T -u root app sh -c chmod a+rw /run/host-services/ssh-auth.sock" ]] || false
    [ "$(wc -l < "$TRACE" | tr -d ' ')" = "2" ]
}

@test "up propagates compose's exit code and skips the grant" {
    _opt_in
    _override
    export UP_RC=7
    _z "_drone_compose_up amber '$REPO_DIR'; echo \"rc=\$?\""
    [[ "$output" == *"rc=7" ]] || false
    [ "$(wc -l < "$TRACE" | tr -d ' ')" = "1" ]
    [[ "$(cat "$TRACE")" != *" exec "* ]] || false
}
