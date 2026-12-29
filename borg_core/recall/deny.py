"""The recall deny hook's decision: a main session may not read past transcripts by hand.

Wrapped by ``hooks/borg-recall-deny.sh`` (PreToolUse, matcher ``Bash|Grep|Glob|Read``). Reads the hook payload on stdin;
exit 2 with the reason on stderr denies, exit 0 allows. Every error allows.

DENIED (main session only): a Bash, Grep, Glob or Read call whose command or path names a transcript, that is
``~/.claude/projects/**.jsonl`` (also under ``CLAUDE_CONFIG_DIR``) or anything in the archive dir
``<state>/transcripts/``.
  - Bash: one pipeline segment that runs a reader or searcher (grep, rg, find, cat, jq, ...) AND has a transcript path
    as an argument; a grep pattern or a path in another segment does not count (``_bash_names_transcript``).
    ``git``, ``gh``, ``echo`` and ``printf`` segments (without ``$(``), and any command whose first word is ``borg`` or
    ``drone``, are never denied.
  - Not transcripts, never denied: a path under a project's ``memory`` or a session's ``tool-results`` directory, and a
    file below a session directory with a non-``.jsonl`` extension (a workflow script, ``*.meta.json``). A path that
    climbs out with ``..`` gets no such pass (``_not_a_transcript``).
  Known limit: a search of the parent ``~/.claude`` recurses into ``projects`` without naming it, and passes.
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
import shlex
import sys
from pathlib import Path
from typing import Any

from borg_core.recall import archive, usage

ENV_SWITCH = "BORG_RECALL_DENY"
TOOLS = ("Bash", "Grep", "Glob", "Read")
READERS = frozenset(
    "grep egrep fgrep rg ag ack ugrep zgrep find fd cat bat head tail less more tac nl od strings xxd jq yq sed awk "
    "gawk wc sort cut tr xargs python python3 node ruby perl cp rsync scp tar zcat gzcat open vim nvim vi".split()
)
EXEMPT_FIRST_WORDS = frozenset({"borg", "drone", "git", "gh", "echo", "printf"})
GREPS = frozenset("grep egrep fgrep rg ag ack ugrep zgrep".split())
SHELLS = frozenset({"bash", "sh", "zsh", "dash", "eval"})
INTERPRETERS = frozenset("python python3 node ruby perl awk gawk".split())
_WORD_SPLIT = re.compile(r"[\s'\";|&()<>`]+")
_SEGMENT_SPLIT = re.compile(r"'[^']*'|\"(?:\\.|[^\"\\])*\"|\n|;|&&|\|\||\||&")
_RUN = re.compile(r"[^\s'\"`;|&()<>]*")


def _project_needles() -> tuple[str, ...]:
    return (".claude/projects", str(archive.source_root()), "CLAUDE_CONFIG_DIR}/projects", "CLAUDE_CONFIG_DIR/projects")


def _archive_pattern() -> re.Pattern[str]:
    """``borg/transcripts`` or the real archive dir, as a whole path component (not ``docs/borg/transcripts.md``)."""
    return re.compile(f"(?:borg/transcripts|{re.escape(str(archive.archive_dir()))})(?![\\w.-])")


def _not_a_transcript(run: str) -> bool:
    """``run`` is the path text after ``.claude/projects``. Claude Code keeps non-transcript files there: project memory,
    a session's saved tool output (``<project>/<session>/tool-results/<id>.txt``), workflow scripts. A ``..`` component
    voids the pass (``tool-results/../../s.jsonl``). The extension rule needs a file below a session directory, so a
    project directory with a dot in its name is still a transcript location."""
    parts = run.split("/")
    if ".." in parts:
        return False
    if "memory" in parts or "tool-results" in parts:
        return True
    ext = os.path.splitext(parts[-1])[1]
    return len(parts) > 3 and bool(ext) and not ext.startswith(".jsonl") and not any(c in ext for c in "*?[{")


def _mentions(text: str) -> bool:
    """True when ``text`` names a transcript location (not counting the non-transcript files, ``_not_a_transcript``)."""
    if _archive_pattern().search(text):
        return True
    for needle in _project_needles():
        start = 0
        while (at := text.find(needle, start)) != -1:
            rest = _RUN.match(text, at + len(needle))
            run = rest[0] if rest else ""
            if not _not_a_transcript(run):
                return True
            start = at + len(needle)
    return False


def _exempt(segment: str) -> bool:
    words = _WORD_SPLIT.split(segment.strip())
    return os.path.basename(words[0]) in EXEMPT_FIRST_WORDS and "$(" not in segment and "`" not in segment


def _segments(command: str) -> list[str]:
    """Pipeline segments; an ``xargs`` segment is joined to the one before it (it reads that segment's output as
    arguments), unless that one is exempt."""
    pieces, last = [], 0
    for match in _SEGMENT_SPLIT.finditer(command):
        if match[0][0] not in "'\"":
            pieces.append(command[last : match.start()])
            last = match.end()
    pieces.append(command[last:])
    out: list[str] = []
    for segment in pieces:
        words = _WORD_SPLIT.split(segment.strip())
        if out and os.path.basename(words[0]) == "xargs" and not _exempt(out[-1]):
            out[-1] = f"{out[-1]} {segment}"
        else:
            out.append(segment)
    return out


def _path_tokens(segment: str) -> list[str]:
    """Tokens of a segment that look like paths (absolute, ``~``, or ``$VAR`` led). The pattern argument of grep and
    its kin is dropped: it is searched for, not read."""
    try:
        tokens = shlex.split(segment)
    except ValueError:
        tokens = segment.split()
    for at, token in enumerate(tokens):
        if os.path.basename(token) in GREPS:
            pattern = next((i for i in range(at + 1, len(tokens)) if not tokens[i].startswith("-")), None)
            if pattern is not None:
                del tokens[pattern]
            break
    paths = []
    for token in tokens:
        token = token.lstrip("(`").rstrip(")`;")
        if "=" in token and token[:1] not in "/~$":
            token = token.split("=", 1)[1]
        if token[:1] in ("/", "~", "$") and _mentions(token):
            paths.append(token)
    return paths


def _bash_names_transcript(command: str) -> bool:
    """True when one pipeline segment holds both a reader and a transcript path argument (``cat <dir>/x.jsonl``,
    ``find ~/.claude/projects -name x | head``, ``ls <dir> | xargs cat``). The path must be an argument: a quoted
    search pattern, or ``ls <dir>`` piped to a reader in another segment, is not a read. After ``cd <transcript dir>``
    any later reader counts. Interpreters (python, node, ...) hide paths in code, so there the old rule applies: the
    segment mentions a transcript location. ``git``/``gh``/``echo``/``printf`` segments (without ``$(``) and any
    command starting with ``borg`` or ``drone`` never deny."""
    first = command.split(None, 1)[0] if command.strip() else ""
    if os.path.basename(first) in ("borg", "drone"):
        return False
    in_dir = False
    for segment in _segments(command):
        if _exempt(segment):
            continue
        head = os.path.basename(_WORD_SPLIT.split(segment.strip())[0])
        if head in ("cd", "pushd"):
            in_dir = bool(_path_tokens(segment))
        elif _segment_reads_transcript(segment, head, in_dir):
            return True
    return False


def _segment_reads_transcript(segment: str, head: str, in_dir: bool) -> bool:
    if head in SHELLS:
        return any(_bash_names_transcript(inner) for inner in _quoted_args(segment.strip().partition(" ")[2]))
    names = {os.path.basename(w) for w in _WORD_SPLIT.split(segment)}
    if not names & READERS:
        return False
    if names & INTERPRETERS:
        return _mentions(segment)
    return in_dir or bool(_path_tokens(segment))


def _quoted_args(rest: str) -> list[str]:
    try:
        return [t for t in shlex.split(rest) if len(t.split()) > 1]
    except ValueError:
        return [rest]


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
        if search or archive.is_transcript(Path(candidate).name) or _archive_pattern().search(candidate):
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
    # A search with no path runs in the cwd, which may itself sit under the projects directory.
    values = [tool_input.get("path") or cwd, tool_input.get("glob" if tool == "Grep" else "pattern")]
    for value in values:
        if isinstance(value, str) and value and _path_names_transcript(value, cwd, search=True):
            return value
    return None


def reason() -> str:
    """The deny message: both ``borg recall`` commands, and how to turn the deny off for a whole session."""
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
    transcript: str = payload["transcript_path"] if isinstance(payload.get("transcript_path"), str) else ""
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
    # JUSTIFICATION: a logging failure must never undo a deny; swallow it and keep the deny.
    except Exception:  # pylint: disable=broad-exception-caught  # a logging failure must never undo a deny
        pass
    if override:
        return 0
    print(f"borg recall: {tool} denied.\n{reason()}", file=sys.stderr)
    return 2


def main() -> int:
    """Hook entry: the payload on stdin, exit 2 to deny, 0 otherwise (every error allows)."""
    try:
        # JUSTIFICATION: sys.stdin.read is the standard library's own stream, not a stranger's object graph.
        return decide(json.loads(sys.stdin.read()))  # pylint: disable=clean-arch-demeter
    # JUSTIFICATION: a hook error must never crash the tool call it guards; fail open (allow) and exit 0.
    except Exception:  # pylint: disable=broad-exception-caught
        return 0


if __name__ == "__main__":
    sys.exit(main())
