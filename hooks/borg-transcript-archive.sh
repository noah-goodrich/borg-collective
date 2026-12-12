#!/usr/bin/env bash
# borg-transcript-archive.sh -- Claude Code SessionStart, PreCompact and SessionEnd hook (past-session recall, R1a).
# Starts the transcript archive sweep (borg_core/recall/archive.py), then the catalog sync (borg_core/recall/sync.py),
# DETACHED and returns at once: SessionEnd has a 1.5 s budget and SessionStart must not wait on a walk of
# ~/.claude/projects. A THIN WRAPPER: the sweep and the sync are Python.
#
# SILENT AND FAIL-OPEN: a plugin hook fires in every session on the machine (intended here), so with no python3, no
# borg_core, or BORG_TRANSCRIPT_ARCHIVE=0 this prints nothing and exits 0. The Python's own output (including an
# EXDEV message; --quiet drops the success line, so the log only ever holds errors) goes to recall-archive.log in the
# state root, not to the session. No `set -e`: every path exits 0.
# Copied by build-plugin.sh WITHOUT the "borg on PATH" guard: it finds borg_core the way borg-arrival-brief.sh does.

PATH="${PATH:+$PATH:}${HOME}/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin"
export PATH

[ "${BORG_TRANSCRIPT_ARCHIVE:-1}" = "0" ] && exit 0
[ "${BORG_NO_SESSION_HOOKS:-}" = "1" ] && exit 0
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
        _borg_dir=$(python3 -I -c 'import os,sys; print(os.path.dirname(os.path.realpath(sys.argv[1])))' "$_borg_bin" 2>/dev/null)
        [ -d "$_borg_dir/borg_core" ] && _core_root="$_borg_dir"
    fi
fi
[ -n "$_core_root" ] || exit 0

_state="${XDG_STATE_HOME:-$HOME/.local/state}/borg"
mkdir -p "$_state" 2>/dev/null || exit 0
_log="$_state/recall-archive.log"
# One generation of rotation at 1 MiB, like _borg_rotate_log (an unfixed EXDEV adds a line per session).
[ -f "$_log" ] && [ "$(wc -c <"$_log" 2>/dev/null || echo 0)" -ge 1048576 ] && mv -f "$_log" "$_log.1" 2>/dev/null

# Detached: stdin from /dev/null and every fd redirected, so the harness does not wait on the child. The brace group
# opens the log with stderr already silenced (a bare `>> file 2>/dev/null` leaks a redirect-open error). The catalog sync
# (borg_core/recall/sync.py, R2a) runs AFTER the sweep in the same detached subshell, so it sees the links the sweep
# just made; it runs even when the sweep failed (`;`), because the archive it reads already holds earlier links.
{
    (
        export PYTHONSAFEPATH=1 PYTHONPATH="$_core_root${PYTHONPATH:+:$PYTHONPATH}"
        python3 -m borg_core.recall.archive --quiet
        python3 -m borg_core.recall.sync --quiet
    ) </dev/null >>"$_log" 2>&1 &
} >/dev/null 2>&1
exit 0
