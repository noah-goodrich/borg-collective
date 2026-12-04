#!/usr/bin/env bash
# pre-commit-remind.sh — PreToolUse hook (Bash): a non-blocking reminder before a real `git commit` or `git push`.
# Emits additionalContext and exits 0. It NEVER blocks and prints nothing on any internal error (fail-open).
#
# Which commands count is decided by the parser in borg_core/chores/core.py (shlex tokens, so `git -C <p> commit`
# is found and `grep "git commit" f` is not). Per hooks/CLAUDE.md's language rule, the JSON read plus the parse is
# more than one helper process, so that part is ONE python3 call; the cheap path is pure bash: a payload that never
# says `git` never starts python.
#
# The wording follows the caller. A nanoprobe (payload agent_type `borg-collective:borg-nanoprobe` or the bare
# `borg-nanoprobe`, as in hooks/borg-nanoprobe-guard.sh) cannot run a skill, so its text names none: it asks for a
# diff tidy and `borg chores run`. Every other caller keeps /simplify (and /borg-assimilate on a commit with a plan).
# Tests: tests/pre_commit_remind.bats.

INPUT=$(cat 2>/dev/null) || INPUT=""
[[ "$INPUT" == *git* ]] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# borg_core: script-relative (checkout, symlinked install), then $BORG_ROOT, then the source tree `borg` runs from.
_hook_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || _hook_dir=""
_core_root=""
if [[ -n "$_hook_dir" && -d "$_hook_dir/../borg_core" ]]; then
    _core_root="$_hook_dir/.."
elif [[ -n "${BORG_ROOT:-}" && -d "$BORG_ROOT/borg_core" ]]; then
    _core_root="$BORG_ROOT"
else
    _borg_bin=$(command -v borg 2>/dev/null) || _borg_bin=""
    if [[ -n "$_borg_bin" ]]; then
        _borg_dir=$(python3 -I -c 'import os,sys; print(os.path.dirname(os.path.realpath(sys.argv[1])))' "$_borg_bin" 2>/dev/null) || _borg_dir=""
        [[ -n "$_borg_dir" && -d "$_borg_dir/borg_core" ]] && _core_root="$_borg_dir"
    fi
fi
[[ -n "$_core_root" ]] || exit 0

# One line out: <caller>TAB<kind>TAB<cwd>, or nothing. caller is nano|main; kind is commit|push.
_PARSE='
import json, sys
try:
    from borg_core.chores import core
    data = json.load(sys.stdin)
    command = data["tool_input"]["command"]
    if not isinstance(command, str):
        sys.exit(0)
    kinds = {i.kind for i in core.parse_commands(command)}
    if core.COMMIT in kinds and "--dry-run" not in command:
        kind = core.COMMIT
    elif core.PUSH in kinds:
        kind = core.PUSH
    else:
        sys.exit(0)
    nano = data.get("agent_type") in ("borg-collective:borg-nanoprobe", "borg-nanoprobe")
    cwd = data.get("cwd")
    cwd = cwd.replace("\t", " ").replace("\n", " ") if isinstance(cwd, str) else ""
    print("nano" if nano else "main", kind, cwd, sep="\t")
except Exception:
    sys.exit(0)
'
_LINE=$(printf '%s' "$INPUT" | PYTHONSAFEPATH=1 PYTHONPATH="$_core_root${PYTHONPATH:+:$PYTHONPATH}" \
    python3 -c "$_PARSE" 2>/dev/null) || _LINE=""
[[ -n "$_LINE" ]] || exit 0
IFS=$'\t' read -r _who _kind CWD <<<"$_LINE"
[[ "$_who" == nano || "$_who" == main ]] || exit 0
[[ "$_kind" == commit || "$_kind" == push ]] || exit 0

# The jq read below is the only other process; without jq nothing can be emitted, so say nothing.
command -v jq >/dev/null 2>&1 || exit 0

# >>> plan-resolve.sh: the shared plan resolver; build-plugin.sh inlines the lib here
_borg_plan_dir="${BASH_SOURCE[0]%/*}"
[[ "$_borg_plan_dir" == "${BASH_SOURCE[0]}" ]] && _borg_plan_dir=.
_borg_plan_lib="$_borg_plan_dir/../lib/plan-resolve.sh"
[[ -f "$_borg_plan_lib" ]] || _borg_plan_lib="${HOME}/.claude/lib/plan-resolve.sh"
# shellcheck source=../lib/plan-resolve.sh
if [[ -f "$_borg_plan_lib" ]]; then source "$_borg_plan_lib" 2>/dev/null || true; fi
# <<< plan-resolve.sh

if [[ "$_who" == nano ]]; then
    MSG="CHORES REMINDER: after your last edit and before you ${_kind}, re-read your whole branch diff and tidy it, then run \`borg chores run\` and fix the stale mentions it lists. Skip this for a docs-only change or a \"fix findings only\" brief."
elif [[ "$_kind" == push ]]; then
    MSG="WORKFLOW REMINDER: About to push. Have you run /simplify on the changed code this session? If yes, proceed. If not, run /simplify first — it catches reuse and quality issues before they land on the remote."
else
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
fi

jq -n --arg msg "$MSG" '{
    "hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "additionalContext": $msg
    }
}' 2>/dev/null
exit 0
