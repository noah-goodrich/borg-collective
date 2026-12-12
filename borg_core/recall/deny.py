"""The recall deny hook's decision: a main session may not read past transcripts by hand.

Wrapped by ``hooks/borg-recall-deny.sh`` (PreToolUse, matcher ``Bash|Grep|Glob|Read``). Reads the hook payload on stdin;
exit 2 with the reason on stderr denies, exit 0 allows. Every error allows.

DENIED (main session only): a Bash, Grep, Glob or Read call whose command or path names a transcript, that is
``~/.claude/projects/**.jsonl`` (also under ``CLAUDE_CONFIG_DIR``) or anything in the archive dir ``<state>/transcripts/``.
  - Bash: a segment that mentions one of those AND runs a reader or searcher (grep, rg, find, cat, jq, python, ...).
    ``git`` and ``gh`` segments, and any command whose first word is ``borg`` or ``drone``, are never denied.
  - A path under a ``memory`` directory is Claude Code's project memory, not a transcript, and is never denied.
ALLOWED: any payload carrying ``agent_type`` (subagents, nanoprobes; a main session carries none, see
``hooks/borg-chores-gate.sh``), and ``borg recall`` itself (it reads the archive inside its own process).

``BORG_RECALL_DENY=0`` is read ONLY from this process's environment (set when the session launched). It turns the deny
into a logged event: the call is allowed and logged as ``deny`` with ``override: true``. A ``BORG_RECALL_DENY=0``
prefix inside the command text does nothing; the text is never parsed for it.
"""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path
from typing import Any

from borg_core.recall import archive, usage

ENV_SWITCH = "BORG_RECALL_DENY"
TOOLS = ("Bash", "Grep", "Glob", "Read")
READERS = frozenset(
    "grep egrep fgrep rg ag ack ugrep zgrep find fd cat bat head tail less more tac nl od strings xxd jq yq sed awk gawk "
    "wc sort cut tr xargs python python3 node ruby perl cp rsync scp tar zcat gzcat open vim nvim vi".split()
)
EXEMPT_FIRST_WORDS = frozenset({"borg", "drone", "git", "gh", "echo", "printf"})
_WORD_SPLIT = re.compile(r"[\s'\";|&()<>`]+")
_SEGMENT_SPLIT = re.compile(r"\n|;|&&|\|\||\||&")
_RUN = re.compile(r"[^\s'\"`;|&()<>]*")


def _project_needles() -> tuple[str, ...]:
    return (".claude/projects", str(archive.source_root()), "CLAUDE_CONFIG_DIR}/projects", "CLAUDE_CONFIG_DIR/projects")


def _archive_needles() -> tuple[str, ...]:
    return ("borg/transcripts", str(archive.archive_dir()))


def _mentions(text: str) -> bool:
    """True when ``text`` names a transcript location (not counting Claude Code's per-project memory files)."""
    for needle in _archive_needles():
        if needle in text:
            return True
    for needle in _project_needles():
        start = 0
        while (at := text.find(needle, start)) != -1:
            rest = _RUN.match(text, at + len(needle))
            run = rest.group(0) if rest else ""
            if "/memory/" not in run + "/":
                return True
            start = at + len(needle)
    return False


def _bash_names_transcript(command: str) -> bool:
    first = command.split(None, 1)[0] if command.strip() else ""
    if os.path.basename(first) in ("borg", "drone"):
        return False
    for segment in _SEGMENT_SPLIT.split(command):
        words = [w for w in _WORD_SPLIT.split(segment) if w]
        if not words or os.path.basename(words[0]) in EXEMPT_FIRST_WORDS:
            continue
        if _mentions(segment) and any(os.path.basename(w) in READERS for w in words):
            return True
    return False


def _path_names_transcript(value: str, cwd: str | None, *, search: bool) -> bool:
    candidates = {value}
    if os.path.isabs(value) or value.startswith("~"):
        expanded = os.path.expanduser(value)
        candidates.add(expanded)
        candidates.add(os.path.realpath(expanded))
    elif cwd:
        candidates.add(os.path.realpath(os.path.join(cwd, value)))
    for candidate in candidates:
        if not _mentions(candidate):
            continue
        if search or archive.is_transcript(Path(candidate).name) or any(n in candidate for n in _archive_needles()):
            return True
    return False


def names_transcript(tool: str, tool_input: dict[str, Any], cwd: str | None = None) -> str | None:
    """The offending command or path when this call names a transcript, else None."""
    if tool == "Bash":
        command = tool_input.get("command")
        return command if isinstance(command, str) and _bash_names_transcript(command) else None
    if tool == "Read":
        value = tool_input.get("file_path")
        return value if isinstance(value, str) and _path_names_transcript(value, cwd, search=False) else None
    keys = ("path", "glob") if tool == "Grep" else ("path", "pattern")
    for key in keys:
        value = tool_input.get(key)
        if isinstance(value, str) and value and _path_names_transcript(value, cwd, search=True):
            return value
    return None


def reason() -> str:
    return (
        "Past session transcripts are not read by hand: use the catalog.\n"
        '  - Search:  borg recall "<terms>"\n'
        "  - Open a hit:  borg recall show <pointer>\n"
        "A command whose first word is borg or drone is never blocked. If you are building transcript tooling and need "
        "the raw files, start the session with BORG_RECALL_DENY=0 (a prefix on the command does nothing); the call is "
        "then allowed and logged."
    )


def decide(payload: Any, env: dict[str, str] | None = None) -> int:
    """0 to allow, 2 to deny. Logs a ``deny`` event (and a miss row) for every denial and every override."""
    env = dict(os.environ) if env is None else env
    if not isinstance(payload, dict) or payload.get("agent_type"):
        return 0
    tool, tool_input = payload.get("tool_name"), payload.get("tool_input")
    if tool not in TOOLS or not isinstance(tool_input, dict):
        return 0
    cwd = payload.get("cwd") if isinstance(payload.get("cwd"), str) else None
    target = names_transcript(tool, tool_input, cwd)
    if target is None:
        return 0
    override = env.get(ENV_SWITCH) == "0"
    transcript = payload.get("transcript_path") if isinstance(payload.get("transcript_path"), str) else ""
    try:
        usage.log_deny(
            tool=tool,
            target=target,
            session_id=payload.get("session_id") if isinstance(payload.get("session_id"), str) else None,
            transcript_path=transcript,
            cwd=cwd or "",
            override=override,
            env=env,
        )
    except Exception:  # a logging failure must never turn a deny into an allow
        pass
    if override:
        return 0
    sys.stderr.write(f"borg recall: {tool} denied.\n{reason()}\n")
    return 2


def main() -> int:
    try:
        return decide(json.loads(sys.stdin.read()))
    except Exception:
        return 0


if __name__ == "__main__":
    sys.exit(main())
