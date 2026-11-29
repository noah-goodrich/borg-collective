#!/usr/bin/env bash
# Release gate (#536). A change that touches plugin content passes only when the PR carries the `unreleased` label,
# or head VERSION is strictly greater than base VERSION (semver order, build metadata ignored) and v<head VERSION> is
# not tagged. The verdict never rests on "VERSION unchanged and not yet tagged". It does read tag state when it runs
# (the v<head VERSION> check), so two PRs that bump to the same VERSION can both pass. A stale pass cannot merge: main
# requires up-to-date branches, and updating a branch from main fires `synchronize`, which re-runs this gate against
# main's new VERSION. An `--admin` merge bypasses that, as it bypasses every check.
# Thin caller: .github/workflows/release-gate.yml.
#
#   release-gate.sh paths                      print the plugin-content pathspecs, one per line
#   release-gate.sh check BASE HEAD [LABELS]   LABELS is comma separated; exit 0 pass, 1 gate failed
#
# "Tagged" means the tag v<VERSION> exists: the same test .github/workflows/release.yml uses before it tags.
# "Plugin content" is derived from scripts/build-plugin.sh itself: every $HOOKS_SRC/<file> and $LIB_SRC/<file> it
# names (comment lines ignored), plus build-plugin.sh (it writes hooks.json) and what it globs for the other two:
# agents/*.md (top level only) and every non-dotfile under skills/<name>/ where skills/<name>/SKILL.md exists.
# The skills rule needs a tree lookup, so it is applied by is_shipped_skill_file, not by the pathspec alone.
# tests/release_gate.bats pins this list against the script. Do NOT use `build-plugin.sh --dry-run` as the signal:
# it always flags the 5 lib-inlining hooks.
set -u

ROOT="${RELEASE_GATE_ROOT:-$(git rev-parse --show-toplevel)}"
BUILD="$ROOT/scripts/build-plugin.sh"

# scrape_sources VAR DIR CODE: prints DIR/<file>.sh for every $VAR/<file>.sh and ${VAR}/<file>.sh in CODE.
scrape_sources() {
    local var="$1" dir="$2" code="$3"
    printf '%s\n' "$code" | grep -oE "[\$]\\{?${var}\\}?/[A-Za-z0-9._-]+\\.sh" | sed -E "s|^.*/|${dir}/|"
}

# Prints the pathspecs; returns 1 (named on stderr) when the derivation cannot be trusted.
# With a REF, build-plugin.sh is read from that commit (the PR head), else from the working tree.
plugin_paths() {
    local ref="${1:-}" hooks libs code src
    if [[ -n "$ref" ]]; then
        src="$ref:scripts/build-plugin.sh"
        if ! code="$(git -C "$ROOT" show "$src")"; then
            echo "release-gate FAILED: derive plugin paths: could not read $src (git show failed)." >&2
            return 1
        fi
    elif [[ -f "$BUILD" ]]; then
        src="$BUILD"
        code="$(cat "$BUILD")"
    else
        echo "release-gate FAILED: derive plugin paths: $BUILD is missing." >&2
        return 1
    fi
    code="$(printf '%s\n' "$code" | grep -v '^[[:space:]]*#')"
    hooks="$(scrape_sources HOOKS_SRC hooks "$code")"
    libs="$(scrape_sources LIB_SRC lib "$code")"
    if [[ -z "$hooks" ]]; then
        echo "release-gate FAILED: derive plugin paths: no \$HOOKS_SRC/<file> found in $src." >&2
        return 1
    fi
    printf '%s\n' "$hooks"
    [[ -n "$libs" ]] && printf '%s\n' "$libs"
    echo ":(glob)skills/*/**"
    echo ":(glob)agents/*.md"
    echo "scripts/build-plugin.sh"
    return 0
}

SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$'

# is_shipped_skill_file BASE HEAD FILE: a path under skills/ is plugin content only as build-plugin.sh ships it: inside
# skills/<name>/ (never a top-level file), where <name>/SKILL.md exists (at either side, so a deleted skill counts),
# and no path component starts with a dot. Anything outside skills/ is not this function's business: returns 0.
is_shipped_skill_file() {
    local base="$1" head="$2" f="$3" rest name
    [[ "$f" == skills/* ]] || return 0
    rest="${f#skills/}"
    [[ "$rest" == */* ]] || return 1
    [[ "/$rest" == *"/."* ]] && return 1
    name="${rest%%/*}"
    git -C "$ROOT" cat-file -e "$head:skills/$name/SKILL.md" 2>/dev/null && return 0
    git -C "$ROOT" cat-file -e "$base:skills/$name/SKILL.md" 2>/dev/null && return 0
    return 1
}

# cmp_ident A B: semver identifier order: numeric < alphanumeric, numerics by value, text by byte (LC_ALL=C).
# Prints -1, 0 or 1.
cmp_ident() {
    local a="$1" b="$2"
    if [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]]; then
        a=$((10#$a)); b=$((10#$b))
        if ((a < b)); then echo -1; elif ((a > b)); then echo 1; else echo 0; fi
    elif [[ "$a" =~ ^[0-9]+$ ]]; then
        echo -1
    elif [[ "$b" =~ ^[0-9]+$ ]]; then
        echo 1
    elif [[ "$a" == "$b" ]]; then
        echo 0
    elif [[ "$(LC_ALL=C; [[ "$a" < "$b" ]] && echo lt)" == lt ]]; then
        echo -1
    else
        echo 1
    fi
}

# cmp_semver A B: prints -1, 0 or 1 by semver precedence. Pure bash, so BSD and GNU agree (no sort -V). A and B
# must already match SEMVER_RE. Build metadata (+...) is ignored (semver 2.0 section 10).
cmp_semver() {
    local a="${1%%+*}" b="${2%%+*}" ca cb pa="" pb="" i c
    ca="${a%%-*}"; cb="${b%%-*}"
    [[ "$a" == *-* ]] && pa="${a#*-}"
    [[ "$b" == *-* ]] && pb="${b#*-}"
    local -a fa fb ia ib
    IFS=. read -ra fa <<< "$ca"
    IFS=. read -ra fb <<< "$cb"
    for i in 0 1 2; do
        c="$(cmp_ident "${fa[$i]}" "${fb[$i]}")"
        [[ "$c" != 0 ]] && { echo "$c"; return; }
    done
    if [[ -z "$pa" && -z "$pb" ]]; then echo 0; return; fi
    if [[ -z "$pa" ]]; then echo 1; return; fi
    if [[ -z "$pb" ]]; then echo -1; return; fi
    IFS=. read -ra ia <<< "$pa"
    IFS=. read -ra ib <<< "$pb"
    for ((i = 0; i < ${#ia[@]} && i < ${#ib[@]}; i++)); do
        c="$(cmp_ident "${ia[$i]}" "${ib[$i]}")"
        [[ "$c" != 0 ]] && { echo "$c"; return; }
    done
    if ((${#ia[@]} < ${#ib[@]})); then echo -1; elif ((${#ia[@]} > ${#ib[@]})); then echo 1; else echo 0; fi
}

# read_version REF: prints the trimmed VERSION at REF, or returns 1 naming the step.
read_version() {
    local ref="$1" v
    if ! v="$(git -C "$ROOT" show "$ref:VERSION")"; then
        echo "release-gate FAILED: could not read VERSION at $ref (git show failed)." >&2
        return 1
    fi
    v="$(printf '%s' "$v" | tr -d '[:space:]')"
    if [[ -z "$v" ]]; then
        echo "release-gate FAILED: VERSION at $ref is empty; refusing to pass unchecked." >&2
        return 1
    fi
    if [[ ! "$v" =~ $SEMVER_RE ]]; then
        echo "release-gate FAILED: VERSION '$v' at $ref is not a semver (X.Y.Z, X.Y.Z-pre or X.Y.Z+build);" \
            "refusing to pass." >&2
        return 1
    fi
    printf '%s\n' "$v"
}

check() {
    local base="$1" head="$2" labels="${3:-}" version base_version raw changed="" paths p
    local -a pathspecs=()
    if ! paths="$(plugin_paths "$head")"; then
        return 1
    fi
    while IFS= read -r p; do
        pathspecs+=("$p")
    done < <(printf '%s\n' "$paths" | sort -u)
    if ! raw="$(git -C "$ROOT" diff --name-only "$base...$head" -- "${pathspecs[@]}")"; then
        echo "release-gate FAILED: could not diff $base...$head (git diff failed); refusing to pass unchecked." >&2
        return 1
    fi
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        is_shipped_skill_file "$base" "$head" "$p" && changed="${changed:+$changed$'\n'}$p"
    done <<< "$raw"
    if [[ -z "$changed" ]]; then
        echo "release-gate: no plugin content changed. OK."
        return 0
    fi
    if [[ ",$labels," == *",unreleased,"* ]]; then
        echo "release-gate: plugin content changed, accepted by the 'unreleased' label. OK."
        return 0
    fi
    version="$(read_version "$head")" || return 1
    base_version="$(read_version "$base")" || return 1
    local tags reason=""
    if ! tags="$(git -C "$ROOT" tag -l 'v*')"; then
        echo "release-gate FAILED: could not list tags (git tag failed); refusing to pass unchecked." >&2
        return 1
    fi
    if [[ -z "$tags" ]]; then
        echo "release-gate FAILED: no v* tags in this clone;" \
            "fetch tags (actions/checkout with fetch-depth: 0 does)." >&2
        return 1
    fi
    if [[ "$(cmp_semver "$version" "$base_version")" != 1 ]]; then
        reason="head VERSION $version is not greater than base VERSION $base_version"
    elif printf '%s\n' "$tags" | grep -qxF "v$version"; then
        reason="head VERSION $version is greater than base VERSION $base_version, but v$version is already tagged"
    else
        echo "release-gate: head VERSION $version > base VERSION $base_version and v$version is not tagged yet. OK."
        return 0
    fi
    {
        echo "release-gate FAILED: this change edits plugin content, and $reason."
        echo "The plugin mirror is built from the tag, so these edits would sit on main unshipped and every" \
            "'borg setup' would print DRIFT (#466, #521)."
        echo "Plugin files changed:"
        # shellcheck disable=SC2001 # a per-line prefix; ${var//} only handles single-line input
        echo "$changed" | sed 's/^/  /'
        echo "Do ONE of:"
        echo "  1. Bump VERSION past $base_version in this PR, to a version no tag uses yet (a release PR)."
        echo "  2. Add the label 'unreleased' to this PR. The label alone passes the gate; it is recommended (not" \
            "checked) that you also list the PR under the 'Main after $base_version (unreleased)' section of" \
            "docs/upgrading.md."
    } >&2
    return 1
}

case "${1:-}" in
    paths) out="$(plugin_paths)" || exit 1; printf '%s\n' "$out" | sort -u ;;
    check)
        shift
        if [[ $# -lt 2 ]]; then
            echo "usage: release-gate.sh paths | check BASE HEAD [LABELS]" >&2
            exit 2
        fi
        check "$@"
        ;;
    *) echo "usage: release-gate.sh paths | check BASE HEAD [LABELS]" >&2; exit 2 ;;
esac
