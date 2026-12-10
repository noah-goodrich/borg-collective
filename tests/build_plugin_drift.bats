#!/usr/bin/env bats
# #521 (second fix from #466): scripts/build-plugin.sh must FAIL, not warn, when generated content differs from the
# committed mirror at an unchanged version. The scratch mirror is a throwaway git repo; PLUGIN_DIR_OVERRIDE keeps the
# live plugin untouched. The build derives the drift itself: the test only commits a stale hook, never the verdict.

load test_helper/setup

BUILD_PLUGIN="${BATS_TEST_DIRNAME}/../scripts/build-plugin.sh"

_git() { git -C "$MIRROR" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }

setup() {
    MIRROR="${BATS_TEST_TMPDIR}/mirror"
    PLUGIN="${MIRROR}/borg-collective"
    mkdir -p "$PLUGIN"
    git -C "$MIRROR" init -q
    PLUGIN_DIR_OVERRIDE="$PLUGIN" bash "$BUILD_PLUGIN" >"${BATS_TEST_TMPDIR}/seed.log" 2>&1
    _git add -A
    _git commit -q -m seed
}

@test "drift: a clean rebuild at the same version exits 0" {
    run env PLUGIN_DIR_OVERRIDE="$PLUGIN" bash "$BUILD_PLUGIN"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [[ "$output" == *"nothing to bump"* ]] || { echo "$output"; false; }
}

@test "drift: changed content at the same version exits non-zero and says DRIFT" {
    local hook
    hook="$(ls "$PLUGIN"/hooks/*.sh | head -n 1)"
    printf '# stale\n' >>"$hook"
    _git commit -q -am "stale hook"
    run env PLUGIN_DIR_OVERRIDE="$PLUGIN" bash "$BUILD_PLUGIN"
    [ "$status" -ne 0 ] || { echo "expected failure: $output"; false; }
    [[ "$output" == *"DRIFT"* ]] || { echo "$output"; false; }
    [[ "$output" != *"Build complete."* ]] || { echo "reported success: $output"; false; }
}

@test "drift: changed content under a version bump still exits 0" {
    local hook
    hook="$(ls "$PLUGIN"/hooks/*.sh | head -n 1)"
    printf '# stale\n' >>"$hook"
    jq '.version = "0.0.1"' "$PLUGIN/.claude-plugin/plugin.json" >"${BATS_TEST_TMPDIR}/pj.json"
    cp "${BATS_TEST_TMPDIR}/pj.json" "$PLUGIN/.claude-plugin/plugin.json"
    _git commit -q -am "older version, stale hook"
    run env PLUGIN_DIR_OVERRIDE="$PLUGIN" bash "$BUILD_PLUGIN"
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [[ "$output" == *"drift covered"* ]] || { echo "$output"; false; }
}
