#!/usr/bin/env bash
# borg-recall-retro.sh -- Claude Code Stop hook (R2d of the past-session recall directive). At turn end, when this
# session's own recall misses (<state>/recall-eval/misses.jsonl) have no retro yet, it prints one short non-blocking
# systemMessage naming how many are pending and `borg recall retro pending --briefs`. When the checkout it runs from is
# behind origin/main (local refs, no fetch), the note leads with one line saying so. It never blocks the stop and never
# orders a spawn; retros run when a person or the Queen picks them up. A THIN WRAPPER, per hooks/CLAUDE.md's language
# rule: the body is Python 3 stdlib (borg_core/recall/retro.py).
# Directive: docs/plans/directives/2026-12-10-past-session-recall-catalog.md.
#
# FAIL-OPEN AND QUIET: with no python3, no borg_core, no miss, or any error, this prints nothing and exits 0. It fires
# in every session on the machine and the cheap bash path exits before python unless the misses log is non-empty AND
# mentions this payload's session_id.
# BORG_RECALL_RETRO=0 disables it; headless sdk-* entrypoints and BORG_NO_SESSION_HOOKS=1 are exempt.
# Copied by build-plugin.sh WITHOUT the "borg on PATH" guard: it finds borg_core the way borg-decision-gate.sh does.

PATH="${PATH:+$PATH:}${HOME}/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin"
export PATH

[ "${BORG_NO_SESSION_HOOKS:-}" = "1" ] && exit 0
[ "${BORG_RECALL_RETRO:-}" = "0" ] && exit 0
case "${CLAUDE_CODE_ENTRYPOINT:-}" in
    sdk-*) exit 0 ;;
esac

_state="${XDG_STATE_HOME:-$HOME/.local/state}/borg"
[ -s "$_state/recall-eval/misses.jsonl" ] || exit 0

# Bash-only fast path: once any miss exists, most Stops belong to a session with none. Pull the payload's session_id and
# grep the misses file for it as a fixed string; absent means nothing to retro, so exit before python starts. If jq is
# missing or the id cannot be read, fall through to python (fail-open: the cost is one python start, never a lost note).
_input=$(cat 2>/dev/null) || _input=""
if command -v jq >/dev/null 2>&1; then
    _sid=$(printf '%s' "$_input" | jq -r '.session_id // ""' 2>/dev/null) || _sid=""
    if [ -n "$_sid" ] && ! grep -qF -- "$_sid" "$_state/recall-eval/misses.jsonl" 2>/dev/null; then
        exit 0
    fi
fi
command -v python3 >/dev/null 2>&1 || exit 0

_hook_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || _hook_dir=""
_core_root=""
if [ -n "$_hook_dir" ] && [ -d "$_hook_dir/../borg_core" ]; then
    _core_root="$_hook_dir/.."
elif [ -n "${BORG_ROOT:-}" ] && [ -d "$BORG_ROOT/borg_core" ]; then
    _core_root="$BORG_ROOT"
else
    _borg_bin=$(command -v borg 2>/dev/null) || _borg_bin=""
    if [ -n "$_borg_bin" ]; then
        _borg_dir=$(python3 -I -c 'import os,sys; print(os.path.dirname(os.path.realpath(sys.argv[1])))' \
            "$_borg_bin" 2>/dev/null)
        [ -d "$_borg_dir/borg_core" ] && _core_root="$_borg_dir"
    fi
fi
[ -n "$_core_root" ] || exit 0

# BORG_ROOT names the checkout the code runs from, so the freshness check reads that one and not another clone.
BORG_ROOT="$_core_root" PYTHONSAFEPATH=1 PYTHONPATH="$_core_root${PYTHONPATH:+:$PYTHONPATH}" \
    python3 -m borg_core.recall.retro hook 2>/dev/null <<<"$_input"
exit 0
