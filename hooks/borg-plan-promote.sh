#!/usr/bin/env bash
# borg-plan-promote.sh — PreToolUse hook: auto-promote in-session plan to a directive linked from PROJECT_PLAN.md
#
# Fires on Edit, Write, NotebookEdit tool calls (and Cortex Code CLI's lowercase edit, write).
# When Claude Code exits plan mode (ExitPlanMode) and the user proceeds to implementation, this hook captures the plan
# and writes it to docs/plans/directives/<date>-<slug>.md, linking PROJECT_PLAN.md to it (never tracked, #538), before
# the first file edit — silently, without blocking.
#
# Gates:
#   1. Repository-mode only (not orchestrator).
#   2. Edit target must be inside the repo working tree, and must not itself be a docs/plans/directives/*.md file
#      (that call is /borg-plan creating the directive: one creator wins).
#   3. cwd must be a git repo (used to find repo root).
#   4. No existing PROJECT_PLAN.md (a file or a live link; a dangling link is no plan) at the root, nor the legacy
#      docs/plans/PROJECT_PLAN.md.
#   5. Session JSONL must contain an ExitPlanMode tool call since the most recent
#      non-meta user message (i.e. the current user turn).
#
# Cortex Code CLI branch (PostToolUse on ExitPlanMode): Cortex's transcript is a conversations/<id>.json file, not
# the Claude JSONL gate 5 reads, so the branch below reads the plan from tool_input.plan instead. It applies gates 1,
# 3 and 4, writes the directive and link as above, and also overwrites the team plan file
# .cortex/plans/plan-<task-id>.md the response names (never the plan_<timestamp>.md files Cortex writes itself). The
# Claude path is unchanged.
#
# Always exits 0 — never blocks. On any unexpected failure, logs a debug line to
# ~/.local/state/borg/plan-promote-debug.log and exits 0.
#
# Registered as a PreToolUse hook in ~/.claude/settings.json, and in Cortex's hooks.json as PreToolUse (no-op there,
# Cortex payloads fail gate 5) and as PostToolUse on ExitPlanMode|exit_plan_mode (the Cortex branch).

set -euo pipefail

# BORG_PLAN_PROMOTE_PATH replaces the directories prepended below (a test-only override, like borg.zsh's
# BORG_PATH_PREFIX): a test points it at a dir it controls, so which `borg` the hook finds never depends on the
# machine's Homebrew dirs.
_borg_user_path="${HOME}/.config/dotfiles/zsh/bin:${HOME}/.local/bin"
_borg_sys_path="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin"
PATH="${BORG_PLAN_PROMOTE_PATH:-${_borg_user_path}:${_borg_sys_path}}${PATH:+:$PATH}"
export PATH

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/borg"
DEBUG_LOG="$STATE_DIR/plan-promote-debug.log"

_debug() {
    mkdir -p "$STATE_DIR" 2>/dev/null || true
    # Retention: cap the log at 1 MiB, one previous generation (_borg_rotate_log, lib/borg-hooks.sh).
    { type _borg_rotate_log >/dev/null 2>&1 && _borg_rotate_log "$DEBUG_LOG"; } 2>/dev/null || true
    printf '%s [borg-plan-promote] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$DEBUG_LOG" 2>/dev/null || true
}

# True (0) when the file $1 holds the plan text $2: the whole file, or what follows this hook's own two-line header.
_same_plan() {
    local f="$1" want="$2" body
    body=$(cat "$f" 2>/dev/null) || return 1
    [[ "$body" == "$want" ]] && return 0
    body=$(tail -n +3 "$f" 2>/dev/null) || return 1
    [[ "$body" == "$want" ]]
}

# Print the declared `- Plan-slug:` of the plan text (or file) $1 when it is a safe filename stem, else nothing. The
# slug is read by the shared reader (lib/promote-next.sh), the same one borg-assimilate and the manifest use, and a
# trailing .md is stripped once, as `borg start` does, so a declared `foo.md` names the file foo.md, not foo.md.md.
# A slug becomes a filename: anything that could leave docs/plans/directives/ is refused.
_declared_slug() {
    local src="$1" text="${2:-}" tmp slug=""
    declare -F _borg_plan_declared_slug >/dev/null || return 0
    if [[ -n "$text" ]]; then
        tmp=$(mktemp 2>/dev/null) || return 0
        printf '%s\n' "$text" > "$tmp" 2>/dev/null || true
        src="$tmp"
    fi
    slug=$(_borg_plan_declared_slug "$src" 2>/dev/null) || slug=""
    [[ -n "$text" ]] && rm -f "$src"
    slug="${slug%.md}"
    if [[ -n "$slug" && "$slug" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then printf '%s' "$slug"; fi
}

# True (0) when the directive file $1 holds the plan $2 under the stem $3: the slug itself, or one of its -HHMMSS
# variants with any run of collision `x` suffixes (what _promote_plan writes), never another directive whose name merely
# starts with the slug (2026-11-30-auth-rework.md for 2026-11-30-auth).
_is_variant_of() {
    local name="${1##*/}" slug="$2" rest
    name="${name%.md}"
    [[ "$name" == "$slug" ]] && return 0
    [[ "$name" == "${slug}-"* ]] || return 1
    rest="${name#"${slug}"-}"
    [[ "$rest" =~ ^[0-9]{6}x*$ ]]
}

# Promote PLAN_TEXT (argument 2) for the repository at argument 1: write the directive docs/plans/directives/<slug>.md,
# then `borg start <slug>` links PROJECT_PLAN.md to it and excludes the link through the shared info/exclude (#538).
# Argument 3 is the plan's declared slug ("" when it declares none), computed once per hook run by the caller.
# Argument 4 (optional) is a directive file already recognised as the plan's own: it is linked, never copied.
# PROJECT_PLAN.md is never tracked, so editing the plan edits the directive, which is what gets merged and archived.
# Sets PLAN_DIRECTIVE to the directive's repository-relative path once one is on disk. Returns 0 when the directive is
# written (or already there) and PROJECT_PLAN.md is linked; 1 when no directive was written (a debug line says why);
# 2 when the directive is on disk but not linked (borg missing from PATH, or `borg start` failed).
_promote_plan() {
    local root="$1" text="$2" slug="$3" own="${4:-}" rel declared=0
    PLAN_NOTE=""
    # Only a plan that declares no slug gets the dated fallback.
    if [[ -n "$slug" ]]; then
        declared=1
    else
        slug="$(date -u +%Y-%m-%d)-session-plan"
    fi
    rel="docs/plans/directives/${slug}.md"
    # Idempotence: a directive that already holds this exact plan (an earlier promotion whose link step failed, so
    # gate 4 stayed open) is reused, never duplicated: the slug's own file first, then its -HHMMSS variants. So at most
    # one variant exists per approved plan, however many edits follow a failed link.
    local reuse="" f
    for f in "${root}/${rel}" "${root}/docs/plans/directives/${slug}"*.md; do
        [[ -f "$f" ]] || continue
        if _is_variant_of "$f" "$slug" && _same_plan "$f" "$text"; then
            reuse="$f"
            break
        fi
    done
    [[ -n "$own" && -f "$own" ]] && reuse="$own"
    if [[ -n "$reuse" ]]; then
        rel="docs/plans/directives/${reuse##*/}"
        [[ "$declared" -eq 1 ]] && PLAN_NOTE="${rel} already holds the approved plan; PROJECT_PLAN.md links to it"
        _debug "directive ${rel} holds this plan already; linking it"
    else
        # The approved text is never dropped and an existing file is never overwritten: a declared slug that names a
        # DIFFERENT existing directive (an older plan, or one the agent wrote) keeps that file, and the approved plan is
        # written under a non-colliding name and linked, so the approved plan is the in-flight one.
        if [[ -e "${root}/${rel}" ]]; then
            local taken="$rel"
            rel="docs/plans/directives/${slug}-$(date -u +%H%M%S).md"
            while [[ -e "${root}/${rel}" ]]; do rel="${rel%.md}x.md"; done
            PLAN_NOTE="${taken} already exists with other text and is kept; the approved plan is written to ${rel}"
        fi
        mkdir -p "${root}/docs/plans/directives" 2>/dev/null \
            || { _debug "failed to create ${root}/docs/plans/directives"; return 1; }
        {
            printf '<!-- auto-promoted from session plan by borg-plan-promote.sh at %s -->\n\n' \
                "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
            printf '%s\n' "$text"
        } > "${root}/${rel}" 2>/dev/null || { _debug "failed to write ${root}/${rel}"; return 1; }
    fi
    # The one link creator is `borg start` (the relative link and the info/exclude line): this hook keeps no copy.
    # Without borg on PATH the directive stays, the plan is not linked, and the hook fails open.
    # Return 2 means "directive on disk, not linked" (PLAN_DIRECTIVE is set); 1 means no directive was written.
    PLAN_DIRECTIVE="$rel"
    if ! command -v borg >/dev/null 2>&1; then
        _debug "borg not on PATH; ${rel} written but PROJECT_PLAN.md not linked"
        return 2
    fi
    local stem="${rel##*/}"
    (cd "$root" && borg start "${stem%.md}") >/dev/null 2>&1 \
        || { _debug "borg start ${stem%.md} failed in ${root}"; return 2; }
    return 0
}

# True (0) when the existing directive file $1 is the approved plan $2's own, so an Edit to it is the skill finishing
# the plan it just Wrote and must not promote a second copy. A plan that declares a slug $3 is recognised by that slug
# (as the file name or the file's own `- Plan-slug:`) and by its text, nothing else. A plan that declares none is
# recognised by its text, or by being $4: the first directive this session Wrote (see _record_plan_write), the only
# signal a generic title cannot fake. Never the title: `# Plan` would claim any older directive that starts the same.
_is_own_directive() {
    local file="$1" text="$2" want="$3" recorded="$4" stem="${1##*/}"
    stem="${stem%.md}"
    _same_plan "$file" "$text" && return 0
    if [[ -n "$want" ]]; then
        [[ "$stem" == "$want" || "$(_declared_slug "$file")" == "$want" ]]
        return
    fi
    [[ -n "$recorded" && "$file" == "$recorded" ]]
}

# The marker naming the first directive this session Wrote; empty when the session id is not a plain token.
_plan_write_marker() {
    [[ "${SESSION_ID:-}" =~ ^[A-Za-z0-9_-]+$ ]] && printf '%s/plan-written/%s' "$STATE_DIR" "$SESSION_ID"
    return 0
}

# Remember the path $1 of a directive Write (/borg-plan's output step creating the approved plan's file): the first one
# of the session wins. A plan that declares no slug is later recognised by this path, and promotion links this file
# instead of writing a dated second copy. Fail open: no marker, no recognition.
_record_plan_write() {
    local marker
    marker=$(_plan_write_marker)
    [[ -n "$marker" && ! -e "$marker" ]] || return 0
    { mkdir -p "${marker%/*}" && printf '%s\n' "$1" > "$marker"; } 2>/dev/null || true
}

# Print $2 (a tool-call path, absolute or relative to $1) as an absolute path with . and .. collapsed and NO symlink
# resolved: the path the caller named. The ~/.claude skip tests it as well as the physical path, because a skill
# symlinked into a repository resolves physically to a repository path and must still skip.
_lexical_path() {
    local cwd="$1" p="$2" rest seg out=""
    case "$p" in /*) ;; *) p="${cwd}/${p}" ;; esac
    rest="$p"
    while [[ -n "$rest" ]]; do
        seg="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        case "$seg" in
            ""|.) ;;
            ..) out="${out%/*}" ;;
            *) out="${out}/${seg}" ;;
        esac
    done
    printf '%s' "${out:-/}"
}

# Print $2 (a tool-call path, absolute or relative to $1) as an absolute path with . and .. collapsed and its existing
# ancestor directory resolved physically (macOS /var -> /private/var), the way the resolver sees the repository.
# The path itself may not exist yet (the call is about to write it), so only the deepest existing directory is resolved.
_abs_path() {
    local out tail="" dir
    out=$(_lexical_path "$1" "$2")
    dir="$out"
    while [[ ! -d "$dir" && "$dir" != / ]]; do
        tail="/${dir##*/}${tail}"
        dir="${dir%/*}"
        [[ -z "$dir" ]] && dir=/
    done
    dir=$(cd "$dir" 2>/dev/null && pwd -P) || { printf '%s' "$out"; return 0; }
    [[ "$dir" == / ]] && dir=""
    printf '%s' "${dir}${tail}"
}

# The ~/.claude and config-dir prefixes, each spelled as given AND resolved physically, so a symlinked HOME skips
# whichever spelling a path arrives in. Computed once per Edit/Write hook run (two subshells, at Gate 2), not once per
# candidate path.
_xdg_dir="" _home_phys="" _xdg_phys=""
_init_global_prefixes() {
    _xdg_dir="${XDG_CONFIG_HOME:-$HOME/.config}"
    _home_phys=$(cd "$HOME" 2>/dev/null && pwd -P) || _home_phys="$HOME"
    _xdg_phys=$(cd "$_xdg_dir" 2>/dev/null && pwd -P) || _xdg_phys="$_xdg_dir"
}

# True (0) when $1 sits under ~/.claude/ or the config dir.
_is_global_config_path() {
    case "$1" in
        "${HOME}/.claude/"*|"${_home_phys}/.claude/"*) return 0 ;;
        "${_xdg_dir}/"*|"${_xdg_phys}/"*) return 0 ;;
    esac
    return 1
}

INPUT=$(cat /dev/stdin 2>/dev/null || true)
[[ -z "$INPUT" ]] && exit 0

command -v jq >/dev/null 2>&1 || exit 0

TOOL_NAME=$(printf '%s' "$INPUT" | jq -r '.tool_name // ""' 2>/dev/null || true)
SESSION_ID=$(printf '%s' "$INPUT" | jq -r '.session_id // ""' 2>/dev/null || true)
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // ""' 2>/dev/null || true)

[[ -z "$CWD" || -z "$SESSION_ID" ]] && exit 0

# ── Gate 1: repository-mode only ─────────────────────────────────────────────

# >>> borg-hooks.sh: script-relative first, installed copy second (build-plugin.sh inlines the lib over this block)
_borg_lib_dir="${BASH_SOURCE[0]%/*}"
[[ "$_borg_lib_dir" == "${BASH_SOURCE[0]}" ]] && _borg_lib_dir=.
_borg_lib="$_borg_lib_dir/../lib/borg-hooks.sh"
# The lib sources its reaper.sh sibling unguarded, and on bash 3.2 that failure kills the hook: usable = both files.
[[ -f "$_borg_lib" && -f "${_borg_lib%/*}/reaper.sh" ]] || _borg_lib="${HOME}/.claude/lib/borg-hooks.sh"
# shellcheck source=../lib/borg-hooks.sh
[[ -f "$_borg_lib" && -f "${_borg_lib%/*}/reaper.sh" ]] && source "$_borg_lib" 2>/dev/null || true
# <<< borg-hooks.sh
declare -F _borg_session_mode >/dev/null || exit 0

# >>> promote-next.sh: the shared `- Plan-slug:` reader (_borg_plan_declared_slug); build-plugin.sh inlines the lib here
_borg_slug_dir="${BASH_SOURCE[0]%/*}"
[[ "$_borg_slug_dir" == "${BASH_SOURCE[0]}" ]] && _borg_slug_dir=.
_borg_slug_lib="$_borg_slug_dir/../lib/promote-next.sh"
[[ -f "$_borg_slug_lib" ]] || _borg_slug_lib="${HOME}/.claude/lib/promote-next.sh"
# shellcheck source=../lib/promote-next.sh
if [[ -f "$_borg_slug_lib" ]]; then source "$_borg_slug_lib" 2>/dev/null || true; fi
# <<< promote-next.sh

# >>> plan-resolve.sh: the shared plan resolver; build-plugin.sh inlines the lib here
_borg_plan_dir="${BASH_SOURCE[0]%/*}"
[[ "$_borg_plan_dir" == "${BASH_SOURCE[0]}" ]] && _borg_plan_dir=.
_borg_plan_lib="$_borg_plan_dir/../lib/plan-resolve.sh"
[[ -f "$_borg_plan_lib" ]] || _borg_plan_lib="${HOME}/.claude/lib/plan-resolve.sh"
# shellcheck source=../lib/plan-resolve.sh
if [[ -f "$_borg_plan_lib" ]]; then source "$_borg_plan_lib" 2>/dev/null || true; fi
# <<< plan-resolve.sh
declare -F _borg_plan_resolve >/dev/null || exit 0

# True (0) when a plan exists for the worktree at $1: what the shared resolver finds (a live link or file; a link into
# docs/plans/assimilated/ is a finished plan, and a dangling link is no plan, #538), or the legacy docs/plans/ file.
_has_plan() {
    local plan
    plan=$(_borg_plan_resolve "$1" || true)
    [[ ( -n "$plan" && -e "$plan" ) || -f "${1}/docs/plans/PROJECT_PLAN.md" ]]
}

MODE=$(_borg_session_mode "$CWD")
[[ "$MODE" == "orchestrator" ]] && exit 0

# ── Cortex branch: PostToolUse ExitPlanMode carries the plan in tool_input.plan ───────────────────────────────
# Accept both tool-name spellings (Cortex payloads say ExitPlanMode; its own tool is exit_plan_mode).

HOOK_EVENT=$(printf '%s' "$INPUT" | jq -r '.hook_event_name // ""' 2>/dev/null || true)
if [[ "$HOOK_EVENT" == "PostToolUse" ]]; then
    case "$TOOL_NAME" in
        ExitPlanMode|exit_plan_mode) ;;
        *) exit 0 ;;
    esac

    # Promote only when the user accepted: a rejected or "keep planning" exit has different response text.
    _resp=$(printf '%s' "$INPUT" | jq -r '.tool_response | tostring' 2>/dev/null || true)
    case "$_resp" in
        *"Plan mode has ended"*) ;;
        *) exit 0 ;;
    esac

    PLAN_TEXT=$(printf '%s' "$INPUT" | jq -r '.tool_input.plan // ""' 2>/dev/null || true)
    [[ -z "$PLAN_TEXT" ]] && exit 0

    # Gate 3: cwd must be a git repo.
    REPO_ROOT=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || true)
    [[ -z "$REPO_ROOT" ]] && exit 0

    # Gate 4: no existing PROJECT_PLAN.md at the root (a file or a live link: a dangling link is no plan, #538) or at
    # the legacy docs/plans/ spot.
    if _has_plan "$REPO_ROOT"; then
        exit 0
    fi

    # Return 2 (written, not linked) still syncs the team plan below; only a failed directive write skips it.
    _rc=0
    _promote_plan "$REPO_ROOT" "$PLAN_TEXT" "$(_declared_slug "" "$PLAN_TEXT")" || _rc=$?
    [[ "$_rc" -eq 1 ]] && exit 0
    _debug "cortex: promoted plan to $PLAN_DIRECTIVE (rc=$_rc)"

    # Team mode: workers implement from .cortex/plans/plan-<task-id>.md (hyphen), which keeps Cortex's native plan.
    # The response names it after "Plan saved to" in backticks. Only a plan-*.md under <repo>/.cortex/plans/ is
    # touched; the plan_<timestamp>.md files (underscore) are Cortex's own and are left alone.
    # shellcheck disable=SC2016  # backticks and <date> in the text are literal, not expansions
    _team=$(printf '%s' "$_resp" | sed -n 's/.*Plan saved to `\([^`]*\)`.*/\1/p' | head -1)
    _team_dir="${_team%/*}"
    _team_base="${_team##*/}"
    case "$_team_base" in
        plan-*.md)
            case "$_team_dir" in
                *..*) _debug "cortex: team plan path has .., skipped" ;;
                "${REPO_ROOT}/.cortex/plans"|"${CWD}/.cortex/plans")
                    if [[ -d "$_team_dir" ]]; then
                        printf '%s\n' "$PLAN_TEXT" > "$_team" 2>/dev/null \
                            && _debug "cortex: synced team plan $_team_base" \
                            || _debug "cortex: failed to write team plan $_team_base"
                    fi
                    ;;
                *) _debug "cortex: team plan outside .cortex/plans, skipped" ;;
            esac
            ;;
    esac
    exit 0
fi

# ── Gate 2: edit target inside repo working tree ──────────────────────────────

_target_path=""
case "$TOOL_NAME" in
    # Claude Code names its tools Edit/Write; Cortex Code CLI names them in lowercase (edit/write).
    Edit|Write|edit|write)
        _target_path=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // ""' 2>/dev/null || true)
        ;;
    NotebookEdit)
        _target_path=$(printf '%s' "$INPUT" | jq -r '.tool_input.notebook_path // ""' 2>/dev/null || true)
        ;;
    *)
        exit 0
        ;;
esac

[[ -z "$_target_path" ]] && exit 0

# Cortex, and Claude's Edit in some cases, send a path relative to the payload cwd: resolve it before any match below.
_raw_target_path="$_target_path"
_lexical_target_path=$(_lexical_path "$CWD" "$_target_path")
_target_path=$(_abs_path "$CWD" "$_target_path")

# Skip edits targeting .claude/ dirs or global config (outside repository). Tested BEFORE the physical resolution
# decides anything: ~/.claude/skills/foo/SKILL.md is a symlink into a repository, so its physical path is a repository
# path. The raw path, the cwd-absolute path and the physical path are each tested.
_init_global_prefixes
for _candidate in "$_raw_target_path" "$_lexical_target_path" "$_target_path"; do
    _is_global_config_path "$_candidate" && exit 0
done

# A call that itself writes a directive (/borg-plan's output step) is the creator: promoting here would make this hook
# create the very file the call is about to Write, so the call would fail and the plan would link the wrong file.
# Only a directive that does not exist yet is a creation: an edit to an existing one is ordinary work.
# An existing directive is ordinary work, unless it is the approved plan's own file (checked once the plan is known).
_target_is_directive=0
case "$_target_path" in
    */docs/plans/directives/*.md)
        if [[ ! -e "$_target_path" ]]; then
            case "$TOOL_NAME" in Write|write) _record_plan_write "$_target_path" ;; esac
            exit 0
        fi
        _target_is_directive=1
        ;;
esac

# ── Gate 3: cwd must be a git repo ───────────────────────────────────────────

REPO_ROOT=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || true)
[[ -z "$REPO_ROOT" ]] && exit 0

# Normalize REPO_ROOT through realpath (resolves macOS /var → /private/var symlinks and
# other symlink chains). The CWD directory always exists so realpath can resolve it fully.
# We don't normalize the target path because it may not exist yet (about to be written).
# Instead we check if the target starts with CWD (raw) or REPO_ROOT (raw or resolved).
if command -v realpath >/dev/null 2>&1; then
    REPO_ROOT=$(realpath "$REPO_ROOT" 2>/dev/null || printf '%s' "$REPO_ROOT")
    _norm_cwd=$(realpath "$CWD" 2>/dev/null || printf '%s' "$CWD")
else
    _norm_cwd="$CWD"
fi

# Target must be under the repo root (matched against normalized OR raw CWD prefix to
# handle macOS symlink differences between what the hook input reports vs git's view).
_target_in_repo=0
case "$_target_path" in
    "${REPO_ROOT}/"*|"${REPO_ROOT}") _target_in_repo=1 ;;
    "${_norm_cwd}/"*|"${_norm_cwd}") _target_in_repo=1 ;;
    "${CWD}/"*|"${CWD}") _target_in_repo=1 ;;
esac
[[ "$_target_in_repo" -eq 0 ]] && exit 0

# ── Gate 4: no existing PROJECT_PLAN.md ──────────────────────────────────────

if _has_plan "$REPO_ROOT"; then
    exit 0
fi

# ── Gate 5: find ExitPlanMode since last real user turn in session JSONL ─────

# Construct session JSONL path: encode CWD by replacing all / with -
_encoded_cwd="${CWD//\//-}"
JSONL_PATH="${HOME}/.claude/projects/${_encoded_cwd}/${SESSION_ID}.jsonl"

if [[ ! -f "$JSONL_PATH" ]]; then
    _debug "JSONL not found at $JSONL_PATH — skipping"
    exit 0
fi

# Use python3 (always available on macOS) to parse JSONL safely.
# We scan from the END of the file, working backward:
#   - First ExitPlanMode we encounter is our candidate.
#   - If we hit a non-meta user message before finding ExitPlanMode, stop
#     (plan was from a prior turn — don't re-promote).
#
# The python script is written as a here-string to a temp variable and run via
# python3 -c to avoid bash heredoc-inside-$() parsing issues with || operators.
_py_script='
import sys, json
path = sys.argv[1]
try:
    fh = open(path)
    lines = fh.readlines()
    fh.close()
except Exception:
    sys.exit(0)
plan = None
for line in reversed(lines):
    line = line.strip()
    if not line:
        continue
    try:
        obj = json.loads(line)
    except Exception:
        continue
    t = obj.get("type", "")
    if t == "user" and not obj.get("isMeta", False):
        break
    if t == "assistant":
        content = obj.get("message", {}).get("content", [])
        for item in content:
            if isinstance(item, dict) and item.get("name") == "ExitPlanMode":
                plan = item.get("input", {}).get("plan", "")
                break
        if plan is not None:
            break
if plan:
    sys.stdout.write(plan)
'

PLAN_TEXT=""
if command -v python3 >/dev/null 2>&1; then
    PLAN_TEXT=$(python3 -c "$_py_script" "$JSONL_PATH" 2>/dev/null) || PLAN_TEXT=""
fi

[[ -z "$PLAN_TEXT" ]] && exit 0

# /borg-plan Writes the approved plan's directive (skipped above: the file was new) and then Edits it. That Edit targets
# the plan's own file, which `borg start` links, so promoting here would write a second copy that fights the skill's
# link. See _is_own_directive for what makes a file the plan's own. An Edit to any other directive is ordinary work and
# still promotes, and a later Edit to any file links the recorded directive of a slug-less plan instead of copying it.
PLAN_SLUG=$(_declared_slug "" "$PLAN_TEXT")
RECORDED=""
_marker=$(_plan_write_marker)
[[ -n "$_marker" && -f "$_marker" ]] && { IFS= read -r RECORDED < "$_marker" || true; }
case "$RECORDED" in "${REPO_ROOT}/docs/plans/directives/"*.md) ;; *) RECORDED="" ;; esac
[[ -n "$PLAN_SLUG" ]] && RECORDED=""
if [[ "$_target_is_directive" -eq 1 ]] && _is_own_directive "$_target_path" "$PLAN_TEXT" "$PLAN_SLUG" "$RECORDED"; then
    _debug "edit targets the approved plan's own directive ${_target_path}; not promoting a copy"
    exit 0
fi

# ── Promote the plan: directive under docs/plans/directives/, PROJECT_PLAN.md linked to it ────────

_rc=0
_promote_plan "$REPO_ROOT" "$PLAN_TEXT" "$PLAN_SLUG" "$RECORDED" || _rc=$?
[[ "$_rc" -eq 1 ]] && exit 0

# PreToolUse stderr on exit 0 goes to the debug log only (https://code.claude.com/docs/en/hooks,
# "Exit code 0"). `systemMessage` is a universal JSON field shown to the user; deliberately NO
# permissionDecision, so tool flow is untouched. Plain text, one object, and always one when a directive was written:
# a written-but-unlinked directive (rc 2) names the remedy, and a collision names the file kept and the file written.
_stem="${PLAN_DIRECTIVE##*/}"
if [[ "$_rc" -eq 2 ]]; then
    _msg="▸ borg: auto-promoted in-session plan to ${PLAN_DIRECTIVE} but PROJECT_PLAN.md is not linked;"
    _msg="${_msg} run: borg start ${_stem%.md}"
else
    _msg="▸ borg: auto-promoted in-session plan to ${PLAN_DIRECTIVE} (PROJECT_PLAN.md links to it)"
fi
[[ -n "${PLAN_NOTE:-}" ]] && _msg="${_msg}. Note: ${PLAN_NOTE}"
jq -n --arg msg "$_msg" '{systemMessage: $msg}' 2>/dev/null || true

exit 0
