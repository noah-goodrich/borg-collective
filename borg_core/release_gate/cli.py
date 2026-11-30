"""`python3 -m borg_core.release_gate.cli` -- the engine behind scripts/release-gate.sh.

    paths                      print the plugin-content pathspecs, one per line
    check BASE HEAD [LABELS]   LABELS is comma separated; an empty BASE or HEAD is a usage error

Exit 0 pass, 1 the gate failed (or could not be checked: it fails closed), 2 usage.
"""

from __future__ import annotations

import sys
from functools import partial
from pathlib import Path

from borg_core.release_gate import core, shell

USAGE = "usage: release-gate.sh paths | check BASE HEAD [LABELS]"


def _check(root: Path, base: str, head: str, labels: str) -> int:
    pathspecs = shell.plugin_paths(root, head)
    raw = shell.diff_names(root, base, head, pathspecs)
    changed = core.classify_changed(raw, shell.skills_with_manifest(root, base, head, raw))
    verdict = core.decide(
        changed, labels, (head, base), partial(shell.read_version, root), partial(shell.version_tags, root)
    )
    for line in verdict.lines:
        print(line, file=sys.stdout if verdict.passed else sys.stderr)
    return 0 if verdict.passed else 1


def main(argv: list[str] | None = None) -> int:
    """Entry point."""
    args = list(sys.argv[1:] if argv is None else argv)
    command = args[0] if args else ""
    if command not in ("paths", "check") or (command == "check" and (len(args) < 3 or not args[1] or not args[2])):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        root = shell.repo_root()
        if command == "paths":
            print("\n".join(shell.plugin_paths(root)))
            return 0
        return _check(root, args[1], args[2], args[3] if len(args) > 3 else "")
    except core.GateError as exc:
        print(f"release-gate FAILED: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
