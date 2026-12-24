"""PURE: the `borg next` rows the canary fix worker raises, decided from its per-version state files.

No clock, filesystem or environment: the shell (borg_core/nextpick/shell.py `canary_items`) reads
`<state root>/canary/fix-<version>.json` and the launcher's version and passes them in. The file contract:
`{"version": "x.y.z", "status": "running"|"pr_open"|"no_pr"|"launch_failed", "pr_url": str, "log": str,
"updated_at": ISO-8601 UTC}`; unknown keys are ignored.

THE RULES, one waits-on-you item (owner YOU) per version, newest version first:

* `pr_open`: review the fix PR;
* `no_pr` or `launch_failed`: the worker opened no PR, look at its log;
* `running`: no row (the worker is still going);
* no row for a version the launcher already runs or has passed (the fix is moot); with the launcher's version
  unknown the row is still shown.
"""

from __future__ import annotations

import re
from typing import Any

STATUSES = ("running", "pr_open", "no_pr", "launch_failed")
_VERSION = re.compile(r"^\d+\.\d+\.\d+$")


def _key(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def fix_state(doc: Any) -> dict[str, str] | None:
    """The document when it is a readable fix state, else None. Unknown keys are fine."""
    if not isinstance(doc, dict):
        return None
    version = doc.get("version")
    if not isinstance(version, str) or not _VERSION.fullmatch(version) or doc.get("status") not in STATUSES:
        return None
    if not isinstance(doc.get("pr_url"), str) or not isinstance(doc.get("log"), str):
        return None
    return doc


def _text(state: dict[str, str]) -> str | None:
    version = state["version"]
    if state["status"] == "pr_open":
        return f"Review the canary fix PR for Claude Code {version}: {state['pr_url']}"
    if state["status"] in ("no_pr", "launch_failed"):
        return f"Canary fix worker for Claude Code {version} opened no PR: {state['log']}"
    return None


def canary_items(states: list[dict[str, str]], launcher_version: str | None) -> list[dict[str, str]]:
    """Zero or more `{"text", "owner": "YOU"}` items. `states` are `fix_state` documents; `launcher_version` is the
    launcher's `x.y.z`, or None when it could not be read."""
    current = _key(launcher_version) if launcher_version and _VERSION.fullmatch(launcher_version) else None
    out: list[dict[str, str]] = []
    for state in sorted(states, key=lambda s: _key(s["version"]), reverse=True):
        if current is not None and _key(state["version"]) <= current:
            continue
        text = _text(state)
        if text is not None:
            out.append({"text": text, "owner": "YOU"})
    return out
