#!/usr/bin/env bash
# Release gate (#536): a change that touches plugin content passes only with the `unreleased` label, or when head
# VERSION is strictly greater than base VERSION and v<head VERSION> is not tagged. The logic lives in
# borg_core/release_gate (tests beside it, plus tests/release_gate.bats against a real repository); this is the
# entry point .github/workflows/release-gate.yml and the bats cases call. stdlib python3 only.
#
#   release-gate.sh paths                      print the plugin-content pathspecs, one per line
#   release-gate.sh check BASE HEAD [LABELS]   LABELS is comma separated; exit 0 pass, 1 gate failed, 2 usage
set -u

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
root="${here%/*}"
RELEASE_GATE_ROOT="${RELEASE_GATE_ROOT:-$root}" PYTHONPATH="$root${PYTHONPATH:+:$PYTHONPATH}" \
    exec python3 -m borg_core.release_gate.cli "$@"
