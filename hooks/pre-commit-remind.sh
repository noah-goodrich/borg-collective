#!/usr/bin/env bash
# pre-commit-remind.sh — PreToolUse hook: nudge to run /simplify and /borg-assimilate before commit
# Fires on all Bash tool calls. Emits additionalContext reminder when command is git commit.
# Always exits 0 — reminder only, never blocks.

set -euo pipefail

# >>> plan-resolve.sh: the shared plan resolver; build-plugin.sh inlines the lib here
_borg_plan_dir="${BASH_SOURCE[0]%/*}"
[[ "$_borg_plan_dir" == "${BASH_SOURCE[0]}" ]] && _borg_plan_dir=.
_borg_plan_lib="$_borg_plan_dir/../lib/plan-resolve.sh"
[[ -f "$_borg_plan_lib" ]] || _borg_plan_lib="${HOME}/.claude/lib/plan-resolve.sh"
# shellcheck source=../lib/plan-resolve.sh
if [[ -f "$_borg_plan_lib" ]]; then source "$_borg_plan_lib" 2>/dev/null || true; fi
# <<< plan-resolve.sh

INPUT=$(cat /dev/stdin 2>/dev/null || true)
COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null || echo "")
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // ""' 2>/dev/null || echo "")

case "$COMMAND" in
    *"git commit"*)
        case "$COMMAND" in
            *"--dry-run"*) exit 0 ;;
        esac
        MSG="WORKFLOW REMINDER: About to commit. Have you run /simplify on the changed code this session? If yes, proceed. If not, run /simplify first — it catches reuse and quality issues before they land in git history."
        # The plan, as the shared resolver sees it: a linked worktree without its own link still has the branch's
        # copy of the in-flight directive, and a finished (assimilated) link is no plan. Without the lib, the root file.
        _plan_file="$CWD/PROJECT_PLAN.md"
        if declare -F _borg_plan_resolve >/dev/null; then
            _plan_file=""
            [[ -n "$CWD" ]] && { _plan_file=$(_borg_plan_resolve "$CWD") || _plan_file=""; }
        fi
        if [[ -n "$CWD" && -n "$_plan_file" && -f "$_plan_file" ]]; then
            MSG="$MSG Also: have you run /borg-assimilate to verify acceptance criteria are met?"
        fi
        jq -n --arg msg "$MSG" '{
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "additionalContext": $msg
            }
        }'
        ;;
esac

exit 0
