#!/usr/bin/env bash
# scripts/build-plugin.sh — build the publishable plugin subset from this repo.
#
# Source of truth: $BORG_ROOT (or the directory containing this script's parent)
# Plugin target:   $HOME/dev/claude-plugins/borg-collective/  (or PLUGIN_DIR_OVERRIDE)
#
# What this builds:
#   skills/       — whole skill directories: SKILL.md plus references/ (mirrored, stale files removed)
#   hooks/        — curated self-contained hooks (NO source of ~/.claude/lib)
#   agents/       — borg-nanoprobe.md subagent definition
#   hooks.json    — regenerated hook wiring for all shipped hooks
#   plugin.json   — version SYNCED from the VERSION file into .claude-plugin/plugin.json
#   marketplace.json — ensure borg-collective entry is present (idempotent)
#
# Self-containment contract for hooks that reference borg state/registry:
#   1. All helpers from lib/borg-hooks.sh are INLINED — no source path references. A hook marks the
#      lib-resolution lines it wants replaced with '# >>> borg-hooks.sh' ... '# <<< borg-hooks.sh'.
#   2. CLI-calling hooks (those that depend on the borg CLI being present) begin with:
#        command -v borg >/dev/null 2>&1 || exit 0
#      The lifecycle hooks (borg-link-down/up, borg-notify, borg-nanoprobe-log)
#      also carry this guard because they write to ~/.config/borg/ which only
#      exists when borg is installed. Safety guard hooks (the trailing 0 argument, needs_borg) never
#      carry it: a guard that exits 0 when borg is missing enforces nothing (#571).
#
# Usage:
#   ./scripts/build-plugin.sh [--dry-run] [-h | --help]
#
# In --dry-run mode, no files are written; the script prints what would change.
# Invoked automatically by 'borg setup' (idempotent).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."

# Discover the marketplace root. Preference order:
#   1. PLUGIN_DIR_OVERRIDE (explicit override, for testing)
#   2. $BORG_ORCHESTRATOR_ROOT/claude-plugins  (workspace-relative)
#   3. $HOME/dev/claude-plugins                (conventional default)
# We derive PLUGIN_DIR as the borg-collective package subdir inside that root.
if [[ -n "${PLUGIN_DIR_OVERRIDE:-}" ]]; then
    PLUGIN_DIR="$PLUGIN_DIR_OVERRIDE"
else
    _ORCHESTRATOR_ROOT="${BORG_ORCHESTRATOR_ROOT:-$HOME/dev}"
    _MARKETPLACE_ROOT="${_ORCHESTRATOR_ROOT}/claude-plugins"
    PLUGIN_DIR="${_MARKETPLACE_ROOT}/borg-collective"
fi

DRY_RUN=0

_usage() {
    cat <<'USAGE'
Usage: scripts/build-plugin.sh [--dry-run] [-h | --help]

Build the publishable plugin subset from this repo into the plugin directory.

Options:
  --dry-run     Write nothing; print what would change.
  -h, --help    Print this usage and exit 0 without building.

Environment:
  PLUGIN_DIR_OVERRIDE      Build into this directory instead of the default.
  BORG_ORCHESTRATOR_ROOT   Workspace root; the default destination is
                           $BORG_ORCHESTRATOR_ROOT/claude-plugins/borg-collective
                           (BORG_ORCHESTRATOR_ROOT defaults to $HOME/dev).

With no PLUGIN_DIR_OVERRIDE the default destination is the LIVE plugin that
every Claude Code session loads. Set PLUGIN_DIR_OVERRIDE to a scratch directory
when testing.

An unknown argument prints this usage to stderr and exits 2 without building.
USAGE
}

for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        -h|--help) _usage; exit 0 ;;
        *) echo "build-plugin.sh: unknown argument: $arg" >&2; _usage >&2; exit 2 ;;
    esac
done

# ── Helpers ───────────────────────────────────────────────────────────────────

_info()  { echo "▸ $*"; }
_dry()   { echo "[dry-run] $*"; }
_warn()  { echo "▸ WARN: $*" >&2; }

_copy_if_changed() {
    local src="$1" dst="$2"
    local label="${3:-$dst}"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        if ! diff -q "$src" "$dst" >/dev/null 2>&1; then
            _dry "would update: $label"
        fi
        return
    fi
    mkdir -p "$(dirname "$dst")"
    if ! diff -q "$src" "$dst" >/dev/null 2>&1; then
        cp "$src" "$dst"
        _info "  updated: $label"
    fi
}

_write_if_changed() {
    local content="$1" dst="$2"
    local label="${3:-$dst}"
    local tmp
    tmp=$(mktemp)
    printf '%s' "$content" > "$tmp"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        if ! diff -q "$tmp" "$dst" >/dev/null 2>&1; then
            _dry "would update: $label"
        fi
        rm -f "$tmp"
        return
    fi
    mkdir -p "$(dirname "$dst")"
    if ! diff -q "$tmp" "$dst" >/dev/null 2>&1; then
        mv "$tmp" "$dst"
        _info "  updated: $label"
    else
        rm -f "$tmp"
    fi
}

# ── Ensure plugin target dir exists (create on first run) ────────────────────

if [[ ! -d "$PLUGIN_DIR" ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
        _dry "would create plugin dir: $PLUGIN_DIR"
    else
        mkdir -p "$PLUGIN_DIR"
        _info "Created plugin dir: $PLUGIN_DIR"
    fi
fi

_info "Building borg-collective plugin from source..."
_info "  src:  $REPO_ROOT"
_info "  dest: $PLUGIN_DIR"
[[ "$DRY_RUN" -eq 1 ]] && _info "  (dry-run — no files written)"
echo ""

# ── Phase 1: Skills ───────────────────────────────────────────────────────────

_info "Phase 1: Skills"
SKILLS_SRC="$REPO_ROOT/skills"
SKILLS_DST="$PLUGIN_DIR/skills"

if [[ ! -d "$SKILLS_SRC" ]]; then
    _warn "skills/ not found in source repo — skipping"
else
    skills_changed=0
    for skill_dir in "$SKILLS_SRC"/*/; do
        skill_name="${skill_dir%/}"
        skill_name="${skill_name##*/}"

        [[ -f "${skill_dir}SKILL.md" ]] || continue

        if [[ ! -d "$SKILLS_DST/$skill_name" ]]; then
            if [[ "$DRY_RUN" -eq 1 ]]; then
                _dry "would create skill dir: $skill_name"
            else
                mkdir -p "$SKILLS_DST/$skill_name"
                _info "  created skill dir: $skill_name"
            fi
        fi

        # Mirror the whole skill directory: every regular file (references/ and the like), recursively.
        while IFS= read -r rel; do
            rel="${rel#./}"
            src_file="${skill_dir}${rel}"
            dst_file="$SKILLS_DST/$skill_name/$rel"
            if ! diff -q "$src_file" "$dst_file" >/dev/null 2>&1; then
                if [[ "$DRY_RUN" -eq 1 ]]; then
                    _dry "would sync skill file: $skill_name/$rel"
                else
                    mkdir -p "$(dirname "$dst_file")"
                    cp "$src_file" "$dst_file"
                    _info "  synced skill file: $skill_name/$rel"
                fi
                skills_changed=$((skills_changed + 1))
            fi
        done < <(cd "$skill_dir" && find . -type f -not -path '*/.*' | LC_ALL=C sort)

        # Remove mirror files whose source is gone, so a deleted reference does not linger.
        if [[ -d "$SKILLS_DST/$skill_name" ]]; then
            while IFS= read -r rel; do
                rel="${rel#./}"
                [[ -f "${skill_dir}${rel}" ]] && continue
                if [[ "$DRY_RUN" -eq 1 ]]; then
                    _dry "would remove skill file: $skill_name/$rel"
                else
                    rm -f "$SKILLS_DST/$skill_name/$rel"
                    _info "  removed skill file: $skill_name/$rel"
                fi
                skills_changed=$((skills_changed + 1))
            done < <(cd "$SKILLS_DST/$skill_name" && find . -type f -not -path '*/.*' | LC_ALL=C sort)
        fi
    done
    # Prune: a skill directory in the mirror with no source SKILL.md (retired or folded in source) would
    # otherwise keep loading from the plugin build forever, and its stale files would register as a live skill.
    for _stale_dir in "$SKILLS_DST"/*/; do
        [[ -f "${_stale_dir}SKILL.md" ]] || continue
        _stale_name="${_stale_dir%/}"
        _stale_name="${_stale_name##*/}"
        [[ -f "$SKILLS_SRC/$_stale_name/SKILL.md" ]] && continue
        if [[ "$DRY_RUN" -eq 1 ]]; then
            _dry "would prune stale skill dir: $_stale_name"
        else
            rm -rf "${SKILLS_DST:?}/$_stale_name"
            _info "  pruned stale skill dir: $_stale_name"
        fi
        skills_changed=$((skills_changed + 1))
    done
    if [[ "$skills_changed" -eq 0 ]]; then
        _info "  all skills in sync"
    fi
fi

# ── Phase 2: Self-contained hooks ────────────────────────────────────────────

_info "Phase 2: Hooks"
HOOKS_SRC="$REPO_ROOT/hooks"
HOOKS_DST="$PLUGIN_DIR/hooks"
LIB_SRC="$REPO_ROOT/lib"

if [[ "$DRY_RUN" -eq 0 ]]; then
    mkdir -p "$HOOKS_DST"
fi

# Load the shared lib content so we can inline it into hooks that need it.
LIB_FILE="$LIB_SRC/borg-hooks.sh"
REAPER_FILE="$LIB_SRC/reaper.sh"

if [[ ! -f "$LIB_FILE" ]]; then
    _warn "lib/borg-hooks.sh not found — cannot build self-contained hooks"
    exit 1
fi

# Strip the trailing 'source reaper.sh' line (it's inlined separately) and
# extract the helpers as a self-contained block to embed in hooks that need it.
_HOOKS_LIB_CONTENT=$(sed '/^source.*reaper\.sh/d' "$LIB_FILE")
_REAPER_CONTENT=$(cat "$REAPER_FILE" 2>/dev/null || true)

# The embedded lib block: helpers from borg-hooks.sh + reaper.sh, inlined.
# Wrapped in a marker comment so the build is auditable.
_embedded_lib() {
cat <<'__LIBEOF__'
# ── Inlined helpers (borg-hooks.sh + reaper.sh) — no external source deps ────
__LIBEOF__
echo "$_HOOKS_LIB_CONTENT"
echo ""
echo "# ── Inlined: reaper.sh ──────────────────────────────────────────────────────"
echo "$_REAPER_CONTENT"
echo "# ── End inlined helpers ─────────────────────────────────────────────────────"
echo ""
}

# Build a self-contained hook by:
#   1. Preserving the shebang and leading comment block.
#   2. Inserting the borg guard + PATH setup (if the hook uses borg state).
#   3. Inlining the lib helpers where the 'source ...' line was.
#
# Usage: _build_self_contained_hook <src_hook> <dst_hook> <needs_lib: 0|1> [needs_borg: 0|1, default 1]
# needs_borg=0 is for safety guards: no 'command -v borg' early exit (see the guard block below).
_build_self_contained_hook() {
    local src="$1" dst="$2" needs_lib="${3:-1}" needs_borg="${4:-1}"
    local label="${dst##*/}"

    if [[ ! -f "$src" ]]; then
        _warn "hook not found: $src — skipping"
        return
    fi

    local tmp
    tmp=$(mktemp)

    # ── Shebang line (always first) ──────────────────────────────────────────
    head -1 "$src" > "$tmp"

    # ── Borg guard: hooks that write to ~/.config/borg/ need borg installed ──
    # Lifecycle hooks (link-down, link-up, notify, nanoprobe-log) depend on the borg registry/state
    # infrastructure, so they are no-ops on machines without borg (needs_borg=1). A safety guard hook
    # (needs_borg=0) must NEVER get this line: it would exit 0 before checking anything and turn the
    # enforcement off wherever borg is not on PATH (#571).
    {
        printf '# Built by scripts/build-plugin.sh — self-contained, no external source deps.\n'
        if [[ "$needs_borg" -eq 1 ]]; then
            printf 'command -v borg >/dev/null 2>&1 || exit 0\n'
        fi
        printf '\n'
    } >> "$tmp"

    # ── Rest of the original hook (skip shebang; replace source line with lib) ──
    local in_comment_block=1 skipping_until=""
    while IFS= read -r line; do
        # A hook that sources the lib carries a marked resolution block (script-relative first, installed
        # copy second, guarded). The inlined helpers replace the WHOLE block, so the plugin copy keeps no
        # path resolution and no reference to ~/.claude/lib. Whatever follows the closing marker (the
        # fail-open `declare -F` checks) stays, and is satisfied by the inlined functions. A second marked
        # block, '# >>> promote-next.sh', inlines lib/promote-next.sh the same way (the plan-slug reader), and
        # '# >>> plan-resolve.sh' inlines lib/plan-resolve.sh (the plan resolver).
        if [[ -n "$skipping_until" ]]; then
            [[ "$line" == "$skipping_until"* ]] && skipping_until=""
            continue
        fi
        if [[ "$needs_lib" -eq 1 && "$line" == "# >>> borg-hooks.sh"* ]]; then
            _embedded_lib >> "$tmp"
            skipping_until="# <<< borg-hooks.sh"
            continue
        fi
        if [[ "$needs_lib" -eq 1 && "$line" == "# >>> promote-next.sh"* ]]; then
            sed '1{/^#!/d;}' "$LIB_SRC/promote-next.sh" >> "$tmp"
            skipping_until="# <<< promote-next.sh"
            continue
        fi
        # '# >>> plan-resolve.sh' inlines lib/plan-resolve.sh (the shared plan resolver). Not gated on needs_lib:
        # pre-commit-remind.sh inlines no other lib and still reads the plan.
        if [[ "$line" == "# >>> plan-resolve.sh"* ]]; then
            sed '1{/^#!/d;}' "$LIB_SRC/plan-resolve.sh" >> "$tmp"
            skipping_until="# <<< plan-resolve.sh"
            continue
        fi

        # Track when we leave the leading comment block (first non-blank, non-# line)
        if [[ "$in_comment_block" -eq 1 ]]; then
            if [[ "$line" != "#"* && -n "$line" ]]; then
                in_comment_block=0
            fi
        fi

        # Replace 'source .../borg-hooks.sh' with the inlined lib.
        #
        # NOT GATED ON DRY_RUN, and it used to be. $tmp is a mktemp scratch file that the dry-run
        # branch below deletes without ever moving, so skipping the inline saved nothing — it only
        # made the dry run compose DIFFERENT BYTES from the real build, then diff that lib-less
        # candidate against a lib-full destination. Every one of the 5 lib-inlining hooks therefore
        # reported "would update" on every invocation, unconditionally, whether or not anything had
        # changed. That false positive was believed and recorded as real drift in
        # docs/plans/directives/2026-08-08-cairn-decommission-and-unconditional-block.md. A --dry-run
        # that cannot say "unchanged" is not a dry run; it is noise with a prefix.
        if [[ "$needs_lib" -eq 1 && "$line" =~ ^[[:space:]]*source.*borg-hooks\.sh ]]; then
            _embedded_lib >> "$tmp"
            continue
        fi

        printf '%s\n' "$line" >> "$tmp"
    done < <(tail -n +2 "$src")

    # An opening marker with no closing one would silently drop the rest of the hook: refuse to build.
    if [[ -n "$skipping_until" ]]; then
        rm -f "$tmp"
        _warn "$label: an opening marker has no '$skipping_until' — refusing to build a truncated hook"
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        if ! diff -q "$tmp" "$dst" >/dev/null 2>&1; then
            _dry "would update hook: $label"
        fi
        rm -f "$tmp"
        return
    fi

    mkdir -p "$(dirname "$dst")"
    if ! diff -q "$tmp" "$dst" >/dev/null 2>&1; then
        mv "$tmp" "$dst"
        chmod +x "$dst"
        _info "  built hook: $label"
    else
        rm -f "$tmp"
        _info "  hook unchanged: $label"
    fi
}

# Hooks that are already self-contained (no lib source): copy as-is with guard.
_build_self_contained_hook "$HOOKS_SRC/bash-guard.sh"        "$HOOKS_DST/bash-guard.sh"        0 0
_build_self_contained_hook "$HOOKS_SRC/pre-commit-remind.sh" "$HOOKS_DST/pre-commit-remind.sh" 0
_build_self_contained_hook "$HOOKS_SRC/tool-count-nudge.sh"  "$HOOKS_DST/tool-count-nudge.sh"  0
_build_self_contained_hook "$HOOKS_SRC/notify.sh"            "$HOOKS_DST/notify.sh"            1

# Hooks that source lib/borg-hooks.sh: inline the helpers.
_build_self_contained_hook "$HOOKS_SRC/borg-link-down.sh"    "$HOOKS_DST/borg-link-down.sh"    1
_build_self_contained_hook "$HOOKS_SRC/borg-link-up.sh"      "$HOOKS_DST/borg-link-up.sh"      1
_build_self_contained_hook "$HOOKS_SRC/borg-notify.sh"       "$HOOKS_DST/borg-notify.sh"       1
_build_self_contained_hook "$HOOKS_SRC/borg-plan-promote.sh" "$HOOKS_DST/borg-plan-promote.sh" 1
# borg-nanoprobe-log.sh has no lib source — copy as-is with guard.
# Its SubagentStop matcher below is ".+" (JSON cannot hold this comment): Claude Code internal agents fire
# SubagentStop with agent_type "", and a regex matcher never matches an empty agent_type, so the hook never
# starts for them.
_build_self_contained_hook "$HOOKS_SRC/borg-nanoprobe-log.sh" "$HOOKS_DST/borg-nanoprobe-log.sh" 0
# borg-dispatch-guard.sh is self-contained (reads samples file only) — copy as-is with guard.
_build_self_contained_hook "$HOOKS_SRC/borg-dispatch-guard.sh" "$HOOKS_DST/borg-dispatch-guard.sh" 0 0
# borg-supabase-guard.sh is self-contained (parses stdin JSON only) — copy as-is with guard.
# borg-workflow-model-guard.sh is self-contained (python3; fails closed on unparseable scripts) — copy as-is.
_build_self_contained_hook "$HOOKS_SRC/borg-workflow-model-guard.sh" "$HOOKS_DST/borg-workflow-model-guard.sh" 0 0
# borg-agent-model-guard.sh is self-contained (python3, stdin JSON + transcript only) — copy as-is.
_build_self_contained_hook "$HOOKS_SRC/borg-agent-model-guard.sh" "$HOOKS_DST/borg-agent-model-guard.sh" 0 0
_build_self_contained_hook "$HOOKS_SRC/borg-supabase-guard.sh" "$HOOKS_DST/borg-supabase-guard.sh" 0 0
# borg-verifier-guard.sh is self-contained (python3, stdin JSON only) — copy as-is. agents/borg-verifier.md
# grants Bash, and this hook is what makes that grant read-only; tests/verifier_guard.bats pins the pair.
_build_self_contained_hook "$HOOKS_SRC/borg-verifier-guard.sh" "$HOOKS_DST/borg-verifier-guard.sh" 0 0
# scout-readonly-guard.sh is self-contained (python3, stdin JSON only) — copy as-is. agents/borg-scout.md grants
# Bash, and this hook is what makes that grant read-only; tests/scout_readonly_guard.bats pins the pair.
_build_self_contained_hook "$HOOKS_SRC/scout-readonly-guard.sh" "$HOOKS_DST/scout-readonly-guard.sh" 0 0
# borg-nanoprobe-guard.sh is self-contained (python3, stdin JSON plus the machine-layer brief) — copy as-is.
# It gates the nanoprobe's Skill calls and its writes under borg/extensions/; tests/nanoprobe_guard.bats.
_build_self_contained_hook "$HOOKS_SRC/borg-nanoprobe-guard.sh" "$HOOKS_DST/borg-nanoprobe-guard.sh" 0 0
# borg-memory-read-log.sh is self-contained (parses stdin JSON only) — copy as-is with guard.
_build_self_contained_hook "$HOOKS_SRC/borg-memory-read-log.sh" "$HOOKS_DST/borg-memory-read-log.sh" 0
# borg-prefer-tool-log.sh is NOT self-contained: it delegates to borg_core.extensions.cli rather
# than reimplementing layer precedence in bash, which would be a second reader of the same
# annotation. It resolves the package script-relative or via $BORG_ROOT and NO-OPS when neither is
# present — so in a plugin-only install with no borg_core it does not run, and an empty
# prefer-tool.jsonl there means "not instrumented", not "no bypasses". Copied as-is with guard.
_build_self_contained_hook "$HOOKS_SRC/borg-prefer-tool-log.sh" "$HOOKS_DST/borg-prefer-tool-log.sh" 0

# borg-resume-hook.sh is a self-contained forwarder (sources nothing). Copied as-is and WITHOUT the "borg on PATH"
# guard the other hooks get: drone containers run it too, and it already no-ops when ~/.claude/bin/borg-resume is
# absent. It is fail-open and prints nothing.
_copy_if_changed "$HOOKS_SRC/borg-resume-hook.sh" "$HOOKS_DST/borg-resume-hook.sh" "hooks/borg-resume-hook.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-resume-hook.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-resume-hook.sh"
fi

# large-output-nudge.sh (PostToolUse Bash|Read) is self-contained (one jq, stdin JSON only). Copied as-is and WITHOUT
# the "borg on PATH" guard: it needs no borg state, so a machine with the plugin but no borg still gets the nudge.
_copy_if_changed "$HOOKS_SRC/large-output-nudge.sh" "$HOOKS_DST/large-output-nudge.sh" "hooks/large-output-nudge.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/large-output-nudge.sh" ]]; then
    chmod +x "$HOOKS_DST/large-output-nudge.sh"
fi

# borg-arrival-brief.sh (SessionStart, matcher startup|resume) is a thin wrapper that finds borg_core and execs it. Copied
# as-is and WITHOUT the "borg on PATH" guard the lifecycle hooks get: a missing borg must print one loud `unavailable`
# line, and the guard would exit silently before the hook could say so. It never inlines the lib: session mode is
# ported into borg_core/link/arrival.py (tests/arrival_brief.bats runs both on one table).
_copy_if_changed "$HOOKS_SRC/borg-arrival-brief.sh" "$HOOKS_DST/borg-arrival-brief.sh" "hooks/borg-arrival-brief.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-arrival-brief.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-arrival-brief.sh"
fi

# borg-precompact-checkpoint.sh (PreCompact, #503) is a thin wrapper that finds borg_core and execs it, like the arrival
# brief. Copied as-is and WITHOUT the "borg on PATH" guard (it resolves borg_core itself and is silent and fail-open on
# any miss). It writes only where borg already lives (.borg/ or .borg-project, or the Queen's directory): a plugin hook
# fires in every session on the machine. tests/precompact_checkpoint.bats.
_copy_if_changed "$HOOKS_SRC/borg-precompact-checkpoint.sh" "$HOOKS_DST/borg-precompact-checkpoint.sh" "hooks/borg-precompact-checkpoint.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-precompact-checkpoint.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-precompact-checkpoint.sh"
fi

# borg-cold-return-guard.sh (UserPromptSubmit) is a thin wrapper like the precompact hook: it finds borg_core, is copied
# WITHOUT the "borg on PATH" guard, and is silent and fail-open on any miss. It holds (exit 2) the first prompt of a main
# session idle past the 1-hour cache with a large context; a resend within 10 minutes passes. Fires on every prompt of
# every session on the machine, so it reads only the transcript tail. BORG_COLD_GUARD=0 disables it.
# tests/cold_return_guard.bats.
_copy_if_changed "$HOOKS_SRC/borg-cold-return-guard.sh" "$HOOKS_DST/borg-cold-return-guard.sh" "hooks/borg-cold-return-guard.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-cold-return-guard.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-cold-return-guard.sh"
fi

# borg-transcript-archive.sh (SessionStart, PreCompact, SessionEnd) starts the transcript archive sweep detached and returns
# at once (past-session recall R1a, borg_core/recall/archive.py). Same shape as the precompact hook: copied as-is and
# WITHOUT the "borg on PATH" guard, silent and fail-open. Fires in every session on the machine, which is intended: the
# archive must see every transcript. BORG_TRANSCRIPT_ARCHIVE=0 disables it. tests/transcript_archive_hook.bats.
_copy_if_changed "$HOOKS_SRC/borg-transcript-archive.sh" "$HOOKS_DST/borg-transcript-archive.sh" "hooks/borg-transcript-archive.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-transcript-archive.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-transcript-archive.sh"
fi

# borg-decision-gate.sh (Stop) is a thin wrapper like the two above: it finds borg_core, is copied WITHOUT the
# "borg on PATH" guard, and is silent and fail-open on any miss. It blocks a final message that asks Noah to decide
# as plain text when the turn made no AskUserQuestion call (once, never twice in a row), and passes a /borg-link
# paint's own Waits on you block inside a fence (the rest of the reply is judged). Fires in every session.
# tests/decision_gate.bats.
_copy_if_changed "$HOOKS_SRC/borg-decision-gate.sh" "$HOOKS_DST/borg-decision-gate.sh" "hooks/borg-decision-gate.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-decision-gate.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-decision-gate.sh"
fi

# borg-chores-gate.sh (PreToolUse, Bash) is a thin wrapper like the ones above: it finds borg_core, is copied WITHOUT the
# "borg on PATH" guard, and allows on any miss. For nanoprobes only, in borg repositories only, it denies the first
# `git push` or `gh pr create` once unless `borg chores run` ran; the retry passes. BORG_CHORES_GATE=0 turns it off and
# =dry only logs. Cheap bash path first: a main session or a payload with no push/pr/chores exits before python.
# tests/chores_gate.bats, borg_core/chores/test_gate.py.
_copy_if_changed "$HOOKS_SRC/borg-chores-gate.sh" "$HOOKS_DST/borg-chores-gate.sh" "hooks/borg-chores-gate.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-chores-gate.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-chores-gate.sh"
fi

# borg-recall-deny.sh (PreToolUse, Bash|Grep|Glob|Read) is a thin wrapper like borg-chores-gate.sh: it finds borg_core, is
# copied WITHOUT the "borg on PATH" guard, and allows on any miss. It fires in every session on the machine, so its cheap
# bash path exits before python for any payload that names neither `projects` nor `transcripts` or carries an agent_type.
# A main session's manual read of ~/.claude/projects/**.jsonl or the transcript archive is denied with the exact
# `borg recall` commands in the reason. BORG_RECALL_DENY=0 (process environment only) allows and logs an override.
# tests/recall_deny.bats, borg_core/recall/test_deny.py.
_copy_if_changed "$HOOKS_SRC/borg-recall-deny.sh" "$HOOKS_DST/borg-recall-deny.sh" "hooks/borg-recall-deny.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-recall-deny.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-recall-deny.sh"
fi

# borg-recall-retro.sh (Stop) is a thin wrapper like borg-decision-gate.sh: it finds borg_core, is copied WITHOUT the
# "borg on PATH" guard, and is silent and fail-open on any miss. Its bash path exits before python unless
# <state>/recall-eval/misses.jsonl is non-empty. When this session's own organic recall misses have no retro, it blocks
# the stop once with a reason that has the session spawn a background borg-collective:borg-nanoprobe per miss (at most 2
# per session, deduped by signature). BORG_RECALL_RETRO=0 turns it off. tests/recall_retro.bats, borg_core/recall/test_retro.py.
_copy_if_changed "$HOOKS_SRC/borg-recall-retro.sh" "$HOOKS_DST/borg-recall-retro.sh" "hooks/borg-recall-retro.sh"
if [[ "$DRY_RUN" -eq 0 && -f "$HOOKS_DST/borg-recall-retro.sh" ]]; then
    chmod +x "$HOOKS_DST/borg-recall-retro.sh"
fi

# ── Phase 3: Agent definition ─────────────────────────────────────────────────

_info "Phase 3: Agents"
AGENTS_SRC="$REPO_ROOT/agents"
AGENTS_DST="$PLUGIN_DIR/agents"

if [[ ! -d "$AGENTS_SRC" ]]; then
    _warn "agents/ not found — skipping agents"
else
    if [[ "$DRY_RUN" -eq 0 ]]; then
        mkdir -p "$AGENTS_DST"
    fi
    # ALL agent files, not a hardcoded one. The single-file version let ROUTING.md (and every roster
    # agent) rot in the mirror for 4 weeks while borg-nanoprobe.md stayed fresh — the 2026-08-23
    # install audit's Gap 1. The mirror copy is what borg-collective:ROUTING actually serves.
    for _agent_file in "$AGENTS_SRC"/*.md; do
        [[ -f "$_agent_file" ]] || continue
        _agent_name="${_agent_file##*/}"
        _copy_if_changed "$_agent_file" "$AGENTS_DST/$_agent_name" "agents/$_agent_name"
    done
    # Prune: mirror agents with no source counterpart (e.g. ROUTING.md moved out of agents/ in #284)
    # would otherwise register as junk spawnable agent types forever.
    for _stale in "$AGENTS_DST"/*.md; do
        [[ -f "$_stale" ]] || continue
        [[ -f "$AGENTS_SRC/${_stale##*/}" ]] && continue
        if [[ "$DRY_RUN" -eq 1 ]]; then
            _dry "would prune stale agents/${_stale##*/}"
        else
            rm -f "$_stale"
            _info "  pruned stale agents/${_stale##*/}"
        fi
    done
fi

# ── Phase 4: Regenerate hooks.json ───────────────────────────────────────────

_info "Phase 4: hooks.json"

# One top-level 'hooks' record per the plugin authoring spec.
# bash-guard and pre-commit-remind fire only on Bash tool calls.
# borg-plan-promote fires on Edit/Write/NotebookEdit.
# All others fire on every invocation of their event (matcher: "").
# borg-resume-hook.sh (S4) is registered for 8 events, timeout 5, and never on Stop or UserPromptSubmit.
HOOKS_JSON='{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-link-down.sh",
            "timeout": 15
          }
        ]
      },
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-transcript-archive.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "startup|resume",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-arrival-brief.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" SessionStart",
            "timeout": 5
          }
        ]
      }
    ],
    "Stop": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-link-up.sh",
            "timeout": 15
          }
        ]
      },
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/notify.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-decision-gate.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-recall-retro.sh",
            "timeout": 10
          }
        ]
      }
    ],
    "Notification": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/notify.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-notify.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "idle_prompt|permission_prompt|quota_auto_resume_.*",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" Notification",
            "timeout": 5
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/bash-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/pre-commit-remind.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-chores-gate.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Edit|Write|NotebookEdit",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-plan-promote.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "Agent|Workflow",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-dispatch-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Workflow",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-workflow-model-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Agent|Task",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-agent-model-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-supabase-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-verifier-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/scout-readonly-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Skill|Write|Edit|MultiEdit|NotebookEdit|Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-nanoprobe-guard.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Bash|Grep|Glob|Read",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-recall-deny.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Agent|Workflow",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" PreToolUse",
            "timeout": 5
          }
        ]
      }
    ],
    "PreCompact": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-precompact-checkpoint.sh",
            "timeout": 10
          },
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-transcript-archive.sh",
            "timeout": 5
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-cold-return-guard.sh",
            "timeout": 10
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/tool-count-nudge.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "Read",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-memory-read-log.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-prefer-tool-log.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "Bash|Read",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/large-output-nudge.sh",
            "timeout": 5
          }
        ]
      },
      {
        "matcher": "Agent|Workflow",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" PostToolUse",
            "timeout": 5
          }
        ]
      }
    ],
    "SubagentStop": [
      {
        "matcher": ".+",
        "hooks": [
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-nanoprobe-log.sh",
            "timeout": 10
          }
        ]
      },
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" SubagentStop",
            "timeout": 5
          }
        ]
      }
    ],
    "SubagentStart": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" SubagentStart",
            "timeout": 5
          }
        ]
      }
    ],
    "StopFailure": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" StopFailure",
            "timeout": 5
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/borg-resume-hook.sh\" SessionEnd",
            "timeout": 5
          },
          {
            "type": "command",
            "command": "${CLAUDE_PLUGIN_ROOT}/hooks/borg-transcript-archive.sh",
            "timeout": 2
          }
        ]
      }
    ]
  }
}'

_write_if_changed "$HOOKS_JSON" "$HOOKS_DST/hooks.json" "hooks/hooks.json"

# ── Phase 5: Sync plugin.json version from VERSION file ──────────────────────
#
# Single source of truth: borg-collective/VERSION.
# The plugin version always matches the CLI version — no independent counter.
# If .claude-plugin/plugin.json does not yet exist (fresh machine), create it.

_info "Phase 5: plugin.json version sync"
PLUGIN_JSON_DIR="$PLUGIN_DIR/.claude-plugin"
PLUGIN_JSON="$PLUGIN_JSON_DIR/plugin.json"
VERSION_FILE="$REPO_ROOT/VERSION"

if [[ ! -f "$VERSION_FILE" ]]; then
    _warn "VERSION file not found at $VERSION_FILE — skipping version sync"
else
    new_version=$(tr -d '[:space:]' < "$VERSION_FILE")

    if [[ ! -f "$PLUGIN_JSON" ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            _dry "would create plugin.json with version $new_version"
        else
            mkdir -p "$PLUGIN_JSON_DIR"
            printf '{
  "name": "borg-collective",
  "version": "%s",
  "description": "The cognitive-load layer for parallel AI coding — skills and lifecycle hooks for sustainable AI-assisted development.",
  "author": {
    "name": "Noah Goodrich"
  },
  "keywords": [
    "workflow",
    "lifecycle",
    "planning",
    "review",
    "cognitive-load",
    "adhd",
    "hooks",
    "skills"
  ]
}\n' "$new_version" > "$PLUGIN_JSON"
            _info "  created plugin.json with version $new_version"
        fi
    else
        current_version=$(jq -r '.version' "$PLUGIN_JSON" 2>/dev/null || echo "")

        if [[ "$DRY_RUN" -eq 1 ]]; then
            if [[ "$current_version" != "$new_version" ]]; then
                _dry "would sync version: $current_version → $new_version"
            else
                _dry "version already in sync: $new_version"
            fi
        else
            if [[ "$current_version" != "$new_version" ]]; then
                tmp=$(mktemp)
                jq --arg v "$new_version" '.version = $v' "$PLUGIN_JSON" > "$tmp"
                mv "$tmp" "$PLUGIN_JSON"
                _info "  synced version: $current_version → $new_version"
            else
                _info "  version already in sync: $new_version"
            fi
        fi
    fi
fi

# ── Phase 6: Ensure marketplace.json lists borg-collective (idempotent) ───────
#
# The marketplace.json at the root of the claude-plugins repo tells Claude Code
# what plugins are available. On a fresh machine this may already exist (if the
# repo was cloned from a state that includes the entry) or may be missing the
# borg-collective entry. We add it with jq if absent — safe to re-run.

_info "Phase 6: marketplace.json entry"
MARKETPLACE_JSON="$(dirname "$PLUGIN_DIR")/.claude-plugin/marketplace.json"

if [[ ! -f "$MARKETPLACE_JSON" ]]; then
    _warn "marketplace.json not found at $MARKETPLACE_JSON — skipping"
else
    has_entry=$(jq 'any(.plugins[]; .name == "borg-collective")' "$MARKETPLACE_JSON" 2>/dev/null || echo "false")
    if [[ "$has_entry" == "true" ]]; then
        _info "  borg-collective already in marketplace.json"
    else
        if [[ "$DRY_RUN" -eq 1 ]]; then
            _dry "would add borg-collective entry to marketplace.json"
        else
            tmp=$(mktemp)
            jq '.plugins += [{"name": "borg-collective", "description": "The cognitive-load layer for parallel AI coding — skills and lifecycle hooks for sustainable AI-assisted development.", "source": "./borg-collective"}]' \
                "$MARKETPLACE_JSON" > "$tmp"
            mv "$tmp" "$MARKETPLACE_JSON"
            _info "  added borg-collective to marketplace.json"
        fi
    fi
fi

# ── Phase 7: Refuse to leave changed content under an unchanged version ──────
#
# THIS IS THE PREVENTION POINT for the whole drift class. `claude plugin update` compares version
# STRINGS and never content, so generated output that changes while VERSION stays put is served
# stale from the install cache forever while the updater reports "already at the latest version".
# On 2026-09-07 borg-collective sat six weeks stale at 0.8.9 in exactly this way.
#
# claude-plugins/check-version-bumps.sh catches this too, but only once the stale copy is already
# committed there — one hop downstream, after the fact. Here we can catch it before it lands.
#
# Fails hard (#521, the second fix from #466): DRIFT exits 1. The build has already written correct FILES,
# so nothing is left half-updated; the author bumps VERSION (a judgment call: patch or minor?) and re-runs.
# A warning was not enough: #466 (0.9.12) and #521 (0.9.14) both shipped a mirror that served stale content.

_info "Phase 7: version-vs-content drift check"

_MARKET_ROOT="$(dirname "$PLUGIN_DIR")"
if [[ "$DRY_RUN" -eq 1 ]]; then
    _dry "would check generated content against the committed version"
elif ! git -C "$_MARKET_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    _warn "  $_MARKET_ROOT is not a git repository — cannot check for drift"
else
    _changed="$(git -C "$_MARKET_ROOT" status --porcelain -- "$(basename "$PLUGIN_DIR")/" 2>/dev/null || true)"
    if [[ -z "$_changed" ]]; then
        _info "  no generated content changed — nothing to bump"
    else
        _committed_version="$(git -C "$_MARKET_ROOT" show "HEAD:$(basename "$PLUGIN_DIR")/.claude-plugin/plugin.json" 2>/dev/null | jq -r '.version // empty' || true)"
        _now_version="$(jq -r '.version // empty' "$PLUGIN_JSON" 2>/dev/null || true)"
        if [[ -n "$_committed_version" && "$_committed_version" == "$_now_version" ]]; then
            echo ""
            _warn "DRIFT: generated content changed but the version is still $_now_version."
            git -C "$_MARKET_ROOT" status --porcelain -- "$(basename "$PLUGIN_DIR")/" | sed 's/^/         /' | head -10
            echo ""
            _warn "  Committed at this version, the change ships to NOBODY: 'claude plugin update'"
            _warn "  compares version strings, so every install keeps serving the cached copy."
            _warn "  Fix: bump $VERSION_FILE, then re-run this script."
            echo "▸ ERROR: version-vs-content drift; refusing to report a clean build." >&2
            exit 1
        else
            _info "  version moves $_committed_version -> $_now_version — drift covered"
        fi
    fi
fi

echo ""
_info "Build complete."
if [[ "$DRY_RUN" -eq 0 ]]; then
    _MARKETPLACE_DIR="$(dirname "$PLUGIN_DIR")"
    _info "  Next: cd $_MARKETPLACE_DIR && git add -A && git commit"
    _info "  Then: claude plugin update borg-collective"
fi
