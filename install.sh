#!/usr/bin/env zsh
# install.sh — The Borg Collective installer
#
# Handles: dependency checks, binary symlinks, PATH warning.
# Delegates: hooks, skills, config, registry → `borg setup`
#
# Safe to re-run. Works standalone or called from a parent installer (e.g., dotfiles/install.sh).
#
# Usage:
#   ./install.sh              Full install (interactive, checks deps)
#   ./install.sh --quiet      Skip ASCII art and prompts

set -e

export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

BORG_HOME="${0:A:h}"
# BORG_ROOT is the install path of the borg-collective source tree itself.
# Exposed so downstream tools (hooks resolving skill paths, setup re-runs)
# don't have to derive it from ${0:A:h} each time. BORG_HOME is kept as an
# internal alias for one release.
BORG_ROOT="$BORG_HOME"
export BORG_ROOT
BIN_DIR="$HOME/.local/bin"
QUIET=0

[[ "${1:-}" == "--quiet" ]] && QUIET=1

GREEN='\033[0;32m'  YELLOW='\033[1;33m'  RED='\033[0;31m'  NC='\033[0m'
info() { echo -e "${GREEN}▸${NC} $*"; }
warn() { echo -e "${YELLOW}▸${NC} $*"; }
die()  { echo -e "${RED}▸ ERROR:${NC} $*" >&2; exit 1; }

if (( ! QUIET )); then
    echo ""
    echo "  ██████   ██████  ██████   ██████"
    echo "  ██   ██ ██    ██ ██   ██ ██"
    echo "  ██████  ██    ██ ██████  ██   ███"
    echo "  ██   ██ ██    ██ ██   ██ ██    ██"
    echo "  ██████   ██████  ██   ██  ██████"
    echo ""
    echo "  The Borg Collective — installer"
    echo "  Your sessions will be assimilated."
    echo ""
fi

# ── 1. Check dependencies ────────────────────────────────────────────────────

info "Checking dependencies..."

MISSING=()
command -v jq      &>/dev/null || MISSING+=(jq)
command -v fzf     &>/dev/null || MISSING+=(fzf)
command -v tmux    &>/dev/null || MISSING+=(tmux)

if (( ${#MISSING[@]} > 0 )); then
    warn "Missing: ${MISSING[*]}"
    if command -v brew &>/dev/null; then
        info "Installing via Homebrew..."
        brew install "${MISSING[@]}" 2>&1 | grep -E '(Installing|Already|Error)' || true
    else
        die "Install manually: ${MISSING[*]}"
    fi
fi

info "Dependencies satisfied."

# ── 1b. Check optional dependencies ──────────────────────────────────────────

DOTFILES_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles"
POSTGRES_COMPOSE="$DOTFILES_DIR/devcontainer/docker-compose.postgres.yml"

if [[ ! -d "$DOTFILES_DIR" ]]; then
    warn "Dotfiles not found at $DOTFILES_DIR"
    warn "drone up requires dotfiles for shared postgres compose and base image."
    warn "Install dotfiles first, or drone will only work without containers."
fi

if [[ -d "$DOTFILES_DIR" && ! -f "$POSTGRES_COMPOSE" ]]; then
    warn "Missing: $POSTGRES_COMPOSE"
    warn "drone up needs this for shared postgres. Run dotfiles install.sh to set it up."
fi

# ── 2. Install borg and drone CLIs ───────────────────────────────────────────

mkdir -p "$BIN_DIR"

info "Installing borg CLI..."
chmod +x "$BORG_HOME/borg.zsh"
ln -sf "$BORG_HOME/borg.zsh" "$BIN_DIR/borg"
info "  borg -> $BORG_HOME/borg.zsh"

info "Installing drone CLI..."
chmod +x "$BORG_HOME/drone.zsh"
ln -sf "$BORG_HOME/drone.zsh" "$BIN_DIR/drone"
info "  drone -> $BORG_HOME/drone.zsh"

if ! echo "$PATH" | tr ':' '\n' | grep -qx "$BIN_DIR"; then
    warn "$BIN_DIR is not in PATH. Add to ~/.zshrc:"
    warn '  export PATH="$HOME/.local/bin:$PATH"'
fi

# ── launchd labels: one resolver, one legacy migration ───────────────────────
#
# Every plist under launchd/ carries `{{LABEL}}` in its Label; the resolver in
# lib/launchd-label.zsh turns an agent name into `<prefix>.borg.<agent>` (prefix from
# $LAUNCHD_LABEL_PREFIX, else ${XDG_CONFIG_HOME:-~/.config}/launchd-prefix) or `borg.<agent>`
# when neither is set. `borg doctor` resolves through the same function, so the installer and the
# health check can never disagree about a label. The installed filename is always <label>.plist.
source "$BORG_HOME/lib/launchd-label.zsh"
LA_DIR="$HOME/Library/LaunchAgents"

# ONE-TIME MIGRATION. Before the prefix existed every label was hardcoded as
# `com.stillpoint-labs.borg.<agent>`. A machine that installed under that name and now resolves a
# different label would otherwise keep the old agent registered AND running (notifyd is a
# KeepAlive daemon) next to the new one — two fswatch daemons, two notifications per event, and a
# `borg doctor` that only knows the new name. So: when the legacy label differs from the resolved
# one, boot it out and delete its plist. When they are equal (prefix file says
# com.stillpoint-labs) this is a no-op. Sets LEGACY_BOOTED_OUT=1 when it actually unloaded one.
_launchd_retire_legacy() {
    local agent="$1" new_label="$2"
    local legacy="com.stillpoint-labs.borg.$agent"
    LEGACY_BOOTED_OUT=0
    [[ "$legacy" == "$new_label" ]] && return 0
    if launchctl list "$legacy" &>/dev/null; then
        info "  migrating: booting out legacy agent $legacy (now $new_label)"
        launchctl bootout "gui/$UID/$legacy" 2>/dev/null || true
        LEGACY_BOOTED_OUT=1
    fi
    if [[ -f "$LA_DIR/$legacy.plist" ]]; then
        rm -f "$LA_DIR/$legacy.plist"
        info "  migrating: removed legacy plist $LA_DIR/$legacy.plist"
    fi
    return 0
}

# ── 3. Install borg-notifyd daemon + LaunchAgent ─────────────────────────────

info "Installing borg-notifyd..."
chmod +x "$BORG_HOME/bin/borg-notifyd"
ln -sf "$BORG_HOME/bin/borg-notifyd" "$BIN_DIR/borg-notifyd"
info "  borg-notifyd -> $BORG_HOME/bin/borg-notifyd"

info "Installing borg-vinculum-watch..."
chmod +x "$BORG_HOME/bin/borg-vinculum-watch"
ln -sf "$BORG_HOME/bin/borg-vinculum-watch" "$BIN_DIR/borg-vinculum-watch"
info "  borg-vinculum-watch -> $BORG_HOME/bin/borg-vinculum-watch"

if ! command -v fswatch &>/dev/null; then
    warn "fswatch not found — installing via Homebrew (required by borg-notifyd)..."
    brew install fswatch 2>&1 | grep -E '(Installing|Already|Error)' || true
fi

NOTIFYD_LABEL="$(_borg_launchd_label notifyd)"
PLIST_SRC="$BORG_HOME/launchd/borg.notifyd.plist"
PLIST_DEST="$LA_DIR/$NOTIFYD_LABEL.plist"
NOTIFYD_BIN="$BIN_DIR/borg-notifyd"
LOG_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/borg"

mkdir -p "$LA_DIR" "$LOG_DIR"
_launchd_retire_legacy notifyd "$NOTIFYD_LABEL"

sed \
    -e "s|{{LABEL}}|$NOTIFYD_LABEL|g" \
    -e "s|{{NOTIFYD_BIN}}|$NOTIFYD_BIN|g" \
    -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
    "$PLIST_SRC" > "$PLIST_DEST"
info "  plist -> $PLIST_DEST"

if launchctl list "$NOTIFYD_LABEL" &>/dev/null 2>&1; then
    info "  reloading launchd agent..."
    launchctl bootout "gui/$UID/$NOTIFYD_LABEL" 2>/dev/null || true
fi
launchctl bootstrap "gui/$UID" "$PLIST_DEST"
info "  launchd agent bootstrapped."

# ── 3b. Install borg-cortex-watch daemon + LaunchAgent ───────────────────────

info "Installing borg-cortex-watch..."
chmod +x "$BORG_HOME/bin/borg-cortex-watch"
ln -sf "$BORG_HOME/bin/borg-cortex-watch" "$BIN_DIR/borg-cortex-watch"
info "  borg-cortex-watch -> $BORG_HOME/bin/borg-cortex-watch"

CORTEX_LABEL="$(_borg_launchd_label cortex-wake)"
CORTEX_PLIST_SRC="$BORG_HOME/launchd/borg.cortex-wake.plist"
CORTEX_PLIST_DEST="$LA_DIR/$CORTEX_LABEL.plist"
CORTEX_WATCH_BIN="$BIN_DIR/borg-cortex-watch"
_launchd_retire_legacy cortex-wake "$CORTEX_LABEL"

sed \
    -e "s|{{LABEL}}|$CORTEX_LABEL|g" \
    -e "s|{{CORTEX_WATCH_BIN}}|$CORTEX_WATCH_BIN|g" \
    -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
    "$CORTEX_PLIST_SRC" > "$CORTEX_PLIST_DEST"
info "  plist -> $CORTEX_PLIST_DEST"

if launchctl list "$CORTEX_LABEL" &>/dev/null 2>&1; then
    info "  reloading launchd agent..."
    launchctl bootout "gui/$UID/$CORTEX_LABEL" 2>/dev/null || true
fi
launchctl bootstrap "gui/$UID" "$CORTEX_PLIST_DEST"
info "  launchd agent bootstrapped."

# ── 3b2. Install borg-usage-watch daemon + LaunchAgent ───────────────────────
#
# BORG_USAGE_WATCH opt-out: default ON (installed/bootstrapped when unset or any value other
# than "0"). Set BORG_USAGE_WATCH=0 to skip installing/bootstrapping it entirely. If it is
# already bootstrapped from a previous run and the flag is now 0, bootout it so the opt-out
# actually takes effect on re-run.
USAGE_LABEL="$(_borg_launchd_label usage-watch)"
USAGE_PLIST_DEST="$LA_DIR/$USAGE_LABEL.plist"
# Retire the legacy label on BOTH branches: an opt-out that left the old agent running would not
# be an opt-out.
_launchd_retire_legacy usage-watch "$USAGE_LABEL"

if [[ "${BORG_USAGE_WATCH:-1}" == "0" ]]; then
    info "BORG_USAGE_WATCH=0 — skipping borg-usage-watch install."
    if launchctl list "$USAGE_LABEL" &>/dev/null 2>&1; then
        info "  removing previously-bootstrapped agent..."
        launchctl bootout "gui/$UID/$USAGE_LABEL" 2>/dev/null || true
    fi
else
    info "Installing borg-usage-watch (BORG_USAGE_WATCH=0 to opt out)..."
    chmod +x "$BORG_HOME/bin/borg-usage-watch"
    ln -sf "$BORG_HOME/bin/borg-usage-watch" "$BIN_DIR/borg-usage-watch"
    info "  borg-usage-watch -> $BORG_HOME/bin/borg-usage-watch"

    USAGE_PLIST_SRC="$BORG_HOME/launchd/borg.usage-watch.plist"
    USAGE_WATCH_BIN="$BIN_DIR/borg-usage-watch"
    USAGE_PATH_VALUE="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    USAGE_SAMPLES="${XDG_STATE_HOME:-$HOME/.local/state}/borg/usage-samples.jsonl"
    USAGE_WATCH_LOG="${XDG_STATE_HOME:-$HOME/.local/state}/borg/usage-watch.log"

    sed \
        -e "s|{{LABEL}}|$USAGE_LABEL|g" \
        -e "s|{{USAGE_WATCH_BIN}}|$USAGE_WATCH_BIN|g" \
        -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
        -e "s|{{USER}}|$USER|g" \
        -e "s|{{HOME}}|$HOME|g" \
        -e "s|{{PATH_VALUE}}|$USAGE_PATH_VALUE|g" \
        "$USAGE_PLIST_SRC" > "$USAGE_PLIST_DEST"
    info "  plist -> $USAGE_PLIST_DEST"

    if launchctl list "$USAGE_LABEL" &>/dev/null 2>&1; then
        info "  reloading launchd agent..."
        launchctl bootout "gui/$UID/$USAGE_LABEL" 2>/dev/null || true
    fi
    launchctl bootstrap "gui/$UID" "$USAGE_PLIST_DEST"
    info "  launchd agent bootstrapped."

    # Verify it actually produces output. Depends on #68 (idle polls also write a row); on
    # current main, an idle poll writes NO row, so this check is only meaningful once #68 lands.
    # An absent new row after kickstart is treated as informational, not fatal — a fresh machine
    # may have no claude panes running, but with #68 that legitimately yields an "idle" row, so
    # any new row (including an idle one) counts as pass.
    mkdir -p "$(dirname "$USAGE_SAMPLES")"
    BEFORE_COUNT=0
    [[ -f "$USAGE_SAMPLES" ]] && BEFORE_COUNT=$(wc -l < "$USAGE_SAMPLES" | tr -d ' ')

    # Adaptive cadence (bin/borg-usage-watch) can legitimately skip a probe if the last sample is
    # younger than its due interval — correct in steady state, but it would make THIS verification
    # kickstart a false negative on every reinstall of an already-running poller. A launchd job's
    # env comes only from the plist, never from this shell, so an env var can't reach the
    # kickstarted process; a shared sentinel FILE is the one channel that crosses that boundary.
    # The script deletes it after one forced probe.
    touch "${XDG_STATE_HOME:-$HOME/.local/state}/borg/usage-watch.force-probe"

    info "  verifying usage-watch produces output (kickstart + poll up to 30s)..."
    launchctl kickstart -k "gui/$UID/$USAGE_LABEL" 2>/dev/null || true

    VERIFIED=0
    for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
        sleep 2
        AFTER_COUNT=0
        [[ -f "$USAGE_SAMPLES" ]] && AFTER_COUNT=$(wc -l < "$USAGE_SAMPLES" | tr -d ' ')
        if (( AFTER_COUNT > BEFORE_COUNT )); then
            VERIFIED=1
            break
        fi
    done

    if (( VERIFIED )); then
        info "  usage-watch verified: new sample row written."
    else
        warn "usage-watch did not produce a new sample within 30s."
        warn "  Check: $USAGE_WATCH_LOG"
        warn "  Then run: borg doctor"
    fi
fi

# ── 3c. Install borg-reap daemon + LaunchAgent ───────────────────────────────

info "Installing borg-reap (hourly worktree reaper)..."

REAP_LABEL="$(_borg_launchd_label reap)"
REAP_PLIST_SRC="$BORG_HOME/launchd/borg.reap.plist"
REAP_PLIST_DEST="$LA_DIR/$REAP_LABEL.plist"
BORG_BIN="$BIN_DIR/borg"
_launchd_retire_legacy reap "$REAP_LABEL"

sed \
    -e "s|{{LABEL}}|$REAP_LABEL|g" \
    -e "s|{{BORG_BIN}}|$BORG_BIN|g" \
    -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
    "$REAP_PLIST_SRC" > "$REAP_PLIST_DEST"
info "  plist -> $REAP_PLIST_DEST"

if launchctl list "$REAP_LABEL" &>/dev/null 2>&1; then
    info "  reloading launchd agent..."
    launchctl bootout "gui/$UID/$REAP_LABEL" 2>/dev/null || true
fi
launchctl bootstrap "gui/$UID" "$REAP_PLIST_DEST"
info "  launchd agent bootstrapped (runs hourly; logs -> $LOG_DIR/reap.{stdout,stderr}.log)."

# ── borg-pr-watch ─────────────────────────────────────────────────────────────
#
# DEFAULT-OFF, and it is the only agent here that is. Every other launchd job in this installer
# observes or tidies; this one can POST to GitHub under the user's own account when a stamped PR's
# head moves. An installer that silently arms an unattended poster is not a choice the user made,
# so the plist is written but NOT bootstrapped unless BORG_PR_WATCH_ENABLED=1. The command to arm it
# is printed either way.
info "Installing borg-pr-watch (PR activity watcher)..."

PRWATCH_LABEL="$(_borg_launchd_label pr-watch)"
PRWATCH_PLIST_SRC="$BORG_HOME/launchd/borg.pr-watch.plist"
PRWATCH_PLIST_DEST="$LA_DIR/$PRWATCH_LABEL.plist"
_launchd_retire_legacy pr-watch "$PRWATCH_LABEL"
PRWATCH_LEGACY_WAS_ARMED=$LEGACY_BOOTED_OUT

sed \
    -e "s|{{LABEL}}|$PRWATCH_LABEL|g" \
    -e "s|{{BORG_ROOT}}|$BORG_HOME|g" \
    -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
    "$PRWATCH_PLIST_SRC" > "$PRWATCH_PLIST_DEST"
info "  plist -> $PRWATCH_PLIST_DEST"

if [[ "${BORG_PR_WATCH_ENABLED:-0}" == "1" ]]; then
    if launchctl list "$PRWATCH_LABEL" &>/dev/null 2>&1; then
        info "  reloading launchd agent..."
        launchctl bootout "gui/$UID/$PRWATCH_LABEL" 2>/dev/null || true
    fi
    launchctl bootstrap "gui/$UID" "$PRWATCH_PLIST_DEST"
    info "  launchd agent bootstrapped (every 600s; MAY POST allowlisted comments)."
else
    # The user armed this by hand under the legacy label and the migration just unloaded it. The
    # default-OFF rule still wins (arming is the user's choice, not the installer's), so say so
    # loudly instead of silently leaving a watcher they had running switched off.
    if (( PRWATCH_LEGACY_WAS_ARMED )); then
        warn "borg-pr-watch WAS armed under its legacy label and is now unloaded by the rename."
    fi
    info "  NOT armed (default). It can post to GitHub, so arming is opt-in."
    info "  To arm:   launchctl bootstrap gui/$UID $PRWATCH_PLIST_DEST"
    info "  To audit: ./bin/borg-pr-watch    (no --apply: reports what it WOULD post)"
fi

# ── 3d. Install borg-memory-gate daemon + LaunchAgent ────────────────────────
#
# Phase 1.6 of the cairn-decommission directive — the load-bearing step: one recurring,
# unattended job that checks the auto-memory read instrument (bin/memory-hits-report) against
# its pre-registered < 0.2 reads/session threshold and delivers a verdict through a channel that
# interrupts (macOS notification + a loud SessionStart context block), not just a log.

info "Installing borg-memory-gate (daily auto-memory read-instrument check)..."

chmod +x "$BORG_HOME/bin/borg-memory-gate"
ln -sf "$BORG_HOME/bin/borg-memory-gate" "$BIN_DIR/borg-memory-gate"
info "  borg-memory-gate -> $BORG_HOME/bin/borg-memory-gate"

MEMORY_GATE_LABEL="$(_borg_launchd_label memory-gate)"
MEMORY_GATE_PLIST_SRC="$BORG_HOME/launchd/borg.memory-gate.plist"
MEMORY_GATE_PLIST_DEST="$LA_DIR/$MEMORY_GATE_LABEL.plist"
MEMORY_GATE_BIN="$BIN_DIR/borg-memory-gate"
MEMORY_GATE_PATH_VALUE="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
_launchd_retire_legacy memory-gate "$MEMORY_GATE_LABEL"

sed \
    -e "s|{{LABEL}}|$MEMORY_GATE_LABEL|g" \
    -e "s|{{MEMORY_GATE_BIN}}|$MEMORY_GATE_BIN|g" \
    -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
    -e "s|{{USER}}|$USER|g" \
    -e "s|{{HOME}}|$HOME|g" \
    -e "s|{{PATH_VALUE}}|$MEMORY_GATE_PATH_VALUE|g" \
    "$MEMORY_GATE_PLIST_SRC" > "$MEMORY_GATE_PLIST_DEST"
info "  plist -> $MEMORY_GATE_PLIST_DEST"

if launchctl list "$MEMORY_GATE_LABEL" &>/dev/null 2>&1; then
    info "  reloading launchd agent..."
    launchctl bootout "gui/$UID/$MEMORY_GATE_LABEL" 2>/dev/null || true
fi
launchctl bootstrap "gui/$UID" "$MEMORY_GATE_PLIST_DEST"
info "  launchd agent bootstrapped (runs daily; logs -> $LOG_DIR/memory-gate.{stdout,stderr}.log)."

# Kickstart once so Phase 1.6's proof obligation ("fires once, unattended, with nobody
# remembering it") gets its first real, unprompted run right now rather than waiting up to 24h
# for the first StartInterval tick.
info "  kickstarting first run..."
launchctl kickstart -k "gui/$UID/$MEMORY_GATE_LABEL" 2>/dev/null || true

# ── 3d2. Weekly eval sweep (opt-in: it SPENDS MONEY, capped by sweep_cap_usd) ──────
#
# BORG_EVAL_SWEEP=1 installs and bootstraps the agent; BORG_EVAL_SWEEP=0 is the teardown (booted out, plist
# removed); unset leaves whatever is there alone. Opt-in, like borg-pr-watch, because a paid job must not appear on
# a machine (or a CI runner) that only ran ./install.sh. It never kickstarts: the first run is an explicit
# `launchctl kickstart`, because installing must not spend.
EVAL_SWEEP_LABEL="$(_borg_launchd_label eval-sweep)"
EVAL_SWEEP_PLIST_DEST="$LA_DIR/$EVAL_SWEEP_LABEL.plist"
case "${BORG_EVAL_SWEEP:-}" in
    1)
        info "Installing the weekly eval sweep (Sunday 04:00; BORG_EVAL_SWEEP=0 removes it)..."
        EVAL_SWEEP_CLAUDE=""
        if [[ -f "$BORG_HOME/lib/borg/claude-bin.sh" ]]; then
            source "$BORG_HOME/lib/borg/claude-bin.sh" 2>/dev/null
            borg_resolve_claude_bin 2>/dev/null && EVAL_SWEEP_CLAUDE="$BORG_CLAUDE_BIN"
        fi
        [[ -n "$EVAL_SWEEP_CLAUDE" ]] || warn "  claude not found: the sweep will record an error for every case until it is"
        EVAL_SWEEP_PYTHON="$BORG_HOME/.venv/bin/python"
        [[ -x "$EVAL_SWEEP_PYTHON" ]] || EVAL_SWEEP_PYTHON="$(command -v python3)"
        EVAL_SWEEP_PATH_VALUE="$HOME/.local/bin"
        [[ -n "$EVAL_SWEEP_CLAUDE" ]] && EVAL_SWEEP_PATH_VALUE="$EVAL_SWEEP_PATH_VALUE:${EVAL_SWEEP_CLAUDE%/*}"
        EVAL_SWEEP_PATH_VALUE="$EVAL_SWEEP_PATH_VALUE:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        mkdir -p "$LA_DIR" "$LOG_DIR"
        sed \
            -e "s|{{LABEL}}|$EVAL_SWEEP_LABEL|g" \
            -e "s|{{PYTHON_BIN}}|$EVAL_SWEEP_PYTHON|g" \
            -e "s|{{BORG_ROOT}}|$BORG_HOME|g" \
            -e "s|{{CLAUDE_BIN}}|$EVAL_SWEEP_CLAUDE|g" \
            -e "s|{{XDG_STATE_HOME}}|${XDG_STATE_HOME:-$HOME/.local/state}|g" \
            -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
            -e "s|{{USER}}|$USER|g" \
            -e "s|{{HOME}}|$HOME|g" \
            -e "s|{{PATH_VALUE}}|$EVAL_SWEEP_PATH_VALUE|g" \
            "$BORG_HOME/launchd/borg.eval-sweep.plist" > "$EVAL_SWEEP_PLIST_DEST"
        info "  plist -> $EVAL_SWEEP_PLIST_DEST"
        if launchctl list "$EVAL_SWEEP_LABEL" &>/dev/null 2>&1; then
            info "  reloading launchd agent..."
            launchctl bootout "gui/$UID/$EVAL_SWEEP_LABEL" 2>/dev/null || true
        fi
        launchctl bootstrap "gui/$UID" "$EVAL_SWEEP_PLIST_DEST"
        info "  launchd agent bootstrapped (weekly; logs -> $LOG_DIR/eval-sweep.{stdout,stderr}.log). Not run yet:"
        info "  first run:  launchctl kickstart -k gui/$UID/$EVAL_SWEEP_LABEL"
        ;;
    0)
        info "BORG_EVAL_SWEEP=0 — removing the weekly eval sweep agent."
        if launchctl list "$EVAL_SWEEP_LABEL" &>/dev/null 2>&1; then
            launchctl bootout "gui/$UID/$EVAL_SWEEP_LABEL" 2>/dev/null || true
        fi
        rm -f "$EVAL_SWEEP_PLIST_DEST"
        ;;
    *)
        if [[ -f "$EVAL_SWEEP_PLIST_DEST" ]]; then
            info "Weekly eval sweep already installed, left alone (BORG_EVAL_SWEEP=1 re-renders it, =0 removes it)."
        else
            info "Weekly eval sweep NOT installed (it spends money, so it is opt-in: BORG_EVAL_SWEEP=1 ./install.sh)."
        fi
        ;;
esac

# ── 3e. Extension agents: drop-in launchd templates ──────────────────────────
#
# borg's installer is the ONLY launchd installer on the machine. Anything else that wants a
# LaunchAgent (dotfiles, a repository) drops `<name>.plist.tmpl` (file or symlink) into
# ${XDG_CONFIG_HOME:-~/.config}/borg/extensions/launchd/ and gets rendered through the SAME
# placeholders the built-in plists use — {{LABEL}} {{HOME}} {{USER}} {{LOG_DIR}} {{PATH_VALUE}} —
# then bootout-if-loaded + bootstrap, exactly like the agents above. Label = <prefix>.<name>, or
# local.<name> with no prefix (lib/launchd-label.zsh). `borg doctor` lists them (registration only).
#
# NO legacy migration here on purpose: the operator retires any pre-borg labels by hand, once.
EXT_PATH_VALUE="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

_launchd_install_extensions() {
    local ext_dir templates tmpl name label dest count=0
    ext_dir=$(_borg_launchd_ext_dir)
    templates=$(_borg_launchd_ext_templates)
    if [[ -z "$templates" ]]; then
        info "No extension launchd templates in $ext_dir — skipping."
        return 0
    fi
    info "Installing extension launchd agents from $ext_dir..."
    while IFS= read -r tmpl; do
        [[ -n "$tmpl" ]] || continue
        name=$(_borg_launchd_ext_name "$tmpl")
        label=$(_borg_launchd_ext_label "$name")
        dest="$LA_DIR/$label.plist"
        # A regular file, never a symlink: launchd reads what is on disk at bootstrap, and a
        # symlink into a repo that later moves is a silently dead agent.
        [[ -L "$dest" ]] && rm -f "$dest"
        sed \
            -e "s|{{LABEL}}|$label|g" \
            -e "s|{{HOME}}|$HOME|g" \
            -e "s|{{USER}}|$USER|g" \
            -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
            -e "s|{{PATH_VALUE}}|$EXT_PATH_VALUE|g" \
            "$tmpl" > "$dest"
        if command -v plutil &>/dev/null && ! plutil -lint "$dest" &>/dev/null; then
            warn "  $name: rendered plist fails plutil -lint — skipped, NOT bootstrapped ($dest)"
            rm -f "$dest"
            continue
        fi
        info "  $name -> $dest"
        if launchctl list "$label" &>/dev/null 2>&1; then
            info "  reloading launchd agent $label..."
            launchctl bootout "gui/$UID/$label" 2>/dev/null || true
        fi
        launchctl bootstrap "gui/$UID" "$dest"
        info "  launchd agent bootstrapped: $label"
        count=$(( count + 1 ))
    done <<< "$templates"
    info "  $count extension agent(s) installed."
    return 0
}

_launchd_install_extensions

# ── 4. Hooks, skills, config, registry → borg setup ──────────────────────────

info "Running borg setup..."
"$BORG_HOME/borg.zsh" setup

# ── 4b. borg-resume watcher job + global allowlist (S12) ─────────────────────
#
# Runs AFTER `borg setup` so ~/.claude/bin/borg-resume and ~/.claude/lib/borg are already in place. The
# watcher is a LaunchAgent (every 30s, RunAtLoad off). The three D10 allowlist entries are NOT merged here:
# `borg setup` owns settings.json and carries them from config/claude/settings.base.json. BORG_RESUME_WATCH=0
# is the opt-out for both (watcher booted out and not installed, allowlist entries not merged).
source "$BORG_HOME/lib/resume-install.sh"

info "Installing borg-resume watcher (launchd, every 30s)..."
RESUME_LABEL="$(_borg_launchd_label resume-watch)"
_launchd_retire_legacy resume-watch "$RESUME_LABEL"
borg_resume_install_watcher "$BORG_HOME" "$RESUME_LABEL" "$LA_DIR" "$LOG_DIR"

# ── 5. Plugin detection ──────────────────────────────────────────────────────

# Plugin check (REQUIRED): borg hooks are now owned by the borg-collective plugin.
# Without the plugin installed, no hooks fire. Detect and offer installation.
_plugin_installed=0
if command -v claude &>/dev/null; then
    if claude plugin list 2>/dev/null | grep -q "borg-collective" 2>/dev/null; then
        _plugin_installed=1
    fi
fi

if [[ "$_plugin_installed" -eq 0 ]]; then
    echo ""
    warn "borg-collective plugin NOT detected in Claude Code."
    echo ""
    echo "  The plugin owns hook registration (SessionStart, Stop, Notification, etc.)."
    echo "  Without it, borg lifecycle hooks will NOT fire."
    echo ""
    echo "  Install the plugin:"
    echo "    claude plugin install borg-collective@noah-local"
    echo ""
    if [[ "$QUIET" -eq 0 ]]; then
        printf "  Install it now? [y/N] "
        read -r "_plugin_reply"
        if [[ "${_plugin_reply:-N}" =~ ^[Yy]$ ]]; then
            if claude plugin install borg-collective@noah-local 2>&1; then
                info "Plugin installed."
            else
                warn "Plugin install failed. Run manually: claude plugin install borg-collective@noah-local"
            fi
        fi
    fi
fi

# ── 6. Summary ────────────────────────────────────────────────────────────────

echo ""
info "Installation complete."
echo ""
echo "  The Borg workflow:"
echo "    1. drone feature <repository> <branch> create worktree + branch, launch Claude"
echo "    2. /borg-plan                      lock objectives + acceptance criteria"
echo "    3. (implement)"
echo "    4. /simplify                       review changed code before committing"
echo "    5. /borg-link-up + git commit     flush session state, document milestone"
echo "    6. borg next / Ctrl+Space >        what needs attention? jump there."
echo ""
echo "  borg commands:"
echo "    borg next [--switch]      Single recommendation + jump there"
echo "    borg link [repository]    The Queen's overview at the workspace root; ONE directory's page anywhere else"
echo "    borg switch <repository>  fzf picker → jump to repository tmux window"
echo "    borg scan                 Discover repositories from session history"
echo "    borg help                 All borg commands"
echo ""
echo "  drone commands:"
echo "    drone up [repository]      Start container + tmux window"
echo "    drone down [repository]    Stop container + remove window"
echo "    drone claude [repository]  Launch Claude Code in repository window"
echo "    drone restart [all]        Restart containers"
echo "    drone help                 All drone commands"
echo ""
echo "  Skills installed:"
for skill_dir in "$BORG_HOME/skills/"*/(N); do
    [[ -d "$skill_dir" ]] && echo "    /$(basename "$skill_dir")"
done
echo ""
if command -v cortex &>/dev/null; then
    echo "  CoCo integration: active"
    echo "    borg link shows [X] badge for Cortex Code repositories"
    echo "    borg scan discovers CoCo sessions from conversations/"
    echo "    Stop hook fires on CoCo sessions → registry update + checkpoint nudge"
    echo ""
fi
echo "  Community skills (run in Claude Code):"
echo "    /plugin marketplace add alirezarezvani/claude-skills"
echo "    Adds: Boris Cherny's 57-tip framework, Scope Guard, 205+ engineering skills"
echo ""
echo "  Environment variables:"
echo "    BORG_ORCHESTRATOR_ROOT=\$HOME/dev   workspace root (where the Queen runs)"
echo "    BORG_ROOT=$BORG_HOME    install path of the borg source tree"
echo ""
echo "  Optional: ~/.config/borg/config.zsh for work/life boundaries"
echo "    BORG_WORK_HOURS=\"09:00-18:00\""
echo "    BORG_WORK_PROJECTS=\"api-service,internal-tools\""
echo "    BORG_MAX_ACTIVE=3"
echo ""
echo "  tmux session: 'borg' (rename your existing 'dev' session with: tmux rename-session borg)"
echo ""
