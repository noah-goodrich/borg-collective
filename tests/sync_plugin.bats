#!/usr/bin/env bats
# scripts/sync-plugin.sh: the one-way, additive refresh of the plugin distribution's skills and agents.
# Every case runs a COPY of the script inside a throwaway repository layout, with the distribution
# directories passed through PLUGIN_SKILLS_DIR / PLUGIN_AGENTS_DIR. The default distribution path is a
# real directory on the author's machine and is deliberately never exercised here.

load test_helper/setup

SCRIPT_SRC="${BATS_TEST_DIRNAME}/../scripts/sync-plugin.sh"

setup() {
    setup_temp_dirs
    REPO="$BATS_TEST_TMPDIR/repo"
    DIST="$BATS_TEST_TMPDIR/dist"
    mkdir -p "$REPO/scripts" "$REPO/skills" "$REPO/agents" "$DIST/skills" "$DIST/agents"
    cp "$SCRIPT_SRC" "$REPO/scripts/sync-plugin.sh"
    export PLUGIN_SKILLS_DIR="$DIST/skills"
    export PLUGIN_AGENTS_DIR="$DIST/agents"
}

# _skill <name> <file-body>: the same skill in the source and the distribution, identical.
_skill() {
    mkdir -p "$REPO/skills/$1" "$DIST/skills/$1"
    printf '%s\n' "$2" > "$REPO/skills/$1/SKILL.md"
    printf '%s\n' "$2" > "$DIST/skills/$1/SKILL.md"
}

_agent() {
    printf '%s\n' "$2" > "$REPO/agents/$1.md"
    printf '%s\n' "$2" > "$DIST/agents/$1.md"
}

_sync() { run bash "$REPO/scripts/sync-plugin.sh" "$@"; }

@test "identical trees report in sync and exit 0" {
    _skill alpha "same"
    _agent scout "same"
    _sync
    [ "$status" -eq 0 ]
    [ "$output" = "all skills and agents in sync" ]
}

@test "a missing source skills directory fails with the path named" {
    rm -r "$REPO/skills"
    _sync
    [ "$status" -eq 1 ]
    [[ "$output" == "ERROR: source not found: $REPO/scripts/../skills" ]] || false
}

@test "a missing distribution skills directory fails and names the override variable" {
    _skill alpha "same"
    export PLUGIN_SKILLS_DIR="$BATS_TEST_TMPDIR/nowhere"
    _sync
    [ "$status" -eq 1 ]
    [[ "$output" == *"ERROR: plugin skills dir not found: $BATS_TEST_TMPDIR/nowhere"* ]] || false
    [[ "$output" == *"Set PLUGIN_SKILLS_DIR to override the default path."* ]] || false
}

@test "a drifted skill file is copied and reported by name" {
    _skill alpha "old"
    printf 'new\n' > "$REPO/skills/alpha/SKILL.md"
    _sync
    [ "$status" -eq 0 ]
    [ "$output" = "synced: alpha/SKILL.md" ]
    [ "$(cat "$DIST/skills/alpha/SKILL.md")" = "new" ]
}

@test "a new reference file inside an existing skill is created, with its directory" {
    _skill alpha "same"
    mkdir -p "$REPO/skills/alpha/references/deep"
    printf 'ref\n' > "$REPO/skills/alpha/references/deep/a.md"
    _sync
    [ "$status" -eq 0 ]
    [ "$output" = "synced: alpha/references/deep/a.md" ]
    [ "$(cat "$DIST/skills/alpha/references/deep/a.md")" = "ref" ]
}

@test "dry run reports would-sync lines and changes nothing" {
    _skill alpha "old"
    _agent scout "old"
    printf 'new\n' > "$REPO/skills/alpha/SKILL.md"
    printf 'new\n' > "$REPO/agents/scout.md"
    _sync --dry-run
    [ "$status" -eq 0 ]
    [ "$output" = $'would sync: alpha/SKILL.md\nwould sync: agents/scout.md' ]
    [ "$(cat "$DIST/skills/alpha/SKILL.md")" = "old" ]
    [ "$(cat "$DIST/agents/scout.md")" = "old" ]
}

@test "dry run is still dry when it is not the last argument" {
    _skill alpha "old"
    printf 'new\n' > "$REPO/skills/alpha/SKILL.md"
    _sync --dry-run --something-else
    [ "$status" -eq 0 ]
    [ "$output" = "would sync: alpha/SKILL.md" ]
    [ "$(cat "$DIST/skills/alpha/SKILL.md")" = "old" ]
}

@test "an unknown argument does not turn on dry run" {
    _skill alpha "old"
    printf 'new\n' > "$REPO/skills/alpha/SKILL.md"
    _sync --bogus
    [ "$status" -eq 0 ]
    [ "$output" = "synced: alpha/SKILL.md" ]
}

@test "a skill that is not in the distribution is never created" {
    mkdir -p "$REPO/skills/fresh"
    printf 'x\n' > "$REPO/skills/fresh/SKILL.md"
    _sync
    [ "$status" -eq 0 ]
    [ ! -e "$DIST/skills/fresh" ]
    [ "$output" = "all skills and agents in sync" ]
}

@test "a source directory without SKILL.md is skipped" {
    mkdir -p "$REPO/skills/notes" "$DIST/skills/notes"
    printf 'x\n' > "$REPO/skills/notes/extra.md"
    _sync
    [ "$status" -eq 0 ]
    [ ! -e "$DIST/skills/notes/extra.md" ]
}

@test "dot-prefixed files and directories inside a skill are not synced" {
    _skill alpha "same"
    printf 'h\n' > "$REPO/skills/alpha/.hidden"
    mkdir -p "$REPO/skills/alpha/.cache"
    printf 'c\n' > "$REPO/skills/alpha/.cache/x.md"
    _sync
    [ "$status" -eq 0 ]
    [ "$output" = "all skills and agents in sync" ]
    [ ! -e "$DIST/skills/alpha/.hidden" ]
    [ ! -e "$DIST/skills/alpha/.cache" ]
}

@test "files only the distribution has are never deleted" {
    _skill alpha "same"
    printf 'keep\n' > "$DIST/skills/alpha/local-only.md"
    _agent scout "same"
    printf 'keep\n' > "$DIST/agents/local-agent.md"
    _sync
    [ "$status" -eq 0 ]
    [ "$(cat "$DIST/skills/alpha/local-only.md")" = "keep" ]
    [ "$(cat "$DIST/agents/local-agent.md")" = "keep" ]
}

@test "a drifted agent is copied and reported" {
    _agent scout "old"
    printf 'new\n' > "$REPO/agents/scout.md"
    _sync
    [ "$status" -eq 0 ]
    [ "$output" = "synced: agents/scout.md" ]
    [ "$(cat "$DIST/agents/scout.md")" = "new" ]
}

@test "an agent missing from the distribution is not created" {
    printf 'x\n' > "$REPO/agents/lonely.md"
    _sync
    [ "$status" -eq 0 ]
    [ ! -e "$DIST/agents/lonely.md" ]
    [ "$output" = "all skills and agents in sync" ]
}

@test "non-markdown files in agents are ignored" {
    printf 'x\n' > "$REPO/agents/notes.txt"
    printf 'y\n' > "$DIST/agents/notes.txt"
    _sync
    [ "$status" -eq 0 ]
    [ "$(cat "$DIST/agents/notes.txt")" = "y" ]
}

@test "an absent distribution agents directory skips agents silently but still syncs skills" {
    rm -r "$DIST/agents"
    _skill alpha "old"
    printf 'new\n' > "$REPO/skills/alpha/SKILL.md"
    printf 'z\n' > "$REPO/agents/scout.md"
    _sync
    [ "$status" -eq 0 ]
    [ "$output" = "synced: alpha/SKILL.md" ]
    [ ! -e "$DIST/agents" ]
}

@test "an absent source agents directory skips agents silently" {
    rm -r "$REPO/agents"
    _skill alpha "old"
    printf 'new\n' > "$REPO/skills/alpha/SKILL.md"
    _sync
    [ "$status" -eq 0 ]
    [ "$output" = "synced: alpha/SKILL.md" ]
}

@test "the final line appears only when nothing changed" {
    _skill alpha "old"
    _agent scout "same"
    printf 'new\n' > "$REPO/skills/alpha/SKILL.md"
    _sync
    [[ "$output" != *"all skills and agents in sync"* ]] || false
    _sync
    [ "$output" = "all skills and agents in sync" ]
}
