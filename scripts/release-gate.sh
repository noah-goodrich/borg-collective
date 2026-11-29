#!/usr/bin/env bash
# Release gate (#536). Fails when a change touches plugin content while the tag for the current VERSION already
# exists, unless the PR carries the `unreleased` label. Thin caller: .github/workflows/release-gate.yml.
#
#   release-gate.sh paths                      print the plugin-content pathspecs, one per line
#   release-gate.sh check BASE HEAD [LABELS]   LABELS is comma separated; exit 0 pass, 1 gate failed
#
# "Released" means the tag v<VERSION> exists: the same test .github/workflows/release.yml uses before it tags.
# "Plugin content" is derived from scripts/build-plugin.sh itself: every $HOOKS_SRC/<file> and $LIB_SRC/<file> it
# names (comment lines ignored), plus the skills/ and agents/ trees and build-plugin.sh (it writes hooks.json).
# tests/release_gate.bats pins this list against the script. Do NOT use `build-plugin.sh --dry-run` as the signal:
# it always flags the 5 lib-inlining hooks.
# shellcheck disable=SC2016,SC2001
set -u

ROOT="${RELEASE_GATE_ROOT:-$(git rev-parse --show-toplevel)}"
BUILD="$ROOT/scripts/build-plugin.sh"

# Prints the pathspecs; returns 1 (named on stderr) when the derivation cannot be trusted.
plugin_paths() {
    local hooks libs code
    if [[ ! -f "$BUILD" ]]; then
        echo "release-gate FAILED: derive plugin paths: $BUILD is missing." >&2
        return 1
    fi
    code="$(grep -v '^[[:space:]]*#' "$BUILD")"
    hooks="$(printf '%s\n' "$code" | grep -oE '\$HOOKS_SRC/[A-Za-z0-9._-]+\.sh' | sed 's|^\$HOOKS_SRC|hooks|')"
    libs="$(printf '%s\n' "$code" | grep -oE '\$LIB_SRC/[A-Za-z0-9._-]+\.sh' | sed 's|^\$LIB_SRC|lib|')"
    if [[ -z "$hooks" ]]; then
        echo "release-gate FAILED: derive plugin paths: no \$HOOKS_SRC/<file> found in $BUILD." >&2
        return 1
    fi
    printf '%s\n' "$hooks"
    [[ -n "$libs" ]] && printf '%s\n' "$libs"
    echo "skills/"
    echo "agents/"
    echo "scripts/build-plugin.sh"
    return 0
}

check() {
    local base="$1" head="$2" labels="${3:-}" version changed paths
    if ! version="$(git -C "$ROOT" show "$head:VERSION")"; then
        echo "release-gate FAILED: could not read VERSION at $head (git show failed)." >&2
        return 1
    fi
    version="$(printf '%s' "$version" | tr -d '[:space:]')"
    if [[ -z "$version" ]]; then
        echo "release-gate FAILED: VERSION at $head is empty; refusing to pass unchecked." >&2
        return 1
    fi
    if ! paths="$(plugin_paths)"; then
        return 1
    fi
    paths="$(printf '%s\n' "$paths" | sort -u | tr '\n' ' ')"
    # shellcheck disable=SC2086
    if ! changed="$(git -C "$ROOT" diff --name-only "$base...$head" -- $paths)"; then
        echo "release-gate FAILED: could not diff $base...$head (git diff failed); refusing to pass unchecked." >&2
        return 1
    fi
    if [[ -z "$changed" ]]; then
        echo "release-gate: no plugin content changed. OK."
        return 0
    fi
    local tags
    if ! tags="$(git -C "$ROOT" tag -l 'v*')"; then
        echo "release-gate FAILED: could not list tags (git tag failed); refusing to pass unchecked." >&2
        return 1
    fi
    if [[ -z "$tags" ]]; then
        echo "release-gate FAILED: no v* tags in this clone; fetch tags (fetch-depth: 0 with fetch-tags)." >&2
        return 1
    fi
    if ! printf '%s\n' "$tags" | grep -qxF "v$version"; then
        echo "release-gate: v$version is not tagged yet; plugin content may change. OK."
        return 0
    fi
    if [[ ",$labels," == *",unreleased,"* ]]; then
        echo "release-gate: plugin content changed under released v$version, accepted by the 'unreleased' label. OK."
        return 0
    fi
    {
        echo "release-gate FAILED: this change edits plugin content, but v$version is already released (tag exists)."
        echo "The plugin mirror is built from the tag, so these edits would sit on main unshipped and every" \
            "'borg setup' would print DRIFT (#466, #521)."
        echo "Plugin files changed:"
        echo "$changed" | sed 's/^/  /'
        echo "Do ONE of:"
        echo "  1. Bump VERSION past $version in this PR (a release PR)."
        echo "  2. Add the label 'unreleased' to this PR. The label alone passes the gate; it is recommended (not" \
            "checked) that you also list the PR under the 'Main after $version (unreleased)' section of" \
            "docs/upgrading.md."
    } >&2
    return 1
}

case "${1:-}" in
    paths) out="$(plugin_paths)" || exit 1; printf '%s\n' "$out" | sort -u ;;
    check) shift; check "$@" ;;
    *) echo "usage: release-gate.sh paths | check BASE HEAD [LABELS]" >&2; exit 2 ;;
esac
