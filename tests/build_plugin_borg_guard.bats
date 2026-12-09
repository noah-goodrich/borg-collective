#!/usr/bin/env bats
# #571: scripts/build-plugin.sh must not prepend `command -v borg ... || exit 0` to a safety guard hook. That line
# exits 0 before any policy check, so every guard silently enforced nothing wherever borg was not on PATH. Lifecycle
# hooks keep it (they write to ~/.config/borg/). Builds only into a scratch dir via PLUGIN_DIR_OVERRIDE.

load test_helper/setup

BUILD_PLUGIN="${BATS_TEST_DIRNAME}/../scripts/build-plugin.sh"
GUARDS="bash-guard borg-dispatch-guard borg-workflow-model-guard borg-agent-model-guard borg-supabase-guard \
borg-verifier-guard scout-readonly-guard borg-nanoprobe-guard"
LIFECYCLE="borg-link-down borg-link-up borg-notify borg-plan-promote borg-nanoprobe-log"

setup_file() {
    export BUILT_PLUGIN="${BATS_FILE_TMPDIR}/plugin"
    mkdir -p "$BUILT_PLUGIN"
    PLUGIN_DIR_OVERRIDE="$BUILT_PLUGIN" bash "$BUILD_PLUGIN" >"${BATS_FILE_TMPDIR}/build.log" 2>&1
}

@test "build: the scratch build produced every guard hook" {
    local g
    for g in $GUARDS; do
        [ -f "$BUILT_PLUGIN/hooks/$g.sh" ] || { echo "missing built hook: $g"; false; }
    done
}

@test "build: no safety guard carries the borg-on-PATH early exit" {
    local g
    for g in $GUARDS; do
        if grep -q 'command -v borg' "$BUILT_PLUGIN/hooks/$g.sh"; then
            echo "$g still carries 'command -v borg'"
            false
        fi
    done
}

@test "build: lifecycle hooks keep the borg-on-PATH early exit" {
    local h
    for h in $LIFECYCLE; do
        grep -q '^command -v borg >/dev/null 2>&1 || exit 0$' "$BUILT_PLUGIN/hooks/$h.sh" \
            || { echo "$h lost its borg guard"; false; }
    done
}

@test "built borg-verifier-guard still denies git push with borg absent from PATH" {
    local stub="${BATS_TEST_TMPDIR}/bin" t
    mkdir -p "$stub"
    for t in bash python3 jq cat grep sed awk tr head tail cut dirname basename printf env sort uniq wc date; do
        command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$stub/$t"
    done
    run env PATH="$stub" /bin/sh -c 'command -v borg'
    [ "$status" -ne 0 ]
    local json='{"tool_name":"Bash","tool_input":{"command":"git push origin HEAD"},"agent_type":"borg-collective:borg-verifier"}'
    run env PATH="$stub" bash -c "printf '%s' \"\$1\" | bash '$BUILT_PLUGIN/hooks/borg-verifier-guard.sh' 2>&1" _ "$json"
    [ "$status" -eq 2 ] || { echo "expected deny (2), got $status: $output"; false; }
    [[ "$output" == *"borg verifier guard"* ]] || false
}
