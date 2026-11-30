#!/usr/bin/env sh
# shellcheck shell=bash  # lint as bash: bash (hooks, tests) and zsh (borg.zsh) both source this file
# lib/plan-resolve.sh — the ONE shared plan resolver for shell readers (the Python twin is borg_core/plan_resolve.py).
#
# PROJECT_PLAN.md is an untracked link to the in-flight directive (#538), so a worktree made by anything but
# `borg start` or `drone` (a nanoprobe, a verify run, a plain `git worktree add`) has no link of its own. This
# resolves the plan the way the old tracked file behaved: every worktree had it.
#
#   _borg_plan_resolve <root>     print the plan file's path and return 0, or print nothing and return 1
#   _borg_plan_inflight <root>    print the physical path of the directive the plan IS (nothing for a plain file)
#   _borg_phys_path <path>        a path with its directory resolved physically (cd -P)
#   _borg_plan_link_target <root> print the in-flight link target a new worktree can copy (`drone feature`), or nothing
#
# Resolution order:
#   (a) <root>/PROJECT_PLAN.md when it exists or is a link. A dangling link is returned as is, so the caller's
#       own dangling-link handling (`-e` on the result, or naming the target) is unchanged.
#   (b) In a LINKED worktree (its .git is a file; read from .git and commondir, never by forking git): the main
#       worktree's PROJECT_PLAN.md link target,
#       when it is a relative path under docs/plans/ and the same path exists in THIS worktree. Directives are
#       tracked, so the branch has its own copy, as the old tracked file did.
#   (c) Otherwise no plan.
# In every case a link into docs/plans/assimilated/ is a finished plan, which is no plan.
#
# Written for bash 3.2 and zsh alike: no arrays, no [[ ]], and no variable named `path` (zsh ties it to $PATH).

# A path with its directory resolved physically, so an absolute link, ./docs/..., and /var vs /private/var spellings of
# the same file compare equal. A missing directory leaves the path as given.
_borg_phys_path() {
    local p="$1" d
    case "$p" in
        */*) ;;
        *)
            printf '%s' "$p"
            return 0
            ;;
    esac
    d="${p%/*}"
    [ -n "$d" ] || d=/
    if d=$(cd -P "$d" 2>/dev/null && pwd -P) && [ -n "$d" ]; then
        printf '%s/%s' "${d%/}" "${p##*/}"
    else
        printf '%s' "$p"
    fi
}

# `$1` without leading and trailing whitespace (spaces and tabs), like Python's str.strip() in the twin.
_borg_plan_trim() {
    local v="$1"
    while :; do
        case "$v" in
            " "* | "	"*) v="${v#?}" ;;
            *) break ;;
        esac
    done
    while :; do
        case "$v" in
            *" " | *"	") v="${v%?}" ;;
            *) break ;;
        esac
    done
    printf '%s' "$v"
}

# True (0) when `$1` is a link target that names a finished plan.
_borg_plan_is_finished() {
    case "$1" in
        *docs/plans/assimilated/*) return 0 ;;
    esac
    return 1
}

# `$1`, a link target read from some checkout's PROJECT_PLAN.md, as the relative path another worktree of the same
# repository can use: sets `_borg_plan_copied` to it and returns 0, or returns 1. Only a relative path under
# docs/plans/ that does not climb out with `..` and is not a finished plan qualifies; a leading `./` is dropped. It
# sets a variable rather than printing so a caller forks nothing. The Python twin is `copyable_target`.
_borg_plan_copy_target() {
    _borg_plan_copied="${1#./}"
    case "$_borg_plan_copied" in
        "" | /* | *..*) return 1 ;;
        docs/plans/*) ;;
        *) return 1 ;;
    esac
    _borg_plan_is_finished "$_borg_plan_copied" && return 1
    return 0
}

# The main worktree's PROJECT_PLAN.md target when `$1` is a linked worktree, or nothing.
# READ FROM THE FILES, NEVER BY FORKING GIT (the Python twin does the same, and `borg link --local` pins its fork
# count): a linked worktree's `.git` is a FILE reading `gitdir: <git dir>`, that git dir holds a `commondir` file naming
# the shared `.git`, and the main worktree is that `.git`'s parent. A main checkout's `.git` is a directory.
_borg_plan_main_target() {
    local root="$1" line gdir common main
    [ -f "$root/.git" ] || return 0
    IFS= read -r line < "$root/.git" || [ -n "$line" ] || return 0
    line=$(_borg_plan_trim "$line")
    case "$line" in gitdir:*) ;; *) return 0 ;; esac
    gdir=$(_borg_plan_trim "${line#gitdir:}")
    case "$gdir" in /*) ;; *) gdir="$root/$gdir" ;; esac
    [ -f "$gdir/commondir" ] || return 0
    common=""
    IFS= read -r common < "$gdir/commondir" || [ -n "$common" ] || return 0
    common=$(_borg_plan_trim "$common")
    [ -n "$common" ] || return 0
    case "$common" in /*) ;; *) common="$gdir/$common" ;; esac
    common=$(_borg_phys_path "$common/x")
    common="${common%/x}"
    [ "${common##*/}" = ".git" ] || return 0
    main="${common%/*}"
    [ -L "$main/PROJECT_PLAN.md" ] || return 0
    readlink "$main/PROJECT_PLAN.md" 2>/dev/null || true
}

_borg_plan_resolve() {
    local root="${1%/}" plan target
    [ -n "$root" ] || return 1
    plan="$root/PROJECT_PLAN.md"
    if [ -L "$plan" ] || [ -e "$plan" ]; then
        if [ -L "$plan" ] && [ -e "$plan" ]; then
            target=$(readlink "$plan" 2>/dev/null || true)
            _borg_plan_is_finished "$target" && return 1
        fi
        printf '%s\n' "$plan"
        return 0
    fi
    target=$(_borg_plan_main_target "$root")
    _borg_plan_copy_target "$target" || return 1
    [ -f "$root/$_borg_plan_copied" ] || return 1
    printf '%s\n' "$root/$_borg_plan_copied"
}

# The in-flight link of the checkout at `$1` in the form a NEW worktree can copy (`drone feature`), or nothing: the
# checkout's own PROJECT_PLAN.md is a link, the resolver calls it in-flight (not a finished plan, not a dangling link)
# and its target passes `_borg_plan_copy_target`. The one place the copyable-target checks live.
_borg_plan_link_target() {
    local root="${1%/}" target
    [ -L "$root/PROJECT_PLAN.md" ] || return 0
    [ -n "$(_borg_plan_inflight "$root")" ] || return 0
    target=$(readlink "$root/PROJECT_PLAN.md" 2>/dev/null || true)
    _borg_plan_copy_target "$target" || return 0
    printf '%s' "$_borg_plan_copied"
}

_borg_plan_inflight() {
    local root="${1%/}" plan target
    plan=$(_borg_plan_resolve "$root") || return 0
    if [ -L "$plan" ]; then
        target=$(readlink "$plan" 2>/dev/null || true)
        [ -n "$target" ] || return 0
        case "$target" in /*) ;; *) target="$root/$target" ;; esac
        _borg_phys_path "$target"
    elif [ "$plan" != "$root/PROJECT_PLAN.md" ]; then
        _borg_phys_path "$plan"
    fi
}
