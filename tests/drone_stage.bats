#!/usr/bin/env bats
# lib/drone-stage.zsh unit cases: the staging copy's failure rows, the compose scanner's every finding kind,
# and `drone doctor`'s counts, exit codes and skips. drone_host_home.bats covers the happy paths through
# `drone up`; this file drives the functions directly under zsh with info/warn/die reduced to tagged lines.
# Repository names are invented. No container is started.

load test_helper/setup

LIB="${BATS_TEST_DIRNAME}/../lib"

setup() {
    setup_temp_dirs
    mkdir -p "$HOME" "$XDG_STATE_HOME" "$BORG_DIR"
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
    HARNESS="$BATS_TEST_TMPDIR/harness.zsh"
    cat > "$HARNESS" <<EOF
info() { print -r -- "INFO \$*"; }
warn() { print -r -- "WARN \$*"; }
die()  { print -r -- "DIE \$*" >&2; exit 1; }
COMPOSE_FILE=".devcontainer/docker-compose.yml"
source "$LIB/state-root.zsh"
source "$LIB/drone-stage.zsh"
EOF
}

# _z <zsh code>: run it with the libraries loaded, stderr folded into the output.
_z() { run zsh -f -c "source '$HARNESS'; $1" 2>&1; }

# _register <name> <compose body>: a registered repository with that compose.
_register() {
    local dir="$BATS_TEST_TMPDIR/dev/$1"
    mkdir -p "$dir/.devcontainer"
    printf '%s\n' "$2" > "$dir/.devcontainer/docker-compose.yml"
    jq --arg n "$1" --arg p "$dir" '.repositories[$n] = {path: $p}' "$BORG_REGISTRY" > "$BORG_REGISTRY.n"
    mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
}

@test "stage dir is <state root>/stage/<repository>" {
    _z '_drone_stage_dir amber'
    [ "$status" -eq 0 ]
    [ "$output" = "$XDG_STATE_HOME/borg/stage/amber" ]
}

@test "stage dir without a repository fails and says which argument is missing" {
    _z '_drone_stage_dir'
    [ "$status" -ne 0 ]
    [[ "$output" == *"_drone_stage_dir: repository required"* ]] || false
}

@test "staging copies the file at 600 into a 700 dir, exports the dir and leaves no temp file" {
    printf '{"a":1}' > "$HOME/.claude.json"
    _z '_drone_stage_host_config amber; echo "dir=$BORG_STAGE_DIR"'
    [ "$status" -eq 0 ]
    [ "$output" = "dir=$XDG_STATE_HOME/borg/stage/amber" ]
    local dir="$XDG_STATE_HOME/borg/stage/amber"
    [ "$(cat "$dir/.claude.json")" = '{"a":1}' ]
    [ "$(stat -c %a "$dir/.claude.json" 2> /dev/null || stat -f %Lp "$dir/.claude.json")" = "600" ]
    [ "$(stat -c %a "$dir" 2> /dev/null || stat -f %Lp "$dir")" = "700" ]
    [ "$(ls -A "$dir")" = ".claude.json" ]
}

@test "staging replaces an earlier copy with the current host content" {
    mkdir -p "$XDG_STATE_HOME/borg/stage/amber"
    printf 'old' > "$XDG_STATE_HOME/borg/stage/amber/.claude.json"
    printf 'new' > "$HOME/.claude.json"
    _z '_drone_stage_host_config amber'
    [ "$status" -eq 0 ]
    [ "$(cat "$XDG_STATE_HOME/borg/stage/amber/.claude.json")" = "new" ]
}

@test "staging without a host file exports the dir and drops the stale copy" {
    mkdir -p "$XDG_STATE_HOME/borg/stage/amber"
    printf 'stale' > "$XDG_STATE_HOME/borg/stage/amber/.claude.json"
    _z '_drone_stage_host_config amber; echo "dir=$BORG_STAGE_DIR"'
    [ "$status" -eq 0 ]
    [ "$output" = "dir=$XDG_STATE_HOME/borg/stage/amber" ]
    [ ! -e "$XDG_STATE_HOME/borg/stage/amber/.claude.json" ]
}

@test "an uncreatable staging dir warns, exports nothing and does not abort" {
    mkdir -p "$XDG_STATE_HOME/borg"
    : > "$XDG_STATE_HOME/borg/stage"
    printf 'x' > "$HOME/.claude.json"
    unset BORG_STAGE_DIR
    _z '_drone_stage_host_config amber; echo "rc=$? dir=${BORG_STAGE_DIR:-unset}"'
    [ "$status" -eq 0 ]
    [[ "$output" == "WARN amber: cannot create staging dir $XDG_STATE_HOME/borg/stage/amber"$'\n'"rc=0 dir=unset" ]] || false
}

@test "an unreadable host file warns, keeps the old copy, leaves no temp file and does not abort" {
    [ "$(id -u)" -ne 0 ] || skip "root reads any file"
    mkdir -p "$XDG_STATE_HOME/borg/stage/amber"
    printf 'old' > "$XDG_STATE_HOME/borg/stage/amber/.claude.json"
    printf 'secret' > "$HOME/.claude.json"
    chmod 000 "$HOME/.claude.json"
    _z '_drone_stage_host_config amber; echo "rc=$?"'
    chmod 600 "$HOME/.claude.json"
    [ "$status" -eq 0 ]
    [[ "$output" == "WARN amber: could not stage $HOME/.claude.json"$'\n'"rc=0" ]] || false
    [ "$(cat "$XDG_STATE_HOME/borg/stage/amber/.claude.json")" = "old" ]
    [ "$(ls -A "$XDG_STATE_HOME/borg/stage/amber")" = ".claude.json" ]
}

@test "staging without a repository fails" {
    _z '_drone_stage_host_config'
    [ "$status" -ne 0 ]
    [[ "$output" == *"_drone_stage_host_config: repository required"* ]] || false
}

# ── _drone_compose_findings ──────────────────────────────────────────────────────────────────────────────────────

@test "findings: a missing compose file yields nothing and succeeds" {
    _z "_drone_compose_findings '$BATS_TEST_TMPDIR/absent.yml'"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "findings: every kind is reported with its line number and original text" {
    cat > "$BATS_TEST_TMPDIR/c.yml" <<'YML'
services:
  app:
    volumes:
      - ~/:/host-home:ro
      - /run/host-services/ssh-auth.sock:/run/host-services/ssh-auth.sock
      - ~/.config/gh:/home/dev/.config/gh:ro
      - ~/.gitconfig:/home/dev/.gitconfig
    environment:
      SSH_AUTH_SOCK: /run/host-services/x
YML
    _z "_drone_compose_findings '$BATS_TEST_TMPDIR/c.yml'"
    [ "$status" -eq 0 ]
    [ "$output" = "host-home:4:      - ~/:/host-home:ro
ssh-agent:5:      - /run/host-services/ssh-auth.sock:/run/host-services/ssh-auth.sock
gh-config:6:      - ~/.config/gh:/home/dev/.config/gh:ro
config-rw:7:      - ~/.gitconfig:/home/dev/.gitconfig
ssh-agent:9:      SSH_AUTH_SOCK: /run/host-services/x" ]
}

@test "findings: a host config mount is clean only when it carries ro" {
    cat > "$BATS_TEST_TMPDIR/c.yml" <<'YML'
    volumes:
      - ~/.zshrc:/home/dev/.zshrc:ro
      - ~/.zshrc:/home/dev/.zshrc:cached,ro
      - ~/.zshrc:/home/dev/.zshrc:rw
      - ~/.zshrc:/home/dev/.zshrc:cached
      - ~/.p10k.zsh:/home/dev/.p10k.zsh
      - ~/.config/nvim:/home/dev/.config/nvim
      - ~/.config/dotfiles/claude:/home/dev/.config/dotfiles/claude:ro
      - ~/.config/dotfiles/zsh:/home/dev/.config/dotfiles/zsh
      - ~/notes:/home/dev/notes
YML
    _z "_drone_compose_findings '$BATS_TEST_TMPDIR/c.yml'"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | cut -d: -f1,2)" = "config-rw:4
config-rw:5
config-rw:6
config-rw:7
config-rw:9" ]
}

@test "findings: commented lines of every kind are ignored" {
    cat > "$BATS_TEST_TMPDIR/c.yml" <<'YML'
    # - ~/:/host-home:ro
    #   SSH_AUTH_SOCK: /run/host-services/x
    # - /run/host-services/ssh-auth.sock:/x
    # - ~/.config/gh:/home/dev/.config/gh
    # - ~/.gitconfig:/home/dev/.gitconfig
YML
    _z "_drone_compose_findings '$BATS_TEST_TMPDIR/c.yml'"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "findings: the staging mount is not a finding" {
    printf '    volumes:\n      - ${BORG_STAGE_DIR}:/run/borg-stage:ro\n' > "$BATS_TEST_TMPDIR/c.yml"
    _z "_drone_compose_findings '$BATS_TEST_TMPDIR/c.yml'"
    [ -z "$output" ]
}

@test "findings: no file argument fails with the argument named" {
    _z '_drone_compose_findings'
    [ "$status" -ne 0 ]
    [[ "$output" == *"_drone_compose_findings: file required"* ]] || false
}

# ── cmd_doctor ───────────────────────────────────────────────────────────────────────────────────────────────────

@test "doctor without a registry dies naming the path" {
    rm "$BORG_REGISTRY"
    _z 'cmd_doctor'
    [ "$status" -eq 1 ]
    [ "$output" = "DIE doctor: no registry at $BORG_REGISTRY" ]
}

@test "doctor on an empty registry checks nothing and passes" {
    _z 'cmd_doctor'
    [ "$status" -eq 0 ]
    [ "$output" = "INFO doctor: 0 composes checked, no host-home, gh-config or read-write config mounts." ]
}

@test "doctor on a registry with no repositories key passes with zero checked" {
    echo '{}' > "$BORG_REGISTRY"
    _z 'cmd_doctor'
    [ "$status" -eq 0 ]
    [[ "$output" == *"0 composes checked"* ]] || false
}

@test "doctor skips an entry with no path, a missing compose, and counts only real composes" {
    jq '.repositories["no-path"] = {} | .repositories["no-compose"] = {path: "/nonexistent-dir-xyz"}' \
        "$BORG_REGISTRY" > "$BORG_REGISTRY.n"
    mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
    _register clean $'services:\n  app:\n    image: x'
    _z 'cmd_doctor'
    [ "$status" -eq 0 ]
    [ "$output" = "INFO doctor: 1 composes checked, no host-home, gh-config or read-write config mounts." ]
}

@test "doctor reports each finding kind with its repository, file, line and trimmed text, and tallies them" {
    _register hh $'services:\n  app:\n    volumes:\n      - ~/:/host-home:ro'
    _register gh $'services:\n  app:\n    volumes:\n      - ~/.config/gh:/home/dev/.config/gh:ro'
    _register rw $'services:\n  app:\n    volumes:\n      - ~/.gitconfig:/home/dev/.gitconfig'
    _register ag $'services:\n  app:\n    environment:\n      SSH_AUTH_SOCK: /run/x'
    _z 'cmd_doctor'
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARN FAIL hh: .devcontainer/docker-compose.yml:4 mounts the whole home dir (- ~/:/host-home:ro); migrate to the staging mount"* ]] || false
    [[ "$output" == *"WARN WARN gh: .devcontainer/docker-compose.yml:4 mounts the gh config (- ~/.config/gh:/home/dev/.config/gh:ro); a token in hosts.yml is readable in the drone"* ]] || false
    [[ "$output" == *"WARN WARN rw: .devcontainer/docker-compose.yml:4 mounts host config read-write (- ~/.gitconfig:/home/dev/.gitconfig); add :ro so a drone cannot plant code the host runs"* ]] || false
    [[ "$output" == *"WARN WARN ag: .devcontainer/docker-compose.yml:4 forwards the SSH agent unconditionally (SSH_AUTH_SOCK: /run/x); move it to docker-compose.ssh.yml and opt in with drone up --ssh"* ]] || false
    [[ "$output" == *"INFO doctor: 4 composes checked, 1 host-home mount(s), 1 gh-config mount(s), 1 read-write config mount(s)."* ]] || false
    [[ "$output" == *"INFO doctor: 1 unconditional SSH agent line(s); forwarding should be opt-in (drone up --ssh)."* ]] || false
}

@test "doctor with only an ssh-agent line keeps the clean summary, adds the opt-in note and passes" {
    _register ag $'services:\n  app:\n    environment:\n      SSH_AUTH_SOCK: /run/x'
    _z 'cmd_doctor'
    [ "$status" -eq 0 ]
    [[ "$output" == *"no host-home, gh-config or read-write config mounts."* ]] || false
    [[ "$output" == *"1 unconditional SSH agent line(s)"* ]] || false
}

@test "doctor passes read-write config mounts by default and fails them under strict mode" {
    _register rw $'services:\n  app:\n    volumes:\n      - ~/.zshrc:/home/dev/.zshrc'
    _z 'cmd_doctor'
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 read-write config mount(s)."* ]] || false
    _z 'DRONE_DOCTOR_STRICT=1 cmd_doctor'
    [ "$status" -eq 1 ]
    [[ "$output" == *"1 read-write config mount(s)."* ]] || false
}

@test "strict mode passes a registry with no read-write config mounts" {
    _register ok $'services:\n  app:\n    volumes:\n      - ~/.zshrc:/home/dev/.zshrc:ro'
    _z 'DRONE_DOCTOR_STRICT=1 cmd_doctor'
    [ "$status" -eq 0 ]
}

@test "a gh-config mount alone does not fail strict mode" {
    _register gh $'services:\n  app:\n    volumes:\n      - ~/.config/gh:/home/dev/.config/gh:ro'
    _z 'DRONE_DOCTOR_STRICT=1 cmd_doctor'
    [ "$status" -eq 0 ]
}

@test "doctor honours BORG_REGISTRY over the config dir default" {
    _register viaenv $'services:\n  app:\n    volumes:\n      - ~/:/host-home'
    cp "$BORG_REGISTRY" "$BATS_TEST_TMPDIR/other.json"
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
    BORG_REGISTRY="$BATS_TEST_TMPDIR/other.json" _z 'cmd_doctor'
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL viaenv"* ]] || false
}

@test "doctor is read-only: the registry and the composes are byte-identical afterwards" {
    _register hh $'services:\n  app:\n    volumes:\n      - ~/:/host-home:ro'
    local before after
    before="$(cat "$BORG_REGISTRY" "$BATS_TEST_TMPDIR/dev/hh/.devcontainer/docker-compose.yml")"
    _z 'cmd_doctor'
    after="$(cat "$BORG_REGISTRY" "$BATS_TEST_TMPDIR/dev/hh/.devcontainer/docker-compose.yml")"
    [ "$before" = "$after" ]
}
