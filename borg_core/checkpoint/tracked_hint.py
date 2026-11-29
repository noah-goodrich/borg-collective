"""`python3 -m borg_core.checkpoint.tracked_hint <root> <tracked-path>`: the tracked-plan hint, for the shell hook.

The `PLAN_TRACKED:` line of `borg checkpoint-prepare` and the start hook's tracked-plan warning must say the same
thing, so the hook asks this module rather than carrying its own copy of the text: one source is
`prepare.plan_tracked_hint`, and this is its shell-callable door. Prints the hint and exits 0; prints nothing on a bad
call, so the hook can fall back to a minimal message.
"""

from __future__ import annotations

import os
import sys

from borg_core.checkpoint import prepare, prepare_shell


def hint_for(root: str, tracked: str) -> str:
    """The migration hint for `tracked` (a path, absolute or relative to `root`), with the stem `borg start` needs."""
    path = tracked if os.path.isabs(tracked) else os.path.join(root, tracked)
    return prepare.plan_tracked_hint(path, prepare_shell.directive_stem(path))


def main(argv: list[str] | None = None) -> int:
    """Print the hint for `<root> <tracked-path>`; print nothing when called wrongly."""
    args = sys.argv[1:] if argv is None else argv
    if len(args) == 2 and args[0] and args[1]:
        sys.stdout.write(hint_for(args[0], args[1]) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
