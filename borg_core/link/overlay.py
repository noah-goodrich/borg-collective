"""`python3 -m borg_core.link.overlay`: the registry with hook state overlaid and the owned facts derived, as JSON.

THE ONE STATE OVERLAY. `borg link` builds its view with `facts_shell.registry` (status from the live panes and
the hook, last touched from git and checkpoints: docs/plans/directives/2026-12-02-derive-dont-store.md); `borg
next` used to build its own with the zsh `borg_registry_with_state` and hand that to nextpick, so the two commands
read the same registry through two readers. This is the seam that ends it: every zsh display reader
(`_borg_derived_registry` in borg.zsh) reads THIS output, so a session that `borg link` shows as waiting is a
session `borg next`, the switch picker and `borg status` see as waiting, by construction rather than by
implementations staying in step. Fail loud: a traceback on stderr and a non-zero exit, never a plausible empty
registry (the zsh caller turns that into a visible failure).

THE ONE SUMMARY READ TOO. The registry's stored `summary` is a transcript heuristic written once at session end,
stale once a newer checkpoint lands, so no reader prints it. `with_checkpoint_summaries` replaces every
repository's `summary` with its newest checkpoint's tl;dr (else its first Accomplished bullet, else null), from
the directory's OWN checkpoints, and `borg link`'s document, this overlay and the two modes below all call it.
No checkpoint, or one stating nothing, gives null and NEVER the stored value, so a reader degrades to
`waiting_reason` or the relative activity. Expand step only: summarize.py and the registry writer are untouched.
ONE Python call however many repositories there are, and it takes no argument. The `--summaries` and `--summary
NAME` modes are gone: their readers (the switch picker and brief, `borg status`) now read this output, so each
holds status, activity and summary from the same call.
"""

from __future__ import annotations

import json
import sys

from borg_core.link import facts_shell, shell, worktree


def own_checkpoint_summary(name: str, repositories: dict) -> str | None:
    """The summary stated by the newest checkpoint of `name`'s OWN directory, or None.

    The directory's own checkpoints, not its repo group's, so a worktree never carries a sibling's sentence.
    """
    return shell.read_checkpoint_summary(worktree.own_source(name, repositories))


def with_checkpoint_summaries(registry: dict) -> dict:
    """The registry with every repository's `summary` REPLACED by its latest checkpoint's, or null."""
    repositories = registry.get("repositories") or {}
    return {
        **registry,
        "repositories": {
            name: {**entry, "summary": own_checkpoint_summary(name, repositories)} if isinstance(entry, dict) else entry
            for name, entry in repositories.items()
        },
    }


def main(argv: list[str] | None = None) -> int:
    """Print the overlaid registry on stdout."""
    args = sys.argv[1:] if argv is None else argv
    if args:
        print(f"usage: overlay (no arguments); got {' '.join(args)}", file=sys.stderr)
        return 2
    print(json.dumps(with_checkpoint_summaries(facts_shell.registry())))
    return 0


if __name__ == "__main__":
    sys.exit(main())
