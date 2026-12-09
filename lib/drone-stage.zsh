#!/usr/bin/env zsh
# lib/drone-stage.zsh — the narrow staging mount that replaced the whole-home /host-home mount (#487), and the
# `drone doctor` scan for composes that have not migrated yet.
#
# Why: Claude Code replaces ~/.claude.json atomically (write-then-rename), which orphans a single-file bind mount,
# so the file is copied fresh at container start. The copy source used to be the whole home directory mounted
# read-only at /host-home, which let any process in a drone read every plaintext secret under $HOME. Now `drone up`
# stages ONLY ~/.claude.json into <state root>/stage/<repository>/ and a compose mounts that directory read-only at
# /run/borg-stage; postStartCommand copies from there.
#
# Expand -> migrate -> contract: an old compose that still mounts /host-home keeps working (its mount does not
# depend on this staging); `drone doctor` lists the ones left to migrate.
#
# Sourced by drone.zsh, which provides info/warn/die and sources lib/state-root.zsh first.

# Usage: _drone_stage_dir <repository>     Prints the per-repository staging directory (host side).
_drone_stage_dir() {
    printf '%s/stage/%s\n' "$(_borg_state_root)" "${1:?_drone_stage_dir: repository required}"
}

# Stage the host files a container may read into the repository's staging dir, and export BORG_STAGE_DIR so the
# compose interpolation (`${BORG_STAGE_DIR}`) resolves to it. Must run BEFORE every `docker compose up`: a missing
# bind source is created by Docker as root. Best-effort: a copy failure warns and never aborts `drone up`.
# Usage: _drone_stage_host_config <repository>
_drone_stage_host_config() {
    local repository="${1:?_drone_stage_host_config: repository required}" dir src tmp
    dir="$(_drone_stage_dir "$repository")"
    src="$HOME/.claude.json"
    if ! { mkdir -p "$dir" && chmod 700 "$dir"; } 2>/dev/null; then
        warn "$repository: cannot create staging dir $dir"
        return 0
    fi
    export BORG_STAGE_DIR="$dir"
    if [[ -f "$src" ]]; then
        tmp="$dir/.claude.json.tmp.$$"
        if { cp "$src" "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$dir/.claude.json"; } 2>/dev/null; then
            return 0
        fi
        rm -f "$tmp" 2>/dev/null
        warn "$repository: could not stage $src"
    else
        # No host file: drop a stale copy so a container never starts with settings the host no longer has.
        rm -f "$dir/.claude.json" 2>/dev/null
    fi
    return 0
}

# Container-side paths of host config that holds code the host later runs (#486): git config, shell, editor and the
# dotfiles claude dir. A compose must mount them read-only, or a process in the drone can plant code the host runs.
# Usage: _drone_config_targets     Prints an awk alternation (no anchors) of those container paths.
_drone_config_targets() {
    printf '%s' '/home/dev/([.]gitconfig|[.]zshrc|[.]p10k[.]zsh|[.]config/(zsh|nvim|dotfiles/(zsh|claude)))'
}

# Print one finding per line for a compose file: "<kind>:<line>:<text>". kind is host-home (a mount of the whole
# home directory at /host-home), gh-config (a ~/.config/gh mount, which exposes a token when gh keeps it in
# hosts.yml), ssh-agent (an unconditional agent socket mount or SSH_AUTH_SOCK, #488) or config-rw (a host config
# mount from _drone_config_targets without :ro). Comment lines are ignored.
# Usage: _drone_compose_findings <compose-file>
_drone_compose_findings() {
    local compose="${1:?_drone_compose_findings: file required}"
    [[ -f "$compose" ]] || return 0
    awk -v targets="^[[:space:]]*-[[:space:]]+[^[:space:]:]+:$(_drone_config_targets)(:[A-Za-z,]+)?[[:space:]]*$" '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*-[[:space:]].*:\/host-home([:[:space:]]|$)/ { printf "host-home:%d:%s\n", NR, $0; next }
        /^[[:space:]]*-[[:space:]].*\/run\/host-services\/ssh-auth\.sock/ { printf "ssh-agent:%d:%s\n", NR, $0; next }
        /^[[:space:]]*SSH_AUTH_SOCK[[:space:]]*:/ { printf "ssh-agent:%d:%s\n", NR, $0; next }
        /^[[:space:]]*-[[:space:]]+~?\/?[^[:space:]]*\.config\/gh:/ { printf "gh-config:%d:%s\n", NR, $0; next }
        $0 ~ targets {
            n = split($0, part, ":")
            if (n < 3 || ("," part[n] ",") !~ /,ro,/) printf "config-rw:%d:%s\n", NR, $0
        }
    ' "$compose"
}

# drone doctor: scan every registered repository's compose for mounts that expose more of the host than needed.
# Exit 1 when a host-home mount is found (a gh-config or config-rw mount alone is a warning). DRONE_DOCTOR_STRICT=1
# also fails on config-rw: set it once every registered compose has migrated (#486, the contract step). Read-only.
cmd_doctor() {
    local registry="${BORG_REGISTRY:-$BORG_DIR/registry.json}"
    [[ -f "$registry" ]] || die "doctor: no registry at $registry"
    local name rpath compose finding kind rest lineno text bad=0 warned=0 rw=0 ssh=0 checked=0
    while IFS=$'\t' read -r name rpath; do
        [[ -n "$name" && -n "$rpath" ]] || continue
        compose="$rpath/$COMPOSE_FILE"
        [[ -f "$compose" ]] || continue
        (( checked++ )) || true
        while IFS= read -r finding; do
            [[ -n "$finding" ]] || continue
            kind="${finding%%:*}"; rest="${finding#*:}"; lineno="${rest%%:*}"; text="${rest#*:}"
            text="${text#"${text%%[![:space:]]*}"}"
            case "$kind" in
                host-home)
                    warn "FAIL $name: $COMPOSE_FILE:$lineno mounts the whole home dir ($text); migrate to the staging mount"
                    (( bad++ )) || true ;;
                gh-config)
                    warn "WARN $name: $COMPOSE_FILE:$lineno mounts the gh config ($text); a token in hosts.yml is readable in the drone"
                    (( warned++ )) || true ;;
                ssh-agent)
                    warn "WARN $name: $COMPOSE_FILE:$lineno forwards the SSH agent unconditionally ($text); move it to docker-compose.ssh.yml and opt in with drone up --ssh"
                    (( ssh++ )) || true ;;
                config-rw)
                    warn "WARN $name: $COMPOSE_FILE:$lineno mounts host config read-write ($text); add :ro so a drone cannot plant code the host runs"
                    (( rw++ )) || true ;;
            esac
        done < <(_drone_compose_findings "$compose")
    done < <(jq -r '.repositories // {} | to_entries[] | [.key, (.value.path // "")] | @tsv' "$registry" 2>/dev/null)
    if (( bad == 0 && warned == 0 && rw == 0 )); then
        info "doctor: $checked composes checked, no host-home, gh-config or read-write config mounts."
    else
        info "doctor: $checked composes checked, $bad host-home mount(s), $warned gh-config mount(s), $rw read-write config mount(s)."
    fi
    (( ssh == 0 )) || info "doctor: $ssh unconditional SSH agent line(s); forwarding should be opt-in (drone up --ssh)."
    (( bad == 0 )) || return 1
    [[ "${DRONE_DOCTOR_STRICT:-}" == 1 ]] && (( rw > 0 )) && return 1
    return 0
}
