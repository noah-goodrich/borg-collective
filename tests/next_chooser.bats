#!/usr/bin/env bats
# CHARACTERISATION of `borg next --switch` against a populated registry. Pins which window
# _borg_do_switch targets BEFORE the chooser work changes cmd_next, so any ordering drift is red.
# Scores (borg.zsh cmd_next jq): pinned +200, waiting +100, active +50, open +30, idle +10, null
# last_activity -50, non-empty tmux_window +5; archived excluded; ties newest last_activity first
# (derive-dont-store S1; it was oldest first, so the tied pair's roles swapped in every case below).

load test_helper/setup

BORG="${BATS_TEST_DIRNAME}/../borg.zsh"

setup() {
    setup_temp_dirs
    export XDG_DATA_HOME="${BATS_TEST_TMPDIR}/data"
    export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state"
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    export TMUX_MOCK_WINDOWS="w-old w-new w-idle w-act w-pin"
    unset BORG_WORK_PROJECTS
    _mock_tmux
}

# Same shared mock as tests/cli_contract.bats (logs every call to $TRACE).
_mock_tmux() {
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "tmux $*" >> "$TRACE"
case "$1" in
    has-session)
        [ "${TMUX_MOCK_HAS_SESSION:-0}" = "1" ] && exit 0 || exit 1 ;;
    list-windows)
        printf '%s\n' $TMUX_MOCK_WINDOWS ;;
    list-panes)
        [[ " $* " == *" -a "* ]] && { printf '%s\n' "${TMUX_MOCK_PANES:-}"; exit 0; }
        echo "0 %1" ;;
    display-message)
        echo "${TMUX_MOCK_CURRENT:-mock-window}" ;;
    *)
        exit 0 ;;
esac
EOF
    chmod +x "$MOCK_BIN/tmux"
}

_selected() {
    grep "tmux select-window" "$TRACE" | sed 's/.*-t borg://'
}

# `_owned <name> [<iso date>] [live]`: a directory for the row; with a date, one commit dated then (its derived
# last activity); with `live`, a `claude` pane in it (`tmux list-panes -a`), which keeps its hook word.
_owned() {
    local dir="${BATS_TEST_TMPDIR}/p/$1"
    mkdir -p "$dir"
    if [ -n "${2:-}" ]; then
        git -C "$dir" init -q
        GIT_AUTHOR_DATE="$2" GIT_COMMITTER_DATE="$2" git -C "$dir" commit -q --allow-empty -m "$1"
    fi
    [ "${3:-}" != live ] || TMUX_MOCK_PANES+=$'claude\t'"$dir"$'\n'
    export TMUX_MOCK_PANES
    printf '%s' "$dir"
}

# Status and last activity are DERIVED (derive-dont-store S1, borg_core/link/facts.py): the registry carries no
# date, and `_owned` gives each row the commit and pane that own them.
_write_registry() {
    local extra="$1"
    TMUX_MOCK_PANES=""
    _owned wait-new "2026-10-04T10:00:00Z" live > /dev/null
    _owned wait-old "2026-09-01T10:00:00Z" live > /dev/null
    _owned act "2026-10-05T10:00:00Z" live > /dev/null
    _owned idle "2026-10-05T11:00:00Z" > /dev/null
    _owned never > /dev/null
    _owned arch-pin "2026-10-05T12:00:00Z" > /dev/null
    local p="${BATS_TEST_TMPDIR}/p"
    cat > "$BORG_REGISTRY" <<JSON
{"repositories": {
  "wait-new": {"path":"$p/wait-new","status":"waiting","tmux_window":"w-new"},
  "wait-old": {"path":"$p/wait-old","status":"waiting","tmux_window":"w-old"},
  "act":      {"path":"$p/act","status":"active","tmux_window":"w-act"},
  "idle":     {"path":"$p/idle","status":"idle","tmux_window":"w-idle"},
  "never":    {"path":"$p/never","status":"idle"},
  "arch-pin": {"path":"$p/arch-pin","status":"archived","pinned":true,"tmux_window":"w-pin"}
  $extra
}}
JSON
}

@test "next --switch: tied top scores go to the NEWEST last_activity; archived pin is excluded" {
    _write_registry ""
    run zsh "$BORG" next --switch
    [ "$status" -eq 0 ]
    [ "$(_selected)" = "w-new" ]
}

@test "next --switch: a pinned repository outranks a waiting tie" {
    _write_registry ', "pinned-idle": {"path":null,"status":"idle","pinned":true,"tmux_window":"w-pin","last_activity":"2026-08-01T10:00:00Z"}'
    run zsh "$BORG" next --switch
    [ "$status" -eq 0 ]
    [ "$(_selected)" = "w-pin" ]
}

_last_row() {
    tail -n 1 "${XDG_STATE_HOME}/borg/next-recs.jsonl"
}

@test "next --pick 1: switches to the top row and logs a scripted chooser row" {
    _write_registry ""
    run zsh "$BORG" next --pick 1
    [ "$status" -eq 0 ]
    [ "$(_selected)" = "w-new" ]
    _last_row | jq -e '.chooser == true and .scripted == true and .switch == false and .shown == false
        and .rec == "wait-new" and .opened == "wait-new" and .opened_after_s == 0
        and (.top3 | length) == 3 and (.ts | type) == "string" and has("session") and has("active")'
}

@test "next --pick 2: opens the second ranked row, rec stays the top" {
    _write_registry ""
    run zsh "$BORG" next --pick 2
    [ "$status" -eq 0 ]
    [ "$(_selected)" = "w-old" ]
    _last_row | jq -e '.rec == "wait-new" and .opened == "wait-old"'
}

@test "next --pick 99: out of range dies non-zero and switches nothing" {
    _write_registry ""
    run zsh "$BORG" next --pick 99
    [ "$status" -ne 0 ]
    [[ "$output" == *"out of range"* ]] || false
    [ -z "$(_selected)" ]
}

@test "next --pick without a number dies non-zero" {
    _write_registry ""
    run zsh "$BORG" next --pick
    [ "$status" -ne 0 ]
}

@test "next --switch: logs one chooser:false row with null rec and opened" {
    _write_registry ""
    run zsh "$BORG" next --switch
    [ "$status" -eq 0 ]
    _last_row | jq -e '.chooser == false and .scripted == false and .switch == true and .shown == false
        and .rec == null and .opened == null and .opened_after_s == null and (.top3 | length) == 3'
}

@test "next (non-TTY bare run): prints the recommendation and logs a chooser:false row" {
    _write_registry ""
    run zsh "$BORG" next < /dev/null
    [ "$status" -eq 0 ]
    [[ "$output" == *"Next up: wait-new"* ]] || false
    _last_row | jq -e '.chooser == false and .switch == false and .rec == null and .opened == null'
}

@test "next: an unwritable state dir still exits 0 with unchanged stdout" {
    _write_registry ""
    run zsh "$BORG" next < /dev/null
    [ "$status" -eq 0 ]
    local expected="$output"
    : > "${BATS_TEST_TMPDIR}/blocker"
    export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/blocker"
    run zsh "$BORG" next < /dev/null
    [ "$status" -eq 0 ]
    [ "$output" = "$expected" ]
}

@test "next --switch: logs the focused repository as active when the tmux window matches tmux_window" {
    _write_registry ""
    export TMUX_MOCK_CURRENT="w-act"
    run zsh "$BORG" next --switch
    [ "$status" -eq 0 ]
    _last_row | jq -e '.active == "act"'
}

_chooser() {
    local keys="$1"
    run bash -c 'printf "%s" "$1" | BORG_NEXT_FORCE_TTY=1 zsh "$2" next --local' _ "$keys" "$BORG"
}

@test "chooser (forced tty): Enter opens the top row and logs an interactive row" {
    _write_registry ""
    _chooser $'\n'
    [ "$status" -eq 0 ]
    [[ "$output" == *"WHERE COULD YOUR FOCUS GO?"* ]] || false
    [ "$(_selected)" = "w-new" ]
    _last_row | jq -e '.chooser == true and .scripted == false and .switch == false and .shown == false
        and .rec == "wait-new" and .opened == "wait-new" and (.opened_after_s | type) == "number"'
}

@test "chooser (forced tty): 2 opens the second row, rec stays the top" {
    _write_registry ""
    _chooser "2"
    [ "$status" -eq 0 ]
    [ "$(_selected)" = "w-old" ]
    _last_row | jq -e '.scripted == false and .rec == "wait-new" and .opened == "wait-old"'
}

@test "chooser (forced tty): q quits with no switch and a null opened" {
    _write_registry ""
    _chooser "q"
    [ "$status" -eq 0 ]
    [ -z "$(_selected)" ]
    _last_row | jq -e '.chooser == true and .scripted == false and .opened == null
        and .opened_after_s == null and .rec == "wait-new"'
}

@test "chooser (forced tty): two out-of-range keys quit without switching" {
    _write_registry ""
    _chooser "98"
    [ "$status" -eq 0 ]
    [ -z "$(_selected)" ]
    _last_row | jq -e '.chooser == true and .opened == null'
}

@test "chooser: --pick and --switch never draw the chooser even with the seam set" {
    _write_registry ""
    BORG_NEXT_FORCE_TTY=1 run zsh "$BORG" next --pick 1 < /dev/null
    [[ "$output" != *"WHERE COULD YOUR FOCUS GO?"* ]] || false
    [ "$(_selected)" = "w-new" ]
}

_break_rows_call() {
    local real_py
    real_py="$(command -v python3)"
    cat > "$MOCK_BIN/python3" <<PYEOF
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "--rows" ] && exit 1; done
exec "$real_py" "\$@"
PYEOF
    chmod +x "$MOCK_BIN/python3"
}

@test "chooser (forced tty): a failed rows call falls back to Next up, not All clear, and logs chooser:false" {
    _write_registry ""
    _break_rows_call
    run bash -c 'printf "" | BORG_NEXT_FORCE_TTY=1 zsh "$1" next --local' _ "$BORG"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Next up: wait-new"* ]] || false
    [[ "$output" != *"All clear"* ]] || false
    _last_row | jq -e '.chooser == false and .switch == false and .opened == null'
}

@test "chooser (forced tty): an empty registry still says All clear" {
    echo '{"repositories": {}}' > "$BORG_REGISTRY"
    _break_rows_call
    run bash -c 'printf "" | BORG_NEXT_FORCE_TTY=1 zsh "$1" next --local' _ "$BORG"
    [ "$status" -eq 0 ]
    [[ "$output" == *"All clear"* ]]
}

@test "chooser: the status line shows without --local and never with --local" {
    _write_registry ""
    _break_rows_call
    run bash -c 'printf "" | BORG_NEXT_FORCE_TTY=1 zsh "$1" next' _ "$BORG"
    [[ "$output" == *"checking GitHub"* ]] || false
    run bash -c 'printf "" | BORG_NEXT_FORCE_TTY=1 zsh "$1" next --local' _ "$BORG"
    [[ "$output" != *"checking GitHub"* ]]
}

_log_file() {
    echo "${XDG_STATE_HOME}/borg/next-recs.jsonl"
}

_log_count() {
    [ -f "$(_log_file)" ] && wc -l < "$(_log_file)" | tr -d " " || echo 0
}

@test "next --rows --json: valid JSON with the item-row keys, and logs nothing" {
    _write_registry ""
    run bash -c "zsh \"$BORG\" next --rows --json --local --all 2>/dev/null"
    [ "$status" -eq 0 ]
    printf "%s" "$output" | jq -e "(.rows | length) == 2 and .rec == \"wait-new\" and .suggestion == null
        and .quiet == [\"act\",\"idle\",\"never\"] and .degraded == null
        and (.rows[0] | keys | sort) == [\"age\",\"card\",\"item\",\"n\",\"next_step\",\"owner\",\"project\",\"ready\",\"ref\",\"status\",\"url\",\"waiting_reason\"]
        and (.rows[0] | .next_step == \"reply to session\" and .owner == \"YOU\" and (.ready | startswith(\"✔\")))"
    [ "$(_log_count)" = "0" ]
    [ -z "$(_selected)" ]
}

@test "next --open p --chosen: switches and logs an unscripted chooser row" {
    _write_registry ""
    run zsh "$BORG" next --open wait-old --chosen
    [ "$status" -eq 0 ]
    [ "$(_selected)" = "w-old" ]
    [ "$(_log_count)" = "1" ]
    _last_row | jq -e ".chooser == true and .scripted == false and .opened == \"wait-old\"
        and .rec == \"wait-new\" and .shown == false and .opened_after_s == null and .switch == false"
}

@test "next --open p --chosen --shown: shown is true" {
    _write_registry ""
    run zsh "$BORG" next --open act --chosen --shown
    [ "$status" -eq 0 ]
    _last_row | jq -e ".shown == true and .opened == \"act\""
}

@test "next --open with an unknown repository dies with no switch and no log" {
    _write_registry ""
    run zsh "$BORG" next --open nonesuch --chosen
    [ "$status" -ne 0 ]
    [ -z "$(_selected)" ]
    [ "$(_log_count)" = "0" ]
}

@test "next --open queen --chosen: says nothing to open, logs the choice, never switches, leaves the registry alone" {
    _write_registry ""
    local before
    before=$(cat "$BORG_REGISTRY")
    run zsh "$BORG" next --open queen --chosen
    [ "$status" -eq 0 ]
    [ "$output" = "queen: these items are yours to do; nothing to open" ]
    [ -z "$(_selected)" ]
    [ "$(_log_count)" = "1" ]
    _last_row | jq -e ".chooser == true and .opened == \"queen\" and .opened_after_s == null"
    [ "$(cat "$BORG_REGISTRY")" = "$before" ]
    run zsh "$BORG" next --open nonesuch --chosen
    [ "$status" -ne 0 ]
}

@test "next --declined: logs opened null, rec is the top, and does not switch" {
    _write_registry ""
    run zsh "$BORG" next --declined
    [ "$status" -eq 0 ]
    [ -z "$(_selected)" ]
    [ "$(_log_count)" = "1" ]
    _last_row | jq -e ".chooser == true and .scripted == false and .opened == null and .rec == \"wait-new\"
        and .shown == false"
}

@test "next --declined --shown: shown is true" {
    _write_registry ""
    run zsh "$BORG" next --declined --shown
    [ "$status" -eq 0 ]
    _last_row | jq -e ".shown == true and .opened == null"
}

@test "next --rows --json: a checkpoint fills next_step and rows carry status and age" {
    local proj="${BATS_TEST_TMPDIR}/cp-proj"
    mkdir -p "$proj/.borg/checkpoints"
    printf '%s\n' "tl;dr" "" "## 5. Next Session" "" "1. Ship the chooser rows" "2. Later" \
        > "$proj/.borg/checkpoints/2026-10-05-0900.md"
    _write_registry ", \"has-cp\": {\"path\":\"$proj\",\"status\":\"idle\",\"last_activity\":\"2026-10-05T08:00:00Z\"}"
    run bash -c "zsh \"$BORG\" next --rows --json --local --all 2>/dev/null"
    [ "$status" -eq 0 ]
    printf "%s" "$output" | jq -e "([.rows[] | select(.project == \"has-cp\")]) as \$rs
        | (\$rs | map(.next_step)) == [\"Ship the chooser rows\", \"Later\"] and (\$rs | map(.owner) | unique) == [\"AGENT\"]
        and \$rs[0].status == \"idle\" and (\$rs[0].age | length) > 0
        and (.quiet | index(\"has-cp\")) == null and (.quiet | index(\"never\")) != null"
}


_repo_with_open_pr() {
    local repo="${BATS_TEST_TMPDIR}/pr-proj"
    git init -q "$repo"
    git -C "$repo" remote add origin "git@github.com:owner/pr-proj.git"
    cat > "$MOCK_BIN/gh" <<'GHEOF'
#!/usr/bin/env bash
echo "gh $*" >> "$TRACE"
cat <<'JSON'
{"data":{"viewer":{"login":"me"},
"r0":{"pullRequests":{"nodes":[
 {"number":7,"title":"feat: ship the thing","state":"OPEN","isDraft":false,
  "updatedAt":"2026-01-01T10:00:00Z","url":"u","headRefName":"h","baseRefName":"main",
  "author":{"login":"me"}}]}}}}
JSON
GHEOF
    chmod +x "$MOCK_BIN/gh"
    _write_registry ", \"pr-proj\": {\"path\":\"$repo\",\"status\":\"idle\",\"last_activity\":\"2026-10-05T09:00:00Z\"}"
}

@test "next --rows --json --local: no sweep, so gh is never called and no PR row appears" {
    _repo_with_open_pr
    export BORG_RECON_ADAPTER_PATH="${BATS_TEST_DIRNAME}/../lib/recon/adapters"
    run bash -c "zsh \"$BORG\" next --rows --json --local --all 2>/dev/null"
    [ "$status" -eq 0 ]
    printf "%s" "$output" | jq -e "(.rows | map(.project) | index(\"pr-proj\")) == null and .degraded == null"
    ! grep -q "^gh " "$TRACE"
}

@test "next --rows --json: without --local the sweep runs and an open PR becomes a YOU merge row" {
    _repo_with_open_pr
    export BORG_RECON_ADAPTER_PATH="${BATS_TEST_DIRNAME}/../lib/recon/adapters"
    run bash -c "zsh \"$BORG\" next --rows --json 2>/dev/null"
    [ "$status" -eq 0 ]
    grep -q "^gh " "$TRACE"
    printf "%s" "$output" | jq -e "(.rows[] | select(.project == \"pr-proj\")) as \$r
        | \$r.next_step == \"merge #7\" and \$r.owner == \"YOU\" and \$r.item == \"ship the thing\"
        and \$r.ready == \"✔ now\""
    [ "$(_log_count)" = "0" ]
}

@test "chooser (forced tty): the screen shows item rows in the mock columns, a quiet line, and keys select a row" {
    _write_registry ""
    _chooser $'\n'
    [ "$status" -eq 0 ]
    [[ "$output" == *"repository · item"*"next step"*"owner"*"ready"* ]] || false
    [[ "$output" == *"wait-new · session"*"reply to session"*"YOU"*"✔"* ]] || false
    [[ "$output" == *"+3 quiet: act, idle, never"* ]] || false
    [ "$(_selected)" = "w-new" ]
    _chooser "2"
    [ "$(_selected | tail -n 1)" = "w-old" ]
}

@test "next --rows --json: carries hidden counts, and --all zeroes them" {
    local proj="${BATS_TEST_TMPDIR}/cp-proj"
    mkdir -p "$proj/.borg/checkpoints"
    printf "%s\n" "## 5. Next Session" "" "1. Ship it" > "$proj/.borg/checkpoints/2026-10-05-0900.md"
    _write_registry ", \"has-cp\": {\"path\":\"$proj\",\"status\":\"idle\",\"last_activity\":\"2026-10-05T08:00:00Z\"}"
    run bash -c "zsh \"$BORG\" next --rows --json --local 2>/dev/null"
    [ "$status" -eq 0 ]
    printf "%s" "$output" | jq -e "(.rows | map(.project) | index(\"has-cp\")) == null and .hidden.agent >= 1"
    run bash -c "zsh \"$BORG\" next --rows --json --local --all 2>/dev/null"
    [ "$status" -eq 0 ]
    printf "%s" "$output" | jq -e "(.rows | map(.project) | index(\"has-cp\")) != null and .hidden.agent == 0"
}

# ONE STATE OVERLAY. `borg link` and `borg next` used to read the registry through two implementations (the
# Python overlay vs the zsh borg_registry_with_state), so "what waits on me" could differ between them. Both now
# consume borg_core.link.overlay. The fixture is the shape the two readers were supposed to agree on: the REGISTRY
# says idle and a fresh state.json says waiting. RE-POINTED in derive-dont-store S1: liveness is a live agent pane
# in the directory, not a window, so there is one repository per form of the agent-pane predicate (`claude`,
# `cortex`, and Claude Code's semver process name, the last in a subdirectory) and no window matches any of them.
@test "link's waiting rows and next --rows --json rows are the same rows, session rows included" {
    local now p="${BATS_TEST_TMPDIR}/p"
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    mkdir -p "$p/live/.borg" "$p/short/.borg" "$p/fresh/.borg" "$p/fresh/src"
    for n in live short fresh; do
        printf '{"status":"waiting","last_activity":"%s","waiting_reason":"needs you"}' "$now" \
            > "$p/$n/.borg/state.json"
    done
    cat > "$BORG_REGISTRY" <<JSON
{"repositories": {
  "live":  {"path":"$p/live","status":"idle"},
  "short": {"path":"$p/short","status":"idle","tmux_window":"s-win"},
  "fresh": {"path":"$p/fresh","status":"idle","tmux_window":"gone"}
}}
JSON
    export TMUX_MOCK_WINDOWS="unrelated"
    export TMUX_MOCK_PANES=$'claude\t'"$p/live"$'\ncortex\t'"$p/short"$'\n2.1.300\t'"$p/fresh/src"
    run bash -c "zsh \"$BORG\" next --rows --json --local 2>/dev/null"
    [ "$status" -eq 0 ]
    local next_rows="$output"
    run bash -c "zsh \"$BORG\" link --json --local 2>/dev/null"
    [ "$status" -eq 0 ]
    local link_rows
    link_rows=$(printf '%s' "$output" | jq -c '.waiting.rows')
    next_rows=$(printf '%s' "$next_rows" | jq -c '[.rows[] | select(.owner == "YOU") | del(.card)]')
    [ "$(printf '%s' "$link_rows" | jq 'length')" -ge 3 ]
    printf '%s' "$link_rows" | jq -e 'all(.[]; .next_step == "reply to session")'
    [ "$link_rows" = "$next_rows" ]
    [ "$(_log_count)" = "0" ]
}

@test "every next path reads the registry through borg_core.link.overlay, not the zsh overlay" {
    local real
    real=$(command -v python3)
    printf '#!/usr/bin/env bash\necho "py $*" >> "$TRACE"\nexec "%s" "$@"\n' "$real" > "$MOCK_BIN/python3"
    chmod +x "$MOCK_BIN/python3"
    _write_registry ""
    local -a variants=("--rows --json --local" "--pick 1" "--switch" "--declined")
    local v
    for v in "${variants[@]}"; do
        : > "$TRACE"
        run bash -c "zsh \"$BORG\" next $v 2>/dev/null"
        [ "$status" -eq 0 ]
        grep -q "py -m borg_core.link.overlay" "$TRACE"
    done
}
