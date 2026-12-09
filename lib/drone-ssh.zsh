#!/usr/bin/env zsh
# lib/drone-ssh.zsh — SSH agent forwarding is OFF by default and opt-in per repository (#488).
#
# Why: a drone that holds the forwarded agent socket can sign as the user for every key loaded on the host, for as long
# as the container runs. Model sessions and commits run on the host, so most repositories never need it.
#
# Opt-in mechanism: a registry setting (`ssh_agent: true`), switched by `drone up --ssh` and `drone up --no-ssh`. A
# registry setting and not a bare per-invocation flag because the container is brought up from several places
# (`drone up`, `drone restart`, `drone rebuild`, the auto-up inside `drone exec`); a flag alone would silently drop the
# forwarding on every path but the one that was typed. The setting is borg's, not the compose's, so a team-shared
# compose stays portable.
#
# What it does: the socket mount and SSH_AUTH_SOCK live in a separate compose file next to the main one,
# `.devcontainer/docker-compose.ssh.yml`, and drone adds it with a second `-f` only when the setting is on. The
# `chmod a+rw` the socket needs (Docker Desktop hands it to the container root-owned) runs from drone, after `up`, only
# for an opted-in repository; it used to sit in every postStartCommand.
#
# Expand -> migrate -> contract: a compose that still mounts the socket itself keeps working (its mount does not depend
# on this file); `drone doctor` lists those lines so each can be migrated by hand.
#
# Sourced by drone.zsh, which provides info/warn/die and sources lib/drone-stage.zsh first.

# Name of the opt-in override, relative to the repository's .devcontainer directory.
DRONE_SSH_OVERRIDE_NAME="docker-compose.ssh.yml"

# Usage: _drone_ssh_enabled <repository>     Exit 0 when the registry setting `ssh_agent` is true.
_drone_ssh_enabled() {
    local registry="${BORG_REGISTRY:-$BORG_DIR/registry.json}"
    [[ -f "$registry" ]] || return 1
    jq -e --arg p "$1" '.repositories[$p].ssh_agent == true' "$registry" >/dev/null 2>&1
}

# Usage: _drone_ssh_set <repository> on|off     Write the registry setting. Fails (exit 1) when it cannot.
_drone_ssh_set() {
    _drone_registry_py ssh-agent "$1" --set "$2" >/dev/null
}

# Set the global array _DRONE_COMPOSE_FILES to the `-f` arguments for a repository: the main compose, plus the SSH
# override when the repository opted in and the override exists. An opted-in repository with no override file warns
# once: its compose either still mounts the socket itself (old form) or has no way to forward it.
# Usage: _drone_compose_files <repository> <repository-dir>
_drone_compose_files() {
    local repository="$1" dir="$2"
    local override="$dir/.devcontainer/$DRONE_SSH_OVERRIDE_NAME"
    typeset -ga _DRONE_COMPOSE_FILES
    _DRONE_COMPOSE_FILES=(-f "$dir/$COMPOSE_FILE")
    _drone_ssh_enabled "$repository" || return 0
    if [[ -f "$override" ]]; then
        _DRONE_COMPOSE_FILES+=(-f "$override")
    else
        warn "$repository: ssh_agent is on but $override is missing; add it (see docs/agents/commands.md, drone up --ssh)"
    fi
    return 0
}

# Let the dev user use the forwarded socket. Docker Desktop hands it to the container root-owned, so the unprivileged
# dev user needs it opened. Runs only for an opted-in repository; best-effort, a failure warns and never aborts.
# Usage: _drone_ssh_grant <repository> <repository-dir>
_drone_ssh_grant() {
    local repository="$1" dir="$2" service
    _drone_ssh_enabled "$repository" || return 0
    service=$(get_service_name "$repository")
    [[ -n "$service" ]] || { warn "$repository: ssh_agent is on but no app service is running; skipped the socket grant"; return 0; }
    _drone_compose_files "$repository" "$dir"
    docker compose -p "$repository" "${_DRONE_COMPOSE_FILES[@]}" exec -T -u root "$service" \
        sh -c 'chmod a+rw /run/host-services/ssh-auth.sock' >/dev/null 2>&1 \
        || warn "$repository: could not open the SSH agent socket; git over ssh may fail inside the drone"
    return 0
}

# `docker compose up -d` for a repository, with the SSH override when opted in, then the socket grant.
# Usage: _drone_compose_up <repository> <repository-dir> [extra up flags...]
_drone_compose_up() {
    local repository="$1" dir="$2"; shift 2
    _drone_ensure_worktree_dir "$dir"
    _drone_compose_files "$repository" "$dir"
    docker compose -p "$repository" "${_DRONE_COMPOSE_FILES[@]}" up -d "$@" || return $?
    _drone_ssh_grant "$repository" "$dir"
}
