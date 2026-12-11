#!/usr/bin/env bash
# borg-cold-return-guard.sh -- Claude Code UserPromptSubmit hook. Holds (exit 2) the first prompt of a session whose
# prompt cache went cold (last call over 1 hour ago) and whose context is large, because sending it rewrites the whole
# context at the cache-write price. A THIN WRAPPER, per hooks/CLAUDE.md's language rule: JSON plus transcript string work
# is more than one helper process, so the body is Python 3 stdlib (borg_core/spend/cold_guard_hook.py, decision in
# borg_core/spend/cold_guard.py). Directive: docs/plans/directives/2026-12-11-session-spend-cold-return-guard.md.
#
# FAIL-OPEN: it fires on every prompt of every session on the machine, so with no python3, no borg_core, or any error it
# exits 0. The ONLY non-zero exit is the Python half's deliberate 2; every other status, a crash included, becomes 0.
# BORG_COLD_GUARD=0 disables it. Copied by build-plugin.sh WITHOUT the "borg on PATH" guard: it finds borg_core itself.

PATH="${PATH:+$PATH:}${HOME}/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin"
export PATH

[ "${BORG_COLD_GUARD:-}" = "0" ] && exit 0
[ "${BORG_NO_SESSION_HOOKS:-}" = "1" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# borg_core: script-relative (checkout, symlinked install), then $BORG_ROOT, then the source tree `borg` runs from.
_hook_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || _hook_dir=""
_core_root=""
if [ -n "$_hook_dir" ] && [ -d "$_hook_dir/../borg_core" ]; then
    _core_root="$_hook_dir/.."
elif [ -n "${BORG_ROOT:-}" ] && [ -d "$BORG_ROOT/borg_core" ]; then
    _core_root="$BORG_ROOT"
else
    _borg_bin=$(command -v borg 2>/dev/null) || _borg_bin=""
    if [ -n "$_borg_bin" ]; then
        _borg_dir=$(python3 -I -c 'import os,sys; print(os.path.dirname(os.path.realpath(sys.argv[1])))' "$_borg_bin" 2>/dev/null)
        [ -d "$_borg_dir/borg_core" ] && _core_root="$_borg_dir"
    fi
fi
[ -n "$_core_root" ] || exit 0

PYTHONSAFEPATH=1 PYTHONPATH="$_core_root${PYTHONPATH:+:$PYTHONPATH}" \
    python3 -m borg_core.spend.cold_guard_hook
[ "$?" -eq 2 ] && exit 2
exit 0
