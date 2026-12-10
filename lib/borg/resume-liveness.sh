#!/usr/bin/env bash
# resume-liveness.sh -- liveness detector for borg-resume (slice S10).
#
# Sourced by the watcher (lib/borg/resume-watch.sh) after resume-paths.sh, resume-classify.sh, resume-inventory.sh
# and the watcher itself; it uses the watcher's _rw_* helpers. Bash 3.2 safe. Functions only.
#
#   borg_resume_liveness_pass   called once per watcher pass, after the hook fold and the transcript scan.
#
# What it does, per session with a registry row touched inside the scan window:
#   1. Fold the session's events into an END STATE: open | deliberate | closed. A `via=mark_closed` session_end is
#      STICKY (lib/borg/resume-close.sh): a later session_end `other` or a trailing stop_failure written by the dying
#      claude does not override it; only a later session_start clears it. session_end with reason prompt_input_exit,
#      clear or logout is a deliberate end too. For a deliberate or closed session every not-yet-injected record is
#      cancelled (reason deliberate_end), whichever detector made it.
#   2. Derive OPEN WORK from the transcript tail: the last meaningful record is not a clean turn close and not an
#      interrupt marker (a synthetic error counts as open work even with a turn_duration after it, but the scan owns
#      that scope, so liveness adds nothing there), or an unfinished non-interrupted agent / workflow (S5 inventory).
#   3. Look for POSITIVE evidence of death, never mere silence: the registry claude_pid is gone or alive with a
#      different start time (pid reuse); or, with no pid facts, the pane bound by @borg_sid is at a shell. Unknown
#      (no facts, tmux answers nothing, conflicting panes) creates nothing. Container sessions are
#      never declared dead (U9 container identity is unestablished; S3 must record it): verdict unknown.
#   4. Create ONE record per (session, scope) through the watcher's own _rw_ingest, so the evidence-uuid idempotency
#      key holds. Dead plus open work is class process_death, resume_at = now + BORG_RESUME_LIVENESS_GRACE_SEC (300),
#      with an early notice (outbox line in notify.jsonl) carrying the cancel hint at minute 0. Causes: crash (pane
#      at a shell), pane_closed (D4), reboot (D1: staged BORG_RESUME_REBOOT_PER_HOUR=3 per hour, orchestrator first,
#      record and schedule only), tmux_down and container_down (notify_only). A session that is alive again before
#      its liveness-only record fires cancels it (reason recovered).
#   5. Workflows: manifest without result, journal `started` without `result`, journal idle
#      BORG_RESUME_WF_IDLE_SEC (300) with an owner proven dead -> workflow:<run> record; or the owner's transcript
#      ends in a rate_limit synthetic error -> a workflow:<run> usage_limit record (resume at the reset).
#   6. No stall watchdog here (RECONCILE-6): the S9 gate owns confirmed -> stalled (directive S9), using the shared
#      "moving" rule in resume-shared.sh. A process_death record is never injected by the gate; it is handed to the
#      S11 relaunch hook point (borg_resume_relaunch_hook) and defers with no_pane until then.
#
# Notices: ONE per session per detection, appended to $(borg_resume_dir)/notify.jsonl (bounded) AND delivered host-side
# via _borg_osa_notify. Not here: relaunch (S11), the gate and injection (S9), launchd (S12).
#
# Env stubs for tests: BORG_RESUME_PANES_CMD (list-panes lines), BORG_RESUME_TMUX_CMD, BORG_RESUME_NOTIFY_CMD,
# BORG_RESUME_BOOT_EPOCH, BORG_RESUME_PS_CMD (prints "pid ppid comm" lines for the process tree). Tuning: BORG_RESUME_LIVENESS_GRACE_SEC, BORG_RESUME_REBOOT_PER_HOUR, BORG_RESUME_WF_IDLE_SEC,
# BORG_RESUME_NOTIFY_KEEP (200).

# shellcheck disable=SC2016,SC2154
_RL_SHELL_RE='^-?(zsh|bash|sh|fish|dash|ksh|tcsh)$'
_rl_panes_loaded=0
_rl_panes_rc=1
_rl_panes_out=""
_rl_reboot_new=0
_rl_new_n=0
_rl_new_resume=0
_rl_new_cause=""
_rl_new_ra=""

_rl_log() { _rw_log "liveness: $*"; }

# Notices go through the ONE shared path (resume-shared.sh: bounded notify.jsonl outbox + host delivery + dedup).
# shellcheck source=/dev/null
command -v borg_resume_notify >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/resume-shared.sh" 2>/dev/null

# Usage: _rl_notify <kind> <sid> <rid> <message> [key]
_rl_notify() { borg_resume_notify "$@"; }

_rl_int() { # <value> <default>
    case "$1" in "" | *[!0-9]*) printf '%s\n' "$2" ;; *) printf '%s\n' "$1" ;; esac
}

_rl_norm() { printf '%s' "$1" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'; }

# ---------------------------------------------------------------------------------------------
# end state (deliberate ends, sticky close)
# ---------------------------------------------------------------------------------------------

# Prints open | deliberate | closed. Events are folded in file order.
_rl_end_state() {
    local _ef _out
    _ef="$(borg_resume_events_file "$1")"
    [ -f "$_ef" ] || { printf 'open\n'; return 0; }
    _out="$(jq -R -n -r 'reduce (inputs | fromjson? | select(type == "object")) as $e ("open";
        if $e.ev == "session_start" then "open"
        elif $e.ev == "session_end" then
            (if $e.via == "mark_closed" then "closed"
             elif . == "closed" then "closed"
             elif ($e.reason | IN("prompt_input_exit", "clear", "logout")) then "deliberate"
             else . end)
        else . end)' "$_ef" 2>/dev/null)"
    printf '%s\n' "${_out:-open}"
}

# Cancel every not-yet-injected record of a session that ended deliberately.
_rl_cancel_ended() {
    local _sid="$1" _f _now
    _now="$(_rc_now)"
    for _f in "$(borg_resume_dir)"/pending/*.json; do
        [ -f "$_f" ] || continue
        [ "$(jq -r --arg s "$_sid" 'select(.sid == $s and (.state | IN("new", "scheduled", "deferred"))) | .rid' \
            "$_f" 2>/dev/null)" ] || continue
        _rw_update "$_f" --argjson now "$_now" '.state = "cancelled" | .reason = "deliberate_end"
            | .state_log += [["cancelled", $now, "deliberate_end"]]' || continue
        _rw_n_closed=$((_rw_n_closed + 1))
        _rl_log "cancelled ${_f##*/} (deliberate end) sid=$_sid"
    done
    return 0
}

# Cancel liveness-only records of a session that turned out to be alive (recovered inside the grace).
_rl_cancel_recovered() {
    local _sid="$1" _f _now
    _now="$(_rc_now)"
    for _f in "$(borg_resume_dir)"/pending/*.json; do
        [ -f "$_f" ] || continue
        [ "$(jq -r --arg s "$_sid" 'select(.sid == $s and (.state | IN("new", "scheduled", "deferred"))
            and (.detected_by == ["liveness"])) | .rid' "$_f" 2>/dev/null)" ] || continue
        _rw_update "$_f" --argjson now "$_now" '.state = "cancelled" | .reason = "recovered"
            | .state_log += [["cancelled", $now, "recovered"]]' || continue
        _rw_n_closed=$((_rw_n_closed + 1))
        _rl_log "cancelled ${_f##*/} (session alive again) sid=$_sid"
    done
    return 0
}

_rl_has_liveness_record() {
    local _f
    for _f in "$(borg_resume_dir)"/pending/*.json; do
        [ -f "$_f" ] || continue
        [ "$(jq -r --arg s "$1" 'select(.sid == $s and (.state | IN("new", "scheduled", "deferred"))
            and (.detected_by == ["liveness"])) | .rid' "$_f" 2>/dev/null)" ] && return 0
    done
    return 1
}

# ---------------------------------------------------------------------------------------------
# open work
# ---------------------------------------------------------------------------------------------

# Tail state of a transcript: open | clean | interrupt | error | none.
# The synthetic-error test comes BEFORE the clean-close test: an error followed by a turn_duration is not clean.
_rl_tail_state() {
    local _out _flag _rec
    [ -f "$1" ] || { printf 'none\n'; return 0; }
    _out="$(resume_last_meaningful_with_close "$1" 60 2>/dev/null)"
    [ -n "$_out" ] || { printf 'none\n'; return 0; }
    _flag="${_out%%$'\t'*}"
    _rec="${_out#*$'\t'}"
    if [ -n "$(resume_synthetic_error "$_rec" 2>/dev/null)" ]; then
        printf 'error\n'
    elif resume_record_is_interrupt "$_rec"; then
        printf 'interrupt\n'
    elif [ "$_flag" = true ]; then
        printf 'clean\n'
    elif printf '%s' "$_rec" | jq -e '.type == "assistant"
        and ([.message.content[]? | select(type == "object" and .type == "tool_use")] | length == 0)
        and .message.stop_reason == "end_turn"' >/dev/null 2>&1; then
        printf 'clean\n'
    else
        printf 'open\n'
    fi
}

# ---------------------------------------------------------------------------------------------
# evidence: processes, panes, docker
# ---------------------------------------------------------------------------------------------

_rl_lstart_epoch() {
    local _s
    _s="$(_rl_norm "$1")"
    [ -n "$_s" ] || return 1
    LC_ALL=C date -j -f '%a %b %e %T %Y' "$_s" +%s 2>/dev/null || LC_ALL=C date -d "$_s" +%s 2>/dev/null
}

_rl_boot_epoch() {
    local _b
    if [ -n "${BORG_RESUME_BOOT_EPOCH:-}" ]; then
        printf '%s\n' "$BORG_RESUME_BOOT_EPOCH"
        return 0
    fi
    _b="$(/usr/sbin/sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\).*/\1/p')"
    [ -n "$_b" ] || _b="$(date -d "$(uptime -s 2>/dev/null)" +%s 2>/dev/null)"
    [ -n "$_b" ] || return 1
    printf '%s\n' "$_b"
}

# Load `list-panes` once per pass. rc != 0 means tmux answered nothing (server down).
_rl_panes_load() {
    [ "$_rl_panes_loaded" = 1 ] && return 0
    _rl_panes_loaded=1
    if [ -n "${BORG_RESUME_PANES_CMD:-}" ]; then
        _rl_panes_out="$(bash -c "$BORG_RESUME_PANES_CMD" 2>/dev/null)"
        _rl_panes_rc=$?
    else
        _rl_panes_out="$(_bi_tmux list-panes -a \
            -F '#{pane_id}|#{@borg_sid}|#{pane_pid}|#{pane_current_command}' 2>/dev/null)"
        _rl_panes_rc=$?
    fi
    return 0
}

# Pane kind from one list-panes row (#549): the pane command alone misreads a borg-launched pane, where the launcher
# wrapper (zsh borg-launch.<n>.zsh) runs claude as a child. A command that is not claude is re-checked against the
# process tree under pane_pid; any claude descendant makes the pane claude. Prints claude | shell | other.
# Usage: _rl_kind_of <pane_pid> <pane_command>
_rl_kind_of() {
    local _pid="$1" _cmd="$2" _re="${BORG_RESUME_PANE_CMD_RE:-$_BI_CMD_RE}" _c
    if [[ "$_cmd" =~ $_re ]]; then
        printf 'claude\n'
        return 0
    fi
    case "$_pid" in "" | *[!0-9]*) _pid="" ;; esac
    if [ -n "$_pid" ]; then
        while IFS= read -r _c; do
            [ -n "$_c" ] || continue
            if [[ "$_c" =~ $_re ]]; then
                printf 'claude\n'
                return 0
            fi
        done < <(_rl_descendant_comms "$_pid")
    fi
    if [[ "$_cmd" =~ $_RL_SHELL_RE ]]; then
        printf 'shell\n'
    else
        printf 'other\n'
    fi
}

# Basenames of every process below <pid> (children, grandchildren, ...), one per line. Empty when ps is unusable.
_rl_descendant_comms() {
    local _tbl
    if [ -n "${BORG_RESUME_PS_CMD:-}" ]; then
        _tbl="$(bash -c "$BORG_RESUME_PS_CMD" 2>/dev/null)"
    else
        _tbl="$(ps -A -o pid=,ppid=,comm= 2>/dev/null)"
    fi
    [ -n "$_tbl" ] || return 0
    printf '%s\n' "$_tbl" | awk -v root="$1" '
        { pid = $1; ppid = $2; c = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", c); sub(/.*\//, "", c)
          par[pid] = ppid; comm[pid] = c }
        END {
            do {
                grew = 0
                for (p in par) if (!(p in in_tree) && (par[p] == root || (par[p] in in_tree))) { in_tree[p] = 1; grew = 1 }
            } while (grew)
            for (p in in_tree) print comm[p]
        }'
}

# Pane bound to <sid>: prints claude | shell | other | none | ambiguous.
_rl_pane_kind() {
    local _sid="$1" _id _bound _pid _cmd _kind="none" _n=0
    while IFS='|' read -r _id _bound _pid _cmd; do
        [ -n "$_id" ] && [ -n "$_bound" ] && [ "$_bound" = "$_sid" ] || continue
        _n=$((_n + 1))
        _kind="$(_rl_kind_of "$_pid" "$_cmd")"
    done <<EOF
$_rl_panes_out
EOF
    [ "$_n" -le 1 ] || _kind=ambiguous
    printf '%s\n' "$_kind"
}

# Verdict for a session: alive | unknown | dead <cause> | defer <why>.
# Usage: _rl_verdict <pid> <start> <in_container> <repository> <sid> <has_tmux_fact> [start_epoch]
_rl_verdict() {
    local _pid="$1" _start="$2" _cont="$3" _proj="$4" _sid="$5" _hastmux="$6" _sepoch0="${7:-}" _boot _sepoch _pk
    # Container identity (U9) is not established, so a container session is never declared dead from here: S3
    # must record a container id or label first. Positive evidence only.
    [ "$_cont" = true ] && { printf 'unknown\n'; return 0; }

    case "$_pid" in
        "" | *[!0-9]*) _pid="" ;;
        0) _pid="" ;;
    esac
    if [ -n "$_pid" ] && { [ -n "$_start" ] || [ -n "$_sepoch0" ]; }; then
        # Start identity is an epoch (#491): a system timezone change must not make a live process look reused.
        case "$(borg_resume_start_check "$_pid" "$_sepoch0" "$_start")" in
            same)
                printf 'alive\n'
                return 0
                ;;
            unknown)
                # An unusable ps is not proof of death.
                printf 'unknown\n'
                return 0
                ;;
        esac
        # Dead. Refine the cause: a boot after the process started is a reboot (D1).
        _sepoch="$_sepoch0"
        case "$_sepoch" in "" | *[!0-9]*) _sepoch="$(_rl_lstart_epoch "$_start")" ;; esac
        _boot="$(_rl_boot_epoch)" &&
            [ -n "$_boot" ] && [ -n "$_sepoch" ] && [ "$_boot" -gt "$_sepoch" ] && {
            printf 'dead reboot\n'
            return 0
        }
        _rl_panes_load
        if [ "$_rl_panes_rc" -ne 0 ]; then
            printf 'dead tmux_down\n'
            return 0
        fi
        _pk="$(_rl_pane_kind "$_sid")"
        case "$_pk" in
            shell) printf 'dead crash\n' ;;
            none) printf 'dead pane_closed\n' ;;
            *) printf 'unknown\n' ;;
        esac
        return 0
    fi

    # No pid facts: only a bound pane can speak, and only when tmux answers.
    [ "$_hastmux" = true ] || { printf 'unknown\n'; return 0; }
    _rl_panes_load
    [ "$_rl_panes_rc" -eq 0 ] || { printf 'unknown\n'; return 0; }
    _pk="$(_rl_pane_kind "$_sid")"
    case "$_pk" in
        claude) printf 'alive\n' ;;
        shell) printf 'dead crash\n' ;;
        *) printf 'unknown\n' ;;
    esac
}

# ---------------------------------------------------------------------------------------------
# record creation
# ---------------------------------------------------------------------------------------------

# Create (once) a record for (sid, scope) through the watcher's ingest and decorate it.
# Usage: _rl_create <sid> <scope> <cause> <error> <text> <uuid>
_rl_create() {
    local _sid="$1" _scope="$2" _cause="$3" _err="$4" _text="$5" _uuid="$6" _f _before _ra _act
    # A scope with an ACTIVE record (limit-class, scan or hook made) is never reclassified by liveness: it only
    # adds its detector, so class, error and reset_text stay and the fail-closed usage probe still applies.
    if _f="$(_rw_find_active "$_sid" "$_scope")" && [ -n "$_f" ]; then
        _rw_update "$_f" '.detected_by = ((.detected_by + ["liveness"]) | unique)' || true
        return 0
    fi
    _before="$_rw_n_created"
    _rw_ingest "$_sid" "$_scope" liveness "$_err" "$_text" "$_uuid" "" "$(_rc_now)"
    [ "$_rw_n_created" -gt "$_before" ] || return 0
    _f="$(_rw_find_uuid "$_uuid")" || return 0
    _ra="$(jq -r '.resume_at // empty' "$_f")"
    _act="$(jq -r .action "$_f")"
    _rw_update "$_f" --arg c "$_cause" '.cause = $c' || return 0
    # The notice is coalesced: one per session per detection (see _rl_flush_notice).
    _rl_new_n=$((_rl_new_n + 1))
    _rl_new_cause="$_cause"
    _rl_new_ra="$_ra"
    [ "$_act" = notify ] || _rl_new_resume=1
    [ "$_cause" = reboot ] && _rl_reboot_new=1
    return 0
}

_rl_human_time() { # <epoch>
    date -r "$1" '+%a %b %d %H:%M' 2>/dev/null || date -d "@$1" '+%a %b %d %H:%M' 2>/dev/null || printf '%s' "$1"
}

# Send ONE notice for the records created for this session in this detection, with the exact manual command.
_rl_flush_notice() {
    local _sid="$1" _proj _msg
    [ "$_rl_new_n" -gt 0 ] || return 0
    _proj="$(jq -r '.project // empty' "$(borg_resume_registry_file "$_sid")" 2>/dev/null)"
    if [ "$_rl_new_resume" = 1 ]; then
        _msg="borg-resume: session ${_proj:-$_sid} ended with open work ($_rl_new_cause, $_rl_new_n scope(s)); will"
        if command -v borg_resume_relaunch_hook >/dev/null 2>&1; then
            _msg="$_msg relaunch with --resume at $(_rl_human_time "${_rl_new_ra:-0}") unless cancelled."
            _msg="$_msg Cancel: borg-resume mark-closed ${_proj:-$_sid}"
        else
            _msg="$_msg be relaunched once relaunch support lands (pending); until then resume it by hand:"
            _msg="$_msg claude --resume $_sid. Cancel: borg-resume mark-closed ${_proj:-$_sid}"
        fi
    else
        _msg="borg-resume: session ${_proj:-$_sid} ended with open work ($_rl_new_cause) and cannot be relaunched"
        _msg="$_msg automatically; resume it by hand: claude --resume $_sid"
    fi
    _rl_notify early_notice "$_sid" "" "$_msg" "early_notice:$_sid:${_rl_new_cause}:${_rl_new_ra:-0}"
    _rl_new_n=0 _rl_new_resume=0
    return 0
}

# Staged relaunch after a reboot (D1): schedule only. Unstaged reboot records get slots spaced 3600/N apart
# (N = BORG_RESUME_REBOOT_PER_HOUR, 3), orchestrator first, then oldest first_seen. The first slot is the grace.
_rl_stage_reboot() {
    local _n _space _now _last _ra _f _rid _sid _orch _k _list _first
    _n="$(_rl_int "${BORG_RESUME_REBOOT_PER_HOUR:-}" 3)"
    [ "$_n" -ge 1 ] || _n=3
    _space=$((3600 / _n))
    _now="$(_rc_now)"
    _list=""
    _last=""
    for _f in "$(borg_resume_dir)"/pending/*.json; do
        [ -f "$_f" ] || continue
        [ "$(jq -r 'select(((.cause // "") | endswith("reboot")) and (.state | IN("scheduled", "new")))
            | .staged // false' "$_f" 2>/dev/null)" = false ] || {
            _ra="$(jq -r 'select(((.cause // "") | endswith("reboot")) and .staged == true)
                | .resume_at // empty' "$_f" 2>/dev/null)"
            [ -n "$_ra" ] && { [ -z "$_last" ] || [ "$_ra" -gt "$_last" ]; } && _last="$_ra"
            continue
        }
        _sid="$(jq -r .sid "$_f")"
        _orch=1
        [ "$(jq -r '.mode // empty' "$(borg_resume_registry_file "$_sid")" 2>/dev/null)" = orchestrator ] && _orch=0
        _list="${_list}${_orch} $(jq -r '.first_seen // 0' "$_f") ${_f}"$'\n'
    done
    [ -n "$_list" ] || return 0
    _first=$((_now + $(_rl_int "${BORG_RESUME_LIVENESS_GRACE_SEC:-}" 300)))
    _k=0
    while IFS= read -r _f; do
        [ -n "$_f" ] || continue
        _f="${_f#* * }"
        if [ -n "$_last" ]; then
            _ra=$((_last + _space))
            [ "$_ra" -ge "$_first" ] || _ra="$_first"
        else
            _ra="$_first"
        fi
        _rw_update "$_f" --argjson ra "$_ra" --argjson k "$_k" '.resume_at = $ra | .staged = true | .stage_slot = $k' ||
            continue
        _rid="$(jq -r .rid "$_f")"
        _rl_log "staged $_rid resume_at=$_ra slot=$_k"
        _last="$_ra"
        _k=$((_k + 1))
    done <<EOF
$(printf '%s' "$_list" | sort -k1,1n -k2,2n)
EOF
    return 0
}

# ---------------------------------------------------------------------------------------------
# per-session logic
# ---------------------------------------------------------------------------------------------

_rl_death_uuid() { # <scope> <pid> <start> <sid>
    local _h
    _h="$(printf '%s|%s' "$3" "$4" | cksum | tr -d ' ')"
    printf 'pd:%s:%s:%s\n' "${1//[^A-Za-z0-9_:-]/_}" "$2" "$_h"
}

# One session; creations are tallied and announced with ONE coalesced notice.
_rl_session() {
    _rl_new_n=0 _rl_new_resume=0
    _rl_session_body "$1"
    _rl_flush_notice "$1"
    return 0
}

_rl_session_body() {
    local _sid="$1" _end _reg _facts _pid _start _sepoch0 _cont _proj _hastmux _loc _t _sd _ts _verdict _cause _inv
    local _mmt _slack _apath _scopes="" _scope _f _aid _wid _status _runid _jr _jmt _now _idle _uuid _owner_err
    local _se _txt _wfs
    _cause=""
    _end="$(_rl_end_state "$_sid")"
    if [ "$_end" != open ]; then
        _rl_cancel_ended "$_sid"
        return 0
    fi
    _reg="$(borg_resume_registry_file "$_sid")"
    _facts="$(jq -r --arg s "$_RW_SEP" '[(.claude_pid // "" | tostring), (.claude_start // ""),
        (.in_container // false | tostring), (.project // ""), (.tmux != null | tostring),
        (.claude_start_epoch // "" | tostring)] | join($s)' \
        "$_reg" 2>/dev/null)"
    [ -n "$_facts" ] || return 0
    IFS="$_RW_SEP" read -r _pid _start _cont _proj _hastmux _sepoch0 <<EOF
$_facts
EOF
    _now="$(_rc_now)"
    _loc="$(_ri_locate "$_sid")"
    _t="${_loc%%$'\t'*}"
    _sd="${_loc#*$'\t'}"
    _ts="$(_rl_tail_state "$_t")"

    # Open work, main first; agents and workflows only when main is not itself open.
    case "$_ts" in
        open) _scopes="main" ;;
    esac
    _wfs=""
    # A main-scope interrupt marker is a deliberate stop for the whole session: agents and workflows add nothing
    # (U15, whether an agent's own transcript carries the marker, is unspiked).
    if [ -n "$_sd" ] && [ "$_ts" != interrupt ]; then
        _inv="$(borg_resume_inventory "$_sid" 2>/dev/null)"
        if [ "$_ts" != open ]; then
            # An orphaned agent counts only if main did not move on after it: its last write must be within
            # BORG_RESUME_RUNNING_SEC of main's last write (a stale leftover from hours ago is not open work).
            _mmt="$(_ri_mtime "$_t")"
            _slack="$(_rl_int "${BORG_RESUME_RUNNING_SEC:-}" 300)"
            while IFS="$_RW_SEP" read -r _aid _apath; do
                [ -n "$_aid" ] || continue
                [ $(($(_ri_mtime "$_apath") + _slack)) -ge "$_mmt" ] || continue
                _scopes="${_scopes}agent:${_aid} "
            done <<EOF
$(printf '%s' "$_inv" | jq -r --arg s "$_RW_SEP" '.agents[]? | select(.status == "running" or .status == "orphaned")
                | [.agent_id, .brief_ref.path] | join($s)')
EOF
        fi
        _wfs="$(printf '%s' "$_inv" | jq -r '.workflows[]? | select(.status == "partial" or .status == "unfinished")
            | .run_id + " " + .manifest_id')"
    fi
    if [ -z "$_scopes" ] && [ -z "$_wfs" ] && ! _rl_has_liveness_record "$_sid"; then
        return 0
    fi

    _verdict="$(_rl_verdict "$_pid" "$_start" "$_cont" "$_proj" "$_sid" "$_hastmux" "$_sepoch0")"
    case "$_verdict" in
        alive)
            _rl_cancel_recovered "$_sid"
            ;;
        defer*)
            _rl_log "deferred sid=$_sid (${_verdict#defer })"
            _rw_state_ensure "$_sid"
            _rw_update "$(_rw_state_file "$_sid")" --arg w "${_verdict#defer }" --argjson n "$_now" \
                '.liveness_deferred = {why: $w, at: $n}'
            return 0
            ;;
    esac

    if [ "${_verdict%% *}" = dead ]; then
        _cause="${_verdict#dead }"
        for _scope in $_scopes; do
            _uuid="$(_rl_death_uuid "$_scope" "$_pid" "$_start" "$_sid")"
            if [ "$_cause" = tmux_down ] || [ "$_cause" = container_down ]; then
                _rl_create "$_sid" "$_scope" "$_cause" "$_cause" "$_cause" "$_uuid"
            else
                _rl_create "$_sid" "$_scope" "$_cause" process_death "$_cause" "$_uuid"
            fi
        done
    fi

    # Workflows. Skipped for process death when main is already being relaunched (it resumes them).
    [ -n "$_wfs" ] || return 0
    _owner_err=""
    if [ "$_ts" = error ]; then
        _se="$(resume_last_meaningful_with_close "$_t" 60 2>/dev/null)"
        _se="$(resume_synthetic_error "${_se#*$'\t'}" 2>/dev/null)"
        [ "${_se%%$'\t'*}" = rate_limit ] && _owner_err="$_se"
    fi
    while IFS=' ' read -r _runid _wid; do
        [ -n "$_runid" ] || continue
        _jr="$_sd/subagents/workflows/$_wid/journal.jsonl"
        _jmt=0
        [ -f "$_jr" ] && _jmt="$(_ri_mtime "$_jr")"
        _idle=$((_now - _jmt))
        if [ -n "$_owner_err" ]; then
            _txt="${_owner_err#*$'\t'}"
            _txt="${_txt%$'\t'*}"
            _rl_create "$_sid" "workflow:$_runid" owner_limit rate_limit "$_txt" "wfl:$_runid:$_jmt"
        elif [ "${_verdict%% *}" = dead ] && [ "$_cause" != tmux_down ] && [ "$_cause" != container_down ] &&
            [ "$_idle" -ge "$(_rl_int "${BORG_RESUME_WF_IDLE_SEC:-}" 300)" ] && [ "$_ts" != open ]; then
            _uuid="$(_rl_death_uuid "workflow:$_runid" "$_pid" "$_start" "$_sid")"
            _rl_create "$_sid" "workflow:$_runid" "workflow_killed:$_cause" process_death "$_cause" "$_uuid"
        fi
    done <<EOF
$_wfs
EOF
    return 0
}

# ---------------------------------------------------------------------------------------------
# entry point
# ---------------------------------------------------------------------------------------------

borg_resume_liveness_pass() {
    local _d _f _sid _hours _cut
    command -v jq >/dev/null 2>&1 || return 0
    borg_resume_disabled_env && return 0
    if ! { command -v borg_resume_shared_ok >/dev/null 2>&1 && borg_resume_shared_ok; }; then
        _rw_log "liveness: resume-shared.sh not loaded, pass skipped"
        return 0
    fi
    if ! declare -F _bi_tmux >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        . "${BORG_RESUME_LIBDIR:?}/inject.sh" 2>/dev/null || return 0
    fi
    _rl_panes_loaded=0 _rl_reboot_new=0 _rl_new_n=0 _rl_new_resume=0
    _d="$(borg_resume_dir)"
    _hours="$(_rl_int "${BORG_RESUME_SCAN_HOURS:-}" 72)"
    _cut=$(($(_rc_now) - _hours * 3600))
    for _f in "$_d"/sessions/*.json; do
        [ -f "$_f" ] || continue
        _sid="${_f##*/}"
        _sid="${_sid%.json}"
        borg_resume_valid_sid "$_sid" || continue
        [ "$(_ri_mtime "$_f")" -ge "$_cut" ] || continue
        _rl_session "$_sid"
    done
    _rl_stage_reboot
    return 0
}
