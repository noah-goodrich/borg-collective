#!/usr/bin/env bats
# What a Queen session loads at startup (issue 429). Two producers feed it: `_borg_orchestrator_context` (the system
# prompt `borg init` builds) and the SessionStart hook (`hooks/borg-link-down.sh`, orchestrator mode). The roster
# belongs to the hook alone, because only the hook carries each repository's next action; the system prompt carries
# only the Queen's own latest checkpoint excerpt, never another repository's.
#
# Every repository name here is a placeholder.

load test_helper/setup

BORG="${BATS_TEST_DIRNAME}/../borg.zsh"
BORG_START="${BATS_TEST_DIRNAME}/../hooks/borg-link-down.sh"

setup() {
    setup_temp_dirs
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    unset BORG_QUEEN_IDLE_DAYS
    mkdir -p "$BORG_DIR" "$HOME/dev"
    # The status deriver's one tmux read; every other tmux call is a quiet success.
    printf '#!/usr/bin/env bash\n[ "$1 $2" = "list-panes -a" ] && printf "%%s" "${TMUX_MOCK_PANES:-}"\nexit 0\n' \
        > "$MOCK_BIN/tmux"
    chmod +x "$MOCK_BIN/tmux"
}

# An ISO timestamp N days in the past; BSD date first, GNU date second.
_iso_days_ago() {
    date -u -v-"$1"d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "$1 days ago" +%Y-%m-%dT%H:%M:%SZ
}

# A checkpoint file name (local time, the way a real one is named) N days in the past.
_stamp_days_ago() {
    date -v-"$1"d +%Y-%m-%d-%H%M%S 2>/dev/null || date -d "$1 days ago" +%Y-%m-%d-%H%M%S
}

# A repository directory carrying one checkpoint whose body names the repository. Since derive-dont-store S1 the
# checkpoint OWNS the repository's last activity (borg_core/link/facts.py), so it is named `$2` days ago; with
# `never` it is an automatic checkpoint (the PreCompact marker), which states its excerpt and no time.
_repo_with_checkpoint() {
    local dir="${BATS_TEST_TMPDIR}/ws/$1" name="2026-01-01-0900" marker=""
    if [ "$2" = "never" ]; then
        marker=$'\n<!-- borg:auto-checkpoint -->\n'
    else
        name=$(_stamp_days_ago "$2")
    fi
    mkdir -p "$dir/.borg/checkpoints"
    printf '**tl;dr** -- MARK_%s\n\n## Next session\n\nNext step for %s.\n%s' "$1" "$1" "$marker" \
        > "$dir/.borg/checkpoints/${name}.md"
    printf '%s' "$dir"
}

# _registry_entry <name> <status> <days-ago|never>: one entry for the registry JSON, with a checkpoint on disk.
_registry_entry() {
    local dir
    dir=$(_repo_with_checkpoint "$1" "$3")
    printf '"%s":{"path":"%s","status":"%s","source":"cli"}' "$1" "$dir" "$2"
}

# _write_registry <name:status:days>...  (registry order is the argument order). A `waiting` or `active` row gets a
# live `claude` pane in its directory, which is what lets its hook word stand.
_write_registry() {
    local spec out="" sep=""
    TMUX_MOCK_PANES=""
    for spec in "$@"; do
        IFS=: read -r n s d <<< "$spec"
        out+="${sep}$(_registry_entry "$n" "$s" "$d")"
        sep=","
        case "$s" in waiting|active) TMUX_MOCK_PANES+=$'claude\t'"${BATS_TEST_TMPDIR}/ws/$n"$'\n' ;; esac
    done
    export TMUX_MOCK_PANES
    printf '{"repositories":{%s}}' "$out" > "$BORG_REGISTRY"
}

_orchestrator_context() {
    run bash -c "zsh -c \"set -- help; source '$BORG' >/dev/null 2>&1; _borg_orchestrator_context\" 2>/dev/null"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

# Hook state for one repository: the status and last_activity live in its per-repository state file.
_seed_state() {
    local dir="${BATS_TEST_TMPDIR}/ws/$1" sf
    sf=$(state_path_of "$dir" "")
    mkdir -p "${sf%/*}"
    printf '{"status":"%s","last_activity":"%s"}' "$2" "$(_iso_days_ago "$3")" > "$sf"
}

_hook_context() {
    run bash "$BORG_START" <<< "$(printf '{"session_id":"s","cwd":"%s"}' "$HOME/dev")"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
    HOOK_CTX=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
}


# ── The roster prints once, from the hook ───────────────────────────────────────────────────────────────────────

@test "roster: the system prompt no longer carries a Repository registry list" {
    _write_registry alpha:idle:1 beta:waiting:2
    mkdir -p "$HOME/dev/.borg/checkpoints"
    printf 'QUEEN_MARK\n' > "$HOME/dev/.borg/checkpoints/2026-12-01-0900.md"
    _orchestrator_context
    [[ "$output" != *"Repository registry:"* ]] || false
    [[ "$output" != *"  alpha ["* ]] || false
    [[ "$output" != *"  beta ["* ]] || false
    [[ "$output" == *"Current time:"* ]] || false
    [[ "$output" == *"Latest checkpoints:"* ]] || false
    [[ "$output" == *"QUEEN_MARK"* ]] || false
    [[ "$output" != *"MARK_alpha"* && "$output" != *"MARK_beta"* ]] || { echo "another repository's checkpoint leaked"; false; }
}

@test "roster: the hook names each repository exactly once, with its next action" {
    _write_registry alpha:idle:1 beta:idle:2
    _seed_state alpha idle 1
    _seed_state beta idle 2
    _hook_context
    [ "$(printf '%s\n' "$HOOK_CTX" | grep -c '• alpha ')" = "1" ]
    [ "$(printf '%s\n' "$HOOK_CTX" | grep -c '• beta ')" = "1" ]
    [[ "$HOOK_CTX" == *"next: Next step for alpha."* ]] || false
}

# ── Long-idle repositories are counted, not listed ──────────────────────────────────────────────────────────────

_cutoff_registry() {
    _write_registry fresh:idle:5 old:idle:45 ancient-waiting:waiting:90 ancient-active:active:200 never-seen:idle:never
    _seed_state fresh idle 5
    _seed_state old idle 45
    _seed_state ancient-waiting waiting 90
    _seed_state ancient-active active 200
}

@test "idle cutoff: repositories idle past 7 days are hidden and counted on one line" {
    _cutoff_registry
    _hook_context
    [[ "$HOOK_CTX" == *"• fresh "* ]] || false
    [[ "$HOOK_CTX" != *"• old "* ]] || false
    [[ "$HOOK_CTX" != *"• never-seen "* ]] || false
    [[ "$HOOK_CTX" == *"+ 2 idle 7+ days (borg link for all)"* ]] || false
    [[ "$HOOK_CTX" == *"You are the QUEEN (5 repositories)"* ]] || false
}

@test "idle cutoff: a repository idle 10 days folds into the count at the 7-day default" {
    _write_registry week:idle:6 ten:idle:10
    _seed_state week idle 6
    _seed_state ten idle 10
    _hook_context
    [[ "$HOOK_CTX" == *"• week "* ]] || false
    [[ "$HOOK_CTX" != *"• ten "* ]] || false
    [[ "$HOOK_CTX" == *"+ 1 idle 7+ days (borg link for all)"* ]] || false
}

@test "next excerpt: a long next action is cut near 100 characters on a word boundary with an ellipsis" {
    _write_registry longy:idle:1
    local long="alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra"
    printf '## Next session\n\n%s\n' "$long" > "$BATS_TEST_TMPDIR/ws/longy/.borg/checkpoints/$(_stamp_days_ago 1).md"
    _seed_state longy idle 1
    _hook_context
    line=$(printf '%s\n' "$HOOK_CTX" | grep '• longy ')
    hint="${line#*next: }"
    [[ "$hint" == *"…" ]] || false
    [ "${#hint}" -le 101 ]
    [[ "$hint" == *" papa…"* || "$hint" == *" oscar…"* || "$hint" == *" november…"* ]] || { echo "$hint"; false; }
    [[ "$hint" != *"sierra"* ]] || false
}

@test "next excerpt: when the character after the cut is a space the last whole word is kept" {
    _write_registry edgey:idle:1
    local head="aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa bbbbbbbbbbbbbbbbbbbb"
    [ "${#head}" -eq 100 ]
    printf '## Next session\n\n%s tail\n' "$head" > "$BATS_TEST_TMPDIR/ws/edgey/.borg/checkpoints/$(_stamp_days_ago 1).md"
    _seed_state edgey idle 1
    _hook_context
    line=$(printf '%s\n' "$HOOK_CTX" | grep '• edgey ')
    hint="${line#*next: }"
    [ "$hint" = "${head}…" ]
}

@test "next excerpt: a short next action is not clipped" {
    _write_registry shorty:idle:1
    _seed_state shorty idle 1
    _hook_context
    [[ "$HOOK_CTX" == *"next: Next step for shorty."$'\n'* ]] || false
}

@test "idle cutoff: waiting and active repositories always show, however old" {
    _cutoff_registry
    _hook_context
    [[ "$HOOK_CTX" == *"• ancient-waiting [waiting]"* ]] || false
    [[ "$HOOK_CTX" == *"• ancient-active [active]"* ]] || false
}

@test "idle cutoff: BORG_QUEEN_IDLE_DAYS overrides the 7-day default" {
    _cutoff_registry
    export BORG_QUEEN_IDLE_DAYS=60
    _hook_context
    [[ "$HOOK_CTX" == *"• old "* ]] || false
    [[ "$HOOK_CTX" == *"+ 1 idle 60+ days (borg link for all)"* ]] || false
}

@test "idle cutoff: a non-numeric BORG_QUEEN_IDLE_DAYS falls back to the default" {
    _cutoff_registry
    export BORG_QUEEN_IDLE_DAYS=soon
    _hook_context
    [[ "$HOOK_CTX" == *"+ 2 idle 7+ days (borg link for all)"* ]] || false
}

@test "idle cutoff: no count line when every repository is inside the window" {
    _write_registry alpha:idle:1 beta:idle:2
    _seed_state alpha idle 1
    _seed_state beta idle 2
    _hook_context
    [[ "$HOOK_CTX" != *"borg link for all"* ]] || false
}
