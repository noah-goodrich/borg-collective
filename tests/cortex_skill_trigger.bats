#!/usr/bin/env bats
# Offline half of the Cortex skill-trigger check (#480 step 5), and the contract between its two scripts (#566):
# `live.sh --record DIR` writes stream-<case id>.jsonl and payloads/hooks-<case id>.jsonl, and `run.sh` must replay
# exactly those names with no manual step. A stub `cortex` on PATH stands in for the model so live.sh's own record
# block runs for real; nothing here reaches a model.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
    COPY="${BATS_TEST_TMPDIR}/cortex-skill-trigger"
    cp -R "${REPO_ROOT}/evals/cortex-skill-trigger" "$COPY"
    rm -rf "$COPY/out"
    STUBS="${BATS_TEST_TMPDIR}/stubs"
    mkdir -p "$STUBS"
    # Stub model: invokes the skill a query names (tmux pane -> pane, work on next -> borg-next) and runs the
    # PreToolUse hook command from the probe's .cortex/settings.local.json the way Cortex does.
    cat > "$STUBS/cortex" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = "-w" ] && probe="$2"; shift; done
query=$(jq -r '.message.content' | head -1)
skill=""
case "$query" in
    *"tmux pane"*) skill=pane ;;
    *"work on next"*) skill=borg-next ;;
esac
if [ -n "$skill" ]; then
    hook=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$probe/.cortex/settings.local.json")
    jq -nc --arg s "$skill" '{hook_event_name: "PreToolUse", tool_name: "skill", tool_input: {command: $s}}' | "$hook"
    jq -nc --arg s "$skill" '{type: "assistant", message: {role: "assistant", model: "stub", content: [{type: "tool_use", id: "t1", name: "skill", input: {command: $s}}]}}'
else
    jq -nc '{type: "assistant", message: {role: "assistant", model: "stub", content: [{type: "text", text: "ok"}]}}'
fi
jq -nc '{type: "result", subtype: "success", num_turns: 1, usage: {}, modelUsage: {stub: {inputTokens: 10, outputTokens: 5}}}'
STUB
    chmod +x "$STUBS/cortex"
}

runsh() {
    run env "BORG_EVAL_REPO=${REPO_ROOT}" bash "$COPY/run.sh" --skip-model --skip-network
}

@test "cortex-skill-trigger: the committed recordings use the case ids live.sh writes" {
    for id in pane-fire pane-nofire; do
        [ -s "$COPY/recorded/stream-$id.jsonl" ]
        [ -f "$COPY/recorded/payloads/hooks-$id.jsonl" ]
    done
    [ ! -e "$COPY/recorded/stream-fire.jsonl" ]
}

@test "cortex-skill-trigger: run.sh passes the committed recordings and names the cases it has no recording for" {
    runsh
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  pane-fire"* ]] || false
    [[ "$output" == *"PASS  pane-nofire"* ]] || false
    [[ "$output" == *"SKIP  next-fire: no recording"* ]] || false
    [[ "$output" == *"0 fail"* ]] || false
}

@test "cortex-skill-trigger: live.sh --record then run.sh replays all four cases with no manual step" {
    rm -rf "$COPY/recorded"
    run env "PATH=$STUBS:$PATH" "TMPDIR=$BATS_TEST_TMPDIR" bash "$COPY/live.sh" --record "$COPY/recorded"
    [ "$status" -eq 0 ]
    for id in pane-fire pane-nofire next-fire next-nofire; do
        [ -s "$COPY/recorded/stream-$id.jsonl" ]
        [ -f "$COPY/recorded/payloads/hooks-$id.jsonl" ]
    done
    runsh
    [ "$status" -eq 0 ]
    for id in pane-fire pane-nofire next-fire next-nofire; do
        [[ "$output" == *"PASS  $id:"* ]] || false
    done
    [[ "$output" != *"SKIP"* ]] || false
    [[ "$output" == *"0 fail"* ]] || false
}

@test "cortex-skill-trigger: a recorded next-fire run that never fired the skill turns run.sh red" {
    cp "$COPY/recorded/stream-pane-nofire.jsonl" "$COPY/recorded/stream-next-fire.jsonl"
    runsh
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL  next-fire:"* ]] || false
}

@test "cortex-skill-trigger: a recorded next-nofire run that fired the skill turns run.sh red" {
    sed 's/"pane"/"borg-next"/' "$COPY/recorded/stream-pane-fire.jsonl" > "$COPY/recorded/stream-next-nofire.jsonl"
    runsh
    [ "$status" -ne 0 ]
    [[ "$output" == *"FAIL  next-nofire:"* ]] || false
}

@test "cortex-skill-trigger: run.sh fails when there is no recording at all" {
    rm -rf "$COPY/recorded"
    runsh
    [ "$status" -ne 0 ]
    [[ "$output" == *"no recording"* ]] || false
}
