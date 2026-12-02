#!/usr/bin/env bats
# Tests for hooks/borg-plan-promote.sh — auto-promote ExitPlanMode plan to PROJECT_PLAN.md.
#
# Hook behavior:
#   - Project-mode + ExitPlanMode in transcript (since last user turn) + no PROJECT_PLAN → writes file
#   - Project-mode + ExitPlanMode + existing PROJECT_PLAN → no write, exit 0
#   - Project-mode + no ExitPlanMode in transcript → no write, exit 0
#   - Orchestrator-mode (cwd == BORG_ORCHESTRATOR_ROOT) → no write, exit 0
#   - Edit target outside repo → no write, exit 0
#   - ExitPlanMode from prior user turn (not current) → no write, exit 0

load test_helper/setup

HOOK="${BATS_TEST_DIRNAME}/../hooks/borg-plan-promote.sh"
LIB="${BATS_TEST_DIRNAME}/../lib/borg-hooks.sh"

# Build a minimal PreToolUse input JSON for an Edit tool call.
# Arguments: session_id cwd file_path
_make_edit_input() {
    local session_id="$1" cwd="$2" file_path="$3"
    jq -nc \
        --arg sid "$session_id" \
        --arg cwd "$cwd" \
        --arg fp  "$file_path" \
        '{tool_name: "Edit", session_id: $sid, cwd: $cwd, tool_input: {file_path: $fp}}'
}

# Build a minimal PreToolUse input JSON for a Write tool call.
_make_write_input() {
    local session_id="$1" cwd="$2" file_path="$3"
    jq -nc \
        --arg sid "$session_id" \
        --arg cwd "$cwd" \
        --arg fp  "$file_path" \
        '{tool_name: "Write", session_id: $sid, cwd: $cwd, tool_input: {file_path: $fp}}'
}

# Write a fixture JSONL with a single user turn (non-meta) followed by an
# assistant message containing ExitPlanMode.
# Arguments: jsonl_path plan_text
_write_jsonl_with_plan() {
    local path="$1" plan_text="$2"
    mkdir -p "${path%/*}"
    jq -nc --arg plan "$plan_text" '
        {"type":"user","isMeta":false,"uuid":"u1","message":{"role":"user","content":"do the thing"}}
    ' > "$path"
    jq -nc --arg plan "$plan_text" '
        {
            "type": "assistant",
            "uuid": "a1",
            "message": {
                "role": "assistant",
                "content": [
                    {
                        "type": "tool_use",
                        "id": "tu1",
                        "name": "ExitPlanMode",
                        "input": {"plan": $plan}
                    }
                ]
            }
        }
    ' >> "$path"
}

# Write a fixture JSONL with ExitPlanMode in a PRIOR user turn (before a newer user message).
_write_jsonl_plan_prior_turn() {
    local path="$1" plan_text="$2"
    mkdir -p "${path%/*}"
    jq -nc --arg plan "$plan_text" '
        {"type":"user","isMeta":false,"uuid":"u0","message":{"role":"user","content":"plan first"}}
    ' > "$path"
    jq -nc --arg plan "$plan_text" '
        {
            "type": "assistant",
            "uuid": "a0",
            "message": {
                "role": "assistant",
                "content": [
                    {
                        "type": "tool_use",
                        "id": "tu0",
                        "name": "ExitPlanMode",
                        "input": {"plan": $plan}
                    }
                ]
            }
        }
    ' >> "$path"
    jq -nc '{"type":"user","isMeta":false,"uuid":"u1","message":{"role":"user","content":"now implement"}}' >> "$path"
}

# Write a fixture JSONL with NO ExitPlanMode at all.
_write_jsonl_no_plan() {
    local path="$1"
    mkdir -p "${path%/*}"
    jq -nc '{"type":"user","isMeta":false,"uuid":"u1","message":{"role":"user","content":"write stuff"}}' > "$path"
    jq -nc '{"type":"assistant","uuid":"a1","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}' >> "$path"
}

setup() {
    setup_temp_dirs

    # Create an isolated fake git repo for tests to use as a repo root.
    FAKE_REPO="${BATS_TEST_TMPDIR}/myrepo"
    mkdir -p "$FAKE_REPO"
    git -C "$FAKE_REPO" init -q
    git -C "$FAKE_REPO" config user.email "test@test.com"
    git -C "$FAKE_REPO" config user.name "Test"
    touch "$FAKE_REPO/README.md"
    git -C "$FAKE_REPO" add README.md
    git -C "$FAKE_REPO" commit -q -m "init"

    # Session ID used in tests
    SESSION_ID="test-session-$(date +%s)"

    # Construct the Claude projects dir under the fake HOME so the hook can find JSONL.
    # Encoding: replace every / in FAKE_REPO with -
    _encoded="${FAKE_REPO//\//-}"
    JSONL_DIR="${BORG_TEST_HOME}/.claude/projects/${_encoded}"
    JSONL_PATH="${JSONL_DIR}/${SESSION_ID}.jsonl"

    # Make the hook source lib from the fake HOME's installed copy.
    mkdir -p "${BORG_TEST_HOME}/.claude/lib"
    cp "$LIB" "${BORG_TEST_HOME}/.claude/lib/borg-hooks.sh"

    # The hook links through `borg start` (one link creator): put a borg on the PATH the hook searches first.
    mkdir -p "${BORG_TEST_HOME}/.local/bin"
    printf '#!/bin/sh\nexec zsh "%s" "$@"\n' "${BATS_TEST_DIRNAME}/../borg.zsh" > "${BORG_TEST_HOME}/.local/bin/borg"
    chmod +x "${BORG_TEST_HOME}/.local/bin/borg"

    # #538: a promotion writes a directive and links PROJECT_PLAN.md to it. PLAN_PRIMARY is the link (the file the
    # session and the planstate engine open); PLAN_LEGACY is the pre-#538 spot, still honoured as "a plan exists".
    PLAN_PRIMARY="${FAKE_REPO}/PROJECT_PLAN.md"
    PLAN_FALLBACK="${FAKE_REPO}/PROJECT_PLAN.md"
    PLAN_LEGACY="${FAKE_REPO}/docs/plans/PROJECT_PLAN.md"
}

# ── Helper to run the hook with controlled HOME ───────────────────────────────

_run_hook() {
    local input="$1"
    HOME="$BORG_TEST_HOME" \
    BORG_ORCHESTRATOR_ROOT="${BORG_TEST_HOME}/dev" \
        run bash "$HOOK" <<< "$input"
}

# ── Tests ─────────────────────────────────────────────────────────────────────

@test "plan_promote: project-mode + ExitPlanMode + no PROJECT_PLAN → writes file, exits 0" {
    _write_jsonl_with_plan "$JSONL_PATH" "# My Plan\n\nDo the thing."

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
    grep -q "My Plan" "$PLAN_PRIMARY"
}

@test "plan_promote: written file includes auto-promotion header comment" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nObjective: ship it."

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/app.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    grep -q "auto-promoted" "$PLAN_PRIMARY"
}

# PreToolUse stderr on exit 0 goes to the debug log only (Claude Code hooks reference, "Exit code 0"),
# so the promotion notice is a systemMessage JSON object on stdout. No permissionDecision: tool flow
# is untouched. A non-final `[[ ]]` does not fail a test on bash 3.2 (macOS), so assert via functions.
_has() { [[ "$1" == *"$2"* ]] || { echo "missing: $2"; return 1; }; }
_lacks() { [[ "$1" != *"$2"* ]] || { echo "unexpected: $2"; return 1; }; }

_run_hook_split() {
    HOOK_OUT=$(HOME="$BORG_TEST_HOME" BORG_ORCHESTRATOR_ROOT="${BORG_TEST_HOME}/dev" \
        bash "$HOOK" <<< "$1" 2>"${BATS_TEST_TMPDIR}/hook.err")
    HOOK_RC=$?
}

@test "plan_promote: promotion notice is systemMessage JSON on stdout, stderr empty, rc 0" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nGoal: done."

    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/app.py")"

    [ "$HOOK_RC" -eq 0 ]
    printf '%s' "$HOOK_OUT" | jq -e . >/dev/null
    [ "$(printf '%s' "$HOOK_OUT" | jq -r 'keys | join(",")')" = "systemMessage" ]
    _has "$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)" "auto-promoted in-session plan"
    [ ! -s "${BATS_TEST_TMPDIR}/hook.err" ]
}

@test "plan_promote: notice is plain text and makes no permission decision" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nGoal: done."

    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/app.py")"

    local esc
    esc=$'\033'
    _lacks "$HOOK_OUT" "$esc"
    _lacks "$HOOK_OUT" "permissionDecision"
    _lacks "$HOOK_OUT" "hookSpecificOutput"
    [ "$(printf '%s' "$HOOK_OUT" | jq -s length)" -eq 1 ]
}

@test "plan_promote: nothing promoted means empty stdout" {
    _write_jsonl_no_plan "$JSONL_PATH"

    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/app.py")"

    [ "$HOOK_RC" -eq 0 ]
    [ -z "$HOOK_OUT" ]
    [ ! -s "${BATS_TEST_TMPDIR}/hook.err" ]
}

@test "plan_promote: Write tool also triggers promotion" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nWrite version."

    input=$(_make_write_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/config.yaml")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: existing PROJECT_PLAN at docs/plans/ → no overwrite, exits 0" {
    _write_jsonl_with_plan "$JSONL_PATH" "# New Plan\n\nThis should not overwrite."
    mkdir -p "${FAKE_REPO}/docs/plans"
    printf '# Existing Plan\n' > "$PLAN_LEGACY"

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    grep -q "Existing Plan" "$PLAN_LEGACY"
    ! grep -q "New Plan" "$PLAN_LEGACY"
    [ ! -e "$PLAN_PRIMARY" ]
}

@test "plan_promote: existing PROJECT_PLAN at repo root → no write, exits 0" {
    _write_jsonl_with_plan "$JSONL_PATH" "# New Plan\n\nShould not write."
    printf '# Root Plan\n' > "$PLAN_FALLBACK"

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ ! -L "$PLAN_PRIMARY" ]
    [ ! -d "${FAKE_REPO}/docs/plans/directives" ]
}

@test "plan_promote: no ExitPlanMode in transcript → no write, exits 0" {
    _write_jsonl_no_plan "$JSONL_PATH"

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: orchestrator-mode → no write, exits 0" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Orchestrator Plan"

    input=$(_make_edit_input "$SESSION_ID" "${BORG_TEST_HOME}/dev" "${BORG_TEST_HOME}/dev/something.py")
    HOME="$BORG_TEST_HOME" \
    BORG_ORCHESTRATOR_ROOT="${BORG_TEST_HOME}/dev" \
        run bash "$HOOK" <<< "$input"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: edit target outside repo → no write, exits 0" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Outside Plan"

    OUTSIDE="${BATS_TEST_TMPDIR}/outside/file.py"
    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "$OUTSIDE")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: ExitPlanMode from prior user turn (new user msg follows) → no write" {
    _write_jsonl_plan_prior_turn "$JSONL_PATH" "# Old Plan"

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: missing JSONL file → no write, exits 0 (never blocks)" {
    input=$(_make_edit_input "nonexistent-session" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: empty session_id in input → exits 0 cleanly" {
    input='{"tool_name":"Edit","session_id":"","cwd":"'"$FAKE_REPO"'","tool_input":{"file_path":"'"${FAKE_REPO}/src/x.py"'"}}'
    _run_hook "$input"

    [ "$status" -eq 0 ]
}

@test "plan_promote: edit targeting .claude global config → no write, exits 0" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Should not write for .claude edit"

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${BORG_TEST_HOME}/.claude/settings.json")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

# A skill under ~/.claude is a symlink into a repository (a plugin source tree). Its PHYSICAL path is a repository
# path, so the skip must test the path as the caller named it, before the physical resolution.
_link_skill_into_repo() {
    mkdir -p "${FAKE_REPO}/skills/foo" "${BORG_TEST_HOME}/.claude/skills"
    touch "${FAKE_REPO}/skills/foo/SKILL.md"
    ln -s "${FAKE_REPO}/skills/foo" "${BORG_TEST_HOME}/.claude/skills/foo"
}

@test "plan_promote: a ~/.claude skill symlinked into the repository is skipped, not promoted" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Must not promote for a symlinked skill"
    _link_skill_into_repo

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${BORG_TEST_HOME}/.claude/skills/foo/SKILL.md")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ ! -e "$PLAN_PRIMARY" ]
    [ ! -d "${FAKE_REPO}/docs/plans/directives" ]
}

@test "plan_promote: a symlinked HOME skips, whichever spelling of HOME the path uses" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Must not promote under a symlinked HOME"
    _link_skill_into_repo
    local home_link="${BATS_TEST_TMPDIR}/homelink" home_phys target
    ln -s "$BORG_TEST_HOME" "$home_link"
    home_phys=$(cd -P "$BORG_TEST_HOME" && pwd -P)

    for target in "${home_link}/.claude/skills/foo/SKILL.md" "${home_phys}/.claude/skills/foo/SKILL.md"; do
        input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "$target")
        HOME="$home_link" BORG_ORCHESTRATOR_ROOT="${BORG_TEST_HOME}/dev" run bash "$HOOK" <<< "$input"
        [ "$status" -eq 0 ]
        [ ! -e "$PLAN_PRIMARY" ] || { echo "promoted for ${target}"; false; }
    done
}

@test "plan_promote: an ordinary repository skill file still promotes" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nA repository file is not global config."
    mkdir -p "${FAKE_REPO}/skills/foo"
    touch "${FAKE_REPO}/skills/foo/SKILL.md"

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/skills/foo/SKILL.md")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: docs/plans/ directory created if missing" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nCreate the dir."
    [ ! -d "${FAKE_REPO}/docs/plans" ]

    input=$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")
    _run_hook "$input"

    [ "$status" -eq 0 ]
    [ -d "${FAKE_REPO}/docs/plans" ]
    [ -f "$PLAN_PRIMARY" ]
}

# ── Cortex Code CLI names its tools in lowercase (edit, write, read, bash ...) ──────────────────────
# docs/plans/directives/2026-10-15-borg-in-cortex.md AC2: a lowercase edit/write behaves like Edit/Write.

# Same shape as _make_edit_input, with an arbitrary tool_name.
_make_tool_input() {
    local tool="$1" session_id="$2" cwd="$3" file_path="$4"
    jq -nc \
        --arg tool "$tool" \
        --arg sid "$session_id" \
        --arg cwd "$cwd" \
        --arg fp  "$file_path" \
        '{tool_name: $tool, session_id: $sid, cwd: $cwd, tool_input: {file_path: $fp}}'
}

@test "plan_promote: Cortex lowercase edit triggers promotion like Edit" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nLowercase edit."

    _run_hook "$(_make_tool_input edit "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
    grep -q "Lowercase edit" "$PLAN_PRIMARY"
}

@test "plan_promote: Cortex lowercase write triggers promotion like Write" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nLowercase write."

    _run_hook "$(_make_tool_input write "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/config.yaml")"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: lowercase edit notice is the same systemMessage JSON as Edit" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nGoal: done."

    _run_hook_split "$(_make_tool_input edit "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/app.py")"

    [ "$HOOK_RC" -eq 0 ]
    [ "$(printf '%s' "$HOOK_OUT" | jq -r 'keys | join(",")')" = "systemMessage" ]
    _has "$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)" "auto-promoted in-session plan"
    [ ! -s "${BATS_TEST_TMPDIR}/hook.err" ]
}

@test "plan_promote: lowercase edit still respects the gates (existing plan, outside repo)" {
    _write_jsonl_with_plan "$JSONL_PATH" "# New Plan\n\nShould not overwrite."
    mkdir -p "${FAKE_REPO}/docs/plans"
    printf '# Existing Plan\n' > "$PLAN_PRIMARY"

    _run_hook "$(_make_tool_input edit "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
    [ "$status" -eq 0 ]
    grep -q "Existing Plan" "$PLAN_PRIMARY"
    ! grep -q "New Plan" "$PLAN_PRIMARY"

    rm -f "$PLAN_PRIMARY"
    _run_hook "$(_make_tool_input edit "$SESSION_ID" "$FAKE_REPO" "${BATS_TEST_TMPDIR}/outside/file.py")"
    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote: other Cortex tools (read, bash, grep, task) never promote" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nNot for reads."

    local tool
    for tool in read bash grep glob task skill; do
        _run_hook "$(_make_tool_input "$tool" "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
        [ "$status" -eq 0 ]
        [ ! -f "$PLAN_PRIMARY" ] || { echo "promoted on tool $tool"; return 1; }
    done
}

@test "plan_promote: a Claude Code name in the wrong case is not a tool (Read, Bash stay ignored)" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan\n\nNot for reads."

    local tool
    for tool in Read Bash MultiEdit; do
        _run_hook "$(_make_tool_input "$tool" "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
        [ "$status" -eq 0 ]
        [ ! -f "$PLAN_PRIMARY" ] || { echo "promoted on tool $tool"; return 1; }
    done
}

# ── Cortex Code CLI plan mode: PostToolUse ExitPlanMode carries the plan in tool_input.plan ─────────
# docs/plans/directives/2026-10-22-borg-plan-in-cortex-plan-mode.md AC1. Payloads are synthetic: the shapes were
# recorded from Cortex 1.2.14 and 1.2.18 on 2026-10-22, the values (cwd, session id, task id) are invented.

CORTEX_SID="00000000-0000-4000-8000-000000000001"
CORTEX_PLAN=$'# Project Plan: widgets discount\n\n- Plan-slug: `2026-10-22-widgets-discount`\n\n## Objective\nAdd a discount.\n\n## Acceptance Criteria\n1. It works. Verify: pytest\n\n## Scope Boundaries\nNOT building: coupons.'

# Build a Cortex PostToolUse ExitPlanMode payload. Arguments: cwd plan_text response_text
_cortex_exit_payload() {
    jq -nc --arg sid "$CORTEX_SID" --arg cwd "$1" --arg plan "$2" --arg resp "$3" '
        {session_id: $sid, transcript_path: "/work/.cortex/conversations/x.json", cwd: $cwd,
         permission_mode: "default", hook_event_name: "PostToolUse", tool_name: "ExitPlanMode",
         tool_input: {plan: $plan}, tool_use_id: "toolu_synthetic01",
         tool_response: {name: "exit_plan_mode", tool_use_id: "toolu_synthetic01",
                         content: [{type: "text", text: $resp}], status: "success"}}'
}

# The response text Cortex returns once the user accepted. Argument: the path named after "Plan saved to"
_cortex_accepted() {
    printf 'Plan mode has ended. You are no longer in read-only mode. User confirmed plan. You MUST now proceed with implementation.\n\nPlan saved to `%s`.\nThe confirmed plan is available in this conversation history.' "$1"
}

@test "plan_promote cortex: an accepted ExitPlanMode writes docs/plans/PROJECT_PLAN.md with the header" {
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan_2026-10-22_0900.md")")"

    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ -f "$PLAN_PRIMARY" ]
    grep -q "auto-promoted" "$PLAN_PRIMARY"
    grep -q "2026-10-22-widgets-discount" "$PLAN_PRIMARY"
}

@test "plan_promote cortex: the lowercase exit_plan_mode tool name is accepted too" {
    _cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan_2026-10-22_0900.md")" \
        | jq -c '.tool_name = "exit_plan_mode"' > "${BATS_TEST_TMPDIR}/in.json"
    _run_hook "$(cat "${BATS_TEST_TMPDIR}/in.json")"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
}

@test "plan_promote cortex: a rejected or keep-planning exit writes nothing" {
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "User rejected the plan. Keep planning and revise it.")"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote cortex: an existing PROJECT_PLAN.md at either location is never overwritten" {
    mkdir -p "${FAKE_REPO}/docs/plans"
    printf '# Existing Plan\n' > "$PLAN_LEGACY"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan_a.md")")"
    [ "$status" -eq 0 ]
    [ "$(cat "$PLAN_LEGACY")" = "# Existing Plan" ]
    [ ! -e "$PLAN_PRIMARY" ]

    rm -f "$PLAN_LEGACY"
    printf '# Root Plan\n' > "$PLAN_FALLBACK"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan_a.md")")"
    [ "$status" -eq 0 ]
    [ "$(cat "$PLAN_FALLBACK")" = "# Root Plan" ]
    [ ! -d "${FAKE_REPO}/docs/plans/directives" ]
}

@test "plan_promote cortex: the Queen session and a non-git directory write nothing" {
    mkdir -p "${BORG_TEST_HOME}/dev" "${BATS_TEST_TMPDIR}/not-a-repo"
    _run_hook "$(_cortex_exit_payload "${BORG_TEST_HOME}/dev" "$CORTEX_PLAN" "$(_cortex_accepted "/x/plan_a.md")")"
    [ "$status" -eq 0 ]
    [ ! -e "${BORG_TEST_HOME}/dev/docs/plans/PROJECT_PLAN.md" ]

    _run_hook "$(_cortex_exit_payload "${BATS_TEST_TMPDIR}/not-a-repo" "$CORTEX_PLAN" "$(_cortex_accepted "/x/plan_a.md")")"
    [ "$status" -eq 0 ]
    [ ! -e "${BATS_TEST_TMPDIR}/not-a-repo/docs/plans/PROJECT_PLAN.md" ]
}

@test "plan_promote cortex: an empty plan writes nothing" {
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan_a.md")")"

    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
}

@test "plan_promote cortex: a team plan-<task-id>.md named in the response is overwritten with the plan" {
    mkdir -p "${FAKE_REPO}/.cortex/plans"
    printf 'native Cortex plan\n' > "${FAKE_REPO}/.cortex/plans/plan-task42.md"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan-task42.md")")"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
    grep -q "2026-10-22-widgets-discount" "${FAKE_REPO}/.cortex/plans/plan-task42.md"
    ! grep -q "native Cortex plan" "${FAKE_REPO}/.cortex/plans/plan-task42.md"
}

@test "plan_promote cortex: an existing declared directive is kept, the plan is written beside it and linked" {
    mkdir -p "${FAKE_REPO}/.cortex/plans" "${FAKE_REPO}/docs/plans/directives"
    printf 'native Cortex plan\n' > "${FAKE_REPO}/.cortex/plans/plan-task42.md"
    printf 'agent wrote this\n' > "${FAKE_REPO}/docs/plans/directives/2026-10-22-widgets-discount.md"
    local resp
    resp="$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan-task42.md")"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$resp")"

    [ "$status" -eq 0 ]
    [[ "$(readlink "$PLAN_PRIMARY")" =~ ^docs/plans/directives/2026-10-22-widgets-discount-[0-9]{6}\.md$ ]]
    [ "$(cat "${FAKE_REPO}/docs/plans/directives/2026-10-22-widgets-discount.md")" = "agent wrote this" ]
    grep -q "Add a discount" "${FAKE_REPO}/$(readlink "$PLAN_PRIMARY")"
    grep -q "2026-10-22-widgets-discount" "${FAKE_REPO}/.cortex/plans/plan-task42.md"
    ! grep -q "native Cortex plan" "${FAKE_REPO}/.cortex/plans/plan-task42.md"
}

@test "plan_promote cortex: a failing borg start leaves the directive, still syncs the team plan, rc 0" {
    mkdir -p "${FAKE_REPO}/.cortex/plans"
    printf 'native Cortex plan\n' > "${FAKE_REPO}/.cortex/plans/plan-task42.md"
    printf '#!/bin/sh\nexit 1\n' > "${BORG_TEST_HOME}/.local/bin/borg"
    local resp
    resp="$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan-task42.md")"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$resp")"

    [ "$status" -eq 0 ]
    [ -f "${FAKE_REPO}/docs/plans/directives/2026-10-22-widgets-discount.md" ]
    [ ! -e "$PLAN_PRIMARY" ]
    grep -q "2026-10-22-widgets-discount" "${FAKE_REPO}/.cortex/plans/plan-task42.md"
    ! grep -q "native Cortex plan" "${FAKE_REPO}/.cortex/plans/plan-task42.md"
}

@test "plan_promote cortex: the underscore plan_<timestamp>.md Cortex writes itself is never touched" {
    mkdir -p "${FAKE_REPO}/.cortex/plans"
    printf 'native Cortex plan\n' > "${FAKE_REPO}/.cortex/plans/plan_2026-10-22_0900.md"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan_2026-10-22_0900.md")")"

    [ "$status" -eq 0 ]
    [ -f "$PLAN_PRIMARY" ]
    [ "$(cat "${FAKE_REPO}/.cortex/plans/plan_2026-10-22_0900.md")" = "native Cortex plan" ]
}

@test "plan_promote cortex: a plan-*.md outside <repo>/.cortex/plans, or with .., is never written" {
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere" "${FAKE_REPO}/.cortex/plans"
    printf 'keep\n' > "${BATS_TEST_TMPDIR}/elsewhere/plan-task9.md"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "${BATS_TEST_TMPDIR}/elsewhere/plan-task9.md")")"
    [ "$status" -eq 0 ]
    [ "$(cat "${BATS_TEST_TMPDIR}/elsewhere/plan-task9.md")" = "keep" ]

    rm -f "$PLAN_PRIMARY"
    printf 'keep\n' > "${BATS_TEST_TMPDIR}/elsewhere/plan-task8.md"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "${FAKE_REPO}/.cortex/plans/../../elsewhere/plan-task8.md")")"
    [ "$status" -eq 0 ]
    [ "$(cat "${BATS_TEST_TMPDIR}/elsewhere/plan-task8.md")" = "keep" ]
}

@test "plan_promote cortex: no team plan file is written when PROJECT_PLAN.md already exists" {
    mkdir -p "${FAKE_REPO}/.cortex/plans" "${FAKE_REPO}/docs/plans"
    printf '# Existing Plan\n' > "$PLAN_LEGACY"
    printf 'native Cortex plan\n' > "${FAKE_REPO}/.cortex/plans/plan-task42.md"
    _run_hook "$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan-task42.md")")"

    [ "$status" -eq 0 ]
    [ "$(cat "${FAKE_REPO}/.cortex/plans/plan-task42.md")" = "native Cortex plan" ]
}

@test "plan_promote cortex: other PostToolUse tools and the PreToolUse ExitPlanMode event write nothing" {
    local payload
    payload=$(_cortex_exit_payload "$FAKE_REPO" "$CORTEX_PLAN" "$(_cortex_accepted "$FAKE_REPO/.cortex/plans/plan_a.md")")
    _run_hook "$(printf '%s' "$payload" | jq -c '.tool_name = "Write" | .tool_input = {file_path: "x.py", content: "y"}')"
    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]

    _run_hook "$(printf '%s' "$payload" | jq -c '.hook_event_name = "PreToolUse" | del(.tool_response)')"
    [ "$status" -eq 0 ]
    [ ! -f "$PLAN_PRIMARY" ]
    [ -z "$output" ]
}

# ── #538: the plan is a link to a directive, never a tracked file ─────────────

@test "plan_promote: writes the directive and a relative, excluded PROJECT_PLAN.md link" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# My Plan\n\n- Plan-slug: `2026-11-25-widgets`'


    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ -L "$PLAN_PRIMARY" ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-25-widgets.md" ]
    grep -q "My Plan" "${FAKE_REPO}/docs/plans/directives/2026-11-25-widgets.md"
    [ ! -e "$PLAN_LEGACY" ]
    git -C "$FAKE_REPO" check-ignore -q PROJECT_PLAN.md
    [ "$(grep -cxF /PROJECT_PLAN.md "${FAKE_REPO}/.git/info/exclude")" -eq 1 ]
}

@test "plan_promote: a plan with no Plan-slug gets a dated fallback directive name" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plain Plan\n\nNo slug here."

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [[ "$(readlink "$PLAN_PRIMARY")" =~ ^docs/plans/directives/[0-9]{4}-[0-9]{2}-[0-9]{2}-session-plan\.md$ ]]
}

@test "plan_promote: a dangling PROJECT_PLAN.md link is no plan: it is replaced by the promotion" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# New Plan\n\n- Plan-slug: `2026-11-25-fresh`'
    ln -s docs/plans/directives/gone.md "$PLAN_PRIMARY"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-25-fresh.md" ]
    [ -e "$PLAN_PRIMARY" ]
}

@test "plan_promote: a live link into docs/plans/assimilated/ is a finished plan: Gate 4 lets the promotion through" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Next Plan\n\n- Plan-slug: `2026-11-25-next`'
    mkdir -p "${FAKE_REPO}/docs/plans/assimilated"
    printf '# done\n' > "${FAKE_REPO}/docs/plans/assimilated/2026-11-01-done.md"
    ln -s docs/plans/assimilated/2026-11-01-done.md "$PLAN_PRIMARY"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-25-next.md" ]
}

@test "plan_promote: a linked worktree whose branch has the directive has the plan, one without does not" {
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '# in flight\n' > "${FAKE_REPO}/docs/plans/directives/2026-11-01-thing.md"
    git -C "$FAKE_REPO" add -A
    git -C "$FAKE_REPO" commit -q -m directive
    ln -s docs/plans/directives/2026-11-01-thing.md "$PLAN_PRIMARY"
    local name wt
    for name in with without; do
        wt="${BATS_TEST_TMPDIR}/${name}"
        git -C "$FAKE_REPO" worktree add -q -b "$name" "$wt" "$([ "$name" = with ] && echo HEAD || echo HEAD~1)"
        mkdir -p "${BORG_TEST_HOME}/.claude/projects/${wt//\//-}"
        _write_jsonl_with_plan "${BORG_TEST_HOME}/.claude/projects/${wt//\//-}/${SESSION_ID}.jsonl" \
            $'# Fresh\n\n- Plan-slug: `2026-11-25-fresh`'
        _run_hook "$(_make_edit_input "$SESSION_ID" "$wt" "${wt}/src/main.py")"
        [ "$status" -eq 0 ]
    done
    [ ! -e "${BATS_TEST_TMPDIR}/with/PROJECT_PLAN.md" ]
    [ -L "${BATS_TEST_TMPDIR}/without/PROJECT_PLAN.md" ]
}

@test "plan_promote: a Write to a docs/plans/directives file is the creator, so the hook does nothing" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: `2026-11-25-widgets`'
    [ ! -e "$PLAN_PRIMARY" ]

    local target="${FAKE_REPO}/docs/plans/directives/2026-11-25-widgets.md"
    _run_hook "$(_make_write_input "$SESSION_ID" "$FAKE_REPO" "$target")"

    [ "$status" -eq 0 ]
    [ ! -e "${FAKE_REPO}/docs/plans/directives/2026-11-25-widgets.md" ]
    [ ! -L "$PLAN_PRIMARY" ]
    [ -z "$output" ]
}

@test "plan_promote: a declared slug names the directive exactly, no date prefix added" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets'

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/widgets.md" ]
    [ -f "${FAKE_REPO}/docs/plans/directives/widgets.md" ]
}

@test "plan_promote: an unsafe declared slug falls back to the dated name" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: ../../escape'

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [[ "$(readlink "$PLAN_PRIMARY")" =~ ^docs/plans/directives/[0-9]{4}-[0-9]{2}-[0-9]{2}-session-plan\.md$ ]]
    [ ! -e "${FAKE_REPO}/escape.md" ]
}

@test "plan_promote: a declared slug naming a DIFFERENT existing directive keeps it and writes the approved plan" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: `2026-11-25-widgets`\n\nAPPROVED TEXT'
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf 'older plan\n' > "${FAKE_REPO}/docs/plans/directives/2026-11-25-widgets.md"

    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$HOOK_RC" -eq 0 ]
    [ "$(cat "${FAKE_REPO}/docs/plans/directives/2026-11-25-widgets.md")" = "older plan" ]
    local linked
    linked="$(readlink "$PLAN_PRIMARY")"
    [[ "$linked" =~ ^docs/plans/directives/2026-11-25-widgets-[0-9]{6}\.md$ ]]
    grep -q "APPROVED TEXT" "${FAKE_REPO}/${linked}"
    git -C "$FAKE_REPO" check-ignore -q PROJECT_PLAN.md
    local msg
    msg="$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)"
    _has "$msg" "$linked"
    _has "$msg" "2026-11-25-widgets.md already exists"
}

@test "plan_promote: a declared slug whose directive already holds the approved plan is linked as it stands" {
    local plan=$'# Plan\n\n- Plan-slug: `2026-11-25-widgets`\n\nAPPROVED TEXT'
    _write_jsonl_with_plan "$JSONL_PATH" "$plan"
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '%s\n' "$plan" > "${FAKE_REPO}/docs/plans/directives/2026-11-25-widgets.md"

    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$HOOK_RC" -eq 0 ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 1 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-25-widgets.md" ]
    _has "$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)" "already holds the approved plan"
}

@test "plan_promote: a link that fails after the directive is written says so and names borg start, rc 0" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets'
    printf '#!/bin/sh\nexit 1\n' > "${BORG_TEST_HOME}/.local/bin/borg"

    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$HOOK_RC" -eq 0 ]
    [ -f "${FAKE_REPO}/docs/plans/directives/widgets.md" ]
    [ ! -e "$PLAN_PRIMARY" ]
    local msg
    msg="$(printf '%s' "$HOOK_OUT" | jq -r .systemMessage)"
    _has "$msg" "docs/plans/directives/widgets.md"
    _has "$msg" "not linked"
    _has "$msg" "borg start widgets"
}

@test "plan_promote: an Edit to an EXISTING directive file does not skip promotion" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets'
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf 'other\n' > "${FAKE_REPO}/docs/plans/directives/other.md"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/docs/plans/directives/other.md")"

    [ "$status" -eq 0 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/widgets.md" ]
}

@test "plan_promote: without borg on PATH the directive is written, nothing is linked, rc 0" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets'
    rm "${BORG_TEST_HOME}/.local/bin/borg"
    local jq_dir="${BATS_TEST_TMPDIR}/jqbin"
    mkdir -p "$jq_dir"
    ln -s "$(command -v jq)" "$jq_dir/jq"
    ln -s "$(command -v python3)" "$jq_dir/python3"
    ln -s "$(command -v git)" "$jq_dir/git"

    local input
    input="$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
    mkdir -p "${BATS_TEST_TMPDIR}/emptybin"
    HOME="$BORG_TEST_HOME" BORG_ORCHESTRATOR_ROOT="${BORG_TEST_HOME}/dev" PATH="$jq_dir:/usr/bin:/bin" \
        BORG_PLAN_PROMOTE_PATH="${BATS_TEST_TMPDIR}/emptybin" run /bin/bash "$HOOK" <<< "$input"

    [ "$status" -eq 0 ]
    [ -f "${FAKE_REPO}/docs/plans/directives/widgets.md" ]
    [ ! -L "$PLAN_PRIMARY" ]
}

@test "plan_promote: BORG_PLAN_PROMOTE_PATH stands in for the prepended dirs, so a borg there is the one used" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets'
    rm "${BORG_TEST_HOME}/.local/bin/borg"
    mkdir -p "${BATS_TEST_TMPDIR}/fakeprepend"
    printf '#!/bin/sh\necho "$@" > "%s/borg-called"\n' "$BATS_TEST_TMPDIR" > "${BATS_TEST_TMPDIR}/fakeprepend/borg"
    chmod +x "${BATS_TEST_TMPDIR}/fakeprepend/borg"

    local input
    input="$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
    HOME="$BORG_TEST_HOME" BORG_ORCHESTRATOR_ROOT="${BORG_TEST_HOME}/dev" \
        BORG_PLAN_PROMOTE_PATH="${BATS_TEST_TMPDIR}/fakeprepend" run bash "$HOOK" <<< "$input"

    [ "$status" -eq 0 ]
    [ "$(cat "${BATS_TEST_TMPDIR}/borg-called")" = "start widgets" ]
}

# A relative file_path (Cortex, or Claude's Edit in some cases) is relative to the payload cwd.
@test "plan_promote: a relative or ./ directive path is still the creator (Claude and Cortex shapes)" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: `2026-11-25-widgets`'

    local tool rel
    for tool in Write Edit write edit; do
        for rel in docs/plans/directives/2026-11-25-widgets.md ./docs/plans/directives/2026-11-25-widgets.md \
            src/../docs/plans/directives/2026-11-25-widgets.md; do
            _run_hook "$(_make_tool_input "$tool" "$SESSION_ID" "$FAKE_REPO" "$rel")"
            [ "$status" -eq 0 ]
            [ ! -e "${FAKE_REPO}/docs/plans/directives" ] || { echo "promoted on $tool $rel"; return 1; }
            [ ! -L "$PLAN_PRIMARY" ] || { echo "linked on $tool $rel"; return 1; }
        done
    done
}

@test "plan_promote: a relative path to an ordinary file inside the repo still promotes" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets'

    _run_hook "$(_make_tool_input write "$SESSION_ID" "$FAKE_REPO" "src/main.py")"

    [ "$status" -eq 0 ]
    [ -L "$PLAN_PRIMARY" ]
}

@test "plan_promote: a relative path that leaves the repo does not promote" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets'

    _run_hook "$(_make_tool_input write "$SESSION_ID" "$FAKE_REPO" "../outside/file.py")"

    [ "$status" -eq 0 ]
    [ ! -e "$PLAN_PRIMARY" ]
}

@test "plan_promote: a declared slug ending in .md names x.md, not x.md.md, and links it" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: 2026-11-29-foo.md'

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ -f "${FAKE_REPO}/docs/plans/directives/2026-11-29-foo.md" ]
    [ ! -e "${FAKE_REPO}/docs/plans/directives/2026-11-29-foo.md.md" ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-29-foo.md" ]
}

@test "plan_promote: an undeclared plan promoted twice while the link fails leaves ONE directive" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plain Plan\n\nNo slug here."
    printf '#!/bin/sh\nexit 1\n' > "${BORG_TEST_HOME}/.local/bin/borg"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
    [ "$status" -eq 0 ]
    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/other.py")"
    [ "$status" -eq 0 ]

    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 1 ]
}

@test "plan_promote: a different undeclared plan the same day still gets its own file" {
    printf '#!/bin/sh\nexit 1\n' > "${BORG_TEST_HOME}/.local/bin/borg"
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan A\n\nFirst."
    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
    [ "$status" -eq 0 ]
    _write_jsonl_with_plan "$JSONL_PATH" "# Plan B\n\nSecond."
    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"
    [ "$status" -eq 0 ]

    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 2 ]
}

@test "plan_promote: the hook keeps no link or exclude code of its own, it calls borg start" {
    run grep -nE 'ln -s|info/exclude|PROJECT_PLAN.md"? *>>' "$HOOK"
    [[ "$output" != *"ln -s"* ]] || false
    grep -q 'borg start' "$HOOK"
}

@test "plan_promote: a session that Writes then Edits the approved plan's own directive gets no copy" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets\n\nAPPROVED TEXT'
    local target="${FAKE_REPO}/docs/plans/directives/widgets.md"

    _run_hook "$(_make_write_input "$SESSION_ID" "$FAKE_REPO" "$target")"
    [ "$status" -eq 0 ]
    [ ! -e "${FAKE_REPO}/docs/plans/directives" ]

    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '# Plan\n\n- Plan-slug: widgets\n\nAPPROVED TEXT, then edited by the skill\n' > "$target"
    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "$target")"

    [ "$HOOK_RC" -eq 0 ]
    [ -z "$HOOK_OUT" ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 1 ]
    [ ! -L "$PLAN_PRIMARY" ]
}

@test "plan_promote: a directive that holds the approved text is the plan's own even with no declared slug" {
    _write_jsonl_with_plan "$JSONL_PATH" "# Plain Plan\n\nNo slug here."
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    local target="${FAKE_REPO}/docs/plans/directives/mine.md"
    printf '%s\n' "# Plain Plan\n\nNo slug here." > "$target"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "$target")"

    [ "$status" -eq 0 ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 1 ]
    [ ! -L "$PLAN_PRIMARY" ]
}

@test "plan_promote: an Edit to ANOTHER directive that declares a different slug still promotes the plan" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets\n\nAPPROVED TEXT'
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '# Other\n\n- Plan-slug: gadgets\n' > "${FAKE_REPO}/docs/plans/directives/gadgets.md"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/docs/plans/directives/gadgets.md")"

    [ "$status" -eq 0 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/widgets.md" ]
}

@test "plan_promote: three Edits after a failed link on a taken declared slug leave ONE variant" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: widgets\n\nAPPROVED TEXT'
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf 'older plan\n' > "${FAKE_REPO}/docs/plans/directives/widgets.md"
    printf '#!/bin/sh\nexit 1\n' > "${BORG_TEST_HOME}/.local/bin/borg"

    local f
    for f in a b c; do
        _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/${f}.py")"
        [ "$status" -eq 0 ]
    done

    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 2 ]
    [ "$(cat "${FAKE_REPO}/docs/plans/directives/widgets.md")" = "older plan" ]
}

@test "plan_promote: a Write then Edit of the directive gets no copy when the approved plan declares no slug" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Gadget Rework\n\nNo slug declared here.'
    local target="${FAKE_REPO}/docs/plans/directives/2026-11-30-foo.md"

    _run_hook "$(_make_write_input "$SESSION_ID" "$FAKE_REPO" "$target")"
    [ "$status" -eq 0 ]
    [ ! -e "${FAKE_REPO}/docs/plans/directives" ]

    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '# Gadget Rework\n\n- Plan-slug: `2026-11-30-foo`\n\nTemplate text, not the approved text\n' > "$target"
    _run_hook_split "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "$target")"

    [ "$HOOK_RC" -eq 0 ]
    [ -z "$HOOK_OUT" ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 1 ]
    [ ! -L "$PLAN_PRIMARY" ]
}

@test "plan_promote: an Edit to an unrelated existing directive still promotes a slug-less plan" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Gadget Rework\n\nNo slug declared here.'
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '# Something Else\n\nOlder work.\n' > "${FAKE_REPO}/docs/plans/directives/2026-11-01-older.md"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/docs/plans/directives/2026-11-01-older.md")"

    [ "$status" -eq 0 ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 2 ]
    [ -L "$PLAN_PRIMARY" ]
}

@test "plan_promote: a directive whose name only starts with the declared slug is not reused for it" {
    local text=$'# Plan\n\n- Plan-slug: 2026-11-30-auth\n\nAPPROVED TEXT'
    _write_jsonl_with_plan "$JSONL_PATH" "$text"
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '%s\n' "$text" > "${FAKE_REPO}/docs/plans/directives/2026-11-30-auth-rework.md"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-30-auth.md" ]
}

@test "plan_promote: a -HHMMSS variant of the declared slug, with collision x suffixes, is still reused" {
    local text=$'# Plan\n\n- Plan-slug: 2026-11-30-auth\n\nAPPROVED TEXT'
    _write_jsonl_with_plan "$JSONL_PATH" "$text"
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf 'older plan\n' > "${FAKE_REPO}/docs/plans/directives/2026-11-30-auth.md"
    printf '%s\n' "$text" > "${FAKE_REPO}/docs/plans/directives/2026-11-30-auth-123456x.md"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 2 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-30-auth-123456x.md" ]
}

@test "plan_promote: a plan that declares a slug is not skipped for an older directive with the same title" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\n- Plan-slug: 2026-11-30-auth\n\nAPPROVED TEXT'
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '# Plan\n\nOlder work.\n' > "${FAKE_REPO}/docs/plans/directives/2026-10-01-other.md"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/docs/plans/directives/2026-10-01-other.md")"

    [ "$status" -eq 0 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-30-auth.md" ]
}

@test "plan_promote: Write, Edit the directive, then Edit another file leaves ONE directive, linked" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\nNo slug declared here.'
    local target="${FAKE_REPO}/docs/plans/directives/2026-11-30-foo.md"

    _run_hook "$(_make_write_input "$SESSION_ID" "$FAKE_REPO" "$target")"
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    printf '# Plan\n\n- Plan-slug: `2026-11-30-foo`\n\nTemplate text\n' > "$target"
    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "$target")"
    [ ! -L "$PLAN_PRIMARY" ]

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "${FAKE_REPO}/src/main.py")"

    [ "$status" -eq 0 ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 1 ]
    [ "$(readlink "$PLAN_PRIMARY")" = "docs/plans/directives/2026-11-30-foo.md" ]
}

@test "plan_promote: an unrelated older directive with the same generic title is never reused or skipped" {
    _write_jsonl_with_plan "$JSONL_PATH" $'# Plan\n\nNo slug declared here.'
    mkdir -p "${FAKE_REPO}/docs/plans/directives"
    local older="${FAKE_REPO}/docs/plans/directives/2026-10-01-other.md"
    printf '# Plan\n\nOlder work.\n' > "$older"

    _run_hook "$(_make_edit_input "$SESSION_ID" "$FAKE_REPO" "$older")"

    [ "$status" -eq 0 ]
    [ "$(ls "${FAKE_REPO}/docs/plans/directives" | wc -l)" -eq 2 ]
    [[ "$(readlink "$PLAN_PRIMARY")" == *session-plan.md ]]
    [ "$(cat "$older")" = $'# Plan\n\nOlder work.' ]
}
