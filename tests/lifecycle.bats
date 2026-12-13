#!/usr/bin/env bats
# Integration tests for the full session context lifecycle:
#   borg-link-down.sh → context injection (including latest checkpoint) → borg-link-up.sh
#   → registry update + nudge if no recent checkpoint

load test_helper/setup

BORG_START="${BATS_TEST_DIRNAME}/../hooks/borg-link-down.sh"
BORG_STOP="${BATS_TEST_DIRNAME}/../hooks/borg-link-up.sh"

_start_input() {
    local cwd="${1:-$TEST_CWD}"
    printf '{"session_id":"sess-abc","cwd":"%s"}' "$cwd"
}

_stop_input() {
    local cwd="${1:-$TEST_CWD}"
    local transcript="${2:-$FAKE_TRANSCRIPT}"
    printf '{"session_id":"sess-abc","cwd":"%s","transcript_path":"%s"}' "$cwd" "$transcript"
}

setup() {
    setup_temp_dirs

    # Repository directory (real dir for git checks)
    export TEST_CWD="${BATS_TEST_TMPDIR}/myrepo"
    mkdir -p "$TEST_CWD"

    # Mock bin dir
    export MOCK_BIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "$MOCK_BIN"
    export PATH="$MOCK_BIN:$PATH"

    # Fake transcript with one user message and one assistant message
    FAKE_TRANSCRIPT="${BATS_TEST_TMPDIR}/transcript.jsonl"
    printf '{"message":{"role":"user","content":"Fix the login bug"}}\n' > "$FAKE_TRANSCRIPT"
    printf '{"message":{"role":"assistant","content":"I fixed it. Run the tests next."}}\n' >> "$FAKE_TRANSCRIPT"

    # Seed registry with the real test CWD path so hooks can resolve state.json
    mkdir -p "$BORG_DIR"
    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{"myrepo":{"path":"${TEST_CWD}","status":"idle","source":"cli"}}}
EOF

    # Mock claude: generate a fake debrief
    cat > "$MOCK_BIN/claude" <<'EOF'
#!/usr/bin/env bash
cat <<'DEBRIEF'
## Objective
Fix the login bug by correcting the JWT validation logic.

## Outcome
- Modified auth/jwt.py: fixed token expiry check
- All tests passing

## Next Steps
1. Deploy to staging and verify with QA.
DEBRIEF
EOF
    chmod +x "$MOCK_BIN/claude"
}

# ─── start hook registry update ───────────────────────────────────────────────

@test "start hook sets repository status to active" {
    bash "$BORG_START" <<< "$(_start_input)" >/dev/null

    status=$(jq -r '.status' "$(state_path_of "$TEST_CWD" "")")
    [ "$status" = "active" ]
}

@test "start hook records session_id in state.json" {
    bash "$BORG_START" <<< "$(_start_input)" >/dev/null

    sid=$(jq -r '.claude_session_id' "$(state_path_of "$TEST_CWD" "")")
    [ "$sid" = "sess-abc" ]
}

@test "start hook exits 0 for unknown repository (not in registry)" {
    unknown_cwd="${BATS_TEST_TMPDIR}/unknown-repository"
    mkdir -p "$unknown_cwd"
    run bash "$BORG_START" <<< "$(_start_input "$unknown_cwd")"
    [ "$status" -eq 0 ]
}

# ─── start hook context injection ─────────────────────────────────────────────

@test "start hook emits additionalContext JSON" {
    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    echo "$output" | jq -e '.hookSpecificOutput.additionalContext' >/dev/null
}

@test "start hook injects the agent-routing card (project mode), within 15 lines" {
    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"AGENT ROUTING"* ]] || false
    [[ "$ctx" == *"borg-collective:borg-scout"* ]] || false
    [[ "$ctx" == *"docs/agent-routing.md"* ]] || false
    card_lines=$(printf '%s\n' "$ctx" | awk '/^AGENT ROUTING/{f=1} f&&/^---$/{exit} f' | wc -l)
    [ "$card_lines" -le 15 ]
}

@test "start hook injects the agent-routing card (orchestrator mode)" {
    export BORG_ORCHESTRATOR_ROOT="$TEST_CWD"
    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"AGENT ROUTING"* ]] || false
}

@test "start hook emits clean JSON (no stderr leak) when BORG_DIR config home is absent" {
    # Regression: the cairn-hits.log metric append was written as
    #   printf ... >> "$BORG_DIR/cairn-hits.log" 2>/dev/null
    # but bash OPENS the redirect target before applying 2>/dev/null, so a missing
    # $BORG_DIR leaked a "No such file or directory" line to stderr. A merging consumer
    # (bats `run`, the claude-plugins CI suite) then spliced that line into the hook's
    # JSON stdout, breaking `jq` ("Invalid numeric literal"). The append is now
    # brace-grouped so 2>/dev/null covers the open. Point XDG_CONFIG_HOME at a path that
    # does not exist so the hook's computed BORG_DIR ("$XDG_CONFIG_HOME/borg") is absent.
    export XDG_CONFIG_HOME="${BATS_TEST_TMPDIR}/absent-config-home/config"
    [ ! -d "$XDG_CONFIG_HOME/borg" ]

    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    # bats merges stderr into $output; any leaked stderr line makes this parse fail.
    printf '%s' "$output" | jq -e . >/dev/null
}

# ─── checkpoint section extraction (replaces the old 4000-byte cap) ──────────
#
# Regression: the injection used `head -c 4000`, which amputated section 5 ("Next Session")
# on 169 of 350 real checkpoints — the single highest-value content, and the reason the
# injection exists at all. It now extracts sections 4 and 5 verbatim.

_write_long_checkpoint() {
    mkdir -p "${TEST_CWD}/.borg/checkpoints"
    local cp="${TEST_CWD}/.borg/checkpoints/2026-01-01-0000.md"
    {
        echo "## 1. Goal"
        echo "Ship the thing."
        echo ""
        echo "## 2. Accomplished"
        # Padding well past the old 4000-byte cap so sections 4/5 fall outside it.
        local i
        for i in $(seq 1 200); do
            echo "- Did a thing that had a reasonably long description attached to it, number $i"
        done
        echo ""
        echo "## 3. Ready to Commit"
        echo "Nothing."
        echo ""
        echo "## 4. Blockers"
        echo "BLOCKER_SENTINEL waiting on review"
        echo ""
        echo "## 5. Next Session"
        echo "NEXT_SENTINEL run the migration"
    } > "$cp"
    echo "$cp"
}

@test "start hook surfaces Next Session even when the checkpoint exceeds 4000 bytes" {
    _write_long_checkpoint >/dev/null
    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]

    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"NEXT_SENTINEL run the migration"* ]] || false
    [[ "$ctx" == *"BLOCKER_SENTINEL waiting on review"* ]] || false
}

@test "start hook omits the bulky Accomplished section from the checkpoint injection" {
    _write_long_checkpoint >/dev/null
    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]

    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" != *"## 2. Accomplished"* ]] || false
}

@test "start hook falls back to byte cap for legacy checkpoints with no numbered sections" {
    mkdir -p "${TEST_CWD}/.borg/checkpoints"
    printf '# Legacy checkpoint\n\nLEGACY_SENTINEL free-form notes with no section headers.\n' \
        > "${TEST_CWD}/.borg/checkpoints/2026-01-01-0000.md"

    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]

    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"LEGACY_SENTINEL"* ]] || false
}

# ─── the checkpoint injected is the DIRECTORY'S OWN, never a sibling worktree's (2026-10-13) ───────────────
#
# Two worktrees of one repository, registered under one `repo` key, each with its own checkpoint, the SIBLING'S
# newer by filename. A union across the repo group (what `borg link` read until 2026-10-13) would hand the older
# worktree's session the sibling's "Next Session" and tell it to do the other checkout's work. The hook reads
# `$CWD/.borg/checkpoints` and nowhere else; this pins that, because the rule is invisible when the siblings
# happen to agree.
_two_worktrees() {
    export WT_A="${BATS_TEST_TMPDIR}/wt-a" WT_B="${BATS_TEST_TMPDIR}/wt-b"
    mkdir -p "$WT_A/.borg/checkpoints" "$WT_B/.borg/checkpoints"
    printf '## 4. Blockers\nnone\n\n## 5. Next Session\nA_OWN_SENTINEL finish the A branch\n' \
        > "$WT_A/.borg/checkpoints/2026-10-12-0900.md"
    printf '## 4. Blockers\nnone\n\n## 5. Next Session\nB_SIBLING_SENTINEL finish the B branch\n' \
        > "$WT_B/.borg/checkpoints/2026-10-13-1200.md"
    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{
  "wt-a":{"path":"${WT_A}","status":"idle","source":"cli","repo":"/shared/repo/.git"},
  "wt-b":{"path":"${WT_B}","status":"idle","source":"cli","repo":"/shared/repo/.git"}}}
EOF
}

@test "start hook injects the directory's own latest checkpoint, never a sibling worktree's" {
    _two_worktrees

    run bash "$BORG_START" <<< "$(_start_input "$WT_A")"
    [ "$status" -eq 0 ]
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"A_OWN_SENTINEL finish the A branch"* ]] || false
    [[ "$ctx" == *"Latest checkpoint for wt-a (2026-10-12-0900.md)"* ]] || false
    [[ "$ctx" != *"B_SIBLING_SENTINEL"* ]] || false
    [[ "$ctx" != *"2026-10-13-1200.md"* ]] || false

    run bash "$BORG_START" <<< "$(_start_input "$WT_B")"
    [ "$status" -eq 0 ]
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"B_SIBLING_SENTINEL finish the B branch"* ]] || false
    [[ "$ctx" != *"A_OWN_SENTINEL"* ]] || false
}

@test "start hook injects no checkpoint into a worktree that has none, even when a sibling does" {
    _two_worktrees
    rm -r "$WT_A/.borg/checkpoints"

    run bash "$BORG_START" <<< "$(_start_input "$WT_A")"
    [ "$status" -eq 0 ]
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" != *"Latest checkpoint for"* ]] || false
    [[ "$ctx" != *"B_SIBLING_SENTINEL"* ]] || false
}

@test "start hook labels its directives block as the repository's, not the directory's" {
    _two_worktrees
    mkdir -p "$WT_A/docs/plans/directives"
    printf '# Repo directive\n\n## Objective\n\nDIRECTIVE_SENTINEL do the repository thing\n' \
        > "$WT_A/docs/plans/directives/2026-10-01-repo.md"

    run bash "$BORG_START" <<< "$(_start_input "$WT_A")"
    [ "$status" -eq 0 ]
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"Active directives for the repository (read from wt-a's checkout"* ]] || false
    [[ "$ctx" == *"DIRECTIVE_SENTINEL do the repository thing"* ]] || false
}

@test "start hook includes uncommitted-changes reminder when the tree is dirty" {
    git -C "$TEST_CWD" init -q
    git -C "$TEST_CWD" commit -q --allow-empty -m init
    echo "new" > "$TEST_CWD/untracked.txt"

    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    echo "$output" | jq -r '.hookSpecificOutput.additionalContext' | grep -q "uncommitted changes"
}

@test "start hook asks git, not a stored flag: a stale true over a clean tree gives no reminder (S2)" {
    git -C "$TEST_CWD" init -q
    git -C "$TEST_CWD" commit -q --allow-empty -m init
    sf=$(state_path_of "$TEST_CWD" "")
    mkdir -p "${sf%/*}"
    echo '{"has_uncommitted_changes":true}' > "$sf"

    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    ! echo "$output" | jq -r '.hookSpecificOutput.additionalContext' | grep -q "uncommitted changes"
}

# ─── stop hook registry update ────────────────────────────────────────────────

@test "stop hook sets repository status to idle" {
    # Pre-seed state.json as active
    mkdir -p "${TEST_CWD}/.borg"
    echo '{"status":"active"}' > "${TEST_CWD}/.borg/state.json"

    bash "$BORG_STOP" <<< "$(_stop_input)" 2>/dev/null

    status=$(jq -r '.status' "$(state_path_of "$TEST_CWD" "")")
    [ "$status" = "idle" ]
}

@test "stop hook records session_id in state.json" {
    bash "$BORG_STOP" <<< "$(_stop_input)" 2>/dev/null

    sid=$(jq -r '.claude_session_id' "$(state_path_of "$TEST_CWD" "")")
    [ "$sid" = "sess-abc" ]
}

@test "stop hook exits 0 when cwd missing from input" {
    run bash "$BORG_STOP" <<< '{"session_id":"test"}'
    [ "$status" -eq 0 ]
}

@test "stop hook exits 0 when registry does not exist" {
    rm -f "$BORG_REGISTRY"
    run bash "$BORG_STOP" <<< "$(_stop_input)"
    [ "$status" -eq 0 ]
}

# ─── stop hook uncommitted changes detection ──────────────────────────────────
# Since derive-dont-store S2 the Stop hook stores neither field: readers ask git and the checkpoints.

@test "stop hook stores no has_uncommitted_changes or last_activity for a non-git directory" {
    bash "$BORG_STOP" <<< "$(_stop_input)" 2>/dev/null

    run jq -c '[has("has_uncommitted_changes"), has("last_activity")]' "$(state_path_of "$TEST_CWD" "")"
    [ "$output" = "[false,false]" ]
}

@test "stop hook warns about a dirty git repo and stores neither field" {
    git -C "$TEST_CWD" init -q
    git -C "$TEST_CWD" config user.email "test@test.com"
    git -C "$TEST_CWD" config user.name "Test"
    # Commit a file first, then modify it — shows as "M " (tracked change, not "??")
    echo "original" > "$TEST_CWD/tracked.txt"
    git -C "$TEST_CWD" add tracked.txt
    git -C "$TEST_CWD" commit -q -m "initial"
    echo "modified" > "$TEST_CWD/tracked.txt"

    run bash "$BORG_STOP" <<< "$(_stop_input "$TEST_CWD")"
    [ "$status" -eq 0 ]
    [[ "$output" == *"myrepo has uncommitted changes"* ]] || false

    run jq -c '[has("has_uncommitted_changes"), has("last_activity")]' "$(state_path_of "$TEST_CWD" "")"
    [ "$output" = "[false,false]" ]
}

# ─── .borg-project marker resolution ─────────────────────────────────────────

@test "start hook resolves repository from .borg-project marker in CWD" {
    # Simulate a container path whose basename != registry key
    local container_dir="${BATS_TEST_TMPDIR}/snowfort-audit"
    mkdir -p "$container_dir"
    echo "snowfort" > "$container_dir/.borg-project"

    # Registry uses the canonical name "snowfort" with real path so hooks can resolve state.json
    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{"snowfort":{"path":"${container_dir}","status":"idle","source":"cli"}}}
EOF

    bash "$BORG_START" <<< "$(_start_input "$container_dir")" >/dev/null

    status=$(jq -r '.status' "$(state_path_of "$container_dir" "")")
    [ "$status" = "active" ]
}

@test "start hook resolves repository from .borg-project marker in ancestor dir" {
    # Simulate Claude CWD being a subdirectory (e.g. src/api) inside the mount
    local container_dir="${BATS_TEST_TMPDIR}/snowfort-audit"
    local sub_dir="$container_dir/src/api"
    mkdir -p "$sub_dir"
    echo "snowfort" > "$container_dir/.borg-project"

    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{"snowfort":{"path":"${container_dir}","status":"idle","source":"cli"}}}
EOF

    bash "$BORG_START" <<< "$(_start_input "$sub_dir")" >/dev/null

    status=$(jq -r '.status' "$(state_path_of "$container_dir" "")")
    [ "$status" = "active" ]
}

@test "stop hook resolves repository from .borg-project marker in ancestor dir" {
    local container_dir="${BATS_TEST_TMPDIR}/snowfort-audit"
    local sub_dir="$container_dir/src/api"
    mkdir -p "$sub_dir"
    echo "snowfort" > "$container_dir/.borg-project"

    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{"snowfort":{"path":"${container_dir}","status":"active","source":"cli"}}}
EOF

    bash "$BORG_STOP" <<< "$(_stop_input "$sub_dir")" 2>/dev/null

    status=$(jq -r '.status' "$(state_path_of "$container_dir" "")")
    [ "$status" = "idle" ]
}

@test "start hook falls back to basename when no .borg-project marker exists" {
    # Standard host session: no marker, basename matches registry key
    bash "$BORG_START" <<< "$(_start_input)" >/dev/null

    status=$(jq -r '.status' "$(state_path_of "$TEST_CWD" "")")
    [ "$status" = "active" ]
}

# ─── orchestrator-mode behaviour ──────────────────────────────────────────────

@test "start hook in orchestrator mode emits overview context" {
    local orch_cwd="$HOME/dev"
    mkdir -p "$orch_cwd"

    run bash "$BORG_START" <<< "$(printf '{"session_id":"orch-abc","cwd":"%s"}' "$orch_cwd")"
    [ "$status" -eq 0 ]
    echo "$output" | jq -e '.hookSpecificOutput.additionalContext' >/dev/null
    echo "$output" | jq -r '.hookSpecificOutput.additionalContext' | grep -q "You are the QUEEN"
}

@test "orchestrator overview directive fallback skips the in-flight directive (#538)" {
    local orch_cwd="$HOME/dev"
    mkdir -p "$orch_cwd" "$TEST_CWD/docs/plans/directives"
    # A commit dates the row (last touched is derived), so the roster lists it instead of counting it as never active.
    git -C "$TEST_CWD" init -q
    git -C "$TEST_CWD" commit -q --allow-empty -m init
    : > "$TEST_CWD/docs/plans/directives/zzz-flying.md"
    : > "$TEST_CWD/docs/plans/directives/aaa-waiting.md"
    ln -s docs/plans/directives/zzz-flying.md "$TEST_CWD/PROJECT_PLAN.md"

    run bash "$BORG_START" <<< "$(printf '{"session_id":"orch-abc","cwd":"%s"}' "$orch_cwd")"

    [ "$status" -eq 0 ]
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"directive: aaa-waiting"* ]] || false
    [[ "$ctx" != *"zzz-flying"* ]] || false
}

@test "start hook in orchestrator mode does NOT write to registry" {
    local orch_cwd="$HOME/dev"
    mkdir -p "$orch_cwd"

    # Capture mtime before
    _before=$(jq -c '.' "$BORG_REGISTRY")

    bash "$BORG_START" <<< "$(printf '{"session_id":"orch-abc","cwd":"%s"}' "$orch_cwd")" >/dev/null

    _after=$(jq -c '.' "$BORG_REGISTRY")
    [ "$_before" = "$_after" ]
}

@test "stop hook in orchestrator mode does NOT write state.json" {
    local orch_cwd="$HOME/dev"
    mkdir -p "$orch_cwd"

    bash "$BORG_STOP" \
        <<< "$(printf '{"session_id":"orch-abc","cwd":"%s"}' "$orch_cwd")" 2>/dev/null

    # No state.json should have been created for myrepo — orch hook exits early
    [ ! -f "${TEST_CWD}/.borg/state.json" ]
    [ ! -f "$(state_path_of "$TEST_CWD" "")" ]
}

# ─── clock divergence detection ───────────────────────────────────────────────

@test "stop hook detects clock divergence when checkpoint filename vs mtime disagree by >5m" {
    mkdir -p "${TEST_CWD}/.borg/checkpoints"
    local cp="${TEST_CWD}/.borg/checkpoints/2026-01-01-0000.md"
    echo "# checkpoint" > "$cp"
    # Force the file's actual mtime 20 minutes after the name-encoded time.
    touch -d "2026-01-01T00:20:00" "$cp" 2>/dev/null || touch -t 202601010020 "$cp"

    bash "$BORG_STOP" <<< "$(_stop_input)" 2>/dev/null

    detected=$(jq -r '.clock_divergence.detected' "$(state_path_of "$TEST_CWD" "")")
    [ "$detected" = "true" ]
}

@test "stop hook does not flag clock divergence when checkpoint name and mtime agree" {
    mkdir -p "${TEST_CWD}/.borg/checkpoints"
    local cp="${TEST_CWD}/.borg/checkpoints/2026-01-01-0000.md"
    echo "# checkpoint" > "$cp"
    touch -d "2026-01-01T00:00:30" "$cp" 2>/dev/null || touch -t 202601010000 "$cp"

    bash "$BORG_STOP" <<< "$(_stop_input)" 2>/dev/null

    detected=$(jq -r '.clock_divergence.detected' "$(state_path_of "$TEST_CWD" "")")
    [ "$detected" = "false" ]
}

@test "start hook surfaces clock divergence warning in additionalContext" {
    mkdir -p "${TEST_CWD}/.borg"
    echo '{"clock_divergence":{"detected":true,"delta_seconds":1200}}' > "${TEST_CWD}/.borg/state.json"

    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    echo "$output" | jq -r '.hookSpecificOutput.additionalContext' | grep -q "CLOCK DIVERGENCE DETECTED"
}

@test "notify hook in orchestrator mode does NOT write state.json" {
    local borg_notify="${BATS_TEST_DIRNAME}/../hooks/borg-notify.sh"
    local orch_cwd="$HOME/dev"
    mkdir -p "$orch_cwd"

    bash "$borg_notify" \
        <<< "$(printf '{"session_id":"orch-abc","cwd":"%s","message":"waiting"}' "$orch_cwd")" 2>/dev/null || true

    # No state.json should have been created for myrepo — orch hook exits early
    [ ! -f "${TEST_CWD}/.borg/state.json" ]
    [ ! -f "$(state_path_of "$TEST_CWD" "")" ]
}


# ── waiting only for real asks ───────────────────────────────────────────────────────────────────
# Claude Code sends idle_prompt about 60s after EVERY turn ends. Treating it as "waiting" put every
# idle session in the WAITING ON YOU list. Only permission_prompt and elicitation_dialog are asks.

BORG_NOTIFY="${BATS_TEST_DIRNAME}/../hooks/borg-notify.sh"

_notify_input() {
    local ntype="$1" msg="$2"
    if [[ -n "$ntype" ]]; then
        printf '{"session_id":"sess-abc","cwd":"%s","message":"%s","notification_type":"%s"}' \
            "$TEST_CWD" "$msg" "$ntype"
    else
        printf '{"session_id":"sess-abc","cwd":"%s","message":"%s"}' "$TEST_CWD" "$msg"
    fi
}

_seed_state() {
    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    mkdir -p "${sf%/*}"
    printf '%s' "$1" > "$sf"
}

@test "notify: idle_prompt leaves status unchanged and adds no waiting_reason" {
    _seed_state '{"status":"idle"}'

    bash "$BORG_NOTIFY" <<< "$(_notify_input idle_prompt 'Claude is waiting for your input')" 2>/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "idle" ]
    [ "$(jq -r 'has("waiting_reason")' "$sf")" = "false" ]
}

@test "notify: idle_prompt does not disturb an existing waiting_reason" {
    _seed_state '{"status":"waiting","waiting_reason":"Claude needs your permission"}'

    bash "$BORG_NOTIFY" <<< "$(_notify_input idle_prompt 'Claude is waiting for your input')" 2>/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "waiting" ]
    [ "$(jq -r '.waiting_reason' "$sf")" = "Claude needs your permission" ]
}

@test "notify: permission_prompt sets status waiting with the message as waiting_reason" {
    _seed_state '{"status":"active"}'

    bash "$BORG_NOTIFY" <<< "$(_notify_input permission_prompt 'Claude needs your permission')" 2>/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "waiting" ]
    [ "$(jq -r '.waiting_reason' "$sf")" = "Claude needs your permission" ]
}

@test "notify: elicitation_dialog sets status waiting with the message as waiting_reason" {
    _seed_state '{"status":"active"}'

    bash "$BORG_NOTIFY" <<< "$(_notify_input elicitation_dialog 'Claude has a question')" 2>/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "waiting" ]
    [ "$(jq -r '.waiting_reason' "$sf")" = "Claude has a question" ]
}

@test "notify: a payload with no notification_type still sets waiting (older Claude Code)" {
    _seed_state '{"status":"active"}'

    bash "$BORG_NOTIFY" <<< "$(_notify_input '' 'Claude needs your attention')" 2>/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "waiting" ]
    [ "$(jq -r '.waiting_reason' "$sf")" = "Claude needs your attention" ]
}

@test "notify: auth_success leaves status unchanged" {
    _seed_state '{"status":"active"}'

    bash "$BORG_NOTIFY" <<< "$(_notify_input auth_success 'Authenticated')" 2>/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "active" ]
    [ "$(jq -r 'has("waiting_reason")' "$sf")" = "false" ]
}

@test "start hook removes a stale waiting_reason" {
    _seed_state '{"status":"waiting","waiting_reason":"Claude needs your permission"}'

    bash "$BORG_START" <<< "$(_start_input)" >/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "active" ]
    [ "$(jq -r 'has("waiting_reason")' "$sf")" = "false" ]
}

@test "stop hook removes a stale waiting_reason" {
    _seed_state '{"status":"waiting","waiting_reason":"Claude needs your permission"}'

    bash "$BORG_STOP" <<< "$(_stop_input)" 2>/dev/null

    local sf
    sf=$(state_path_of "$TEST_CWD" "")
    [ "$(jq -r '.status' "$sf")" = "idle" ]
    [ "$(jq -r 'has("waiting_reason")' "$sf")" = "false" ]
}

# ── Queen vocabulary ─────────────────────────────────────────────────────────────────────────────
# The identity is injected on EVERY SessionStart so it survives compaction, and it deliberately
# carries the lookup rather than a literal address (the name's hex suffix is session-scoped, so a
# baked-in address would be silently wrong after the Queen restarts; history in the hook's comments).

@test "queen: project-mode injection names the Queen unconditionally" {
    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    local ctx
    ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"VOCABULARY: the QUEEN is the session whose cwd is exactly"* ]] || {
        echo "no Queen vocabulary in the injection"; false; }
}

@test "queen: the injection teaches the LOOKUP, never a hardcoded address" {
    run bash "$BORG_START" <<< "$(_start_input)"
    local ctx
    ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"ListAgents"* ]]   || { echo "no lookup instruction"; false; }
    [[ "$ctx" == *"SendMessage"* ]]  || { echo "no addressing instruction"; false; }
    [[ "$ctx" == *"Never hardcode an address"* ]] || { echo "no prohibition"; false; }
    # The trimmed block carries no example address at all; the hex history lives in the hook's comments.
    [[ "$ctx" != *"dev-4a"* ]] || { echo "an example address crept back into the injection"; false; }
}

@test "queen: the durable definition is cwd == BORG_ORCHESTRATOR_ROOT, in a small block" {
    run bash "$BORG_START" <<< "$(_start_input)"
    local ctx block
    ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *'BORG_ORCHESTRATOR_ROOT'* ]] || { echo "durable definition missing"; false; }
    block=${ctx#*VOCABULARY:}
    block=${block%%$'\n'*}
    [ "${#block}" -lt 260 ] || { echo "VOCABULARY block regrew: ${#block} bytes"; false; }
}

@test "session start injects no git block (the client supplies its own gitStatus)" {
    git -C "$TEST_CWD" init -q
    echo x > "$TEST_CWD/dirty"
    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    local ctx
    ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext // ""')
    [[ "$ctx" != *"Git branch:"* ]] || { echo "git branch block is back"; false; }
    [[ "$ctx" != *"Recent commits:"* ]] || { echo "recent commits block is back"; false; }
    [[ "$ctx" != *"Uncommitted changes:"* ]] || { echo "status block is back"; false; }
}

@test "queen: orchestrator mode tells the Queen she is the Queen" {
    local orch="${BORG_ORCHESTRATOR_ROOT:-$HOME/dev}"
    run bash "$BORG_START" <<< "$(_start_input "$orch")"
    [ "$status" -eq 0 ]
    local ctx
    ctx=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext // ""')
    [[ "$ctx" == *"You are the QUEEN"* ]] || { echo "orchestrator not self-identified"; false; }
    [[ "$ctx" != *"Orchestrator session"* ]] || { echo "old prefix still present"; false; }
    # Discriminates against the project branch: the Queen does not get the drone vocabulary block.
    [[ "$ctx" != *"VOCABULARY:"* ]] || {
        echo "orchestrator got the drone-facing block"; false; }
}

# ─── memory-gate verdict: read through the operational-file helper (AC4 A2b-2) ─────────────────────
# setup_temp_dirs pins HOME, XDG_CONFIG_HOME, XDG_STATE_HOME and XDG_DATA_HOME. The explicit override
# BORG_MEMORY_GATE_VERDICT_FILE is unset so the helper path is the one exercised.

_verdict_ctx() {
    unset BORG_MEMORY_GATE_VERDICT_FILE
    bash "$BORG_START" <<< "$(_start_input)"
}

@test "start hook surfaces a verdict that exists only at the old config location" {
    printf '{"ratio":"0.111","checked_at":"old-loc"}' > "$BORG_DIR/memory-gate-verdict.json"
    run _verdict_ctx
    [ "$status" -eq 0 ]
    [[ "$output" == *"AUTO-MEMORY GATE: FAIL"* ]] || false
    [[ "$output" == *"0.111"* ]]
}

@test "start hook prefers the state-root verdict when both locations hold one" {
    printf '{"ratio":"0.111","checked_at":"old-loc"}' > "$BORG_DIR/memory-gate-verdict.json"
    mkdir -p "$XDG_STATE_HOME/borg"
    printf '{"ratio":"0.222","checked_at":"new-loc"}' > "$XDG_STATE_HOME/borg/memory-gate-verdict.json"
    run _verdict_ctx
    [ "$status" -eq 0 ]
    [[ "$output" == *"0.222"* ]] || false
    [[ "$output" != *"0.111"* ]]
}

# ─── stop hook warnings reach the user: systemMessage JSON on stdout ─────────
# A Stop hook that exits 0 has stderr sent to the debug log only (Claude Code hooks reference,
# "Exit code 0"), so these nudges used to be invisible. The channel is ONE JSON object on stdout.
# Directive: docs/plans/assimilated/2026-10-04-stop-hook-warnings-are-invisible.md

# A non-final `[[ ]]` does not fail a test on bash 3.2 (macOS), so assert through functions.
_has() { [[ "$1" == *"$2"* ]] || { echo "missing: $2"; return 1; }; }
_lacks() { [[ "$1" != *"$2"* ]] || { echo "unexpected: $2"; return 1; }; }

_run_stop_split() {
    STOP_OUT=$(bash "$BORG_STOP" <<< "$(_stop_input "${1:-$TEST_CWD}")" 2>"${BATS_TEST_TMPDIR}/stop.err")
    STOP_RC=$?
}

_git_repo_clean() {
    git -C "$TEST_CWD" init -q
    git -C "$TEST_CWD" config user.email "test@test.com"
    git -C "$TEST_CWD" config user.name "Test"
    echo "original" > "$TEST_CWD/tracked.txt"
    git -C "$TEST_CWD" add tracked.txt
    git -C "$TEST_CWD" commit -q -m "initial"
}

_fresh_checkpoint() {
    mkdir -p "${TEST_CWD}/.borg/checkpoints"
    echo "# cp" > "${TEST_CWD}/.borg/checkpoints/$(date +%Y-%m-%d-%H%M).md"
}

@test "stop warnings: uncommitted changes arrive as systemMessage JSON on stdout, stderr empty" {
    _git_repo_clean
    _fresh_checkpoint
    echo "modified" > "$TEST_CWD/tracked.txt"

    _run_stop_split
    [ "$STOP_RC" -eq 0 ]
    printf "%s" "$STOP_OUT" | jq -e . >/dev/null
    [ "$(printf "%s" "$STOP_OUT" | jq -r "keys | join(\",\")")" = "systemMessage" ]
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "myrepo has uncommitted changes"
    [ ! -s "${BATS_TEST_TMPDIR}/stop.err" ]
}

@test "stop warnings: no-recent-checkpoint nudge arrives as systemMessage" {
    mkdir -p "${TEST_CWD}/.borg/checkpoints"

    _run_stop_split
    [ "$STOP_RC" -eq 0 ]
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "No checkpoint in the last hour for myrepo"
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "checkpoint before the session goes idle, while its cache is still warm"
    [ ! -s "${BATS_TEST_TMPDIR}/stop.err" ]
}

@test "stop warnings: directive-overlap list arrives as systemMessage" {
    _git_repo_clean
    _fresh_checkpoint
    mkdir -p "$TEST_CWD/docs/plans/directives"
    printf "# D\n\n## Key Files\n\n- widget.sh\n\n## Other\n" > "$TEST_CWD/docs/plans/directives/2026-01-01-widget.md"
    git -C "$TEST_CWD" add -A
    git -C "$TEST_CWD" commit -q -m "directive"
    echo "x" > "$TEST_CWD/widget.sh"
    git -C "$TEST_CWD" add widget.sh
    git -C "$TEST_CWD" commit -q -m "touch widget"

    _run_stop_split
    [ "$STOP_RC" -eq 0 ]
    msg=$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)
    _has "$msg" "Directive reconciliation?"
    _has "$msg" "  - 2026-01-01-widget.md"
    _lacks "$msg" "uncommitted"
}

_inflight_nudge_repo() {  # link target as written
    _git_repo_clean
    _fresh_checkpoint
    mkdir -p "$TEST_CWD/docs/plans/directives"
    printf "# D\n\n## Key Files\n\n- widget.sh\n\n## Other\n" > "$TEST_CWD/docs/plans/directives/2026-01-01-flying.md"
    printf "# W\n\n## Key Files\n\n- widget.sh\n\n## Other\n" > "$TEST_CWD/docs/plans/directives/2026-01-02-waiting.md"
    git -C "$TEST_CWD" add -A
    git -C "$TEST_CWD" commit -q -m "directives"
    echo "x" > "$TEST_CWD/widget.sh"
    git -C "$TEST_CWD" add widget.sh
    git -C "$TEST_CWD" commit -q -m "touch widget"
    ln -s "$1" "$TEST_CWD/PROJECT_PLAN.md"
}

@test "stop warnings: the reconciliation nudge leaves the in-flight directive out (#538)" {
    _inflight_nudge_repo docs/plans/directives/2026-01-01-flying.md

    _run_stop_split
    [ "$STOP_RC" -eq 0 ]
    msg=$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)
    _has "$msg" "Directive reconciliation?"
    _has "$msg" "  - 2026-01-02-waiting.md"
    _lacks "$msg" "2026-01-01-flying.md"
}

@test "stop warnings: the in-flight filter holds for an absolute link" {
    _inflight_nudge_repo "$TEST_CWD/docs/plans/directives/2026-01-01-flying.md"
    _run_stop_split
    msg=$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)
    _has "$msg" "  - 2026-01-02-waiting.md"
    _lacks "$msg" "2026-01-01-flying.md"
}

@test "stop warnings: the in-flight filter holds for a ./docs link" {
    _inflight_nudge_repo ./docs/plans/directives/2026-01-01-flying.md
    _run_stop_split
    msg=$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)
    _has "$msg" "  - 2026-01-02-waiting.md"
    _lacks "$msg" "2026-01-01-flying.md"
}

@test "stop warnings: all three conditions yield ONE object carrying all three, with no ANSI" {
    _git_repo_clean
    mkdir -p "${TEST_CWD}/.borg/checkpoints"
    mkdir -p "$TEST_CWD/docs/plans/directives"
    printf "# D\n\n## Key Files\n\n- widget.sh\n" > "$TEST_CWD/docs/plans/directives/2026-01-01-widget.md"
    git -C "$TEST_CWD" add -A
    git -C "$TEST_CWD" commit -q -m "directive"
    echo "x" > "$TEST_CWD/widget.sh"
    git -C "$TEST_CWD" add widget.sh
    git -C "$TEST_CWD" commit -q -m "touch widget"
    echo "modified" > "$TEST_CWD/tracked.txt"

    _run_stop_split
    [ "$STOP_RC" -eq 0 ]
    [ "$(printf "%s" "$STOP_OUT" | jq -s length)" -eq 1 ]
    msg=$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)
    _has "$msg" "has uncommitted changes"
    _has "$msg" "No checkpoint in the last hour"
    _has "$msg" "Directive reconciliation?"
    local esc=$'\033'
    _lacks "$STOP_OUT" "$esc"
    _lacks "$msg" "$esc"
    [ ! -s "${BATS_TEST_TMPDIR}/stop.err" ]
}

@test "stop warnings: nothing to warn about means empty stdout (no object), exit 0" {
    _fresh_checkpoint

    _run_stop_split
    [ "$STOP_RC" -eq 0 ]
    [ -z "$STOP_OUT" ]
    [ ! -s "${BATS_TEST_TMPDIR}/stop.err" ]
}

# ─── stop fires every TURN: each distinct warning shows once per session ─────
# Regression from #258: systemMessage made the (correct) per-turn warnings user-visible, so they
# repeated after every reply. Dedupe key = session_id + sha12(message + fingerprint), stored under
# <state root>/stop-warnings/. Directive: docs/plans/assimilated/2026-10-04-stop-hook-warnings-are-invisible.md

_run_stop_sid() {
    STOP_OUT=$(bash "$BORG_STOP" <<< "$(printf '{"session_id":"%s","cwd":"%s","transcript_path":"%s"}' \
        "$1" "$TEST_CWD" "$FAKE_TRANSCRIPT")" 2>"${BATS_TEST_TMPDIR}/stop.err")
    STOP_RC=$?
}

_dirty_repo() {
    _git_repo_clean
    _fresh_checkpoint
    echo "modified" > "$TEST_CWD/tracked.txt"
}

@test "stop dedupe: same session, same condition -> first emits, second is silent" {
    _dirty_repo

    _run_stop_sid sess-one
    [ "$STOP_RC" -eq 0 ]
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "has uncommitted changes"

    _run_stop_sid sess-one
    [ "$STOP_RC" -eq 0 ]
    [ -z "$STOP_OUT" ]
}

@test "stop dedupe: a changed condition (new uncommitted file) emits again" {
    _dirty_repo
    _run_stop_sid sess-one
    [ -n "$STOP_OUT" ]

    echo "second" > "$TEST_CWD/second.txt"
    git -C "$TEST_CWD" add second.txt

    _run_stop_sid sess-one
    [ "$STOP_RC" -eq 0 ]
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "has uncommitted changes"

    _run_stop_sid sess-one
    [ -z "$STOP_OUT" ]
}

@test "stop dedupe: a new session_id emits again" {
    _dirty_repo
    _run_stop_sid sess-one
    [ -n "$STOP_OUT" ]

    _run_stop_sid sess-two
    [ "$STOP_RC" -eq 0 ]
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "has uncommitted changes"
}

@test "stop dedupe: the seen-store lives under the state root, not config or repo" {
    _dirty_repo
    _run_stop_sid sess-one
    [ -s "$XDG_STATE_HOME/borg/stop-warnings/sess-one" ]
    [ ! -e "$XDG_CONFIG_HOME/borg/stop-warnings" ]
    [ ! -e "$TEST_CWD/stop-warnings" ]
}

@test "stop dedupe: unwritable store still exits 0 and still emits (fail open)" {
    _dirty_repo
    mkdir -p "$XDG_STATE_HOME/borg"
    printf "not a dir" > "$XDG_STATE_HOME/borg/stop-warnings"

    _run_stop_sid sess-one
    [ "$STOP_RC" -eq 0 ]
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "has uncommitted changes"
    [ ! -s "${BATS_TEST_TMPDIR}/stop.err" ]

    _run_stop_sid sess-one
    [ "$STOP_RC" -eq 0 ]
    _has "$(printf "%s" "$STOP_OUT" | jq -r .systemMessage)" "has uncommitted changes"
}

# ─── #538: PROJECT_PLAN.md is never tracked ───────────────────────────────────

@test "start hook warns about a tracked PROJECT_PLAN.md, gives the migration step, and keeps it the plan" {
    git -C "$TEST_CWD" init -q
    : > "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md

    run bash "$BORG_START" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" == *"PROJECT_PLAN.md IS TRACKED BY GIT"* ]] || false
    [[ "$output" == *"git mv PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md"* ]] || false
    [[ "$output" != *"leak"* ]] || false
    [[ "$output" != *"NO PROJECT_PLAN.md FOUND"* ]] || false
}

@test "start hook finds a tracked PROJECT_PLAN.md from a session started in a subdirectory" {
    git -C "$TEST_CWD" init -q
    : > "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md
    mkdir -p "$TEST_CWD/src/deep"

    run bash "$BORG_START" <<< "$(_start_input "$TEST_CWD/src/deep")"

    [ "$status" -eq 0 ]
    [[ "$output" == *"PROJECT_PLAN.md IS TRACKED BY GIT"* ]] || false
    [[ "$output" == *"git mv PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md"* ]] || false
}

@test "start hook warns about a tracked PROJECT_PLAN.md link whose target is missing" {
    git -C "$TEST_CWD" init -q
    ln -s docs/plans/directives/gone.md "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md

    run bash "$BORG_START" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" == *"PROJECT_PLAN.md IS TRACKED BY GIT"* ]] || false
}

@test "start hook finds a tracked legacy plan behind a dangling root link and names the real path and stem" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/docs/plans"
    : > "$TEST_CWD/docs/plans/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add docs/plans/PROJECT_PLAN.md
    ln -s docs/plans/directives/gone.md "$TEST_CWD/PROJECT_PLAN.md"

    run bash "$BORG_START" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" == *"docs/plans/PROJECT_PLAN.md IS TRACKED BY GIT"* ]] || false
    local want="git mv docs/plans/PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md,"
    [[ "$output" == *"${want} commit, then borg start <date>-<slug>"* ]] || false
}

@test "start hook names the full borg start stem of a tracked root link to a directive" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/docs/plans/directives"
    : > "$TEST_CWD/docs/plans/directives/2026-11-29-my-slug.md"
    ln -s docs/plans/directives/2026-11-29-my-slug.md "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md

    run bash "$BORG_START" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    local want="A directive already exists: git rm --cached PROJECT_PLAN.md,"
    [[ "$output" == *"${want} commit, then borg start 2026-11-29-my-slug)"* ]] || false
    [[ "$output" != *"git mv"* ]] || false
}

@test "start hook names a dangling PROJECT_PLAN.md link and its target" {
    git -C "$TEST_CWD" init -q
    ln -s docs/plans/directives/gone.md "$TEST_CWD/PROJECT_PLAN.md"

    run bash "$BORG_START" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" == *"PROJECT_PLAN.md IS A DANGLING LINK to docs/plans/directives/gone.md"* ]] || false
    [[ "$output" != *"NO PROJECT_PLAN.md FOUND"* ]] || false
}

@test "start hook leaves the in-flight directive out of the active directives list" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/docs/plans/directives"
    printf '# Flying\n\n## Objective\n\nFLYING_SENTINEL the plan itself\n' \
        > "$TEST_CWD/docs/plans/directives/flying.md"
    printf '# Waiting\n\n## Objective\n\nWAITING_SENTINEL a pending one\n' \
        > "$TEST_CWD/docs/plans/directives/waiting.md"
    ln -s docs/plans/directives/flying.md "$TEST_CWD/PROJECT_PLAN.md"

    run bash "$BORG_START" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"WAITING_SENTINEL"* ]] || false
    [[ "$ctx" != *"FLYING_SENTINEL"* ]] || false
}

@test "start hook leaves the in-flight directive out when the link is absolute or ./docs" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/docs/plans/directives"
    printf '# Flying\n\n## Objective\n\nFLYING_SENTINEL the plan itself\n' \
        > "$TEST_CWD/docs/plans/directives/flying.md"
    printf '# Waiting\n\n## Objective\n\nWAITING_SENTINEL a pending one\n' \
        > "$TEST_CWD/docs/plans/directives/waiting.md"
    ln -s "$TEST_CWD/docs/plans/directives/flying.md" "$TEST_CWD/PROJECT_PLAN.md"

    run bash "$BORG_START" <<< "$(_start_input)"
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"WAITING_SENTINEL"* ]] || false
    [[ "$ctx" != *"FLYING_SENTINEL"* ]] || false

    rm "$TEST_CWD/PROJECT_PLAN.md"
    ln -s ./docs/plans/directives/flying.md "$TEST_CWD/PROJECT_PLAN.md"
    run bash "$BORG_START" <<< "$(_start_input)"
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"WAITING_SENTINEL"* ]] || false
    [[ "$ctx" != *"FLYING_SENTINEL"* ]] || false
}

@test "start hook tracked-plan hint names the found path and the dated stem" {
    git -C "$TEST_CWD" init -q
    : > "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md

    run bash "$BORG_START" <<< "$(_start_input)"
    [ "$status" -eq 0 ]
    ctx=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    [[ "$ctx" == *"git mv PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md"* ]] || false
    [[ "$ctx" == *"borg start <date>-<slug>"* ]] || false
}

@test "start hook stays quiet about a PROJECT_PLAN.md link that git does not track" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/docs/plans/directives"
    : > "$TEST_CWD/docs/plans/directives/d.md"
    ln -s docs/plans/directives/d.md "$TEST_CWD/PROJECT_PLAN.md"

    run bash "$BORG_START" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" != *"TRACKED BY GIT"* ]] || false
    [[ "$output" != *"NO PROJECT_PLAN.md FOUND"* ]] || false
}

# The fallback hint (no borg_core beside the hook, no BORG_ROOT) must not tell a repository whose tracked
# PROJECT_PLAN.md is a symlink to `git mv` it: that moves a dangling link into directives/.
_hook_without_borg_core() {
    local dir="${BATS_TEST_TMPDIR}/nocore"
    mkdir -p "$dir/hooks"
    cp -R "${BATS_TEST_DIRNAME}/../lib" "$dir/lib"
    cp "$BORG_START" "$dir/hooks/borg-link-down.sh"
    printf '%s' "$dir/hooks/borg-link-down.sh"
}

@test "start hook fallback hint untracks a tracked link with git rm --cached, never git mv" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/docs/plans/directives"
    : > "$TEST_CWD/docs/plans/directives/2026-11-29-my-slug.md"
    ln -s docs/plans/directives/2026-11-29-my-slug.md "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md
    local hook
    hook="$(_hook_without_borg_core)"

    BORG_ROOT="" run bash "$hook" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" == *"PROJECT_PLAN.md IS TRACKED BY GIT"* ]] || false
    [[ "$output" == *"git rm --cached PROJECT_PLAN.md"* ]] || false
    [[ "$output" != *"git mv"* ]] || false
}

@test "start hook fallback hint keeps the placeholder for a tracked link outside docs/plans/directives" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/notes"
    : > "$TEST_CWD/notes/some-notes.md"
    ln -s notes/some-notes.md "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md
    local hook
    hook="$(_hook_without_borg_core)"

    BORG_ROOT="" run bash "$hook" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" == *"borg start <date>-<slug>"* ]] || false
    [[ "$output" != *"borg start some-notes"* ]] || false
}

@test "start hook fallback hint keeps the placeholder for a nested or dangling link under directives" {
    git -C "$TEST_CWD" init -q
    mkdir -p "$TEST_CWD/docs/plans/directives/archive"
    : > "$TEST_CWD/docs/plans/directives/archive/x.md"
    ln -s docs/plans/directives/archive/x.md "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md
    local hook
    hook="$(_hook_without_borg_core)"

    BORG_ROOT="" run bash "$hook" <<< "$(_start_input)"
    [[ "$output" == *"borg start <date>-<slug>"* ]] || false
    [[ "$output" != *"borg start x)"* ]] || false

    git -C "$TEST_CWD" rm -q --cached PROJECT_PLAN.md
    rm "$TEST_CWD/PROJECT_PLAN.md"
    ln -s docs/plans/directives/gone.md "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md
    BORG_ROOT="" run bash "$hook" <<< "$(_start_input)"
    [[ "$output" == *"borg start <date>-<slug>"* ]] || false
    [[ "$output" != *"borg start gone)"* ]] || false
}

@test "start hook fallback hint still says git mv for a tracked plain file" {
    git -C "$TEST_CWD" init -q
    : > "$TEST_CWD/PROJECT_PLAN.md"
    git -C "$TEST_CWD" add PROJECT_PLAN.md
    local hook
    hook="$(_hook_without_borg_core)"

    BORG_ROOT="" run bash "$hook" <<< "$(_start_input)"

    [ "$status" -eq 0 ]
    [[ "$output" == *"git mv PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md"* ]] || false
}
