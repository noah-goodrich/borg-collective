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

# borg_claude_version [BINARY] -- print the first `--version` token (e.g. 2.1.300) of BINARY (default CLAUDE_BIN), or
# nothing when it prints no version or does not finish within BORG_CLAUDE_VERSION_TIMEOUT seconds (default 20: an
# unattended sweep must not hang on a blocked --version before the paid run). The timeout is read as base-10 digits;
# an empty, non-numeric or zero value means the default. Returns 0 either way. No external command runs under the
# caller's PATH (a launch may run under a PATH of a few directories, the lifecycle harness's sandbox PATH has no head,
# awk or sleep, and a version that silently came back empty would record null): the helpers are `command -p`, which
# looks in the system default PATH. The probe writes to a temp file, not a pipe, so nothing the probe leaves running can
# hold the read open. It runs as a background job of the calling shell in its own process group (set -m), and the
# caller polls it every 50 ms instead of waiting on it: the deadline is the caller's own count, so a probe that leaves
# its group, or one a kill does not stop, cannot hold the caller past the deadline. There is no timer process. At the
# deadline, and when the probe has exited, the probe's group is killed (a descendant that holds nothing open is not
# left behind), and at the deadline the probe's pid too. Only a probe that did not finish in time reads as no version:
# a probe that printed a version and then died of a signal still has it. On INT or TERM the probe is killed, the temp
# file removed, the caller's own traps and job-control setting put back and the signal sent again, so it takes
# effect as the caller set it up. Called through $( ) the signal reaches the parent shell only, which the subshell
# cannot see: the probe is then still stopped by the deadline. borg_claude_launch calls the probe directly.
_borg_cv_restore() {
    trap - INT TERM
    eval "$_oint"
    eval "$_oterm"
    [ "$_mon" = 1 ] || set +m
}

_borg_cv_interrupt() {
    [ -z "$_pid" ] || kill -9 -- "-$_pid" "$_pid" 2>/dev/null || true
    command -p rm -f "$_tmp"
    _borg_cv_restore
    kill -s "$1" "$$"
}

# _borg_claude_version_run BINARY -- sets _BORG_CLAUDE_VERSION to the version, or to "" (see borg_claude_version).
_borg_claude_version_run() {
    local _tmp _out="" _pid="" _n=0 _timedout=0 _mon=0 _oint _oterm _limit="${BORG_CLAUDE_VERSION_TIMEOUT:-20}"
    _BORG_CLAUDE_VERSION=""
    case "$_limit" in ''|*[!0-9]*) _limit=20 ;; esac
    _limit="${_limit#"${_limit%%[!0]*}"}"
    [ -n "$_limit" ] || _limit=20
    _tmp="$(command -p mktemp 2>/dev/null)" || return 0
    case $- in *m*) _mon=1 ;; esac
    _oint="$(trap -p INT)"
    _oterm="$(trap -p TERM)"
    {
        set -m
        trap '_borg_cv_interrupt INT' INT
        trap '_borg_cv_interrupt TERM' TERM
        "${1:-$CLAUDE_BIN}" --version >"$_tmp" 2>/dev/null </dev/null &
        _pid=$!
        while kill -0 "$_pid"; do
            if [ "$_n" -ge $((_limit * 20)) ]; then
                _timedout=1
                kill -9 "$_pid" || true
                break
            fi
            _n=$((_n + 1))
            command -p sleep 0.05
        done
        kill -9 -- "-$_pid" || true
        [ "$_timedout" = 1 ] || wait "$_pid" || true
        if [ "$_timedout" = 0 ]; then
            IFS= read -r _out < "$_tmp" || true
            _out="${_out%% *}"
            case "$_out" in [0-9]*) _BORG_CLAUDE_VERSION="$_out" ;; esac
        fi
        _borg_cv_restore
    } 2>/dev/null
    command -p rm -f "$_tmp"
    return 0
}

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
