#!/usr/bin/env sh
# shellcheck shell=bash  # lint as bash: both bash (tests) and zsh (borg.zsh) source this file
# lib/promote-next.sh — chained auto-promotion candidate-scan and next-slug logic backing
# skills/borg-assimilate Step 4c ("Chained Auto-Promotion").
#
# Reuses Step 0.75's own scan idiom (grep directives/*.md for a `*Parent plan:*` line) run
# after archival instead of before it. Provides:
#   _borg_promote_next_candidates <directives_dir> [root]
#   _borg_promote_next_pointer <shipped_plan_file>
#   _borg_plan_unlink_shipped <root> <slug>                -- the final Step 4b removal, main checkout included
#   _borg_promote_next_decide <directives_dir> [shipped_plan_file] [root]
#   _borg_plan_declared_slug <plan_file>                   -- Step 0.75
#   _borg_child_directives <directives_dir> <slug>         -- Step 0.75

# The physical path of the in-flight directive for the repository root that owns <dir>, or nothing. The ONE
# resolver is lib/plan-resolve.sh (_borg_plan_inflight); this only finds it. The hook inlines plan-resolve.sh
# (build-plugin.sh inlines it); `borg plan next` (borg.zsh) sources both libs, so a skill never does. Not loaded means
# nothing to exclude, which is the pre-#551 behaviour. No installed-copy
# fallback here: this file is inlined into hooks, and a built hook must carry no lib-resolution lines.
# Args: <directives_dir> [root]. The root defaults to the repository root when <dir> ends in docs/plans/directives.
_borg_promote_inflight() {
    local dir="${1%/}" root="${2:-}"
    if [ -z "$root" ]; then
        case "$dir" in
            docs/plans/directives) root="." ;;
            */docs/plans/directives) root="${dir%/docs/plans/directives}" ;;
            *) return 0 ;;
        esac
    fi
    type _borg_plan_inflight >/dev/null 2>&1 || return 0
    _borg_plan_inflight "$root"
}

# List top-level directive candidate slugs in a directory: every `<dir>/*.md` file with no
# line matching `^\*Parent plan:`, except the in-flight directive PROJECT_PLAN.md links to. After archival nothing from
# the shipped plan is left in directives/, so the exclusion only matters when this runs with the link still in flight
# (the directive would be promoted onto itself). Prints one slug (basename, no `.md`) per line. Silent
# no-op (prints nothing) when the directory doesn't exist or has no candidates.
# Args: <directives_dir> [root]
_borg_promote_next_candidates() {
    local dir="$1" f slug inflight
    [ -d "$dir" ] || return 0
    inflight=$(_borg_promote_inflight "$dir" "${2:-}")
    # `find`, not a bare `"$dir"/*.md` glob: under zsh NOMATCH a directory with no .md file is a fatal "no matches
    # found". -H descends when the directory itself is a symlink; hidden files (.x.md, macOS ._x.md) and README.md are
    # not directives.
    find -H "$dir" -maxdepth 1 -name '[!.]*.md' ! -name README.md | LC_ALL=C sort | while IFS= read -r f; do
        [ -f "$f" ] || continue
        grep -q '^\*Parent plan:' "$f" && continue
        [ -n "$inflight" ] && [ "$(_borg_phys_path "$f")" = "$inflight" ] && continue
        slug="${f##*/}"
        slug="${slug%.md}"
        printf '%s\n' "$slug"
    done
}

# Extract the `*Next: <slug>*` pointer from a shipped-plan file, if present.
# Args: <shipped_plan_file>
# Prints the pointed-to slug, or nothing if the file/line is absent.
_borg_promote_next_pointer() {
    local file="$1"
    [ -f "$file" ] || return 0
    grep -m1 '^\*Next: ' "$file" | sed -E 's/^\*Next: ([A-Za-z0-9._-]+)\*.*/\1/'
}

# Remove the PROJECT_PLAN.md link of a shipped plan: the one in <root>, and the one in the MAIN checkout when <root> is
# a linked worktree (found through the git common dir). Assimilate runs in whichever checkout the PR branch is in, and a
# drone worktree's link and the main checkout's link are separate files, so removing only the local one leaves the main
# checkout's link dangling once it pulls the merge. A link is removed ONLY when it names the shipped slug under
# docs/plans/directives/ or docs/plans/assimilated/, so the next plan's link (Step 4c's `borg start`) is never touched.
# Args: <root> <slug>   Prints one `removed <link>` line per link removed. Returns 2 on a missing argument.
_borg_plan_unlink_shipped() {
    local root="${1%/}" slug="${2:-}" common main="" root_phys d link target
    [ -n "$root" ] && [ -n "$slug" ] || return 2
    common=$(git -C "$root" rev-parse --git-common-dir 2>/dev/null) || common=""
    if [ -n "$common" ]; then
        case "$common" in /*) ;; *) common="$root/$common" ;; esac
        main=$(cd -P "$common/.." 2>/dev/null && pwd -P) || main=""
    fi
    root_phys=$(cd -P "$root" 2>/dev/null && pwd -P) || root_phys="$root"
    [ "$main" = "$root_phys" ] && main=""
    for d in "$root" "$main"; do
        [ -n "$d" ] || continue
        link="$d/PROJECT_PLAN.md"
        [ -L "$link" ] || continue
        target=$(readlink "$link" 2>/dev/null || true)
        case "$target" in
            docs/plans/directives/"$slug".md | */docs/plans/directives/"$slug".md | \
                docs/plans/assimilated/"$slug".md | */docs/plans/assimilated/"$slug".md)
                rm -f "$link" && printf 'removed %s\n' "$link"
                ;;
        esac
    done
    return 0
}

# Decide the Step 4c outcome.
# Args: <directives_dir> [shipped_plan_file] [root]
# Prints exactly one line to stdout:
#   AUTO <slug>   — a resolved *Next:* pointer, or exactly one top-level candidate
#   ASK <n>       — two or more candidates and no resolved *Next:* signal (n = candidate count)
#   NOOP          — zero candidates and no resolved *Next:* signal
#
# A `*Next:*` pointer to a nonexistent slug is ignored (falls through to the count branch)
# rather than treated as a resolved signal — it does not crash.
_borg_promote_next_decide() {
    local dir="$1" shipped="${2:-}" root="${3:-}"
    local candidates pointer count inflight

    candidates=$(_borg_promote_next_candidates "$dir" "$root")
    inflight=$(_borg_promote_inflight "$dir" "$root")

    pointer=""
    if [ -n "$shipped" ]; then
        pointer=$(_borg_promote_next_pointer "$shipped")
    fi

    # A pointer at the in-flight directive would promote it onto itself: ignore it like a dangling one.
    if [ -n "$pointer" ] && [ -n "$inflight" ] && [ -f "$dir/$pointer.md" ] &&
        [ "$(_borg_phys_path "$dir/$pointer.md")" = "$inflight" ]; then
        pointer=""
    fi

    if [ -n "$pointer" ] && [ -f "$dir/$pointer.md" ]; then
        printf 'AUTO %s\n' "$pointer"
        return 0
    fi

    count=0
    if [ -n "$candidates" ]; then
        count=$(printf '%s\n' "$candidates" | grep -c .)
    fi

    if [ "$count" -eq 0 ]; then
        printf 'NOOP\n'
    elif [ "$count" -eq 1 ]; then
        printf 'AUTO %s\n' "$candidates"
    else
        printf 'ASK %s\n' "$count"
    fi
}

# ── Step 0.75: un-resolved child directives ──────────────────────────────────────────────────────
#
# WHY THIS IS CODE AND NOT FOUR LINES OF PROMPT. Step 0.75 is the gate that blocks shipping a plan
# while a directive parented to it is still open, and it lived only in skills/borg-assimilate as an
# instruction to COMPUTE the parent-plan slug from the plan's own Objective prose. No computation can
# produce it: the archived filename is a hand-written condensation. Measured 2026-09-15 on this
# repository, the computed form ran 268 characters and the real slug is
# `2026-08-24-one-front-door-link-derived-fact-surface`; the plan title does not yield it either,
# because the real slug drops `borg` and `as-the`. So the gate searched for a string nothing carried,
# found nothing, and was specified to "proceed to Step 1 without comment" -- while NINE directives
# named the plan. A gate that passes by measuring the wrong thing is worse than no gate: it certifies.
#
# The fix is a DECLARED slug: PROJECT_PLAN.md's `- Plan-slug:` annotation (AC5.9 of
# docs/plans/directives/2026-09-12-ac5-lifecycle-skills-author-manifests.md, Ruling 1), written by
# exactly one writer -- `/borg-plan` at `02-output` -- and read by everyone else.

# The plan's DECLARED slug, read from its `- Plan-slug:` annotation. Never derived.
# Args: <plan_file>
# Prints the slug on stdout and returns 0; prints nothing and returns 1 when the annotation is
# absent, empty, or unreadable.
#
# READ, NEVER COMPUTED, and the failure is LOUD. An archived filename is a condensation of an
# objective and there is no function from prose to condensation, so the only correct source is the
# plan declaring its own slug. When it has not, this returns non-zero rather than guessing, because
# the guess is what produced a silently passing gate. Callers must treat rc 1 as "cannot check", not
# as "nothing to find", and must name `- Plan-slug:` in the refusal so the reader knows what to add.
#
# `borg_core.manifest.cli resolve` is specified to read the SAME annotation (AC5.9) and does not
# exist yet. When it lands, the two readers must accept the same forms -- the backtick-wrapped value
# below is the form `/borg-plan` writes, and bare is accepted too. Two readers of one annotation is
# the divergence AC7 exists to end; if they drift, converge them rather than widening either.
_borg_plan_declared_slug() {
    local plan="$1" line
    [ -f "$plan" ] || return 1
    # `|| return 1` is a `set -e` SHIELD, not duplication of the `-n` check below: under `set -e`
    # a command substitution that exits non-zero aborts the whole shell at the assignment, so
    # without it a plan with no annotation kills the caller instead of returning 1.
    # Measured: `bash -c 'set -e; l=$(grep -m1 zzz /dev/null); echo reached'` never reaches.
    line=$(grep -m1 '^- Plan-slug:' "$plan" 2>/dev/null) || return 1
    line="${line#- Plan-slug:}"
    # Trim, then unwrap the backticks `/borg-plan` writes, then trim what they hid.
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    line="${line#\`}"
    line="${line%\`}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -n "$line" ] || return 1
    printf '%s\n' "$line"
}

# Directives still parented to <slug>, one path per line.
# Args: <directives_dir> <slug>
# Returns 0 with zero or more lines; returns 2 (and prints nothing) when <slug> is empty.
#
# AN EMPTY SLUG IS rc 2, NOT ZERO MATCHES. Those two outcomes are indistinguishable on stdout and
# mean opposite things -- "this plan has no open children" versus "I could not tell". Conflating them
# is the whole defect above, so the arity check comes first and is not a courtesy.
#
# Only `docs/plans/directives/` is scanned; assimilated/ and severed/ are resolved by definition.
# The match is anchored on the slug alone, never a path, mirroring the convention in
# docs/plans/directives/README.md.
_borg_child_directives() {
    local dir="$1" slug="$2" f
    [ -n "$slug" ] || return 2
    # Load-bearing under ZSH, where the bats suite cannot show it: zsh NOMATCH makes an unmatched
    # `"$dir"/*.md` a FATAL error, so deleting this line turns a missing directory into
    # `no matches found` (and, under `set -e`, an abort) -- while every bash case stays green,
    # because bash leaves the literal and the `-f` test below rejects it. Step 0.75 sources this
    # file from an interactive shell, so the zsh path is real. Pinned by the `zsh` bats case.
    [ -d "$dir" ] || return 0
    # `find`, NOT a bare glob, and NOT one grep per file. Two reasons, both measured.
    #
    # (1) zsh NOMATCH. A `for f in "$dir"/*.md` loop dies with `no matches found` on a directory
    # that EXISTS but holds no `.md` -- the `-d` guard above only covers a MISSING directory, so the
    # empty-but-present case is fatal under `set -e`. borg_core/recon/CLAUDE.md names this idiom: quoted `find`,
    # never bare globs.
    #
    # (2) One grep, not one per file. A per-file loop forks a grep per directive -- 33 processes on
    # this repository today, growing with the backlog, on every /borg-assimilate run.
    #
    # `|| true` because grep exits 1 when nothing matches and `find -exec +` propagates it, while
    # "no children" is a legitimate rc-0 answer rather than an error.
    #
    # (3) `-xF`, NOT a regex, and this one shipped as a defect. The slug was interpolated into a
    # grep REGEX, so a metacharacter in it changed the match: `a.b` also matched `aXb` (a false
    # child), and `a[b` is an INVALID regex, which makes grep fail, drops the file, and returns
    # rc 0 with ZERO children -- "safe to ship" while a child exists. That is the certify-instead-
    # of-gate defect this whole function was written to end, re-entering through the pattern
    # instead of the slug. `-F` makes the slug literal; `-x` anchors both ends, which is stricter
    # than the old leading `^` (that also matched trailing content after the closing `*`).
    # Verified on this repository: the count is unchanged at nine, so `-x` rejects nothing real.
    find -H "$dir" -maxdepth 1 -type f -name '*.md' \
        -exec grep -lxF -e "*Parent plan: ${slug}*" {} + 2>/dev/null || true
    return 0
}
