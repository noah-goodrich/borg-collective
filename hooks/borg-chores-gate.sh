#!/usr/bin/env bash
# borg-chores-gate.sh — PreToolUse hook (Bash): the one-time stop. A nanoprobe's FIRST `git push` or `gh pr create`
# in a borg repository is denied once (exit 2, the reason on stderr) unless `borg chores run` ran; the retry passes.
#
# The decision is borg_core/chores/gate.py; this file is the thin wrapper. The cheap path is pure bash: a payload with
# none of `push`, ` pr ` (as in `gh pr create`; a bare `pr` would match `nanoprobe`), `chores`, or with no nanoprobe agent_type, exits before python starts. Main sessions carry no
# agent_type, so they never reach python. Every error allows (exit 0). Mode, read by the python from THIS process's
# environment: BORG_CHORES_GATE=0 is the kill switch, BORG_CHORES_GATE=dry logs what it would stop and never denies.
# Tests: tests/chores_gate.bats, borg_core/chores/test_gate.py.

[[ "${BORG_CHORES_GATE:-}" == "0" ]] && exit 0

INPUT=""
IFS= read -r -d "" INPUT || true
[[ "$INPUT" == *borg-nanoprobe* ]] || exit 0
[[ "$INPUT" == *push* || "$INPUT" == *" pr "* || "$INPUT" == *chores* ]] || exit 0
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
    python3 -m borg_core.chores.gate
rc=$?
[[ $rc -eq 2 ]] && exit 2
exit 0
