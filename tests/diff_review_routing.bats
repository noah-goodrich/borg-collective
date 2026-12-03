#!/usr/bin/env bats
# PINNED WORDING: code-diff review goes to Claude Code's built-in /code-review skill. borg-reviewer keeps proposals,
# option sets and the Cortex side (Cortex has no /code-review); borg-verifier stays the pre-merge gate. bats cannot
# verify a model follows the prose; these pin that the routing text says it, in every place that routes a review.

ROOT="${BATS_TEST_DIRNAME}/.."
REVIEWER="$ROOT/agents/borg-reviewer.md"
VERIFIER="$ROOT/agents/borg-verifier.md"
ROUTING="$ROOT/docs/agent-routing.md"
CARD="$ROOT/hooks/borg-link-down.sh"
AGENT_GUARD="$ROOT/hooks/borg-agent-model-guard.sh"
WORKFLOW_GUARD="$ROOT/hooks/borg-workflow-model-guard.sh"
GATES="$ROOT/skills/borg-review/references/gates.md"

_description() { sed -n 's/^description: //p' "$REVIEWER" | head -1; }

@test "borg-reviewer description is narrowed to proposals, option sets and Cortex reviews" {
    local d
    d=$(_description)
    [[ "$d" == *"proposal"* ]] || false
    [[ "$d" == *"option-set"* ]] || false
    [[ "$d" == *"Cortex"* ]] || false
}

@test "borg-reviewer description sends code diffs to /code-review" {
    local d
    d=$(_description)
    [[ "$d" == *"/code-review"* ]] || false
    [[ "$d" == *"Not for a code diff"* ]] || false
}

@test "borg-reviewer body says a code diff or PR goes to /code-review, and keeps Cortex" {
    grep -qF 'code diff or PR' "$REVIEWER"
    grep -qF '/code-review' "$REVIEWER"
    grep -qF 'Cortex has no /code-review' "$REVIEWER"
}

@test "borg-reviewer keeps its read-only tool list (no Skill, no write tools)" {
    run sed -n 's/^tools: //p' "$REVIEWER"
    [[ "$output" == "Read, WebSearch, WebFetch, Grep, Glob" ]] || false
}

@test "routing guide: has a Diff review section naming /code-review and each context" {
    grep -qF '## Diff review' "$ROUTING"
    local sec
    sec=$(awk '/^## Diff review/{f=1;next} /^## /{f=0} f' "$ROUTING")
    [[ "$sec" == *'/code-review'* ]] || false
    [[ "$sec" == *'Queen'* ]] || false
    [[ "$sec" == *'nanoprobe'* ]] || false
    [[ "$sec" == *'Workflow'* ]] || false
    [[ "$sec" == *'Cortex'* ]] || false
    [[ "$sec" == *'Grant-skill: code-review'* ]] || false
    [[ "$sec" == *'borg-verifier'* ]] || false
}

@test "routing guide: the reviewer line and decision tree say proposal review, not diff review" {
    grep -qF 'independent blind review of a proposal or option set' "$ROUTING"
    ! grep -qF 'is it a blind adversarial review?' "$ROUTING"
    ! grep -qF 'Blind review or merge gate: ' "$ROUTING"
    grep -qF 'Blind proposal review: ' "$ROUTING"
}

@test "SessionStart card routes a diff to /code-review and the reviewer to proposals" {
    grep -qF '/code-review' "$CARD"
    ! grep -qF -- '-reviewer (blind review)' "$CARD"
}

@test "guard deny hints say blind proposal review and point diffs at /code-review (both hooks, same text)" {
    grep -qF 'borg-collective:borg-reviewer (blind proposal review' "$AGENT_GUARD"
    grep -qF 'borg-collective:borg-reviewer (blind proposal review' "$WORKFLOW_GUARD"
    ! grep -qF 'borg-reviewer (blind review)' "$AGENT_GUARD"
    ! grep -qF 'borg-reviewer (blind review)' "$WORKFLOW_GUARD"
    grep -qF '/code-review' "$AGENT_GUARD"
    grep -qF '/code-review' "$WORKFLOW_GUARD"
}

@test "gates: the blind-reviewer escalation is for a plan or option set, and a diff goes to /code-review" {
    grep -qF '/code-review' "$GATES"
}

@test "architecture docs describe the reviewer as proposal review" {
    ! grep -qF 'Blind adversarial review, arrives cold' "$ROOT/docs/architecture.md"
    grep -qF 'proposal' "$ROOT/docs/architecture.md"
    ! grep -qF 'blind adversarial review → borg-reviewer' "$ROOT/docs/orchestration-architecture.md"
    ! grep -qF 'Independent review/verdict subagent' "$ROOT/docs/agents/files.md"
}

@test "borg-verifier and /borg-verify are left alone (still the pre-merge gate, no /code-review pointer)" {
    ! grep -qF 'code-review' "$VERIFIER"
    ! grep -qF 'code-review' "$ROOT/skills/borg-verify/SKILL.md"
}
