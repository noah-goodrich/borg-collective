#!/usr/bin/env bats
# The SessionStart hook's directive list (hooks/borg-link-down.sh). A directive whose frontmatter `status:` marks it
# finished is left out, and a frontmatter-led directive is summarised by its first content line, not its `---` fence.

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-link-down.sh"

setup() {
    setup_temp_dirs
}

_context_for() {
    printf '{"session_id":"d-1","cwd":"%s"}' "$1" | bash "$HOOK" | jq -r '.hookSpecificOutput.additionalContext'
}

@test "directives: a finished status is left out, an active one stays" {
    local repo="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "$repo/docs/plans/directives"
    printf -- '---\nstatus: superseded  # by decision 15\n---\n# Old\n\nOld body.\n' >"$repo/docs/plans/directives/old.md"
    printf -- '---\nstatus: "Done"\n---\n# Shipped\n\nShipped body.\n' >"$repo/docs/plans/directives/shipped.md"
    printf -- '---\nstatus: active\n---\n# Live\n\nLive body.\n' >"$repo/docs/plans/directives/live.md"

    run _context_for "$repo"

    [ "$status" -eq 0 ]
    [[ "$output" == *"live.md: Live body."* ]] || false
    [[ "$output" != *"old.md"* ]] || false
    [[ "$output" != *"shipped.md"* ]] || false
}

@test "directives: a frontmatter-led file is summarised by its first content line" {
    local repo="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "$repo/docs/plans/directives"
    printf -- '---\ntitle: x\n---\n# Heading\n\nReal summary.\n' >"$repo/docs/plans/directives/fm.md"

    run _context_for "$repo"

    [ "$status" -eq 0 ]
    [[ "$output" == *"fm.md: Real summary."* ]] || false
    [[ "$output" != *"fm.md: ---"* ]] || false
}
