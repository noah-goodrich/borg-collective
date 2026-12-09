#!/usr/bin/env bats
# #486: host config that holds code the host later runs (git, shell, editor, dotfiles claude) is mounted read-only,
# so a process inside a drone cannot plant a payload that runs on the host. The generator, the templates and the base
# compose all emit :ro, and `drone doctor` flags existing composes that still mount it read-write.
# Repository names are invented. No container is started.

load test_helper/setup

DRONE="${BATS_TEST_DIRNAME}/../drone.zsh"
ROOT="${BATS_TEST_DIRNAME}/.."

# Container-side targets that must be read-only wherever a compose mounts them.
TARGETS=(
    /home/dev/.gitconfig
    /home/dev/.config/zsh
    /home/dev/.config/nvim
    /home/dev/.config/dotfiles/zsh
    /home/dev/.config/dotfiles/claude
    /home/dev/.zshrc
    /home/dev/.p10k.zsh
)

setup() {
    setup_temp_dirs
    setup_mock_bin
    echo '{"repositories":{}}' > "$BORG_REGISTRY"
}

# Fails (prints the offender) when a mount line for any target in the file lacks :ro. Prints how many it checked.
_assert_ro() {
    local file="$1" t line seen=0
    for t in "${TARGETS[@]}"; do
        while IFS= read -r line; do
            [[ "$line" =~ ^[[:space:]]*-[[:space:]] ]] || continue
            seen=$(( seen + 1 ))
            [[ "$line" =~ :ro[[:space:]]*$ ]] || { echo "read-write mount in $file: $line" >&2; return 1; }
        done < <(grep -F -- ":$t" "$file" | grep -vE '^[[:space:]]*#' || true)
    done
    (( seen > 0 )) || { echo "no config mounts found in $file" >&2; return 1; }
}

_register() {
    local name="$1" body="$2" dir="$BATS_TEST_TMPDIR/dev/$1"
    mkdir -p "$dir/.devcontainer"
    printf '%s\n' "$body" > "$dir/.devcontainer/docker-compose.yml"
    jq --arg n "$name" --arg p "$dir" '.repositories[$n] = {path: $p}' "$BORG_REGISTRY" > "$BORG_REGISTRY.n"
    mv "$BORG_REGISTRY.n" "$BORG_REGISTRY"
}

@test "the base compose and both supabase templates mount host config read-only" {
    _assert_ro "$ROOT/dotfiles/devcontainer/docker-compose.base.yml"
    _assert_ro "$ROOT/templates/supabase/docker-compose.yml"
    _assert_ro "$ROOT/templates/supabase-shared/docker-compose.yml"
}

@test "scaffold output mounts host config read-only in every mode" {
    printf '#!/usr/bin/env bash\n[[ "$1" == "init" ]] && { mkdir -p supabase; printf "project_id = \\"x\\"\\n" > supabase/config.toml; }\nexit 0\n' > "$MOCK_BIN/supabase"
    chmod +x "$MOCK_BIN/supabase"
    local mode d
    for mode in "" "--supabase" "--supabase-shared"; do
        d="$BATS_TEST_TMPDIR/scaf$RANDOM"
        mkdir -p "$d"
        run "$DRONE" scaffold $mode "$d"
        [ "$status" -eq 0 ]
        _assert_ro "$d/.devcontainer/docker-compose.yml"
    done
}

@test "the assertion helper rejects a read-write mount" {
    printf 'services:\n  a:\n    volumes:\n      - ~/.gitconfig:/home/dev/.gitconfig:cached\n' > "$BATS_TEST_TMPDIR/rw.yml"
    run _assert_ro "$BATS_TEST_TMPDIR/rw.yml"
    [ "$status" -eq 1 ]
}

@test "doctor warns on read-write config mounts with the line number and exits 0" {
    _register "old-rw" $'services:\n  app:\n    volumes:\n      - ~/.gitconfig:/home/dev/.gitconfig:cached\n      - ~/.config/nvim:/home/dev/.config/nvim\n      - ~/.config/zsh:/home/dev/.config/zsh:rw'
    run "$DRONE" doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARN old-rw: .devcontainer/docker-compose.yml:4 mounts host config read-write"* ]] || false
    [[ "$output" == *"WARN old-rw: .devcontainer/docker-compose.yml:5"* ]] || false
    [[ "$output" == *"WARN old-rw: .devcontainer/docker-compose.yml:6"* ]] || false
    [[ "$output" == *"3 read-write config mount(s)"* ]] || false
}

@test "doctor passes read-only mounts, ro with other options, and commented lines" {
    _register "new-ro" $'services:\n  app:\n    volumes:\n      - ~/.gitconfig:/home/dev/.gitconfig:ro\n      - ~/.config/nvim:/home/dev/.config/nvim:ro,cached\n      # - ~/.config/zsh:/home/dev/.config/zsh:cached'
    run "$DRONE" doctor
    [ "$status" -eq 0 ]
    [[ "$output" != *"WARN"* ]] || false
    [[ "$output" == *"no host-home, gh-config or read-write config mounts"* ]] || false
}

@test "doctor ignores mounts of other container paths" {
    _register "other" $'services:\n  app:\n    volumes:\n      - ~/.config/borg:/home/dev/.config/borg:cached\n      - ..:/workspace:cached'
    run "$DRONE" doctor
    [ "$status" -eq 0 ]
    [[ "$output" != *"WARN"* ]] || false
}

@test "DRONE_DOCTOR_STRICT=1 makes a read-write config mount fail" {
    _register "old-rw" $'services:\n  app:\n    volumes:\n      - ~/.gitconfig:/home/dev/.gitconfig:cached'
    DRONE_DOCTOR_STRICT=1 run "$DRONE" doctor
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARN old-rw"* ]] || false
}
