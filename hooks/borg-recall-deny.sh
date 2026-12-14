#!/usr/bin/env bash
# borg-recall-deny.sh — PreToolUse hook (Bash|Grep|Glob|Read): a main session may not read past transcripts by hand.
# It denies (exit 2, reason on stderr) a call naming ~/.claude/projects/**.jsonl or the transcript archive dir, and the
# reason carries the exact `borg recall "<terms>"` and `borg recall show <pointer>` commands. Subagents (any payload with
# an agent_type) and commands whose first word is borg or drone pass. The decision is borg_core/recall/deny.py; this
# file is the thin wrapper, with a pure-bash cheap path: a payload whose tool_input names neither `projects` nor
# `transcripts`, or that carries an agent_type, exits before python starts. Every main-session payload carries
# transcript_path (under ~/.claude/projects) and often cwd, so the check first cuts those two string values out of the
# payload (cwd stays for Grep and Glob, whose search with no path runs in the cwd). Cutting only removes text, so a
# payload this cannot parse is tested whole and reaches python. Every error allows (exit 0).
# BORG_RECALL_DENY=0, read ONLY from this process's environment (set when the session launched), turns the deny into a
# logged `deny` event with override:true. It is never parsed from the command text.
# Tests: tests/recall_deny.bats, borg_core/recall/test_deny.py.

INPUT=""
IFS= read -r -d "" INPUT || true
[[ "$INPUT" == *'"agent_type"'* ]] && exit 0

# _cut_string_value <key>: remove every `"key": "value"` pair (a JSON string value) from $SCAN.
_cut_string_value() {
    local re='"'"$1"'"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"'
    while [[ "$SCAN" =~ $re ]]; do
        SCAN="${SCAN/"${BASH_REMATCH[0]}"/}"
    done
}
SCAN="$INPUT"
_cut_string_value transcript_path
_search_tool_re='"tool_name"[[:space:]]*:[[:space:]]*"(Grep|Glob)"'
[[ "$SCAN" =~ $_search_tool_re ]] || _cut_string_value cwd
[[ "$SCAN" == *projects* || "$SCAN" == *transcripts* ]] || exit 0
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

printf '%s' "$INPUT" | PYTHONSAFEPATH=1 PYTHONPATH="$_core_root${PYTHONPATH:+:$PYTHONPATH}" \
    python3 -m borg_core.recall.deny
rc=$?
[[ $rc -eq 2 ]] && exit 2
exit 0
