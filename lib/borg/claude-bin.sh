#!/usr/bin/env bash
# claude-bin.sh -- resolve an ABSOLUTE path to the claude binary, for jobs that run under launchd.
#
# launchd hands jobs a minimal PATH that omits $HOME/.local/bin (where the native installer puts
# claude), so a bare `claude` is not reliably resolvable there. Source this file and call
# borg_resolve_claude_bin; on success BORG_CLAUDE_BIN is exported as an absolute path.
#
# Order: an executable absolute BORG_CLAUDE_BIN override, then `command -v claude` on PATH, then
# the well-known install dirs (BORG_CLAUDE_SEARCH_DIRS, colon separated, overrides the default list).
# Returns 1 and leaves BORG_CLAUDE_BIN unset when nothing is found. Bash 3.2 safe; never exits.

borg_resolve_claude_bin() {
    local _cand _dir _dirs _rest
    if [ -n "${BORG_CLAUDE_BIN:-}" ] && [ "${BORG_CLAUDE_BIN#/}" != "$BORG_CLAUDE_BIN" ] \
        && [ -x "$BORG_CLAUDE_BIN" ] && [ ! -d "$BORG_CLAUDE_BIN" ]; then
        export BORG_CLAUDE_BIN
        return 0
    fi
    _cand="$(command -v claude 2>/dev/null || true)"
    if [ -n "$_cand" ] && [ "${_cand#/}" != "$_cand" ] && [ -x "$_cand" ]; then
        BORG_CLAUDE_BIN="$_cand"
        export BORG_CLAUDE_BIN
        return 0
    fi
    _dirs="${BORG_CLAUDE_SEARCH_DIRS:-${HOME:-}/.local/bin:/opt/homebrew/bin:/usr/local/bin}"
    # Split on ":" with parameter expansion, not IFS word-splitting: zsh does not split unquoted expansions.
    _rest="$_dirs:"
    while [ -n "$_rest" ]; do
        _dir="${_rest%%:*}"
        _rest="${_rest#*:}"
        if [ -n "$_dir" ] && [ -x "$_dir/claude" ] && [ ! -d "$_dir/claude" ]; then
            BORG_CLAUDE_BIN="$_dir/claude"
            export BORG_CLAUDE_BIN
            return 0
        fi
    done
    unset BORG_CLAUDE_BIN
    return 1
}

# borg_abs_bin [NAME_OR_PATH] -- print the ABSOLUTE PHYSICAL path of the executable `command -v` finds for NAME_OR_PATH
# (default: claude). `command -v` hands back a relative path when PATH holds a relative entry or NAME_OR_PATH is
# relative, and a history record given a relative path drops its version; this makes the path absolute (directory
# resolved with pwd -P) so a harness can launch exactly that path. Prints nothing and returns 1 when nothing
# executable is found (a builtin or function has no file to run). Bash 3.2 safe.
borg_abs_bin() {
    local _p _d
    _p="$(command -v "${1:-claude}" 2>/dev/null)" || return 1
    [ -n "$_p" ] && [ -f "$_p" ] && [ -x "$_p" ] || return 1
    case "$_p" in
        */*) _d="${_p%/*}"; [ -n "$_d" ] || _d=/ ;;
        *) _d=. ;;
    esac
    _d="$(cd "$_d" 2>/dev/null && pwd -P)" || return 1
    printf '%s/%s\n' "${_d%/}" "${_p##*/}"
}

# ── the eval harnesses' ONE launch path ──────────────────────────────────────────────────────────────────────────────
# Every harness that spends a model run launches claude through borg_claude_launch, so the binary and its version are
# decided once, at the launch, in one place:
#   CLAUDE_BIN          the one absolute physical path of the claude to launch (borg_claude_resolve sets it once).
#   CLAUDE_RAN          that path once a launch has started, else empty: a record written before any launch (a
#                       preflight abort, a failed sandbox) names no binary and so carries no version.
#   CLAUDE_RAN_VERSION  `--version` of CLAUDE_BIN, read from the resolved binary immediately BEFORE the launch. An
#                       auto-update during a sweep changes what `claude --version` says later, never what this says
#                       about the run that already started. Empty when the binary printed no version.
# A record then passes `${CLAUDE_RAN:+--cli-version="$CLAUDE_RAN_VERSION"}` (one word: bash 3.2 drops an empty quoted
# argument inside ${:+ }): the flag is present exactly when claude was launched, and its value is the launch-time
# version. These are initialised here so a script under `set -u` that
# reads $CLAUDE_BIN before resolving anything (a hand-run worker) sees an empty string, not an unbound variable.
CLAUDE_BIN="${CLAUDE_BIN:-}"
CLAUDE_RAN=""
CLAUDE_RAN_VERSION=""

# borg_claude_resolve [NAME_OR_PATH] -- set CLAUDE_BIN to the absolute physical path of NAME_OR_PATH (default claude)
# and return 0, or return 1 and leave CLAUDE_BIN empty when nothing executable is found. Called without an argument it
# keeps a CLAUDE_BIN that is already an executable absolute path (a parent harness resolved it once and exported it).
borg_claude_resolve() {
    if [ $# -eq 0 ] && [ -n "$CLAUDE_BIN" ] && [ "${CLAUDE_BIN#/}" != "$CLAUDE_BIN" ] && [ -x "$CLAUDE_BIN" ]; then
        return 0
    fi
    CLAUDE_BIN="$(borg_abs_bin "${1:-claude}")" || { CLAUDE_BIN=""; return 1; }
}

_BORG_SYS_PATH=/usr/bin:/bin:/usr/sbin:/sbin
_borg_cv_tick() {
    PATH="$_BORG_SYS_PATH" sleep "${BORG_CLAUDE_VERSION_TICK:-0.05}" 2>/dev/null || PATH="$_BORG_SYS_PATH" sleep 1
}

# _borg_cv_watch DIR LIMIT BINARY -- the detached watchdog: run BINARY --version, wait for it by wall clock, and publish
# DIR/r (the version, or an empty line) atomically. $$ is the caller's pid. Job control is on only while the probe is
# started (it gets a process group of its own); a background shell that kept it on would stop on its first foreground
# `sleep` (SIGTTOU, with a terminal) and never answer.
_borg_cv_watch() {
    local _d="$1" _pid="" _end _v="" _timedout=0
    set +eE; trap - ERR
    trap '[ -z "$_pid" ] || kill -9 -- "-$_pid" 2>/dev/null; PATH="$_BORG_SYS_PATH" rm -rf "$_d"; exit 1' TERM
    set -m
    "$3" --version >"$_d/o" 2>/dev/null </dev/null &
    _pid=$!
    set +m
    _end=$((SECONDS + $2 + 1))
    while kill -0 "$_pid" 2>/dev/null; do
        if [ "$SECONDS" -ge "$_end" ]; then
            _timedout=1
            kill -9 "$_pid" 2>/dev/null || true
            break
        fi
        if ! kill -0 "$$" 2>/dev/null; then
            kill -9 -- "-$_pid" "$_pid" 2>/dev/null || true
            PATH="$_BORG_SYS_PATH" rm -rf "$_d"
            exit 1
        fi
        _borg_cv_tick
    done
    kill -9 -- "-$_pid" 2>/dev/null || true
    if [ "$_timedout" = 0 ]; then
        IFS= read -r _v < "$_d/o" || true
        _v="${_v%% *}"
        case "$_v" in [0-9]*) ;; *) _v="" ;; esac
    fi
    printf '%s\n' "$_v" > "$_d/w"
    PATH="$_BORG_SYS_PATH" mv "$_d/w" "$_d/r"
}

# _borg_claude_version_run BINARY -- sets _BORG_CLAUDE_VERSION to the version, or to "" (see borg_claude_version).
_borg_claude_version_run() {
    local _d _out="" _end _limit="${BORG_CLAUDE_VERSION_TIMEOUT:-20}"
    _BORG_CLAUDE_VERSION=""
    [ -n "${BASH_VERSION:-}" ] || return 0
    case "$_limit" in ''|*[!0-9]*) _limit=20 ;; esac
    _limit="${_limit#"${_limit%%[!0]*}"}"
    [ -n "$_limit" ] || _limit=20
    _d="$(PATH="$_BORG_SYS_PATH" mktemp -d 2>/dev/null)" || return 0
    ( _borg_cv_watch "$_d" "$_limit" "${1:-$CLAUDE_BIN}" </dev/null >/dev/null 2>&1 & )
    _end=$((SECONDS + _limit + 3))
    until [ -e "$_d/r" ] || [ "$SECONDS" -ge "$_end" ]; do
        _borg_cv_tick
    done
    if [ -e "$_d/r" ]; then
        IFS= read -r _out < "$_d/r" || true
        _BORG_CLAUDE_VERSION="$_out"
    fi
    PATH="$_BORG_SYS_PATH" rm -rf "$_d"
    return 0
}

# borg_claude_version [BINARY] -- print the first `--version` token (e.g. 2.1.300) of BINARY (default CLAUDE_BIN), or
# nothing when it prints no version or does not finish in time (BORG_CLAUDE_VERSION_TIMEOUT seconds, default 20: an
# unattended sweep must not hang on a blocked --version before the paid run). The timeout is read as base-10 digits; an
# empty, non-numeric or zero value means the default. Returns 0 either way. Bash is the supported caller: under zsh (no
# `set -m` in a script) the probe does not run and the version is empty. No external command runs under the caller's
# PATH (a launch may run under a PATH of a few directories, the lifecycle harness's sandbox PATH has no head, awk or
# sleep, and a version that silently came back empty would record null): the helpers run with PATH set to the system
# directories for that one command (`command -p` would do, but bash 3.2 ends a background function that calls it). The
# caller's shell state is never touched: no trap, job-control flag, job or `$!` of the caller is read or written,
# because the probe runs under a detached watchdog, a subshell of its own (`( ... & )`, so not a job of the caller)
# that holds the job control, the probe, the deadline and the temp directory. The caller only polls for the watchdog's
# result file every BORG_CLAUDE_VERSION_TICK seconds (default 0.05; a tick `sleep` cannot take falls back to one
# second). The deadline is wall-clock ($SECONDS, whole seconds, so it falls between N and N+1 seconds after the start)
# and the caller gives up on its own at N+3, whatever the watchdog does, so a probe that leaves its process group or
# ignores a kill cannot hold the caller. At the deadline, and when the probe has exited, the watchdog kills the probe's
# group (a descendant that holds nothing open is not left behind), and at the deadline the probe's pid too. Only a
# probe that did not finish in time reads as no version: a probe that printed a version and then died of a signal still
# has it. The watchdog also watches the caller: once the caller is gone (an INT or TERM that ended it, even SIGKILL) it
# kills the probe and removes the temp directory within one tick, so nothing is left running. Once the probe has
# exited the watchdog stops watching the caller, so a caller SIGKILLed before its own `rm -rf` (up to one caller tick,
# a second with the sleep fallback) leaves the temp directory behind; no process is left. The watchdog clears the
# caller's `set -e`, `set -E` and ERR trap on entry; it still inherits the caller's other shell options and traps.
# The watchdog holds no stdout of the caller, so a `$( )` caller does not wait for it.
borg_claude_version() {
    _borg_claude_version_run "$@"
    [ -z "$_BORG_CLAUDE_VERSION" ] || printf '%s\n' "$_BORG_CLAUDE_VERSION"
    return 0
}

# borg_claude_launch [--cwd DIR] [--env ARG]... ARGS... -- run `$CLAUDE_BIN ARGS...` (resolving it first when no one
# has), recording CLAUDE_RAN and CLAUDE_RAN_VERSION in THIS shell before the run starts. Returns claude's exit status,
# 127 when no claude is found, 126 when --cwd names a directory it cannot enter (no claude started, so nothing is
# recorded). Environment prefixes and redirections on the call apply to claude. Call it in the main shell, never inside
# $( ) or a pipeline or ( ): those would drop the state this function exists to record. --cwd runs claude from DIR
# (the helper does the cd in its own subshell). Each --env ARG is one word of an `env` command line put in front of
# claude (NAME=VALUE, or `-u` then `--env NAME` to unset one), for a harness that scrubs or sets the environment of
# the run; the version is read before any of it applies.
borg_claude_launch() {
    local _cwd="" _env=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --cwd) _cwd="$2"; shift 2 ;;
            --env) _env+=("$2"); shift 2 ;;
            *) break ;;
        esac
    done
    borg_claude_resolve || return 127
    if [ -n "$_cwd" ] && ! ( CDPATH= cd -- "$_cwd" ) >/dev/null 2>&1; then
        printf 'borg_claude_launch: cannot enter %s\n' "$_cwd" >&2
        return 126
    fi
    _borg_claude_version_run "$CLAUDE_BIN"
    CLAUDE_RAN_VERSION="$_BORG_CLAUDE_VERSION"
    CLAUDE_RAN="$CLAUDE_BIN"
    ( [ -z "$_cwd" ] || CDPATH= cd -- "$_cwd" || exit 126
      if [ ${#_env[@]} -gt 0 ]; then exec env "${_env[@]}" "$CLAUDE_BIN" "$@"; fi
      exec "$CLAUDE_BIN" "$@" )
}
