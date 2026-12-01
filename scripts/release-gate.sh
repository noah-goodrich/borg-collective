#!/usr/bin/env bash
# Release gate (#536): a change that touches plugin content passes only with the `unreleased` label, or when head
# VERSION is strictly greater than base VERSION and v<head VERSION> is not tagged. The logic lives in
# borg_core/release_gate (tests beside it, plus tests/release_gate.bats against a real repository); this is the
# entry point .github/workflows/release-gate.yml and the bats cases call. stdlib python3 only.
#
#   release-gate.sh paths                      print the plugin-content pathspecs, one per line
#   release-gate.sh check BASE HEAD [LABELS]   LABELS is comma separated; exit 0 pass, 1 gate failed, 2 usage
#
# It always judges the repository it lives in: RELEASE_GATE_ROOT is set from this file's location, and an inherited
# value is overwritten. It runs from that repository's root so `python3 -m` imports that repository's borg_core, not
# one in the caller's working directory (`-P` would do it but needs python 3.11).
set -u
unset CDPATH

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
root="${here%/*}"
cd -- "$root" || exit 1
RELEASE_GATE_ROOT="$root" exec python3 -m borg_core.release_gate.cli "$@"
